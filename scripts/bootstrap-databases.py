#!/usr/bin/env python3
"""Prepare the two release databases from an Entra-authenticated AKS Job."""

import base64
import hashlib
import hmac
import json
import os
import secrets
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import quote, unquote, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


class BootstrapError(Exception):
    pass


CA_FILE = "/etc/ssl/certs/ca-certificates.crt"


def dsn(host, database, role, password):
    return (
        f"postgresql://{role}:{quote(password, safe='')}@{host}:5432/{database}"
        f"?sslmode=verify-full&sslrootcert={quote(CA_FILE, safe='')}"
    )


def scram_verifier(password):
    salt = secrets.token_bytes(16)
    iterations = 4096
    salted = hashlib.pbkdf2_hmac("sha256", password.encode("ascii"), salt, iterations)
    client_key = hmac.digest(salted, b"Client Key", "sha256")
    stored_key = hashlib.sha256(client_key).digest()
    server_key = hmac.digest(salted, b"Server Key", "sha256")
    salt_b64, stored_b64, server_b64 = (base64.b64encode(part).decode("ascii") for part in (salt, stored_key, server_key))
    return f"SCRAM-SHA-256${iterations}:{salt_b64}${stored_b64}:{server_b64}"


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Vault:
    def __init__(self, address, identity):
        self.address = address
        self.identity = identity
        self.opener = build_opener(NoRedirect())

    def request(self, method, name, value=None):
        token = self.identity.get_token("https://vault.azure.net/.default").token
        request = Request(
            f"{self.address}/secrets/{name}?api-version=7.4",
            data=None if value is None else json.dumps({"value": value}).encode(),
            headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
            method=method,
        )
        try:
            with self.opener.open(request, timeout=30) as response:
                body = json.load(response)
        except HTTPError as error:
            if method == "GET" and error.code == 404:
                return None
            raise BootstrapError(f"Key Vault {method} failed for {name} (HTTP {error.code}).") from None
        if body.get("attributes", {}).get("enabled") is not True or not body.get("value"):
            raise BootstrapError(f"Key Vault secret {name} is disabled or empty.")
        if method == "PUT" and body["value"] != value:
            raise BootstrapError(f"Key Vault write verification failed for {name}.")
        return body["value"]

    def ensure(self, name, generate):
        value = self.request("GET", name)
        return self.request("PUT", name, generate()) if value is None else value


def prepare_role(connection, vault, host, database, role, secret_name):
    from psycopg import sql

    existing = connection.execute(
        "SELECT rolcanlogin AND NOT (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls)"
        " FROM pg_roles WHERE rolname = %s", (role,),
    ).fetchone()
    if existing and not existing[0]:
        raise BootstrapError(f"Role {role} has unexpected attributes; inspect before retrying.")
    value = vault.request("GET", secret_name)
    if value is None:
        if existing:
            raise BootstrapError(f"Role {role} already exists without its release credential; inspect before retrying.")
        password = secrets.token_urlsafe(36)
        value = vault.request("PUT", secret_name, dsn(host, database, role, password))
    else:
        password = unquote(urlsplit(value).password or "")
        if not password or not password.isascii() or value != dsn(host, database, role, password):
            raise BootstrapError(f"Stored credential {secret_name} does not match the selected release database.")
    if not existing:
        connection.execute(sql.SQL("CREATE ROLE {} LOGIN PASSWORD {}").format(
            sql.Identifier(role), sql.Literal(scram_verifier(password)),
        ))
    return value


def prepare_database(connect_admin, vault, host, database, runtime_secret, flow=False):
    from psycopg import connect, sql

    owner, runtime = f"{database}_owner", f"{database}_runtime"
    db, owner_id, runtime_id = map(sql.Identifier, (database, owner, runtime))
    with connect_admin("postgres") as connection:
        owner_dsn = prepare_role(connection, vault, host, database, owner, f"{database}-migration-dsn")
        runtime_dsn = prepare_role(connection, vault, host, database, runtime, runtime_secret)
        existing = connection.execute(
            "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = %s", (database,)
        ).fetchone()
        if existing and existing[0] != owner:
            raise BootstrapError(f"Database {database} already exists with a different owner.")
        connection.execute(sql.SQL("GRANT {} TO CURRENT_USER").format(owner_id))
        if not existing:
            connection.execute(sql.SQL("CREATE DATABASE {} OWNER {}").format(db, owner_id))
        connection.execute(sql.SQL("REVOKE ALL ON DATABASE {} FROM PUBLIC").format(db))
        connection.execute(sql.SQL("GRANT CONNECT ON DATABASE {} TO {}").format(db, runtime_id))
    with connect_admin(database) as connection:
        if flow:
            connection.execute("CREATE EXTENSION IF NOT EXISTS vector")
            connection.execute('CREATE EXTENSION IF NOT EXISTS "uuid-ossp"')
        # The managed public schema need not be owned by the database owner.
        connection.execute(sql.SQL("GRANT USAGE, CREATE ON SCHEMA public TO {}").format(owner_id))
        connection.execute(sql.SQL("GRANT USAGE ON SCHEMA public TO {}").format(runtime_id))
        if flow:
            connection.execute(sql.SQL("GRANT CREATE ON SCHEMA public TO {}").format(runtime_id))
        connection.execute(sql.SQL("SET ROLE {}").format(owner_id))
        for objects, privileges in (
            ("TABLES", "SELECT, INSERT, UPDATE, DELETE"),
            ("SEQUENCES", "USAGE, SELECT"),
        ):
            connection.execute(sql.SQL(f"GRANT {privileges} ON ALL {objects} IN SCHEMA public TO {{}}").format(runtime_id))
            connection.execute(sql.SQL(
                f"ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT {privileges} ON {objects} TO {{}}"
            ).format(runtime_id))

    for role, role_dsn, privileges in (
        (owner, owner_dsn, ("USAGE", "CREATE")),
        (runtime, runtime_dsn, ("USAGE", "CREATE") if flow else ("USAGE",)),
    ):
        with connect(role_dsn, connect_timeout=10) as connection:
            for privilege in privileges:
                if not connection.execute(
                    "SELECT has_schema_privilege(current_user, 'public', %s)", (privilege,),
                ).fetchone()[0]:
                    raise BootstrapError(f"Role {role} lacks {privilege} on schema public.")


def prepare_app_client(vault):
    from ethelflow.api_key_policy import ETHELAPP_ALLOWED_OWNER_APIS
    from ethelflow.apis.common.deps import _verify_pbkdf2_sha256
    from psycopg import connect

    label = "azethel-ethelapp"
    secret_name = "ethelapp-chatapi-api-key"
    migration_url = vault.request("GET", "ethelflow-migration-dsn")
    if migration_url is None:
        raise BootstrapError("Flow migration credential is missing.")
    with connect(migration_url, autocommit=True, connect_timeout=10) as connection:
        def verify(value):
            rows = connection.execute(
                "SELECT key_hash, status, allowed_tenants, allowed_owner_apis FROM api_keys WHERE label = %s",
                (label,),
            ).fetchall()
            if not rows and value is None:
                return False
            if len(rows) == 1 and value:
                key_hash, status, tenants, apis = rows[0]
                if (status == "active" and tenants == ["ethz"] and apis == list(ETHELAPP_ALLOWED_OWNER_APIS)
                        and _verify_pbkdf2_sha256(value, key_hash)):
                    return True
            raise BootstrapError("Flow key and Key Vault state disagree; inspect both before retrying.")

        if verify(vault.request("GET", secret_name)):
            return
        with tempfile.TemporaryDirectory(dir="/run/azethel") as directory:
            path = Path(directory) / "key.json"
            result = subprocess.run(
                [sys.executable, "/app/scripts/create_api_key.py", "--profile", "ethelapp",
                 "--label", label, "--secret-output-file", str(path), "--json"],
                env={**os.environ, "DATABASE_URL": migration_url}, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL, timeout=60, check=False,
            )
            if result.returncode:
                raise BootstrapError("Flow key creation failed; inspect the database before retrying.")
            secret = json.loads(path.read_text(encoding="utf-8"))["secret"]
            if not verify(secret):
                raise BootstrapError("The newly created Flow key was not found.")
            vault.request("PUT", secret_name, secret)


def main():
    from azure.core.exceptions import AzureError
    from azure.identity import WorkloadIdentityCredential
    from psycopg import Error as PostgresError, connect

    if len(sys.argv) != 2 or sys.argv[1] not in {"databases", "app-client"}:
        print("Usage: bootstrap-databases.py {databases|app-client}", file=sys.stderr)
        return 2
    stage = sys.argv[1]
    try:
        vault_name = os.environ["KEY_VAULT_NAME"]
        vault_url = f"https://{vault_name}.vault.azure.net"
        with WorkloadIdentityCredential() as identity:
            vault = Vault(vault_url, identity)
            if stage == "app-client":
                prepare_app_client(vault)
                print("App client credential prepared.")
                return 0

            host = os.environ["POSTGRES_FQDN"]
            principal = os.environ["BOOTSTRAP_IDENTITY_NAME"]

            def connect_admin(database):
                token = identity.get_token("https://ossrdbms-aad.database.windows.net/.default").token
                return connect(host=host, dbname=database, user=principal, password=token,
                               connect_timeout=10, sslmode="verify-full", sslrootcert=CA_FILE, autocommit=True)

            for stage, runtime_secret in (
                ("ethelapp", "ethelapp-database-url"),
                ("ethelflow", "ethelflow-postgres-dsn"),
            ):
                prepare_database(connect_admin, vault, host, stage, runtime_secret, flow=stage == "ethelflow")
            stage = "session secrets"
            vault.ensure("ethelapp-session-secret", lambda: secrets.token_urlsafe(48))
            vault.ensure("ethelflow-access-token-secret", lambda: secrets.token_urlsafe(48))
    except BootstrapError as error:
        print(f"Database bootstrap ({stage}): {error}", file=sys.stderr)
        return 1
    except (AzureError, PostgresError, OSError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
        # SDK and SQL exceptions can include tokens or credentials; report only the safe type and SQLSTATE.
        state = getattr(error, "sqlstate", None) or "not available"
        print(f"Database bootstrap ({stage}) failed: {type(error).__name__} (SQLSTATE {state}).", file=sys.stderr)
        return 1
    print("Release databases and session credentials prepared.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

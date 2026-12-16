import base64
import importlib.util
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, call, patch
from urllib.error import HTTPError
from urllib.parse import parse_qs, unquote, urlsplit


path = Path(__file__).resolve().parents[1] / "scripts" / "bootstrap-databases.py"
spec = importlib.util.spec_from_file_location("bootstrap_databases", path)
bootstrap = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bootstrap)


class BootstrapTest(unittest.TestCase):
    def test_existing_vault_secret_is_never_rotated(self):
        vault = bootstrap.Vault("https://example.vault.azure.net", None)
        with patch.object(vault, "request", return_value="existing") as request:
            self.assertEqual(vault.ensure("session", lambda: self.fail("rotating")), "existing")
            request.assert_called_once_with("GET", "session")

    def test_vault_authorization_failure_does_not_create_new_credentials(self):
        identity = unittest.mock.Mock()
        identity.get_token.return_value.token = "fixture"
        vault = bootstrap.Vault("https://example.vault.azure.net", identity)
        error = HTTPError(vault.address, 403, "Forbidden", {}, None)
        with patch.object(vault.opener, "open", side_effect=error) as request:
            with self.assertRaisesRegex(bootstrap.BootstrapError, "HTTP 403"):
                vault.ensure("session", lambda: self.fail("creating"))
            self.assertEqual(request.call_count, 1)

    def test_dsn_escapes_password_and_requires_verified_hostname(self):
        parsed = urlsplit(bootstrap.dsn("pg.example", "documents", "runtime", "p%:/@"))
        self.assertEqual(parsed.hostname, "pg.example")
        self.assertEqual(unquote(parsed.password), "p%:/@")
        self.assertEqual(parse_qs(parsed.query)["sslmode"], ["verify-full"])

    def test_scram_verifier_uses_postgresql_format_and_random_salt(self):
        encoded = bootstrap.scram_verifier("fixture")
        mechanism, salt_parameters, keys = encoded.split("$")
        iterations, salt = salt_parameters.split(":")
        self.assertEqual(mechanism, "SCRAM-SHA-256")
        self.assertGreaterEqual(int(iterations), 4096)
        self.assertEqual(len(base64.b64decode(salt)), 16)
        self.assertEqual([len(base64.b64decode(part)) for part in keys.split(":")], [32, 32])
        self.assertNotEqual(encoded, bootstrap.scram_verifier("fixture"))

    def test_existing_databases_repair_and_verify_schema_access(self):
        for database in ("ethelapp", "ethelflow"):
            with self.subTest(database=database):
                owner, runtime = f"{database}_owner", f"{database}_runtime"
                admin, schema, owner_connection, runtime_connection = (Mock() for _ in range(4))
                admin.execute.return_value.fetchone.return_value = (owner,)
                owner_connection.execute.return_value.fetchone.return_value = (True,)
                runtime_connection.execute.return_value.fetchone.return_value = (True,)

                def context(connection):
                    manager = unittest.mock.MagicMock()
                    manager.__enter__.return_value = connection
                    return manager

                connect_admin = Mock(side_effect=[context(admin), context(schema)])
                connect = Mock(side_effect=[context(owner_connection), context(runtime_connection)])
                sql = SimpleNamespace(SQL=str, Identifier=lambda role: f'"{role}"')
                with patch.dict(sys.modules, {"psycopg": SimpleNamespace(connect=connect, sql=sql)}), \
                        patch.object(bootstrap, "prepare_role", side_effect=["owner-dsn", "runtime-dsn"]):
                    bootstrap.prepare_database(connect_admin, None, "pg.example", database, "runtime-secret",
                                               flow=database == "ethelflow")

                commands = [entry.args[0] for entry in schema.execute.call_args_list]
                self.assertLess(commands.index(f'GRANT USAGE, CREATE ON SCHEMA public TO "{owner}"'),
                                commands.index(f'SET ROLE "{owner}"'))
                self.assertIn(f'GRANT USAGE ON SCHEMA public TO "{runtime}"', commands)
                self.assertEqual(f'GRANT CREATE ON SCHEMA public TO "{runtime}"' in commands,
                                 database == "ethelflow")
                query = "SELECT has_schema_privilege(current_user, 'public', %s)"
                self.assertEqual(owner_connection.execute.call_args_list,
                                 [call(query, ("USAGE",)), call(query, ("CREATE",))])
                self.assertFalse(any(entry.args[0].startswith("CREATE DATABASE") for entry in
                                     admin.execute.call_args_list))


if __name__ == "__main__":
    unittest.main()

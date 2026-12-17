#!/usr/bin/env python3
"""Verify deployed data dependencies from the Flow runtime identity."""

import ipaddress
import math
import os
import socket
import sys
import uuid
from urllib.parse import quote, urlsplit


def main():
    import httpx
    import psycopg
    from azure.core.exceptions import AzureError, ResourceNotFoundError
    from azure.identity import WorkloadIdentityCredential
    from azure.storage.blob import BlobClient

    stage = "PostgreSQL TLS"
    try:
        with psycopg.connect(os.environ["ETHELFLOW_POSTGRES_DSN"], connect_timeout=10) as connection:
            row = connection.execute(
                "SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()"
            ).fetchone()
            if row != (True,):
                raise ValueError("Database connection did not use TLS.")

        stage = "Blob Workload Identity"
        marker = b"azethel-runtime-smoke"
        with WorkloadIdentityCredential() as identity, BlobClient(
            os.environ["ETHELFLOW_BLOB_ACCOUNT_URL"],
            os.environ["ETHELFLOW_BLOB_CONTAINER_NAME"],
            f"azethel-smoke/{uuid.uuid4()}",
            api_version=os.environ["ETHELFLOW_BLOB_API_VERSION"],
            credential=identity,
            retry_total=0,
            connection_timeout=10,
            read_timeout=15,
        ) as blob:
            blob.upload_blob(marker, overwrite=False)
            try:
                if blob.download_blob().readall() != marker:
                    raise ValueError("Blob content did not match the test marker.")
            finally:
                blob.delete_blob()
            try:
                blob.get_blob_properties()
            except ResourceNotFoundError:
                pass
            else:
                raise ValueError("Synthetic Blob was not removed.")

        stage = "Foundry private DNS"
        endpoint = os.environ["AI_ACCOUNT_ENDPOINT"].rstrip("/")
        host = urlsplit(endpoint).hostname
        if not host or not endpoint.startswith("https://"):
            raise ValueError("Invalid Foundry endpoint.")
        addresses = {address[4][0] for address in socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)}
        if not addresses or any(
            not ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_unspecified
            for ip in (ipaddress.ip_address(address) for address in addresses)
        ):
            raise ValueError("Foundry did not resolve only to private addresses.")

        stage = "Foundry embeddings"
        embedding = quote(os.environ["AI_EMBEDDING_DEPLOYMENT_NAME"], safe="")
        with httpx.Client(timeout=40.0, follow_redirects=False, trust_env=False) as client:
            provider_key = os.environ["ETHELFLOW_PROVIDER_AZETHEL_API_KEY"]
            response = client.post(
                f"{endpoint}/openai/deployments/{embedding}/embeddings",
                params={"api-version": "2025-04-01-preview"},
                headers={"api-key": provider_key},
                json={"input": ["azethel deployment smoke"]},
            )
            response.raise_for_status()
            vector = response.json()["data"][0]["embedding"]
            if len(vector) != 3072 or not all(isinstance(value, (int, float)) and math.isfinite(value) for value in vector):
                raise ValueError("Foundry returned an invalid embedding.")
            stage = "Foundry Responses"
            response = client.post(
                f"{endpoint}/openai/v1/responses",
                headers={"Authorization": f"Bearer {provider_key}"},
                json={"model": os.environ["AI_INFERENCE_DEPLOYMENT_NAME"],
                      "input": "Reply with the word ready.", "max_output_tokens": 256,
                      "reasoning": {"effort": "low"}},
            )
            response.raise_for_status()
            if response.json().get("status") != "completed":
                raise ValueError("Foundry response did not complete.")
    except (AzureError, psycopg.Error, httpx.HTTPError, OSError, ValueError, KeyError, TypeError, IndexError) as error:
        # Never log connection strings, authorization headers, or response bodies.
        status = getattr(error, "status_code", None)
        if isinstance(error, httpx.HTTPStatusError):
            status = error.response.status_code
        print(f"Dependency smoke ({stage}) failed: {type(error).__name__} (HTTP {status or 'n/a'}).", file=sys.stderr)
        return 1
    print("Dependency smoke passed: PostgreSQL TLS, Blob create/read/delete, private Foundry embeddings and Responses.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

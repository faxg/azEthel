import base64
import importlib.util
import unittest
from pathlib import Path
from unittest.mock import patch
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


if __name__ == "__main__":
    unittest.main()

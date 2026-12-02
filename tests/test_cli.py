import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from typer.testing import CliRunner

from azethel.cli import app, azd_environment_values
from azethel.sources import CheckError


class CliTests(unittest.TestCase):
    def test_reads_only_required_values_from_azd_environment(self):
        output = (
            'AZURE_LOCATION="westeurope"\n'
            'POSTGRES_ADMIN_PASSWORD="akvs://sub/vault/POSTGRES_ADMIN_PASSWORD"\n'
            'UNRELATED_SETTING="ignored"\n'
        )
        with (
            patch.dict("os.environ", {}, clear=True),
            patch("azethel.cli.shutil.which", return_value="azd"),
            patch("azethel.cli.run", return_value=output),
        ):
            values, error = azd_environment_values()
        self.assertIsNone(error)
        self.assertEqual(values["AZURE_LOCATION"], "westeurope")
        self.assertEqual(values["POSTGRES_ADMIN_PASSWORD"], "akvs://sub/vault/POSTGRES_ADMIN_PASSWORD")
        self.assertNotIn("UNRELATED_SETTING", values)

    def test_doctor_blocks_without_project_artifacts(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            (path / ".azure").mkdir()
            (path / ".azure" / "deployment-plan.md").touch()
            with (
                patch("azethel.cli.project_root", return_value=path),
                patch("azethel.cli.shutil.which", return_value="tool"),
                patch("azethel.cli.run", return_value='{"azure-cli":"2.86.0"}'),
            ):
                result = CliRunner().invoke(app, ["doctor"], env={"NO_COLOR": "1"})
        self.assertEqual(result.exit_code, 1)
        self.assertIn("Missing: azure.yaml, infra/main.bicep", result.output)
        self.assertIn("FAIL    application workloads", result.output)
        self.assertIn("UNKNOWN Azure readiness", result.output)

    def test_refs_reports_both_sources_even_if_one_fails(self):
        with patch("azethel.cli.resolve", side_effect=[CheckError("Missing ref"), "f" * 40]) as resolve:
            result = CliRunner().invoke(app, ["refs", "--app-ref", "invalid", "--flow-ref", "valid"])
        self.assertEqual(result.exit_code, 1)
        self.assertIn("ethelapp: Missing ref", result.output)
        self.assertIn("ethelflow: " + "f" * 40, result.output)
        self.assertEqual([call.args[1] for call in resolve.call_args_list], ["invalid", "valid"])

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from typer.testing import CliRunner

from azethel.cli import app, azd_environment_values, collect_doctor_checks
from azethel.preflight import Check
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

    def test_doctor_reports_shared_checks_and_forwards_selections(self):
        checks = [Check("example", "UNKNOWN", "Not verified.")]
        with (
            patch("azethel.cli.collect_doctor_checks", return_value=checks) as collect,
            patch("azethel.cli.estimate_cost", return_value=["Cost estimate"]) as estimate,
        ):
            result = CliRunner().invoke(app, [
                "doctor", "--check-refs", "--app-ref", "app-tag",
                "--flow-ref", "flow-tag", "--location", "westeurope",
            ])
        self.assertEqual(result.exit_code, 1)
        self.assertIn("UNKNOWN example: Not verified.", result.output)
        self.assertTrue(collect.call_args.kwargs["check_refs"])
        self.assertEqual(collect.call_args.kwargs["app_ref"], "app-tag")
        self.assertEqual(collect.call_args.kwargs["flow_ref"], "flow-tag")
        self.assertEqual(collect.call_args.kwargs["location"], "westeurope")
        estimate.assert_called_once_with("westeurope")
        self.assertIn("Cost estimate", result.output)

    def test_estimate_uses_environment_region_by_default(self):
        with (
            patch("azethel.cli.azd_environment_values", return_value=({"AZURE_LOCATION": "westeurope"}, None)),
            patch("azethel.cli.estimate_cost", return_value=["Cost estimate"]) as estimate,
        ):
            result = CliRunner().invoke(app, ["estimate"])
        self.assertEqual(result.exit_code, 0)
        estimate.assert_called_once_with("westeurope")
        self.assertIn("Cost estimate", result.output)

    def test_invalid_kubernetes_version_does_not_crash_with_kubectl(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / ".azure").mkdir()
            (root / ".azure" / "deployment-plan.md").touch()
            with (
                patch("azethel.cli.project_root", return_value=root),
                patch("azethel.cli.azd_environment_values", return_value=({}, None)),
                patch("azethel.cli.shutil.which", side_effect=lambda name: name if name == "kubectl" else None),
                patch("azethel.cli.run", return_value='{"clientVersion":{"minor":"36"}}'),
            ):
                checks = collect_doctor_checks(kubernetes_version="invalid")
        statuses = {check.name: check.status for check in checks}
        self.assertEqual(statuses["AKS Kubernetes version"], "FAIL")
        self.assertEqual(statuses["kubectl version"], "UNKNOWN")

    def test_partial_environment_does_not_hide_azd_read_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / ".azure").mkdir()
            (root / ".azure" / "deployment-plan.md").touch()
            with (
                patch("azethel.cli.project_root", return_value=root),
                patch("azethel.cli.azd_environment_values", return_value=({"AZURE_LOCATION": "westeurope"}, "unavailable")),
                patch("azethel.cli.shutil.which", return_value=None),
            ):
                checks = collect_doctor_checks()
        self.assertEqual(next(c for c in checks if c.name == "azd environment").status, "UNKNOWN")

    def test_refs_reports_both_sources_even_if_one_fails(self):
        with patch("azethel.cli.resolve", side_effect=[CheckError("Missing ref"), "f" * 40]) as resolve:
            result = CliRunner().invoke(app, ["refs", "--app-ref", "invalid", "--flow-ref", "valid"])
        self.assertEqual(result.exit_code, 1)
        self.assertIn("ethelapp: Missing ref", result.output)
        self.assertIn("ethelflow: " + "f" * 40, result.output)
        self.assertEqual([call.args[1] for call in resolve.call_args_list], ["invalid", "valid"])

import io
import sys
import tempfile
import unittest
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import patch

from rich.console import Console as RichConsole
from typer.testing import CliRunner

from azethel.cli import BANNER, app, azd_environment_values, collect_doctor_checks, display_checks, working
from azethel.preflight import Check
from azethel.sources import CheckError


class CliTests(unittest.TestCase):
    def test_help_shows_tool_name_and_azure_tools(self):
        result = CliRunner().invoke(app, ["--help"])
        self.assertEqual(result.exit_code, 0)
        normalized_output = "\n".join(line.strip() for line in result.output.splitlines())
        normalized_banner = "\n".join(line.strip() for line in BANNER.splitlines())
        self.assertIn(normalized_banner, normalized_output)
        self.assertIn("Start here", result.output)
        self.assertIn("./azethel doctor --check-refs", result.output)
        self.assertIn("./azethel estimate --location westeurope", result.output)
        self.assertIn("azethel az account show", result.output)
        self.assertIn("azethel azd env list", result.output)

    def test_forwards_azure_arguments_without_capturing_streams(self):
        cases = [
            ("az", []),
            ("az", ["--help"]),
            ("az", ["--output", "json", "account", "show"]),
            ("az", ["account", "show", "--query", "{name:name, id:id}", "-o", "json"]),
            ("azd", ["--help"]),
            ("azd", ["env", "set", "DISPLAY_NAME", "a value with spaces"]),
            ("azd", ["provision", "--no-prompt"]),
            ("azd", ["down", "--purge"]),
        ]
        for tool, arguments in cases:
            with (
                self.subTest(tool=tool, arguments=arguments),
                patch("azethel.cli.shutil.which", return_value=f"{tool}-executable"),
                patch("azethel.cli.subprocess.run", return_value=CompletedProcess([], 0)) as run_tool,
                patch("azethel.cli.Console") as console,
            ):
                console.return_value.is_terminal = True
                result = CliRunner().invoke(app, [tool, *arguments])
                self.assertEqual(result.exit_code, 0, result.output)
                self.assertEqual(result.output, "")
                run_tool.assert_called_once_with([f"{tool}-executable", *arguments], check=False)
                console.return_value.status.assert_not_called()

    def test_forwarding_preserves_failure_and_signal_exit_codes(self):
        for child_code, expected in ((7, 7), (-15, 143)):
            with (
                self.subTest(child_code=child_code),
                patch("azethel.cli.shutil.which", return_value="az"),
                patch("azethel.cli.subprocess.run", return_value=CompletedProcess([], child_code)),
            ):
                result = CliRunner().invoke(app, ["az", "account", "show"])
                self.assertEqual(result.exit_code, expected)

    def test_forwarding_reports_missing_tool_without_running_it(self):
        with (
            patch("azethel.cli.shutil.which", return_value=None),
            patch("azethel.cli.subprocess.run") as run_tool,
        ):
            result = CliRunner().invoke(app, ["azd", "env", "list"])
        self.assertEqual(result.exit_code, 127)
        self.assertIn("Install azd", result.stderr)
        self.assertIn("https://aka.ms/install-azd", result.stderr)
        run_tool.assert_not_called()

    def test_forwarding_reports_launch_errors_and_interrupts_without_arguments(self):
        for error, code in ((OSError("cannot start"), 126), (KeyboardInterrupt(), 130)):
            with (
                self.subTest(code=code),
                patch("azethel.cli.shutil.which", return_value="azd"),
                patch("azethel.cli.subprocess.run", side_effect=error),
            ):
                result = CliRunner().invoke(app, ["azd", "env", "set", "PRIVATE_VALUE", "not-for-logs"])
                self.assertEqual(result.exit_code, code)
                self.assertNotIn("not-for-logs", result.output)
                self.assertTrue(result.stderr)

    def test_progress_only_starts_on_a_terminal(self):
        for terminal in (True, False):
            with self.subTest(terminal=terminal), patch("azethel.cli.Console") as console:
                console.return_value.is_terminal = terminal
                with working("Checking readiness..."):
                    pass
                if terminal:
                    console.return_value.status.assert_called_once_with(
                        "Checking readiness...", spinner="line")
                    console.return_value.status.return_value.__enter__.assert_called_once()
                    console.return_value.status.return_value.__exit__.assert_called_once()
                else:
                    console.return_value.status.assert_not_called()

    def test_native_commands_have_terminal_banner_and_progress_but_clean_piped_output(self):
        for terminal in (True, False):
            with (
                self.subTest(terminal=terminal),
                patch("azethel.cli.Console") as console,
                patch("azethel.cli.source_checks", return_value=[Check("sources", "PASS", "Verified.")]),
            ):
                stderr_console = console.return_value
                stderr_console.is_terminal = terminal
                console.side_effect = lambda **kwargs: (
                    stderr_console if kwargs.get("stderr") else
                    RichConsole(file=sys.stdout, force_terminal=terminal, color_system=None, width=80)
                )
                result = CliRunner().invoke(app, ["refs"])
                self.assertEqual(result.exit_code, 0)
                self.assertIn("Source checks (1 PASS, 0 FAIL, 0 UNKNOWN)", result.stdout)
                self.assertIn("sources", result.stdout)
                self.assertIn("Verified.", result.stdout)
                if terminal:
                    self.assertIn(BANNER, result.stderr)
                    self.assertIn("STATUS", result.stdout)
                    stderr_console.status.assert_called_once()
                else:
                    self.assertIn("PASS    sources: Verified.", result.stdout)
                    self.assertEqual(result.stderr, "")
                    self.assertNotIn("\x1b[", result.stdout)
                    stderr_console.status.assert_not_called()

    def test_terminal_check_table_wraps_and_keeps_details_literal(self):
        output = io.StringIO()
        console = RichConsole(file=output, force_terminal=True, color_system=None, width=60)
        checks = [Check("long check name", "FAIL", "A literal [value] followed by enough text to wrap.")]
        with patch("azethel.cli.Console", return_value=console):
            display_checks(checks, "Readiness checks")
        rendered = output.getvalue()
        self.assertIn("[value]", rendered)
        self.assertIn("FAIL", rendered)
        self.assertTrue(all(len(line) <= 60 for line in rendered.splitlines()))

    def test_reads_only_required_values_from_azd_environment(self):
        output = (
            'AZURE_LOCATION="westeurope"\n'
            'AZURE_SUBSCRIPTION_ID="11111111-1111-1111-1111-111111111111"\n'
            'AZURE_TENANT_ID="22222222-2222-2222-2222-222222222222"\n'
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
        self.assertEqual(values["AZURE_SUBSCRIPTION_ID"], "11111111-1111-1111-1111-111111111111")
        self.assertEqual(values["AZURE_TENANT_ID"], "22222222-2222-2222-2222-222222222222")
        self.assertEqual(values["POSTGRES_ADMIN_PASSWORD"], "akvs://sub/vault/POSTGRES_ADMIN_PASSWORD")
        self.assertNotIn("UNRELATED_SETTING", values)

    def test_selected_azd_context_takes_precedence_over_shell_values(self):
        with (
            patch.dict("os.environ", {
                "AZURE_SUBSCRIPTION_ID": "33333333-3333-3333-3333-333333333333",
                "AZURE_TENANT_ID": "44444444-4444-4444-4444-444444444444",
            }, clear=True),
            patch("azethel.cli.shutil.which", return_value="azd"),
            patch("azethel.cli.run", return_value=(
                'AZURE_SUBSCRIPTION_ID="11111111-1111-1111-1111-111111111111"\n'
                'AZURE_TENANT_ID="22222222-2222-2222-2222-222222222222"\n'
            )),
        ):
            values, error = azd_environment_values()
        self.assertIsNone(error)
        self.assertEqual(values["AZURE_SUBSCRIPTION_ID"], "11111111-1111-1111-1111-111111111111")
        self.assertEqual(values["AZURE_TENANT_ID"], "22222222-2222-2222-2222-222222222222")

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
            patch("azethel.cli.azd_environment_values", return_value=({}, None)),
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
        estimate.assert_called_once_with("westeurope", "Standard_D2s_v3", "GeneralPurpose")
        self.assertIn("Cost estimate", result.output)

    def test_doctor_puts_checks_before_cost_and_gives_safe_next_steps(self):
        checks = [
            Check("git", "PASS", "Installed."),
            Check("kubectl", "FAIL", "Install kubectl."),
            Check("application workloads", "FAIL", "Not implemented."),
            Check("source refs", "UNKNOWN", "Not checked."),
        ]
        with (
            patch("azethel.cli.collect_doctor_checks", return_value=checks),
            patch("azethel.cli.azd_environment_values", return_value=({}, None)),
            patch("azethel.cli.estimate_cost", return_value=["Cost estimate"]) as estimate,
        ):
            result = CliRunner().invoke(app, ["doctor"])
        self.assertEqual(result.exit_code, 1)
        self.assertIn("Readiness checks (1 PASS, 2 FAIL, 1 UNKNOWN)", result.stdout)
        estimate.assert_not_called()
        self.assertIn("Cost estimate: not run automatically; run ./azethel estimate.", result.stdout)
        self.assertIn("Install missing tools: kubectl.", result.stdout)
        self.assertIn("kubectl: https://kubernetes.io/docs/tasks/tools/", result.stdout)
        self.assertNotIn("https://git-scm.com/install/", result.stdout)
        self.assertIn("AZURE_LOCATION=westeurope (default)", result.stdout)
        self.assertIn("AZURE_AI_MODE=managed (default)", result.stdout)
        self.assertIn("./azethel doctor --check-refs", result.stdout)
        self.assertIn("do not provision or apply the overlay", result.stdout)

    def test_doctor_links_only_to_missing_tools(self):
        checks = [
            Check("git", "FAIL", "Not found."),
            Check("az", "FAIL", "Not found."),
            Check("azd", "FAIL", "Not found."),
            Check("kubectl", "PASS", "Installed."),
            Check("kubelogin", "FAIL", "Not found."),
        ]
        with (
            patch("azethel.cli.collect_doctor_checks", return_value=checks),
            patch("azethel.cli.azd_environment_values", return_value=({}, None)),
        ):
            result = CliRunner().invoke(app, ["doctor", "--check-refs"])
        self.assertEqual(result.exit_code, 1)
        self.assertIn("git: https://git-scm.com/install/", result.stdout)
        self.assertIn("az: https://learn.microsoft.com/cli/azure/install-azure-cli", result.stdout)
        self.assertIn("azd: https://aka.ms/install-azd", result.stdout)
        self.assertIn("kubelogin: https://azure.github.io/kubelogin/install.html", result.stdout)
        self.assertNotIn("https://kubernetes.io/docs/tasks/tools/", result.stdout)
        self.assertNotIn("Check Bicep CLI; installation help:", result.stdout)

    def test_doctor_links_to_bicep_help_when_version_check_fails(self):
        checks = [Check("az", "PASS", "Installed."), Check("Bicep CLI", "FAIL", "Could not check version.")]
        with (
            patch("azethel.cli.collect_doctor_checks", return_value=checks),
            patch("azethel.cli.azd_environment_values", return_value=({}, None)),
        ):
            result = CliRunner().invoke(app, ["doctor", "--check-refs"])
        self.assertEqual(result.exit_code, 1)
        self.assertIn("Check Bicep CLI; installation help:", result.stdout)
        self.assertIn("https://learn.microsoft.com/azure/azure-resource-manager/bicep/install", result.stdout)

    def test_doctor_preserves_selected_refs_in_retry_guidance(self):
        checks = [Check("ethelapp", "FAIL", "Cannot fetch ref.")]
        with (
            patch("azethel.cli.collect_doctor_checks", return_value=checks),
            patch("azethel.cli.azd_environment_values", return_value=({}, None)),
            patch("azethel.cli.estimate_cost", return_value=["Cost estimate"]),
        ):
            result = CliRunner().invoke(app, ["doctor", "--app-ref", "custom"])
        self.assertEqual(result.exit_code, 1)
        self.assertIn("rerun the same command", result.stdout)
        self.assertNotIn("Verify source refs: ./azethel doctor --check-refs", result.stdout)

    def test_doctor_estimates_when_environment_has_a_region(self):
        with (
            patch("azethel.cli.collect_doctor_checks", return_value=[Check("example", "PASS", "OK")]),
            patch("azethel.cli.azd_environment_values", return_value=({"AZURE_LOCATION": "westeurope"}, None)),
            patch("azethel.cli.estimate_cost", return_value=["Cost estimate"]) as estimate,
        ):
            result = CliRunner().invoke(app, ["doctor", "--check-refs"])
        self.assertEqual(result.exit_code, 0)
        estimate.assert_called_once_with("westeurope", "Standard_D2s_v3", "GeneralPurpose")
        self.assertIn("Cost estimate", result.stdout)
        self.assertNotIn("no application region selected", result.stdout)

    def test_estimate_uses_environment_region_by_default(self):
        with (
            patch("azethel.cli.azd_environment_values", return_value=({"AZURE_LOCATION": "westeurope"}, None)),
            patch("azethel.cli.estimate_cost", return_value=["Cost estimate"]) as estimate,
        ):
            result = CliRunner().invoke(app, ["estimate"])
        self.assertEqual(result.exit_code, 0)
        estimate.assert_called_once_with("westeurope", "Standard_D2s_v3", "GeneralPurpose")
        self.assertIn("AZURE_LOCATION=westeurope (environment)", result.stdout)
        self.assertIn("Cost estimate", result.output)

    def test_estimate_uses_defaults_when_environment_is_empty(self):
        with (
            patch("azethel.cli.azd_environment_values", return_value=({}, None)),
            patch("azethel.cli.estimate_cost", return_value=["Cost estimate"]) as estimate,
        ):
            result = CliRunner().invoke(app, ["estimate"])
        self.assertEqual(result.exit_code, 0)
        estimate.assert_called_once_with("westeurope", "Standard_D2s_v3", "GeneralPurpose")
        self.assertIn("AZURE_LOCATION=westeurope (default)", result.stdout)

    def test_estimate_options_override_environment(self):
        environment = {"AZURE_LOCATION": "northeurope", "POSTGRES_SKU_NAME": "Standard_D4s_v3"}
        with (
            patch("azethel.cli.azd_environment_values", return_value=(environment, None)),
            patch("azethel.cli.estimate_cost", return_value=["Cost estimate"]) as estimate,
        ):
            result = CliRunner().invoke(app, [
                "estimate", "--location", "westeurope", "--postgres-sku-name", "Standard_D2s_v3",
            ])
        self.assertEqual(result.exit_code, 0)
        estimate.assert_called_once_with("westeurope", "Standard_D2s_v3", "GeneralPurpose")
        self.assertIn("POSTGRES_SKU_NAME=Standard_D2s_v3 (option)", result.stdout)

    def test_empty_region_option_does_not_silently_use_default(self):
        with (
            patch("azethel.cli.azd_environment_values", return_value=({}, None)),
            patch("azethel.cli.estimate_cost", return_value=["No prices"]) as estimate,
        ):
            result = CliRunner().invoke(app, ["estimate", "--location", ""])
        self.assertIn("AZURE_LOCATION= (option)", result.stdout)
        estimate.assert_called_once_with("", "Standard_D2s_v3", "GeneralPurpose")

    def test_doctor_checks_defaults_without_claiming_unverified_readiness(self):
        root = Path(__file__).resolve().parents[1]
        with (
            patch("azethel.cli.project_root", return_value=root),
            patch("azethel.cli.shutil.which", return_value=None),
        ):
            checks = collect_doctor_checks(environment_values=({}, None))
        checks_by_name = {check.name: check for check in checks}
        self.assertIn("westeurope", checks_by_name["application region"].detail)
        self.assertIn("westeurope", checks_by_name["AI region"].detail)
        self.assertIn("1.36", checks_by_name["AKS Kubernetes version"].detail)
        self.assertIn("16", checks_by_name["PostgreSQL version"].detail)
        self.assertIn("Standard_D2s_v3", checks_by_name["PostgreSQL SKU"].detail)
        self.assertIn("GeneralPurpose", checks_by_name["PostgreSQL SKU tier"].detail)
        self.assertIn("managed", checks_by_name["AI mode"].detail)
        self.assertEqual(checks_by_name["AI model/SKU/quota"].status, "UNKNOWN")
        self.assertEqual(checks_by_name["application workloads"].status, "FAIL")

    def test_doctor_checks_resolved_defaults_and_honors_overrides(self):
        root = Path(__file__).resolve().parents[1]
        environment = {
            "AZURE_LOCATION": "northeurope",
            "AZURE_AI_MODE": "existing",
            "POSTGRES_SKU_NAME": "Standard_D4s_v3",
        }
        with (
            patch("azethel.cli.project_root", return_value=root),
            patch("azethel.cli.shutil.which", return_value=None),
            patch("azethel.cli.live_checks", return_value=[]) as live,
        ):
            checks = collect_doctor_checks(
                check_azure=True, location="westeurope", postgres_version="17",
                environment_values=(environment, None),
            )
        self.assertEqual(live.call_args.args[:6], (
            "westeurope", False, "1.36", "17", "Standard_D4s_v3", "GeneralPurpose",
        ))
        self.assertEqual(next(c for c in checks if c.name == "AI mode").detail.split()[0], "existing")
        self.assertEqual(next(c for c in checks if c.name == "application workloads").status, "FAIL")
        self.assertEqual(next(c for c in checks if c.name == "AI endpoint and deployments").status, "UNKNOWN")

    def test_doctor_displays_setting_sources_and_passes_same_environment_to_checks(self):
        environment = {"AZURE_LOCATION": "northeurope", "AZURE_AI_MODE": "existing"}
        with (
            patch("azethel.cli.azd_environment_values", return_value=(environment, None)) as get_environment,
            patch("azethel.cli.collect_doctor_checks", return_value=[]) as collect,
            patch("azethel.cli.estimate_cost", return_value=["Cost estimate"]),
        ):
            result = CliRunner().invoke(app, ["doctor", "--location", "westeurope", "--check-refs"])
        self.assertEqual(result.exit_code, 0)
        self.assertIn("AZURE_LOCATION=westeurope (option)", result.stdout)
        self.assertIn("AZURE_AI_MODE=existing (environment)", result.stdout)
        self.assertIn("AKS_KUBERNETES_VERSION=1.36 (default)", result.stdout)
        self.assertEqual(collect.call_args.kwargs["environment_values"], (environment, None))
        get_environment.assert_called_once()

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
        self.assertIn("rerun this command", result.output)
        self.assertEqual([call.args[1] for call in resolve.call_args_list], ["invalid", "valid"])

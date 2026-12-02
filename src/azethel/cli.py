import json
import os
import re
import shutil
import subprocess
from contextlib import AbstractContextManager, nullcontext
from pathlib import Path
from typing import Annotated

import typer
from rich.console import Console

from .sources import SOURCES, CheckError, run, resolve
from .preflight import Check, configuration_checks, live_checks, regions
from .cost import estimate_cost

BANNER = """ ###  ##### #####  ###  #   #  ###  #
#   #    #  #       #    #   # #   # #
#####   #   ####    #    ##### ##### #
#   #  #    #       #    #   # #     #
#   # ##### #####  ###    #   #  ###  #####"""

app = typer.Typer(
    no_args_is_help=True, add_completion=False,
    help=f"\b\n{BANNER}\n\nCheck readiness, estimate costs, and use Azure tools from one CLI.",
    epilog="Examples: azethel doctor | azethel az account show | azethel azd env list",
)


@app.callback()
def main(context: typer.Context) -> None:
    if context.invoked_subcommand not in {"az", "azd"} and Console(stderr=True).is_terminal:
        typer.echo(BANNER, err=True)


def working(message: str) -> AbstractContextManager:
    console = Console(stderr=True)
    if console.is_terminal:
        return console.status(message, spinner="line")
    return nullcontext()


def forward(tool: str, arguments: list[str]) -> None:
    executable = shutil.which(tool)
    if executable is None:
        typer.echo(f"FAIL {tool}: Install {tool} and ensure it is on PATH, then rerun.", err=True)
        raise typer.Exit(127)
    try:
        completed = subprocess.run([executable, *arguments], check=False)
    except OSError as error:
        typer.echo(f"FAIL {tool}: Could not start the tool: {error.strerror or type(error).__name__}.", err=True)
        raise typer.Exit(126) from error
    except KeyboardInterrupt:
        typer.echo(f"Interrupted {tool}.", err=True)
        raise typer.Exit(130) from None
    code = completed.returncode
    raise typer.Exit(code if code >= 0 else 128 - code)


@app.command(
    "az", add_help_option=False,
    context_settings={"allow_extra_args": True, "ignore_unknown_options": True,
                      "allow_interspersed_args": False},
)
def azure_cli(context: typer.Context) -> None:
    """Run Azure CLI unchanged, including login, account, AKS, and ACR commands."""
    forward("az", context.args)


@app.command(
    "azd", add_help_option=False,
    context_settings={"allow_extra_args": True, "ignore_unknown_options": True,
                      "allow_interspersed_args": False},
)
def azure_developer_cli(context: typer.Context) -> None:
    """Run Azure Developer CLI unchanged, including auth, env, provision, and down."""
    forward("azd", context.args)


def project_root() -> Path:
    current = Path.cwd()
    for folder in (current, *current.parents):
        if (folder / ".azure" / "deployment-plan.md").is_file():
            return folder
    raise CheckError("Run from the azEthel checkout.")


def report(checks: list[Check]) -> None:
    for check in checks:
        typer.echo(f"{check.status:7} {check.name}: {check.detail}")
    if any(check.status != "PASS" for check in checks):
        raise typer.Exit(1)


def source_checks(app_ref: str | None, flow_ref: str | None) -> list[Check]:
    result = []
    for source, ref in zip(SOURCES, (app_ref, flow_ref), strict=True):
        try:
            commit = resolve(source, ref)
        except CheckError as error:
            result.append(Check(source.name, "FAIL", str(error)))
        else:
            result.append(Check(source.name, "PASS", commit))
    return result


def display_cost(
    location: str | None,
    postgres_sku_name: str | None = None,
    postgres_sku_tier: str | None = None,
) -> None:
    with working("Looking up current Azure retail prices..."):
        lines = estimate_cost(location, postgres_sku_name, postgres_sku_tier)
    for line in lines:
        typer.echo(line)


def azd_environment_values() -> tuple[dict[str, str], str | None]:
    names = {
        "AZURE_ENV_NAME", "AZURE_LOCATION", "AZURE_AI_LOCATION",
        "AZURE_SUBSCRIPTION_ID", "AZURE_TENANT_ID",
        "AKS_KUBERNETES_VERSION", "POSTGRES_VERSION", "POSTGRES_SKU_NAME",
        "POSTGRES_SKU_TIER", "AZURE_AI_MODE", "PROVISION_POSTGRES",
        "POSTGRES_ADMIN_PASSWORD",
    }
    azd_available = shutil.which("azd") is not None
    values = {
        name: os.environ[name] for name in names
        if name in os.environ and not (azd_available and name in {"AZURE_SUBSCRIPTION_ID", "AZURE_TENANT_ID"})
    }
    if names.issubset(values) or not azd_available:
        return values, None
    try:
        output = run(["azd", "env", "get-values"], timeout=20)
    except CheckError as error:
        return values, str(error)
    for line in output.splitlines():
        key, separator, raw = line.partition("=")
        if not separator or key not in names:
            continue
        if key in values and key not in {"AZURE_SUBSCRIPTION_ID", "AZURE_TENANT_ID"}:
            continue
        raw = raw.strip()
        try:
            decoded = json.loads(raw)
        except json.JSONDecodeError:
            decoded = raw.strip("'")
        if isinstance(decoded, str):
            values[key] = decoded
    return values, None


@app.command()
def refs(
    app_ref: Annotated[str | None, typer.Option(help="App branch, tag or full commit SHA.")] = None,
    flow_ref: Annotated[str | None, typer.Option(help="Flow branch, tag or full commit SHA.")] = None,
) -> None:
    """Fetch and verify App and Flow source refs without building or deploying."""
    with working("Fetching and verifying App and Flow source refs..."):
        checks = source_checks(app_ref, flow_ref)
    report(checks)


@app.command()
def estimate(
    location: Annotated[str | None, typer.Option(help="Application Azure region.")] = None,
    postgres_sku_name: Annotated[str | None, typer.Option(help="Explicit PostgreSQL SKU to price.")] = None,
    postgres_sku_tier: Annotated[str | None, typer.Option(help="Explicit PostgreSQL tier to price.")] = None,
) -> None:
    """Show the currently available monthly Azure retail cost estimate."""
    with working("Reading the selected azd environment..."):
        environment, error = azd_environment_values()
    if error:
        typer.echo(f"UNKNOWN azd environment: {error}")
    display_cost(
        location or environment.get("AZURE_LOCATION"),
        postgres_sku_name or environment.get("POSTGRES_SKU_NAME"),
        postgres_sku_tier or environment.get("POSTGRES_SKU_TIER"),
    )


@app.command()
def doctor(
    check_refs: Annotated[bool, typer.Option("--check-refs", help="Verify sources over Git.")] = False,
    app_ref: Annotated[str | None, typer.Option(help="App branch, tag or full commit SHA.")] = None,
    flow_ref: Annotated[str | None, typer.Option(help="Flow branch, tag or full commit SHA.")] = None,
    check_azure: Annotated[bool, typer.Option("--check-azure", help="Run read-only checks against Azure CLI context and azd targets.")] = False,
    location: Annotated[str | None, typer.Option(help="Explicit application Azure region.")] = None,
    ai_location: Annotated[str | None, typer.Option("--ai-location", help="Explicit AI Azure region.")] = None,
    managed_domain: Annotated[bool, typer.Option("--managed-domain", help="Check managed-domain preview registration; does not opt in or register it.")] = False,
    kubernetes_version: Annotated[str | None, typer.Option("--kubernetes-version", help="Explicit AKS Kubernetes major.minor version.")] = None,
    postgres_version: Annotated[str | None, typer.Option("--postgres-version", help="Explicit PostgreSQL major version.")] = None,
    postgres_sku_name: Annotated[str | None, typer.Option("--postgres-sku-name", help="Explicit PostgreSQL compute SKU.")] = None,
    postgres_sku_tier: Annotated[str | None, typer.Option("--postgres-sku-tier", help="Explicit PostgreSQL SKU tier.")] = None,
    ai_mode: Annotated[str | None, typer.Option("--ai-mode", help="AI mode: managed, existing, or disabled.")] = None,
) -> None:
    """Check local deployment readiness without changing Azure or project state."""
    with working("Checking tools, configuration, and requested readiness gates..."):
        checks = collect_doctor_checks(
            check_refs=check_refs, app_ref=app_ref, flow_ref=flow_ref, check_azure=check_azure,
            location=location, ai_location=ai_location, managed_domain=managed_domain,
            kubernetes_version=kubernetes_version, postgres_version=postgres_version,
            postgres_sku_name=postgres_sku_name, postgres_sku_tier=postgres_sku_tier, ai_mode=ai_mode,
        )
    with working("Reading cost-estimate settings..."):
        environment, _ = azd_environment_values()
    display_cost(
        location or environment.get("AZURE_LOCATION"),
        postgres_sku_name or environment.get("POSTGRES_SKU_NAME"),
        postgres_sku_tier or environment.get("POSTGRES_SKU_TIER"),
    )
    report(checks)


def collect_doctor_checks(
    check_refs: bool = False,
    app_ref: str | None = None,
    flow_ref: str | None = None,
    check_azure: bool = False,
    location: str | None = None,
    ai_location: str | None = None,
    managed_domain: bool = False,
    kubernetes_version: str | None = None,
    postgres_version: str | None = None,
    postgres_sku_name: str | None = None,
    postgres_sku_tier: str | None = None,
    ai_mode: str | None = None,
) -> list[Check]:
    environment, environment_error = azd_environment_values()
    location = location or environment.get("AZURE_LOCATION")
    ai_location = ai_location or environment.get("AZURE_AI_LOCATION")
    kubernetes_version = kubernetes_version or environment.get("AKS_KUBERNETES_VERSION")
    postgres_version = postgres_version or environment.get("POSTGRES_VERSION")
    postgres_sku_name = postgres_sku_name or environment.get("POSTGRES_SKU_NAME")
    postgres_sku_tier = postgres_sku_tier or environment.get("POSTGRES_SKU_TIER")
    ai_mode = ai_mode or environment.get("AZURE_AI_MODE")
    checks = []
    if environment_error:
        checks.append(Check("azd environment", "UNKNOWN",
                            f"Cannot read the selected azd environment: {environment_error}"))
    for name in ("git", "az", "azd", "kubectl", "kubelogin"):
        available = shutil.which(name)
        checks.append(Check(name, "PASS" if available else "FAIL", available or f"Install {name} and rerun."))

    if shutil.which("azd"):
        try:
            azd_version = run(["azd", "version"], timeout=20)
        except CheckError as error:
            checks.append(Check("azd version", "FAIL", str(error)))
        else:
            checks.append(Check("azd version", "PASS", azd_version))

    if shutil.which("kubelogin"):
        try:
            kubelogin_version = run(["kubelogin", "--version"], timeout=20)
        except CheckError as error:
            checks.append(Check("kubelogin version", "FAIL", str(error)))
        else:
            checks.append(Check("kubelogin version", "PASS", kubelogin_version))

    kustomize = shutil.which("kustomize")
    kubectl = shutil.which("kubectl")
    if kustomize:
        kustomize_command = ["kustomize", "build"]
    elif kubectl:
        kustomize_command = ["kubectl", "kustomize"]
    else:
        kustomize_command = []

    if shutil.which("az"):
        try:
            raw = run(["az", "version", "--output", "json"], timeout=20)
            try:
                details = json.loads(raw)
            except json.JSONDecodeError as error:
                raise CheckError("Azure CLI did not return valid JSON from az version.") from error
            version = details.get("azure-cli") if isinstance(details, dict) else None
            if not isinstance(version, str):
                raise CheckError("Azure CLI did not report its version.")
            match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", version)
            if match is None or tuple(map(int, match.groups())) < (2, 86, 0):
                raise CheckError(f"Expected Azure CLI >= 2.86.0; got {version or 'no version'}.")
        except CheckError as error:
            checks.append(Check("Azure CLI version", "FAIL", str(error)))
        else:
            checks.append(Check("Azure CLI version", "PASS", version))
        try:
            bicep_version = run(["az", "bicep", "version"], timeout=30)
        except CheckError as error:
            checks.append(Check("Bicep CLI", "FAIL", f"Install or update Bicep with az bicep install. {error}"))
        else:
            checks.append(Check("Bicep CLI", "PASS", bicep_version))
        try:
            run(["az", "acr", "build", "--help"], timeout=20)
        except CheckError as error:
            checks.append(Check("ACR Tasks build command", "FAIL", str(error)))
        else:
            checks.append(Check("ACR Tasks build command", "PASS", "Azure CLI exposes az acr build."))
        checks.append(Check("ACR Tasks eligibility", "UNKNOWN",
                            "Subscription permissions, regional build availability, and task quotas are not verified."))

    try:
        root = project_root()
    except CheckError as error:
        checks.append(Check("project", "FAIL", str(error)))
    else:
        expected = (
            "azure.yaml", "infra/main.bicep", "infra/main.parameters.json",
            "k8s/base/kustomization.yaml", "k8s/overlays/azure-demo/kustomization.yaml",
        )
        missing = [path for path in expected if not (root / path).is_file()]
        checks.append(Check(
            "project", "FAIL" if missing else "PASS",
            f"Missing: {', '.join(missing)}" if missing else "Required deployment files present.",
        ))
        checks.append(Check(
            "application workloads", "FAIL",
            "EthelApp/EthelFlow Deployments, Services, probes, bootstrap Jobs, NetworkPolicies, Gateway and HTTPRoute are not available.",
        ))
        region_checks = regions(root, location, ai_location)
        checks.extend(region_checks)
        if shutil.which("az"):
            try:
                run(["az", "bicep", "build", "--file", str(root / "infra" / "main.bicep"),
                     "--stdout"], timeout=60)
            except CheckError as error:
                checks.append(Check("Bicep template", "FAIL", str(error)))
            else:
                checks.append(Check("Bicep template", "PASS", "The main template and referenced modules compile."))
        if not kustomize_command:
            checks.append(Check("Kustomize", "FAIL", "Install kustomize or kubectl to render the overlay."))
        else:
            try:
                run([*kustomize_command, str(root / "k8s" / "overlays" / "azure-demo")], timeout=30)
            except CheckError as error:
                checks.append(Check("Kustomize", "FAIL", str(error)))
            else:
                checks.append(Check("Kustomize", "PASS", "The Azure demo overlay renders."))
        if kubectl and kubernetes_version:
            try:
                client = json.loads(run(["kubectl", "version", "--client", "-o", "json"], timeout=20))
                client_version = client.get("clientVersion") if isinstance(client, dict) else None
                minor_raw = client_version.get("minor") if isinstance(client_version, dict) else None
                minor_match = re.match(r"\d+", str(minor_raw))
                minor = int(minor_match.group()) if minor_match else None
                target_match = re.fullmatch(r"1\.(\d{2})(?:\.\d+)?", kubernetes_version)
                if target_match is None:
                    raise CheckError("Select a valid AKS Kubernetes version before checking client compatibility.")
                target_minor = int(target_match.group(1))
                if minor is None:
                    raise CheckError("kubectl did not report a valid client minor version.")
                difference = abs(minor - target_minor)
                status = "PASS" if difference <= 1 else "FAIL"
                checks.append(Check("kubectl version", status,
                                    f"Client minor {minor}; target minor {target_minor}. Kubernetes clients more than one minor away are unsupported."))
            except (CheckError, json.JSONDecodeError, ValueError, AttributeError) as error:
                checks.append(Check("kubectl version", "UNKNOWN", f"Cannot verify client compatibility: {error}"))
        elif kubectl:
            checks.append(Check("kubectl version", "UNKNOWN",
                                "Select an AKS version to check kubectl minor-version compatibility."))

    checks.extend(configuration_checks(
        kubernetes_version, postgres_version, postgres_sku_name, postgres_sku_tier, ai_mode,
        environment.get("PROVISION_POSTGRES"), environment.get("POSTGRES_ADMIN_PASSWORD"),
    ))

    if check_refs or app_ref is not None or flow_ref is not None:
        checks.extend(source_checks(app_ref, flow_ref))
    else:
        checks.append(Check("source refs", "UNKNOWN", "Run doctor --check-refs to verify both selected sources."))
    if check_azure:
        permitted_location = location if any(c.name == "application region" and c.status == "PASS"
                                              for c in checks) else None
        checks.extend(live_checks(
            permitted_location, managed_domain, kubernetes_version,
            postgres_version, postgres_sku_name, postgres_sku_tier,
            azd_subscription_id=environment.get("AZURE_SUBSCRIPTION_ID")
            if not environment_error and shutil.which("azd") else None,
            azd_tenant_id=environment.get("AZURE_TENANT_ID")
            if not environment_error and shutil.which("azd") else None,
        ))
    checks.append(Check("Azure readiness", "UNKNOWN",
                        "Full permissions, services, configuration, model compatibility, network quota, "
                        "system/surge headroom and live capacity are not verified."))
    return checks

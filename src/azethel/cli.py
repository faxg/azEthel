import json
import re
import shutil
from dataclasses import dataclass
from pathlib import Path
from typing import Annotated

import typer

from .sources import SOURCES, CheckError, run, resolve

app = typer.Typer(no_args_is_help=True, add_completion=False)


@dataclass(frozen=True)
class Check:
    name: str
    status: str
    detail: str


def project_root() -> Path:
    current = Path.cwd()
    for folder in (current, *current.parents):
        if (folder / ".azure" / "deployment-plan.md").is_file():
            return folder
    raise CheckError("Run from the azEthel checkout.")


def report(checks: list[Check]) -> None:
    for check in checks:
        typer.echo(f"{check.status:7} {check.name}: {check.detail}")
    if any(check.status == "FAIL" for check in checks):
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


@app.command()
def refs(
    app_ref: Annotated[str | None, typer.Option(help="App branch, tag or full commit SHA.")] = None,
    flow_ref: Annotated[str | None, typer.Option(help="Flow branch, tag or full commit SHA.")] = None,
) -> None:
    """Fetch and verify App and Flow source refs without building or deploying."""
    report(source_checks(app_ref, flow_ref))


@app.command()
def doctor(
    check_refs: Annotated[bool, typer.Option("--check-refs", help="Verify sources over Git.")] = False,
    app_ref: Annotated[str | None, typer.Option(help="App branch, tag or full commit SHA.")] = None,
    flow_ref: Annotated[str | None, typer.Option(help="Flow branch, tag or full commit SHA.")] = None,
) -> None:
    """Check local deployment readiness without changing Azure or project state."""
    checks = []
    for name in ("git", "az", "azd", "kubectl", "kubelogin"):
        available = shutil.which(name)
        checks.append(Check(name, "PASS" if available else "FAIL", available or f"Install {name} and rerun."))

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
        root = project_root()
    except CheckError as error:
        checks.append(Check("project", "FAIL", str(error)))
    else:
        expected = ("azure.yaml", "infra/main.bicep", "k8s/overlays/azure-demo/kustomization.yaml")
        missing = [path for path in expected if not (root / path).is_file()]
        checks.append(Check(
            "project", "FAIL" if missing else "PASS",
            f"Missing: {', '.join(missing)}" if missing else "Required deployment files present.",
        ))

    if check_refs or app_ref is not None or flow_ref is not None:
        checks.extend(source_checks(app_ref, flow_ref))
    checks.append(Check("Azure readiness", "UNKNOWN", "Subscription, quota, and live capacity were not checked."))
    report(checks)

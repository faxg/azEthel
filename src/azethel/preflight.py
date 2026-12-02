import json
import re
from dataclasses import dataclass
from pathlib import Path

from .sources import CheckError, run


@dataclass(frozen=True)
class Check:
    name: str
    status: str
    detail: str


PROVIDERS = (
    "Microsoft.Authorization", "Microsoft.Compute", "Microsoft.ContainerRegistry",
    "Microsoft.ContainerService", "Microsoft.CognitiveServices", "Microsoft.DBforPostgreSQL",
    "Microsoft.Insights", "Microsoft.KeyVault", "Microsoft.ManagedIdentity", "Microsoft.Network",
    "Microsoft.OperationalInsights", "Microsoft.Storage",
)


def azure_json(args: list[str]) -> object:
    try:
        return json.loads(run(["az", *args, "--output", "json", "--only-show-errors"], timeout=90))
    except json.JSONDecodeError as error:
        raise CheckError("Azure CLI returned invalid JSON.") from error


def regions(root: Path, location: str | None, ai_location: str | None) -> list[Check]:
    path = root / "config" / "eu-data-boundary-regions.txt"
    try:
        allowed = {line.strip() for line in path.read_text(encoding="utf-8").splitlines()
                   if line.strip() and not line.lstrip().startswith("#")}
    except OSError as error:
        return [Check("regions", "FAIL", f"Cannot read region policy: {error.strerror or error}.")]
    checks = []
    for label, value, option in (("application region", location, "--location"),
                                 ("AI region", ai_location, "--ai-location")):
        if not value:
            checks.append(Check(label, "UNKNOWN", f"Select a region with {option}."))
        elif value not in allowed:
            checks.append(Check(label, "FAIL", f"{value!r} is not in the checked-in EU policy."))
        else:
            checks.append(Check(label, "PASS", f"{value} is in the policy; service availability is not established."))
    return checks


def sku_check(value: object, location: str) -> Check:
    if not isinstance(value, list):
        return Check("app node SKU", "UNKNOWN", "Unexpected SKU response; inspect az vm list-skus.")
    skus = [x for x in value if isinstance(x, dict)
            and str(x.get("name", "")).lower() == "standard_d8as_v5"
            and x.get("resourceType") == "virtualMachines"]
    if not skus:
        return Check("app node SKU", "FAIL", f"Standard_D8as_v5 was not listed in {location}.")
    restrictions = skus[0].get("restrictions")
    if not isinstance(restrictions, list):
        return Check("app node SKU", "UNKNOWN", "SKU restrictions were not returned.")
    if restrictions:
        if any(isinstance(item, dict) and item.get("type") == "Location" for item in restrictions):
            return Check("app node SKU", "FAIL", f"Standard_D8as_v5 is restricted in {location}; inspect az vm list-skus --all.")
        return Check("app node SKU", "UNKNOWN", "SKU has restrictions; inspect az vm list-skus --all, including zones.")
    return Check("app node SKU", "PASS", "Listed without subscription restrictions; allocation is not guaranteed.")


def quota_checks(value: object, family: str | None) -> list[Check]:
    if not isinstance(value, list):
        return [Check("compute quota", "UNKNOWN", "Unexpected usage response; inspect az vm list-usage.")]
    results = []
    for label, key in (("regional vCPU quota", "cores"), ("app VM family vCPU quota", family)):
        if not key:
            results.append(Check(label, "UNKNOWN", "SKU family not returned by Azure."))
            continue
        rows = [item for item in value if isinstance(item, dict)
                and isinstance(item.get("name"), dict)
                and str(item["name"].get("value", "")).lower() == key.lower()]
        if len(rows) != 1 or not all(isinstance(rows[0].get(k), (int, float))
                                     and not isinstance(rows[0].get(k), bool)
                                     for k in ("limit", "currentValue")):
            results.append(Check(label, "UNKNOWN", "Quota usage is unavailable or ambiguous."))
            continue
        remaining = rows[0]["limit"] - rows[0]["currentValue"]
        status = "PASS" if remaining >= 8 else "FAIL"
        results.append(Check(label, status, f"{remaining:g} vCPUs available; one app node needs 8. "
                             "System, gateway and surge headroom is additional and unverified."))
    return results


def live_checks(location: str | None, preview: bool) -> list[Check]:
    checks = []
    try:
        account = azure_json(["account", "show"])
    except CheckError as error:
        return [Check("Azure context", "UNKNOWN", f"Cannot inspect Azure CLI context: {error} Run az login and select a subscription.")]
    if not isinstance(account, dict) or not re.fullmatch(r"[0-9a-fA-F-]{36}", str(account.get("id", ""))):
        return [Check("Azure context", "UNKNOWN", "Azure CLI did not return a valid active subscription.")]
    if account.get("state") != "Enabled":
        return [Check("Azure context", "FAIL", "The active Azure subscription is not enabled.")]
    subscription = account["id"]
    checks.append(Check("Azure context", "PASS", "An enabled Azure CLI subscription is selected; azd context and permissions are not verified."))
    try:
        providers = azure_json(["provider", "list", "--subscription", subscription])
        if not isinstance(providers, list):
            raise CheckError("Unexpected provider response.")
        states = {p.get("namespace"): p.get("registrationState") for p in providers if isinstance(p, dict)}
        for provider in PROVIDERS:
            state = states.get(provider)
            if state == "Registered":
                checks.append(Check(provider, "PASS", "Registered."))
            elif state is None:
                checks.append(Check(provider, "UNKNOWN", "Registration state unavailable."))
            else:
                checks.append(Check(provider, "FAIL", f"Registration state is {state}; request registration explicitly."))
    except CheckError as error:
        checks.append(Check("providers", "UNKNOWN", f"Cannot query provider registrations: {error}"))
    if preview:
        try:
            feature = azure_json(["feature", "show", "--namespace", "Microsoft.ContainerService",
                                  "--name", "DefaultDomainPreview", "--subscription", subscription])
            properties = feature.get("properties") if isinstance(feature, dict) else None
            state = properties.get("state") if isinstance(properties, dict) else None
            status = "PASS" if state == "Registered" else "FAIL" if isinstance(state, str) else "UNKNOWN"
            checks.append(Check("managed domain feature", status, f"Registration: {state or 'unavailable'}; no registration was changed."))
        except CheckError as error:
            checks.append(Check("managed domain feature", "UNKNOWN", f"Cannot query preview registration: {error}"))
        checks.append(Check("managed domain prerequisites", "UNKNOWN",
                            "Verify preview consent, supported region, aks-preview extension, Gateway and add-on configuration."))
    if location:
        try:
            skus = azure_json(["vm", "list-skus", "--location", location, "--size", "Standard_D8as_v5",
                               "--resource-type", "virtualMachines", "--all", "--subscription", subscription])
            checks.append(sku_check(skus, location))
            matching = [x for x in skus if isinstance(x, dict)
                        and str(x.get("name", "")).lower() == "standard_d8as_v5"] if isinstance(skus, list) else []
            family = matching[0].get("family") if len(matching) == 1 else None
        except CheckError as error:
            family = None
            checks.append(Check("app node SKU", "UNKNOWN", f"Cannot query SKU: {error}"))
        try:
            azure_json(["quota", "list", "--scope", f"/subscriptions/{subscription}/providers/Microsoft.Compute/locations/{location}"])
            checks.append(Check("quota API", "PASS", "Compute quota limits query succeeded; usage checked separately."))
        except CheckError as error:
            checks.append(Check("quota API", "UNKNOWN", f"Cannot query compute quota limits: {error}"))
        try:
            checks.extend(quota_checks(azure_json(["vm", "list-usage", "--location", location,
                                                   "--subscription", subscription]), family))
        except CheckError as error:
            checks.append(Check("compute quota", "UNKNOWN", f"Cannot query vCPU usage: {error}"))
    return checks

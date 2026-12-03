import json
import os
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
    "Microsoft.OperationalInsights", "Microsoft.PolicyInsights", "Microsoft.Storage",
)
GUID_PATTERN = re.compile(
    r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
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


def configuration_checks(
    kubernetes_version: str | None,
    postgres_version: str | None,
    postgres_sku_name: str | None,
    postgres_sku_tier: str | None,
    ai_mode: str | None,
    provision_postgres: str | None = None,
    postgres_admin_password_ref: str | None = None,
) -> list[Check]:
    checks = []
    for label, value, pattern in (
        ("AKS Kubernetes version", kubernetes_version, r"1\.\d{2}(?:\.\d+)?"),
        ("PostgreSQL version", postgres_version, r"\d{2}"),
        ("PostgreSQL SKU", postgres_sku_name, r"[A-Za-z0-9_]+"),
    ):
        if not value:
            checks.append(Check(label, "UNKNOWN", "Select an explicit value; no fallback is applied."))
        elif not re.fullmatch(pattern, value):
            checks.append(Check(label, "FAIL", f"Invalid value {value!r}."))
        else:
            checks.append(Check(label, "PASS", f"{value} selected; regional support is not established."))
    if postgres_sku_tier not in {"Burstable", "GeneralPurpose", "MemoryOptimized"}:
        checks.append(Check("PostgreSQL SKU tier", "FAIL" if postgres_sku_tier else "UNKNOWN",
                            "Choose Burstable, GeneralPurpose, or MemoryOptimized explicitly."))
    else:
        checks.append(Check("PostgreSQL SKU tier", "PASS", f"{postgres_sku_tier} selected; regional support is not established."))
    if ai_mode not in {"managed", "existing", "disabled"}:
        checks.append(Check("AI mode", "FAIL" if ai_mode else "UNKNOWN",
                            "Choose managed, existing, or disabled explicitly."))
    else:
        checks.append(Check("AI mode", "PASS", f"{ai_mode} mode selected; model and configuration compatibility remain unverified."))
        if ai_mode == "existing":
            checks.append(Check("AI endpoint and deployments", "UNKNOWN",
                                "Explicit compatible embeddings and reasoning deployment names are not verified."))
        elif ai_mode == "managed":
            checks.append(Check("AI model/SKU/quota", "UNKNOWN",
                                "Required embedding and explicitly selected reasoning model/SKU/quota are not verified."))
        else:
            checks.append(Check("AI disabled compatibility", "UNKNOWN",
                                "Selected App/Flow configuration has not been proven to avoid model calls."))
    checks.append(Check("Application configuration", "UNKNOWN",
                        "No verified installation model catalog, derivation registry, OIDC, or bootstrap config is present."))
    checks.append(Check("source image builds", "UNKNOWN",
                        "Ref/build-contract markers are checked, but clean ACR image builds and immutable digests are not verified."))
    checks.append(Check("database roles and DSNs", "UNKNOWN",
                        "Separate App/Flow runtime and migration roles, grants, and DSN handoff are not implemented."))
    checks.append(Check("public hostname and TLS", "UNKNOWN",
                        "No customer hostname/certificate or explicitly opted-in managed-domain configuration is present."))
    provision_postgres = (provision_postgres or os.environ.get("PROVISION_POSTGRES", "")).strip().lower()
    password_reference = (postgres_admin_password_ref or os.environ.get("POSTGRES_ADMIN_PASSWORD", "")).strip()
    if provision_postgres not in {"true", "false"}:
        checks.append(Check("PostgreSQL provisioning phase", "UNKNOWN",
                            "Set PROVISION_POSTGRES=false for the initial Key Vault/AKS phase, then true after storing the administrator secret with azd env set-secret."))
    elif provision_postgres == "false":
        checks.append(Check("PostgreSQL administrator secret", "PASS",
                            "PostgreSQL is deferred until the Key Vault secret bootstrap phase."))
    elif re.fullmatch(r"akvs://[^/\s]+/[^/\s]+/[^/\s]+", password_reference):
        checks.append(Check("PostgreSQL administrator secret", "PASS",
                            "An azd Key Vault secret reference is present; its value and deployment permission are not inspected."))
    elif password_reference:
        checks.append(Check("PostgreSQL administrator secret", "FAIL",
                            "POSTGRES_ADMIN_PASSWORD must be an azd Key Vault reference, not a local plaintext value."))
    else:
        checks.append(Check("PostgreSQL administrator secret", "FAIL",
                            "Create the Key Vault secret with azd env set-secret before enabling PostgreSQL provisioning."))
    return checks


def sku_check(value: object, location: str) -> Check:
    if not isinstance(value, list):
        return Check("app node SKU", "UNKNOWN", "Unexpected SKU response; inspect az vm list-skus.")
    if value and not any(isinstance(item, dict) and "name" in item and "resourceType" in item
                         for item in value):
        return Check("app node SKU", "UNKNOWN", "SKU response did not contain the expected name and resource type fields.")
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
        if not isinstance(key, str) or not key:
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


def postgres_sku_check(value: object, sku_name: str | None, sku_tier: str | None,
                       location: str) -> Check:
    rows = value.get("value") if isinstance(value, dict) else value
    if not isinstance(rows, list):
        return Check("PostgreSQL SKU", "UNKNOWN", "Unexpected SKU response; inspect az postgres flexible-server list-skus.")
    if rows and not any(isinstance(row, dict) and "name" in row for row in rows):
        return Check("PostgreSQL SKU", "UNKNOWN", "SKU response did not contain the expected name field.")
    if not sku_name or not sku_tier:
        return Check("PostgreSQL SKU", "UNKNOWN", "Select an explicit PostgreSQL SKU and tier before checking regional availability.")
    sku_rows = [
        row for row in rows
        if isinstance(row, dict)
        and str(row.get("name", "")).casefold() == sku_name.casefold()
    ]
    if not sku_rows:
        return Check("PostgreSQL SKU", "FAIL", f"{sku_name} ({sku_tier}) is not listed in {location}.")
    tiers = [row.get("tier") for row in sku_rows]
    if any(not isinstance(tier, str) for tier in tiers):
        return Check("PostgreSQL SKU", "UNKNOWN", "Azure did not return a tier for the selected SKU.")
    if any(tier.casefold() == sku_tier.casefold() for tier in tiers if isinstance(tier, str)):
        return Check("PostgreSQL SKU", "PASS",
                     f"{sku_name} ({sku_tier}) is listed in {location}; quota and allocation are not guaranteed.")
    return Check("PostgreSQL SKU", "FAIL", f"{sku_name} is listed with a different tier in {location}.")


def context_target_check(
    name: str,
    environment_variable: str,
    active_id: str | None,
    target_id: str | None,
) -> Check:
    if not target_id:
        return Check(name, "UNKNOWN",
                     f"The selected azd environment has no {environment_variable}; set its target before provisioning.")
    if GUID_PATTERN.fullmatch(target_id) is None:
        return Check(name, "FAIL", f"{environment_variable} is not a valid GUID.")
    if not active_id or GUID_PATTERN.fullmatch(active_id) is None:
        return Check(name, "UNKNOWN", f"The active Azure CLI context has no valid ID to compare with {environment_variable}.")
    if active_id.casefold() != target_id.casefold():
        return Check(name, "FAIL",
                     f"The selected azd target does not match the active Azure CLI context. "
                     f"Align {environment_variable} and Azure CLI explicitly; IDs are omitted.")
    return Check(name, "PASS", "The selected azd target matches the active Azure CLI context; IDs are omitted.")


def live_checks(
    location: str | None,
    preview: bool,
    kubernetes_version: str | None = None,
    postgres_version: str | None = None,
    postgres_sku_name: str | None = None,
    postgres_sku_tier: str | None = None,
    azd_subscription_id: str | None = None,
    azd_tenant_id: str | None = None,
) -> list[Check]:
    checks = []
    try:
        account = azure_json(["account", "show"])
    except CheckError as error:
        return [
            Check("Azure context", "UNKNOWN",
                  f"Cannot inspect Azure CLI context: {error} Run az login and select a subscription."),
            context_target_check("azd subscription target", "AZURE_SUBSCRIPTION_ID",
                                 None, azd_subscription_id),
            context_target_check("azd tenant target", "AZURE_TENANT_ID", None, azd_tenant_id),
        ]
    if not isinstance(account, dict) or GUID_PATTERN.fullmatch(str(account.get("id", ""))) is None:
        return [
            Check("Azure context", "UNKNOWN", "Azure CLI did not return a valid active subscription."),
            context_target_check("azd subscription target", "AZURE_SUBSCRIPTION_ID",
                                 None, azd_subscription_id),
            context_target_check("azd tenant target", "AZURE_TENANT_ID", None, azd_tenant_id),
        ]
    if account.get("state") != "Enabled":
        return [
            Check("Azure context", "FAIL", "The active Azure subscription is not enabled."),
            context_target_check("azd subscription target", "AZURE_SUBSCRIPTION_ID",
                                 None, azd_subscription_id),
            context_target_check("azd tenant target", "AZURE_TENANT_ID", None, azd_tenant_id),
        ]
    subscription = account["id"]
    checks.append(Check("Azure context", "PASS", "An enabled Azure CLI subscription is selected; permissions are not verified."))
    checks.append(context_target_check("azd subscription target", "AZURE_SUBSCRIPTION_ID",
                                       subscription, azd_subscription_id))
    tenant_id = account.get("tenantId")
    checks.append(context_target_check(
        "azd tenant target", "AZURE_TENANT_ID",
        tenant_id if isinstance(tenant_id, str) else None, azd_tenant_id,
    ))
    try:
        providers = azure_json(["provider", "list", "--subscription", subscription])
        if not isinstance(providers, list):
            raise CheckError("Unexpected provider response.")
        states = {p["namespace"].lower(): p.get("registrationState") for p in providers
                  if isinstance(p, dict) and isinstance(p.get("namespace"), str)}
        for provider in PROVIDERS:
            state = states.get(provider.lower())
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
        try:
            extensions = azure_json(["extension", "list"])
            installed = isinstance(extensions, list) and any(
                isinstance(item, dict) and item.get("name") == "aks-preview" for item in extensions
            )
            status = "UNKNOWN" if not isinstance(extensions, list) else "PASS" if installed else "FAIL"
            detail = ("Unexpected CLI extension response." if not isinstance(extensions, list)
                      else "Installed; no extension changes were made." if installed
                      else "Install aks-preview only after explicitly accepting the managed-domain preview.")
            checks.append(Check("aks-preview extension", status, detail))
        except CheckError as error:
            checks.append(Check("aks-preview extension", "UNKNOWN", f"Cannot inspect CLI extensions: {error}"))
    if location:
        if kubernetes_version:
            try:
                supported = azure_json(["aks", "get-versions", "--location", location,
                                        "--subscription", subscription])
                entries = supported.get("orchestrators") if isinstance(supported, dict) else None
                entries_valid = isinstance(entries, list)
                if not entries_valid:
                    checks.append(Check("AKS Kubernetes version", "UNKNOWN",
                                        "Azure returned no usable orchestrator-version list."))
                versions = [
                    item for item in entries
                    if isinstance(item, dict) and item.get("orchestratorType") == "Kubernetes"
                    and isinstance(item.get("orchestratorVersion"), str)
                    and re.fullmatch(r"\d+(?:\.\d+)*", item["orchestratorVersion"])
                ] if entries_valid else []
                configured_parts = tuple(map(int, kubernetes_version.split(".")))
                matching_versions = [
                    item for item in versions
                    if tuple(map(int, item["orchestratorVersion"].split(".")))[:len(configured_parts)]
                    == configured_parts
                ]
                ga_versions = [item for item in matching_versions if item.get("isPreview") is False]
                unknown_preview_status = any(not isinstance(item.get("isPreview"), bool)
                                             for item in matching_versions)
                if entries_valid and not versions:
                    checks.append(Check("AKS Kubernetes version", "UNKNOWN",
                                        "Azure returned no valid orchestrator versions."))
                elif not ga_versions and unknown_preview_status:
                    checks.append(Check("AKS Kubernetes version", "UNKNOWN",
                                        "Azure did not return preview status for the selected version."))
                elif not ga_versions:
                    checks.append(Check("AKS Kubernetes version", "FAIL",
                                        f"{kubernetes_version} is not listed as a supported GA version in {location}."))
                elif configured_parts[:2] < (1, 36):
                    checks.append(Check("AKS Kubernetes version", "FAIL",
                                        "The managed application-routing Gateway baseline requires AKS 1.36 or later."))
                else:
                    checks.append(Check("AKS Kubernetes version", "PASS",
                                        f"{kubernetes_version} is listed as GA; cluster allocation remains unverified."))
            except CheckError as error:
                checks.append(Check("AKS Kubernetes version", "UNKNOWN",
                                    f"Cannot query supported versions: {error}"))
        else:
            checks.append(Check("AKS Kubernetes version", "UNKNOWN",
                                "Provide --kubernetes-version to check regional GA versions."))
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
            quota_response = azure_json([
                "quota", "list", "--scope",
                f"/subscriptions/{subscription}/providers/Microsoft.Compute/locations/{location}",
            ])
            if isinstance(quota_response, (list, dict)) and quota_response:
                checks.append(Check("quota API", "PASS", "Compute quota limits query succeeded; usage checked separately."))
            else:
                checks.append(Check("quota API", "UNKNOWN", "Compute quota response was empty or had an unexpected shape."))
        except CheckError as error:
            checks.append(Check("quota API", "UNKNOWN", f"Cannot query compute quota limits: {error}"))
        try:
            checks.extend(quota_checks(azure_json(["vm", "list-usage", "--location", location,
                                                   "--subscription", subscription]), family))
        except CheckError as error:
            checks.append(Check("compute quota", "UNKNOWN", f"Cannot query vCPU usage: {error}"))
        checks.append(Check("AKS Automatic regional support", "UNKNOWN",
                            "The AKS version endpoint does not prove Automatic SKU support or capacity in this region."))
        checks.append(Check("AKS network/system capacity", "UNKNOWN",
                            "Network quotas, managed system/surge nodes, Gateway capacity, CIDR overlap, and live allocation are not verified."))
        try:
            postgres_skus = azure_json(["postgres", "flexible-server", "list-skus",
                                        "--location", location, "--subscription", subscription])
            checks.append(postgres_sku_check(postgres_skus, postgres_sku_name, postgres_sku_tier, location))
        except CheckError as error:
            checks.append(Check("PostgreSQL SKU", "UNKNOWN", f"Cannot query regional PostgreSQL SKUs: {error}"))
        checks.append(Check("PostgreSQL version and quota", "UNKNOWN",
                            f"PostgreSQL {postgres_version or '(not selected)'} regional version support, pgvector availability, quota, and allocation require separate verification."))
    return checks

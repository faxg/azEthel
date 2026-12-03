import json
import re
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
from urllib.error import URLError
from urllib.parse import urlencode, urlparse
from urllib.request import urlopen


PRICES_URL = "https://prices.azure.com/api/retail/prices"
HOURS_PER_MONTH = Decimal(730)
DAYS_PER_MONTH = Decimal(365) / Decimal(12)
BLOB_GB_ASSUMPTION = Decimal(50)
LOG_GB_ASSUMPTION = Decimal(5)
APP_NODE_VCPUS = Decimal(8)
POSTGRES_STORAGE_GB = Decimal(128)


class PricingError(Exception):
    pass


def _retail_items(query: str) -> list[dict[str, object]]:
    url = f"{PRICES_URL}?{urlencode({'api-version': '2023-01-01-preview', '$filter': query})}"
    items = []
    for _ in range(20):
        parsed = urlparse(url)
        if parsed.scheme != "https" or parsed.netloc != "prices.azure.com":
            raise PricingError("The pricing API returned an unexpected pagination URL.")
        try:
            with urlopen(url, timeout=15) as response:
                data = json.load(response, parse_float=Decimal)
        except (URLError, OSError, TimeoutError, json.JSONDecodeError) as error:
            raise PricingError("Azure retail prices could not be retrieved; check network access.") from error
        if not isinstance(data, dict) or not isinstance(data.get("Items"), list):
            raise PricingError("Azure retail prices returned an unexpected response.")
        for item in data["Items"]:
            if not isinstance(item, dict):
                raise PricingError("Azure retail prices returned an invalid price item.")
            items.append(item)
        next_page = data.get("NextPageLink")
        if next_page is None:
            break
        if not isinstance(next_page, str) or not next_page:
            raise PricingError("Azure retail prices returned an invalid pagination link.")
        url = next_page
    else:
        raise PricingError("Azure retail prices returned too many pages.")
    return items


def _base_filter(service: str, location: str | None = None) -> str:
    clauses = [f"serviceName eq '{service}'", "priceType eq 'Consumption'"]
    if location:
        if not re.fullmatch(r"[a-z0-9]+", location):
            raise PricingError("Use an Azure region name such as westeurope.")
        clauses.append(f"armRegionName eq '{location}'")
    return " and ".join(clauses)


def _price(item: dict[str, object], label: str) -> Decimal:
    try:
        value = Decimal(str(item["retailPrice"]))
    except (KeyError, InvalidOperation, ValueError) as error:
        raise PricingError(f"The {label} retail price is invalid.") from error
    if not value.is_finite() or value < 0:
        raise PricingError(f"The {label} retail price is invalid.")
    if item.get("currencyCode") != "USD":
        raise PricingError(f"The {label} price is not in USD.")
    return value


def _exact_rate(
    items: list[dict[str, object]],
    label: str,
    predicate,
    unit: str,
) -> Decimal:
    matches = [
        item for item in items
        if predicate(item)
        and item.get("unitOfMeasure") == unit
        and item.get("isPrimaryMeterRegion") is True
        and item.get("type") == "Consumption"
    ]
    if len(matches) != 1:
        raise PricingError(f"Could not identify one unambiguous primary {label} retail price.")
    return _price(matches[0], label)


def _tiered_rate(
    items: list[dict[str, object]],
    label: str,
    predicate,
    unit: str,
    quantity: Decimal,
) -> Decimal:
    rows = [
        item for item in items
        if predicate(item)
        and item.get("unitOfMeasure") == unit
        and item.get("isPrimaryMeterRegion") is True
        and item.get("type") == "Consumption"
    ]
    tiers = []
    for row in rows:
        try:
            minimum = Decimal(str(row.get("tierMinimumUnits", 0)))
        except InvalidOperation as error:
            raise PricingError(f"The {label} price tier is invalid.") from error
        tiers.append((minimum, _price(row, label)))
    tiers.sort(key=lambda tier: tier[0])
    if not tiers or tiers[0][0] != 0 or len({minimum for minimum, _ in tiers}) != len(tiers):
        raise PricingError(f"Could not identify unambiguous primary {label} price tiers.")
    cost = Decimal(0)
    for index, (minimum, rate) in enumerate(tiers):
        maximum = tiers[index + 1][0] if index + 1 < len(tiers) else quantity
        billed = max(Decimal(0), min(quantity, maximum) - minimum)
        cost += billed * rate
        if quantity <= maximum:
            break
    return cost


def app_node_price(location: str) -> Decimal:
    items = _retail_items(
        _base_filter("Virtual Machines", location)
        + " and armSkuName eq 'Standard_D8as_v5'"
    )
    return _exact_rate(
        items,
        "Linux Standard_D8as_v5 app node",
        lambda item: item.get("productName") == "Virtual Machines Dasv5 Series"
        and item.get("skuName") == "Standard_D8as_v5"
        and item.get("meterName") == "D8as v5"
        and item.get("armRegionName") == location,
        "1 Hour",
    )


def _aks_automatic_cost(location: str) -> tuple[Decimal, Decimal]:
    items = _retail_items(_base_filter("Azure Kubernetes Service", location))
    control_plane = _exact_rate(
        items,
        "AKS Automatic hosted control plane",
        lambda item: item.get("productName") == "Azure Kubernetes Service - Automatic"
        and item.get("meterName") == "Automatic Hosted Control Plane"
        and item.get("armRegionName") == location,
        "1 Hour",
    )
    general_purpose = _exact_rate(
        items,
        "AKS Automatic general-purpose vCPU",
        lambda item: item.get("productName") == "Azure Kubernetes Service - Automatic"
        and item.get("meterName") == "Automatic General Purpose"
        and item.get("armRegionName") == location,
        "1 Hour",
    )
    return control_plane * HOURS_PER_MONTH, general_purpose * APP_NODE_VCPUS * HOURS_PER_MONTH


def _acr_basic_monthly() -> Decimal:
    items = _retail_items(
        _base_filter("Container Registry")
        + " and armRegionName eq 'Global' and skuName eq 'Basic' and meterName eq 'Basic Registry Unit'"
    )
    daily = _exact_rate(
        items,
        "ACR Basic registry unit",
        lambda item: item.get("productName") == "Container Registry"
        and item.get("skuName") == "Basic"
        and item.get("meterName") == "Basic Registry Unit"
        and item.get("armRegionName") == "Global",
        "1/Day",
    )
    return daily * DAYS_PER_MONTH


def _blob_storage_monthly(location: str) -> Decimal:
    items = _retail_items(
        _base_filter("Storage", location)
        + " and skuName eq 'Hot LRS' and meterName eq 'Hot LRS Data Stored'"
    )
    return _tiered_rate(
        items,
        "Hot LRS Blob storage",
        lambda item: item.get("productName") == "Blob Storage"
        and item.get("skuName") == "Hot LRS"
        and item.get("meterName") == "Hot LRS Data Stored"
        and item.get("armRegionName") == location,
        "1 GB/Month",
        BLOB_GB_ASSUMPTION,
    )


def _log_ingestion_monthly(location: str) -> Decimal:
    items = _retail_items(
        _base_filter("Log Analytics", location)
        + " and skuName eq 'Analytics Logs' and meterName eq 'Analytics Logs Data Ingestion'"
    )
    return _tiered_rate(
        items,
        "Log Analytics ingestion",
        lambda item: item.get("productName") == "Log Analytics"
        and item.get("skuName") == "Analytics Logs"
        and item.get("meterName") == "Analytics Logs Data Ingestion"
        and item.get("armRegionName") == location,
        "1 GB",
        LOG_GB_ASSUMPTION,
    )


def _postgres_sku_shape(sku_name: str, sku_tier: str) -> tuple[str, Decimal]:
    match = re.fullmatch(r"Standard_([BDE])(\d+)([a-z]*)_v(\d+)", sku_name, re.IGNORECASE)
    if match is None:
        raise PricingError("Selected PostgreSQL SKU family is not mapped to an unambiguous retail price.")
    family, cores, suffix, version = match.groups()
    family = family.upper()
    tier_labels = {
        "B": ("Burstable", "Burstable B Series Compute"),
        "D": ("GeneralPurpose", f"General Purpose D{suffix.lower()}v{version} Series Compute"),
        "E": ("MemoryOptimized", f"Memory Optimized E{suffix.lower()}v{version} Series Compute"),
    }
    expected_tier, product_fragment = tier_labels[family]
    if sku_tier != expected_tier:
        raise PricingError(f"{sku_name} requires the {expected_tier} PostgreSQL tier.")
    return product_fragment, Decimal(cores)


def _postgres_compute_monthly(location: str, sku_name: str, sku_tier: str) -> Decimal:
    product_fragment, vcores = _postgres_sku_shape(sku_name, sku_tier)
    items = _retail_items(
        _base_filter("Azure Database for PostgreSQL", location)
        + f" and contains(productName, '{product_fragment}')"
    )
    rate = _exact_rate(
        items,
        f"PostgreSQL {sku_name} compute",
        lambda item: product_fragment in str(item.get("productName", ""))
        and item.get("meterName") == "vCore"
        and item.get("armRegionName") == location,
        "1 Hour",
    )
    return rate * vcores * HOURS_PER_MONTH


def _postgres_storage_monthly(location: str) -> Decimal:
    items = _retail_items(
        _base_filter("Azure Database for PostgreSQL", location)
        + " and productName eq 'Azure Database for PostgreSQL Flex Server Storage'"
        + " and skuName eq 'Storage' and meterName eq 'Storage Data Stored'"
    )
    return _tiered_rate(
        items,
        "PostgreSQL Flexible Server storage",
        lambda item: item.get("productName") == "Azure Database for PostgreSQL Flex Server Storage"
        and item.get("skuName") == "Storage"
        and item.get("meterName") == "Storage Data Stored"
        and item.get("armRegionName") == location,
        "1 GB/Month",
        POSTGRES_STORAGE_GB,
    )


def estimate_cost(
    location: str | None,
    postgres_sku_name: str | None = None,
    postgres_sku_tier: str | None = None,
) -> list[str]:
    if not location:
        return [
            "Monthly Azure retail estimate (USD, pay-as-you-go; excludes taxes and discounts)",
            "No prices were looked up: select an application region to start the estimate.",
            "ACR Basic has a global price; its lookup was also skipped.",
            "TOTAL UNKNOWN: no estimate has been calculated.",
        ]
    lines = [
        "Monthly Azure retail estimate (USD, pay-as-you-go; excludes taxes and discounts)",
        f"Price lookup time: {datetime.now(timezone.utc).isoformat(timespec='seconds')}",
        "Assumptions: final phase includes PostgreSQL; one Linux Standard_D8as_v5 app node runs 730 hours/month;",
        "50 GB hot LRS Blob data and 5 GB Log Analytics ingestion per month.",
        "AKS Automatic system nodes are not billed to the customer; temporary user-node surge/extra capacity is excluded.",
        "Prices are from the public Azure Retail Prices API. No discounts, tax, egress, or model usage included.",
    ]
    priced = []

    def add(label: str, monthly: Decimal, note: str = "") -> None:
        priced.append(monthly)
        suffix = f" ({note})" if note else ""
        lines.append(f"{label}: ${monthly:.2f}/month{suffix}")

    def unknown(label: str, error: Exception | str) -> None:
        lines.append(f"UNKNOWN {label}: {error}")

    try:
        price = app_node_price(location)
    except PricingError as error:
        unknown("app node", error)
    else:
        add(f"App node ({location})", price * HOURS_PER_MONTH, f"${price}/hour x 730")
    try:
        control_plane, vcpu_surcharge = _aks_automatic_cost(location)
    except PricingError as error:
        unknown("AKS Automatic charges", error)
    else:
        add("AKS Automatic hosted control plane", control_plane, "current hourly rate x 730")
        add("AKS Automatic general-purpose vCPU surcharge", vcpu_surcharge,
            "8 vCPU x current region rate x 730")
    try:
        blob = _blob_storage_monthly(location)
    except PricingError as error:
        unknown("Blob storage", error)
    else:
        add("Blob Hot LRS storage", blob, "50 GB-month; operations excluded")
    try:
        logs = _log_ingestion_monthly(location)
    except PricingError as error:
        unknown("Log Analytics ingestion", error)
    else:
        add("Log Analytics ingestion", logs, "5 GB/month; tiered rate applied")
    try:
        postgres_storage = _postgres_storage_monthly(location)
    except PricingError as error:
        unknown("PostgreSQL 128 GB storage", error)
    else:
        add("PostgreSQL Flexible Server storage", postgres_storage,
            "128 GB/month; backup allowance assumed sufficient")
    if postgres_sku_name and postgres_sku_tier:
        try:
            postgres_compute = _postgres_compute_monthly(
                location, postgres_sku_name, postgres_sku_tier
            )
        except PricingError as error:
            unknown(f"PostgreSQL compute ({postgres_sku_name})", error)
        else:
            add(f"PostgreSQL compute ({postgres_sku_name}, {postgres_sku_tier})",
                postgres_compute, "730 hours/month")
    else:
        unknown("PostgreSQL compute", "set POSTGRES_SKU_NAME and POSTGRES_SKU_TIER to estimate the selected server.")
    try:
        acr = _acr_basic_monthly()
    except PricingError as error:
        unknown("ACR Basic registry", error)
    else:
        add("ACR Basic registry", acr, "current daily rate x 365/12; included storage assumed sufficient")

    if priced:
        lines.append(f"PARTIAL SUBTOTAL of priced items: ${sum(priced, Decimal(0)):.2f}/month.")
    lines.extend([
        "UNKNOWN ACR image storage/build usage beyond Basic allowances; Key Vault operations.",
        "UNKNOWN Gateway, load balancer, public IP, private DNS queries, disks and network data transfer.",
        "UNKNOWN additional AKS user nodes or transient surge nodes; actual workload sizing is not verified.",
        "UNKNOWN backup consumption above the included allowance.",
        "UNKNOWN AI deployment and token usage; model compatibility and usage are not verified.",
        "TOTAL UNKNOWN: this is a partial baseline, not a total for the final deployed footprint.",
    ])
    return lines

import io
import json
import unittest
from decimal import Decimal
from unittest.mock import patch
from urllib.error import URLError

from azethel.cost import PricingError, app_node_price, estimate_cost


def item(**overrides):
    row = {
        "productName": "Virtual Machines Dasv5 Series",
        "skuName": "Standard_D8as_v5",
        "meterName": "D8as v5",
        "armRegionName": "westeurope",
        "unitOfMeasure": "1 Hour",
        "currencyCode": "USD",
        "type": "Consumption",
        "isPrimaryMeterRegion": True,
        "retailPrice": 0.42,
    }
    return {**row, **overrides}


def response(items, next_page=None):
    return io.BytesIO(json.dumps({"Items": items, "NextPageLink": next_page}).encode())


class CostTests(unittest.TestCase):
    def test_selects_linux_on_demand_and_follows_pagination(self):
        windows = item(productName="Virtual Machines Dasv5 Series Windows")
        spot = item(skuName="Standard_D8as_v5 Spot", meterName="D8as v5 Spot")
        pages = [
            response([windows, spot], "https://prices.azure.com/api/retail/prices?skip=1"),
            response([item()]),
        ]
        with patch("azethel.cost.urlopen", side_effect=pages):
            price = app_node_price("westeurope")
        self.assertEqual(price, Decimal("0.42"))

    def test_ambiguous_prices_are_not_treated_as_a_total(self):
        with (
            patch("azethel.cost.app_node_price", side_effect=PricingError("ambiguous app node price")),
            patch("azethel.cost._aks_automatic_cost", return_value=(Decimal(0), Decimal(0))),
            patch("azethel.cost._blob_storage_monthly", return_value=Decimal(0)),
            patch("azethel.cost._log_ingestion_monthly", return_value=Decimal(0)),
            patch("azethel.cost._postgres_storage_monthly", return_value=Decimal(0)),
            patch("azethel.cost._acr_basic_monthly", return_value=Decimal(0)),
        ):
            lines = estimate_cost("westeurope")
        self.assertIn("UNKNOWN app node", "\n".join(lines))
        self.assertIn("TOTAL UNKNOWN", "\n".join(lines))

    def test_pricing_unavailable_or_missing_region_is_explicit(self):
        with patch("azethel.cost.urlopen", side_effect=URLError("offline")):
            self.assertIn("could not be retrieved", "\n".join(estimate_cost("westeurope")))
        with patch("azethel.cost.urlopen") as fetch:
            self.assertIn("select an application region", "\n".join(estimate_cost(None)))
        fetch.assert_not_called()

    def test_rejects_unexpected_pagination_host(self):
        with patch("azethel.cost.urlopen", return_value=response([], "https://example.com/next")):
            with self.assertRaises(PricingError):
                app_node_price("westeurope")

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from azethel.preflight import (
    configuration_checks,
    context_target_check,
    live_checks,
    postgres_sku_check,
    quota_checks,
    regions,
    sku_check,
)
from azethel.sources import CheckError


class PreflightTests(unittest.TestCase):
    def test_regions_require_explicit_policy_membership(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "config").mkdir()
            (root / "config" / "eu-data-boundary-regions.txt").write_text(
                "# test\nwesteurope\n", encoding="utf-8")
            checks = regions(root, "westeurope", "eastus")
            self.assertEqual([c.status for c in checks], ["PASS", "FAIL"])
            self.assertEqual(regions(root, None, None)[0].status, "UNKNOWN")

    def test_sku_restrictions_and_missing_information(self):
        sku = {"name": "Standard_D8as_v5", "resourceType": "virtualMachines", "restrictions": []}
        self.assertEqual(sku_check([sku], "westeurope").status, "PASS")
        self.assertEqual(sku_check([{**sku, "restrictions": [{"type": "Location"}]}], "westeurope").status, "FAIL")
        self.assertEqual(sku_check([{**sku, "restrictions": [{"type": "Zone"}]}], "westeurope").status, "UNKNOWN")
        self.assertEqual(sku_check([{**sku, "restrictions": None}], "westeurope").status, "UNKNOWN")

    def test_quota_requires_regional_and_family_usage(self):
        rows = [
            {"name": {"value": "cores"}, "limit": 16, "currentValue": 8},
            {"name": {"value": "family"}, "limit": 8, "currentValue": 1},
        ]
        checks = quota_checks(rows, "family")
        self.assertEqual([c.status for c in checks], ["PASS", "FAIL"])
        self.assertIn("headroom", checks[0].detail)
        self.assertEqual(quota_checks(rows[:1], None)[1].status, "UNKNOWN")

    def test_live_query_failure_is_unknown_not_pass(self):
        with patch("azethel.preflight.azure_json", side_effect=CheckError("no access")):
            checks = live_checks("westeurope", True)
        self.assertEqual(checks[0].status, "UNKNOWN")
        self.assertIn("az login", checks[0].detail)

    def test_azd_targets_are_unknown_when_active_context_cannot_be_read(self):
        subscription = "11111111-1111-1111-1111-111111111111"
        tenant = "22222222-2222-2222-2222-222222222222"
        with patch("azethel.preflight.azure_json", side_effect=CheckError("no access")):
            checks = live_checks(
                None, False, azd_subscription_id=subscription, azd_tenant_id=tenant,
            )
        self.assertEqual(checks[0].status, "UNKNOWN")
        for check in checks[1:]:
            self.assertEqual(check.status, "UNKNOWN")
            self.assertNotIn(subscription, check.detail)
            self.assertNotIn(tenant, check.detail)

    def test_context_target_check_requires_a_valid_matching_id_without_disclosing_it(self):
        active = "11111111-1111-1111-1111-111111111111"
        target = "22222222-2222-2222-2222-222222222222"
        self.assertEqual(context_target_check("target", "AZURE_SUBSCRIPTION_ID", active, active).status, "PASS")
        mismatch = context_target_check("target", "AZURE_SUBSCRIPTION_ID", active, target)
        self.assertEqual(mismatch.status, "FAIL")
        self.assertNotIn(active, mismatch.detail)
        self.assertNotIn(target, mismatch.detail)
        self.assertEqual(context_target_check("target", "AZURE_SUBSCRIPTION_ID", active, None).status, "UNKNOWN")
        self.assertEqual(context_target_check("target", "AZURE_SUBSCRIPTION_ID", active, "invalid").status, "FAIL")
        self.assertEqual(context_target_check("target", "AZURE_SUBSCRIPTION_ID", None, target).status, "UNKNOWN")

    def test_postgres_sku_requires_exact_name_and_tier(self):
        response = [
            {"name": "Standard_D2s_v3", "tier": "GeneralPurpose"},
            {"name": "Standard_B1ms", "tier": "Burstable"},
        ]
        self.assertEqual(
            postgres_sku_check(response, "Standard_D2s_v3", "GeneralPurpose", "westeurope").status,
            "PASS",
        )
        self.assertEqual(
            postgres_sku_check(response, "Standard_D2s_v3", "Burstable", "westeurope").status,
            "FAIL",
        )
        self.assertEqual(postgres_sku_check({}, "sku", "tier", "westeurope").status, "UNKNOWN")
        self.assertEqual(postgres_sku_check(response, None, None, "westeurope").status, "UNKNOWN")

    def test_postgres_password_phase_rejects_plaintext(self):
        with patch.dict("os.environ", {"PROVISION_POSTGRES": "true", "POSTGRES_ADMIN_PASSWORD": "plain"}):
            checks = configuration_checks("1.36", "16", "Standard_D2s_v3", "GeneralPurpose", "existing")
        self.assertEqual(next(c for c in checks if c.name == "PostgreSQL administrator secret").status, "FAIL")
        with patch.dict("os.environ", {
            "PROVISION_POSTGRES": "true",
            "POSTGRES_ADMIN_PASSWORD": "akvs://subscription/vault/secret",
        }):
            checks = configuration_checks("1.36", "16", "Standard_D2s_v3", "GeneralPurpose", "existing")
        self.assertEqual(next(c for c in checks if c.name == "PostgreSQL administrator secret").status, "PASS")

    def test_live_checks_match_aks_minor_and_keep_unverified_capacity_unknown(self):
        subscription = "11111111-1111-1111-1111-111111111111"
        tenant = "22222222-2222-2222-2222-222222222222"
        responses = [
            {"id": subscription, "tenantId": tenant, "state": "Enabled"},
            [],
            {"orchestrators": [
                {"orchestratorType": "Kubernetes", "orchestratorVersion": "1.36.4", "isPreview": False},
            ]},
            [{"name": "Standard_D8as_v5", "resourceType": "virtualMachines",
              "family": "standardDasv5Family", "restrictions": []}],
            {},
            [{"name": {"value": "cores"}, "limit": 16, "currentValue": 0},
             {"name": {"value": "standardDasv5Family"}, "limit": 16, "currentValue": 0}],
            [{"name": "Standard_D2s_v3", "tier": "GeneralPurpose"}],
        ]
        with patch("azethel.preflight.azure_json", side_effect=responses):
            checks = live_checks(
                "westeurope", False, "1.36", "16", "Standard_D2s_v3", "GeneralPurpose",
                azd_subscription_id=subscription, azd_tenant_id=tenant,
            )
        statuses = {check.name: check.status for check in checks}
        self.assertEqual(statuses["AKS Kubernetes version"], "PASS")
        self.assertEqual(statuses["PostgreSQL SKU"], "PASS")
        self.assertEqual(statuses["azd subscription target"], "PASS")
        self.assertEqual(statuses["azd tenant target"], "PASS")
        self.assertEqual(statuses["AKS Automatic regional support"], "UNKNOWN")
        self.assertEqual(statuses["PostgreSQL version and quota"], "UNKNOWN")

    def test_live_checks_reject_mismatched_azd_context_without_disclosing_ids(self):
        subscription = "11111111-1111-1111-1111-111111111111"
        tenant = "22222222-2222-2222-2222-222222222222"
        other_subscription = "33333333-3333-3333-3333-333333333333"
        responses = [
            {"id": subscription, "tenantId": tenant, "state": "Enabled"},
            [],
        ]
        with patch("azethel.preflight.azure_json", side_effect=responses):
            checks = live_checks(
                None, False, azd_subscription_id=other_subscription, azd_tenant_id=tenant,
            )
        subscription_check = next(c for c in checks if c.name == "azd subscription target")
        self.assertEqual(subscription_check.status, "FAIL")
        self.assertNotIn(subscription, subscription_check.detail)
        self.assertNotIn(other_subscription, subscription_check.detail)
        self.assertEqual(next(c for c in checks if c.name == "azd tenant target").status, "PASS")

    def test_feature_and_provider_results_do_not_expose_subscription(self):
        subscription = "11111111-1111-1111-1111-111111111111"
        responses = [
            {"id": subscription, "state": "Enabled"},
            [{"namespace": "Microsoft.Compute", "registrationState": "Registered"}],
            {"properties": {"state": "NotRegistered"}},
            [],
        ]
        with patch("azethel.preflight.azure_json", side_effect=responses):
            checks = live_checks(None, True)
        self.assertEqual(next(c for c in checks if c.name == "managed domain feature").status, "FAIL")
        self.assertEqual(next(c for c in checks if c.name == "Microsoft.Compute").status, "PASS")
        self.assertEqual(next(c for c in checks if c.name == "aks-preview extension").status, "FAIL")
        self.assertTrue(all(subscription not in c.detail for c in checks))

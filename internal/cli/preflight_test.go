package cli

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

func fromJSON(t *testing.T, raw string) any {
	t.Helper()
	var value any
	if err := json.Unmarshal([]byte(raw), &value); err != nil {
		t.Fatal(err)
	}
	return value
}

func TestRegionsAndSecretProvisioningPhases(t *testing.T) {
	root := t.TempDir()
	writeFixture(t, root, "config/eu-data-boundary-regions.txt", "# test\nwesteurope\n")
	checks := regionChecks(root, "westeurope", "eastus")
	if checks[0].Status != Pass || checks[1].Status != Fail || regionChecks(root, "", "")[0].Status != Unknown {
		t.Fatalf("bad policy checks: %+v", checks)
	}
	_, v := resolveSettings(nil, nil)
	for _, tc := range []struct {
		phase, secret string
		status        Status
	}{
		{"false", "", Pass}, {"true", "private-password", Fail},
		{"true", "", Fail}, {"true", "akvs://sub/vault/key", Pass},
		{"true", "akvs://sub/vault/key/extra", Fail},
	} {
		checks := configurationChecks(v, map[string]string{"PROVISION_POSTGRES": tc.phase, "POSTGRES_ADMIN_PASSWORD": tc.secret})
		check := findCheck(t, checks, "PostgreSQL administrator secret")
		if check.Status != tc.status || strings.Contains(check.Detail, "private-password") {
			t.Errorf("bad phase check: %+v", check)
		}
	}
}

func TestSubscriptionComparisonNeverLeaksIDs(t *testing.T) {
	active, other := "11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222"
	for _, tc := range []struct {
		active, target string
		status         Status
	}{
		{active, active, Pass}, {active, other, Fail}, {active, "", Unknown},
		{active, "invalid", Fail}, {"", active, Unknown},
	} {
		c := contextTargetCheck("target", "AZURE_SUBSCRIPTION_ID", tc.active, tc.target)
		if c.Status != tc.status || strings.Contains(c.Detail, active) || strings.Contains(c.Detail, other) {
			t.Errorf("bad comparison: %+v", c)
		}
	}
}

func TestSKURestrictionsQuotaThresholdAndMalformedResponses(t *testing.T) {
	for _, tc := range []struct {
		restrictions string
		status       Status
	}{
		{"[]", Pass}, {`[{"type":"Location"}]`, Fail}, {`[{"type":"Zone"}]`, Unknown}, {"null", Unknown},
	} {
		value := fromJSON(t, `[{"name":"Standard_D8as_v5","resourceType":"virtualMachines","restrictions":`+tc.restrictions+`}]`)
		if c := skuCheck(value, "westeurope"); c.Status != tc.status {
			t.Errorf("bad restriction result: %+v", c)
		}
	}
	quota := fromJSON(t, `[{"name":{"value":"cores"},"limit":16,"currentValue":8},{"name":{"value":"family"},"limit":8,"currentValue":1}]`)
	checks := quotaChecks(quota, "family")
	if checks[0].Status != Pass || checks[1].Status != Fail {
		t.Fatalf("8-vCPU boundary not respected: %+v", checks)
	}
	for _, raw := range []string{`null`, `{}`, `[{"name":{"value":"cores"},"limit":true,"currentValue":0}]`, `[{"name":{"value":"cores"},"limit":16,"currentValue":0},{"name":{"value":"cores"},"limit":16,"currentValue":0}]`} {
		if quotaChecks(fromJSON(t, raw), "family")[0].Status != Unknown {
			t.Errorf("malformed quota accepted: %s", raw)
		}
	}
	rows := fromJSON(t, `[{"name":"Standard_D2s_v3","tier":"GeneralPurpose"}]`)
	if postgresSKUCheck(rows, "Standard_D2s_v3", "GeneralPurpose", "westeurope").Status != Pass ||
		postgresSKUCheck(rows, "Standard_D2s_v3", "Burstable", "westeurope").Status != Fail {
		t.Fatal("PostgreSQL SKU must match tier")
	}
}

func TestLiveChecksStayReadOnlyAndKeepUnknowns(t *testing.T) {
	id := "11111111-1111-1111-1111-111111111111"
	runner := fakeRunner{run: func(_ string, args []string) (string, error) {
		command := strings.Join(args, " ")
		if !strings.HasSuffix(command, "--output json --only-show-errors") {
			t.Fatalf("missing JSON flags: %s", command)
		}
		switch {
		case strings.HasPrefix(command, "az account show"):
			return `{"id":"` + id + `","tenantId":"` + id + `","state":"Enabled"}`, nil
		case strings.HasPrefix(command, "az provider list"):
			return `[{"namespace":"Microsoft.Compute","registrationState":"Registered"}]`, nil
		case strings.HasPrefix(command, "az aks get-versions"):
			return `{"orchestrators":[{"orchestratorType":"Kubernetes","orchestratorVersion":"1.36.4","isPreview":false}]}`, nil
		case strings.HasPrefix(command, "az vm list-skus"):
			return `[{"name":"Standard_D8as_v5","resourceType":"virtualMachines","family":"family","restrictions":[]}]`, nil
		case strings.HasPrefix(command, "az quota list"):
			return "{}", nil
		case strings.HasPrefix(command, "az vm list-usage"):
			return `[{"name":{"value":"cores"},"limit":16,"currentValue":0},{"name":{"value":"family"},"limit":16,"currentValue":0}]`, nil
		case strings.HasPrefix(command, "az postgres flexible-server list-skus"):
			return `[{"name":"Standard_D2s_v3","tier":"GeneralPurpose"}]`, nil
		default:
			t.Fatalf("unexpected or mutating command: %s", command)
			return "", errors.New("unexpected")
		}
	}}
	_, v := resolveSettings(nil, nil)
	checks := liveChecks(t.Context(), runner, v, map[string]string{"AZURE_SUBSCRIPTION_ID": id, "AZURE_TENANT_ID": id}, "westeurope", false)
	for _, name := range []string{"azd subscription target", "AKS Kubernetes version", "app node SKU", "PostgreSQL SKU", "regional vCPU quota"} {
		if findCheck(t, checks, name).Status != Pass {
			t.Errorf("%s should pass", name)
		}
	}
	for _, name := range []string{"AKS Automatic regional support", "PostgreSQL version and quota", "quota API"} {
		if findCheck(t, checks, name).Status != Unknown {
			t.Errorf("%s must remain unknown", name)
		}
	}
	for _, c := range checks {
		if strings.Contains(c.Detail, id) {
			t.Fatal("ID leaked")
		}
	}
}

func TestInvalidAzureResponsesDoNotBecomeSuccess(t *testing.T) {
	_, v := resolveSettings(nil, nil)
	for _, response := range []string{"invalid JSON", `[]`, `{"id":"invalid","state":"Enabled"}`} {
		runner := fakeRunner{run: func(string, []string) (string, error) { return response, nil }}
		checks := liveChecks(t.Context(), runner, v, nil, "westeurope", false)
		if checks[0].Status != Unknown || len(checks) != 3 {
			t.Errorf("invalid context passed: %+v", checks)
		}
	}
	for _, tc := range []struct {
		raw, version string
		status       Status
	}{
		{`{"orchestrators":[{"orchestratorType":"Kubernetes","orchestratorVersion":"1.36.4","isPreview":true}]}`, "1.36", Fail},
		{`{"orchestrators":[{"orchestratorType":"Kubernetes","orchestratorVersion":"1.36.4"}]}`, "1.36", Unknown},
		{`{"orchestrators":[]}`, "1.36", Unknown},
		{`{}`, "invalid", Fail},
	} {
		if c := aksVersionCheck(fromJSON(t, tc.raw), tc.version, "westeurope"); c.Status != tc.status {
			t.Errorf("version check: %+v", c)
		}
	}
}

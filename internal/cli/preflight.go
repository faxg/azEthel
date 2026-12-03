package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type Status string

const (
	Pass    Status = "PASS"
	Fail    Status = "FAIL"
	Unknown Status = "UNKNOWN"
)

type Check struct {
	Name   string `json:"name"`
	Status Status `json:"status"`
	Detail string `json:"detail"`
}

var providers = []string{
	"Microsoft.Authorization", "Microsoft.Compute", "Microsoft.ContainerRegistry",
	"Microsoft.ContainerService", "Microsoft.CognitiveServices", "Microsoft.DBforPostgreSQL",
	"Microsoft.Insights", "Microsoft.KeyVault", "Microsoft.ManagedIdentity", "Microsoft.Network",
	"Microsoft.OperationalInsights", "Microsoft.PolicyInsights", "Microsoft.Storage",
}

var (
	guidPattern    = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
	aksPattern     = regexp.MustCompile(`^1\.(\d{2})(?:\.\d+)?$`)
	pgPattern      = regexp.MustCompile(`^\d{2}$`)
	skuPattern     = regexp.MustCompile(`^[A-Za-z0-9_]+$`)
	secretPattern  = regexp.MustCompile(`^akvs://[^/\s]+/[^/\s]+/[^/\s]+$`)
	versionPattern = regexp.MustCompile(`^(\d+)\.(\d+)\.(\d+)$`)
	minorPattern   = regexp.MustCompile(`^\d+`)
)

func object(value any) map[string]any {
	result, _ := value.(map[string]any)
	return result
}

func text(value any) string {
	result, _ := value.(string)
	return result
}

func regionChecks(root, location, aiLocation string) []Check {
	content, err := os.ReadFile(filepath.Join(root, "config", "eu-data-boundary-regions.txt"))
	if err != nil {
		return []Check{{"regions", Fail, fmt.Sprintf("Cannot read region policy: %v", err)}}
	}
	allowed := map[string]bool{}
	for _, line := range strings.Split(string(content), "\n") {
		line = strings.TrimSpace(line)
		if line != "" && !strings.HasPrefix(line, "#") {
			allowed[line] = true
		}
	}
	var checks []Check
	for _, region := range []struct{ label, value, option string }{
		{"application region", location, "--location"}, {"AI region", aiLocation, "--ai-location"},
	} {
		check := Check{region.label, Pass, region.value + " is in the policy; service availability is not established."}
		if region.value == "" {
			check.Status, check.Detail = Unknown, "Select a region with "+region.option+"."
		} else if !allowed[region.value] {
			check.Status, check.Detail = Fail, fmt.Sprintf("%q is not in the checked-in EU policy.", region.value)
		}
		checks = append(checks, check)
	}
	return checks
}

func configurationChecks(v, env map[string]string) []Check {
	var checks []Check
	for _, item := range []struct {
		label, key string
		pattern    *regexp.Regexp
	}{
		{"AKS Kubernetes version", "AKS_KUBERNETES_VERSION", aksPattern},
		{"PostgreSQL version", "POSTGRES_VERSION", pgPattern},
		{"PostgreSQL SKU", "POSTGRES_SKU_NAME", skuPattern},
	} {
		value := v[item.key]
		c := Check{item.label, Pass, value + " selected; regional support is not established."}
		if value == "" {
			c.Status, c.Detail = Unknown, "Select an explicit value; no fallback is applied."
		} else if !item.pattern.MatchString(value) {
			c.Status, c.Detail = Fail, fmt.Sprintf("Invalid value %q.", value)
		}
		checks = append(checks, c)
	}
	for _, item := range []struct{ label, key, choices string }{
		{"PostgreSQL SKU tier", "POSTGRES_SKU_TIER", "Burstable,GeneralPurpose,MemoryOptimized"},
		{"AI mode", "AZURE_AI_MODE", "managed,existing,disabled"},
	} {
		value := v[item.key]
		status := Fail
		if value == "" {
			status = Unknown
		}
		detail := "Choose " + strings.ReplaceAll(item.choices, ",", ", ") + " explicitly."
		for _, choice := range strings.Split(item.choices, ",") {
			if choice == value {
				status, detail = Pass, value+" selected; regional support and compatibility are not established."
			}
		}
		checks = append(checks, Check{item.label, status, detail})
	}
	switch v["AZURE_AI_MODE"] {
	case "managed":
		checks = append(checks, Check{"AI model/SKU/quota", Unknown, "Required embedding and explicitly selected reasoning model/SKU/quota are not verified."})
	case "existing":
		checks = append(checks, Check{"AI endpoint and deployments", Unknown, "Explicit compatible embeddings and reasoning deployment names are not verified."})
	case "disabled":
		checks = append(checks, Check{"AI disabled compatibility", Unknown, "Selected App/Flow configuration has not been proven to avoid model calls."})
	}
	checks = append(checks,
		Check{"Application configuration", Unknown, "No verified installation model catalog, derivation registry, OIDC, or bootstrap config is present."},
		Check{"source image builds", Unknown, "Ref/build-contract markers are checked, but clean ACR image builds and immutable digests are not verified."},
		Check{"database roles and DSNs", Unknown, "Separate App/Flow runtime and migration roles, grants, and DSN handoff are not implemented."},
		Check{"public hostname and TLS", Unknown, "No customer hostname/certificate or explicitly opted-in managed-domain configuration is present."},
	)
	phase, secret := strings.ToLower(strings.TrimSpace(env["PROVISION_POSTGRES"])), strings.TrimSpace(env["POSTGRES_ADMIN_PASSWORD"])
	switch {
	case phase == "false":
		checks = append(checks, Check{"PostgreSQL administrator secret", Pass, "PostgreSQL is deferred until the Key Vault secret bootstrap phase."})
	case phase != "true":
		checks = append(checks, Check{"PostgreSQL provisioning phase", Unknown, "Set PROVISION_POSTGRES=false for the initial Key Vault/AKS phase, then true after storing the administrator secret with azd env set-secret."})
	case secretPattern.MatchString(secret):
		checks = append(checks, Check{"PostgreSQL administrator secret", Pass, "An azd Key Vault secret reference is present; its value and deployment permission are not inspected."})
	case secret != "":
		checks = append(checks, Check{"PostgreSQL administrator secret", Fail, "POSTGRES_ADMIN_PASSWORD must be an azd Key Vault reference, not a local plaintext value."})
	default:
		checks = append(checks, Check{"PostgreSQL administrator secret", Fail, "Create the Key Vault secret with azd env set-secret before enabling PostgreSQL provisioning."})
	}
	return checks
}

func contextTargetCheck(name, variable, active, target string) Check {
	c := Check{name, Unknown, "The selected azd environment has no " + variable + "; set its target before provisioning."}
	switch {
	case target == "":
	case !guidPattern.MatchString(target):
		c.Status, c.Detail = Fail, variable+" is not a valid GUID."
	case !guidPattern.MatchString(active):
		c.Detail = "The active Azure CLI context has no valid ID to compare with " + variable + "."
	case !strings.EqualFold(active, target):
		c.Status, c.Detail = Fail, "The selected azd target does not match the active Azure CLI context. Align "+variable+" and Azure CLI explicitly; IDs are omitted."
	default:
		c.Status, c.Detail = Pass, "The selected azd target matches the active Azure CLI context; IDs are omitted."
	}
	return c
}

func skuCheck(value any, location string) Check {
	c := Check{"app node SKU", Unknown, "Unexpected SKU response; inspect az vm list-skus."}
	rows, ok := value.([]any)
	if !ok {
		return c
	}
	for _, raw := range rows {
		row := object(raw)
		if !strings.EqualFold(text(row["name"]), "Standard_D8as_v5") || row["resourceType"] != "virtualMachines" {
			continue
		}
		restrictions, ok := row["restrictions"].([]any)
		if !ok {
			c.Detail = "SKU restrictions were not returned."
		} else if len(restrictions) == 0 {
			c.Status, c.Detail = Pass, "Listed without subscription restrictions; allocation is not guaranteed."
		} else {
			c.Detail = "SKU has restrictions; inspect az vm list-skus --all, including zones."
			for _, restriction := range restrictions {
				if object(restriction)["type"] == "Location" {
					c.Status, c.Detail = Fail, "Standard_D8as_v5 is restricted in "+location+"; inspect az vm list-skus --all."
				}
			}
		}
		return c
	}
	if len(rows) == 0 {
		c.Status, c.Detail = Fail, "Standard_D8as_v5 was not listed in "+location+"."
	} else {
		valid := false
		for _, row := range rows {
			if text(object(row)["name"]) != "" && text(object(row)["resourceType"]) != "" {
				valid = true
			}
		}
		if valid {
			c.Status, c.Detail = Fail, "Standard_D8as_v5 was not listed in "+location+"."
		}
	}
	return c
}

func quotaChecks(value any, family string) []Check {
	rows, ok := value.([]any)
	if !ok {
		return []Check{{"compute quota", Unknown, "Unexpected usage response; inspect az vm list-usage."}}
	}
	var checks []Check
	for _, item := range []struct{ label, key string }{{"regional vCPU quota", "cores"}, {"app VM family vCPU quota", family}} {
		c := Check{item.label, Unknown, "Quota usage is unavailable or ambiguous."}
		var matches []map[string]any
		for _, raw := range rows {
			row := object(raw)
			if item.key != "" && strings.EqualFold(text(object(row["name"])["value"]), item.key) {
				matches = append(matches, row)
			}
		}
		if len(matches) == 1 {
			limit, limitOK := matches[0]["limit"].(float64)
			used, usedOK := matches[0]["currentValue"].(float64)
			if limitOK && usedOK && limit >= 0 && used >= 0 {
				remaining := limit - used
				c.Status = Fail
				if remaining >= 8 {
					c.Status = Pass
				}
				c.Detail = fmt.Sprintf("%g vCPUs available; one app node needs 8. System, gateway and surge headroom is additional and unverified.", remaining)
			}
		}
		checks = append(checks, c)
	}
	return checks
}

func postgresSKUCheck(value any, sku, tier, location string) Check {
	c := Check{"PostgreSQL SKU", Unknown, "Unexpected SKU response; inspect az postgres flexible-server list-skus."}
	if wrapped, ok := value.(map[string]any); ok {
		value = wrapped["value"]
	}
	rows, ok := value.([]any)
	if !ok || sku == "" || tier == "" {
		return c
	}
	seenName, selected, missingTier := len(rows) == 0, false, false
	for _, raw := range rows {
		row := object(raw)
		if text(row["name"]) != "" {
			seenName = true
		}
		if !strings.EqualFold(text(row["name"]), sku) {
			continue
		}
		selected = true
		if strings.EqualFold(text(row["tier"]), tier) {
			return Check{c.Name, Pass, sku + " (" + tier + ") is listed in " + location + "; quota and allocation are not guaranteed."}
		}
		missingTier = missingTier || text(row["tier"]) == ""
	}
	if !seenName || missingTier {
		return c
	}
	c.Status, c.Detail = Fail, sku+" ("+tier+") is not listed in "+location+"."
	if selected {
		c.Detail = sku + " is listed with a different tier in " + location + "."
	}
	return c
}

func aksVersionCheck(value any, configured, location string) Check {
	c := Check{"AKS Kubernetes version", Unknown, "Azure returned no valid orchestrator versions."}
	if !aksPattern.MatchString(configured) {
		return Check{c.Name, Fail, "Select a valid AKS Kubernetes version before querying regional support."}
	}
	rows, ok := object(value)["orchestrators"].([]any)
	if !ok {
		return c
	}
	valid, unknownPreview := false, false
	for _, raw := range rows {
		row := object(raw)
		version := text(row["orchestratorVersion"])
		if row["orchestratorType"] != "Kubernetes" || !versionPattern.MatchString(version) {
			continue
		}
		valid = true
		if version != configured && !strings.HasPrefix(version, configured+".") {
			continue
		}
		preview, known := row["isPreview"].(bool)
		if !known {
			unknownPreview = true
		} else if !preview {
			minor, _ := strconv.Atoi(aksPattern.FindStringSubmatch(configured)[1])
			if minor < 36 {
				return Check{c.Name, Fail, "The managed application-routing Gateway baseline requires AKS 1.36 or later."}
			}
			return Check{c.Name, Pass, configured + " is listed as GA; cluster allocation remains unverified."}
		}
	}
	if valid && !unknownPreview {
		c.Status, c.Detail = Fail, configured+" is not listed as a supported GA version in "+location+"."
	}
	return c
}

func azureJSON(ctx context.Context, runner commandRunner, args ...string) (any, error) {
	command := append([]string{"az"}, args...)
	command = append(command, "--output", "json", "--only-show-errors")
	raw, err := runner.Run(ctx, 90*time.Second, "", command...)
	if err != nil {
		return nil, err
	}
	var value any
	if json.Unmarshal([]byte(raw), &value) != nil {
		return nil, fmt.Errorf("Azure CLI returned invalid JSON")
	}
	return value, nil
}

func liveChecks(ctx context.Context, runner commandRunner, v, env map[string]string, location string, preview bool) []Check {
	var checks []Check
	add := func(name string, status Status, detail string) { checks = append(checks, Check{name, status, detail}) }
	query := func(name string, args []string, check func(any) []Check) {
		if ctx.Err() != nil {
			return
		}
		value, err := azureJSON(ctx, runner, args...)
		if err != nil {
			add(name, Unknown, "Cannot query "+name+": "+err.Error())
		} else {
			checks = append(checks, check(value)...)
		}
	}
	account, err := azureJSON(ctx, runner, "account", "show")
	subscription := text(object(account)["id"])
	tenant := text(object(account)["tenantId"])
	valid := err == nil && guidPattern.MatchString(subscription) && object(account)["state"] == "Enabled"
	switch {
	case err != nil:
		add("Azure context", Unknown, "Cannot inspect Azure CLI context: "+err.Error()+". Run az login and select a subscription.")
	case !guidPattern.MatchString(subscription):
		add("Azure context", Unknown, "Azure CLI did not return a valid active subscription.")
	case !valid:
		add("Azure context", Fail, "The active Azure subscription is not enabled.")
	default:
		add("Azure context", Pass, "An enabled Azure CLI subscription is selected; permissions are not verified.")
	}
	if !valid {
		subscription, tenant = "", ""
	}
	checks = append(checks,
		contextTargetCheck("azd subscription target", "AZURE_SUBSCRIPTION_ID", subscription, env["AZURE_SUBSCRIPTION_ID"]),
		contextTargetCheck("azd tenant target", "AZURE_TENANT_ID", tenant, env["AZURE_TENANT_ID"]),
	)
	if !valid {
		return checks
	}
	query("providers", []string{"provider", "list", "--subscription", subscription}, func(value any) []Check {
		rows, ok := value.([]any)
		if !ok {
			return []Check{{"providers", Unknown, "Unexpected provider response."}}
		}
		states := map[string]string{}
		for _, raw := range rows {
			row := object(raw)
			states[strings.ToLower(text(row["namespace"]))] = text(row["registrationState"])
		}
		result := make([]Check, 0, len(providers))
		for _, provider := range providers {
			c := Check{provider, Unknown, "Registration state unavailable."}
			if state := states[strings.ToLower(provider)]; state == "Registered" {
				c.Status, c.Detail = Pass, "Registered."
			} else if state != "" {
				c.Status, c.Detail = Fail, "Registration state is "+state+"; request registration explicitly."
			}
			result = append(result, c)
		}
		return result
	})
	if preview {
		query("managed domain feature", []string{"feature", "show", "--namespace", "Microsoft.ContainerService", "--name", "DefaultDomainPreview", "--subscription", subscription}, func(value any) []Check {
			state := text(object(object(value)["properties"])["state"])
			c := Check{"managed domain feature", Unknown, "Registration unavailable; no registration was changed."}
			if state != "" {
				c.Status, c.Detail = Fail, "Registration: "+state+"; no registration was changed."
				if state == "Registered" {
					c.Status = Pass
				}
			}
			return []Check{c}
		})
		add("managed domain prerequisites", Unknown, "Verify preview consent, supported region, aks-preview extension, Gateway and add-on configuration.")
		query("aks-preview extension", []string{"extension", "list"}, func(value any) []Check {
			rows, ok := value.([]any)
			if !ok {
				return []Check{{"aks-preview extension", Unknown, "Unexpected CLI extension response."}}
			}
			for _, row := range rows {
				if object(row)["name"] == "aks-preview" {
					return []Check{{"aks-preview extension", Pass, "Installed; no extension changes were made."}}
				}
			}
			return []Check{{"aks-preview extension", Fail, "Install aks-preview only after explicitly accepting the managed-domain preview."}}
		})
	}
	if location == "" {
		return checks
	}
	query("AKS Kubernetes version", []string{"aks", "get-versions", "--location", location, "--subscription", subscription}, func(value any) []Check {
		return []Check{aksVersionCheck(value, v["AKS_KUBERNETES_VERSION"], location)}
	})
	family := ""
	query("app node SKU", []string{"vm", "list-skus", "--location", location, "--size", "Standard_D8as_v5", "--resource-type", "virtualMachines", "--all", "--subscription", subscription}, func(value any) []Check {
		if rows, ok := value.([]any); ok {
			var matching []map[string]any
			for _, row := range rows {
				if strings.EqualFold(text(object(row)["name"]), "Standard_D8as_v5") {
					matching = append(matching, object(row))
				}
			}
			if len(matching) == 1 {
				family = text(matching[0]["family"])
			}
		}
		return []Check{skuCheck(value, location)}
	})
	query("quota API", []string{"quota", "list", "--scope", "/subscriptions/" + subscription + "/providers/Microsoft.Compute/locations/" + location}, func(value any) []Check {
		rows, list := value.([]any)
		if (list && len(rows) > 0) || len(object(value)) > 0 {
			return []Check{{"quota API", Pass, "Compute quota limits query succeeded; usage checked separately."}}
		}
		return []Check{{"quota API", Unknown, "Compute quota response was empty or had an unexpected shape."}}
	})
	query("compute quota", []string{"vm", "list-usage", "--location", location, "--subscription", subscription}, func(value any) []Check {
		return quotaChecks(value, family)
	})
	add("AKS Automatic regional support", Unknown, "The AKS version endpoint does not prove Automatic SKU support or capacity in this region.")
	add("AKS network/system capacity", Unknown, "Network quotas, managed system/surge nodes, Gateway capacity, CIDR overlap, and live allocation are not verified.")
	query("PostgreSQL SKU", []string{"postgres", "flexible-server", "list-skus", "--location", location, "--subscription", subscription}, func(value any) []Check {
		return []Check{postgresSKUCheck(value, v["POSTGRES_SKU_NAME"], v["POSTGRES_SKU_TIER"], location)}
	})
	add("PostgreSQL version and quota", Unknown, "PostgreSQL "+v["POSTGRES_VERSION"]+" regional version support, pgvector availability, quota, and allocation require separate verification.")
	return checks
}

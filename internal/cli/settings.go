package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type Setting struct {
	Name   string `json:"name"`
	Value  string `json:"value"`
	Source string `json:"source"`
}

var defaults = []Setting{
	{Name: "AZURE_LOCATION", Value: "westeurope"},
	{Name: "AZURE_AI_LOCATION", Value: "westeurope"},
	{Name: "AKS_KUBERNETES_VERSION", Value: "1.36"},
	{Name: "POSTGRES_VERSION", Value: "16"},
	{Name: "POSTGRES_SKU_NAME", Value: "Standard_D2s_v3"},
	{Name: "POSTGRES_SKU_TIER", Value: "GeneralPurpose"},
	{Name: "AZURE_AI_MODE", Value: "managed"},
}

func resolveSettings(env map[string]string, overrides map[string]*string) ([]Setting, map[string]string) {
	settings := make([]Setting, 0, len(defaults))
	values := make(map[string]string, len(defaults))
	for _, def := range defaults {
		setting := Setting{Name: def.Name, Value: def.Value, Source: "default"}
		if value := env[def.Name]; value != "" {
			setting.Value, setting.Source = value, "environment"
		}
		if value := overrides[def.Name]; value != nil {
			setting.Value, setting.Source = *value, "option"
		}
		settings = append(settings, setting)
		values[setting.Name] = setting.Value
	}
	return settings, values
}

func environmentValues(ctx context.Context, runner commandRunner, lookup func(string) (string, bool)) (map[string]string, error) {
	names := []string{
		"AZURE_ENV_NAME", "AZURE_LOCATION", "AZURE_AI_LOCATION", "AZURE_SUBSCRIPTION_ID",
		"AZURE_TENANT_ID", "AKS_KUBERNETES_VERSION", "POSTGRES_VERSION", "POSTGRES_SKU_NAME",
		"POSTGRES_SKU_TIER", "AZURE_AI_MODE", "PROVISION_POSTGRES", "POSTGRES_ADMIN_PASSWORD",
	}
	_, azdErr := runner.LookPath("azd")
	values := map[string]string{}
	allowed := map[string]bool{}
	for _, name := range names {
		allowed[name] = true
		if value, ok := lookup(name); ok && !(azdErr == nil && isTarget(name)) {
			values[name] = value
		}
	}
	if azdErr != nil {
		return values, nil
	}
	output, err := runner.Run(ctx, 20*time.Second, "", "azd", "env", "get-values")
	if err != nil {
		return values, err
	}
	for _, line := range strings.Split(output, "\n") {
		key, raw, ok := strings.Cut(line, "=")
		if !ok || !allowed[key] {
			continue
		}
		if _, exists := values[key]; exists && !isTarget(key) {
			continue
		}
		raw = strings.TrimSpace(raw)
		var decoded string
		if json.Unmarshal([]byte(raw), &decoded) == nil {
			values[key] = decoded
		} else if !strings.HasPrefix(raw, `"`) {
			values[key] = strings.Trim(raw, "'")
		} else {
			return values, fmt.Errorf("selected azd environment contains an invalid quoted value for %s; inspect it with azd env get-values", key)
		}
	}
	return values, nil
}

func isTarget(name string) bool { return name == "AZURE_SUBSCRIPTION_ID" || name == "AZURE_TENANT_ID" }

func projectRoot() (string, error) {
	dir, err := os.Getwd()
	if err != nil {
		return "", err
	}
	for {
		if info, err := os.Stat(filepath.Join(dir, ".azure", "deployment-plan.md")); err == nil && !info.IsDir() {
			return dir, nil
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return "", &projectError{}
		}
		dir = parent
	}
}

type projectError struct{}

func (*projectError) Error() string { return "run from the azEthel checkout" }

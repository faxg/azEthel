package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

type diagnoseOptions struct {
	checkRefs, checkAzure, managedDomain bool
	appRef, flowRef                      *string
}

func (a *App) diagnoseChecks(ctx context.Context, options diagnoseOptions, v, env map[string]string, envErr error) []Check {
	var checks []Check
	add := func(name string, status Status, detail string) { checks = append(checks, Check{name, status, detail}) }
	available := map[string]bool{}
	if envErr != nil {
		add("azd environment", Unknown, "Cannot read the selected azd environment: "+envErr.Error())
	}
	for _, name := range []string{"git", "az", "azd", "kubectl", "kubelogin", "kustomize"} {
		path, err := a.runner.LookPath(name)
		available[name] = err == nil
		if name == "kustomize" {
			continue
		}
		if err != nil {
			add(name, Fail, "Install "+name+" and rerun.")
		} else {
			add(name, Pass, path)
		}
	}
	runCheck := func(name, detail string, timeout time.Duration, args ...string) {
		if ctx.Err() != nil {
			return
		}
		output, err := a.runner.Run(ctx, timeout, "", args...)
		if err != nil {
			add(name, Fail, err.Error())
		} else if output == "" && detail == "" {
			add(name, Fail, "The tool did not report a version; run it directly for details.")
		} else if detail != "" {
			add(name, Pass, detail)
		} else {
			add(name, Pass, output)
		}
	}
	if available["azd"] {
		runCheck("azd version", "", 20*time.Second, "azd", "version")
	}
	if available["kubelogin"] {
		runCheck("kubelogin version", "", 20*time.Second, "kubelogin", "--version")
	}
	if available["az"] {
		raw, err := a.runner.Run(ctx, 20*time.Second, "", "az", "version", "--output", "json")
		var version map[string]any
		valid := err == nil && json.Unmarshal([]byte(raw), &version) == nil
		value := text(version["azure-cli"])
		parts := versionPattern.FindStringSubmatch(value)
		valid = valid && parts != nil
		if valid {
			major, majorErr := strconv.Atoi(parts[1])
			minor, minorErr := strconv.Atoi(parts[2])
			valid = majorErr == nil && minorErr == nil && (major > 2 || (major == 2 && minor >= 86))
		}
		if valid {
			add("Azure CLI version", Pass, value)
		} else {
			detail := "Expected Azure CLI >= 2.86.0. Run az version --output json for details."
			if err != nil {
				detail = err.Error() + ". " + detail
			}
			add("Azure CLI version", Fail, detail)
		}
		runCheck("Bicep CLI", "", 30*time.Second, "az", "bicep", "version")
		runCheck("ACR Tasks build command", "Azure CLI exposes az acr build.", 20*time.Second, "az", "acr", "build", "--help")
		add("ACR Tasks eligibility", Unknown, "Subscription permissions, regional build availability, and task quotas are not verified.")
	}
	root, err := a.root()
	if err != nil {
		add("project", Fail, err.Error())
	} else {
		var missing []string
		for _, path := range []string{"azure.yaml", "infra/main.bicep", "infra/main.parameters.json", "k8s/base/kustomization.yaml", "k8s/overlays/azure-demo/kustomization.yaml"} {
			if info, err := os.Stat(filepath.Join(root, path)); err != nil || info.IsDir() {
				missing = append(missing, path)
			}
		}
		if len(missing) > 0 {
			add("project", Fail, "Missing: "+strings.Join(missing, ", "))
		} else {
			add("project", Pass, "Required deployment files present.")
		}
		add("application workloads", Fail, "EthelApp/EthelFlow Deployments, Services, probes, bootstrap Jobs, NetworkPolicies, Gateway and HTTPRoute are not available.")
		checks = append(checks, regionChecks(root, v["AZURE_LOCATION"], v["AZURE_AI_LOCATION"])...)
		if available["az"] {
			runCheck("Bicep template", "The main template and referenced modules compile.", time.Minute,
				"az", "bicep", "build", "--file", filepath.Join(root, "infra", "main.bicep"), "--stdout")
		}
		overlay := filepath.Join(root, "k8s", "overlays", "azure-demo")
		switch {
		case available["kustomize"]:
			runCheck("Kustomize", "The Azure demo overlay renders.", 30*time.Second, "kustomize", "build", overlay)
		case available["kubectl"]:
			runCheck("Kustomize", "The Azure demo overlay renders.", 30*time.Second, "kubectl", "kustomize", overlay)
		default:
			add("Kustomize", Fail, "Install kustomize or kubectl to render the overlay.")
		}
		if available["kubectl"] {
			raw, err := a.runner.Run(ctx, 20*time.Second, "", "kubectl", "version", "--client", "-o", "json")
			var client map[string]any
			c := Check{"kubectl version", Unknown, "Cannot verify client compatibility; select a valid AKS version and inspect kubectl version --client -o json."}
			if err != nil {
				c.Detail = "Cannot verify client compatibility: " + err.Error()
			} else if json.Unmarshal([]byte(raw), &client) == nil {
				minorRaw := object(client["clientVersion"])["minor"]
				minor, minorErr := strconv.Atoi(minorPattern.FindString(text(minorRaw)))
				target := aksPattern.FindStringSubmatch(v["AKS_KUBERNETES_VERSION"])
				if minorErr == nil && target != nil {
					targetMinor, _ := strconv.Atoi(target[1])
					c.Status = Fail
					if minor >= targetMinor-1 && minor <= targetMinor+1 {
						c.Status = Pass
					}
					c.Detail = fmt.Sprintf("Client minor %d; target minor %d. Kubernetes clients more than one minor away are unsupported.", minor, targetMinor)
				}
			}
			checks = append(checks, c)
		}
	}
	checks = append(checks, configurationChecks(v, env)...)
	if options.checkRefs || options.appRef != nil || options.flowRef != nil {
		checks = append(checks, sourceChecks(ctx, a.runner, a.sources, options.appRef, options.flowRef)...)
	} else {
		add("source refs", Unknown, "Run diagnose --check-refs to verify both selected sources.")
	}
	if options.checkAzure && ctx.Err() == nil {
		permittedLocation := ""
		for _, c := range checks {
			if c.Name == "application region" && c.Status == Pass {
				permittedLocation = v["AZURE_LOCATION"]
			}
		}
		targets := map[string]string{}
		if available["azd"] && envErr == nil {
			targets = env
		}
		checks = append(checks, liveChecks(ctx, a.runner, v, targets, permittedLocation, options.managedDomain)...)
	}
	add("Azure readiness", Unknown, "Full permissions, services, configuration, model compatibility, network quota, system/surge headroom and live capacity are not verified.")
	return checks
}

func nextSteps(checks []Check, sourceRequested bool) []string {
	var steps, missing []string
	bicep, workloads, sourceFailed := false, false, false
	for _, c := range checks {
		if c.Status == Fail && installURLs[c.Name] != "" {
			missing = append(missing, c.Name)
		}
		bicep = bicep || (c.Name == "Bicep CLI" && c.Status == Fail)
		workloads = workloads || (c.Name == "application workloads" && c.Status != Pass)
		sourceFailed = sourceFailed || ((c.Name == "ethelapp" || c.Name == "ethelflow") && c.Status != Pass)
	}
	if len(missing) > 0 {
		step := "Install missing tools: " + strings.Join(missing, ", ") + ". Ensure they are on PATH, then rerun."
		for _, name := range missing {
			step += "\n  " + name + ": " + installURLs[name]
		}
		steps = append(steps, step)
	}
	if bicep {
		steps = append(steps, "Check Bicep CLI; installation help:\n  "+bicepInstallURL)
	}
	if !sourceRequested {
		steps = append(steps, "Verify source refs: ./azethel diagnose --check-refs (keep your other options).")
	} else if sourceFailed {
		steps = append(steps, "Resolve the source errors above and rerun the same command.")
	}
	if workloads {
		steps = append(steps, "Deployment is blocked: workloads are not implemented. See .azure/deployment-plan.md; do not provision or apply the overlay.")
	} else if !allPassed(checks) {
		steps = append(steps, "Review the specific FAIL and UNKNOWN checks above before deployment.")
	}
	return steps
}

func allPassed(checks []Check) bool {
	for _, c := range checks {
		if c.Status != Pass {
			return false
		}
	}
	return true
}

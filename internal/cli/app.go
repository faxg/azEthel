package cli

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"runtime"
	"time"
)

// Request is the private JSON contract between the shell and the check worker.
type Request struct {
	Command       string             `json:"command"`
	CheckRefs     bool               `json:"check_refs,omitempty"`
	CheckAzure    bool               `json:"check_azure,omitempty"`
	ManagedDomain bool               `json:"managed_domain,omitempty"`
	AppRef        *string            `json:"app_ref,omitempty"`
	FlowRef       *string            `json:"flow_ref,omitempty"`
	Overrides     map[string]*string `json:"overrides,omitempty"`
	SkipPricing   bool               `json:"skip_pricing,omitempty"`
}

type App struct {
	out, errOut io.Writer
	version     string
	runner      commandRunner
	lookup      func(string) (string, bool)
	root        func() (string, error)
	client      *http.Client
	sources     []source
}

func New(out, errOut io.Writer, version string) *App {
	return &App{
		out: out, errOut: errOut, version: version, runner: systemRunner{},
		lookup: os.LookupEnv, root: projectRoot, sources: sources,
		client: &http.Client{Timeout: 15 * time.Second},
	}
}

type report struct {
	Command   string        `json:"command"`
	Ready     bool          `json:"ready"`
	Settings  []Setting     `json:"settings"`
	Checks    []Check       `json:"checks"`
	Cost      *CostEstimate `json:"cost,omitempty"`
	NextSteps []string      `json:"next_steps"`
}

func (a *App) Execute(ctx context.Context, request Request) int {
	if ctx.Err() != nil {
		fmt.Fprintln(a.errOut, "Interrupted.")
		return 130
	}
	switch request.Command {
	case "version":
		if err := json.NewEncoder(a.out).Encode(struct {
			Version string `json:"version"`
			Go      string `json:"go"`
			OS      string `json:"os"`
			Arch    string `json:"arch"`
		}{a.version, runtime.Version(), runtime.GOOS, runtime.GOARCH}); err != nil {
			fmt.Fprintln(a.errOut, "Error: could not write version JSON.")
			return 1
		}
		return 0
	case "diagnose", "refs", "estimate", "price":
	default:
		fmt.Fprintln(a.errOut, "Error: unknown check-worker operation.")
		return 2
	}
	for key, value := range request.Overrides {
		known := false
		for _, setting := range defaults {
			known = known || setting.Name == key
		}
		if !known || value == nil {
			fmt.Fprintln(a.errOut, "Error: invalid check-worker setting.")
			return 2
		}
	}
	r := a.runReport(ctx, request)
	if ctx.Err() != nil {
		fmt.Fprintln(a.errOut, "Interrupted.")
		return 130
	}
	encoder := json.NewEncoder(a.out)
	encoder.SetIndent("", "  ")
	if err := encoder.Encode(r); err != nil {
		fmt.Fprintln(a.errOut, "Error: could not write JSON report.")
		return 1
	}
	// A completed report is a successful worker transaction, not deployment readiness.
	// The shell derives the public exit code from command and ready.
	return 0
}

func (a *App) runReport(ctx context.Context, request Request) report {
	name := request.Command
	r := report{Command: name, Checks: []Check{}, Settings: []Setting{}, NextSteps: []string{}}
	options := diagnoseOptions{
		checkRefs: request.CheckRefs, checkAzure: request.CheckAzure,
		managedDomain: request.ManagedDomain, appRef: request.AppRef, flowRef: request.FlowRef,
	}
	if name == "refs" {
		r.Checks = sourceChecks(ctx, a.runner, a.sources, options.appRef, options.flowRef)
		if !allPassed(r.Checks) {
			r.NextSteps = append(r.NextSteps, "Resolve the source errors above and rerun this command.")
		}
		r.Ready = allPassed(r.Checks)
		return r
	}
	var env map[string]string
	var envErr error
	if name != "price" {
		env, envErr = environmentValues(ctx, a.runner, a.lookup)
	}
	settings, values := resolveSettings(env, request.Overrides)
	r.Settings = settings
	if name == "diagnose" {
		r.Checks = a.diagnoseChecks(ctx, options, values, env, envErr)
		r.NextSteps = nextSteps(r.Checks, options.checkRefs || options.appRef != nil || options.flowRef != nil)
	} else {
		r.Command, r.Settings = "estimate", nil
		for _, setting := range settings {
			if setting.Name == "AZURE_LOCATION" || setting.Name == "POSTGRES_SKU_NAME" || setting.Name == "POSTGRES_SKU_TIER" {
				r.Settings = append(r.Settings, setting)
			}
		}
		if envErr != nil {
			r.Checks = append(r.Checks, Check{"azd environment", Unknown, envErr.Error()})
		}
	}
	lookupPrice := name == "estimate" || name == "price"
	for _, setting := range settings {
		if setting.Name == "AZURE_LOCATION" && setting.Source != "default" {
			lookupPrice = true
		}
	}
	if lookupPrice && !request.SkipPricing && ctx.Err() == nil {
		priceCtx, cancel := context.WithTimeout(ctx, 2*time.Minute)
		estimate := (pricing{a.client}).estimate(priceCtx, values["AZURE_LOCATION"], values["POSTGRES_SKU_NAME"], values["POSTGRES_SKU_TIER"])
		cancel()
		r.Cost = &estimate
	}
	r.Ready = name == "diagnose" && allPassed(r.Checks)
	return r
}

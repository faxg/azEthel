package cli

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/spf13/cobra"
)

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

type exitError struct{ code int }

func (e exitError) Error() string { return fmt.Sprintf("exit status %d", e.code) }

func (a *App) Execute(ctx context.Context, args []string) int {
	output, noColor, noProgress := "text", false, false
	root := &cobra.Command{
		Use: "azethel", Short: "Your Ethel-on-Azure operator companion",
		Version:       a.version,
		Long:          "Check readiness, verify sources, and understand costs before touching Azure.",
		SilenceErrors: true, SilenceUsage: true,
		CompletionOptions: cobra.CompletionOptions{HiddenDefaultCmd: true},
	}
	root.SetOut(a.out)
	root.SetErr(a.errOut)
	root.SetArgs(args)
	root.SetVersionTemplate("azEthel {{.Version}}\n")
	root.PersistentFlags().StringVarP(&output, "output", "o", "text", "Report format: text or json")
	root.PersistentFlags().BoolVar(&noColor, "no-color", false, "Disable color (also honors NO_COLOR)")
	root.PersistentFlags().BoolVar(&noProgress, "no-progress", false, "Disable terminal progress")
	makeUI := func() *ui { return newUI(a.out, a.errOut, noColor, noProgress || output == "json") }
	var helpErr error
	root.SetHelpFunc(func(cmd *cobra.Command, _ []string) { helpErr = makeUI().help(cmd) })
	root.RunE = func(cmd *cobra.Command, _ []string) error { return makeUI().help(cmd) }
	root.PersistentPreRunE = func(_ *cobra.Command, _ []string) error {
		if output != "text" && output != "json" {
			return fmt.Errorf("--output must be text or json")
		}
		return nil
	}
	root.Args = cobra.NoArgs
	root.AddCommand(&cobra.Command{
		Use: "version", Short: "Show CLI and Go runtime versions", Args: cobra.NoArgs,
		RunE: func(_ *cobra.Command, _ []string) error { return a.printVersion(output, makeUI()) },
	})
	for _, tool := range []string{"az", "azd"} {
		root.AddCommand(&cobra.Command{
			Use: tool + " [arguments...]", Short: "Run " + tool + " unchanged (raw passthrough)",
			DisableFlagParsing: true,
			RunE: func(_ *cobra.Command, _ []string) error {
				return fmt.Errorf("put %s immediately after azethel; its following arguments belong to the native tool", tool)
			},
		})
	}
	completion := &cobra.Command{
		Use: "completion [bash|zsh|fish|powershell]", Short: "Generate shell completion",
		ValidArgs: []string{"bash", "zsh", "fish", "powershell"},
		Args:      cobra.MatchAll(cobra.ExactArgs(1), cobra.OnlyValidArgs),
		RunE: func(_ *cobra.Command, args []string) error {
			switch args[0] {
			case "bash":
				return root.GenBashCompletionV2(a.out, true)
			case "zsh":
				return root.GenZshCompletion(a.out)
			case "fish":
				return root.GenFishCompletion(a.out, true)
			default:
				return root.GenPowerShellCompletionWithDesc(a.out)
			}
		},
	}
	root.AddCommand(completion)
	for _, name := range []string{"doctor", "refs", "estimate"} {
		options := doctorOptions{}
		var appRef, flowRef string
		selected := map[string]*string{}
		command := &cobra.Command{Use: name, Args: cobra.NoArgs}
		switch name {
		case "doctor":
			command.Short = "Check tools and deployment readiness (read-only)"
			command.Long = "Check local tooling, configuration, and unresolved deployment gates.\nFAIL or UNKNOWN yields exit code 1. Azure queries and source fetches are opt-in."
			command.Example = "./azethel doctor\n./azethel doctor --check-refs\n./azethel doctor --check-azure --location westeurope"
			command.Flags().BoolVar(&options.checkRefs, "check-refs", false, "Verify both sources over Git")
			command.Flags().BoolVar(&options.checkAzure, "check-azure", false, "Inspect Azure context, providers, SKU and quota (read-only)")
			command.Flags().BoolVar(&options.managedDomain, "managed-domain", false, "Inspect preview registration with --check-azure; does not opt in")
		case "refs":
			command.Short = "Fetch and verify pinned App and Flow source refs"
			command.Long = "Verify branches, tags or full commit SHAs and required build contracts.\nChecks source layout, not image build success or runtime compatibility."
			command.Example = "./azethel refs\n./azethel refs --app-ref refs/tags/my-release"
		case "estimate":
			command.Short = "Look up a partial monthly Azure retail estimate"
			command.Long = "Look up current public Azure retail prices in USD without Azure sign-in.\nA partial subtotal is not a full bill: the total always remains UNKNOWN."
			command.Example = "./azethel estimate --location westeurope\n./azethel estimate --output json"
		}
		if name != "estimate" {
			command.Flags().StringVar(&appRef, "app-ref", "", "App branch, tag or full commit SHA")
			command.Flags().StringVar(&flowRef, "flow-ref", "", "Flow branch, tag or full commit SHA")
		}
		if name != "refs" {
			for _, flag := range []struct{ name, key, help string }{
				{"location", "AZURE_LOCATION", "Application Azure region"},
				{"ai-location", "AZURE_AI_LOCATION", "AI Azure region"},
				{"kubernetes-version", "AKS_KUBERNETES_VERSION", "AKS Kubernetes major.minor or patch version"},
				{"postgres-version", "POSTGRES_VERSION", "PostgreSQL major version"},
				{"postgres-sku-name", "POSTGRES_SKU_NAME", "PostgreSQL compute SKU"},
				{"postgres-sku-tier", "POSTGRES_SKU_TIER", "PostgreSQL tier: Burstable, GeneralPurpose, MemoryOptimized"},
				{"ai-mode", "AZURE_AI_MODE", "AI mode: managed, existing, disabled"},
			} {
				if name == "estimate" && flag.name != "location" && !strings.HasPrefix(flag.name, "postgres-sku-") {
					continue
				}
				selected[flag.key] = command.Flags().String(flag.name, "", flag.help)
				if flag.name == "ai-mode" {
					_ = command.RegisterFlagCompletionFunc(flag.name, cobra.FixedCompletions([]string{"managed", "existing", "disabled"}, cobra.ShellCompDirectiveNoFileComp))
				}
			}
		}
		command.RunE = func(cmd *cobra.Command, _ []string) error {
			if cmd.Flags().Changed("app-ref") {
				options.appRef = &appRef
			}
			if cmd.Flags().Changed("flow-ref") {
				options.flowRef = &flowRef
			}
			overrides := map[string]*string{}
			for key, value := range selected {
				if cmd.Flags().Changed(flagForSetting(key)) {
					overrides[key] = value
				}
			}
			err := a.runReport(cmd.Context(), name, options, overrides, output, makeUI())
			var exit exitError
			if err != nil && !errors.As(err, &exit) && cmd.Context().Err() == nil {
				fmt.Fprintf(a.errOut, "Error: %s\n", clean(err.Error()))
				return exitError{1}
			}
			return err
		}
		root.AddCommand(command)
	}
	_, err := root.ExecuteContextC(ctx)
	if err == nil {
		err = helpErr
	}
	if ctx.Err() != nil {
		fmt.Fprintln(a.errOut, "Interrupted.")
		return 130
	}
	if err == nil {
		return 0
	}
	var exit exitError
	if errors.As(err, &exit) {
		return exit.code
	}
	fmt.Fprintf(a.errOut, "Error: %s\nRun ./azethel --help for usage.\n", clean(err.Error()))
	return 2
}

func flagForSetting(key string) string {
	names := map[string]string{
		"AZURE_LOCATION": "location", "AZURE_AI_LOCATION": "ai-location",
		"AKS_KUBERNETES_VERSION": "kubernetes-version", "POSTGRES_VERSION": "postgres-version",
		"POSTGRES_SKU_NAME": "postgres-sku-name", "POSTGRES_SKU_TIER": "postgres-sku-tier",
		"AZURE_AI_MODE": "ai-mode",
	}
	return names[key]
}

func (a *App) runReport(ctx context.Context, name string, options doctorOptions, overrides map[string]*string, output string, u *ui) error {
	r := report{Command: name, Checks: []Check{}, Settings: []Setting{}, NextSteps: []string{}}
	if output == "text" {
		u.banner(a.version)
	}
	if name == "refs" {
		stop := u.progress("Fetching and verifying App and Flow source refs")
		r.Checks = sourceChecks(ctx, a.runner, a.sources, options.appRef, options.flowRef)
		if err := stop(); err != nil {
			return err
		}
		if !allPassed(r.Checks) {
			r.NextSteps = append(r.NextSteps, "Resolve the source errors above and rerun this command.")
		}
	} else {
		stop := u.progress("Reading the selected azd environment")
		env, envErr := environmentValues(ctx, a.runner, a.lookup)
		if err := stop(); err != nil {
			return err
		}
		settings, values := resolveSettings(env, overrides)
		r.Settings = settings
		if name == "doctor" {
			stop := u.progress("Checking tools, configuration and readiness gates")
			r.Checks = a.doctorChecks(ctx, options, values, env, envErr)
			if err := stop(); err != nil {
				return err
			}
			r.NextSteps = nextSteps(r.Checks, options.checkRefs || options.appRef != nil || options.flowRef != nil)
		} else {
			r.Settings = nil
			for _, setting := range settings {
				if setting.Name == "AZURE_LOCATION" || strings.HasPrefix(setting.Name, "POSTGRES_SKU_") {
					r.Settings = append(r.Settings, setting)
				}
			}
			if envErr != nil {
				r.Checks = append(r.Checks, Check{"azd environment", Unknown, envErr.Error()})
			}
		}
		lookupPrice := name == "estimate"
		for _, setting := range settings {
			if setting.Name == "AZURE_LOCATION" && setting.Source != "default" {
				lookupPrice = true
			}
		}
		// Show readiness before potentially slow price requests in interactive and piped text output.
		if output == "text" {
			u.settings(r.Settings)
			if len(r.Checks) > 0 {
				u.checks(r.Checks, "Readiness checks")
			}
		}
		if lookupPrice && ctx.Err() == nil {
			stop := u.progress("Looking up current Azure retail prices")
			priceCtx, cancel := context.WithTimeout(ctx, 2*time.Minute)
			estimate := (pricing{a.client}).estimate(priceCtx, values["AZURE_LOCATION"], values["POSTGRES_SKU_NAME"], values["POSTGRES_SKU_TIER"])
			cancel()
			if err := stop(); err != nil {
				return err
			}
			r.Cost = &estimate
		} else if output == "text" {
			u.line("\nCost estimate: not run automatically; run ./azethel estimate.")
		}
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	r.Ready = name != "estimate" && allPassed(r.Checks) && len(r.Checks) > 0
	if output == "json" {
		encoder := json.NewEncoder(a.out)
		encoder.SetIndent("", "  ")
		if err := encoder.Encode(r); err != nil {
			return fmt.Errorf("write JSON report: %w", err)
		}
	} else {
		if name == "refs" {
			u.checks(r.Checks, "Source checks")
		}
		if r.Cost != nil {
			u.cost(*r.Cost)
		}
		u.steps(r.NextSteps)
		if u.err != nil {
			return u.err
		}
	}
	if name != "estimate" && !r.Ready {
		return exitError{1}
	}
	return nil
}

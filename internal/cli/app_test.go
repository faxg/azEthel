package cli

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type fakeRunner struct {
	available map[string]bool
	run       func(string, []string) (string, error)
}

func (r fakeRunner) LookPath(name string) (string, error) {
	if r.available[name] {
		return "/tools/" + name, nil
	}
	return "", errors.New("not found")
}

func (r fakeRunner) Run(_ context.Context, _ time.Duration, dir string, args ...string) (string, error) {
	if r.run == nil {
		return "", fmt.Errorf("unexpected command: %s", strings.Join(args, " "))
	}
	return r.run(dir, args)
}

func testApp(t *testing.T) (*App, *bytes.Buffer, *bytes.Buffer) {
	t.Helper()
	var out, errOut bytes.Buffer
	app := New(&out, &errOut, "test")
	app.runner = fakeRunner{}
	app.lookup = func(string) (string, bool) { return "", false }
	root, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	app.root = func() (string, error) { return root, nil }
	app.client = &http.Client{Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
		t.Error("unexpected pricing request")
		return nil, errors.New("unexpected pricing request")
	})}
	return app, &out, &errOut
}

func TestHelpAndValidationDoNotRunChecks(t *testing.T) {
	for _, args := range [][]string{nil, {"--help"}, {"doctor", "--help"}, {"refs", "--help"}, {"estimate", "--help"}} {
		t.Run(strings.Join(args, " "), func(t *testing.T) {
			app, out, errOut := testApp(t)
			if code := app.Execute(t.Context(), args); code != 0 || errOut.Len() > 0 {
				t.Fatalf("code %d: %s", code, errOut)
			}
			if !strings.Contains(out.String(), banner) || strings.Contains(out.String(), "\x1b") {
				t.Fatalf("unclean help: %s", out)
			}
			if len(args) == 0 && !strings.Contains(out.String(), "Start here") {
				t.Fatal("missing quick start")
			}
		})
	}
	for _, args := range [][]string{{"doctro"}, {"doctor", "--output", "yaml"}, {"doctor", "extra"}, {"refs", "--location", "westeurope"}} {
		app, _, errOut := testApp(t)
		if code := app.Execute(t.Context(), args); code != 2 || errOut.Len() == 0 {
			t.Fatalf("%v: expected usage error, got %d: %s", args, code, errOut)
		}
	}
}

func TestDoctorJSONPreservesBlockersAndDoesNotExposeEnvironment(t *testing.T) {
	app, out, errOut := testApp(t)
	env := map[string]string{"POSTGRES_ADMIN_PASSWORD": "private-password", "PROVISION_POSTGRES": "true", "AZURE_SUBSCRIPTION_ID": "private-id"}
	app.lookup = func(key string) (string, bool) { value, ok := env[key]; return value, ok }
	code := app.Execute(t.Context(), []string{"doctor", "--output", "json"})
	var r report
	if err := json.Unmarshal(out.Bytes(), &r); err != nil {
		t.Fatalf("invalid JSON: %v\n%s", err, out)
	}
	if code != 1 || r.Ready || errOut.Len() > 0 {
		t.Fatalf("code=%d ready=%v stderr=%s", code, r.Ready, errOut)
	}
	for _, name := range []string{"application workloads", "PostgreSQL administrator secret", "git"} {
		if findCheck(t, r.Checks, name).Status != Fail {
			t.Errorf("%s must fail", name)
		}
	}
	if findCheck(t, r.Checks, "Azure readiness").Status != Unknown {
		t.Fatal("must not claim readiness")
	}
	if strings.Contains(out.String(), "private-") || strings.Contains(out.String(), banner) || strings.Contains(out.String(), "\x1b") {
		t.Fatalf("unsafe JSON: %s", out)
	}
	if len(r.Settings) != 7 || r.Settings[0].Source != "default" || r.Cost != nil {
		t.Fatalf("unexpected settings or automatic pricing: %+v", r)
	}
}

func TestSettingsPrecedenceAndEmptyOverride(t *testing.T) {
	override, empty := "westeurope", ""
	settings, values := resolveSettings(
		map[string]string{"AZURE_LOCATION": "northeurope", "AZURE_AI_MODE": "existing"},
		map[string]*string{"AZURE_LOCATION": &override, "POSTGRES_SKU_NAME": &empty},
	)
	if values["AZURE_LOCATION"] != override || settings[0].Source != "option" || values["POSTGRES_SKU_NAME"] != "" || values["AZURE_AI_MODE"] != "existing" {
		t.Fatalf("incorrect resolution: %+v", settings)
	}
	app, out, _ := testApp(t)
	if code := app.Execute(t.Context(), []string{"estimate", "--location=", "-o", "json"}); code != 0 {
		t.Fatalf("estimate code %d: %s", code, out)
	}
	var r report
	if err := json.Unmarshal(out.Bytes(), &r); err != nil {
		t.Fatal(err)
	}
	if r.Settings[0].Value != "" || r.Settings[0].Source != "option" || r.Cost == nil || r.Cost.Subtotal != "" {
		t.Fatalf("empty option fell back: %+v", r)
	}
}

func TestSelectedAzdTargetsOverrideShellAndFailureIsVisible(t *testing.T) {
	runner := fakeRunner{
		available: map[string]bool{"azd": true},
		run: func(_ string, args []string) (string, error) {
			if strings.Join(args, " ") != "azd env get-values" {
				t.Fatalf("unexpected command %v", args)
			}
			return "AZURE_SUBSCRIPTION_ID=\"selected\"\nAZURE_LOCATION=\"northeurope\"\nUNRELATED=\"private\"\nPOSTGRES_ADMIN_PASSWORD=\"akvs://sub/vault/key\"", nil
		},
	}
	env, err := environmentValues(t.Context(), runner, func(key string) (string, bool) {
		return map[string]string{"AZURE_SUBSCRIPTION_ID": "shell", "AZURE_TENANT_ID": "shell-tenant", "AZURE_LOCATION": "westeurope"}[key], true
	})
	if err != nil || env["AZURE_SUBSCRIPTION_ID"] != "selected" || env["AZURE_TENANT_ID"] != "" || env["AZURE_LOCATION"] != "westeurope" || env["UNRELATED"] != "" {
		t.Fatalf("unsafe environment selection: %v, %v", env, err)
	}
	app, out, _ := testApp(t)
	app.runner = fakeRunner{available: map[string]bool{"azd": true}, run: func(string, []string) (string, error) { return "", errors.New("not selected") }}
	if code := app.Execute(t.Context(), []string{"doctor", "-o", "json"}); code != 1 {
		t.Fatalf("code %d", code)
	}
	var r report
	if err := json.Unmarshal(out.Bytes(), &r); err != nil {
		t.Fatal(err)
	}
	if findCheck(t, r.Checks, "azd environment").Status != Unknown {
		t.Fatal("failed environment hidden")
	}
}

func TestDoctorMissingArtifactsAndInvalidKubernetesVersion(t *testing.T) {
	app, _, _ := testApp(t)
	app.root = func() (string, error) { return t.TempDir(), nil }
	app.runner = fakeRunner{available: map[string]bool{"kubectl": true}, run: func(string, []string) (string, error) {
		return `{"clientVersion":{"minor":"36+"}}`, nil
	}}
	_, v := resolveSettings(nil, nil)
	v["AKS_KUBERNETES_VERSION"] = "invalid"
	checks := app.doctorChecks(t.Context(), doctorOptions{}, v, nil, nil)
	if !strings.Contains(findCheck(t, checks, "project").Detail, "Missing: azure.yaml, infra/main.bicep") {
		t.Fatal("missing artifacts did not block")
	}
	if findCheck(t, checks, "AKS Kubernetes version").Status != Fail || findCheck(t, checks, "kubectl version").Status != Unknown {
		t.Fatal("invalid Kubernetes version was accepted")
	}
}

func TestCompletionVersionAndCancellation(t *testing.T) {
	for _, shell := range []string{"bash", "zsh", "fish", "powershell"} {
		app, out, _ := testApp(t)
		if code := app.Execute(t.Context(), []string{"completion", shell}); code != 0 || out.Len() == 0 || strings.Contains(out.String(), banner) {
			t.Fatalf("bad completion for %s: %d", shell, code)
		}
	}
	app, out, _ := testApp(t)
	if code := app.Execute(t.Context(), []string{"version", "-o", "json"}); code != 0 || !json.Valid(out.Bytes()) {
		t.Fatalf("bad version output: %s", out)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	app, out, errOut := testApp(t)
	if code := app.Execute(ctx, []string{"doctor", "-o", "json"}); code != 130 || out.Len() != 0 || !strings.Contains(errOut.String(), "Interrupted") {
		t.Fatalf("bad cancellation: %d %s %s", code, out, errOut)
	}
}

func TestTerminalWrappingPlainOutputAndControlSanitization(t *testing.T) {
	for _, width := range []int{32, 60, 100} {
		var output bytes.Buffer
		u := newUI(&output, io.Discard, true, true)
		u.terminal, u.width = true, width
		u.checks([]Check{{"long check name", Fail, "A literal [value] followed by enough text to wrap. " + strings.Repeat("x", 160) + "\x1b[31mred\x1b[0m\x07"}}, "Readiness")
		for _, line := range strings.Split(output.String(), "\n") {
			if len(line) > width {
				t.Errorf("width %d exceeded: %q", width, line)
			}
		}
		if strings.ContainsAny(output.String(), "\x1b\x07") || !strings.Contains(output.String(), "[value]") {
			t.Fatalf("unsafe or lost detail: %s", &output)
		}
	}
}

func TestNativeTextOutputIsPlainAndActionable(t *testing.T) {
	app, out, errOut := testApp(t)
	if code := app.Execute(t.Context(), []string{"doctor"}); code != 1 || errOut.Len() != 0 {
		t.Fatalf("code=%d stderr=%s", code, errOut)
	}

	for _, expected := range []string{"FAIL    application workloads", "UNKNOWN Azure readiness", "Cost estimate: not run automatically", "Install missing tools", "do not provision or apply the overlay", "doctor --check-refs"} {
		if !strings.Contains(out.String(), expected) {
			t.Errorf("missing %q", expected)
		}
	}
	if strings.Contains(out.String(), "\x1b") || strings.Contains(out.String(), banner) {
		t.Fatal("piped output contains decoration")
	}
}

func TestBrokenOutputIsAnExplicitFailure(t *testing.T) {
	app, _, errOut := testApp(t)
	app.out = brokenWriter{}
	if code := app.Execute(t.Context(), []string{"doctor", "-o", "json"}); code != 1 || !strings.Contains(errOut.String(), "write JSON report") {
		t.Fatalf("write failure hidden: code=%d stderr=%s", code, errOut)
	}
}

type brokenWriter struct{}

func (brokenWriter) Write([]byte) (int, error) { return 0, errors.New("output unavailable") }

func TestCommandRunnerRedactsFailuresAndBoundsExecution(t *testing.T) {
	if _, err := (systemRunner{}).LookPath("sh"); err != nil {
		t.Skip("requires sh")
	}
	runner := systemRunner{}
	_, err := runner.Run(t.Context(), time.Second, "", "sh", "-c", "echo private >&2; exit 7", "secret-argument")
	if err == nil || strings.Contains(err.Error(), "private") || strings.Contains(err.Error(), "secret-argument") || !strings.Contains(err.Error(), "code 7") {
		t.Fatalf("unsafe error: %v", err)
	}
	_, err = runner.Run(t.Context(), 10*time.Millisecond, "", "sh", "-c", "exec sleep 5")
	if err == nil || !strings.Contains(err.Error(), "within") {
		t.Fatalf("timeout not enforced: %v", err)
	}
}

func findCheck(t *testing.T, checks []Check, name string) Check {
	t.Helper()
	for _, c := range checks {
		if c.Name == name {
			return c
		}
	}
	t.Fatalf("missing check %s", name)
	return Check{}
}

func writeFixture(t *testing.T, root, name, content string) {
	t.Helper()
	path := filepath.Join(root, name)
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}
}

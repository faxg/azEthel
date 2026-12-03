//go:build !windows

package cli

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"unicode/utf8"
)

func shellFixture(t *testing.T) (string, []string) {
	t.Helper()
	if _, err := exec.LookPath("jq"); err != nil {
		t.Fatal("jq is required for shell CLI tests")
	}
	root, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	for _, file := range []string{"azethel", "scripts/report.jq", "scripts/completion.sh"} {
		content, err := os.ReadFile(filepath.Join(root, file))
		if err != nil {
			t.Fatal(err)
		}
		writeFixture(t, dir, file, string(content))
	}
	writeFixture(t, dir, ".build/azethel-core", `#!/bin/sh
cat >"$REQUEST_LOG"
if [ "${CORE_WAIT:-}" = true ]; then sleep 0.3; fi
if [ "${CORE_FAIL:-}" = true ]; then echo "Worker failed" >&2; exit 7; fi
if [ -n "${PRICE_REPORT:-}" ] && [ "$(jq -r .command "$REQUEST_LOG")" = price ]; then
  cat "$PRICE_REPORT"
  exit
fi
cat "$TEST_REPORT"
`)
	writeFixture(t, dir, "fixture.json", `{
  "command":"diagnose","ready":false,
  "settings":[{"name":"AZURE_LOCATION","value":"westeurope","source":"default"}],
  "checks":[
    {"name":"application workloads","status":"FAIL","detail":"Not implemented; do not provision or apply the overlay."},
    {"name":"Azure readiness","status":"UNKNOWN","detail":"A literal [value] and \u001b[31mred\u001b[0m\u0007."}
  ],
  "next_steps":["Install missing tools and rerun diagnose --check-refs."]
}`)
	for _, file := range []string{"azethel", ".build/azethel-core"} {
		if err := os.Chmod(filepath.Join(dir, file), 0755); err != nil {
			t.Fatal(err)
		}
	}
	env := append(os.Environ(), "TEST_REPORT="+filepath.Join(dir, "fixture.json"), "REQUEST_LOG="+filepath.Join(dir, "request.json"))
	return dir, env
}

func runShell(t *testing.T, dir string, env []string, args ...string) (string, string, int) {
	t.Helper()
	cmd := exec.Command(filepath.Join(dir, "azethel"), args...)
	cmd.Env = env
	var out, errOut strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &errOut
	_ = cmd.Run()
	if cmd.ProcessState == nil {
		t.Fatal("CLI did not start")
	}
	return out.String(), errOut.String(), cmd.ProcessState.ExitCode()
}

func TestShellHelpCompletionAndValidationNeedNoWorker(t *testing.T) {
	dir, env := shellFixture(t)
	if err := os.Remove(filepath.Join(dir, ".build/azethel-core")); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{nil, {"--help"}, {"help"}, {"diagnose", "--help"}, {"refs", "--help"}, {"estimate", "--help"}, {"ui", "--help"}, {"help", "ui"}} {
		out, errOut, code := runShell(t, dir, env, args...)
		if code != 0 || errOut != "" || !strings.Contains(out, "azEthel") || strings.Contains(out, "\x1b") {
			t.Fatalf("%v: code %d, %s %s", args, code, out, errOut)
		}
		if strings.Contains(out, "==[") || strings.Contains(out, "operator companion") || !strings.Contains(out, "menu, ui") || !strings.Contains(out, "diagnose") {
			t.Fatalf("outdated help: %s", out)
		}
	}
	for _, shell := range []string{"bash", "zsh", "fish", "powershell"} {
		out, errOut, code := runShell(t, dir, env, "completion", shell)
		if code != 0 || out == "" || errOut != "" || strings.Contains(out, "==[") ||
			!regexp.MustCompile(`\bui\b`).MatchString(out) || !regexp.MustCompile(`\bdiagnose\b`).MatchString(out) {
			t.Fatalf("%s completion: %d %s %s", shell, code, out, errOut)
		}
	}
	for _, args := range [][]string{{"diagnoes"}, {"diagnose", "--output", "yaml"}, {"diagnose", "extra"}, {"refs", "--location", "westeurope"}, {"diagnose", "--location"}, {"diagnose", "--check-refs=maybe"}, {"menu"}, {"ui"}} {
		_, errOut, code := runShell(t, dir, env, args...)
		if code != 2 || errOut == "" {
			t.Fatalf("%v: expected usage error, got %d: %s", args, code, errOut)
		}
	}
	_, errOut, code := runShell(t, dir, env, "diagnose")
	if code != 127 || !strings.Contains(errOut, "Launch never builds") {
		t.Fatalf("missing worker was hidden: %d %s", code, errOut)
	}
}

func TestShellPlainJSONAndExitContracts(t *testing.T) {
	dir, env := shellFixture(t)
	out, errOut, code := runShell(t, dir, env, "diagnose")
	if code != 1 || errOut != "" || strings.ContainsAny(out, "\x1b\x07") || strings.Contains(out, "==[") {
		t.Fatalf("unclean report: %d %q %q", code, out, errOut)
	}
	for _, expected := range []string{"FAIL    application workloads", "UNKNOWN Azure readiness", "Cost estimate: not run automatically", "[value]", "Next steps", "do not provision"} {
		if !strings.Contains(out, expected) {
			t.Errorf("missing %q: %s", expected, out)
		}
	}
	for _, outputFlag := range []string{"--output=json", "-ojson"} {
		out, errOut, code = runShell(t, dir, env, "diagnose", outputFlag)
		var r report
		if code != 1 || errOut != "" || json.Unmarshal([]byte(out), &r) != nil || r.Command != "diagnose" || r.Ready || len(r.Checks) != 2 {
			t.Fatalf("bad JSON contract: %d %s %s", code, out, errOut)
		}
	}
	_, _, code = runShell(t, dir, env, "estimate")
	if code != 0 {
		t.Fatal("informational estimates must not use readiness as their exit code")
	}
}

func TestShellQuotesRequestsAndSurfacesWorkerFailures(t *testing.T) {
	dir, env := shellFixture(t)
	ref := "$(touch " + filepath.Join(dir, "must-not-exist") + ")"
	_, errOut, code := runShell(t, dir, env, "diagnose", "--location=", "--app-ref", ref, "--check-refs=false", "-o", "json")
	if code != 1 || errOut != "" {
		t.Fatalf("bad request: %d %s", code, errOut)
	}
	content, err := os.ReadFile(filepath.Join(dir, "request.json"))
	if err != nil {
		t.Fatal(err)
	}
	var request Request
	if err := json.Unmarshal(content, &request); err != nil || request.AppRef == nil || *request.AppRef != ref ||
		request.CheckRefs || request.Overrides["AZURE_LOCATION"] == nil || *request.Overrides["AZURE_LOCATION"] != "" {
		t.Fatalf("arguments were changed: %v %s", err, content)
	}
	if _, err := os.Stat(filepath.Join(dir, "must-not-exist")); !os.IsNotExist(err) {
		t.Fatal("argument executed as shell code")
	}
	_, errOut, code = runShell(t, dir, append(env, "CORE_FAIL=true"), "diagnose")
	if code != 7 || !strings.Contains(errOut, "Worker failed") {
		t.Fatalf("worker failure was swallowed: %d %s", code, errOut)
	}
	for _, invalid := range []string{"invalid JSON", "{}", `{"version":"unexpected"}`, "{} {}"} {
		if err := os.WriteFile(filepath.Join(dir, "fixture.json"), []byte(invalid), 0600); err != nil {
			t.Fatal(err)
		}
		_, errOut, code = runShell(t, dir, env, "diagnose")
		if code == 0 || !strings.Contains(errOut, "invalid JSON") {
			t.Fatalf("invalid worker output was accepted: %d %s", code, errOut)
		}
	}
}

func TestShellDisplaysReadinessBeforePrices(t *testing.T) {
	dir, env := shellFixture(t)
	content, err := os.ReadFile(filepath.Join(dir, "fixture.json"))
	if err != nil {
		t.Fatal(err)
	}
	content = []byte(strings.ReplaceAll(string(content), `"source":"default"`, `"source":"option"`))
	if err := os.WriteFile(filepath.Join(dir, "fixture.json"), content, 0600); err != nil {
		t.Fatal(err)
	}
	writeFixture(t, dir, "price.json", `{
	  "command":"estimate","ready":false,"settings":[],"checks":[],"next_steps":[],
	  "cost":{"retrieved_at":"fixture","assumptions":[],"items":[],"exclusions":[],"total_status":"UNKNOWN"}
	}`)
	out, errOut, code := runShell(t, dir, append(env, "PRICE_REPORT="+filepath.Join(dir, "price.json")), "diagnose")
	readiness, prices := strings.Index(out, "Readiness checks"), strings.Index(out, "Monthly Azure retail estimate")
	if code != 1 || errOut != "" || readiness < 0 || prices <= readiness || strings.Contains(out, "not run automatically") {
		t.Fatalf("staged output regressed: %d %s %s", code, out, errOut)
	}
	content, err = os.ReadFile(filepath.Join(dir, "request.json"))
	if err != nil {
		t.Fatal(err)
	}
	var request Request
	if err := json.Unmarshal(content, &request); err != nil || request.Command != "price" ||
		request.Overrides["AZURE_LOCATION"] == nil || *request.Overrides["AZURE_LOCATION"] != "westeurope" {
		t.Fatalf("pricing did not reuse effective settings: %v %s", err, content)
	}
}

func TestGumTerminalExperience(t *testing.T) {
	for _, tool := range []string{"gum", "script"} {
		if _, err := exec.LookPath(tool); err != nil {
			t.Skip(tool + " required for real-terminal integration")
		}
	}
	for _, mode := range []string{"animated", "narrow", "no-color", "menu", "ui", "help", "refs", "estimate"} {
		t.Run(mode, func(t *testing.T) {
			dir, env := shellFixture(t)
			script := `stty cols 80 rows 30; "$CLI" diagnose`
			wantCode := 1
			switch mode {
			case "animated":
				env = append(env, "CORE_WAIT=true")
			case "narrow":
				script = `stty cols 32 rows 30; "$CLI" diagnose --no-progress`
			case "no-color":
				script += " --no-color --no-progress"
			case "menu", "ui", "help", "refs":
				action, choice := mode, "Check readiness"
				if mode == "refs" {
					action, choice, wantCode = "menu", "Verify source refs", 0
					writeFixture(t, dir, "fixture.json", `{
					  "command":"refs","ready":true,"settings":[],
					  "checks":[{"name":"ethelapp","status":"PASS","detail":"Source ref verified."}],
					  "next_steps":[]
					}`)
				}
				gum, err := exec.LookPath("gum")
				if err != nil {
					t.Fatal(err)
				}
				writeFixture(t, dir, "tools/gum", `#!/bin/sh
if [ "$1" = choose ]; then
  printf '%s\n' "$MENU_CHOICE"
else
  exec "$REAL_GUM" "$@"
fi
`)
				if err := os.Chmod(filepath.Join(dir, "tools/gum"), 0755); err != nil {
					t.Fatal(err)
				}
				env = append(env, "REAL_GUM="+gum, "PATH="+filepath.Join(dir, "tools")+":"+os.Getenv("PATH"), "ACTION="+action, "MENU_CHOICE="+choice)
				script = `stty cols 80 rows 30; "$CLI" "$ACTION" --no-progress`
				if mode == "help" {
					script = `stty cols 80 rows 30; "$CLI"`
					wantCode = 0
					if err := os.Remove(filepath.Join(dir, ".build/azethel-core")); err != nil {
						t.Fatal(err)
					}
				}
			case "estimate":
				script = `stty cols 80 rows 30; "$CLI" estimate --no-progress`
				wantCode = 0
				writeFixture(t, dir, "fixture.json", `{
				  "command":"estimate","ready":false,"settings":[],"checks":[],"next_steps":[],
				  "cost":{"retrieved_at":"fixture","assumptions":[],"items":[],"exclusions":[],"total_status":"UNKNOWN"}
				}`)
			}
			cmd := exec.Command("script", "-qec", script, "/dev/null")
			cmd.Env = append(env, "CLI="+filepath.Join(dir, "azethel"), "TERM=xterm-256color")
			output, err := cmd.CombinedOutput()
			if cmd.ProcessState == nil || cmd.ProcessState.ExitCode() != wantCode {
				t.Fatalf("terminal report failed: %v\n%s", err, output)
			}
			plain := regexp.MustCompile(`\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)`).ReplaceAllString(string(output), "")
			expectedText := []string{"Readiness checks", "application workloads", "Next steps"}
			if mode == "help" {
				expectedText = []string{"Usage", "Commands", "Global options", "menu, ui"}
				if _, err := os.Stat(filepath.Join(dir, "request.json")); !os.IsNotExist(err) {
					t.Fatal("default help invoked the check worker")
				}
			} else if mode == "refs" {
				expectedText = []string{"Source verification", "ethelapp", "All requested checks passed"}
			} else if mode == "estimate" {
				expectedText = []string{"Monthly Azure retail estimate", "TOTAL UNKNOWN"}
			}
			for _, expected := range expectedText {
				if !strings.Contains(plain, expected) {
					t.Errorf("missing terminal UX %q: %s", expected, output)
				}
			}
			if mode != "narrow" && strings.Count(plain, "_____ _   _") != 1 {
				t.Fatalf("expected exactly one ASCII logo:\n%s", plain)
			}
			if strings.Count(strings.Join(strings.Fields(plain), " "), "Ethel on Azure / command line tools") != 1 ||
				strings.Contains(plain, "==[") || strings.Contains(plain, "inspect first") || strings.Contains(plain, "operator companion") {
				t.Fatalf("unexpected terminal branding:\n%s", plain)
			}
			if mode == "animated" && !strings.Contains(plain, "Checking tools") {
				t.Fatal("Gum progress was not displayed")
			}
			if mode == "no-color" && regexp.MustCompile(`\x1b\[[0-9;]*(?:38|48)[;:]`).Match(output) {
				t.Fatal("color was emitted despite --no-color")
			}
			if mode == "narrow" {
				for _, line := range strings.Split(plain, "\n") {
					if utf8.RuneCountInString(strings.TrimSuffix(line, "\r")) > 32 {
						t.Errorf("narrow-terminal line exceeds 32 columns: %q", line)
					}
				}
			}
		})
	}
}

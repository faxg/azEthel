//go:build !windows

package cli

import (
	"bytes"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func TestLauncherAndRawPassthrough(t *testing.T) {
	root, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	binary := filepath.Join(root, "azethel")
	tools := filepath.Join(dir, "tools")
	if err := os.Mkdir(tools, 0755); err != nil {
		t.Fatal(err)
	}
	script := "#!/bin/sh\nprintf '%s\\n' \"$PWD\" \"$SENTINEL\" \"$@\"\nprintf 'tool-stderr\\n' >&2\ncat\nexit \"${TOOL_EXIT:-0}\"\n"
	for _, tool := range []string{"az", "azd"} {
		if err := os.WriteFile(filepath.Join(tools, tool), []byte(script), 0755); err != nil {
			t.Fatal(err)
		}
	}
	for _, tc := range []struct {
		tool string
		args []string
		code int
	}{
		{"az", []string{"--help"}, 0},
		{"az", []string{"account", "show", "--query", "{name:name, id:id}", "-o", "json"}, 7},
		{"azd", []string{"env", "set", "DISPLAY_NAME", "a value with spaces", "--no-color"}, 0},
		{"azd", []string{"down", "--purge"}, 9},
	} {
		cmd := exec.Command(binary, append([]string{tc.tool}, tc.args...)...)
		cmd.Dir = dir
		cmd.Env = append(os.Environ(), "PATH="+tools+":"+os.Getenv("PATH"), "SENTINEL=preserved", "TOOL_EXIT="+strconv.Itoa(tc.code))
		cmd.Stdin = strings.NewReader("stdin-preserved\n")
		var out, errOut bytes.Buffer
		cmd.Stdout, cmd.Stderr = &out, &errOut
		err := cmd.Run()
		if cmd.ProcessState == nil || cmd.ProcessState.ExitCode() != tc.code {
			t.Fatalf("exit code %v: %v", cmd.ProcessState, err)
		}

		expected := strings.Join(append([]string{dir, "preserved"}, tc.args...), "\n") + "\nstdin-preserved\n"
		if out.String() != expected || errOut.String() != "tool-stderr\n" {
			t.Fatalf("passthrough modified streams:\n%q\n%q", out.String(), errOut.String())
		}
	}
	t.Run("signals", func(t *testing.T) {
		if err := os.WriteFile(filepath.Join(tools, "az"), []byte("#!/bin/sh\nkill -TERM $$\n"), 0755); err != nil {
			t.Fatal(err)
		}
		cmd := exec.Command(binary, "az")
		cmd.Env = append(os.Environ(), "PATH="+tools+":"+os.Getenv("PATH"))
		if err := cmd.Run(); err == nil || cmd.ProcessState.Success() {
			t.Fatal("signal termination was swallowed")
		}
		// A shell observes native signal termination as 128 + signal.
		cmd = exec.Command("bash", "-c", `"$1" az; code=$?; test "$code" -eq 143`, "bash", binary)
		cmd.Env = append(os.Environ(), "PATH="+tools+":"+os.Getenv("PATH"))
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("signal exit not preserved: %v\n%s", err, output)
		}
	})
	t.Run("missing and unlaunchable tools", func(t *testing.T) {
		for _, mode := range []string{"missing", "broken"} {
			empty := t.TempDir()
			if mode == "broken" {
				if err := os.WriteFile(filepath.Join(empty, "azd"), []byte("#!/nonexistent-interpreter\n"), 0755); err != nil {
					t.Fatal(err)
				}
			}
			cmd := exec.Command("bash", binary, "azd", "env", "set", "PRIVATE", "not-for-logs")
			cmd.Env = append(os.Environ(), "PATH="+empty)
			output, err := cmd.CombinedOutput()
			var exit *exec.ExitError
			expected := 127
			if mode == "broken" {
				expected = 126
			}
			if !errors.As(err, &exit) || exit.ExitCode() != expected || bytes.Contains(output, []byte("not-for-logs")) || len(output) == 0 {
				t.Fatalf("bad failure: %v %s", err, output)
			}
		}
	})
	t.Run("source launcher preserves cwd", func(t *testing.T) {
		cmd := exec.Command("bash", filepath.Join(root, "azethel"), "azd", "--help")
		cmd.Dir = dir
		cmd.Env = append(os.Environ(), "PATH="+tools+":"+os.Getenv("PATH"), "SENTINEL=launcher", "TOOL_EXIT=0")
		var out bytes.Buffer
		cmd.Stdout = &out
		if err := cmd.Run(); err != nil || out.String() != dir+"\nlauncher\n--help\n" {
			t.Fatalf("launcher changed cwd or arguments: %v %q", err, out.String())
		}
	})
}

func TestContainerSetupBuildsAndStopsOnFailure(t *testing.T) {
	root, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	hook, err := os.ReadFile(filepath.Join(root, ".devcontainer", "setup.sh"))
	if err != nil {
		t.Fatal(err)
	}
	for _, fail := range []bool{false, true} {
		dir := t.TempDir()
		writeFixture(t, dir, ".devcontainer/setup.sh", string(hook))
		writeFixture(t, dir, "azethel", "#!/bin/sh\nprintf 'shell %s\\n' \"$*\" >>\"$TEST_LOG\"\n")
		if err := os.Chmod(filepath.Join(dir, "azethel"), 0755); err != nil {
			t.Fatal(err)
		}
		tools := filepath.Join(dir, "tools")
		if err := os.Mkdir(tools, 0755); err != nil {
			t.Fatal(err)
		}
		for _, tool := range []string{"gum", "jq", "shellcheck"} {
			if err := os.WriteFile(filepath.Join(tools, tool), []byte("#!/bin/sh\nexit 0\n"), 0755); err != nil {
				t.Fatal(err)
			}
		}
		goStub := `#!/bin/sh
printf '%s\n' "$*" >>"$TEST_LOG"
if [ "$3" = mod ] && [ "$4" = download ] && [ "$TEST_FAIL" = true ]; then
  printf 'Module download failed\n' >&2
  exit 23
fi
if [ "$3" = build ]; then
  mkdir -p "$(dirname "$5")"
  printf '#!/bin/sh\nprintf "native %%s\\n" "$*" >>"$TEST_LOG"\n' >"$5"
  chmod +x "$5"
fi
`
		if err := os.WriteFile(filepath.Join(tools, "go"), []byte(goStub), 0755); err != nil {
			t.Fatal(err)
		}
		log := filepath.Join(dir, "commands.log")
		cmd := exec.Command("bash", filepath.Join(dir, ".devcontainer", "setup.sh"))
		cmd.Env = append(os.Environ(), "PATH="+tools+":"+os.Getenv("PATH"), "TEST_LOG="+log, "TEST_FAIL="+strconv.FormatBool(fail))
		output, err := cmd.CombinedOutput()
		if fail {
			var exit *exec.ExitError
			if !errors.As(err, &exit) || exit.ExitCode() != 23 {
				t.Fatalf("setup swallowed error: %v %s", err, output)
			}
		} else if err != nil {
			t.Fatalf("setup failed: %v\n%s", err, output)
		}
		commands, err := os.ReadFile(log)
		if err != nil {
			t.Fatal(err)
		}
		lines := strings.Split(strings.TrimSpace(string(commands)), "\n")
		if fail && len(lines) != 1 {
			t.Fatalf("continued after failure: %s", commands)
		}
		if !fail && (len(lines) != 6 || lines[4] != "shell --help" || lines[5] != "shell version --output json" || !strings.Contains(lines[2], "test ./...")) {
			t.Fatalf("setup skipped validation: %s", commands)
		}
	}
}

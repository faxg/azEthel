package cli

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"time"
)

type commandRunner interface {
	LookPath(string) (string, error)
	Run(context.Context, time.Duration, string, ...string) (string, error)
}

type systemRunner struct{}

func (systemRunner) LookPath(name string) (string, error) { return exec.LookPath(name) }

func (systemRunner) Run(ctx context.Context, timeout time.Duration, dir string, args ...string) (string, error) {
	bounded, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	cmd := exec.CommandContext(bounded, args[0], args[1:]...)
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0", "AZURE_EXTENSION_USE_DYNAMIC_INSTALL=no")
	cmd.WaitDelay = time.Second
	var output bytes.Buffer
	cmd.Stdout = &output
	// Command arguments and stderr can contain secrets. Report only the tool and exit status.
	err := cmd.Run()
	if bounded.Err() != nil {
		if ctx.Err() != nil {
			return "", ctx.Err()
		}
		return "", fmt.Errorf("%s did not respond within %s", args[0], timeout)
	}
	if err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			return "", fmt.Errorf("%s exited with code %d; run the tool directly for details", args[0], exit.ExitCode())
		}
		if errors.Is(err, exec.ErrNotFound) {
			return "", fmt.Errorf("install %s and ensure it is on PATH", args[0])
		}
		return "", fmt.Errorf("could not start %s; check its installation and permissions", args[0])
	}
	return strings.TrimSpace(output.String()), nil
}

var installURLs = map[string]string{
	"git":       "https://git-scm.com/install/",
	"az":        "https://learn.microsoft.com/cli/azure/install-azure-cli",
	"azd":       "https://aka.ms/install-azd",
	"kubectl":   "https://kubernetes.io/docs/tasks/tools/",
	"kubelogin": "https://azure.github.io/kubelogin/install.html",
}

const bicepInstallURL = "https://learn.microsoft.com/azure/azure-resource-manager/bicep/install"

func Forward(tool string, args []string) int {
	path, err := exec.LookPath(tool)
	if err != nil {
		fmt.Fprintf(os.Stderr, "FAIL %s: Install %s and ensure it is on PATH.\n  %s\n", tool, tool, installURLs[tool])
		return 127
	}
	return forwardProcess(path, append([]string{tool}, args...))
}

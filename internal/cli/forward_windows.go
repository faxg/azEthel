package cli

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
)

func forwardProcess(path string, args []string) int {
	cmd := exec.Command(path, args[1:]...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			return exit.ExitCode()
		}
		fmt.Fprintf(os.Stderr, "FAIL %s: Could not start the tool; check installation and permissions.\n", args[0])
		return 126
	}
	return 0
}

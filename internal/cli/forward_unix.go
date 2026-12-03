//go:build !windows

package cli

import (
	"fmt"
	"os"
	"syscall"
)

func forwardProcess(path string, args []string) int {
	if err := syscall.Exec(path, args, os.Environ()); err != nil {
		fmt.Fprintf(os.Stderr, "FAIL %s: Could not start the tool; check installation and permissions.\n", args[0])
		return 126
	}
	return 0
}

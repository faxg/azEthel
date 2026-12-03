package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"strings"
	"testing"
)

func TestWorkerInput(t *testing.T) {
	if os.Getenv("AZETHEL_WORKER_TEST") == "1" {
		os.Args = os.Args[:1]
		main()
		return
	}
	for _, tc := range []struct {
		name, input string
		code        int
	}{
		{"version", `{"command":"version"}`, 0},
		{"malformed", `{"private-secret"`, 2},
		{"unknown field", `{"command":"version","private-secret":true}`, 2},
		{"multiple requests", `{"command":"version"} {"command":"version"}`, 2},
		{"size limit", `{"command":"version"}` + strings.Repeat(" ", 1024*1024), 2},
	} {
		t.Run(tc.name, func(t *testing.T) {
			cmd := exec.Command(os.Args[0], "-test.run=^TestWorkerInput$")
			cmd.Env = append(os.Environ(), "AZETHEL_WORKER_TEST=1")
			cmd.Stdin = strings.NewReader(tc.input)
			output, err := cmd.CombinedOutput()
			if cmd.ProcessState == nil || cmd.ProcessState.ExitCode() != tc.code {
				t.Fatalf("bad worker status: %v %s", err, output)
			}
			if tc.code == 0 && !json.Valid(output) {
				t.Fatalf("worker emitted non-JSON: %s", output)
			}
			if tc.code != 0 && (!strings.Contains(string(output), "Error:") || strings.Contains(string(output), "private-secret")) {
				t.Fatalf("worker failure was hidden or leaked input: %s", output)
			}
		})
	}
}

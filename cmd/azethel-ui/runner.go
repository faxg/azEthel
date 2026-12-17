package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

type logMsg string
type timelineMsg struct{ action, id, label string }
type bridgeError struct{ err error }
type doneMsg struct {
	report *report
	err    error
}

type uiSettings struct {
	Environment string `json:"environment"`
	Group       string `json:"group"`
	Region      string `json:"region"`
	AIRegion    string `json:"ai_region"`
}

type settingsMsg struct {
	generation uint
	settings   uiSettings
	err        error
}

func loadUISettings(ctx context.Context, root string, generation uint) settingsMsg {
	ctx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", filepath.Join(root, "scripts/tui-task.sh"), "settings")
	cmd.Dir = root
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM) }
	cmd.WaitDelay = 2 * time.Second
	output, err := cmd.Output()
	if err != nil {
		return settingsMsg{generation: generation, err: errors.New("settings unavailable; check the selected azd environment")}
	}
	var settings uiSettings
	if err := json.Unmarshal(output, &settings); err != nil || settings.Region == "" || settings.AIRegion == "" {
		return settingsMsg{generation: generation, err: errors.New("settings unavailable; invalid settings response")}
	}
	return settingsMsg{generation: generation, settings: settings}
}

type report struct {
	Command  string
	Ready    bool
	Settings []struct {
		Name, Value, Source string
	}
	Checks []struct {
		Name, Status, Detail string
		Remediation          *struct {
			Action, URL string
			Commands    []string
		}
	}
	Cost *struct {
		Approximate bool
		TotalStatus string `json:"total_status"`
		Subtotal    string `json:"partial_subtotal_usd"`
		Items       []struct {
			Name, Status, Detail string
			Monthly              string `json:"monthly_usd"`
		}
	}
	NextSteps []string `json:"next_steps"`
}

func clean(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) && r != '\n' && r != '\t' {
			return -1
		}
		return r
	}, ansi.Strip(s))
}

// eventWriter decodes the line-delimited stdout/stderr protocol emitted by Bash
// tasks when AZETHEL_TUI_SOCKET is set:
//   - "AZETHEL_TIMELINE\t<action>\t<id>\t<label>" updates the provision timeline.
//   - "AZETHEL_PROGRESS\t<message>" surfaces concise step progress as a log line.
type eventWriter struct {
	mu      sync.Mutex
	pending string
	send    func(tea.Msg)
}

func (w *eventWriter) Write(data []byte) (int, error) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.pending += string(data)
	for {
		line, rest, ok := strings.Cut(w.pending, "\n")
		if !ok {
			if len(w.pending) > 8192 {
				w.send(logMsg(clean(w.pending[:8192]) + " [line truncated]"))
				w.pending = ""
			}
			break
		}
		w.pending = rest
		if strings.HasPrefix(line, "AZETHEL_TIMELINE\t") {
			parts := strings.SplitN(line, "\t", 4)
			if len(parts) == 4 {
				w.send(timelineMsg{clean(parts[1]), clean(parts[2]), clean(parts[3])})
				continue
			}
		}
		line = strings.TrimPrefix(line, "AZETHEL_PROGRESS\t")
		if line != "" {
			w.send(logMsg(clean(line)))
		}
	}
	return len(data), nil
}

func (w *eventWriter) flush() {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.pending != "" {
		w.send(logMsg(clean(w.pending)))
		w.pending = ""
	}
}

type boundedBuffer struct {
	bytes.Buffer
}

func (b *boundedBuffer) Write(p []byte) (int, error) {
	if b.Len()+len(p) > 8<<20 {
		return 0, errors.New("command output exceeded the 8 MiB UI limit")
	}
	return b.Buffer.Write(p)
}

func taskCommand(root, task string) (*exec.Cmd, bool) {
	switch task {
	case "targets", "locations":
		return exec.Command("bash", filepath.Join(root, "scripts/tui-task.sh"), task), false
	case "provision":
		return exec.Command(filepath.Join(root, "azethel"), task, "--yes", "--no-color", "--no-progress"), false
	case "validate":
		return exec.Command(filepath.Join(root, "azethel"), task, "--deployed", "--no-color", "--no-progress"), false
	case "deploy-check":
		return exec.Command(filepath.Join(root, "azethel"), "deploy", "--check", "--no-color", "--no-progress"), false
	case "deploy":
		return exec.Command(filepath.Join(root, "azethel"), "deploy", "--no-color", "--no-progress"), false
	case "deprovision":
		return exec.Command(filepath.Join(root, "azethel"), task, "--no-color", "--no-progress"), false
	default:
		return exec.Command(filepath.Join(root, "azethel"), task, "--output", "json", "--no-progress"), true
	}
}

func runTask(ctx context.Context, root, socket, binary, task string, send func(tea.Msg)) doneMsg {
	cmd, structured := taskCommand(root, task)
	cmd.Dir = root
	cmd.Env = append(os.Environ(), "TERM=dumb", "NO_COLOR=1", "AZETHEL_TUI_SOCKET="+socket, "AZETHEL_TUI_BINARY="+binary)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	logs := &eventWriter{send: send}
	var output boundedBuffer
	cmd.Stderr = logs
	if structured {
		cmd.Stdout = &output
	} else {
		cmd.Stdout = logs
	}
	if err := cmd.Start(); err != nil {
		return doneMsg{err: fmt.Errorf("could not start %s: %w", task, err)}
	}
	finished := make(chan struct{})
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		select {
		case <-ctx.Done():
			_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGTERM)
			select {
			case <-finished:
			case <-time.After(1500 * time.Millisecond):
				_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
			}
		case <-finished:
		}
	}()
	err := cmd.Wait()
	close(finished)
	<-stopped
	logs.flush()
	if ctx.Err() != nil {
		return doneMsg{err: errors.New("cancelled; local selections or Azure changes may be partial; review before retrying")}
	}
	if !structured {
		return doneMsg{err: err}
	}
	var result report
	decoder := json.NewDecoder(&output)
	if decodeErr := decoder.Decode(&result); decodeErr != nil {
		return doneMsg{err: fmt.Errorf("%s returned no valid report (%v); command result: %v", task, decodeErr, err)}
	}
	var extra any
	if decodeErr := decoder.Decode(&extra); decodeErr != io.EOF {
		return doneMsg{err: errors.New("command returned unexpected data after its report")}
	}
	if result.Command != task || (task == "estimate" && result.Cost == nil) ||
		(task != "estimate" && len(result.Checks) == 0) {
		return doneMsg{err: errors.New("command returned an incomplete or mismatched report")}
	}
	return doneMsg{report: &result, err: err}
}

func formatReport(r *report) string {
	var out strings.Builder
	if r.Command == "diagnose" {
		if r.Ready {
			out.WriteString("PASS - infrastructure preflight passed. This is not application readiness.\n\n")
		} else {
			out.WriteString("NEEDS ATTENTION - fix FAIL/UNKNOWN checks and retry.\n\n")
		}
	}
	if len(r.Settings) > 0 {
		out.WriteString("Effective settings\n")
		for _, setting := range r.Settings {
			fmt.Fprintf(&out, "  %s = %s (%s)\n", setting.Name, setting.Value, setting.Source)
		}
		out.WriteString("\n")
	}
	passed := 0
	for _, check := range r.Checks {
		if check.Status == "PASS" {
			passed++
			continue
		}
		fmt.Fprintf(&out, "%s  %s\n  %s\n", check.Status, check.Name, check.Detail)
		if check.Remediation != nil {
			fmt.Fprintf(&out, "  Next: %s\n", check.Remediation.Action)
			for _, command := range check.Remediation.Commands {
				fmt.Fprintf(&out, "  $ %s\n", command)
			}
			fmt.Fprintf(&out, "  %s\n", check.Remediation.URL)
		}
		out.WriteString("\n")
	}
	if passed > 0 {
		fmt.Fprintf(&out, "%d checks passed.\n", passed)
	}
	if r.Cost != nil {
		out.WriteString("\nApproximate, partial monthly USD estimate (not a quote)\n")
		for _, item := range r.Cost.Items {
			if item.Status == "PASS" {
				fmt.Fprintf(&out, "  %s: ~$%s\n", item.Name, item.Monthly)
			} else {
				fmt.Fprintf(&out, "  %s: UNKNOWN - %s\n", item.Name, item.Detail)
			}
		}
		if r.Cost.Subtotal != "" {
			fmt.Fprintf(&out, "\nPartial subtotal: ~$%s/month\n", r.Cost.Subtotal)
		}
		out.WriteString("Full deployment total: UNKNOWN. Networking, AI, extra capacity and other charges are excluded.\n")
	}
	if r.Command != "diagnose" {
		for _, step := range r.NextSteps {
			fmt.Fprintf(&out, "\nNext: %s\n", step)
		}
	}
	return clean(out.String())
}

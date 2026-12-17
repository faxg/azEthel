package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
)

func TestParseSharedShellPrompts(t *testing.T) {
	p, err := parsePrompt([]string{"choose", "--header", "Subscription", "--label-delimiter", "\t", "--", "Team\tid-1", "Back\tback"})
	if err != nil || p.Title != "Subscription" || len(p.Choices) != 2 || p.Choices[0].Value != "id-1" {
		t.Fatalf("could not parse a shell choice: %+v, %v", p, err)
	}
	for _, args := range [][]string{{}, {"choose"}, {"input", "--header"}, {"choose", "--unknown", "x"}} {
		if _, err := parsePrompt(args); err == nil {
			t.Fatalf("accepted malformed prompt: %q", args)
		}
	}
}

func TestPromptSocketRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "ui.sock")
	listener, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go servePrompts(ctx, listener, func(msg tea.Msg) {
		p, ok := msg.(promptMsg)
		if ok {
			if p.Prompt.Kind == "confirm" {
				p.Reply <- answer{Code: 130}
				return
			}
			p.Reply <- answer{Value: "selected"}
		}
	})
	conn, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(time.Second)); err != nil {
		t.Fatal(err)
	}
	if err := json.NewEncoder(conn).Encode(prompt{Kind: "input", Title: "Name"}); err != nil {
		t.Fatal(err)
	}
	var response answer
	if err := json.NewDecoder(conn).Decode(&response); err != nil || response.Value != "selected" {
		t.Fatalf("bridge response: %+v, %v", response, err)
	}
	t.Setenv("AZETHEL_TUI_SOCKET", path)
	if code := requestPrompt([]string{"confirm", "Proceed?"}); code != 130 {
		t.Fatalf("expected unconfirmed prompt code 130, got %d", code)
	}
}

func TestLoadUISettingsReadsScriptAndRejectsMalformedOutput(t *testing.T) {
	root := t.TempDir()
	scriptDir := filepath.Join(root, "scripts")
	if err := os.MkdirAll(scriptDir, 0700); err != nil {
		t.Fatal(err)
	}
	scriptPath := filepath.Join(scriptDir, "tui-task.sh")
	if err := os.WriteFile(scriptPath, []byte("#!/bin/sh\nprintf '%s\\n' '{\"environment\":\"dev\",\"group\":\"rg-team\",\"region\":\"northeurope\",\"ai_region\":\"francecentral\"}'\n"), 0700); err != nil {
		t.Fatal(err)
	}
	got := loadUISettings(context.Background(), root, 3)
	if got.err != nil || got.generation != 3 || got.settings.Environment != "dev" ||
		got.settings.Group != "rg-team" || got.settings.Region != "northeurope" || got.settings.AIRegion != "francecentral" {
		t.Fatalf("unexpected settings result: %+v", got)
	}
	if err := os.WriteFile(scriptPath, []byte("#!/bin/sh\nprintf '%s\\n' '{\"environment\":\"dev\"}'\n"), 0700); err != nil {
		t.Fatal(err)
	}
	if bad := loadUISettings(context.Background(), root, 4); bad.err == nil {
		t.Fatal("accepted settings without required regions")
	}
}

func TestRunnerKeepsFailedPreflightReportAndRejectsBrokenOutput(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "azethel")
	for _, example := range []struct {
		body       string
		wantReport bool
	}{
		{`printf '%s\n' '{"command":"diagnose","ready":false,"checks":[{"name":"test","status":"FAIL","detail":"fix me"}]}'; exit 1`, true},
		{`printf 'not JSON'`, false},
		{`printf '%s\n' '{"command":"diagnose"}'`, false},
		{`printf '%s\n' '{"command":"diagnose","checks":[{}]} unexpected`, false},
	} {
		if err := os.WriteFile(path, []byte("#!/bin/sh\n"+example.body+"\n"), 0700); err != nil {
			t.Fatal(err)
		}
		result := runTask(context.Background(), root, "", "", "diagnose", func(tea.Msg) {})
		if result.err == nil || (result.report != nil) != example.wantReport {
			t.Fatalf("unexpected result for %q: %+v", example.body, result)
		}
	}
}

func TestLifecycleRunnerPreservesShellConsentAndTextOutput(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "azethel")
	body := `#!/bin/sh
case "$1" in
  validate|deprovision|deploy)
    for arg in "$@"; do
      case "$arg" in --yes|--output|json) exit 9 ;; esac
    done
    if [ "$1" = deploy ]; then
      case "$2" in --check|--no-color) ;; *) exit 10 ;; esac
      printf 'deploy mode: %s\n' "$2"
    fi
    printf 'lifecycle output\n' ;;
  *) exit 8 ;;
esac
`
	if err := os.WriteFile(path, []byte(body), 0700); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"validate", "deprovision", "deploy-check", "deploy"} {
		var lines []string
		result := runTask(context.Background(), root, "", "", id, func(msg tea.Msg) {
			if line, ok := msg.(logMsg); ok {
				lines = append(lines, string(line))
			}
		})
		if result.err != nil || !strings.Contains(strings.Join(lines, "\n"), "lifecycle output") {
			t.Fatalf("%s lost shell consent or text output: %+v", id, result)
		}
		if id == "deploy-check" && !strings.Contains(strings.Join(lines, "\n"), "deploy mode: --check") {
			t.Fatal("workload check did not run in read-only mode")
		}
		if id == "deploy" && !strings.Contains(strings.Join(lines, "\n"), "deploy mode: --no-color") {
			t.Fatal("workload rollout did not invoke deploy without --check")
		}
	}
}

func TestTimelineEventsAreDecodedWithoutDuplicatingLogs(t *testing.T) {
	var messages []tea.Msg
	writer := &eventWriter{send: func(msg tea.Msg) { messages = append(messages, msg) }}
	_, _ = writer.Write([]byte("AZETHEL_TIMELINE\tstart\tdeploy\tProvision "))
	_, _ = writer.Write([]byte("infrastructure\nordinary output\n"))
	if len(messages) != 2 {
		t.Fatalf("unexpected messages: %#v", messages)
	}
	event, ok := messages[0].(timelineMsg)
	if !ok || event.action != "start" || event.id != "deploy" || event.label != "Provision infrastructure" {
		t.Fatalf("bad timeline event: %#v", messages[0])
	}
	if line, ok := messages[1].(logMsg); !ok || line != "ordinary output" {
		t.Fatalf("ordinary output was lost: %#v", messages[1])
	}
}

func TestCancellationTerminatesTaskAndChild(t *testing.T) {
	root := t.TempDir()
	pidFile := filepath.Join(root, "child.pid")
	body := "#!/bin/sh\nsleep 30 &\necho $! > '" + pidFile + "'\ntrap 'wait; exit 143' TERM\nwait\n"
	if err := os.WriteFile(filepath.Join(root, "azethel"), []byte(body), 0700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	result := make(chan doneMsg, 1)
	go func() { result <- runTask(ctx, root, "", "", "diagnose", func(tea.Msg) {}) }()
	deadline := time.Now().Add(2 * time.Second)
	var pid int
	for time.Now().Before(deadline) {
		if data, err := os.ReadFile(pidFile); err == nil {
			if _, err := fmt.Sscan(string(data), &pid); err != nil {
				t.Fatal(err)
			}
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	cancel()
	select {
	case done := <-result:
		if done.err == nil || !strings.Contains(done.err.Error(), "cancelled") {
			t.Fatalf("cancellation was not explicit: %+v", done)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("cancellation hung")
	}
	if pid == 0 || syscall.Kill(pid, 0) == nil {
		t.Fatal("task child survived cancellation")
	}
}

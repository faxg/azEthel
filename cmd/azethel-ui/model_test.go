package main

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

func key(code rune) tea.KeyPressMsg { return tea.KeyPressMsg{Code: code} }

func TestHeaderShowsVersionWithinTerminalWidth(t *testing.T) {
	m := newModel("", "", "", true)
	m.noColor, m.version = true, "0.9.0"
	for _, width := range []int{20, 45, 80} {
		header := m.header(width)[0]
		if !strings.Contains(header, "azEthel 0.9.0") || ansi.StringWidth(header) > width {
			t.Fatalf("unexpected header at width %d: %q", width, header)
		}
	}
}

func TestProvisionNeedsPreflightAndExplicitConsent(t *testing.T) {
	m := newModel(t.TempDir(), "", "", true)
	if cmd := m.startTask("provision"); cmd != nil || m.busy || m.form != nil {
		t.Fatal("provision was not blocked without preflight")
	}
	m.ready = true
	m.startTask("provision")
	if m.form == nil || m.formCursor != 0 || m.busy {
		t.Fatal("provision did not default to an unconfirmed prompt")
	}
	if !strings.Contains(m.form.Title, "If needed, grant the deployer Key Vault Secrets Officer on this deployment's vault only") {
		t.Fatal("provision prompt did not disclose the vault-scoped permission grant")
	}
	m.Update(key(tea.KeyEnter))
	if m.busy || m.outcome != "Needs attention" {
		t.Fatal("default confirmation started provisioning")
	}
	m.startTask("provision")
	m.Update(key(tea.KeyDown))
	cmd := m.updateForm(key(tea.KeyEnter))
	if cmd == nil || !m.busy {
		t.Fatal("explicit confirmation did not prepare provisioning")
	}
	m.cancel()
}

func TestProvisionTimelineShowsProgressFailureAndRetry(t *testing.T) {
	m := newModel("", "", "", true)
	m.noColor, m.active, m.screen, m.busy = true, "provision", "task", true
	m.width, m.height = 80, 24
	m.started = time.Now()
	m.Update(timelineMsg{"plan", "target", "Check target"})
	m.Update(timelineMsg{"plan", "deploy", "Provision infrastructure"})
	m.Update(timelineMsg{"plan", "verify", "Verify resources"})
	m.Update(timelineMsg{"start", "target", "Check target"})
	m.Update(timelineMsg{"done", "target", "Check target"})
	m.Update(timelineMsg{"start", "deploy", "Provision infrastructure"})
	m.Update(timelineMsg{"detail", "deploy", "Provisioning dependencies"})
	view := m.View().Content
	for _, expected := range []string{"[+] Check target", "[>] Provision infrastructure", "[ ] Verify resources", "Provisioning dependencies"} {
		if !strings.Contains(view, expected) {
			t.Fatalf("timeline missing %q:\n%s", expected, view)
		}
	}
	m.Update(timelineMsg{"fail", "deploy", "Provision infrastructure"})
	m.finish(doneMsg{err: errors.New("deployment failed")})
	view = m.View().Content
	if !strings.Contains(view, "[!] Provision infrastructure (failed or interrupted)") || !strings.Contains(view, "[ ] Verify resources") {
		t.Fatal("failure or pending step was not retained")
	}
	m.ready = true
	m.startTask("provision")
	if len(m.timeline) != 0 {
		t.Fatal("retry retained stale timeline")
	}
}

func TestProvisionTimelineSmallTerminalKeepsActiveStepVisible(t *testing.T) {
	m := newModel("", "", "", true)
	m.noColor, m.active, m.screen, m.busy = true, "provision", "task", true
	m.width, m.height = 32, 12
	m.started = time.Now()
	for _, id := range []string{"one", "two", "three", "four", "five", "six", "seven"} {
		m.Update(timelineMsg{"plan", id, id})
	}
	m.Update(timelineMsg{"start", "six", "six"})
	if !strings.Contains(m.View().Content, "[>] six") {
		t.Fatal("active timeline step was hidden on a small terminal")
	}
}

func TestRunningTaskShowsPortalLink(t *testing.T) {
	m := newModel("", "", "", true)
	m.active, m.screen, m.busy = "provision", "task", true
	m.width, m.height, m.started = 80, 24, time.Now()
	m.noColor = false
	if !strings.Contains(m.View().Content, "\x1b]8;;https://portal.azure.com/#browse/resourcegroups\x1b\\Azure portal") {
		t.Fatal("running task did not show a clickable portal link")
	}
	m.noColor = true
	view := m.View().Content
	if !strings.Contains(view, "https://portal.azure.com") || strings.Contains(view, "\x1b") {
		t.Fatal("no-color task did not show a plain portal URL")
	}
}

func TestStyledTimelineAnimationAndReducedMotion(t *testing.T) {
	m := newModel("", "", "", false)
	m.noColor, m.active, m.screen, m.busy = false, "provision", "task", true
	m.width, m.height, m.started = 80, 24, time.Now()
	m.Update(timelineMsg{"plan", "deploy", "Provision infrastructure"})
	m.Update(timelineMsg{"start", "deploy", "Provision infrastructure"})
	m.Update(timelineMsg{"detail", "deploy", "Creating resources"})
	first := m.View().Content
	m.Update(tickMsg(time.Now()))
	second := m.View().Content
	if !strings.Contains(first, "◐") || !strings.Contains(second, "◓") || !strings.Contains(second, "Creating resources") {
		t.Fatal("styled timeline did not animate the current step and display its detail")
	}
	m.noProgress = true
	first = m.View().Content
	m.frame++
	if m.View().Content != first || !strings.Contains(first, "◉") {
		t.Fatal("no-progress did not disable timeline animation")
	}
	m.noColor = true
	if view := m.View().Content; strings.Contains(view, "\x1b") || !strings.Contains(view, "[>] Provision infrastructure") {
		t.Fatal("no-color timeline lost its plain-text state")
	}
}

func TestDeprovisionIsSeparateFromGuidedSetupAndInvalidatesReadiness(t *testing.T) {
	m := newModel(t.TempDir(), "", "", true)
	m.ready = true
	for _, step := range tasks {
		if step.id == "deprovision" {
			t.Fatal("destructive cleanup was included in guided setup")
		}
	}
	m.cursor = len(tasks) + 1
	_, cmd := m.Update(key(tea.KeyEnter))
	if cmd == nil || !m.busy || m.active != "deprovision" || m.ready {
		t.Fatal("cleanup did not start its shell-confirmed task and invalidate readiness")
	}
	m.cancel()
}

func TestGuidedFlowAdvancesOnlyAfterReviewingSuccess(t *testing.T) {
	m := newModel("", "", "", true)
	m.Update(key(tea.KeyEnter))
	if !m.guided || m.screen != "workflow" {
		t.Fatal("home did not open the guided flow")
	}
	m.screen, m.active = "task", "login"
	m.finish(doneMsg{err: errors.New("failed")})
	m.Update(key(tea.KeyEnter))
	if m.cursor != 0 || m.screen != "workflow" {
		t.Fatal("failed step advanced the workflow")
	}
	m.screen = "task"
	m.finish(doneMsg{})
	if m.screen != "task" {
		t.Fatal("successful step skipped result review")
	}
	m.Update(key(tea.KeyEnter))
	if m.cursor != 1 || m.screen != "workflow" {
		t.Fatal("reviewed successful step did not advance")
	}
}

func TestWorkloadTasksAreAvailableInHomeAndGuidedSetup(t *testing.T) {
	for _, id := range []string{"deploy-check", "deploy"} {
		index := -1
		for i, step := range tasks {
			if step.id == id {
				index = i
			}
		}
		if index < 0 {
			t.Fatalf("%s missing from menu tasks", id)
		}
		for _, guided := range []bool{false, true} {
			m := newModel(t.TempDir(), "", "", true)
			m.guided = guided
			if guided {
				m.screen, m.cursor = "workflow", index
			} else {
				m.cursor = index + 1
			}
			_, cmd := m.Update(key(tea.KeyEnter))
			if cmd == nil || !m.busy || m.active != id {
				t.Fatalf("%s was not started from guided=%v", id, guided)
			}
			m.cancel()
		}
	}
}

func TestWorkloadResultsAreInvalidatedWithTargetChanges(t *testing.T) {
	m := newModel("", "", "", true)
	m.statuses["deploy-check"], m.statuses["deploy"] = "Completed", "Completed"
	m.invalidatePreflight()
	if m.statuses["deploy-check"] != "" || m.statuses["deploy"] != "" {
		t.Fatal("target changes retained workload results")
	}
	for _, id := range []string{"provision", "deploy"} {
		m.statuses["deploy-check"], m.statuses["deploy"] = "Completed", "Completed"
		m.executeTask(id)
		if m.statuses["deploy-check"] != "" || m.statuses["deploy"] != "" {
			t.Fatalf("%s retained stale workload results", id)
		}
		m.cancel()
	}
}

func TestGuidedWorkloadCheckAdvancesToDeployment(t *testing.T) {
	m := newModel("", "", "", true)
	m.guided, m.screen = true, "task"
	for i, step := range tasks {
		if step.id == "deploy-check" {
			m.cursor = i
			break
		}
	}
	m.active = "deploy-check"
	m.finish(doneMsg{})
	m.Update(key(tea.KeyEnter))
	if m.screen != "workflow" || tasks[m.cursor].id != "deploy" {
		t.Fatal("successful workload check did not advance to rollout")
	}
}

func TestSaveAndExitFromMenus(t *testing.T) {
	for _, screen := range []string{"home", "workflow"} {
		t.Run(screen, func(t *testing.T) {
			m := newModel("", "", "", true)
			m.noColor = true
			m.width, m.height = 32, 12
			m.screen = screen
			for i := 0; i < m.menuLength()+2; i++ {
				m.Update(key(tea.KeyDown))
			}
			view := m.View().Content
			if !strings.Contains(view, "> Save & exit") {
				t.Fatal("exit option is not visible or selectable")
			}
			_, cmd := m.Update(key(tea.KeyEnter))
			if cmd == nil {
				t.Fatal("exit option did not quit")
			}
			if _, ok := cmd().(tea.QuitMsg); !ok {
				t.Fatal("exit option ran a task instead of quitting")
			}
		})
	}
}

func TestChangedTargetsInvalidatePreflightAndCancellationWaits(t *testing.T) {
	m := newModel("", "", "", true)
	m.ready = true
	m.executeTask("targets")
	if m.ready {
		t.Fatal("target changes retained a stale preflight")
	}
	cancelled := false
	m.cancel()
	m.cancel = func() { cancelled = true }
	m.Update(tea.KeyPressMsg{Code: 'c', Mod: tea.ModCtrl})
	if !cancelled || !m.busy || !m.cancelling {
		t.Fatal("cancellation did not retain the busy state until cleanup")
	}
	m.finish(doneMsg{err: context.Canceled})
	if m.busy || m.ready {
		t.Fatal("cancelled task became ready")
	}
}

func TestBridgePromptsReturnValuesAndRejectDefaultConfirmation(t *testing.T) {
	m := newModel("", "", "", true)
	m.busy = true
	reply := make(chan answer, 1)
	m.Update(promptMsg{prompt{Kind: "choose", Title: "Choose", Choices: []choice{{"Visible label", "hidden-value"}}}, reply})
	m.Update(key(tea.KeyEnter))
	if response := <-reply; response.Value != "hidden-value" || response.Code != 0 {
		t.Fatalf("wrong selection response: %+v", response)
	}
	m.Update(promptMsg{prompt{Kind: "confirm", Title: "Create?", Choices: []choice{{"Cancel", ""}, {"Confirm", "yes"}}}, reply})
	m.Update(key(tea.KeyEnter))
	if response := <-reply; response.Code == 0 {
		t.Fatal("default confirmation granted consent")
	}
	m.Update(promptMsg{prompt{Kind: "input", Title: "Name"}, reply})
	m.Update(key(tea.KeyEscape))
	if response := <-reply; response.Code != 130 {
		t.Fatal("Escape did not cancel the prompt")
	}
}

func TestViewFitsTerminalAndRemovesUntrustedEscapes(t *testing.T) {
	m := newModel("", "", "", true)
	m.noColor = true
	m.screen, m.active = "task", "diagnose"
	m.content = clean("\x1b]52;c;secret\a" + strings.Repeat("long detail ", 80))
	for _, size := range [][2]int{{80, 24}, {52, 18}, {32, 12}} {
		m.width, m.height = size[0], size[1]
		view := m.View()
		if !view.AltScreen {
			t.Fatal("full-screen mode was disabled")
		}

		lines := strings.Split(view.Content, "\n")
		if len(lines) > m.height {
			t.Fatalf("view exceeded %d rows: %d", m.height, len(lines))
		}
		for _, line := range lines {
			if ansi.StringWidth(line) > m.width {
				t.Fatalf("line exceeded %d columns: %q", m.width, line)
			}
		}
		if strings.Contains(view.Content, "\x1b") {
			t.Fatal("untrusted terminal escapes survived")
		}
	}
}

func TestSettingsStayVisibleAcrossScreensAndRefreshSafely(t *testing.T) {
	m := newModel("", "", "", true)
	m.noColor = true
	initial := m.View().Content
	if !strings.Contains(initial, "Env: loading") || !strings.Contains(initial, "Group: loading") {
		t.Fatalf("initial header did not indicate loading settings:\n%s", initial)
	}
	m.settingsGeneration = 2
	m.Update(settingsMsg{generation: 1, settings: uiSettings{Region: "stale", AIRegion: "stale"}})
	if m.settingsStatus == "" {
		t.Fatal("an older settings response replaced the pending refresh")
	}
	m.Update(settingsMsg{generation: 2, settings: uiSettings{
		Environment: "dev", Group: "rg-team", Region: "northeurope", AIRegion: "francecentral",
	}})
	for _, screen := range []string{"home", "workflow", "task", "help"} {
		m.screen = screen
		view := m.View().Content
		for _, value := range []string{"Env: dev", "Group: rg-team", "Region: northeurope", "AI: francecentral"} {
			if !strings.Contains(view, value) {
				t.Fatalf("%s screen omitted %q", screen, value)
			}
		}
	}
	m.openForm(prompt{Kind: "confirm", Title: "Confirm", Choices: []choice{{"Cancel", ""}}}, nil, nil)
	if !strings.Contains(m.View().Content, "Region: northeurope") {
		t.Fatal("settings disappeared during a form")
	}
	m.Update(settingsMsg{generation: 2, err: errors.New("settings unavailable")})
	if !strings.Contains(m.View().Content, "settings unavailable") || strings.Contains(m.View().Content, "rg-team") {
		t.Fatal("failed refresh displayed stale settings")
	}
}

func TestSettingsRefreshAfterPartiallyFailedTargetSelection(t *testing.T) {
	m := newModel("", "", "", true)
	m.settingsStatus = ""
	m.settings = uiSettings{Group: "old", Region: "west", AIRegion: "west"}
	m.startTask("targets")
	m.cancel()
	if strings.Contains(m.View().Content, "Group: old") {
		t.Fatal("target changes left stale settings visible")
	}
	_, refresh := m.Update(doneMsg{err: errors.New("partial failure")})
	if refresh == nil {
		t.Fatal("failed target selection did not refresh the settings")
	}
}

func TestColorAndCompactLogoPreserveNoColor(t *testing.T) {
	m := newModel("", "", "", true)
	m.noColor = false
	m.settingsStatus = ""
	m.settings = uiSettings{Environment: "dev", Group: "rg", Region: "west", AIRegion: "west"}
	m.statuses["login"] = "Completed"
	view := m.View().Content
	for _, code := range []string{"\x1b[1;96m", "\x1b[1;92m", "\x1b[1;95m"} {
		if !strings.Contains(view, code) {
			t.Fatalf("missing visual emphasis %q", code)
		}
	}
	m.noColor = true
	m.width, m.height = 32, 12
	view = m.View().Content
	if strings.Contains(view, "\x1b") || !strings.Contains(view, "azEthel") ||
		!strings.Contains(view, "Env: dev") || !strings.Contains(view, "AI: west") {
		t.Fatal("compact no-color view lost its logo or settings")
	}
}

func TestInputFormBoundsPasteAndIgnoresArrowNavigation(t *testing.T) {
	m := newModel("", "", "", true)
	var accepted string
	m.openForm(prompt{Kind: "input", Title: "Resource group"}, func(v string) tea.Cmd {
		accepted = v
		return nil
	}, func() {})
	m.Update(key(tea.KeyDown))
	if m.formCursor != 0 {
		t.Fatalf("down arrow corrupted input formCursor: %d", m.formCursor)
	}
	m.Update(tea.KeyPressMsg{Text: "rg-\n\t" + strings.Repeat("a", 300)})
	m.Update(key(tea.KeyEnter))
	if len(accepted) != 256 || strings.ContainsAny(accepted, "\n\t") || !strings.HasPrefix(accepted, "rg-aaa") {
		t.Fatalf("input paste was not bounded or sanitized: len=%d prefix=%q", len(accepted), accepted[:min(10, len(accepted))])
	}
}

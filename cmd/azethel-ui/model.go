package main

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

type task struct {
	id, title string
}

var tenantPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9.-]*$`)

var tasks = []task{
	{"login", "Sign in to Azure"},
	{"targets", "Select Azure targets"},
	{"locations", "Select locations"},
	{"refs", "Verify source refs"},
	{"diagnose", "Check readiness"},
	{"estimate", "Estimate monthly costs (optional)"},
	{"provision", "Provision infrastructure (optional)"},
	{"validate", "Validate deployed infrastructure (optional)"},
	{"deploy-check", "Check workload deployment (read-only)"},
	{"deploy", "Deploy workloads (optional; billable)"},
}

type tickMsg time.Time
type nativeDone struct{ err error }
type timelineStep struct {
	id, label, status string
}

type model struct {
	root, socket, binary string
	version              string
	send                 func(tea.Msg)
	width, height        int
	screen               string
	cursor, scroll       int
	guided               bool
	active               string
	busy, cancelling     bool
	cancel               context.CancelFunc
	taskDone             chan struct{}
	started              time.Time
	frame                int
	noProgress, noColor  bool
	logs                 []string
	timeline             []timelineStep
	timelineDetail       string
	content, outcome     string
	statuses             map[string]string
	ready                bool
	form                 *prompt
	formCursor           int
	input                []rune
	accept               func(string) tea.Cmd
	abort                func()
	loginTools           []string
	loginMethod          string
	loginTenant          string
	settings             uiSettings
	settingsStatus       string
	settingsGeneration   uint
	settingsContext      context.Context
	settingsCancel       context.CancelFunc
}

func newModel(root, socket, binary string, noProgress bool) *model {
	ctx, cancel := context.WithCancel(context.Background())
	return &model{
		root: root, socket: socket, binary: binary, width: 80, height: 24,
		screen: "home", statuses: map[string]string{}, noProgress: noProgress,
		noColor: os.Getenv("NO_COLOR") != "", send: func(tea.Msg) {},
		settingsContext: ctx, settingsCancel: cancel, settingsStatus: "Loading settings...",
	}
}

func (m *model) Init() tea.Cmd { return m.refreshSettings() }

func (m *model) refreshSettings() tea.Cmd {
	m.settingsGeneration++
	generation := m.settingsGeneration
	m.settingsStatus = "Loading settings..."
	return func() tea.Msg { return loadUISettings(m.settingsContext, m.root, generation) }
}

func (m *model) stopTask() {
	m.settingsCancel()
	if m.cancel != nil {
		m.cancel()
	}
	if m.taskDone != nil {
		<-m.taskDone
	}
}

func tick() tea.Cmd {
	return tea.Tick(250*time.Millisecond, func(t time.Time) tea.Msg { return tickMsg(t) })
}

func (m *model) openForm(p prompt, accept func(string) tea.Cmd, abort func()) {
	m.form, m.accept, m.abort = &p, accept, abort
	m.formCursor, m.scroll = 0, 0
	m.input = []rune(p.Value)
	for i, option := range p.Choices {
		if option.Value == p.Value {
			m.formCursor = i
			break
		}
	}
}

func (m *model) startTask(id string) tea.Cmd {
	m.active, m.screen = id, "task"
	m.logs, m.content, m.outcome, m.scroll = nil, "", "", 0
	m.timeline, m.timelineDetail = nil, ""
	m.cancelling = false
	if id == "deprovision" {
		m.invalidatePreflight()
		return m.executeTask(id)
	}
	if id == "provision" {
		if !m.ready {
			m.outcome = "Blocked"
			m.content = "Run Check readiness successfully in this UI session before provisioning.\nChanging login, targets or locations invalidates the previous preflight."
			return nil
		}
		m.openForm(prompt{Kind: "confirm", Title: "Create billable Azure infrastructure and grant AKS cluster-admin access to the configured identity (default: deployer)? If needed, grant the deployer Key Vault Secrets Officer on this deployment's vault only. Applications will NOT be deployed.",
			Choices: []choice{{"Cancel", ""}, {"Provision billable infrastructure", "yes"}}},
			func(value string) tea.Cmd {
				if value != "yes" {
					m.finish(doneMsg{err: fmt.Errorf("cancelled; no provisioning was started")})
					return nil
				}
				return m.executeTask(id)
			}, func() { m.finish(doneMsg{err: fmt.Errorf("cancelled; no provisioning was started")}) })
		return nil
	}
	if id == "login" {
		return m.beginLogin()
	}
	return m.executeTask(id)
}

func (m *model) executeTask(id string) tea.Cmd {
	if id == "targets" || id == "locations" {
		m.invalidatePreflight()
		m.settingsGeneration++
		m.settingsStatus = "Updating settings..."
	}
	if id == "diagnose" {
		m.ready = false
		delete(m.statuses, "diagnose")
		delete(m.statuses, "provision")
	}
	if id == "provision" || id == "deploy" {
		delete(m.statuses, "deploy-check")
		delete(m.statuses, "deploy")
	}
	ctx, cancel := context.WithCancel(context.Background())
	m.cancel = cancel
	m.busy, m.started = true, time.Now()
	m.taskDone = make(chan struct{})
	done := m.taskDone
	run := func() tea.Msg {
		defer close(done)
		return runTask(ctx, m.root, m.socket, m.binary, id, m.send)
	}
	if m.noProgress {
		return run
	}
	return tea.Batch(run, tick())
}

func (m *model) beginLogin() tea.Cmd {
	m.invalidatePreflight()
	m.openForm(prompt{Kind: "choose", Title: "Which Azure tools should sign in?", Choices: []choice{
		{"Both tools (recommended)", "both"}, {"Azure CLI (az)", "az"}, {"Azure Developer CLI (azd)", "azd"},
	}}, func(value string) tea.Cmd {
		m.loginTools = []string{value}
		if value == "both" {
			m.loginTools = []string{"az", "azd"}
		}
		m.openForm(prompt{Kind: "choose", Title: "Choose an organization-approved sign-in method", Choices: []choice{
			{"Device code", "Device code"}, {"Browser", "Browser"},
		}}, func(method string) tea.Cmd {
			m.loginMethod = method
			m.openForm(prompt{Kind: "input", Title: "Tenant ID or domain (optional; blank uses the native default)"},
				func(tenant string) tea.Cmd {
					if tenant != "" && !tenantPattern.MatchString(tenant) {
						m.finish(doneMsg{err: fmt.Errorf("enter a tenant ID or domain, not a URL or command")})
						return nil
					}
					m.loginTenant = tenant
					return m.nativeLogin()
				}, m.cancelForm)
			return nil
		}, m.cancelForm)
		return nil
	}, m.cancelForm)
	return nil
}

func (m *model) invalidatePreflight() {
	m.ready = false
	for _, id := range []string{"diagnose", "estimate", "validate", "provision", "deploy-check", "deploy"} {
		delete(m.statuses, id)
	}
}

func (m *model) nativeLogin() tea.Cmd {
	m.busy, m.started = true, time.Now()
	cmd := exec.Command("bash", filepath.Join(m.root, "scripts/tui-task.sh"), "login", m.loginTools[0], m.loginMethod, m.loginTenant)
	cmd.Dir = m.root
	// Login owns the native terminal; device codes and tokens never enter UI logs.
	return tea.ExecProcess(cmd, func(err error) tea.Msg { return nativeDone{err} })
}

func (m *model) cancelForm() {
	m.finish(doneMsg{err: fmt.Errorf("cancelled; the current step was not completed")})
}

func (m *model) finish(result doneMsg) {
	m.busy, m.cancelling, m.form = false, false, nil
	m.cancel, m.taskDone = nil, nil
	m.outcome = "Completed"
	if result.report != nil {
		m.content = formatReport(result.report)
	}
	if result.err != nil {
		m.outcome = "Needs attention"
		if m.content != "" {
			m.content += "\n"
		}
		m.content += "Command result: " + clean(result.err.Error())
		for i := range m.timeline {
			if m.timeline[i].status == "running" {
				m.timeline[i].status = "failed"
			}
		}
	}
	if m.active == "diagnose" {
		m.ready = result.err == nil && result.report != nil && result.report.Ready
	}
	m.statuses[m.active] = m.outcome
	m.scroll = 0
}

func (m *model) Update(message tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := message.(type) {
	case tea.WindowSizeMsg:
		m.width, m.height = msg.Width, msg.Height
	case settingsMsg:
		if msg.generation == m.settingsGeneration {
			if msg.err != nil {
				m.settings = uiSettings{}
				m.settingsStatus = msg.err.Error()
			} else {
				m.settings, m.settingsStatus = msg.settings, ""
			}
		}
	case logMsg:
		m.logs = append(m.logs, string(msg))
		if len(m.logs) > 200 {
			m.logs = m.logs[len(m.logs)-200:]
		}
	case timelineMsg:
		if m.active != "provision" || !m.busy {
			break
		}
		if msg.action == "plan" {
			m.timeline = append(m.timeline, timelineStep{msg.id, msg.label, "pending"})
		} else if msg.action == "detail" {
			m.timelineDetail = msg.label
		} else {
			for i := range m.timeline {
				if m.timeline[i].id == msg.id {
					switch msg.action {
					case "start":
						m.timeline[i].status = "running"
						m.timelineDetail = ""
					case "done":
						m.timeline[i].status = "done"
						m.timelineDetail = ""
					case "skip":
						m.timeline[i].status = "skipped"
					case "fail":
						m.timeline[i].status = "failed"
					}
					break
				}
			}
		}
	case tickMsg:
		if m.busy && !m.noProgress {
			m.frame++
			return m, tick()
		}
	case promptMsg:
		if !m.busy || m.cancelling {
			msg.Reply <- answer{Code: 130}
			return m, nil
		}
		if (msg.Prompt.Kind != "choose" && msg.Prompt.Kind != "input" && msg.Prompt.Kind != "confirm") ||
			(msg.Prompt.Kind != "input" && len(msg.Prompt.Choices) == 0) {
			msg.Reply <- answer{Code: 1}
			m.logs = append(m.logs, "Error: received an invalid setup prompt.")
			return m, nil
		}
		m.openForm(msg.Prompt, func(value string) tea.Cmd {
			code := 0
			if msg.Prompt.Kind == "confirm" && value != "yes" {
				code = 130
			}
			msg.Reply <- answer{Value: value, Code: code}
			return nil
		}, func() { msg.Reply <- answer{Code: 130} })
	case bridgeError:
		m.logs = append(m.logs, "Prompt bridge error: "+clean(msg.err.Error()))
		if m.cancel != nil {
			m.cancel()
		}
	case doneMsg:
		m.finish(msg)
		if m.active == "targets" || m.active == "locations" {
			return m, m.refreshSettings()
		}
	case nativeDone:
		if msg.err == nil && len(m.loginTools) > 1 {
			m.loginTools = m.loginTools[1:]
			return m, m.nativeLogin()
		}
		m.finish(doneMsg{err: msg.err})
		if msg.err == nil {
			m.content = "Native sign-in completed. Next select Azure targets, then locations and readiness.\nAzure CLI and azd authenticate separately; use the same identity."
		}
		return m, m.refreshSettings()
	case tea.KeyPressMsg:
		key := msg.String()
		if m.form != nil {
			return m, m.updateForm(msg)
		}
		if m.busy {
			if (key == "ctrl+c" || key == "esc") && m.cancel != nil && !m.cancelling {
				m.cancelling = true
				m.cancel()
			}
			return m, nil
		}
		switch key {
		case "ctrl+c", "q":
			return m, tea.Quit
		case "esc":
			m.screen, m.cursor, m.scroll, m.guided = "home", 0, 0, false
		case "up", "k":
			if m.screen == "task" || m.screen == "help" {
				m.scroll = max(0, m.scroll-1)
			} else {
				m.cursor = max(0, m.cursor-1)
			}
		case "down", "j":
			if m.screen == "task" || m.screen == "help" {
				m.scroll++
			} else {
				m.cursor = min(m.menuLength()-1, m.cursor+1)
			}
		case "pgdown":
			m.scroll += max(1, m.height-10)
		case "pgup":
			m.scroll = max(0, m.scroll-max(1, m.height-10))
		case "r":
			if m.screen == "task" {
				return m, m.startTask(m.active)
			}
		case "enter":
			switch m.screen {
			case "home":
				if m.cursor == 0 {
					m.guided, m.screen, m.cursor = true, "workflow", 0
				} else if m.cursor == len(tasks)+1 {
					return m, m.startTask("deprovision")
				} else if m.cursor == len(tasks)+2 {
					m.screen, m.scroll = "help", 0
				} else if m.cursor == len(tasks)+3 {
					return m, tea.Quit
				} else {
					return m, m.startTask(tasks[m.cursor-1].id)
				}
			case "workflow":
				if m.cursor < len(tasks) {
					return m, m.startTask(tasks[m.cursor].id)
				}
				if m.cursor == len(tasks) {
					return m, tea.Quit
				}
			case "task":
				if m.guided {
					m.screen = "workflow"
					if m.outcome == "Completed" {
						m.cursor = min(len(tasks), m.cursor+1)
					}
				} else {
					m.screen = "home"
				}
				m.scroll = 0
			}
		}
	}
	return m, nil
}

func (m *model) updateForm(msg tea.KeyPressMsg) tea.Cmd {
	switch msg.String() {
	case "esc", "ctrl+c":
		abort := m.abort
		m.form = nil
		abort()
	case "up":
		if m.form.Kind != "input" {
			m.formCursor = max(0, m.formCursor-1)
		}
	case "down":
		if m.form.Kind != "input" && len(m.form.Choices) > 0 {
			m.formCursor = min(len(m.form.Choices)-1, m.formCursor+1)
		}
	case "backspace":
		if len(m.input) > 0 {
			m.input = m.input[:len(m.input)-1]
		}
	case "ctrl+u":
		m.input = nil
	case "enter":
		value := string(m.input)
		if m.form.Kind != "input" {
			value = m.form.Choices[m.formCursor].Value
		}
		accept := m.accept
		m.form = nil
		return accept(value)
	default:
		if m.form.Kind == "input" && len(m.input) < 256 {
			// Single-line inputs strip newlines and tabs and strictly enforce the 256-rune cap on paste.
			text := strings.NewReplacer("\n", "", "\t", "").Replace(clean(msg.Text))
			runes := []rune(text)
			if remaining := 256 - len(m.input); len(runes) > remaining {
				runes = runes[:remaining]
			}
			m.input = append(m.input, runes...)
		}
	}
	return nil
}

func (m *model) menuLength() int {
	if m.screen == "workflow" {
		return len(tasks) + 1
	}
	return len(tasks) + 4
}

func (m *model) color(code, s string) string {
	if m.noColor {
		return s
	}
	return "\x1b[" + code + "m" + s + "\x1b[0m"
}

func (m *model) View() tea.View {
	width, height := max(1, m.width), max(1, m.height)
	header := m.header(width)
	if m.busy && m.form == nil && height >= 14 && width >= 24 {
		if m.noColor {
			header = append(header, "https://portal.azure.com")
		} else {
			header = append(header, "\x1b]8;;https://portal.azure.com/#browse/resourcegroups\x1b\\Azure portal\x1b]8;;\x1b\\")
		}
	}
	// Reserve 4 rows for screen title + divider + footer + status line.
	bodyHeight := max(1, height-len(header)-4)
	var body strings.Builder
	title := "Home"
	footer := "Up/Down select  Enter open  q quit"
	if m.screen == "home" || m.screen == "workflow" {
		if m.screen == "home" {
			body.WriteString(m.menuRow(0, "Guided setup - start here") + "\n")
		} else {
			title = "Guided setup"
		}
		for i, t := range tasks {
			index := i
			if m.screen == "home" {
				index++
			}
			label := t.title
			if status := m.statuses[t.id]; status != "" {
				label += " [" + status + "]"
			}
			body.WriteString(m.menuRow(index, label) + "\n")
		}
		if m.screen == "workflow" {
			body.WriteString(m.menuRow(len(tasks), "Save & exit") + "\n")
		} else {
			body.WriteString(m.menuRow(len(tasks)+1, "Deprovision infrastructure - DELETE resource group") + "\n")
			body.WriteString(m.menuRow(len(tasks)+2, "Help and limitations") + "\n")
			body.WriteString(m.menuRow(len(tasks)+3, "Save & exit") + "\n")
		}
		if (m.screen == "home" && m.cursor == len(tasks)+3) ||
			(m.screen == "workflow" && m.cursor == len(tasks)) {
			footer = "Confirmed settings are saved; session results are not"
		}
	} else if m.screen == "help" {
		title = "Help and limitations"
		body.WriteString("Guided setup covers sign-in, targets, regions, refs, readiness, optional estimates/provisioning, and workload deployment. Native sign-in returns here without saving device codes in UI logs.\n\n" +
			"Provisioning requires a successful readiness check in this session and explicit confirmation. Changes to login, targets or regions invalidate readiness.\n\n" +
			"Infrastructure provisioning does not deploy App or Flow. Run the read-only workload check before deployment; deployment repeats preflight and asks for confirmation before billable changes and public exposure.\n\n" +
			"Esc cancels or returns home; it does not undo Azure changes. Review partial state before retrying. Confirmed settings and native logins persist; UI results do not.\n\n" +
			"Use ./azethel --help for commands and raw az/azd passthrough.")
		footer = "Up/Down scroll  Esc home  q quit"
	} else {
		title = m.active
		for _, t := range tasks {
			if t.id == m.active {
				title = t.title
			}
		}
		if m.busy {
			status := "Running"
			if !m.noProgress {
				status = string("|/-\\"[m.frame%4]) + " " + status
			}
			if m.cancelling {
				status = "Cancelling - waiting for child cleanup"
			}
			fmt.Fprintf(&body, "%s (%s elapsed)\n\n", status, time.Since(m.started).Truncate(time.Second))
			if m.active == "provision" && len(m.timeline) > 0 {
				body.WriteString(m.renderTimeline())
			}
			start := max(0, len(m.logs)-max(1, bodyHeight-3-len(m.timeline)-2))
			body.WriteString(strings.Join(m.logs[start:], "\n"))
			footer = "Esc cancels; Azure changes remain"
		} else {
			body.WriteString(m.outcome + "\n\n")
			if m.active == "provision" && len(m.timeline) > 0 {
				body.WriteString(m.renderTimeline() + "\n")
			}
			if len(m.logs) > 0 {
				body.WriteString(strings.Join(m.logs, "\n") + "\n\n")
			}

			body.WriteString(m.content)
			footer = "Up/Down scroll  Enter next  r retry  Esc home"
		}
	}
	if m.form != nil {
		body.Reset()
		body.WriteString(clean(m.form.Title) + "\n\n")
		if m.form.Kind == "input" {
			value := ansi.TruncateLeft(string(m.input), max(1, width-6), "...")
			body.WriteString("> " + value + "_")
		} else {
			for i, option := range m.form.Choices {
				prefix := "  "
				if i == m.formCursor {
					prefix = "> "
				}
				body.WriteString(prefix + clean(option.Label) + "\n")
			}
		}
		footer = "Up/Down  Enter accept  Esc back"
		if m.form.Kind == "input" {
			footer = "Enter accept  Esc back  Ctrl+U clear"
		}
	}
	lines := strings.Split(ansi.Hardwrap(clean(body.String()), width, true), "\n")
	offset := min(m.scroll, max(0, len(lines)-bodyHeight))
	if m.busy && m.active == "provision" && m.form == nil {
		for i, line := range lines {
			if strings.Contains(line, m.timelineActiveMarker()) {
				offset = min(max(0, i-bodyHeight/2), max(0, len(lines)-bodyHeight))
				break
			}
		}
	}
	if m.form != nil || m.screen == "home" || m.screen == "workflow" {
		selected := 0
		for i, line := range lines {
			if strings.HasPrefix(line, "> ") {
				selected = i
				break
			}

		}
		offset = max(0, selected-bodyHeight+1)
		offset = min(offset, max(0, len(lines)-bodyHeight))
	}
	end := min(len(lines), offset+bodyHeight)
	visible := append([]string(nil), lines[offset:end]...)
	for len(visible) < bodyHeight {
		visible = append(visible, "")
	}
	for i, line := range visible {
		visible[i] = m.styleLine(line)
	}
	header = append(header, m.color("1;95", ansi.Truncate(title, width, "")))
	status := fmt.Sprintf("Workload status: not verified | %d/%d", m.completed(), len(tasks))
	if m.statuses["deploy"] == "Completed" {
		status = fmt.Sprintf("Workload: rollout completed; browser acceptance pending | %d/%d", m.completed(), len(tasks))
	}
	if strings.HasPrefix(m.settingsStatus, "settings unavailable") {
		status = m.settingsStatus
	}
	content := strings.Join(header, "\n") + "\n" +
		strings.Join(visible, "\n") + "\n" +
		m.color("36", strings.Repeat("-", width)) + "\n" +
		m.color("37", ansi.Truncate(footer, width, "")) + "\n" +
		m.color("93", ansi.Truncate(status, width, ""))
	view := tea.NewView(content)
	view.AltScreen = true
	return view
}

func (m *model) renderTimeline() string {
	var out strings.Builder
	for i, step := range m.timeline {
		if !m.noColor {
			marker := "○"
			switch step.status {
			case "running":
				marker = m.timelineActiveMarker()
			case "done":
				marker = "✓"
			case "skipped":
				marker = "–"
			case "failed":
				marker = "✕"
			}
			fmt.Fprintf(&out, "│  %s  %s", marker, step.label)
			if step.status == "skipped" {
				out.WriteString("  · skipped")
			} else if step.status == "failed" {
				out.WriteString("  · failed or interrupted")
			}
			out.WriteByte('\n')
			if step.status == "running" && m.timelineDetail != "" {
				fmt.Fprintf(&out, "│     %s\n", m.timelineDetail)
			}
			continue
		}
		marker := "[ ]"
		switch step.status {
		case "running":
			marker = "[>]"
		case "done":
			marker = "[+]"
		case "skipped":
			marker = "[-]"
		case "failed":
			marker = "[!]"
		}
		connector := "|"
		if i == len(m.timeline)-1 {
			connector = "`"
		}
		fmt.Fprintf(&out, "%s %s %s", connector, marker, step.label)
		if step.status == "skipped" {
			out.WriteString(" (skipped)")
		} else if step.status == "failed" {
			out.WriteString(" (failed or interrupted)")
		}
		out.WriteByte('\n')
		if step.status == "running" && m.timelineDetail != "" {
			fmt.Fprintf(&out, "|     %s\n", m.timelineDetail)
		}
	}
	return out.String()
}

func (m *model) timelineActiveMarker() string {
	if m.noColor {
		return "[>]"
	}
	if m.noProgress || m.cancelling {
		return "◉"
	}
	return []string{"◐", "◓", "◑", "◒"}[m.frame%4]
}

func (m *model) styleLine(line string) string {
	switch {
	case strings.HasPrefix(line, "> "):
		return m.color("1;96;48;5;236", line)
	case strings.HasPrefix(line, "│") && strings.Contains(line, m.timelineActiveMarker()):
		return m.color("1;96", line)
	case strings.HasPrefix(line, "│") && strings.Contains(line, "✓"):
		return m.color("1;92", line)
	case strings.HasPrefix(line, "│") && strings.Contains(line, "✕"):
		return m.color("1;91", line)
	case strings.HasPrefix(line, "│"):
		return m.color("2", line)
	case (strings.HasPrefix(line, "| ") || strings.HasPrefix(line, "` ")) && strings.Contains(line, "[>]"):
		return m.color("1;96", line)
	case (strings.HasPrefix(line, "| ") || strings.HasPrefix(line, "` ")) && strings.Contains(line, "[+]"):
		return m.color("1;92", line)
	case (strings.HasPrefix(line, "| ") || strings.HasPrefix(line, "` ")) && strings.Contains(line, "[!]"):
		return m.color("1;91", line)
	case (strings.HasPrefix(line, "| ") || strings.HasPrefix(line, "` ")) && strings.Contains(line, "[-]"):
		return m.color("2", line)
	case strings.HasPrefix(line, "PASS"), strings.Contains(line, "[Completed]"):
		return m.color("1;92", line)
	case strings.HasPrefix(line, "FAIL"), strings.HasPrefix(line, "Needs attention"), strings.Contains(line, "[Needs attention]"):
		return m.color("1;91", line)
	case strings.HasPrefix(line, "UNKNOWN"), strings.HasPrefix(line, "Blocked"):
		return m.color("1;93", line)
	case strings.HasPrefix(line, "Running"), strings.HasPrefix(line, "| Running"),
		strings.HasPrefix(line, "/ Running"), strings.HasPrefix(line, "- Running"), strings.HasPrefix(line, "\\ Running"):
		return m.color("1;95", line)
	default:
		return line
	}
}

func (m *model) header(width int) []string {
	var lines []string
	title := "azEthel"
	if m.version != "" {
		title += " " + m.version
	}
	if width >= 45 && ansi.StringWidth(title+"  /  AZURE WORKSPACE") <= width {
		lines = append(lines, m.color("1;96", title)+m.color("2", "  /  AZURE WORKSPACE"))
	} else {
		lines = append(lines, m.color("1;96", ansi.Truncate(title, width, "")))
	}
	cell := func(label, value string, n int) string {
		switch {
		case strings.HasPrefix(m.settingsStatus, "settings unavailable"):
			value = "unavailable"
		case m.settingsStatus != "":
			value = "loading"
		case value == "":
			value = "not selected"
		}
		value = strings.ReplaceAll(strings.ReplaceAll(clean(value), "\n", " "), "\t", " ")
		text := ansi.Truncate(label+": "+value, n, "...")
		return text + strings.Repeat(" ", max(0, n-ansi.StringWidth(text)))
	}
	left := width / 2
	lines = append(lines,
		m.color("94", cell("Env", m.settings.Environment, left))+m.color("96", cell("Region", m.settings.Region, width-left)),
		m.color("94", cell("Group", m.settings.Group, left))+m.color("96", cell("AI", m.settings.AIRegion, width-left)))
	return lines
}

func (m *model) menuRow(index int, label string) string {
	prefix := "  "
	if m.cursor == index {
		prefix = "> "
	}
	return prefix + label
}

func (m *model) completed() int {
	count := 0
	for _, step := range tasks {
		if m.statuses[step.id] == "Completed" {
			count++
		}
	}
	return count
}

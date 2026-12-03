package cli

import (
	"fmt"
	"io"
	"os"
	"runtime"
	"strings"
	"time"
	"unicode"

	"charm.land/lipgloss/v2"
	"github.com/charmbracelet/x/ansi"
	"github.com/spf13/cobra"
	"golang.org/x/term"
)

const banner = "==[ azEthel ]=="

type ui struct {
	out, errOut       io.Writer
	terminal, animate bool
	width             int
	color             bool
	err               error
}

func terminalWriter(writer io.Writer) bool {
	file, ok := writer.(*os.File)
	return ok && term.IsTerminal(int(file.Fd()))
}

func newUI(out, errOut io.Writer, noColor, noProgress bool) *ui {
	width := 100
	if file, ok := out.(*os.File); ok {
		if columns, _, err := term.GetSize(int(file.Fd())); err == nil && columns > 0 {
			width = min(columns, 120)
		}
	}
	_, noColorEnv := os.LookupEnv("NO_COLOR")
	dumb := os.Getenv("TERM") == "dumb"
	return &ui{
		out: out, errOut: errOut, width: width,
		color:    !noColor && !noColorEnv && !dumb && terminalWriter(out),
		terminal: terminalWriter(out),
		animate:  !noProgress && !dumb && terminalWriter(errOut) && terminalWriter(out),
	}
}

func clean(value string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) && r != '\n' && r != '\t' {
			return -1
		}
		return r
	}, ansi.Strip(value))
}

func (u *ui) line(value string) {
	if u.err == nil {
		if u.terminal {
			value = ansi.Hardwrap(ansi.Wrap(value, u.width, ""), u.width, true)
		}
		_, u.err = fmt.Fprintln(u.out, value)
	}
}

func (u *ui) style(value, color string, bold bool) string {
	if !u.color {
		return clean(value)
	}
	return lipgloss.NewStyle().Foreground(lipgloss.Color(color)).Bold(bold).Render(clean(value))
}

func (u *ui) heading(value string) {
	u.line("\n" + u.style(value, "81", true))
	if u.terminal {
		u.line(u.style(strings.Repeat("-", min(u.width, 72)), "240", false))
	}
}

func (u *ui) banner(version string) {
	if u.terminal {
		u.line(u.style(banner, "81", true) + "  " + u.style(version+" / Ethel on Azure", "245", false))
	}
}

func (u *ui) paragraph(value, indent string) {
	value = clean(value)
	if u.terminal {
		value = ansi.Hardwrap(ansi.Wrap(value, max(1, u.width-len(indent)), ""), max(1, u.width-len(indent)), true)
	}
	for _, line := range strings.Split(value, "\n") {
		u.line(indent + line)
	}
}

func (u *ui) help(cmd *cobra.Command) error {
	u.line(u.style(banner, "81", true))
	u.paragraph(cmd.Long, "")
	if cmd.Long == "" {
		u.paragraph(cmd.Short, "")
	}
	u.heading("Usage")
	u.paragraph(cmd.UseLine(), "  ")
	if cmd.HasAvailableSubCommands() {
		u.heading("Commands")
		for _, child := range cmd.Commands() {
			if child.Hidden || child.Name() == "help" {
				continue
			}
			u.paragraph(fmt.Sprintf("%-14s %s", child.Name(), child.Short), "  ")
		}
	}
	if cmd.HasAvailableFlags() {
		u.heading("Options")
		u.paragraph(strings.TrimRight(cmd.LocalFlags().FlagUsagesWrapped(max(30, u.width)), "\n"), "")
	}
	if cmd.HasAvailableInheritedFlags() {
		u.heading("Global options")
		u.paragraph(strings.TrimRight(cmd.InheritedFlags().FlagUsagesWrapped(max(30, u.width)), "\n"), "")
	}
	if cmd.Example != "" {
		u.heading("Examples")
		u.paragraph(cmd.Example, "  ")
	}
	if cmd.Parent() == nil {
		u.heading("Start here / no Azure sign-in required")
		u.paragraph("1. ./azethel doctor\n2. ./azethel doctor --check-refs\n3. ./azethel estimate --location westeurope", "  ")
		u.heading("One entry point")
		u.paragraph("./azethel az account show\n./azethel azd env list\n./azethel completion bash\n./azethel COMMAND --help", "  ")
		u.line("")
		u.paragraph("Raw az/azd commands can change or delete resources; no deployment gates are applied.", "")
	}
	return u.err
}

func (u *ui) settings(settings []Setting) {
	if len(settings) == 0 {
		return
	}
	u.heading("Effective settings (read-only; not saved to azd)")
	for _, setting := range settings {
		u.paragraph(setting.Name+"="+setting.Value+" ("+setting.Source+")", "  ")
	}
}

func (u *ui) checks(checks []Check, title string) {
	counts := map[Status]int{}
	for _, check := range checks {
		counts[check.Status]++
	}
	u.heading(fmt.Sprintf("%s (%d PASS, %d FAIL, %d UNKNOWN)", title, counts[Pass], counts[Fail], counts[Unknown]))
	colors := map[Status]string{Pass: "78", Fail: "203", Unknown: "221"}
	for _, check := range checks {
		if !u.terminal {
			u.line(fmt.Sprintf("%-7s %s: %s", check.Status, clean(check.Name), clean(check.Detail)))
			continue
		}
		status := u.style(fmt.Sprintf("%-7s", check.Status), colors[check.Status], true)
		u.line(status + " " + u.style(check.Name, "252", true))
		u.paragraph(check.Detail, "        ")
	}
	if u.terminal {
		if allPassed(checks) {
			u.line("\n" + u.style("All requested checks passed.", "78", true))
		} else {
			u.line("\n" + u.style("Not ready to deploy. FAIL and UNKNOWN checks need attention.", "221", true))
		}
	}
}

func (u *ui) steps(steps []string) {
	if len(steps) == 0 {
		return
	}
	u.heading("Next steps")
	for i, step := range steps {
		u.paragraph(fmt.Sprintf("%d. %s", i+1, step), "  ")
	}
}

func (u *ui) cost(cost CostEstimate) {
	u.heading("Monthly Azure retail estimate (USD, pay-as-you-go; excludes taxes and discounts)")
	u.paragraph("Price lookup time: "+cost.RetrievedAt, "")
	for _, assumption := range cost.Assumptions {
		u.paragraph(assumption, "  ")
	}
	u.line("")
	for _, item := range cost.Items {
		if item.Status != Pass {
			u.paragraph("UNKNOWN "+item.Name+": "+item.Detail, "")
		} else {
			u.paragraph(item.Name+": $"+item.Monthly+"/month ("+item.Detail+")", "")
		}
	}
	if cost.Subtotal != "" {
		u.line("")
		u.paragraph("PARTIAL SUBTOTAL of priced items: $"+cost.Subtotal+"/month.", "")
	}
	for _, exclusion := range cost.Exclusions {
		u.paragraph("UNKNOWN "+exclusion, "")
	}
	u.line("")
	u.paragraph("TOTAL UNKNOWN: this is a partial baseline, not a total for the final deployed footprint.", "")
}

func (u *ui) progress(message string) func() error {
	if !u.animate {
		return func() error { return nil }
	}
	done, result := make(chan struct{}), make(chan error, 1)
	go func() {
		ticker := time.NewTicker(100 * time.Millisecond)
		defer ticker.Stop()
		for frame := 0; ; frame++ {
			if _, err := fmt.Fprintf(u.errOut, "\r%c %s", "|/-\\"[frame%4], message); err != nil {
				result <- err
				return
			}
			select {
			case <-done:
				_, err := fmt.Fprint(u.errOut, "\r\033[2K")
				result <- err
				return
			case <-ticker.C:
			}
		}
	}()
	return func() error {
		close(done)
		return <-result
	}
}

func (a *App) printVersion(output string, u *ui) error {
	if output == "json" {
		_, err := fmt.Fprintf(a.out, "{\"version\":%q,\"go\":%q,\"os\":%q,\"arch\":%q}\n", a.version, runtime.Version(), runtime.GOOS, runtime.GOARCH)
		return err
	}
	u.line(banner + " " + a.version)
	u.line(runtime.Version() + " / " + runtime.GOOS + "/" + runtime.GOARCH)
	return u.err
}

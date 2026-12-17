package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/term"
)

type choice struct {
	Label string
	Value string
}

type prompt struct {
	Kind    string
	Title   string
	Value   string
	Choices []choice
}

type answer struct {
	Value string
	Code  int
}

type promptMsg struct {
	Prompt prompt
	Reply  chan answer
}

func parsePrompt(args []string) (prompt, error) {
	if len(args) == 0 {
		return prompt{}, errors.New("missing prompt kind")
	}
	p := prompt{Kind: args[0]}
	args = args[1:]
	if p.Kind == "confirm" {
		if len(args) != 1 {
			return p, errors.New("confirmation needs one description")
		}
		p.Title = args[0]
		p.Choices = []choice{{"Cancel", ""}, {"Confirm", "yes"}}
		return p, nil
	}
	if p.Kind != "choose" && p.Kind != "input" {
		return p, errors.New("unsupported prompt kind")
	}
	delimiter := ""
	for len(args) > 0 {
		arg := args[0]
		args = args[1:]
		if arg == "--" {
			break
		}
		if len(args) == 0 {
			return p, fmt.Errorf("missing value for %s", arg)
		}
		value := args[0]
		args = args[1:]
		switch arg {
		case "--header":
			p.Title = value
		case "--value", "--selected":
			p.Value = value
		case "--label-delimiter":
			delimiter = value
		default:
			return p, fmt.Errorf("unsupported prompt option %s", arg)
		}
	}
	for _, arg := range args {
		label, value := arg, arg
		if delimiter != "" {
			if l, v, ok := strings.Cut(arg, delimiter); ok {
				label, value = l, v
			}
		}
		p.Choices = append(p.Choices, choice{label, value})
	}
	if p.Kind == "choose" && len(p.Choices) == 0 {
		return p, errors.New("selection needs choices")
	}
	return p, nil
}

// requestPrompt runs in "--prompt" client mode invoked by Bash's ui_prompt helper:
// it sends a Gum-compatible prompt over the private Unix socket and prints the answer.
func requestPrompt(args []string) int {
	p, err := parsePrompt(args)
	if err != nil {
		fmt.Fprintln(os.Stderr, "Error:", err)
		return 2
	}
	conn, err := net.Dial("unix", os.Getenv("AZETHEL_TUI_SOCKET"))
	if err != nil {
		fmt.Fprintln(os.Stderr, "Error: cannot reach the terminal UI:", err)
		return 1
	}
	defer conn.Close()
	if err = json.NewEncoder(conn).Encode(p); err != nil {
		fmt.Fprintln(os.Stderr, "Error: cannot send UI prompt:", err)
		return 1
	}
	var response answer
	if err = json.NewDecoder(io.LimitReader(conn, 1<<20)).Decode(&response); err != nil {
		fmt.Fprintln(os.Stderr, "Error: cannot read UI answer:", err)
		return 1
	}
	if response.Code == 0 && p.Kind != "confirm" {
		fmt.Println(response.Value)
	}
	return response.Code
}

func servePrompts(ctx context.Context, listener net.Listener, send func(tea.Msg)) {
	for {
		conn, err := listener.Accept()
		if err != nil {
			if ctx.Err() == nil {
				send(bridgeError{err})
			}
			return
		}
		go func() {
			defer conn.Close()
			stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
			defer stop()
			var request prompt
			if err := json.NewDecoder(io.LimitReader(conn, 1<<20)).Decode(&request); err != nil {
				if ctx.Err() == nil {
					send(bridgeError{err})
				}
				return
			}
			reply := make(chan answer, 1)
			send(promptMsg{request, reply})
			select {
			case result := <-reply:
				if err := json.NewEncoder(conn).Encode(result); err != nil && ctx.Err() == nil {
					send(bridgeError{err})
				}
			case <-ctx.Done():
			}
		}()
	}
}

func main() {
	if len(os.Args) > 1 && os.Args[1] == "--prompt" {
		os.Exit(requestPrompt(os.Args[2:]))
	}
	root := flag.String("root", "", "azEthel checkout")
	version := flag.String("cli-version", "", "azEthel CLI version")
	noProgress := flag.Bool("no-progress", false, "disable animated progress")
	flag.Parse()
	if *root == "" || !term.IsTerminal(os.Stdin.Fd()) || !term.IsTerminal(os.Stdout.Fd()) {
		fmt.Fprintln(os.Stderr, "Error: run ./azethel menu in an interactive terminal.")
		os.Exit(2)
	}
	if err := runUI(*root, *version, *noProgress); err != nil {
		fmt.Fprintln(os.Stderr, "Error:", err)
		os.Exit(1)
	}
}

func runUI(root, version string, noProgress bool) error {
	directory, err := os.MkdirTemp("", "azethel-ui-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(directory)
	socket := filepath.Join(directory, "prompt.sock")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		return err
	}
	defer listener.Close()
	binary, err := os.Executable()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	m := newModel(root, socket, binary, noProgress)
	m.version = version
	defer m.stopTask()
	program := tea.NewProgram(m, tea.WithFPS(15))
	m.send = program.Send
	go servePrompts(ctx, listener, program.Send)
	_, err = program.Run()
	return err
}

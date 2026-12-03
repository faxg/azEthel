package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"

	"github.com/faxg/azEthel/internal/cli"
)

var version = "dev"

func main() {
	if len(os.Args) != 1 {
		fmt.Fprintln(os.Stderr, "This is the internal JSON worker. Use ./azethel.")
		os.Exit(2)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	input := &io.LimitedReader{R: os.Stdin, N: 1024*1024 + 1}
	decoder := json.NewDecoder(input)
	decoder.DisallowUnknownFields()
	var request cli.Request
	if err := decoder.Decode(&request); err != nil {
		fmt.Fprintln(os.Stderr, "Error: invalid check-worker JSON request.")
		os.Exit(2)
	}
	var extra any
	if err := decoder.Decode(&extra); err != io.EOF || input.N == 0 {
		fmt.Fprintln(os.Stderr, "Error: expected exactly one check-worker JSON request.")
		os.Exit(2)
	}
	app := cli.New(os.Stdout, os.Stderr, version)
	code := app.Execute(ctx, request)
	if ctx.Err() != nil {
		code = 130
	}
	os.Exit(code)
}

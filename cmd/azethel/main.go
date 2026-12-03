package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/faxg/azEthel/internal/cli"
)

var version = "dev"

func main() {
	if len(os.Args) > 1 && (os.Args[1] == "az" || os.Args[1] == "azd") {
		os.Exit(cli.Forward(os.Args[1], os.Args[2:]))
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	app := cli.New(os.Stdout, os.Stderr, version)
	code := app.Execute(ctx, os.Args[1:])
	if ctx.Err() != nil {
		code = 130
	}
	os.Exit(code)
}

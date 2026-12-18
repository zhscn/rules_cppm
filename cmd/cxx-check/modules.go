package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/zhscn/cxxmodules/buck"
)

func checkModules(args []string, out, stderr io.Writer) int {
	var opts buck.Options
	flags := flag.NewFlagSet("cxx-check modules", flag.ContinueOnError)
	flags.SetOutput(stderr)
	flags.BoolVar(&opts.Advisory, "advisory", false, "Review dependency and module visibility")
	flags.BoolVar(&opts.StrictNames, "strict-names", false, "Check module names against source paths")
	flags.StringVar(&opts.ModuleName, "module", "", "Override the expected module name")
	validation := flags.String("validation-output", "", "Write a Buck2 validation result to this path")
	asJSON := flags.Bool("json", false, "Print the report as JSON")
	if err := flags.Parse(args); err != nil {
		if err == flag.ErrHelp {
			return 0
		}
		return 2
	}
	cwd, err := os.Getwd()
	if err != nil {
		fmt.Fprintln(stderr, err)
		return 2
	}
	report, err := buck.Check(flags.Args(), cwd, opts)
	if err != nil {
		fmt.Fprintln(stderr, err)
		return 2
	}
	if *asJSON {
		if err := json.NewEncoder(out).Encode(report); err != nil {
			fmt.Fprintln(stderr, err)
			return 2
		}
	}
	var messages strings.Builder
	code := 0
	if report.HasErrors() {
		code = 1
	}
	for _, f := range report.Findings {
		if !*asJSON || *validation != "" {
			fmt.Fprintf(&messages, "%s:%d [%s] (%s) %s\n", f.File, f.Line, f.Code, f.Target, f.Message)
		}
	}
	if *validation != "" {
		status := "success"
		if code != 0 {
			status = "failure"
		}
		data, err := json.Marshal(map[string]any{
			"version": 1,
			"data":    map[string]string{"status": status, "message": messages.String()},
			"report":  report,
		})
		if err == nil {
			err = os.WriteFile(*validation, data, 0644)
		}
		if err != nil {
			fmt.Fprintln(stderr, err)
			return 2
		}
		return 0
	}
	if !*asJSON {
		fmt.Fprint(out, messages.String())
	}
	return code
}

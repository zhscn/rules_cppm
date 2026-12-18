// Command cxx-check reads configured Buck2 reports and checks module manifests.
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"maps"
	"os"
	"os/exec"
	"slices"
)

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, out, stderr io.Writer) int {
	usage := func() {
		fmt.Fprintln(stderr, "Usage: cxx-check {fmt|lint|all} [options] TARGET...\n       cxx-check modules [options] MANIFEST...")
	}
	if len(args) == 0 {
		usage()
		return 2
	}
	kind := args[0]
	switch kind {
	case "modules":
		return checkModules(args[1:], out, stderr)
	case "help", "-h", "--help":
		usage()
		return 0
	case "fmt", "lint", "all":
	default:
		usage()
		return 2
	}

	flags := flag.NewFlagSet("cxx-check "+kind, flag.ContinueOnError)
	flags.SetOutput(stderr)
	flags.Usage = func() {
		fmt.Fprintf(stderr, "Usage: cxx-check %s [options] TARGET...\n", kind)
		flags.PrintDefaults()
	}
	deps := flags.Bool("deps", false, "Include configured target dependencies")
	fix := flags.Bool("fix", false, "Apply suggested edits for fmt or lint and recheck")
	diff := flags.Bool("diff", false, "Show formatting diffs")
	asJSON := flags.Bool("json", false, "Print diagnostics and configured targets as JSON")
	var modifiers []string
	flags.Func("m", "Buck2 configuration modifier (repeatable)", func(s string) error {
		modifiers = append(modifiers, "-m", s)
		return nil
	})
	if err := flags.Parse(args[1:]); err != nil {
		if err == flag.ErrHelp {
			return 0
		}
		return 2
	}
	if flags.NArg() == 0 || (*diff && kind == "lint") || (*fix && kind == "all") {
		flags.Usage()
		return 2
	}
	if _, err := os.Stat(".buckconfig"); err != nil {
		fmt.Fprintln(stderr, "Run cxx-check from the Buck2 project root")
		return 2
	}

	buckArgs := append([]string{"bxl", "rules_cpp//tools:check.bxl:" + kind}, modifiers...)
	buckArgs = append(buckArgs, "--")
	if *deps {
		buckArgs = append(buckArgs, "--deps", "true")
	}
	for _, target := range flags.Args() {
		buckArgs = append(buckArgs, "--target", target)
	}
	reports, err := buildReports(buckArgs, stderr)
	if err != nil {
		fmt.Fprintln(stderr, err)
		return 2
	}
	if *fix {
		changed, err := applyFixes(kind, reports)
		if err != nil {
			fmt.Fprintln(stderr, err)
			return 2
		}
		if len(changed) > 0 {
			for _, path := range changed {
				fmt.Fprintln(stderr, "Updated", path)
			}
			reports, err = buildReports(buckArgs, stderr)
			if err != nil {
				fmt.Fprintln(stderr, err)
				return 2
			}
		}
	}
	summary := summarize(reports, *diff)
	if *asJSON {
		if err := json.NewEncoder(out).Encode(summary); err != nil {
			fmt.Fprintln(stderr, err)
			return 2
		}
	} else {
		for _, d := range summary.Diagnostics {
			fmt.Fprint(out, d.Message)
		}
	}
	if len(summary.Diagnostics) != 0 {
		return 1
	}
	return 0
}

func buildReports(args []string, stderr io.Writer) ([]checkReport, error) {
	buck := os.Getenv("BUCK2")
	if buck == "" {
		buck = "buck2"
		if _, err := os.Stat("./buck2"); err == nil {
			buck = "./buck2"
		}
	}
	cmd := exec.Command(buck, args...)
	cmd.Stderr = stderr
	output, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("Buck2 checks: %w", err)
	}
	var paths map[string]string
	if err := json.Unmarshal(output, &paths); err != nil {
		return nil, fmt.Errorf("reading BXL results: %w", err)
	}
	if len(paths) == 0 {
		return nil, fmt.Errorf("no matching rules_cpp targets")
	}
	var reports []checkReport
	for _, target := range slices.Sorted(maps.Keys(paths)) {
		report, err := readReport(paths[target])
		if err != nil {
			return nil, fmt.Errorf("%s: %w", target, err)
		}
		report.Target = target
		reports = append(reports, report)
	}
	return reports, nil
}

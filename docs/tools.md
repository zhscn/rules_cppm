# Developer tools

Run commands from the root of the [starter project](../README.md#start-a-project).
Use the target and modifiers of the build you are investigating. A library
requested directly can have a different configuration from the same
library reached through an application.

* To work on one file, [find its owner](#find-the-target) and
  [prepare editor inputs](#prepare-one-file-for-an-editor).
* To enforce project conventions, [choose a check](#choose-how-to-run-checks)
  or [validate module declarations](#module-validation).
* To investigate an unexpected rebuild, compare the [impact report and action logs](#explain-a-rebuild).

## Find the target

```sh
./buck2 root --kind project
./buck2 targets //app: //math:
./buck2 uquery 'owner("app/main.cc")'
./buck2 uquery 'deps(//app:app, 1)'
./buck2 cquery 'deps(//app:app, 1)' -m release
```

`uquery` shows declared ownership and dependency edges. `cquery` resolves
the configuration and `select()` expressions. To see which modules a source
file actually imports, inspect the scan results from `[plan]`.

## Build a single translation unit

Quote labels that contain square brackets. Use `--show-output` for a label
and path, or `--show-full-simple-output` to get the absolute path alone.

| Task | Starter command |
| --- | --- |
| Check the selected tools and runtime | `./buck2 run toolchains//:doctor` |
| Inspect imports and BMI decisions for one target | `./buck2 build '//math:math[plan]' --show-output` |
| Compile an object and its prerequisites | `./buck2 build '//app:app[object][main.cc]' --show-output` |
| Build a binary module interface | `./buck2 build '//math:math[bmi][math.cppm]' --show-output` |
| Materialize editor inputs for one file | `./buck2 build '//app:app[prepare][main.cc]' --show-output` |
| List compile commands for one target | `./buck2 build '//app:app[compilation-database]' -m release --show-output` |
| Inspect possible downstream rebuilds | `./buck2 build '//app:app[impact]' --show-output` |

Use the package-relative source path from the plan, including any subdirectories
or generated file name. For example, a target containing `src/api.cppm` exposes
`//lib:net[object][src/api.cppm]` and `//lib:net[bmi][src/api.cppm]`.
These selectors reuse the configured compilation and its imported BMIs. Discovery
can scan other units. Unrelated objects and final links stay out of the request.
The BMI selector reports an error for an object-only source. Prelude's
`[objects]` exposes the same object by its output path, for example
`//lib:net[objects][units/src/api.cppm.o]`.

## Prepare one file for an editor

Set `LLVM_PREFIX` to the installation selected by `toolchains//:doctor`.

```sh
db=$(./buck2 build '//app:app[prepare][main.cc]' --show-full-simple-output)
"$LLVM_PREFIX/bin/clang-tidy" --checks='-*,clang-analyzer-*,performance-*' \
  -p "$(dirname "$db")" app/main.cc
```

The selected target and modifiers determine the command even for shared or
generated sources. Buck2 materializes the inputs to that command, including
imported BMIs. To run just a syntax check, execute its `arguments` in the
recorded directory with `-c` replaced by `-fsyntax-only`. Use the [recursive
database](#index-a-configured-project) for project indexing and `[module-sources]` for
cross-target source checks.

## Index a configured project

The `[compilation-database]` and `[full-compilation-database]` subtargets
list commands for the selected target. Module targets have no separate
header commands, so both selectors return the same file. Run these
commands relative to the workspace root.

For a whole application, ask Prelude to traverse the configured dependencies.
The resulting database includes ordinary C++ targets, generated sources
and module units. Prelude prints its path. Keep the referenced response
files and BMIs in place while using the database.

```sh
db=$(./buck2 bxl prelude//cxx/tools/compilation_database.bxl:generate -m release -- \
  --targets root//app:app --recursive true)
clangd --compile-commands-dir="$(dirname "$db")"
```

Replace `root` with the project's cell name. Use `--include-headers false`
after `--` to omit separate header entries. Buck2 prepares imported BMIs
even on a cold build. The application executable can stay unlinked.

## IDE workflows with BXL

From the project root, each command prints JSON with the configured
`target` and the materialized output `path` relative to the workspace.

```sh
./buck2 bxl rules_cpp//tools:ide.bxl:prepare -- --file app/main.cc
./buck2 bxl rules_cpp//tools:ide.bxl:prepare -- --target root//app:app --file main.cc
./buck2 bxl rules_cpp//tools:ide.bxl:impact -- --target root//app:app
```

Use an explicit target and package-relative unit path for generated or
shared files. Automatic owner lookup accepts a workspace-relative path
with exactly one owner. Preparation requests just the chosen unit's editor
inputs. The impact report describes possible propagation. Inspect actual
executions with `./buck2 log what-ran`.

## Choose how to run checks

Buck2 tracks the inputs to each check, so a repeated check can reuse
results for unchanged files. Select targets by label, including on
workspaces with no Git metadata.

| Goal | Entry point | Result |
| --- | --- | --- |
| Read diagnostics for one target | `./buck2 run '//app:app[check-all]'` | Fails on findings |
| Collect a machine-readable report | `./buck2 build '//app:app[check-all]' --show-output` | Produces JSON even with findings |
| Check the variants used by an application | `./buck2 run '//app:app[check-all-deps]' -m release` | Includes selected module dependencies |
| Gate a build in CI | `./buck2 build //app:app --enable-optional-validations cpp_lint` | Runs the selected validation during the build |
| Check multiple target patterns | `cxx-check all --json //...` | Merges reports and sets the exit status |
| Check module declarations and re-exports | [Module validation](#module-validation) | Reads source manifests |

`check-all` combines formatting and lint. Use the separate module checker
for source-level checks. [Install the optional Go commands](workspace.md#set-up-local-tools)
to use `cxx-check`. The individual format and lint actions run with the
LLVM tools selected by the configured target.

## Check formatting

Each source, header and
exported header owned by the target has its own clang-format action. A
formatting change in a header matters even when no translation unit
includes it. Generated files and prebuilt SDKs are excluded. Select the
targets whose files you maintain.

```sh
./buck2 run '//app:app[fmt]'
./buck2 run '//app:app[fmt][main.cc]' -- --diff
./buck2 build '//app:app[fmt]' --show-full-simple-output
./buck2 build //app:app --enable-optional-validations cpp_fmt
```

The `cpp_fmt` validation covers every participating target in the dependency
graph. Ordinary builds leave these actions idle.

The starter selects LLVM style in [buck/config/.clang-format](../buck/config/.clang-format).
A `.clang-format` beside the BUCK file takes precedence. To share another
style, export a file with
`export_file(name = "style", src = ".clang-format", mode = "reference", visibility = ["PUBLIC"])`
and set `cpp_config(format_config = "//:style")` in the starter's root `PACKAGE`.
The starter qualifies shared configuration labels with the root cell
name. With a custom constructor, use
`write_package_value("rules_cpp.format_config", get_root_cell_name() + "//:style")`
in the root `PACKAGE` so nested cells resolve the same file.
Set `format_config` on an individual target to override both defaults.
Keep each style self-contained.
The formatter reads the declared file and receives the source on stdin.
Use explicit source lists to control coverage. Directory-based ignore
files and inherited parent styles are outside this contract.

## Lint the configured translation units

```sh
./buck2 run '//app:app[lint]' -m release
./buck2 run '//app:app[lint][main.cc]'
./buck2 run '//app:app[check-all]'
./buck2 build //app:app --enable-optional-validations cpp_lint
```

`[lint]` runs clang-tidy on the selected target's handwritten translation
units. `[check-all]` combines its format and lint reports. Both follow
the same `build` and `run` conventions as `[fmt]`. All diagnostics reported
by clang-tidy count as findings, including warnings. The separate
`cpp_modules` validation still follows `module_checker`.

Each lint action uses the configured Clang command for one translation unit,
including generated includes, public compile requirements and imported BMIs.
Buck2 materializes required module providers on demand. No final link or
project-wide compilation database is required. A header has no independent
compile command. Its diagnostics depend on the translation units that
include it and the configured header filter. Clang-tidy defines
`__clang_analyzer__` and can receive additional arguments, so its action
records its own header dependencies. A change in an analyzer-only header
can invalidate lint while leaving compilation cached.

Use a self-contained `.clang-tidy` beside the BUCK file, or set
`lint_config` on the target or in `cpp_config` with the same precedence
as `format_config`. The [starter policy](../buck/config/.clang-tidy) enables
`clang-analyzer-*` and `performance-*`. Declare files referenced by custom
arguments as inputs.
With no declared configuration, both tools receive an empty configuration
and use their built-in defaults. This keeps parent-directory files out of
cached checks. Keep module imports consistent with the compile configuration
so the scanner can supply their BMIs.

## Check several targets

Build `cxx-check` from the same rules_cpp revision as the workspace's
rule cell. Run `cxx-check --help` and check that it lists `fmt`, `lint`,
`all` and `modules`. If the command expects a compilation database when
you request `fmt`, check `command -v cxx-check` and the order of `PATH`.

Run `cxx-check` from the consuming workspace root. It invokes Buck2 once
for the selected target patterns, collects the materialized reports and
groups repeated header diagnostics with their configured targets. Put options
before the first target. Set `BUCK2` to override the project launcher or the `buck2` executable on PATH.

```sh
cxx-check fmt --diff //app:app //math:math
cxx-check lint --deps -m release //app:app
cxx-check all --json //...
./buck2 bxl rules_cpp//tools:check.bxl:lint -m release -- --target //app:app --deps true
```

Use `--deps` to include configured dependencies with rules_cpp checks.
For `lint` and `all`, Buck2 follows the module graph through
`[lint-deps]` and `[check-all-deps]`. Use `[lint]` to check a single
target's own units. Ordinary Prelude libraries have their own tooling.
The `[impact]` report follows module dependencies. To include ordinary
C++ sources in an editor index, use the [recursive Prelude database](#index-a-configured-project).

BXL accepts repeated `--target` expressions and prints a map from
configured targets to report paths. Its `fmt`, `lint` and `all` entry
points share the subtarget actions. Use `-m` repeatedly to combine
modifiers. Target selection uses the Buck2 graph and works in a workspace
with no Git metadata. Repeating a check replays outstanding findings
even when no Clang actions run.

The CLI returns 0 for clean reports, 1 for findings and 2 for invalid
arguments, tool failures or unreadable reports. `--json` includes the
configured targets and diagnostic messages. `--diff` shows formatting
changes in unified diff format. The Go command is optional for individual
subtargets, BXL report generation and the native validation gates.

## Apply suggested changes

Buck2 actions only write artifacts. Run the following commands from the
workspace root to apply cached suggestions to source files. Apply lint
edits first because they can introduce new formatting changes. The
`--deps` flag also expands the set of files the command can edit.

```sh
cxx-check lint --fix --deps //app:app
cxx-check fmt --fix //...
cxx-check all //...
```

Each fix command checks the selected targets, applies edits once and
asks Buck2 to recheck when files changed. The final exit code describes
the remaining diagnostics. Use `all` for read-only checks. Lint suggestions
use byte offsets into the original file, so applying a formatting change
to that file requires a fresh lint report.

Only regular source files and headers owned by the selected targets can
be edited. Findings in read-only Git cells remain visible after `--fix --deps`.
Local edits still apply, and outstanding diagnostics give exit code 1.
To edit a dependency, [use a local checkout](dependencies.md#import-a-library).
If a suggestion also needs to change an unselected file, the
whole suggestion stays pending. The CLI combines identical edits from
multiple translation units and checks for conflicting replacements, stale
file contents and symlinks before writing. It replaces each file atomically.
An I/O error during the write phase can leave earlier files updated.

## Module validation

With cmk installed, check a target and its module dependencies in one step.

```sh
cmk modules check //app:app -m release --strict-names
cmk modules check //app:app //math:math -m debug -m asan --advisory --json
```

cmk builds `[module-sources]` and uses the same
[cxxmodules checker](https://github.com/zhscn/cxxmodules/tree/main/buck)
as `cxx-check modules`. Run `cmk modules check` in a Buck2 workspace to
discover module libraries and binaries under `//...`. In workspaces
that also have `cmk.yaml`, supply a label to select Buck2. A directory
argument selects CMake layout checks. Use explicit targets to limit
which packages and source generators Buck2 evaluates.

To check module declarations and re-exports, build a source manifest.
This resolves `srcs`, `select` and generated files without compiling the
module. Pass one or more local manifests to `cxx-check modules`.

```sh
manifest=$(./buck2 build '//math:math[module-sources]' --show-full-simple-output)
cxx-check modules --strict-names "$manifest"
```

The manifest records selected sources, module dependencies and forwarding
edges. The checker recognizes the standard modules and diagnoses duplicate,
missing and hidden providers in project sources. Clang scanning also
checks the presence of explicit standard library targets. Add `--advisory`
for findings about unused edges, forwarded dependencies and public modules
that selected consumers never import by name. These suggestions leave the
exit code unchanged. Check header, link and downstream uses before reducing
visibility. In particular, consumers can [call a re-exported function](linking.md#linking-re-exported-modules)
without directly importing its module.

The checker follows `export import` through interface partitions and
flags interfaces that import implementation partitions. It skips
preprocessor directives, so use the actual build to resolve conditional
imports. Regenerate the manifest after changing sources or configuration.

### Validate during a build

Set `module_checker = "//tools:cxx-check"` on a graph root such as
`//app:app`. The target must expose a host executable through `RunInfo`.
From the rules_cpp checkout build the binary with
`go build -o /path/to/demo/tools/checker ./cmd/cxx-check`, using the
actual path of your project's `tools/` directory. In that directory,
create this `BUCK` file.

```python
genrule(
    name = "cxx-check",
    srcs = ["checker"],
    out = "cxx-check",
    executable = True,
    cmd = "cp $SRCS $OUT && chmod +x $OUT",
    visibility = ["PUBLIC"],
)
```

Buck2 caches the validation result with the checker, manifest and sources.
Register it at one root to avoid checking overlapping dependencies.
Invalid declarations fail the build. Advisory findings remain in the JSON
report. Read it through `[module-check]` or BXL on a root that registers
the checker.

```sh
./buck2 build '//app:app[module-check]' --show-output
./buck2 bxl rules_cpp//tools:ide.bxl:modules -- --target root//app:app
```

## Explain a rebuild

Build `//app:app[impact]` for the configured module graph. Look up a
module in `importers` for its direct target and file pairs. The corresponding
`units` entry records the BMI decision in `reason`, the direct `imports` and
the additional `indirect` modules Clang must load. These edges describe possible
impact. An unchanged intermediate BMI can stop propagation.

Save the Build IDs of two invocations of the same target and configuration
in the shell variables `before` and `after`. Inspect the actual actions.

```sh
./buck2 log what-ran --trace-id "$after" --skip-cache-hits
./buck2 log diff action-divergence --trace-id1 "$before" --trace-id2 "$after"
```

Compare compiler arguments and configuration labels first. A different
`-fmodule-file` artifact indicates a changed BMI input. Match the first
changed scan or compile to the source diff and its included headers.
Divergence reports different outputs for a shared action. A cache miss
alone cannot identify the changed input. Without both logs, report the
possible consumers from the graph separately from observed executions.

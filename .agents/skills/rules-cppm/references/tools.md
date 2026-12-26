# Checks, BXL, and troubleshooting

## Check and fix sources

Use `tine check --help` to confirm local Buck2 support. tine ships its own BXL scripts and
loads them for each invocation through a local Git bundle. Leave project scripts and cell
registrations unchanged. tine looks for Buck2 in `BUCK2`, then the workspace's `./buck2`,
then `PATH`.

In a trusted Buck2 workspace, `tine fmt`, `tine lint` and `tine check` use configured
C++ targets under `//...`. Files matched by a BUCK glob qualify before `git add`.
Tracked files outside those targets stay untouched. Buck2 reuses unchanged results
and tine reports cached findings. Use `--all` to rerun the same selection.

Bare `tine fmt` and `tine fmt --all` edit handwritten sources and headers. Use
`--diff` or `--check` to keep them read-only. Explicit labels make formatting
read-only by default. Lint runs on Clang translation units and needs header dependency
tracking. Use `--fix` only for authorized edits.

For compiler feedback, `tine check --syntax` requests native Clang `[check]`
subtargets. Module targets need rules_cppm v0.7.0 or newer. Use `--deps` with a
label to check dependency implementations. Reserve `--json` and `--all` for
formatting and lint.

Search upward from each source directory for `.clang-format` or `_clang-format`,
`.clang-format-ignore`, and `.clang-tidy`. The template supplies shared settings at the
root. To inherit parent settings, use `BasedOnStyle: InheritParentConfig` for formatting
and `InheritParentConfig: true` for lint. If clang-tidy has no enabled checks, inspect
`Checks` in `.clang-tidy`. Select scope with target labels.

```sh
tine check --syntax //app:app --deps -m release
tine fmt --diff //app:app //math:math
tine lint --deps -m release //app:app
tine check --json --deps -m release //app:app
```

Exit code 0 means clean, 1 indicates findings, and 2 means invalid arguments, tool
failure, or a report error. When authorized to edit the dependencies, run
`tine lint --fix --deps -m release //app:app`. Then run `tine fmt --fix //app:app` on
permitted packages, inspect the diff, and recheck. Remember that `--deps` expands the
editable scope. Discard stale byte offsets after edits and avoid editing generated files
by hand.

Check modules with `tine modules check //app:app -m debug -m asan --strict-names`,
preserving modifier order. Use `--advisory` for dependency and visibility recommendations
and `--json` for reports. With no targets, tine discovers module libraries and applications
in the Buck2 workspace. tine reads `ModuleCompilationInfo.graph` through BXL and
requests only sources, which can run source generators.

## BXL and editors

In a trusted project with rules_cppm v0.6.0+, use
`tine compdb //app:app -m release` for a whole application. It writes
`compile_commands.json` at the workspace root and prints its absolute path.
Keep configurations separate with `-o <file>`. For clangd, use the full
Clang database with `--experimental-modules-support` and set
`--compile-commands-dir` to its directory so standard library sources
outside the workspace use the same commands. For clice, add `--source-only`
to the export. Buck2 prepares generated sources and headers, and clice
builds its own PCMs. With GCC or a source-only export, clangd can miss
references in unopened files. Refresh after changing targets, flags, imports
or generated inputs.

Both `[compilation-database]` and `[full-compilation-database]` list commands only for the
current module target, with paths relative to the workspace. To export directly from Buck2, use
Prelude's BXL command to traverse the configured graph, including ordinary C++ targets,
generated sources, and module units. Replace `root` with the root cell name. Buck2 prints
the database path and prepares imported BMIs. Expand nested `@file` response files
relative to each entry's `directory` when inspecting arguments.

```sh
./buck2 bxl prelude//cxx/tools/compilation_database.bxl:generate -m release -- \
  --targets root//app:app --recursive true
```

`tine prepare` supports module units and ordinary Prelude C++ sources. Use
`tine prepare` to find a unique owner by source path. For shared or generated
files, supply the target and the package-relative path from the plan. The command prints
the absolute path to a single-file compilation database. `tine impact` prints the
dependency graph as JSON.

```sh
tine prepare app/main.cc
tine prepare //app:app main.cc -m release
tine impact //app:app
```

## Diagnose failures and rebuilds

1. **Missing target or attribute.** Check the current cell, package boundaries, BUCK
   `load` paths, and rule version. Find labels with `targets` and file owners with
   `uquery`. Use `cquery` with matching `-m` options for configured results.
2. **Different behavior from the same library.** Compare its configuration IDs in
   `./buck2 cquery //math:math` and `./buck2 cquery 'deps(//app:app, 1)'`. Check the
   compilation database for each root target, since package defaults may differ from
   consumer settings.
3. **Scan, compilation, or BMI failure.** Inspect `imports`, `providers`, `inputs`, and
   `reason` in `[plan]` for dependency edges, visibility, and BMI decisions. An unimported
   implementation partition produces only an object with Clang (`unused-partition`). GCC
   also emits a `.gcm` (`gcc-partition`). Clang diagnoses configuration conflicts when
   loading a BMI. Compare the producer and importer commands in Prelude's recursive
   compilation database, including local flags, inherited macros, and project settings.
   Check the executed compiler and standard module commands with
   `./buck2 log what-ran`.
4. **Link or runtime failure.** Check that the required objects and archives reach the
   final link, look for duplicate implementations, and verify the shared libraries loaded
   from the deployment directory. If an application calls another module through
   `export import`, check the intermediate target's
   [`exported_deps`](deps.md#who-can-use-a-dependency).
5. **Unexpected incremental builds.** Inspect the action graph with
   `./buck2 aquery 'deps(//app:app)'` and possible propagation paths with `tine impact`.
   Compare execution and outputs using two build IDs for the same target and
   configuration.

```sh
./buck2 log what-ran --trace-id "$after" --skip-cache-hits
./buck2 log diff action-divergence --trace-id1 "$before" --trace-id2 "$after"
```

An action can run without changing its output. A comment edit may trigger scanning and
recompilation, yet an identical object allows link reuse. Find the first changed input and
command. When switching LLVM, use a separate versioned directory and update
`[rules_cppm] llvm_prefix`. If a toolchain, symlink target, or system header changed in
place, save diagnostic logs before running `./buck2 clean`.

## Debugging and coverage

Run these commands from the workspace root with a template that provides the corresponding
modifiers. See the
instrumentation guide (Tine `docs/buck2/instrumentation.md`)
for complete examples.

- With Clang, run
  `./buck2 build //app:app '//app:app[dwp]' -m debug -m split_dwarf --show-output`. The
  template uses single mode to retain full debug data in objects. Prelude packages it with
  the matching `llvm-dwp`. Inspect original objects through `[debuginfo]` and standalone
  shared libraries through `[shared][dwp]`. Keep thin archives for ordinary dependencies.
  Add `-m no_lto` for optimized builds and keep object paths stable. The GCC template does
  not support this mode.
- Clang writes `.coverage/%m-%p.profraw` by default. To isolate one run,
  create an empty directory with `profiles=$(mktemp -d)` and run
  `./buck2 test //math:integration -m debug -m coverage -- --env "LLVM_PROFILE_FILE=$profiles/%m-%p.profraw"`.
  Merge profiles with `llvm-profdata merge -sparse`. Give `llvm-cov` the test executable
  from the same configuration and one `-object` argument per instrumented shared library.
  Omitting a library excludes its sources from the report.
- With GCC, enable gcov with `-m coverage`. Build `'//math:math-test[gcno]'` for
  the integration test. For `//math:unit`, build `'//math:math[gcno]'` with
  `-m debug -m coverage`. Isolate counters with `GCOV_PREFIX`, pair each `.gcno` with the test's
  `.gcda` by directory and build, then run `gcov -t`.
- Use `-m no_coverage` on either compiler and `-m no_split_dwarf` with Clang on Linux.
  Cached tests may produce
  no fresh counters. Verify execution and collect remote test data separately.

## Develop rules_cppm

Start with `rules/defs.bzl` and `rules/toolchain.bzl` in the rules repository. Inspect
`graph.bzl` and `modules.bzl` for planning, `compile.bzl` for compilation, and
`native.bzl` for linking. First test module and Prelude interoperability with the
repository's minimal consumer.

```sh
python3 -m unittest discover -s tests
./tests/buck2 run //tests:consumer -c smoke.prefix=/opt/llvm
./tests/buck2 run //tests:consumer -c smoke.compiler=gcc
```

Tine maintains the project template under `starter/`
and integration tests under `tests/integration/`. Build a temporary Tine CLI containing
the candidate rules as described in `docs/upgrading-buck2.md`. Change to
the Tine checkout with `tine` on PATH and `LLVM_PREFIX` set. Run
`BUCK2="$PWD/starter/common/buck2" python3 tests/integration/ci.py`. For GCC, run
`RULES_CPPM_GCC=1 BUCK2="$PWD/starter/common/buck2" python3 tests/integration/integration.py -k test_gcc`.
After changing the template, also create, build, and test a standalone project with tine
and Buck2.

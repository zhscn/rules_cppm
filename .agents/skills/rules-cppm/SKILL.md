---
name: rules-cppm
description: Create, configure, build, run, test, and troubleshoot C++ projects using Buck2 and rules_cppm. Use for BUCK files loading @rules_cppm, target and configuration queries, single-file builds, editor setup, tine checks, third-party dependencies, and development of the rules themselves. For language-only module design or ordinary CMake work, use the corresponding skill.
---

# rules_cppm and Buck2

Identify the workspace root, the project's Buck2 launcher, and the relevant targets.
Prefer the project's `./buck2`. Run examples from the root and replace `//app:app`,
`//math:math`, and filenames with actual labels and paths.

Inspect cells in `.buckconfig`, root and package `PACKAGE` files, toolchain registrations,
and the target's `BUCK` file. Find how the project configures `toolchains//:cxx` and
`toolchains//:modules`. The Tine starter defines aliases such as `-m debug` under
`@rules_cpp_toolchain//config:defs.bzl`. Follow the existing workspace's configuration. For version differences,
consult local macro definitions and `./buck2 <command> --help`.

Use `tine new demo` to create a standalone project. Commit the generated
rule cells, toolchain settings and test adapters alongside the sources.
Build a fresh checkout with the project launcher. In
trusted workspaces, use `tine modules check //app:app -m release` to inspect module
dependencies and re-exports. Build, run, and test with the project's Buck2.

Prefer Prelude's `cxx_library`, `cxx_binary`, and `prebuilt_cxx_library` for ordinary C++.
Use `cxx_module` for a library. Keep each module's partitions with its primary.
With rules_cppm v0.8.0 or newer, use `modules = ["net", "net.http"]`
for primary names that share a library and scan plan. Omit `module` when
setting `modules`. To upgrade an older snapshot, replace the entire
`buck/rules_cppm` cell from the release's `rules/` directory. Verify both
a single object build and the final link. A source scan can skip unused
dependency indexes while the link still needs their libraries. Specify `srcs` and declare
private headers in `headers`. Both lists can use project-defined `glob()` patterns. Use
`cxx_module_binary` for executables that import modules. Pair cross-target `export import`
declarations with [`exported_deps`](references/deps.md#who-can-use-a-dependency). Write
`import std;` or `import std.compat;` directly. Both module rules resolve them on demand.
Keep the standard module targets out of native dependencies.

Set the standard library, ABI, RTTI, and exception policy in the project toolchain.
Publish macros required by headers through their owning `cxx_library`. For optional public
headers, expose a [feature macro](references/deps.md#optional-public-headers) and test
incremental builds when adding files. Inspect imports in `[plan]` and check compiler flags
in `[compilation-database]` and actual action commands.

For shared caching with local execution, use `./buck2 build @buck/cache //app:app`
with a trusted REAPI endpoint and the Tine starter. For remote builds, check the project's root `remote` flag file and
[execution platform](references/workspace.md#remote-execution). With the Tine
starter and a trusted REAPI service, run `./buck2 build @buck/remote //app:app -m release`
or `./buck2 test @buck/remote //math:math`. The flag file prefers remote build actions
and allows local-only tools. Preserve it for build and test reproductions.
For queries, pass the platform setting directly. Test processes default to local.
Inspect `./buck2 log what-ran` immediately after the build.

## Find the right targets

```sh
./buck2 --version
./buck2 root --kind project
./buck2 targets //app: //math:
./buck2 uquery 'owner("app/main.cc")'
./buck2 uquery 'deps(//app:app, 1)'
./buck2 cquery 'deps(//app:app, 1)' -m release
```

- `//pkg:name` identifies a target and `:name` refers to a local target. `//pkg:` matches
  targets in the package. `//pkg/...` includes subpackages. A nested `BUCK` starts a new
  package. Limit builds to relevant targets and consumers.
- Use `uquery` for declared dependencies and file ownership. Use `cquery` for the graph
  after configuration and `select` evaluation. Find direct and indirect consumers with
  `./buck2 uquery 'rdeps(//..., //math:math)'`. Narrow the scope in large repositories.
  Target dependencies alone cannot establish module imports.
- Identify the target and configuration that use the file. A library can be configured
  differently when built directly and through an application. Preserve the original target
  and `-m` order when diagnosing, exporting compilation databases, and retesting.

## Build, run, and test

For quick Clang feedback, use `./buck2 build '//app:app[check]'` or
`./buck2 build '//app:app[check][main.cc]'` with rules_cppm v0.7.0 or newer. The check uses the configured flags and imported BMIs. Run a full
build to verify linking. To check dependency sources too, use
`tine check --syntax //app:app --deps`.

```sh
./buck2 build //app:app -m release
./buck2 run //app:app -m release
./buck2 test //math:math -m debug
./buck2 test //math:math -m debug -m asan
./buck2 test //math:math -m release
```

Pass program arguments after `--`, as in `./buck2 run //app:app -m release -- --help`.
Use `./buck2 test //math:integration` for the GoogleTest public API test
in every mode. Load `project_module` from `//buck:testing.bzl` in a
Tine starter project and put the importer in `integration_srcs`. The
macro registers tests only in the root cell. It adds `//math:unit` in
Debug for private helpers. Keep
`MTEST_CASE` behind `ENABLE_TEST` in implementation partitions.
The application and both tests reuse the same Debug module objects.
List cases with `./buck2 run //math:unit -- --list-ids`. Use `--id file:line`
to select a registration. To diagnose crashes or hangs, pass
`--isolate --timeout 5s` to the unit runner after `--`. A unit run with
zero matching cases fails. Check Buck2's test count because a target
filter can produce `NO TESTS RAN`. See
[workspace setup](references/workspace.md#declare-targets-and-sources).

Both presets support tests. Release uses ThinLTO
with Clang and `-flto` with GCC. `-m opt` changes only the compilation mode. Each modifier
overrides only the constraints it sets. Compare variants with
`./buck2 build //app:app '//app:app?no_rtti'`. See
[workspace configuration](references/workspace.md) for aliases, runtimes, and
configuration inheritance.

Coverage and Split DWARF default to off. Run instrumented tests with
`-m debug -m coverage`. With Clang, build the program and `[dwp]` using
`-m debug -m split_dwarf`. Keep the same configuration when collecting results. See
[debugging and coverage](references/tools.md#debugging-and-coverage).

## Individual files and developer tools

Quote subtargets containing brackets. Use the package-relative paths from `[plan]` as unit
names. Use `--show-output` to map targets to artifacts and `--show-full-simple-output` to
read a single artifact path in a script.

| Task | Example |
| --- | --- |
| Compile one unit and its prerequisites | `./buck2 build '//app:app[object][main.cc]'` |
| Get an interface BMI | `./buck2 build '//math:math[bmi][math.cppm]' --show-output` |
| Prepare editor inputs for one file | `tine prepare //app:app main.cc` |
| Export commands for one target | `./buck2 build '//app:app[compilation-database]' -m release --show-full-simple-output` |
| Export the configured graph for clangd | `tine compdb //app:app -m release` |
| Export sources for clice | `tine compdb //app:app -m debug --source-only` |
| Inspect scan results and BMI decisions | `./buck2 build '//math:math[plan]' --show-output` |

Check declarations with `tine modules check //app:app` and trace affected modules
with `tine impact //app:app`. For workspace formatting and lint, use `tine check`
or `tine check --all` to rerun cached checks. Bare `tine fmt` edits configured
sources and headers in place. Use `tine fmt --diff` for a preview. See
[checks, BXL, and troubleshooting](references/tools.md).

## Make project changes

When upgrading Buck2, follow the
[Prelude upgrade guide](https://github.com/zhscn/rules_cppm/blob/main/docs/upgrading-buck2.md).
Consumers usually copy only the rules directory. Check its version first. For scanning,
import visibility, and BMI scheduling, consult the
[rules_cppm architecture](https://github.com/zhscn/rules_cppm/blob/main/docs/architecture.md).
If a project would still need a feature without named modules, look first at Prelude and
project configuration. See the
Buck2 project guide (Tine `docs/buck2`) for toolchain
presets, test targets, and developer commands. Use the
template development guide (Tine `docs/buck2/development.md`)
for cross-repository tests.

- Read [workspace configuration](references/workspace.md) when creating or integrating a
  project, declaring `cxx_module`, `cxx_module_binary`, or native Prelude targets, or
  using generated files.
- See [dependencies and linking](references/deps.md) for native libraries, diamonds,
  third-party builds, and link changes. Check for usable upstream BUCK targets first. For
  custom builds, fetch sources with Prelude's `http_archive`, `git_fetch`, or
  `extract_archive` and patch them with `genrule`. Declare SDK headers and libraries with
  `prebuilt_cxx_library`.
- For failures or unexpected rebuilds, record the configuration, failing action, and first
  actionable diagnostic. Capture `./buck2 log what-ran --skip-cache-hits` before another
  build replaces the relevant invocation. Distinguish scanning, compilation, archiving,
  linking, and runtime errors. When changing the rules, see
  [development and regression tests](references/tools.md#develop-rules_cppm).
- Report the targets and configurations tested. Distinguish generated reports, tests that
  actually ran, and external environments that remain unverified.

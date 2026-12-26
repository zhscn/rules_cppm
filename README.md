# rules_cppm

Buck2 rules for C++20/23/26 named modules on Linux with **Clang** or **GCC** and on Apple silicon macOS with **Clang**. The compiler reports module imports in P1689 format, Buck2 schedules binary module interface (BMI) and object compilation dynamically in dependency order, and the rules hand the compiled objects to Buck2's bundled Prelude for archiving, shared libraries, and executable linking alongside ordinary C/C++ targets.

## Start a standalone project

[Tine](https://github.com/zhscn/tine) creates a Buck2 workspace with a
DotSlash launcher, compiler presets, checked-in rule cells and tests.
From the rules checkout, run the following commands.

```sh
tine new ../demo           # Add --gcc for GCC 16
cd ../demo
./buck2 run //app:app
```

Commit the generated files, including `buck/rules_cppm` and
`buck/rules_cpp_toolchain`. Use the project launcher directly on a fresh
checkout. To upgrade an existing project, replace the entire `buck/rules_cppm`
directory with the [v0.8.0 rules](https://github.com/zhscn/rules_cppm/tree/v0.8.0/rules).
The launcher and compiler configuration belong to the project.

With v0.8.0, one library can provide several primary names through
[`modules`](docs/reference.md#cxx_module). A consumer's scan selects the
dependency indexes needed by its imports. The final link still includes
the declared native dependencies. See the [network example](tests/network/BUCK).

Use `./buck2 build @buck/cache //app:app` for local execution with a trusted REAPI cache or `@buck/remote` to prefer workers. Ordinary builds stay local.

The generated workspace builds independently with its own `./buck2` launcher. For formatting, linting, and module checks, `tine` supplies its embedded BXL scripts at invocation time. Linting and the combined `tine check` command require a Clang configuration.

In a trusted workspace, `tine fmt`, `tine lint` and `tine check` default to configured
C++ targets under `//...`. Buck2 reuses cached checks. Bare `tine fmt` writes
changes in place. Use `tine fmt --diff` to preview them. See the
Tine tools guide in `docs/buck2/tools.md`
for explicit labels, `--all` and `--fix`. For compiler diagnostics, use
[`tine check --syntax` or the native Clang subtarget](docs/reference.md#clang-syntax-and-semantic-checks).

See `docs/buck2/` in the Tine checkout for presets, sanitizers, dependencies, linking, instrumentation, and developer tools.

## Add to an existing Buck2 workspace

1. Copy [`rules/`](rules/) into your repository (for example, `buck/rules_cppm/`).
2. Register `rules_cppm = buck/rules_cppm` under `[cells]` in `.buckconfig` and include `rules_cppm//...` in `[parser] target_platform_detector_spec`. See [`.buckconfig`](.buckconfig) for a minimal configuration.
3. Alongside your Prelude `toolchains//:cxx` (Clang or GCC with makefile header depfiles) and `toolchains//:python_bootstrap`, register `toolchains//:modules` pointing at the same compiler installation via `prefix` or a Buck2-managed `distribution` directory artifact. See [`tests/toolchains/BUCK`](tests/toolchains/BUCK):

```python
load("@rules_cppm//:toolchain.bzl", "module_toolchain")

module_toolchain(
    name = "modules",
    prefix = "/opt/llvm",   # or distribution = ":llvm"
    visibility = ["PUBLIC"],
)
```

4. Declare a `cxx_module` for each library (with primary interfaces, partitions and implementation units in `srcs` and private headers in `headers`) and `cxx_module_binary` for executables that import modules. Use `exported_deps` when re-exporting another target's module (`export import`). Write `import std;` or `import std.compat;` directly in C++23 sources. The scanner selects the required [standard library BMIs](docs/reference.md#3-standard-library-modules) for each configuration.

```python
load("@rules_cppm//:defs.bzl", "cxx_module", "cxx_module_binary")

cxx_module(
    name = "math",
    srcs = ["math.cppm", "api.cppm", "square.cc"],
    visibility = ["PUBLIC"],
)

cxx_module_binary(
    name = "app",
    srcs = ["main.cc"],
    deps = [":math"],
)
```

To ship several named modules in one library, list their primary names in
`modules`. A consumer can import either name through a single dependency.
The [network example](tests/network/BUCK) also shows two modules with
partitions named `:api`.

```python
cxx_module(
    name = "network",
    modules = ["net", "net.http"],
    srcs = ["net.cppm", "api.cppm", "net.cc", "http.cppm", "http_api.cppm"],
    archive_contents = "normal",
)
```

All units in a target share compiler settings and a scan plan. Use separate
targets for independent configuration, visibility or scan scheduling.

Keep ordinary C/C++ libraries, header targets, executables, and tests in Prelude's `cxx_library`, `cxx_binary`, `prebuilt_cxx_library`, and `cxx_test`.

## Documentation

- **[Upgrading Buck2 and its bundled Prelude](docs/upgrading-buck2.md)** — Compare upstream changes and verify the rules against the candidate launcher and the Tine starter.
- **[Rule & Provider Reference](docs/reference.md)** — Exact attributes for `cxx_module`, `cxx_module_binary`, and `module_toolchain`; standard library targets; subtargets (`[check]`, `[plan]`, `[object]`, `[bmi]`, `[flags]`, `[gcno]`, `[compilation-database]`); providers for BXL tooling; action categories, depfile validation, and planner diagnostics.
- **[Architecture & Design Principles](docs/architecture.md)** — Boundaries between project configuration, Prelude, `rules_cppm`, and the compiler; producer/consumer isolation; visibility vs. link forwarding; dynamic planning and Prelude object metadata.
- **[Buck2 project guides](https://github.com/zhscn/tine/tree/main/docs/buck2)** — End-to-end user guides for the `tine` Buck2 starter template (configurations, dependencies, linking, Split DWARF/coverage, `tine` BXL tools, GCC 16).

## Verification & testing

This repository includes unit tests for standard library manifest parsing (`tests/test_stdlib.py`), a minimal Clang/GCC smoke consumer ([`tests/BUCK`](tests/BUCK) using a native library, an interface partition, an implementation partition, and `import std;`), and compiler BMI compatibility probes ([`tests/compat/`](tests/compat/)).

Run from the repository root with DotSlash, Python 3.11+, and a matching Clang/libc++ or GCC/libstdc++ installation (the pinned [`tests/buck2`](tests/buck2) launcher fetches Buck2 and its bundled Prelude on first use):

```sh
python3 -m unittest discover -s tests
./tests/buck2 build '//tests:math[check]' '//tests:consumer[check]' -c smoke.prefix=/opt/llvm
./tests/buck2 run //tests:consumer -c smoke.prefix=/opt/llvm
./tests/buck2 run //tests:consumer -c smoke.compiler=gcc
python3 tests/demand.py -c smoke.prefix=/opt/llvm
python3 tests/demand.py -c smoke.compiler=gcc
python3 tests/compat/probe.py --clang /usr/bin/clang++
```

Full cross-target integration tests (link modes, diamonds, external cells, Split DWARF, coverage, non-cascading builds, Rust FFI, and `tine` BXL checks) live in `tests/integration/` in Tine and exercise the [embedded rule snapshot](docs/upgrading-buck2.md).

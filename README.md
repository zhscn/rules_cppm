# rules_cppm

Buck2 rules for C++20/23/26 named modules on Linux with **Clang** or **GCC** and on Apple silicon macOS with **Clang**. The compiler reports module imports in P1689 format, Buck2 schedules binary module interface (BMI) and object compilation dynamically in dependency order, and the rules hand the compiled objects to Buck2's bundled Prelude for archiving, shared libraries, and executable linking alongside ordinary C/C++ targets.

## Start a standalone project

[`cmk`](https://github.com/zhscn/clangup) creates a Buck2 workspace with a DotSlash launcher, presets, Clang or GCC toolchains, and [unit and integration tests](https://github.com/zhscn/clangup/blob/main/docs/buck2/modules.md#module-tests). It copies a pinned `rules_cppm` release into `buck/rules_cppm/` and records the tag and commit in `buck/rules_cppm/VERSION`. Choose one of the following commands.

```sh
cmk new demo --buck2              # Clang starter with the latest stable rules_cppm release
cmk new demo --buck2=v0.7.0       # Pin an exact rules_cppm tag (v0.5.0+)
cmk new demo --buck2 --gcc        # GCC 16 starter
```

The generated workspace builds independently with its own `./buck2` launcher. For formatting, linting, and module checks, `cmk` supplies its embedded BXL scripts at invocation time. Linting and the combined `cmk check` command require a Clang configuration.

In a trusted workspace, `cmk fmt`, `cmk lint` and `cmk check` default to configured
C++ targets under `//...`. Buck2 reuses cached checks. Bare `cmk fmt` writes
changes in place. Use `cmk fmt --diff` to preview them. See the
[cmk tools guide](https://github.com/zhscn/clangup/blob/main/docs/buck2/tools.md#optional-developer-tools)
for explicit labels, `--all` and `--fix`. For compiler diagnostics, use
[`cmk check --syntax` or the native Clang subtarget](docs/reference.md#clang-syntax-and-semantic-checks).

See the [Buck2 project guides](https://github.com/zhscn/clangup/tree/main/docs/buck2) in `clangup` for presets, sanitizers, dependencies, linking, instrumentation, and developer tools.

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

- **[Upgrading Buck2 and its bundled Prelude](docs/upgrading-buck2.md)** — Compare upstream changes and verify the rules against the candidate launcher and the cmk starter.
- **[Rule & Provider Reference](docs/reference.md)** — Exact attributes for `cxx_module`, `cxx_module_binary`, and `module_toolchain`; standard library targets; subtargets (`[check]`, `[plan]`, `[object]`, `[bmi]`, `[flags]`, `[gcno]`, `[compilation-database]`); providers for BXL tooling; action categories, depfile validation, and planner diagnostics.
- **[Architecture & Design Principles](docs/architecture.md)** — Boundaries between project configuration, Prelude, `rules_cppm`, and the compiler; producer/consumer isolation; visibility vs. link forwarding; dynamic planning and Prelude object metadata.
- **[Buck2 Project Guides (`clangup`)](https://github.com/zhscn/clangup/tree/main/docs/buck2)** — End-to-end user guides for the `cmk` Buck2 starter template (configurations, dependencies, linking, Split DWARF/coverage, `cmk` BXL tools, GCC 16).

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

Full cross-target integration tests (link modes, diamonds, external cells, Split DWARF, coverage, non-cascading builds, Rust FFI, and `cmk` BXL checks) live in [`clangup/buck2/tests/`](https://github.com/zhscn/clangup/blob/main/docs/buck2/development.md#run-the-test-suite) and run against a local checkout via `CMK_RULES_CPPM=$PWD`.

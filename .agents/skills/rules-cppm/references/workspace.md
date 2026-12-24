# Workspace configuration

## Create or integrate a project

[rules_cppm](https://github.com/zhscn/rules_cppm) provides module rules under `rules/`.
cmk copies a cached project template and fetches the latest stable rules
with Git. Pin a version with `--buck2=v0.7.0`. Read the tag and commit in
`buck/rules_cppm/VERSION`. Buck2 builds directly from the local copy.

Choose a new directory outside existing Buck2 workspaces. Use these commands for Clang or
add `--gcc` at project creation for GCC.

```sh
cmk new demo --buck2
cd demo
./buck2 root --kind project
./buck2 --version
./buck2 test //math:math
./buck2 run //app:app -m release
```

The DotSlash launcher pins Buck2 and its bundled Prelude. The first run may download them.
The Clang starter targets Linux (x86-64 and ARM64) and macOS (Apple silicon).
Use Python 3.11+ and matching Clang, clang-scan-deps, llvm-ar, llvm-ranlib and llvm-nm.
On Linux check LLD, compiler-rt and libc++. On macOS verify the SDK with
`xcrun --show-sdk-path` and use the system linker. The SDK may lack the standard
module sources. Before using `import std;`, check that the selected clang++ returns
a manifest path for `-std=c++23 -stdlib=libc++ -print-library-module-manifest-path`. Check Git, tar, and
extraction tools as needed. The patch example uses GNU patch.

Keep machine-specific absolute paths in the ignored `.buckconfig.local`. Update only the
relevant keys if it already exists.

```ini
[rules_cppm]
llvm_prefix = /opt/llvm
```

Set `llvm_prefix` to the installation root containing `bin/`. Buck2 actions may use a
different search path from your shell. Inspect `./buck2 log what-ran` after a build
for the compiler and link driver. Check target-local flags in the compilation
database. Targets that never use `import std;` may build without standard library module
sources.

On Linux x86-64 or ARM64, run `clangup install default` or install the team's pinned revision.

Copy the installation directory from `clangup list` into the consumer's
`[rules_cppm] llvm_prefix`. The template selects libc++, LLD, compiler-rt, and the libgcc
unwinder. Leave the host default and `PATH` unchanged. An explicit `prefix` in
`default_toolchains` takes precedence. Use a new directory for each package revision, even
if the Clang version stays the same, so Buck2 rebuilds the relevant BMIs.

Alternatively, pin the LLVM archive URL and SHA-256 with Prelude's `http_archive` in
`buck/toolchains/BUCK` and call `default_toolchains(distribution = ":llvm")`. Supply a
relocatable tree with top-level `bin/` and `lib/` directories. See the
[configuration example](https://github.com/zhscn/clangup/blob/main/docs/buck2/workspace.md#let-buck2-supply-llvm).
This mode ignores local `llvm_prefix` and excludes an explicit `prefix`. Run
`./buck2 log what-ran` after rebuilding to check that tools share an installation root. Upgrade
the URL and digest together. The execution environment still supplies system headers and
the C runtime.

## Remote execution

The cmk starter defaults to local execution. From the workspace root, use
`./buck2 build @remote //app:app` to share a worker pool across projects and
worktrees. The root `remote` flag file selects `root//buck/platforms:remote`
and passes `--prefer-remote` for one invocation. The limited hybrid executor
keeps local-only actions such as editor response files on the host. Keep the
default platform local. Selecting the platform alone omits the preference
that sends archiving and linking to workers. To adopt the preset in an older
starter, copy `remote` and `buck/platforms/` from the
[cmk template](https://github.com/zhscn/clangup/tree/main/templates/buck2)
after checking for existing platform definitions.

Configure a trusted service in `~/.buckconfig.d/remote`. A checkout's
`.buckconfig.local` overrides individual user settings. When a local service
provides execution, action cache and CAS on one plaintext loopback endpoint,
use a single address.

```ini
[buck2_re_client]
address = grpc://127.0.0.1:50051
tls = false
```

For network services follow the provider's TLS and authentication instructions.
Check for separate `engine_address`, `action_cache_address` or `cas_address`
settings if a client ignores the common address. Set `instance_name` when required.
The starter accepts optional worker properties as a JSON
object of strings in `[remote] properties`.

For `cquery`, pass the platform setting directly because the query parser
does not accept `--prefer-remote`. Inspect the action log after the build.

```sh
./buck2 cquery -c build.execution_platforms=root//buck/platforms:remote \
  //app:app -m release --output-attribute buck.execution_platform
./buck2 build @remote //app:app -m release
./buck2 log what-ran --format json
```

Check `reproducer.executor` for remote execution, cache hits or local execution.
An unchanged target may produce no actions. To check shared cache reuse, build
the same revision with matching inputs and configuration in a fresh worktree.

After `./buck2 test @remote //math:math`, inspect `test.run` separately. The starter
builds the runner with the selected platform and runs it locally. For a self-contained
test, configure Prelude's `remote_execution` on `cxx_test` or `sh_test` and declare runtime
resources. Follow the [remote test example](https://github.com/zhscn/clangup/blob/main/docs/buck2/modules.md#run-tests-on-a-worker).

Workers need compatible Python, headers and runtimes. A local LLVM prefix must
exist at the same path on each worker. Clang can record temporary paths from an earlier
action in a PCM. The starter's remote platform enables
`-Xclang -fmodules-embed-all-files` to carry inputs across actions.
Apply the same flags to custom platforms that need portable PCMs.

See the [worker setup guide](https://github.com/zhscn/clangup/blob/main/docs/buck2/workspace.md#remote-execution-and-shared-caching).

## Where to make changes

| Location | Responsibility |
| --- | --- |
| `.buckconfig` | Cell paths and aliases, bundled Prelude, execution platforms, and target platform detection |
| Root `remote` and `buck/platforms/` | Remote execution flag file and platform definition |
| Root `PACKAGE` | Defaults and preset aliases registered with `cpp_config()` |
| `buck/config/` | Project constraints, defaults, modifier aliases, and configuration constructor |
| `buck/toolchains/` | `BUCK` registers toolchains. `defs.bzl` maps constraints to compile and link arguments. |
| `buck/testing/` | Inline test helper and GoogleTest entry point selection |
| `math/BUCK` | Module, partition unit tests and public API test |
| `vendor/mtest/` | Bundled unit test module, macros and runner |
| `vendor/gtest/BUCK` | Pinned GoogleTest sources and runner |
| `buck/rules_cppm/` | Module rules, toolchain interface, and helper scripts |
| `buck/config/backend.bzl` | Compiler-specific constraints and aliases for Clang or GCC |
| Package `BUCK` files | Targets, sources, generated files, dependencies, and visibility |
| Optional `vendor/<library>/BUCK` | Third-party source pins, project-owned targets, and patches |

With `cmk new demo --buck2 --gcc`, `gcc_toolchains()` registers one GCC 16 installation
for Prelude and modules. Use the same `cxx_module`, `cxx_module_binary` and `cxx_library` rules. Set libstdc++
ABI macros in the toolchain's `cxx_flags`. Locate module sources through
`g++ -print-file-name=libstdc++.modules.json`. GCC emits a `.gcm` even for unimported
partitions. The GCC template does not provide clang-tidy checks.

GCC scans use the matching `g++-mapper-server` to isolate the workspace's `gcm.cache`. Run
`g++ -print-prog-name=g++-mapper-server` with the configured driver to check its path.
Run `./buck2 clean` after replacing the compiler or system headers in place. If BFD reports a
missing indirect shared library, check the final link command and which libraries need
forwarding through `exported_deps`.

The default `buck/toolchains/BUCK` loads `default_toolchains()` from the same package to
register Clang, module tools, test toolchains, genrule, and Prelude's `python_bootstrap`.
Module builds and cmk checks share `toolchains//:python_bootstrap`, which
defaults to `python3` on the execution platform's PATH. To pin an interpreter, adjust
`system_python_bootstrap_toolchain(interpreter = ...)` in `buck/toolchains/common.bzl` or
use `python_bootstrap_toolchain` with a target providing `RunInfo`.

Edit presets and toolchains in the project's `buck/config/` and `buck/toolchains/`.

To upgrade the rules, replace `buck/rules_cppm/` with the upstream `rules/` directory.
Preserve project configuration. Compare the launcher, `buck/config/` and
`buck/toolchains/` against a fresh starter for the same compiler.

In an existing workspace, keep the platforms and configuration constructor. If Prelude's
Clang toolchain already provides `toolchains//:cxx`, register matching module tools in the
same package.

```python
load("@rules_cppm//:toolchain.bzl", "module_toolchain")

module_toolchain(name = "modules", prefix = "/opt/llvm", visibility = ["PUBLIC"])
```

For `cxx_test` or `sh_test`, register `noop_test_toolchain(name = "test", ...)` and
`remote_test_execution_toolchain(name = "remote_test_execution", ...)` as in the
[template](https://github.com/zhscn/clangup/blob/main/templates/buck2/common/buck/toolchains/common.bzl).
Use a `prefix` from the same LLVM installation as the C++ compiler. To adopt template
presets, bring in `buck/config/`, `buck/toolchains/`, and the root `PACKAGE` together. An
existing constructor can reuse `cpp_aliases()` from `//buck/config:defs.bzl`.

For [module tests](https://github.com/zhscn/clangup/blob/main/docs/buck2/modules.md#module-tests),
follow the [starter](https://github.com/zhscn/clangup/blob/main/templates/buck2/common/math/BUCK).
Load `mtest_module` from `//buck/testing:defs.bzl` for inline cases.
Pass ordinary module attributes and `tests = [":integration"]`. The helper
adds a `cxx_test` named `unit` in Debug. Set `unit` to a distinct target name
for each additional tested module in a package.

- Include `<mtest/mtest.h>` in the global module fragment and write
  `import mtest;` with the other imports. Place `MTEST_CASE("name")` after
  the helper. Guard all three with `#ifdef ENABLE_TEST`.
- The cmk CMake and Buck2 starters share [mtest sources](https://github.com/zhscn/clangup/tree/main/templates/common/vendor/mtest).
  If a project maintains both builds, use one `vendor/mtest/` with its
  `BUCK` and CMake adapter. Keep the guards and cases in the same C++
  implementation partitions. Check the selected configurations separately.
- Each module registers cases in a separate linker section. Only its
  runner uses whole-archive linking to retain unreferenced partitions.
  Check case selection with `./buck2 run //math:unit -- --filter opposite`.
  Use `--exact` for full names or `--id` with the first field from `--list-ids`.
  IDs use the compiled path and line. Refresh them after source edits.
- Cases run sequentially in one process by default. Use
  `./buck2 run //math:unit -- --isolate --timeout 5s` to continue after
  a signal, premature exit or timeout. The runner enforces the limit per
  case. Buck2 still schedules one test target for the module.
- Give the GoogleTest API test a `cxx_module_binary` and keep its entry
  point out of the module sources. Add `GTEST_MAIN` from the same helper
  to its dependencies. Run it with Prelude's `sh_test` in all modes.
  Use `GTEST_FAIL_IF_NO_TEST_LINKED=1` in the test environment.
- Use `cpp_config(inline_tests = False)` to disable inline tests at the root.
  In a child `PACKAGE`, load `set_inline_tests` from `//buck/config:defs.bzl`
  to override that policy for its subtree.

When publishing a source library, keep its root `PACKAGE` and standalone development
configuration. Load rules from `@rules_cppm//:defs.bzl` in the library's `BUCK` files.

When another workspace imports the library as a cell, `cpp_config()` disables
inline cases there and registers presets only at the consumer's workspace root.
The library uses the consumer's `rules_cppm` and `toolchains` cells. See
[cross-repository consumption](deps.md#consume-a-module-library-from-another-repository).

Both templates support `post_link_flags` and `link_ordering`. GCC with BFD defaults to
`topological` ordering. Keep `supports_content_based_paths = False` for ordinary drivers,
since Prelude may otherwise require extra debug path remapping flags.

## Declare targets and sources

To share compile flags, declare Prelude's `cxx_flags` and use `flags = [":common"]` on
each relevant target. Both module target types accept `resources`, `post_linker_flags`,
and `link_ordering`. Put `soname`, `preferred_linkage`, `link_whole`, and exported linker
flags on libraries. Use `binary_linker_flags` for executable-specific arguments.

These two `BUCK` files belong to separate packages. The producer defaults to the target
name for its primary module. Pass `module` explicitly if the names differ.

```python
# math/BUCK
load("@rules_cppm//:defs.bzl", "cxx_module")

cxx_module(
    name = "math",
    srcs = glob(["**/*.cppm", "**/*.cc"], exclude = ["test.cc"]),
    headers = glob(["**/*.h", "**/*.hpp"]),
    visibility = ["//app:app"],
)
```

```python
# app/BUCK
load("@rules_cppm//:defs.bzl", "cxx_module_binary")

cxx_module_binary(
    name = "app",
    srcs = ["main.cc"],
    deps = ["//math:math"],
)
```

- Keep the primary interface, partitions, and implementations together in one
  `cxx_module`. For a combined library, check that the installed rule supports
  `modules` and pass the primary names together, for example
  `modules = ["net", "net.http"]`. Omit `module` and list all the units in `srcs`.
  Use separate targets for distinct flags, visibility or independent scans.
  Use `cxx_module_binary` for an executable that imports modules.
- Module rules require `srcs`. The default `headers` list is empty. The template uses
  `glob()` for sources and private headers. Adjust patterns for other extensions and
  separate the file lists when multiple targets share a package. For a generator with
  multiple outputs, use `srcs = [":generate[api]", "impl.cc"]`.
- If an interface imports an implementation partition, the build graph still supplies its
  BMI. Run `cmk modules check` to detect such imports before consumers encounter
  unreachable declarations during template instantiation.
- When an interface re-exports another target's module, declare
  [`exported_deps`](deps.md#who-can-use-a-dependency) so that shared links can resolve its
  implementation.
- Let scanning select `std` and `std.compat`. To verify configuration isolation, build
  two variants together and compare the `cpp_std` commands in `./buck2 log what-ran`.
  Each configuration shares one BMI per required standard module.
- Set `labels` on the test target. Select tests with `--include fast` or `--exclude fast`
  for the `fast` label. Check the executed test count and inspect the test program's
  configuration and dependencies with `cquery` when needed.

## Configurations and variants

In a project using the template configuration, customize the root `PACKAGE` as follows.

```python
load("//buck/config:defs.bzl", "cpp_config")

cpp_config(
    defaults = ["debug"],
    aliases = {
        "production": ["release", "no_rtti"],
        "ci": ["debug", "asan"],
    },
)
```

`./buck2 build //app:app -m production` selects release settings and disables RTTI.
`./buck2 test //math:math -m ci` runs debug tests with ASan. Custom aliases can combine
template aliases and fully qualified constraint labels.

- For a directly requested target, apply root and subpackage defaults, then target
  modifiers, then command-line modifiers. Ordinary dependencies inherit the consumer
  configuration. A package with Release defaults may build as Release directly and as
  Debug through a Debug application. Consider a transition when a dependency must use a
  fixed configuration.
- Prelude selects ordinary library objects according to link requirements. Clang module
  producers use PIC consistently within a configuration. The `debug` preset selects debug
  hardening and disables LTO. The `release` preset selects `opt` and fast hardening.
  Clang uses ThinLTO for Release. GCC selects `full_lto` (`-flto`), libstdc++, BFD
  and libgcc. Apply overrides such as `-m no_lto` after the preset.
- The template defaults to C++23. Choose `standard = "20"` or `standard = "26"` in
  `default_toolchains` or `gcc_toolchains`. On Linux, Clang's `llvm_runtime`
  combines libc++, LLD, compiler-rt, and libgcc_s. `system_runtime` switches several
  settings together. `libstdcxx` changes only the standard library. Check system linker
  support for LTO and use `-m lld` or `-m no_lto` if needed.
- `CxxToolchainInfo` from `toolchains//:cxx` supplies the compiler, archiver,
  compile and link arguments, and runtime deployment policy (`runtime_dependency_handling`).
  Standard modules read it directly.
  `toolchains//:modules` provides the compiler installation root (`prefix` or `distribution`),
  the depfile processor (`dep_processor`), and `experimental_non_cascading`.
- Both templates apply configuration defaults, then `compile_flags`, then `c_flags` or
  `cxx_flags`. For example, `-m release` with `compile_flags = ["-O1"]` selects `-O1` on
  both backends. Put link arguments in `link_flags` and target-local warnings in
  `compiler_flags`. Coordinate ABI choices across libraries, especially shared type
  layouts and standard library ABI macros.
- `experimental_non_cascading` enables experimental incremental builds with Clang. Compare
  against a normal build using identical configurations and edits. Check actions and
  program behavior. GCC shares the module planner and produces its own CMIs. Verify
  compiler-specific tool subtargets and ABI conventions separately.

## Local execution and caching

For local execution with remote caching, set `local_enabled = True`,
`remote_enabled = False`, `remote_cache_enabled = True`, and `allow_cache_uploads = True`
on the execution platform. After configuring a trusted cache, set
`default_allow_cache_upload = true` under `[buck2]` in `.buckconfig.local`. This permits
uploads for actions that inherit the default, including module scans, compilations, and
standard library BMIs.

Module scans and compilations consult target `allow_cache_upload` first, then the C++
compiler setting, then the workspace default. On executables, `allow_cache_upload` also
controls final linking. Module archives use `archive_allow_cache_upload`. Standard BMIs follow
the compiler cache policy. For generated headers, inspect the producing
rule. Restore an earlier source revision, rebuild, and check `reproducer.executor` with
`./buck2 log what-ran --format json`.

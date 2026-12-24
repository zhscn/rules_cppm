# Rule & Provider Reference

This document specifies the public Starlark API, target attributes, subtargets, providers, toolchain contract, standard library targets, and runtime/planner checks implemented in [`rules/`](../rules/).

For architectural rationale and boundary decisions, see [Architecture & Design Principles](architecture.md).

**Sections:** [1. Targets & rules](#1-targets-and-rules) · [2. Toolchain registration](#2-toolchain-registration) · [3. Standard library modules](#3-standard-library-modules) · [4. Subtargets & `[plan]` schema](#4-subtargets-and-plan-schema) · [5. Providers & BXL interfaces](#5-providers-and-bxl-interfaces) · [6. Actions, depfiles & planner checks](#6-actions-depfiles-and-planner-checks) · [7. Repository tests & probes](#7-repository-tests-and-compatibility-probes)

---

## 1. Targets and rules

Load target macros from `@rules_cppm//:defs.bzl`:

```python
load("@rules_cppm//:defs.bzl", "cxx_module", "cxx_module_binary")
```

### `cxx_module`

Builds one library from one or more named C++ modules. Prelude receives one set of PIC objects for archiving and linking.

```python
cxx_module(
    name,
    srcs,
    module = None,
    headers = [],
    deps = [],
    exported_deps = [],
    tests = [],
    modules = None,
    **kwargs,
)
```

| Parameter | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | `str` | *(required)* | Target name (also the primary module name when both name overrides are omitted). |
| `srcs` | `list[source]` | *(required)* | Module source files (`.cppm`, `.cc`, `.cpp`, `.cxx`, generated targets, etc.). Must be non-empty with unique package-relative `short_path` values. |
| `module` | `str \| None` | `name` | Single primary name, for example `"example.net"`. Mutually exclusive with `modules`. |
| `modules` | `list[str] \| None` | `None` | Non-empty list of distinct primary names. Each must have one interface in `srcs`. Omit partition names. |
| `headers` | `list[source]` | `[]` | Private headers read by this target's units. Membership is hashed so `__has_include` sees added or removed files; undeclared project header reads fail validation. |
| `deps` | `list[dep]` | `[]` | Private module and native Prelude dependencies (not forwarded to consumers). |
| `exported_deps` | `list[dep]` | `[]` | Dependencies whose published module names and Prelude usage/link requirements are forwarded to consumers. Pair with `export import` in C++. |
| `tests` | `list[label]` | `[]` | Associated test targets run by `buck2 test`. |

The [network library](../tests/network/BUCK) declares `modules = ["net", "net.http"]`.
A consumer declares `deps = [":network"]` and may import either or both.
The label `:network` does not introduce a C++ name. Imports within the
library follow the compiler scans. Use `exported_deps` to forward names
from other targets. Choose `archive_contents = "normal"` for a static
archive that embeds its object files.

### `cxx_module_binary`

Scans and compiles translation units that import named modules and links them via Prelude's `cxx_executable`.

```python
cxx_module_binary(
    name,
    srcs,
    headers = [],
    deps = [],
    **kwargs,
)
```

Parameters `name`, `srcs`, `headers`, and `deps` behave as in `cxx_module` (a binary provides no primary module).

### Allowed keyword attributes (`**kwargs`)

[`rules/defs.bzl`](../rules/defs.bzl) enforces a strict allowlist and fails on unsupported attributes (including `compatible_with`, which fails with guidance to use `target_compatible_with` instead):

- **Common to both `cxx_module` and `cxx_module_binary`**:
  - Compile & preprocessor flags: `compiler_flags`, `preprocessor_flags`, `lang_compiler_flags`, `lang_preprocessor_flags`, `flags`
  - Link & debug: `linker_flags`, `post_linker_flags`, `link_style`, `link_ordering`, `extra_dwp_flags`, `separate_debug_info`, `link_execution_preference`, `prefer_stripped_objects`
  - Runtime & caching: `resources`, `allow_cache_upload`
  - Buck2 metadata & selection: `labels`, `visibility`, `within_view`, `target_compatible_with`, `modifiers`, `metadata`
- **`cxx_module` only**:
  - `preferred_linkage`, `link_whole`, `soname`, `supports_stripping`, `archive_allow_cache_upload`, `archive_contents`, `use_archive`, `local_linker_flags`, `exported_linker_flags`, `exported_post_linker_flags`
- **`cxx_module_binary` only**:
  - `executable_name`, `link_preference`, `binary_linker_flags`, `runtime_dependency_handling`

> Keep textual public headers and macros on a Prelude `cxx_library` (using `exported_headers`, `raw_headers`, `public_include_directories`, `exported_preprocessor_flags`) and ABI/language settings in the project's `toolchains//:cxx`.

---

## 2. Toolchain registration

`rules_cppm` depends on three toolchains in the `toolchains` cell:

1. **`toolchains//:cxx`** (Prelude `CxxToolchainInfo`) — Must use `compiler_type` `"clang"` or `"gcc"` with `makefile` header depfiles (`HeadersDepFiles`). Controls compilers, archiver, linker, C++ flags, `runtime_dependency_handling`, `split_debug_mode` (`SplitDebugMode("single")` + `dwp` for Split DWARF), and `gcno_files` (for GCC coverage).
2. **`toolchains//:python_bootstrap`** (Prelude `PythonBootstrapToolchainInfo`) — Python 3.11+ interpreter used by [`depfile.py`](../rules/depfile.py) and [`stdlib.py`](../rules/stdlib.py).
3. **`toolchains//:modules`** (`ModuleTools`) — Registered with `module_toolchain` from `@rules_cppm//:toolchain.bzl`:

```python
load("@rules_cppm//:toolchain.bzl", "module_toolchain")

module_toolchain(
    name = "modules",
    prefix = "/opt/llvm",            # or distribution = ":llvm"
    experimental_non_cascading = False,
    visibility = ["PUBLIC"],
)
```

Specify exactly one of `prefix` or `distribution`. For a distribution, the producing target must supply the compiler directory. The helper checks the output count only.

| Attribute | Type | Default | Description |
| --- | --- | --- | --- |
| `prefix` | `str \| None` | `None` | Absolute installation prefix containing `bin/`. |
| `distribution` | `exec_dep \| None` | `None` | Target whose `DefaultInfo` exposes **exactly one** directory artifact containing the relocatable compiler tree (`bin/`, `lib/`, `include/`). |
| `experimental_non_cascading` | `bool` | `False` | Clang only: tags indirect `-fmodule-file=` BMI inputs with the header depfile tag so Buck2 can filter unchanged indirect BMIs through the compiler depfile. |

### Helper exports in `toolchain.bzl`

- `ModuleTools` provider (`root: str | Artifact`, `experimental_non_cascading: bool`, `dep_processor: RunInfo`)
- `clang_scanner(tools)` → `cmd_args(tools.root, format = "{}/bin/clang-scan-deps")`
- `toolchain_root(prefix, distribution)` → checks that exactly one source is set and that a distribution has one default output
- `module_cache_upload(ctx, compiler)` → returns `ctx.attrs.allow_cache_upload` if set, else `compiler.allow_cache_upload`
- `compiler_flags(info)` → `cmd_args(info.preprocessor_flags or [], info.compiler_flags or [])`
- `module_tools_dep(exec_group = None)` → toolchain dep attribute referencing `toolchains//:modules`

---

## 3. Standard library modules

Write `import std;` or `import std.compat;` in a source of `cxx_module` or
`cxx_module_binary`. Leave the standard modules out of `deps` and `exported_deps`.
P1689 imports determine which BMI files a compilation needs. A plain
`import std;` builds only `std`. A `std.compat` import also needs `std`.
Planning alone does not query the standard library manifest.

The [standard module targets](../rules/BUCK) expose their BMI as the
default output. To diagnose a toolchain, build `rules_cppm//:std` or
`rules_cppm//:std.compat` with the same modifiers as the application.
[stdlib.py](../rules/stdlib.py) queries the configured compiler, reads
the version 1 manifest and resolves its source and system include paths.

| Compiler | Manifest query | BMI compilation |
| --- | --- | --- |
| Clang | `-print-library-module-manifest-path` | `--precompile` produces a `.pcm` |
| GCC | `-print-file-name=libstdc++.modules.json` | `-fmodule-only` produces a `.gcm` |

The selected runtime supplies the library implementation. These actions
produce only BMIs, so the provider adds no objects, archives or coverage
notes to the application. Set ABI macros and runtime options in the
configured C++ toolchain so all importers agree with the standard modules.

---

## 4. Subtargets and `[plan]` schema

Both `cxx_module` and `cxx_module_binary` expose:

| Subtarget | Output | Notes |
| --- | --- | --- |
| `[check]` / `[check][<short_path>]` | Clang diagnostics | Check all units of this target or a single source using its package-relative path. |
| `[plan]` | `graph.json` | Pretty-printed JSON map of per-unit scan/BMI decisions (schema below). |
| `[object][<short_path>]` | `units/<path>.o` | Compiled object for one unit (and its prerequisite BMIs). |
| `[bmi][<short_path>]` | `units/<path>.pcm` (Clang) / `.gcm` (GCC) | Compiled BMI for a BMI-producing unit; fails with `cpp_no_bmi` for object-only units. |
| `[flags][<short_path>]` | `units/<path>.rsp` | Shell-quoted module flags response file with imported BMIs bound as action inputs. |
| `[objects]` | Prelude `cxx_objects_sub_targets` | Object subtargets keyed by output path (`units/<path>.o`). |
| `[compilation-database]` / `[full-compilation-database]` | `compile_commands.json` | Single-target compilation database (identical on module targets; no separate header entries). |
| `[gcno]` | `gcno.list` | Present only when `toolchain.gcno_files` is enabled. Libraries list their own `.gcno` files; binaries list deduplicated transitive `exe.gcno_files + gcno`. |

Additional Prelude subtargets:
- **`cxx_module`**: `[static]`, `[static-pic]`, `[shared]`, `[shared][dwp]` (when `split_debug_mode == SplitDebugMode("single")`), `[third-party-build]`.
- **`cxx_module_binary`**: `[dwp]`, `[debuginfo]`, `[shared-libraries]` (when enabled by toolchain/link mode).

### Clang syntax and semantic checks

```sh
./buck2 build '//tests:consumer[check]' '//tests:math[check]'
./buck2 build '//tests:math[check][square.cc]'
```

Clang runs `-fsyntax-only` with the target's compile flags and scanned
imports. Buck2 builds imported BMIs on demand. A project BMI can also
produce its provider's object in the same action. Checks skip final linking,
so run a full build to verify symbol resolution. A target check covers its
own units. Select dependency targets explicitly or use
`cmk check --syntax //tests:consumer --deps` in a workspace with cmk.

### `[plan]` (`graph.json`) format

Each key is a unit's package-relative `short_path`. The `imports` array uses the scanner's logical names, so `import :api;` in module `math` appears as `math:api`.

```json
{
  "square.cc": {
    "provides": "math:square",
    "bmi": false,
    "imports": ["math:api", "std"],
    "inputs": ["math:api", "std"],
    "indirect": [],
    "providers": {
      "math:api": "root//tests:math/api.cppm",
      "std": "rules_cppm//:std"
    },
    "reason": "unused-partition"
  }
}
```

Possible `reason` values:
- `"interface"` — Primary module interface (`export module M;`) or interface partition (`export module M:P;`). Always emits a BMI.
- `"imported-partition"` — Implementation partition (`module M:P;`) imported by another unit in the target. Emits a BMI.
- `"unused-partition"` — Clang only: implementation partition with no importers. Compiled with `-x c++` (object only, no BMI).
- `"gcc-partition"` — GCC only: implementation partition with no importers. GCC still emits a `.gcm` file.
- `"no-provider"` — Plain `module M;` unit or ordinary source file. Object only.

---

## 5. Providers and BXL interfaces

Defined in [`rules/providers.bzl`](../rules/providers.bzl) and [`rules/artifacts.bzl`](../rules/artifacts.bzl):

| Provider / Record | Emitted by | Fields & purpose |
| --- | --- | --- |
| `ModuleObjectsInfo` | `cxx_module` | `objects: dict[str, Artifact]` maps each local source short path to its PIC object. Excludes dependency objects. Use Prelude link providers for regular consumers. |
| `CppModuleInfo` | `cxx_module` | `compiler: str` (`"clang"` \| `"gcc"`), `index: DynamicValue` (resolves to `[ModuleIndex, ModuleCommands]`). Analysis also provides `owners` (all reachable module labels), `visible` (selectable name to dynamic handle) and `slots` (declared BMIs by primary name and short path). Cross-compiler imports fail during analysis. |
| `ModuleIndex` | Dynamic action or `standard_module` | `primaries: dict[str, CppModule]`, `owners: dict[str, str]`. Publishes visible module names separately from hidden transitive BMI inputs (`CppModule.inputs`). |
| `ModuleCommands` | Dynamic action | `arguments: dict[str, cmd_args]`. Full compiler command per unit with artifact dependencies and header tags attached (unlike text-only response files). Consumed by BXL tools such as `cmk lint`, `cmk prepare` and `cmk compdb`. |
| `ModuleCompilationInfo` | `cxx_module`, `cxx_module_binary` | `source_command: cmd_args`, `commands: DynamicValue`, `headers: list[Artifact]`, `graph: ModuleSources` (tset of `ModuleSourceNode(label, module, modules, sources, deps, exported_deps, plan)`). Consumed by `cmk modules check`, `cmk impact`, and `cmk check`. |
| `CppModule` *(record)* | `artifacts.bzl` | `owner: str`, `bmi: Artifact`, `inputs: dict[str, Artifact]` (transitive BMIs needed to deserialize `bmi`). |

In a source node, `modules` lists the primary names declared by this target.
For a single name, `module` also carries that name for path checks. It is
empty for binaries and multi-module libraries, which have no single naming
root. Tools that read only `module` skip automatic root-based path checks
in that case. Use `modules` to distinguish these libraries from binaries.

Resolving `CppModuleInfo.index` requests the full public index, including
forwarded names. Resolving `ModuleCompilationInfo.commands` only requests
the module indices needed by this target's sources. Use the latter for
editor queries. The [planner](architecture.md#demand-for-a-module-index)
selects dependencies per target, including for single-file subtargets.

For an editor that builds its own modules, use
`cmd_args(info.source_command, "-c", entry.src)` with `info` from
`ModuleCompilationInfo` and a source entry from `CxxCompilationDbInfo`.
Materialize the command inputs to prepare generated sources and headers.
The prefix retains the configured toolchain and target flags. Resolving
`info.commands` instead requests module scanning and supplies the compiler's
per-unit import mappings. See [editor setup](https://github.com/zhscn/clangup/blob/main/docs/buck2/tools.md#index-a-configured-project).

Prelude providers also emitted by [`rules/native.bzl`](../rules/native.bzl):
- Both rules: `DefaultInfo`, `CxxCompilationDbInfo`, `GcnoFilesInfo` (when `gcno_files` is enabled).
- `cxx_module`: standard Prelude library providers (`MergedLinkInfo`, `CPreprocessorInfo`, `ThirdPartyBuildInfo`, etc.).
- `cxx_module_binary`: `RunInfo`, `DistInfo`, `UnixEnvInfo`, and optional `LinkCommandDebugOutputInfo`, `CxxSanitizerRuntimeInfo`, `ValidationInfo`.

---

## 6. Actions, depfiles and planner checks

### Action categories

| Category | Compiler / Tool | Purpose |
| --- | --- | --- |
| `cpp_scan` | Clang: `clang-scan-deps -format=p1689`<br>GCC: `g++ -fmodules -Mno-modules -fmodule-mapper='\|@g++-mapper-server -r /dev/null' -x c++ -E -fdeps-format=p1689r5` | Produces per-unit P1689 JSON scan (`scans/<path>.json`) with makefile header depfile validation. GCC isolates scans from stale workspace `gcm.cache`. |
| `check` | Clang `-fsyntax-only` | Write per-unit diagnostics for Prelude's `[check]` subtarget. |
| `cpp_compile` | Clang (`-x c++-module -fmodule-output=…` or `-x c++`)<br>GCC (`-fmodules -Mno-modules -x c++ -fmodule-mapper=…`) | Compiles each unit in topological import order (`units/<path>.o` + optional BMI / `.gcno`). Module libraries always pass `-fPIC`. |
| `cpp_std` | `stdlib.py` → `clang++` / `g++` | Compiles `rules_cppm//:std` and `rules_cppm//:std.compat` with `-fPIC`. |
| `cpp_module_flags` | `/bin/cp` (`local_only = True`) | Materializes `units/<path>.rsp` with imported BMI artifacts bound as hidden inputs for cold compilation databases. |
| `cpp_no_bmi` | `/bin/sh` (`local_only = True`) | Diagnostic stub bound to `[bmi][<path>]` for units that do not emit a BMI. |

### Header depfile validation (`rules/depfile.py`)

Every `cpp_scan`, `check` and `cpp_compile` action runs through `ModuleTools.dep_processor` (`depfile.py`), which rewrites compiler Make depfiles using Prelude's `makefile_to_dep_file.py` and validates every recorded dependency against Buck2's action metadata JSON (`CPP_INPUTS`, version `1`, resolving symlinks from Prelude header trees):

- `depfile.py makefile <raw> <depfile> <command...>` — Used internally by `cpp_scan`, `check` and `cpp_compile`.
- `depfile.py validate <raw> <depfile>` — Reusable entry point for external BXL checks (such as `cmk lint`) that generate their own raw Make depfiles.
- Any undeclared project header fails with `Undeclared C++ input '<path>'. Declare it in headers or a native dependency.`

### Planner & analysis checks

[`rules/graph.bzl`](../rules/graph.bzl), [`rules/modules.bzl`](../rules/modules.bzl), [`rules/artifacts.bzl`](../rules/artifacts.bzl), and [`rules/native.bzl`](../rules/native.bzl) fail fast on:
- Empty `srcs` or duplicate package-relative `short_path` entries
- Unsupported compiler type (must be `"clang"` or `"gcc"`) or non-makefile header depfile mode
- Cross-compiler module imports (`cannot import <producer> modules into <backend>`)
- More than one P1689 rule or more than one provider per translation unit
- Empty or repeated primary names, a partition listed as a primary, or a provider outside the declared names (including any provider in a `cxx_module_binary`)
- Missing primary module interface in a `cxx_module`
- Duplicate providers (locally or across dependencies) or conflicting BMI artifacts for the same module name
- Importing a module that exists transitively (`owners`) but is not visible via direct `deps` or `exported_deps`
- Missing direct dependency for an imported module name
- Import cycles (caught by Prelude's `post_order_traversal`)

### Local cache upload policy

| Action | Policy |
| --- | --- |
| `cpp_scan` & `cpp_compile` | Target `allow_cache_upload` → `cxx_compiler_info.allow_cache_upload` → Buck2 default |
| `cpp_std` (`std`, `std.compat`) | `cxx_compiler_info.allow_cache_upload` → Buck2 default |
| Module library archive | `archive_allow_cache_upload` |
| Module executable link | `allow_cache_upload` (`exe_allow_cache_upload`) |

---

## 7. Repository tests and compatibility probes

| Test | Command | What it verifies |
| --- | --- | --- |
| Manifest unit tests | `python3 -m unittest discover -s tests` | `rules/stdlib.py` manifest version checks, `local-arguments.system-include-directories`, duplicate/missing entries. |
| Clang smoke consumer | `./tests/buck2 run //tests:consumer -c smoke.prefix=/opt/llvm` | Minimal Prelude `cxx_library` + `cxx_module` (interface & implementation partitions + `import std;`) + `cxx_module_binary` using Clang + libc++. |
| GCC smoke consumer | `./tests/buck2 run //tests:consumer -c smoke.compiler=gcc` | Same consumer graph compiled with GCC and `libstdc++.modules.json`. |
| Demand-driven imports | `python3 tests/demand.py -c smoke.prefix=/opt/llvm` or `python3 tests/demand.py -c smoke.compiler=gcc` | Verifies skipped generators, changes to imports, forwarding, visibility, duplicate owners, BXL queries, multi-module archives and static, PIC and shared links. |
| Compiler compatibility probes | `python3 tests/compat/probe.py --clang /usr/bin/clang++ [--gcc /usr/bin/g++] [--extended]` | Emits JSONL compatibility records testing mismatched flags (`-fno-exceptions`, `-fno-rtti`, `-fshort-enums`, `-fPIC`, `-march`, ASan field padding, etc.), stale indirect CMIs, and OpenMP across compilers. |

CI workflow [`.github/workflows/compat.yml`](../.github/workflows/compat.yml) runs the unit tests, Clang 18 compat smoke probe, Clang 23.1.8-2 Buck2 consumer (`ubuntu-24.04`), and GCC 16 Buck2 consumer (`fedora:45`).

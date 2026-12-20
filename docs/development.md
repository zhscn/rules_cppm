# Developing rules_cpp

Run these commands from the rules_cpp checkout. Projects created by
`new.py` use their own local rule cell. To try a rule change there,
[refresh the copy](workspace.md#update-the-local-rule-cell) or generate
a new project.

Before extending a rule or provider, read the [architecture guide](architecture.md)
to identify which layer owns the behavior and how to test it.

## Find the implementation

| Area | Entry points |
| --- | --- |
| Project creation and public API | [Starter](../new.py), [target definitions](../rules/defs.bzl) |
| Compile requirements and published outputs | [outputs](../rules/outputs.bzl), [providers](../rules/providers.bzl), [Prelude interop](../rules/native.bzl) |
| Configuration and compiler arguments | [Aliases](../buck/config/defs.bzl), [toolchain](../buck/toolchains/defs.bzl), [module tools](../rules/toolchain.bzl) |
| Modules and links | [Scanning and compilation](../rules/compile.bzl), [graph](../rules/graph.bzl), [planning](../rules/modules.bzl), [standard modules](../rules/stdlib.bzl) |
| Inline tests | [Project macro](../buck/testing/defs.bzl), [registration](../buck/testing/test.h), [runner](../buck/testing/main.cc) |
| Dependencies | [Prelude source examples and prebuilt SDKs](dependencies.md) |
| GCC backend | [Toolchain](../buck/gcc_modules/defs.bzl), [Mapper](../rules/artifacts.bzl), [Standard library](../rules/stdlib.py) |

## Run the test suite

Use the [Linux workflow](../.github/workflows/compat.yml) for the tool versions
and installation layout. In addition to the [workspace tools](workspace.md#set-up-local-tools),
install a stable Rust toolchain, the system libstdc++ and zlib
development packages, Git, tar and GNU patch. Put DotSlash
and `rustc` on `PATH`. Replace `/opt/llvm` below with the installation
that supplies Clang, clang-scan-deps, llvm-dwp,
llvm-dwarfdump, llvm-profdata and llvm-cov. Use the matching gcov for GCC tests.

```sh
export BUCK2="$PWD/buck2"
export LLVM_PREFIX=/opt/llvm
python3 -m unittest discover -s tests
python3 tests/ci.py
```

[The local CI suite](../tests/ci.py) fails on skips. It creates disposable
consumers of the rule cell and uses `BUCK2` and `LLVM_PREFIX` from
the environment. [Integration cases](../tests/cases/) are grouped by
feature and use the [workspace fixture](../tests/workspace.py). For a
narrower run, pass test names to
[the integration runner](../tests/integration.py).

```sh
python3 tests/integration.py Project.test_starter Project.test_project_config
python3 tests/integration.py Project.test_source_cell_starter Project.test_source_cell_diamond
python3 tests/integration.py Project.test_vendor_sources Project.test_patched_module
python3 tests/integration.py Project.test_prelude_git_fetch Project.test_local_archive
python3 tests/integration.py Project.test_module_link_modes Project.test_pic_unrelated_shared_dep
python3 tests/integration.py Project.test_reexported_module_link Project.test_shared_inline_link
python3 tests/integration.py Project.test_inline_test_modifiers Project.test_optional_public_header
python3 tests/integration.py Project.test_prelude_toolchain Project.test_toolchain_prefix Project.test_toolchain_distribution
python3 tests/integration.py Project.test_split_dwarf Project.test_clang_coverage
RULES_CPP_GCC=1 python3 tests/integration.py Project.test_gcc_coverage
python3 tests/integration.py Project.test_independent_toolchain Project.test_prelude_module_api
python3 tests/integration.py Project.test_module_cache_upload Project.test_standard_archive_cache
python3 tests/integration.py Project.test_clang_import_diagnostic Project.test_header_flags_stay_local
```

The source cell tests use temporary local Git repositories.
`test_independent_toolchain` imports a library into a workspace with its
own platforms and Clang flags. It checks the consumer's configuration
on both sides of the import and the test runner's availability.
The diamond test pins a different revision of the shared dependency in the consuming
workspace, verifies both importers use one BMI and checks the final link.
It also exercises a cell alias and a conflicting second provider.

Run the [GCC tests](extensions.md#gcc-backend) separately with GCC 16
and libstdc++ module sources.

## Compiler compatibility probes

Run `python3 tests/compat/probe.py --clang /usr/bin/clang++` for the CI smoke
test. For the full comparison use a Clang installation with libc++ modules,
GCC 16 with libstdc++ module sources, CMake 4.5 and Ninja on Linux x86-64.

```sh
python3 tests/compat/probe.py --extended \
  --clang "$LLVM_PREFIX/bin/clang++" --gcc /usr/bin/g++ > matrix.jsonl
```

Each compiler runs in isolated directories. Matching baseline configurations
must succeed. Cross-configuration outcomes are observations, including
rejected imports, unavailable features and layout disagreements. Compare
the application and peer module maps to see whether CMake shared a BMI.
The enum probe compares the archive with the consumer. The string probe
compares a textual libstdc++ header with a default standard module by
passing only an integer across the boundary. Use the integration suite for
Buck visibility, diamonds and link strategies.

## Compare configured variants

Use `Project.test_module_link_modes` to check static, PIC and shared
links of one module diamond. `Project.test_pic_unrelated_shared_dep`
changes the public flags of a sibling library and checks the original
application's compilation database and the actions Buck2 reran.

## Measure planning cost

Run `python3 tests/graph_workload.py --size 31` on Linux with the same
environment as the integration suite. Use 3n+1 modules for complete diamonds.
Each graph gets an isolated daemon. The plan time includes startup, analysis,
scanning and dynamic planning. The following build measures the remaining
compilations and link. Peak memory is the cumulative daemon high water mark
from procfs. The edit changes the first module's function body.

A chain of n modules carries n(n−1)/2 prior module references in compiler
commands, while each fan-out leaf needs just one. Each target publishes
its own commands through `CxxCompilationDbInfo`. Prelude traverses the
configured graph when an editor requests a recursive database. The
external cmk tools query that provider and `ModuleCompilationInfo`.
A compilation database entry can reference BMIs through a response file.
Tracking the text of that file alone misses changes to a BMI at the same
path. The lint rule resolves `ModuleCommands` from the configured target's
dynamic value to keep the command's artifact dependencies and header tags.
The same commands let cmk prepare a single translation unit. Ordinary C++
commands come from Prelude. The module graph carries typed source artifacts,
direct and exported dependencies, and a plan artifact per target. The
source checker requests only the sources. The impact query requests plans,
which require scanning. The consuming tool owns both output formats.

For checks that produce a Make depfile, invoke `ModuleTools.dep_processor`
with `validate <raw> <output>` and supply Buck2 action metadata through
`CPP_INPUTS`. This uses the compiler's input validation and keeps the
processor's internal files private.

Run `python3 tests/graph_workload.py --size 100 --profile` separately
to measure the application target's analysis allocations.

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
| Project creation and public API | [Starter](../new.py), [target definitions](../buck/rules_cpp/defs.bzl) |
| Compile requirements and published outputs | [outputs](../buck/rules_cpp/outputs.bzl), [providers](../buck/rules_cpp/providers.bzl), [Prelude interop](../buck/rules_cpp/native.bzl) |
| Configuration and compiler arguments | [Aliases](../buck/config/defs.bzl), [toolchain](../buck/toolchains/defs.bzl), [module tools](../buck/rules_cpp/toolchain.bzl) |
| Modules and links | [Scanning and compilation](../buck/rules_cpp/compile.bzl), [graph](../buck/rules_cpp/graph.bzl), [planning](../buck/rules_cpp/modules.bzl), [standard modules](../buck/rules_cpp/stdlib.bzl) |
| Dependencies | [Prelude source examples](dependencies.md), [SDKs](../buck/recipes/sdk.bzl) |
| Optional recipes | [Rules](../buck/recipes/defs.bzl), [Toolchain settings](../buck/recipes/toolchain.bzl), [Bash environment](../buck/recipes/recipe.py), [CMake install script](../buck/recipes/install.sh) |
| GCC backend | [Toolchain](../buck/gcc_modules/defs.bzl), [Mapper](../buck/rules_cpp/artifacts.bzl), [Standard library](../buck/rules_cpp/stdlib.py) |

## Run the test suite

Use the [Linux workflow](../.github/workflows/compat.yml) for the tool versions
and installation layout. In addition to the [workspace tools](workspace.md#set-up-local-tools),
install a stable Rust toolchain, the system libstdc++ and zlib
development packages, CMake, Ninja, Git, tar and GNU patch. Put DotSlash, CMake, Ninja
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
python3 tests/integration.py Project.test_archive_recipe
python3 tests/integration.py Project.test_cpp_recipe Project.test_cmake_package
python3 tests/integration.py Project.test_recipe_cmake_module_sources
python3 tests/integration.py Project.test_module_link_modes Project.test_pic_unrelated_shared_dep
python3 tests/integration.py Project.test_reexported_module_link Project.test_shared_inline_link
python3 tests/integration.py Project.test_recipe_audit_settings Project.test_cmake_char_abi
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

Run [RocksDB](#exercise-a-local-rocksdb-checkout) and
[GCC](extensions.md#gcc-backend) separately when the
corresponding dependencies are available.

## Exercise a local RocksDB checkout

The opt-in test uses Git and the host zstd development package. It pins
the checkout's current HEAD and passes the local repository URL and commit
to Prelude's `git_fetch`. Only committed sources enter the build. Keeping
the upstream BUCK files inside the generated tree lets `filegroup` combine
the checkout and the local CMake wrapper in one directory.
The [CMake wrapper](../tests/rocksdb/project/CMakeLists.txt)
sets the include order for the MultiScan translation unit under libc++.
Transaction assertions in this source tree require RTTI in Debug.

```sh
RULES_CPP_ROCKSDB="$HOME/project/rocksdb" ROCKSDB_JOBS=4 \
  python3 tests/integration.py Project.test_rocksdb
```

The test builds a static library in Debug with ASan and in Release with
ThinLTO and RTTI disabled. The [consumer](../tests/rocksdb/main.cc) writes a
value using zstd compression, flushes, closes, reopens and checks the value.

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
The impact query reads the plan artifacts from the module source graph.
Keep analysis of these outputs in the consuming tool.

Run `python3 tests/graph_workload.py --size 100 --profile` separately
to measure the application target's analysis allocations.

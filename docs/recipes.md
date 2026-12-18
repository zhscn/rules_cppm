# Optional build recipes

When a dependency needs its own configuration or build tools, use
`cmake_package` for a CMake install tree or `cpp_recipe` for a custom
Bash script. Both rules produce directories that
[`prebuilt_cxx_library`](dependencies.md#prebuilt-sdks) can consume.
For a library with a known set of sources, see
[building directly with Buck2](dependencies.md#build-fmt-from-source).

## Enable recipes

Run the starter with the optional package enabled.

```sh
python3 new.py --with-recipes ../demo
```

For an existing starter, copy [buck/recipes/](../buck/recipes/) into the
project root at the same path. Register its settings in `buck/toolchains/BUCK`
alongside the C++ toolchain. Replace `root` with the project's cell name.

```python
load("@root//buck/recipes:toolchain.bzl", "recipe_toolchain")
load(":defs.bzl", "default_toolchains")

default_toolchains(recipe_toolchain = recipe_toolchain)
```

Recipes use the starter's [modifier aliases](../buck/config/defs.bzl)
for the optional build transition. They read the configured compiler and
linker flags from `toolchains//:cxx`. The [registration macro](../buck/toolchains/defs.bzl)
passes the LLVM installation, C++ standard, compilation mode, target triple
and sysroot to `toolchains//:recipes`. With a [Buck2-managed LLVM
distribution](workspace.md#let-buck2-supply-llvm), the recipe receives
absolute tool paths so they remain valid inside its private build directory.
For a project with its own C++ toolchain,
load `recipe_toolchain` as above and register it directly alongside `cxx`.

```python
recipe_toolchain(
    name = "recipes",
    prefix = "/opt/llvm",
    standard = "23",
    compilation_mode = "dbg",
    visibility = ["PUBLIC"],
)
```

Match the settings to the compiler flags for each configuration. When
setting `target_triple`, supply the matching `sysroot` as well.
The recipe maps `dbg` and `fastbuild` to `Debug` and `opt` to `Release`.
Other mode names pass through as CMake build types. If the toolchain supplies no `standard` metadata,
the recipe leaves `CMAKE_CXX_STANDARD` to the upstream project.

```python
load("//buck/recipes:defs.bzl", "cmake_package", "cpp_recipe")
```

Use `needs` for packages a recipe reads during the build. Put libraries
needed for compilation or linking in `deps` or `exported_deps` on the C++
target. A dependency can serve both purposes. The [Bash example](#bash-recipes)
demonstrates this distinction.

The [dependency guide](dependencies.md) covers Git sources, archives
and patches. [Package configuration](#choose-a-package-configuration)
controls reuse across build variants.

## Build and consume an install tree

This example builds fmt as a static library for use through
`#include <fmt/format.h>`. The application depends on the label
`//vendor:fmt`. Three targets describe the steps that produce it.

1. `http_archive` verifies and extracts the archive. If the source
   tree already exists, use its directory as `src` and skip the fetch.
2. [`cmake_package`](../buck/recipes/defs.bzl) calls `cpp_recipe`
   with the [CMake install script](../buck/recipes/install.sh).
   It produces one install tree per configuration.
3. `prebuilt_cxx_library` selects the archive and publishes its include
   directory. For a project that installs several libraries, declare
   subtargets for each library on the same install target.

### Configure fmt

Put the following in `vendor/BUCK`. `FMT_MODULE=OFF` selects the
ordinary library. CMake can still scan the C++ sources for imports.
For projects that publish module interfaces, see
[external module sources](dependencies.md#external-module-sources).

```python
load("//buck/recipes:defs.bzl", "cmake_package")

http_archive(
    name = "fmt_src",
    urls = ["https://codeload.github.com/fmtlib/fmt/tar.gz/refs/tags/12.2.1"],
    sha256 = "449374d74f31b67796dece454d59b93e6f1538efcce0e9ac78000c98142c139e",
    strip_prefix = "fmt-12.2.1",
)

cmake_package(
    name = "fmt_build",
    src = ":fmt_src",
    sub_targets = ["lib/libfmt.a", "include"],
    options = {
        "BUILD_SHARED_LIBS": "OFF",
        "FMT_DEBUG_POSTFIX": "",
        "FMT_DOC": "OFF",
        "FMT_MODULE": "OFF",
        "FMT_TEST": "OFF",
    },
)

prebuilt_cxx_library(
    name = "fmt",
    preferred_linkage = "static",
    header_dirs = [":fmt_build[include]"],
    static_lib = ":fmt_build[lib/libfmt.a]",
    visibility = ["PUBLIC"],
)
```

### Link the application

Use the [example application](dependencies.md#link-the-application) with
`deps = ["//vendor:fmt"]` in `app/BUCK`. To inspect the installation, build
`//vendor:fmt_build` with `--show-output` and the same modifiers. The example
keeps the archive name consistent across Debug and Release.

### Configure the CMake build

Install [CMake and Ninja](workspace.md#set-up-local-tools). On the first
configure, CMake initializes its compiler and linker flags from `CFLAGS`,
`CXXFLAGS` and `LDFLAGS`. The toolchain file selects the compilers, C++
standard and target platform. Ninja passes the compile flags to both
Clang and `clang-scan-deps` so they use the same standard library and
preprocessor settings.

Pass upstream cache options as strings. The recipe reserves `CMAKE_*` and
`FETCHCONTENT_FULLY_DISCONNECTED` for the toolchain and build settings.

A project may need its own feature switch as well as the compiler flag. For instance, RocksDB's
`WITH_UBSAN` also defines a macro that changes the source it compiles. Map
these options with `select()` as in the [RocksDB example](../tests/rocksdb/BUCK.in).
Pass macros that affect public class layout to the library's consumers
through `exported_preprocessor_flags` with an explicit `-D`. The [integration test](development.md#exercise-a-local-rocksdb-checkout)
shows how to exercise two configurations with a local checkout.

* `src` is a declared directory or a generated directory containing the root
  `CMakeLists.txt`. A nested `BUCK` file creates a new package boundary.
  A generated tree can contain upstream `BUCK` files. To add a project
  wrapper use `filegroup` with a path mapping as in the RocksDB example.
* `needs` accepts a mapping of names to packages as in [Bash recipes](#bash-recipes).
  The recipe supplies transitive search paths to CMake and pkg-config.
  If the final link also needs those libraries, declare their Buck2
  labels in `deps` or `exported_deps` on the prebuilt library. Use
  `exported_linker_flags` for system dependencies such as `-lzstd`.
* Buck2 configures, builds and installs in one local action. CMake uses
  Ninja, the selected Clang toolchain, PIC by default, and two build jobs
  unless `jobs` is set. With `offline = True` (the default), CMake sets
  `FETCHCONTENT_FULLY_DISCONNECTED`. Upstream scripts and system package
  discovery still run on the host.
* The action uses `DESTDIR` and a logical prefix of `/usr`. Its output is
  the content under that prefix, with local symlinks materialized. Use
  relative install destinations. Non-relocatable package metadata may
  still refer to host paths.

### Audit compiler and linker options

To check how an upstream project changes the toolchain defaults, set
`audit = True` on `cmake_package`. This enables a CMake File API query and
adds a report subtarget. The default is `audit = False`. With auditing enabled, a conflicting
setting fails the build before compilation. The report is separate from
the installed files.

```sh
./buck2 build '//vendor:fmt_build[audit]' -m release --show-output
```

Before compiling, the audit compares the generated Ninja C and C++ commands
with the recipe environment. This catches missing settings when an upstream
project replaces a flag list. Checks cover the compiler, target, CPU selection, C++ dialect,
standard library, known ABI macros, RTTI, exceptions, PIC, sanitizers and LTO.
The audit compares the effective signedness of plain `char` and structure
packing after processing flags in command order. For example,
`-fno-signed-char` and `-funsigned-char` select the same representation.
It checks driver links for runtime, linker, sanitizer and LTO overrides.
The CMake File API provides a separate count of expected commands.
The audit reports the settings and command counts. The check covers CMake's
standard Ninja rules. Custom commands, nested builds, private project macros
and implicit driver defaults need separate review. Project warning flags
can differ.

## Bash recipes

Use `cpp_recipe` when the upstream project uses its own build tools, or when
the files you need are split between the source and build trees. A recipe
runs once per configured package. Bash decides how to build and stage the
files. Buck2 owns the inputs, build order and result. Several libraries can
select different parts of that result.

For example, suppose `codec/` contains `codec.cc` and `codec.h`, and the
implementation calls a library built by `//vendor/support:build`. Its
corresponding C++ library target is `//vendor/support:support`.

```python
load("//buck/recipes:defs.bzl", "cpp_recipe")

cpp_recipe(
    name = "build",
    script = "build.sh",
    src = "codec",
    needs = {"support": "//vendor/support:build"},
    env = {"LEVEL": "3"},
    sub_targets = ["source", "build/include", "build/libcodec.a"],
)

prebuilt_cxx_library(
    name = "codec",
    preferred_linkage = "static",
    header_dirs = [":build[source]", ":build[build/include]"],
    static_lib = ":build[build/libcodec.a]",
    deps = ["//vendor/support:support"],
    visibility = ["PUBLIC"],
)
```

In `build.sh`, keep the source and generated headers in separate directories
if the consumer needs both. An upstream project with an install step can
install directly into `"$CMK_PREFIX"`.

```bash
#!/usr/bin/env bash
set -euo pipefail

echo "#define CODEC_LEVEL $LEVEL" > config.h
printf '%s\n' "$CXXFLAGS" > cxx.rsp
"$CXX" @cxx.rsp -I"$CMK_WORK" -I"$CMK_DEP_SUPPORT_PREFIX/include" \
    -c "$CMK_SRC/codec.cc" -o codec.o
mkdir -p "$CMK_PREFIX/source" "$CMK_PREFIX/build/include"
cp "$CMK_SRC/codec.h" "$CMK_PREFIX/source/"
cp config.h "$CMK_PREFIX/build/include/"
"$AR" rcs "$CMK_PREFIX/build/libcodec.a" codec.o
```

`needs` gives the build script access to other packages. Its keys name the
direct inputs. The script might need a code generator that the final binary
never links. Conversely, creating a static archive may leave references to
another library unresolved until the final link. Declare those libraries in
`deps` on the consuming `prebuilt_cxx_library`. Use `exported_deps` if
consumers also need their public headers or definitions.

### Recipe environment

Buck2 runs `/bin/bash` in an empty working directory. Each string in `args`
becomes one positional argument, including spaces and shell metacharacters.
Set `env` to a dictionary of literal strings for project-specific options. These values,
the script, source, tool paths, flags and dependency directories participate
in the action key. Use `extra_inputs` for additional workspace files the
script reads. Shell flags from the invoking terminal are not forwarded.

Recipes read the native toolchain's C and C++ compilers, archive tools
and driver arguments. Each tool must resolve to a single executable
path for the shell and CMake environment. The recipe inherits project
configuration. Declare any additional header macros the external
project needs in its build options and on its consuming header target.

| Variable | Meaning |
| --- | --- |
| `CMK_SRC` | Private writable copy of `src`, including a directory produced by a Prelude rule. Unset when `src` is omitted. |
| `CMK_WORK`, `CMK_PREFIX` | Scratch working directory and empty staging directory. |
| `CMK_PROJECT_ROOT` | Workspace root for locating files declared in `extra_inputs`. |
| `CMK_JOBS` | `jobs` as a decimal number, default 2. Buck2 also uses this as the action weight. |
| `CC`, `CXX` | Paths to the selected Clang C and C++ drivers. |
| `CFLAGS`, `CXXFLAGS` | C and C++ compiler arguments, including `-fPIC` when requested. |
| `LDFLAGS` | Driver arguments for linking, including the configured linker and runtime selection. |
| `AR`, `RANLIB`, `NM` | LLVM tools from the configured installation. |
| `CMK_TOOLCHAIN_FILE`, `CMK_BUILD_TYPE` | CMake toolchain file and suggested build type. Pass `-DCMAKE_TOOLCHAIN_FILE="$CMK_TOOLCHAIN_FILE"` to CMake. |
| `CMK_PIC` | Requested position independence, `ON` or `OFF`. |
| `CMK_TARGET`, `CMK_SYSROOT` | Explicit target triple and sysroot, empty for driver defaults. |
| `CMK_PROCESSOR` | Architecture component of the explicit target triple, empty for the driver default. |
| `CMK_DEP_<NAME>_PREFIX` | Absolute path of a direct need. Names are uppercased and non-alphanumeric characters become underscores. Collisions fail. |
| `CMAKE_PREFIX_PATH`, `PKG_CONFIG_PATH` | Transitive package prefixes and their existing pkg-config directories, direct needs first. |
| `PATH` | CMake and Ninja overrides, LLVM tools and host tools. |

The recipe must pass the selected flags to the upstream build. Each flag
variable is a shell-quoted string. Tools such as CMake can read these
variables directly. For a direct Clang invocation, write the relevant
string to a response file as in `build.sh` above. Use `CFLAGS` for C,
`CXXFLAGS` for C++ and `LDFLAGS` for the driver link. A combined compile
and link needs both sets. Expanding `$CXXFLAGS` unquoted in Bash splits
arguments containing spaces. Expanding it in double quotes passes the
entire list as one argument.

For a separate diagnostic output, set `report = "summary"` and write JSON
to `$CMK_REPORT`. Buck2 exposes the file as `[summary]` outside the package
directory.

The [recipe runner](../buck/recipes/recipe.py) follows cmk's conventions.
Recipes can run without a cmk installation. Stage all files needed by
downstream builds under `CMK_PREFIX`.
Copy required generated files there and keep paths in published metadata
relocatable. Local symlinks are materialized. Empty packages and symlinks
outside the tree fail. A root `.cmk-exports` file belongs to cmk's configure
step and is omitted. Use `sub_targets` to expose selected relative paths,
for example `":build[build/include]"`.

Recipes are trusted local actions. Declare external inputs explicitly and
use pinned source trees. Host tools, arbitrary filesystem reads and network
requests made by the script are outside Buck2's dependency tracking.
The build requests PIC by default. Check that upstream actually used
the configured ABI and PIC flags before publishing prebuilt artifacts.
Review the commands or use the
[audited CMake build](#audit-compiler-and-linker-options) when applicable.

## Choose a package configuration

By default both `cpp_recipe` and `cmake_package` inherit the consuming
target's configuration. If an expensive library can serve multiple
configurations, set `build_modifiers` on its build target. For example,
`build_modifiers = ["opt", "no_lto", "no_sanitize", "no_tests"]` selects
optimized machine code and leaves instrumentation to the application.
Sanitizers then have less coverage inside that library.

Buck2 applies this transition before selecting the toolchain, evaluating
`select()` and configuring dependencies. Allowed overrides are `dbg`,
`fastbuild`, `opt`, `no_sanitize`, `no_lto`, `thin_lto`, `full_lto` and
`no_tests`. The remaining constraints must still match for two requests to
share a configured target. In particular, the default Debug and Release
presets select different libc++ hardening levels. To verify reuse with the
example overrides, compare `-m debug -m hardening_fast` and `-m release`
in `./buck2 cquery 'deps(//vendor:codec, 1)'`.

## Install module sources

A recipe can expose installed module sources and generated headers to
[the native module rules](dependencies.md#external-module-sources).
The following project installs both under its configured prefix.

```python
load("@rules_cpp//:defs.bzl", "cpp_module")
load("//buck/recipes:defs.bzl", "cmake_package")

cmake_package(
    name = "package",
    src = "upstream",
    sub_targets = ["modules/api.cppm", "generated"],
)
prebuilt_cxx_library(
    name = "headers",
    header_only = True,
    header_dirs = [":package[generated]"],
)
cpp_module(
    name = "api",
    srcs = [":package[modules/api.cppm]"],
    deps = [":headers"],
    visibility = ["PUBLIC"],
)
```

# Modules and targets

Use one target per named module. The name tells Buck2 which interface
a target promises before the compiler has scanned its files. Partition imports
and the order of compilation can then change without changing any labels.

## Choosing a target

| Source layout | Rule |
| --- | --- |
| Primary interface, partitions and implementation units for one name | `cpp_module` |
| Executable with translation units that import named modules | `cpp_module_binary` |
| Ordinary sources or a public header tree | Prelude `cxx_library` |
| Executable that uses only textual interfaces | Prelude `cxx_binary` |
| Installed headers, archives or shared libraries | Prelude `prebuilt_cxx_library` |

`cpp_module` expects a primary interface matching `name`. Set `module`
when the names differ. Put a module local to an application in a separate
`cpp_module` with package visibility and list it in the executable's `deps`.

```python
load("@rules_cpp//:defs.bzl", "cpp_module", "cpp_module_binary")

cpp_module(
    name = "net",
    module = "example.net",
    srcs = ["net.cppm", "checksum.cppm", "checksum.cc"],
    deps = ["rules_cpp//:std"],
)

cpp_module_binary(
    name = "app",
    srcs = ["main.cc"],
    deps = [":net", "rules_cpp//:std"],
)
```

In separate packages, omit `srcs` to discover C++ units with the
[recognized extensions](../buck/rules_cpp/defs.bzl) under each package.
A nested BUCK file starts a new package. Use explicit lists for multiple
targets in a package. Give every unit a unique package-relative path.

## Module visibility and dependency forwarding

Suppose `app` depends on `net`, which imports `types`. Clang may need
`types.pcm` to read `net.pcm` even if `main.cc` only imports `net`.
The planner passes those files to Clang and checks the source imports
against the labels the project chose to expose.

* `visibility` controls which Buck2 packages can name a target.
* `deps` on `net` lets its units import `types`. An application that also
  writes `import types;` can declare the same dependency directly.
* `exported_deps` on `net` lets consumers import `types` directly and
  forwards its link requirements. Use it on each intermediate module
  that exposes `types` to its consumers.
* `export import types;` in the C++ interface of `net` makes declarations
  from `types` visible to code that writes only `import net;`.

Pair `export import types;` with `exported_deps = [":types"]` on `net`.
Then `app` can depend on `net` alone, including when
[linking shared libraries](linking.md#linking-re-exported-modules).
Keep implementation dependencies in `deps`. Re-exporting a partition with
`export import :checksum;` needs no extra target dependency.

Only module-aware rules forward importable names. Use a direct dependency
when a native library sits between two module targets. Choose one provider
for each module name across the entire program. A native library can bring
a second provider into the link without forwarding its module index. The
planner cannot detect that conflict, and the linker may resolve calls to
a different implementation from the one described by the imported BMI.

For `import std;` declare `"rules_cpp//:std"`. For `import std.compat;`
declare `"rules_cpp//:std.compat"`, which also exports the `std` target.
These libraries use the selected toolchain and configuration. A dependency
that imports `std` privately brings its required BMI and link inputs along.

## Imports and BMI generation

A binary module interface (BMI) lets the compiler load the declarations a module
exports. The [module planner](../buck/rules_cpp/graph.bzl) uses the P1689 `provides` and
`requires` entries from `clang-scan-deps` or GCC to choose compiler actions. The
extension does not determine whether a file produces a BMI.

| Declaration | Clang output |
| --- | --- |
| `export module M;` or `export module M:P;` | Object and BMI |
| `module M:P;` imported by another unit | Object and BMI |
| `module M:P;` with no importers | Object only, including for `.cppm` |
| `module M;` | Object only, with an implicit dependency on the primary interface |
| Ordinary source such as `main.cc` | Object only |

The [GCC backend](extensions.md#gcc-backend) writes a `.gcm` for every partition, including those with no importers.

An explicit import must resolve locally, through a dependency's published
names, including the declared standard library targets. The compiler also receives the
transitive BMI files needed to read those interfaces. The planner checks provider names,
missing primary interfaces, duplicate providers, missing imports, cycles, and
interfaces importing implementation partitions. Re-export interface partitions
from the primary interface, directly or through another interface partition.
The scanner's dependency edges do not distinguish `export import` from `import`.

In the [repository example](../README.md#try-the-repository-example),
`net.cppm` re-exports `:checksum`. The implementation in `checksum.cc`
imports `:checksum` to define its function. No unit imports
`:checksum.impl`, so Clang produces only an object for that partition. To read the
plan from the rules_cpp checkout, run the following command.

```sh
plan=$(./buck2 build '//example/net:net[plan]' --show-full-simple-output)
cat "$plan"
```

Read `reason` for each file. The [source checker](tools.md#module-validation)
can also follow `export import` through interface partitions.

## Inline tests

Enable `inline_tests = True` on a `cpp_module` and place each test beside
the private functions it exercises. In the [checksum implementation](../example/net/checksum.cc),
the test uses `update` directly. Adding another test to that translation
unit requires no additional import.

```cpp
#ifdef CPP_TEST
CPP_TEST_CASE("update accepts an empty buffer") {
  CPP_CHECK(update(0, "") == 0);
}
#endif
```

The [test macros](../buck/rules_cpp/test/test.h) register function pointers in a separate
ELF section for each module. The test executable links the module's objects
with a [runner](../buck/rules_cpp/test/main.cc) that visits just that section. Include at
least one case in an enabled module. The application link uses section garbage
collection to discard unused cases. Disabling tests leaves `CPP_TEST`
undefined and omits the runner.

In the starter, `debug` enables tests and `release` disables them.
The [project toolchain](workspace.md#use-an-existing-clang-toolchain)
chooses the constraint values that enable tests. Buck2 discovers the
`<name>-test` executable through the module's
`tests` attribute in enabled configurations. The test target receives
the module's `modifiers` because Buck2 configures the test executable
as a root. Command-line modifiers can override those settings. Pass
the same `-m` arguments to build and test the same variant.

The runner inherits the module's `labels`. For example, add
`labels = ["fast"]` to `cpp_module` and use `./buck2 test //math:math --include fast`
to select its tests. Buck2 filters the runner as a whole.

Use `target_compatible_with` on both module rules. All listed constraints
must match. The runner also requires the toolchain's inline test condition.

The runner uses Prelude's `cxx_test` attributes and links the subject's
objects directly. It shares the module's compatibility constraints,
resources, `flags`, link settings and upload policy. It runs from the
project root so tests in external Git cells also have a working directory.
Pass test settings separately from compilation settings.

```python
cpp_module(
    name = "math",
    inline_tests = True,
    test_kwargs = {
        "env": {"MATH_MODE": "strict"},
        "contacts": ["numerics"],
        "remote_execution": "disabled",
    },
)
```

The runner links the module's object files directly. A symbol supplied by
the shared library's `local_linker_flags` can therefore be missing from the
test executable. Set `test_kwargs = {"linker_flags": ["-lm"]}` if only the
test link needs that option. The runner appends test-specific `linker_flags`
and `post_linker_flags` to the module's own and exported lists in each
position. Use `binary_linker_flags` in `test_kwargs` for executable-only flags.

`test_kwargs` also accepts `args`, `network_access`,
`supports_test_execution_caching`, `test_rule_timeout_ms` and
`run_test_separately`. Prelude resolves execution profiles through
`toolchains//:remote_test_execution`. Timeout and scheduling metadata
depend on the test executor. The built-in runner executes every registered
case and ignores command-line arguments.

The [starter](../README.md#start-a-project) supports these commands.

```sh
./buck2 test //math:math
./buck2 test //math:math -m release -m tests
./buck2 run //math:math-test
```

Check for a positive pass count. Buck2 can exit successfully with
`NO TESTS RAN` if the target or the selected configuration disables tests.

## Header dependencies

For private quoted includes relative to a unit, `headers` declares input
files. By default the module rules discover headers under the package.
An explicit list replaces discovery. A declared header makes the file
available to the action. Use a native header target for search paths.

```python
cxx_library(
    name = "config",
    raw_headers = glob(["include/**/*.h"]),
    public_include_directories = ["include"],
    exported_preprocessor_flags = ["-DAPI_LEVEL=2"],
)

cpp_module(name = "codec", deps = [":config"])
```

The scanner and compiler read the same Prelude preprocessor arguments.
The macro and search path above apply to `codec`. Use `exported_deps`
if clients also include those headers. Put generated files in
`exported_headers = {"config.h": ":generate"}` with `header_namespace = ""`
to support `#include <config.h>`. For a generated directory, see the
[fmt example](dependencies.md#build-fmt-from-source).

Depfiles track the headers each action read. The module rules also track
the membership of private `headers` and reject reads of undeclared project
headers. Declare headers even when the local compiler can find them in
the checkout.

### Optional public headers

A failed `__has_include` probe leaves no header in the depfile. Adding
the missing file to a dependency's `raw_headers` or `exported_headers` can
therefore leave a previously compiled consumer unchanged until a clean
build. Publish a feature macro alongside the header. Its value becomes
part of both the scan command and the compile command.

```python
optional = glob(["include/optional.h"])

cxx_library(
    name = "config",
    raw_headers = ["include/base.h"] + optional,
    public_include_directories = ["include"],
    exported_preprocessor_flags = [
        "-DHAVE_OPTIONAL=" + ("1" if optional else "0"),
    ],
)
```

Use `#if HAVE_OPTIONAL` where the feature affects headers or imports.
For generated files, drive the header dependency and macro from the
same `select()` condition. `glob()` can only see files present when
Buck2 loads the package.

## Select generated units

Pass a single generated file or a group of source outputs in `srcs`,
for example `srcs = [":source[srcs]"]`. Buck2 resolves the list before
scanning. Use `sub_targets` on an archive or `outs` on a `genrule` to
[select those files](dependencies.md#choose-the-files-to-compile).

## Compile requirements

Use `preprocessor_flags = ["-DLOCAL=1"]` and `compiler_flags = ["-Wall"]`
for target-local settings. Place options required by textual consumers
on a native library. Select ABI, runtime and language options in the
[project configuration](configuration.md) so producers, standard library
modules and importers can all agree before compilation begins.

To reuse a group of options, declare a Prelude `cxx_flags` target and
reference it with `flags = [":warnings"]` on each participating target.
Both module rules accept `lang_compiler_flags` and `lang_preprocessor_flags`
with the `"cxx"` key. Scanning and compilation use the same C++ command
template. Use `resources` for runtime data that Prelude should materialize
with the executable.

## Experimental non-cascading builds

The pinned Clang 23.1.8 driver enables reduced BMIs by default for these
one-step compilations. Inspect the driver with
`clang++ -### -std=c++23 -x c++-module -c /dev/null -fmodule-output=out.pcm`
and look for `-fmodules-reduced-bmi` in the frontend invocation. Compare
with `-fno-modules-reduced-bmi` to check the override. Buck2's experimental
modifier changes dependency filtering independently of this driver choice.
Keep the default conservative mode for other compiler versions until their
serialized interface dependencies have been checked.

If `main.cc` imports `mid` and `mid` imports `leaf`, editing `leaf` can change
the object code of `mid` while leaving its BMI identical. By default a change
to either BMI invalidates `main.cc`. To try reusing its object in this case,
add the modifier to each build of the application, including the first.

```sh
./buck2 build //app:app -m experimental_non_cascading
```

[Clang's named module signatures](https://clang.llvm.org/docs/StandardCPlusPlusModules.html#experimental-non-cascading-changes)
include re-exported modules and modules contributing to the serialized
interface. The experiment keeps every direct import as an unconditional
input. Indirect BMIs still reach Clang through `-fmodule-file`, but Buck2
can filter them through the compilation depfile. Source files, headers and
object files at link time keep their usual dependencies. Changing the set
of import names or losing the cached depfile can still require compilation.

This optimization relies on Clang recording all observable interface
changes in the direct BMIs. Use the pinned Clang toolchain for the experiment.
Omit the modifier or pass `-m cascading` for conservative invalidation.
Before enabling the optimization on another compiler, set up the
[integration environment](development.md#run-the-test-suite) and run
`python3 tests/integration.py Project.test_deep_invalidation Project.test_non_cascading Project.test_incremental_matrix`.
These compare clean and incremental results in isolated projects and exercise
re-exports, inline definitions, templates, constraints and private partitions.
A lower action count alone cannot establish correctness.

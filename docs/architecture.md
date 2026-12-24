# Architecture and design principles

`rules_cppm` adds C++ named modules to Buck2's bundled Prelude. The project
chooses how to build each target. Dependencies describe what the target
uses. The compiler decides whether it can load an imported binary module
interface (BMI). For exact rule attributes, subtargets, and providers, see
the [Rule & Provider Reference](reference.md).

**Adding an unrelated dependency must preserve the compilation semantics
of existing targets.** This is the most useful test of a proposed change.
A build can succeed even when the compiler saw one version of an interface
and the linker selected an implementation built with different macros.

## Where a change belongs

Would a project still need this feature if it used no named modules?
If so, start with Prelude or the project's own configuration. For example,
the [cmk template](https://github.com/zhscn/clangup/blob/main/templates/buck2/common/math/BUCK)
uses its bundled mtest module for private cases in implementation
partitions. A separate GoogleTest program imports the public API. The
module planner sees ordinary configured compiler flags and dependencies.

Keep the decisions that depend on discovered imports in the rule cell.
An implementation partition illustrates the boundary. The project selects
the compiler, the scanner identifies importers and the module planner
decides which compiler outputs to request.

| Decision | Owner |
| --- | --- |
| Which files belong to a target | Project BUCK files supply `srcs` and private `headers` as lists, globs or generated targets |
| Which library version to use, which dependencies to expose, which features to enable | The consuming project's cells, BUCK files and configuration |
| How constraints select flags, runtimes and deployment defaults | The project's toolchain registration and configuration files |
| How to build and run unit and integration tests | Project constraints and Prelude `cxx_test` and `sh_test` |
| How to build ordinary C and C++, propagate header requirements, select archives and shared libraries, and link executables | Prelude, including its C++ providers and constructors |
| Which units provide modules, which imports are allowed and which BMIs each compiler action needs | [Module rules](../rules/) using compiler scans and declared dependencies |
| Whether a particular BMI is readable, and which declarations an import makes visible | The C++ compiler |
| How to check a translation unit | Module rules bind scanned imports to the Clang action. Prelude collects the diagnostics under `[check]`. |
| How to check coding style, run lint or explain rebuilds | External cmk tools that query the configured targets and their plans |
| How to expose externally built headers and libraries | Project-owned Prelude targets |

The cmk starter is one implementation of project policy. A workspace with its
own platforms can register module tools
alongside its existing Clang toolchain. It should be able to update the rule
cell while keeping its own configuration. A preset name, a preferred
sanitizer or a formatting policy therefore belongs in the project.

## Configure a producer independently of its consumers

Consider two executables that share a module.

```text
app     ──► math
sibling ──► math
        └─► logging (shared, exports -DLOGGING)
```

Adding `logging` can change how `sibling` compiles and which libraries it
loads. At the same configuration it must leave `math` and `app` alone.
Collecting flags across the final executable's entire dependency graph
would let `LOGGING` change a conditional import inside `math`. Even an
empty dependency could change the result if its presence influenced
which PIC variant the build selected.

Buck2 configures dependencies from the requested root. A library built
directly can receive different modifiers from the same library reached
through an application. To change the language standard, runtime or ABI
for a build, select the appropriate configured variant.
An importer cannot renegotiate the flags of an already configured producer.

A standard library BMI captures declarations selected by the runtime,
ABI macros and other compiler flags. Sharing one file across configurations
can give an importer a different type layout from its linked library.
Each module rule therefore takes a private dependency on the standard
module index in the target configuration. Analysis makes both names
available to the planner. Only the imports found by scanning attach BMI
artifacts to compiler commands. Importers in the same configuration share
the work, and target-local flags stay local. The toolchain selects the
runtime at link time.

Each `cxx_module` compiles its units with `-fPIC` once per configuration.
Static and shared links reuse the objects and BMIs. This trades the
option of a separate non-PIC module build for a single preprocessing
environment. PIC can change predefined macros and therefore the import
graph. Prelude still chooses the appropriate object variants for ordinary
libraries.

## Choose the library boundary

A named module owns a primary interface and its partitions. One Buck2
target owns the source list, compiler settings and native link requirements
of a library. When several modules belong in one archive or shared object,
list the primary names in `modules` on that target. The names are available
during analysis, before any generated source exists. Each name points to
one local index. P1689 assigns each provider to a unit and the planner
checks each primary interface against the declaration. The full names
`net:api` and `net.http:api` identify separate partitions.

The [network example](../tests/network/BUCK) gives Prelude one object
per source. Consumers that depend on both modules still have a single
native dependency. `ModuleObjectsInfo` lets a packaging rule inspect
the owned objects directly. Linking both these objects and the original
library risks duplicate definitions and bypasses Prelude's link choices.

Use separate targets when names need different audiences, compiler flags
or independent scan scheduling. All units of a combined library participate
in discovery. An object request can still skip compiling an unrelated
sibling BMI. A full archive needs every owned object.

## Follow each dependency to its consumer

Suppose `app` imports `net` and `net` imports `types`. Several different
questions arise along the same path.

| Question | What determines the answer |
| --- | --- |
| May a BUCK file name `types`? | Buck2 target visibility. |
| May `app` write `import types;`? | A direct dependency or a chain that forwards `types` through `exported_deps`. |
| Can `app` use names from `types` after only `import net;`? | The C++ declarations re-exported by `net`. |
| Does Clang need `types.pcm` to read `net.pcm`? | The serialized interface dependencies, which can include private partitions. |
| Can `main.o` call a function defined in `types`? | The symbol definitions available to the final link. |
| Can the loader find the selected shared objects? | The deployed files and each object's runtime search paths. |

A BMI can be a required compiler input even when its module is hidden
from source imports. Exposing every reachable BMI as an importable name
would let applications accidentally depend on private implementation
details. The [planner](../rules/modules.bzl) publishes names
separately from the [files needed to load them](../rules/artifacts.bzl).

A static link can mask a missing public link dependency. If `net`
re-exports `types` and the application calls a function defined there,
`main.o` may reference `types` directly. Pair `export import types;` with
`exported_deps` on `net`. A shared link with an out-of-line call
exercises this requirement. P1689 reports the import edge but cannot
distinguish a re-export. The project declares the public dependency.

The same distinction applies to headers. A public header can require an
include directory or a macro in every translation unit that reads it.
Publish those requirements on its Prelude header target. Translating
every CMake `PUBLIC` compile option into a transitive module setting
would also propagate choices such as warning policy to unrelated source
files. Keep local flags local and put shared ABI choices in the toolchain.

## Discover imports after declaring native outputs

Prelude needs object identities during analysis so that it can plan
archives and links. The imports of a generated source, or a source with
conditional imports, may only be known after running the scanner.

1. The [native adapter](../rules/native.bzl) gives Prelude the
   declared object artifacts. The selected toolchain and header providers
   supply the command used for both scanning and compilation.
2. Analysis combines declared module names, owning labels and configured
   BMI handles. It rejects conflicting providers, even for names no source
   imports. Only direct and explicitly forwarded names are candidates.
3. The [planner](../rules/modules.bzl) reads this target's P1689 scans,
   checks visibility and requests indices for the external names used
   by its units. It schedules units in import order. For an implementation partition with
   no importers, [Clang emits only an object](../rules/compile.bzl), even
   for a `.cppm` file. GCC also emits a compiled module interface (`.gcm`)
   for every partition. The `[plan]` report records `unused-partition` for
   the Clang case and `gcc-partition` for the GCC case.
4. Prelude uses the resulting objects for native links. In the cmk starter,
   the application and both tests reuse the same Debug module. The mtest
   runner links the whole module archive and reads only that module's
   registration section. It can isolate each case in a fresh process and
   enforce a per-case timeout. Both modes use the same executable and one
   Prelude test target. Editor commands carry their generated sources
   and imported BMIs so a cold index can work before the final link.

This division lets the module planner concentrate on information that
arrives after analysis. Reconstructing a parallel link graph would give
native and module consumers two ways to select an implementation. Repeatedly
flattening inherited flags at each intermediate target can also multiply
one header requirement across a diamond. Reuse Prelude providers and
Buck2 transitive sets, preserving intentional flag order and repetition.

### Demand for a module index

Suppose an executable declares dependencies on `net` and `storage`, and
its only source imports `net`. Building its object requests the scans for
the executable and the imports needed through `net`. If nothing else needs
`storage`, the object can be built before its module sources are generated.
A final link can still request both libraries. Buck2 also analyzes every
declared dependency, and a generated header required for preprocessing
remains a scan input.

The selection applies to the union of imports in one target. Scanning all
its units lets the planner detect duplicate local providers and find every
importer of an implementation partition. A single-file request can therefore
observe an import in a sibling source. An explicit query for the full public
index requests forwarded names too.

Buck2 resolves every `dynattrs.dynamic_value()` before invoking a callback.
The first callback receives a plain map of handles. It passes only the
selected handles to a nested dynamic action. Each forwarded name points
to the original producer, so requesting that name can bypass the forwarding
target's own scan.

A nested action can bind declared outputs, but its returned providers belong
to that invocation. For targets with module dependencies, a private
`bindings.json` records each unit's emitted name and its BMI input names
and short paths. A reader of the index or editor commands maps those paths
back to declared Buck2 artifacts within each configured owner. This preserves
hidden partition inputs and compiler dependency tracking. Leaf modules
return their providers directly. The extra metadata read trades some work
along an active dependency chain for fewer scans on unused branches.

### Object metadata at the Prelude boundary

The adapter passes declared artifacts to Prelude as `extra_link_input`.
This lets the same PIC object participate in static and shared links.
Prelude derives stripped objects, bitcode metadata and debug side files
from its own `CxxCompileOutput` records before adding those artifacts.
Constructing records for the module rule's `[objects]` subtarget only
affects that subtarget.

The adapter also supplies single-DWARF objects through Prelude's external
debug inputs and joins module coverage notes with `GcnoFilesInfo`. The
project chooses compiler flags and tools. See the [debug and coverage guide](https://github.com/zhscn/clangup/blob/main/docs/buck2/instrumentation.md)
for the toolchain contract.

When extending this boundary, preserve one producer for each derived
artifact across link styles. For example, stripping the same PIC object
in both the static and static PIC paths would declare the same output
twice. Object format also matters. A ThinLTO object can contain LLVM
bitcode even when its filename ends in `.o`. Apply ELF-specific tools
only to native objects or the final linked image.

## Keep external builds at an explicit boundary

The consuming workspace pins one provider for each imported module name.
Two aliases for the same cell can share a target. Two independent cells
at the same Git revision still produce distinct targets. Resolve version
conflicts at the workspace boundary.

For a dependency with a manageable source list, use Prelude to fetch,
patch and build it. If a project builds a dependency separately, publish
its installed headers and libraries with `prebuilt_cxx_library`. Buck2
can select among SDK variants, but the project must verify their compiler
settings. A successful BMI load alone cannot establish that a separately
built archive uses the same layout or ABI.

Prefer module interface sources
for cross-project consumption. Compile them under the consuming
configuration and give each object a single owner.

The project chooses a local LLVM installation or a directory
artifact. Prelude supplies the C++
compiler and linker. Module scans use the scanner from `ModuleTools`. The optional
cmk CLI locates clang-format and clang-tidy under the same installation
root. When Buck2 supplies LLVM, the directory artifact is an input to each
action that uses it. Host headers and runtimes still affect compatibility.

## How to evaluate a change

For a Buck2 version change, follow the [Prelude upgrade guide](upgrading-buck2.md).

Start with a small graph that would give the wrong result if the proposed
boundary were wrong. Run it with the
[cmk template integration suite](https://github.com/zhscn/clangup/blob/main/docs/buck2/development.md#run-the-test-suite)
and check both program behavior and the actions Buck2 executed.

| Change | Evidence to collect | Regression example |
| --- | --- | --- |
| Flags or PIC selection | Add a shared sibling, compare the original compile command and check which units rebuilt. | `Project.test_pic_unrelated_shared_dep` |
| Header propagation | Send one requirement through a diamond and count its occurrences at the consumer. | `Project.test_prelude_header_diamond` |
| Module forwarding | Call an out-of-line function through a re-export with static and shared links. | `Project.test_reexported_module_link` |
| Incremental compilation | Compare clean and incremental behavior after changing an indirect interface. | `Project.test_deep_invalidation` |
| Editor support | Replay compiler commands on a cold mixed graph before linking. | `Project.test_prelude_compdb` |

Fewer actions are useful only when the resulting program remains correct.
Keep non-cascading invalidation
opt-in while its correctness depends on compiler-specific signatures.
For an input that a depfile cannot observe, such as a previously absent
optional header, give Buck2 an
explicit input that changes when the feature becomes available.

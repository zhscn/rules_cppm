# Linking and deployment

The module rules declare object files before the compiler reports the import
graph. Prelude can therefore plan the same archive and link strategies
as it does for ordinary C++ targets. Buck2 builds the BMIs and objects
when those links need them.

## Static libraries

Run these commands in the [starter](../README.md#start-a-project).

```sh
./buck2 build '//math:math[static]' --show-output
./buck2 build '//math:math[static-pic]' --show-output
```

An archive contains the target's own objects. Depend on the target label
to retain its link dependencies and module information. Use a file
subtarget when a tool specifically expects the archive.

## Cache local archives and executable links

Buck2 can reuse a previous build after a source change is reverted. The
module scan and compile actions inherit Buck2's default upload policy.
Prelude separately controls uploads for static archives and executable
links. Both uploads are off by default. To opt in, set the attributes on
the targets that produce those outputs.

```python
load("@rules_cpp//:defs.bzl", "cpp_module", "cpp_module_binary")

cpp_module(
    name = "math",
    srcs = ["math.cppm"],
    archive_allow_cache_upload = True,
)

cpp_module_binary(
    name = "app",
    srcs = ["main.cc"],
    deps = [":math"],
    allow_cache_upload = True,
)
```

Each switch applies only to that target. For example, enabling archive
uploads for `math` leaves the archive policy of `rules_cpp//:std` unchanged.
The workspace also needs an [execution platform with cache
uploads enabled](workspace.md#cache-local-builds).

## Link strategies and modules

The executable's `link_style` selects `static`, `static_pic` or `shared`.
The project default is `static`. Set `preferred_linkage` on a library
to require a particular form, or leave it at the Prelude default to let
the consumer choose. For example, in `app/BUCK` of the starter use

```python
load("@rules_cpp//:defs.bzl", "cpp_module_binary")

cpp_module_binary(
    name = "app",
    deps = ["//math:math"],
    link_style = "shared",
)
```

Use `executable_name` to change the binary filename while retaining the
target label. Prelude handles `link_execution_preference` on both rules.
The binary also accepts `link_preference` and `prefer_stripped_objects`.
The library accepts `supports_stripping`. Both rules pass
`separate_debug_info` and `extra_dwp_flags` to Prelude. The selected
toolchain and link mode determine which debug outputs are available.

PIC can affect preprocessing, so a second scan with different PIC
flags can discover a different interface. Each `cpp_module` compiles
its units with `-fPIC` once per configuration. Static and shared links
reuse those objects and the same BMI. Prelude decides which variants
of ordinary C and C++ dependencies each link needs. Switching the link
strategy on a sibling executable leaves the module's compile flags alone.

Use `linker_flags` for a target's own link and `exported_linker_flags`
for consumer requirements. Prefer a dependency on a library target when
one exists. The [zlib example](../example/vendor/BUCK) publishes `-lz`
for a library on the system search path.

## Linking re-exported modules

Suppose `types` exports `lookup()` and `net.cppm` contains
`export import types;`. After `import net;`, `main.cc` can call `lookup()`.
The compiled call references a symbol in `types` directly. A static link
can resolve it through the private dependencies of `net`. With shared libraries, Prelude
can leave a private dependency off the application's link line, resulting
in an undefined symbol.

Pair the [C++ re-export](modules.md#module-visibility-and-dependency-forwarding)
with `exported_deps` on the target that re-exports the module. Use the
same declaration for static and shared links.

```python
load("@rules_cpp//:defs.bzl", "cpp_module", "cpp_module_binary")

cpp_module(name = "types", srcs = ["types.cppm", "lookup.cc"])
cpp_module(name = "net", srcs = ["net.cppm"], exported_deps = [":types"])
cpp_module_binary(
    name = "app",
    srcs = ["main.cc"],
    deps = [":net"],
    link_style = "shared",
)
```

Use `deps` when only the implementation of `net` calls `lookup()`.
If the application independently imports `types`, it can declare its
own direct dependency. Check the link with a call to an out-of-line
function. A test using only constants can succeed without referencing
any library symbol.

## Linux shared libraries

Build `//math:math[shared]` to inspect the library. Use `./buck2 run //app:app`
to launch with the runtime files selected by Prelude. The starter sets
`runtime_dependency_handling = "symlink"` in `default_toolchains` so
the application and inline test runners can locate their shared libraries.
The `cpp_module_binary` attribute takes precedence over the setting on
`module_toolchain`. Omit the module toolchain setting, or pass `None` in
`default_toolchains`, to use the Prelude C++ toolchain's policy.

For deployment, inspect
`readelf -d` on the executable and each shared library. Preserve the
needed names, search paths and actual libraries behind symlinks.
An executable's RUNPATH only covers its direct dependencies. When a
shared module loads a sibling library from Prelude's symlink tree, give
the module its own `linker_flags = ["-Wl,-rpath,$ORIGIN"]`. This assumes
the two shared libraries will also be installed together.

Linking one static archive into multiple dynamic libraries can create
separate copies of global state. Choose a single shared owner when
those libraries must observe one process-wide instance.

## Binary compatibility

A module can load successfully even when its objects disagree with the
application about a type's layout. Keep the standard library, ABI macros
and layout options consistent across code that exchanges C++ types.
Use the [project toolchain](configuration.md#toolchain-arguments-and-features)
for shared settings. Publish any extra macros required by a textual
interface on the header library.

Clang diagnoses incompatible BMIs as it reads them. For a dependency
used only at link time, check its actual build settings and exercise
calls across the library boundary. Supply a real PIC archive in `static_pic_lib`
if a prebuilt library can enter a shared link. The optional
[CMake audit](recipes.md#audit-compiler-and-linker-options) can detect
many mismatches in a configured external build.

## GNU BFD and indirect shared libraries

With `app → net → base → native` and shared linkage, BFD may need to
locate `libnative.so` while linking the executable, before the runtime
symlink tree is available. If BFD reports a missing indirect library,
list `:native` in the `exported_deps` of `base` when it belongs on the
consumer's link line. Use `exported_deps` on `net` for the re-export of
`base`. This also forwards public usage requirements. To keep a private
leaf internal, consider linking it statically into its owning library.

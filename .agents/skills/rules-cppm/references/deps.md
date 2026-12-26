# Dependencies and linking

## Who can use a dependency

When diagnosing a build, distinguish declared dependencies from scanned imports.
Rules with demand-driven planning analyze all declared dependencies and scan
all units in the requested target. They resolve external module indices only
for imports used by those units. Check `[plan]` and `buck2 log what-ran` after
a single-object build. A full link or a query of the complete public index can
request additional dependencies.

Work back from a real consumer. Suppose `app` imports `net` and `net` uses `codec`.

- If only `net` uses `codec`, put it in the `deps` of `net`. The compiler may still need
  to load the BMI of `codec` indirectly.
- If `app` writes `import codec;` independently, usually add a direct dependency to `app`.
- For a cross-target re-export, write `export import codec;` in the interface of `net` and
  set `exported_deps = [":codec"]` on its BUCK target. Then `app` can depend on and import
  only `net`. A C++ re-export alone can make declarations visible while leaving symbols
  from `codec` unresolved in a shared link. Test both static and shared links with an
  application that calls an out-of-line function defined in `codec`.
- `visibility` controls who may reference a target. A `cxx_module` publishes
  all its declared primary names. Partitions remain internal, so `export import :part;` needs no extra BUCK
  dependency.
- Put private relative-path headers in `headers` and local macros in
  `preprocessor_flags = ["-DLOCAL=1"]`. Use `raw_headers`, `public_include_directories`,
  `exported_headers`, and `exported_preprocessor_flags` on a `cxx_library` to publish a
  header interface. Forward those requirements through intermediate targets with
  `exported_deps`.
- Use `linker_flags` for the target's own link and `exported_linker_flags` for consumers.
  A static library's private dependencies can still participate in the final link.

## Optional public headers

When `__has_include` first probes a missing file, the depfile has no entry for that path.
Adding the file to a dependency's `raw_headers` or `exported_headers` alone can leave
incremental builds using stale objects. Have the header provider declare the file and a
feature macro under the same condition.

```python
optional = glob(["include/optional.h"])
cxx_library(
    name = "config",
    raw_headers = ["include/base.h"] + optional,
    public_include_directories = ["include"],
    exported_preprocessor_flags = ["-DHAVE_OPTIONAL=" + ("1" if optional else "0")],
)
```

Guard includes and imports with `#if HAVE_OPTIONAL` in the consumer. For generated
headers, select the generator and macro value with the same `select()` condition. Add,
edit, and remove the file in sequence. Rebuild incrementally in the same configuration
after each step and compare the imports in `[plan]` with program behavior.

## Consume a module library from another repository

Prefer the library's public targets shipped with its sources. Map the library to a local or Git cell in the consuming project.
For a Git cell, merge these settings into
the consumer's root `.buckconfig`, preserving existing cells and the bundled Prelude.
Replace the example URL and revision with the repository and full Git commit ID.

```ini
[cells]
calc = vendor/calc

[external_cells]
calc = git

[external_cell_calc]
git_origin = https://example.org/team/calc.git
commit_hash = <full-commit-id>
```

Refer to the library's `//math:math` as `deps = ["calc//math:math"]` and keep
`import math;` in C++. Run `./buck2 targets calc//math:` and build the
actual consumer. A Tine starter library exposes only the module there.
Run `./buck2 test //math:math` in the library's own checkout.
To build an external cell directly, add
`target:calc//...->prelude//platforms:default` to the
`[parser] target_platform_detector_spec` list or pass the project platform with
`--target-platforms`. For local edits, keep only the `[cells]` path mapping for that cell
and put a worktree there.

- The root project selects versions for all transitive dependencies. If A and B both
  import fmt, point both sets of `deps` at `fmt//:fmt`. If they use different cell names,
  add `formatting = fmt` under the root project's `[cell_aliases]` and keep the package
  path and target name identical.
- For `duplicate provider of fmt`, trace the actual labels on both paths. Independent
  cells at the same commit still produce two targets. Inspect configured dependencies with
  `./buck2 cquery 'filter("^fmt//", deps(//app:app))' -m release` and compare
  `-fmodule-file=fmt=...` for both importers in
  [Prelude's recursive compilation database](tools.md#bxl-and-editors).
- Choose one provider per module name across the program. An ordinary `cxx_library` can
  bring in link dependencies without forwarding the module index. If runtime behavior
  disagrees with the imported interface, inspect the full graph with `cquery` and check
  final link order.
- To ship a traditional library, group `[static]`, `[shared]`, and public headers with
  `filegroup(copy = True)`. Use `archive_contents = "normal"` and `-m release -m no_lto`
  for a standalone static archive. Check SONAME and RUNPATH for each shared object.
  Resolve nested symlinks and verify linking and execution outside the workspace. Prefer
  distributing interface sources for named modules across projects. See the
  delivery example (Tine `docs/buck2/linking.md`).
- Module objects enter archives through `extra_link_input`. Even `[static][stripped]` can
  retain debug information. Prefer stripping the final linked ELF file when necessary.
- Static and shared links can reuse module BMIs in one configuration. Two shared libraries
  linking the same static archive can each keep their own global state. For process-wide
  state, set `preferred_linkage = "shared"` on the common library and link both consumers
  to that shared object.

## Add BUCK targets for upstream libraries

If upstream has no usable BUCK target, define the library in `vendor/<library>/BUCK` and
refer to it as `//vendor/<library>:<target>`. If other projects already depend on
`api//:api`, set `api = vendor/api` in the root project's `[cells]` so everyone uses one
label. Register a platform for `api` in `target_platform_detector_spec` to build or
inspect it directly.

| Input | Prelude rule | Source selection |
| --- | --- | --- |
| Remote archive | `http_archive` | Pin `urls`, `sha256`, and optional `strip_prefix`. Group files in a `sub_targets` dictionary. |
| Local archive | `extract_archive` | Set `src = "lib.tar.gz"` and use the same grouping. Track the file in version control or verify its origin separately. |
| Git repository | `git_fetch` | Set `repo` and the full `rev`. Expose files and directories with a path list such as `sub_targets = ["src/api.cppm", "include"]`. |
| Directory requiring patches | `genrule` | Patch a copy under `$OUT` and declare the resulting groups in an `outs` dictionary. |

For example, `git_fetch(name = "source", ...)` can supply
`srcs = [":source[src/api.cppm]"]` to `cxx_module`. Expose headers with
`prebuilt_cxx_library(name = "headers", header_only = True, header_dirs = [":source[include]"])`
and add `deps = [":headers"]` to the module. Pass `":source"` to a build script for the
entire tree. `glob()` runs when Buck2 loads the BUCK file, so it sees existing package
files only. Action outputs arrive later.

For fmt 12.2.1, declare the two translation units and public header directory in
`vendor/fmt/BUCK`. Set `deps = ["//vendor/fmt:fmt"]` on the application and write
`#include <fmt/format.h>` in C++.

```python
http_archive(
    name = "source",
    urls = ["https://codeload.github.com/fmtlib/fmt/tar.gz/refs/tags/12.2.1"],
    sha256 = "449374d74f31b67796dece454d59b93e6f1538efcce0e9ac78000c98142c139e",
    strip_prefix = "fmt-12.2.1",
    sub_targets = {
        "srcs": ["src/format.cc", "src/os.cc"],
        "headers": ["include"],
    },
)

prebuilt_cxx_library(
    name = "headers",
    header_only = True,
    header_dirs = [":source[headers]"],
)

cxx_library(
    name = "fmt",
    srcs = [":source[srcs]"],
    exported_deps = [":headers"],
    visibility = ["PUBLIC"],
)
```

To apply a patch, rename the `http_archive` above to `upstream` and move file grouping to
the following `genrule`. Keep `cxx_library` unchanged. Commit `fix.patch` beside the BUCK
file with paths relative to the tree after removing `strip_prefix`.

```python
genrule(
    name = "source",
    srcs = ["fix.patch"],
    cmd = """
        cp -R "$(location :upstream)/." "$OUT/" &&
        patch --batch --forward -s -d "$OUT" -p1 < "$SRCDIR/fix.patch"
    """,
    outs = {
        "srcs": ["src/format.cc", "src/os.cc"],
        "headers": ["include"],
    },
)
```

Inspect the source tree with `./buck2 build //vendor/fmt:source --show-output`. Keep the
target and configuration fixed, edit the patch, and rebuild the application. Use
`./buck2 log what-ran --skip-cache-hits` to verify that the patch and affected
compilations ran again while download and extraction stayed cached.

## Prebuilt SDKs and system libraries

For a dependency with its own build process, prepare an SDK matching the target
configuration. Keep headers and libraries in the same package, as in this
`vendor/codec/BUCK` example.

```python
prebuilt_cxx_library(
    name = "codec",
    preferred_linkage = "static",
    static_lib = "lib/libcodec.a",
    header_dirs = ["include"],
    visibility = ["PUBLIC"],
)
```

- Use `select()` for multiple variants. Check architecture, standard library, and ABI
  macros. For static archives used in shared links, provide a PIC build in
  `static_pic_lib`.
- For an SDK produced by `genrule`, declare the header directory and library files
  separately in `outs` and reference their subtargets.
- If the SDK ships module interface sources, compile them with `cxx_module` in the
  consumer configuration. Check the library for duplicate interface objects.
- For system libraries, use a target such as
  `cxx_library(name = "zlib", exported_linker_flags = ["-lz"])`.

## Linking

Executables select `static`, `static_pic`, or `shared` with `link_style`. Libraries
restrict the choices with `preferred_linkage`. Inspect outputs through `[static]`,
`[static-pic]`, and `[shared]`. Module libraries compile with PIC per configuration.
Prelude selects object variants for ordinary libraries.

Both compiler templates set `runtime_dependency_handling = "symlink"` on the Prelude C++
toolchain for `cxx_binary`, `cxx_module_binary`, and `cxx_test`. Override it per target or
pass `None` at toolchain registration to inherit the base setting.

Inspect each file's dependencies and runtime paths with `readelf -d`. An executable's
RUNPATH covers direct dependencies only. If a shared library loads siblings from its own
directory, set `linker_flags = ["-Wl,-rpath,$ORIGIN"]` on that library.

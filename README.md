# rules_cppm

Buck2 rules for C++ named modules on Linux with Clang or GCC. The compiler
reports imports in P1689 format. Buck2 schedules BMI and object compilation
in dependency order. The rules pass the objects to Prelude for archiving
and linking alongside ordinary C++ dependencies.

## Use an existing Buck2 workspace

Copy [rules/](rules/) into your project as `buck/rules_cppm/`. Register
`rules_cppm = buck/rules_cppm` under `[cells]` in `.buckconfig` and include
the cell in your platform detector. See the [test workspace](.buckconfig)
for a complete configuration.

Keep the project's Prelude C++ toolchain and register `toolchains//:modules`
with the same compiler installation. The rules also use
`toolchains//:python_bootstrap` for depfiles and standard library discovery.
See the [minimal toolchains](tests/toolchains/BUCK).

```python
load("@rules_cppm//:toolchain.bzl", "module_toolchain")

module_toolchain(name = "modules", prefix = "/opt/llvm", visibility = ["PUBLIC"])
```

Declare one named module per library. Include its partitions and implementation
units in `srcs`, and list private textual headers in `headers`. Use
`exported_deps` for dependencies whose modules consumers can import directly.
For `import std;` or `import std.compat;`, add `rules_cppm//:std` or
`rules_cppm//:std.compat` to the importing target's dependencies.

```python
load("@rules_cppm//:defs.bzl", "cpp_module", "cpp_module_binary")

cpp_module(name = "math", srcs = ["math.cppm", "square.cc"])
cpp_module_binary(name = "app", srcs = ["main.cc"], deps = [":math"])
```

Use Prelude's `cxx_library`, `cxx_binary` and `cxx_test` for ordinary C++.
The [architecture guide](docs/architecture.md) explains the boundaries
between the module graph and Prelude's native link graph.

## Start a project

[cmk](https://github.com/zhscn/clangup) provides the project template,
compiler presets, inline tests and developer tools. With a cmk build that
supports rules_cppm, run `cmk new demo --buck2=v0.4.0` or add `--gcc` for
GCC 16. The resulting workspace builds independently using its own Buck2
launcher, configuration and local copy of the rules.

## Check the rules

The [test consumer](tests/BUCK) uses a native library, an interface partition,
an implementation partition and the standard library module. Run from
this checkout with DotSlash, Python 3.11+ and a matching compiler and
standard library module installation. Replace `/opt/llvm` with your prefix.

```sh
python3 -m unittest discover -s tests
./tests/buck2 run //tests:consumer -c smoke.prefix=/opt/llvm
./tests/buck2 run //tests:consumer -c smoke.compiler=gcc
```

The launcher under `tests/` pins the bundled Prelude used for verification.
Compiler compatibility probes live under [tests/compat/](tests/compat/).

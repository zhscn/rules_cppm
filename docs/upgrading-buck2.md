# Upgrading Buck2 and its bundled Prelude

Upgrade the Buck2 executable and the Prelude shipped with it together. Buck2
can still load a rule after a change to a default argument, a flag order or
a provider field has changed the resulting build. Check the commands, outputs
and incremental behavior alongside the API signatures.

## Establish the versions under test

The repository's [DotSlash launcher](../tests/buck2) pins the Linux x86-64
test binary. The [workspace configuration](../.buckconfig) selects its
bundled Prelude. A consumer supplies both pieces independently of the
`rules_cppm` release. In particular, the Tine starter has its own
launcher (Tine `starter/common/buck2`)
for several platforms.

1. Run `./tests/buck2 --version` before changing the pin. Record the Git
   revision printed by the executable. Save the result of the local checks
   below with the current compiler, toolchain and project configuration.
2. In a disposable checkout, update the launcher URL, archive format,
   download size and SHA-256 using the candidate release's artifact metadata.
   Check the executable bit. Run the launcher and record its reported revision.
   The release date in a URL may differ from the source revision's date.
3. Compare those revisions in an upstream checkout containing both commits.
   Check the paths actually loaded by the rule cell. Run these commands from
   the rules repository with `OLD` and `NEW` set to the two Git revisions.

```sh
upstream="$HOME/project/buck2"
git -C "$upstream" diff --stat "$OLD" "$NEW" -- prelude app/buck2_dynamic_actions app/buck2_bxl
git -C "$upstream" diff "$OLD" "$NEW" -- prelude/cxx prelude/linking prelude/prelude_rule.bzl
rg -n '@prelude//|dynamic_output_new|dynattrs\.' rules
```

For a Prelude-only comparison, copy the workspace outside any enclosing
Buck2 project. Verify `./tests/buck2 root --kind project` in the copy.
A nested directory can use the outer project's `.buckconfig.local` and
resolve a different compiler or Prelude. In the separate workspace,
run `git -C "$upstream" archive "$NEW" prelude | tar xf -` and remove only
the `prelude = bundled` entry under `[external_cells]` in that copy. Keep
`prelude = prelude` under `[cells]`. Run the direct Buck2 commands below.
The [demand test](../tests/demand.py) creates its own workspace with the
bundled Prelude and expects the original configuration. A mixed executable
and Prelude can expose an API dependency on a new engine. Confirm results
with the candidate's bundled pair before changing the rules.

## Review the integration points

Trace an ordinary `cxx_library` and `cxx_binary` through `prelude/cxx/cxx.bzl`
first. Compare the values passed by their constructors, including arguments
that have defaults. Upstream file names below are relative to `prelude/`.

| Local code | Upstream code to compare | Behavior to preserve |
| --- | --- | --- |
| [defs.bzl](../rules/defs.bzl), [native.bzl](../rules/native.bzl) | `prelude_rule.bzl`, `cxx/attrs.bzl`, `cxx/cxx.bzl`, `cxx/cxx_types.bzl` | `make_rule` still accepts the overrides. New inherited attrs do not collide with module attrs. Toolchain deps, execution groups, compatibility constraints and cache settings reach the intended actions. |
| [compile.bzl](../rules/compile.bzl) | `cxx/compile.bzl`, `compile_types.bzl` in the same directory, `cxx/cxx_flags.bzl`, `cxx/preprocessor.bzl` | `create_compile_cmds` supplies a C++ driver and argsfile even for an all-`.cppm` library. Scanner and compiler agree on header search order, macros, language mode, runtime and PIC. The language model file produces no object. |
| [depfile.py](../rules/depfile.py), [toolchain.bzl](../rules/toolchain.bzl) | `cxx/headers.bzl`, `cxx/tools/BUCK`, `cxx/tools/makefile_to_dep_file.py`, `python_bootstrap/toolchain.bzl` | The source listing contains the depfile processor and its imports. Header tags, `rewrite_dep_file` and Buck2's action metadata still agree on paths, including symlinks. An undeclared project include fails. |
| [stdlib.bzl](../rules/stdlib.bzl) | `cxx/cxx_toolchain_types.bzl`, `decls/toolchains_common.bzl` | Standard BMIs follow the target configuration and compiler flags. A target with no standard imports leaves the standard module sources untouched. |
| [modules.bzl](../rules/modules.bzl), [providers.bzl](../rules/providers.bzl) | Engine sources under `app/buck2_dynamic_actions`, `app/buck2_action_impl` and `app/buck2_bxl` | A candidate handle can pass through the outer callback unevaluated. Only selected indices use `dynattrs.dynamic_value()`. Nested outputs, a full public index and local editor commands remain independently usable. |
| [native.bzl](../rules/native.bzl), [outputs.bzl](../rules/outputs.bzl) | `cxx/cxx_library.bzl`, `cxx/cxx_executable.bzl`, `cxx/comp_db.bzl`, `cxx/diagnostics.bzl`, `linking/link_info.bzl` | Native link order, archive contents, runtime files, compilation databases, per-file checks, coverage notes and debug objects survive the handoff. |

### Follow one object through Prelude

Search for `extra_link_input` in the library and executable constructors.
Identify which operations run before the extra objects join the link.
[The adapter](architecture.md#object-metadata-at-the-prelude-boundary)
currently supplies additional subtargets, debug inputs and coverage metadata.
If Prelude starts collecting any of these itself, check for duplicate
providers, duplicate output declarations and repeated archive members before
removing local handling. An object path alone carries no bitcode format or
source command. Check a ThinLTO link and a stripped build separately.

Keep one set of PIC module objects per configured library. Adding a shared
consumer must leave an existing producer's flags unchanged. For a library
with several names, check both names and same-suffix partitions. The local
objects belong to one library even when two dependency paths reach it.

## Reproduce the repository checks

Use a Linux x86-64 host with DotSlash, Python 3.11+, `ar`, a matching
Clang, clang-scan-deps and libc++ installation, and GCC with libstdc++
module sources. Set `LLVM_PREFIX` to the Clang installation. The test
toolchain defaults to `/usr` for GCC. If a local `smoke.prefix` points to LLVM,
pass `-c smoke.prefix=/usr` on the GCC command line. Keep compiler settings identical
between the baseline and candidate.

```sh
python3 -m unittest discover -s tests
./tests/buck2 run //tests:consumer -c smoke.prefix="$LLVM_PREFIX"
./tests/buck2 run //tests:consumer -c smoke.compiler=gcc
./tests/buck2 build -c smoke.prefix="$LLVM_PREFIX" \
  '//tests:native[check]' '//tests:math[check][square.cc]' \
  '//tests/network:network[check]' '//tests:consumer[check]'
python3 tests/demand.py -c smoke.prefix="$LLVM_PREFIX"
python3 tests/demand.py -c smoke.compiler=gcc
```

The demand test exercises a failing generator behind an unused import,
changes to imports, direct and forwarded names, BXL queries and shared
dependencies. It also runs static, static PIC and shared consumers of the
[network library](../tests/network/BUCK) and reads both archives and the
compilation database. A successful link alone can hide a duplicate archive
member or a missing editor entry.

For a small manual comparison, use a fresh checkout or a new isolation
directory for the first build. Inspect the log immediately after each
command, using the same isolation directory throughout.

```sh
./tests/buck2 --isolation-dir upgrade run //tests/network:client -c smoke.prefix="$LLVM_PREFIX"
./tests/buck2 --isolation-dir upgrade log what-ran
./tests/buck2 --isolation-dir upgrade run //tests/network:client -c smoke.prefix="$LLVM_PREFIX"
./tests/buck2 --isolation-dir upgrade log what-ran
./tests/buck2 --isolation-dir upgrade kill
```

The first build should link one library containing the owned objects.
An unchanged repeat should need no new scan or compile. Edit the body in
`tests/network/net.cc` in the disposable checkout and rebuild. Inspect
`cpp_scan`, `cpp_compile`, archive and link actions separately. The edit
should leave the two interface BMIs and consumer object reusable. A cache hit
can hide an action execution, so compare command inputs and configured labels
when results differ.

## Check the consuming workspace

The [compatibility workflow](../.github/workflows/compat.yml) runs both
compiler families on Fedora. When updating the rule snapshot in Tine,
compare the complete `rules/` Git tree at the release tag with the
`starter/common/buck/rules_cppm/` tree. Tine checks that identity in CI.

Run the [Tine integration suite](https://github.com/zhscn/tine/blob/main/docs/buck2/development.md)
with the same candidate executable. Start at the rules checkout with
a sibling checkout of Tine. Build a temporary CLI containing the working
tree's module rules. The example uses the committed Tine starter.

```sh
tmp="$(mktemp -d)"
git -C ../tine archive HEAD | tar -x -C "$tmp"
mv "$tmp/starter/common/buck/rules_cppm" "$tmp/original-rules"
cp -R rules "$tmp/starter/common/buck/rules_cppm"
go -C "$tmp" build -o "$tmp/tine" .
export PATH="$tmp:$PATH"
export BUCK2="$PWD/tests/buck2"
export LLVM_PREFIX
cd "$tmp/tests/integration"
python3 ci.py
RULES_CPPM_GCC=1 python3 integration.py -k test_gcc
```

For a focused rerun, use `python3 integration.py -k test_module_link_modes`
or replace the filter with a test name from `cases/`. Check the
template's own launcher separately if it still pins another release.
Use a project with the candidate cell and a current tine to check
`tine modules check`, `tine compdb`, `tine compdb --source-only`, `tine prepare`
and Clang's `tine check --syntax --deps`. Verify that a source-only query
does not trigger a scan and that the full database contains one command
per configured source. Check platform-specific toolchains on the platforms
whose launcher entries will change.

When investigating a failure, keep the compiler fixed and compare a plain
Prelude target with a module consumer using the same link style. For a
shared link, inspect the loader search paths of each shared object as well
as the executable. For a missed rebuild, compare the scanner's imports,
the `[plan]` input map and the depfile. For an editor-only failure, check
the [provider contract](reference.md#5-providers-and-bxl-interfaces) and
the consuming BXL script against the candidate.

Keep the launcher and any required rule changes together. If an API
change requires a new minimum Buck2 version, document the compatible
pair for consumers and coordinate the template pin before recommending
the new rule release.

"""Exercise dynamic module selection with the repository's pinned Buck2."""

import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def verify(work, flags):
    def buck(*args, error=None):
        result = subprocess.run(
            [ROOT / "tests/buck2", args[0], *flags, *args[1:]],
            cwd=work,
            check=False,
            capture_output=True,
            text=True,
        )
        log = result.stdout + result.stderr
        if error is None:
            if result.returncode:
                raise RuntimeError(log)
        elif result.returncode == 0 or error not in log:
            raise AssertionError(f"expected {error!r} in {log}")
        return result.stdout.strip()

    def write(path, source):
        (work / path).write_text(source + "\n")

    shutil.copy(ROOT / ".buckconfig", work)
    shutil.copytree(ROOT / "rules", work / "rules")
    shutil.copytree(ROOT / "tests/toolchains", work / "tests/toolchains")
    write(
        "BUCK",
        """
load("@rules_cppm//:defs.bzl", "cxx_module", "cxx_module_binary")
genrule(name="src", srcs=["b.in"], out="b.cppm",
        cmd='grep -q "export module" "$SRCS" || { echo B_GENERATOR_FAILED >&2; exit 1; }; cp "$SRCS" "$OUT"')
cxx_module(name="a", srcs=["a.cppm"])
cxx_module(name="other_a", module="a", srcs=["a.cppm"])
cxx_module(name="b", srcs=[":src"])
cxx_module(name="facade", srcs=["facade.cppm"], exported_deps=[":a", ":b"])
cxx_module(name="private", module="hidden_api", srcs=["private.cppm"], deps=[":b"])
cxx_module_binary(name="app", srcs=["main.cc"], deps=[":facade"])
cxx_module_binary(name="hidden", srcs=["main.cc"], deps=[":private"])
cxx_module_binary(name="duplicate", srcs=["main.cc"], deps=[":facade", ":other_a"])
""",
    )
    write(
        "query.bxl",
        """
load("@rules_cppm//:providers.bzl", "CppModuleInfo", "ModuleCommands", "ModuleCompilationInfo", "ModuleIndex")

def _check(ctx):
    target = ctx.configured_targets("root//:facade")
    providers = ctx.analysis(target).providers()
    commands = ctx.lazy.resolve_dynamic_value(providers[ModuleCompilationInfo].commands).resolve()
    if "facade.cppm" not in commands.providers[ModuleCommands].arguments:
        fail("missing local command")
    if ctx.cli_args.full:
        resolved = ctx.lazy.resolve_dynamic_value(providers[CppModuleInfo].index).resolve()
        if sorted(resolved.providers[ModuleIndex].primaries) != ["a", "b", "facade"]:
            fail("incomplete export index")
    ctx.output.print("ok")

check = bxl_main(impl = _check, cli_args = {"full": cli_args.bool(default = False)})
""",
    )
    write("a.cppm", "export module a;\nexport constexpr int value = 42;")
    write("facade.cppm", "export module facade;\nexport import a;")
    write("private.cppm", "export module hidden_api;")
    write("b.in", "disabled")
    write("main.cc", "import facade;\nint main(){return value != 42;}")
    obj = "//:app[object][main.cc]"
    plan = "//:app[plan]"
    path = buck("build", plan, "--show-full-simple-output")
    assert set(json.loads(Path(path).read_text())["main.cc"]["inputs"]) == {
        "a",
        "facade",
    }
    buck("build", obj, "//:app[flags][main.cc]")
    if "smoke.compiler=gcc" not in flags:
        buck("build", "//:app[check][main.cc]")
    buck("bxl", "//query.bxl:check")
    buck("build", "//:duplicate[plan]", error="duplicate provider of a")
    buck("build", "//:app", error="B_GENERATOR_FAILED")

    # Forwarded names can be requested independently of the facade itself.
    write("facade.cppm", "export module wrong;")
    write("main.cc", "import a;\nint main(){return value != 42;}")
    buck("build", obj)
    write("main.cc", "import b;\nint main(){return value != 42;}")
    buck("build", "//:hidden[plan]", error="not visible")
    buck("build", obj, error="B_GENERATOR_FAILED")
    write("b.in", "export module b;\nexport constexpr int value = 42;")
    buck("build", obj)
    write("facade.cppm", "export module facade;\nexport import a;")
    buck("bxl", "//query.bxl:check", "--", "--full", "true")
    buck("run", "//:app")
    write("main.cc", "import a;\nint main(){return value != 42;}")
    buck("build", obj)
    write("b.in", "disabled")
    buck("build", obj)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="cppm-demand-") as tmp:
        try:
            verify(Path(tmp), sys.argv[1:])
        finally:
            subprocess.run(
                [ROOT / "tests/buck2", "kill"],
                cwd=tmp,
                capture_output=True,
                check=False,
            )

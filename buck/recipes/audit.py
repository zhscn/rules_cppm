"""Check CMake-generated commands against the recipe environment."""

import json
import os
import shlex
import subprocess
import sys
from pathlib import Path

_ABI_MACROS = {
    "_GLIBCXX_USE_CXX11_ABI",
    "_GLIBCXX_DEBUG",
    "_LIBCPP_ABI_VERSION",
    "_LIBCPP_ABI_NAMESPACE",
    "_LIBCPP_HARDENING_MODE",
    "_LIBCPP_ABI_UNSTABLE",
}
_FEATURES = {
    "exceptions",
    "rtti",
    "short-enums",
    "short-wchar",
    "sized-deallocation",
    "aligned-allocation",
    "char8_t",
}
_VALUES = {
    "-fuse-ld",
    "--rtlib",
    "--unwindlib",
    "-stdlib",
    "-march",
    "-mcpu",
    "-mabi",
    "-fmax-type-align",
    "-faligned-new",
    "-fclang-abi-compat",
    "-fsanitize-address-field-padding",
    "--target",
    "--sysroot",
}


def settings(flags, cxx):
    """Compare effective switches. Repeated identical flags are common in CMake."""
    result = {
        "rtti": True,
        "exceptions": True,
        "pthread": False,
        "lto": "off",
        "unsigned-char": False,
        "pack-struct": "default",
    }
    sanitizers = set()
    args = iter(flags)
    for flag in args:
        if flag in ("-include", "-isystem", "-I", "-Xclang"):
            next(args, None)
            continue
        if flag in ("-D", "-U"):
            flag += next(args, "")
        if flag.startswith(("-D", "-U")):
            key, sep, value = flag[2:].partition("=")
            if key in _ABI_MACROS:
                if flag.startswith("-U"):
                    result.pop(key, None)
                else:
                    result[key] = value if sep else "1"
            continue
        if flag in ("-target", "--target", "--sysroot", "-isysroot"):
            flag = (
                ("--target" if "target" in flag else "--sysroot") + "=" + next(args, "")
            )
        key, _, value = flag.partition("=")
        if key in ("-rtlib", "-unwindlib"):
            key = "-" + key
        if key in _VALUES or (cxx and key == "-std"):
            result[key] = value
        elif flag in (
            "-funsigned-char",
            "-fno-signed-char",
            "-fsigned-char",
            "-fno-unsigned-char",
        ):
            result["unsigned-char"] = flag in ("-funsigned-char", "-fno-signed-char")
        elif key == "-fpack-struct":
            result["pack-struct"] = value or "1"
        elif flag == "-fno-pack-struct":
            result["pack-struct"] = "default"
        elif key in ("-fsanitize", "-fno-sanitize"):
            kinds = value.split(",")
            if key == "-fsanitize":
                sanitizers.update(kinds)
            elif "all" in kinds:
                sanitizers.clear()
            else:
                sanitizers.difference_update(kinds)
        elif key in ("-flto", "-fno-lto"):
            result["lto"] = (value or "full") if key == "-flto" else "off"
        elif flag in ("-fPIC", "-fpic", "-fno-pic", "-fno-PIC", "-fno-PIE", "-fno-pie"):
            result["pic"] = not flag.startswith("-fno-")
        elif flag in ("-pthread", "-pthreads"):
            result["pthread"] = True
        elif flag in ("-m32", "-m64"):
            result["width"] = flag
        elif flag.startswith("-f"):
            name = flag[2:].removeprefix("no-")
            if name in _FEATURES:
                result[name] = not flag.startswith("-fno-")
    result["sanitizers"] = sorted(sanitizers)
    return result


def compare(owner, baseline, actual, keys):
    for key in sorted(keys):
        if actual.get(key) != baseline.get(key):
            raise ValueError(
                f"{owner}: {key} conflicts with Buck2 toolchain "
                f"(expected {baseline.get(key)!r}, got {actual.get(key)!r}). "
                "Check the upstream project's CMake options."
            )


def codemodel(build, mode):
    reply = build / ".cmake/api/v1/reply"
    indexes = sorted(reply.glob("index-*.json"))
    if not indexes:
        raise ValueError("Missing CMake File API index")
    index = json.loads(indexes[-1].read_text())
    model = json.loads((reply / index["reply"]["codemodel-v2"]["jsonFile"]).read_text())
    for cfg in model["configurations"]:
        if cfg["name"] == mode:
            return reply, cfg
    raise ValueError(f"CMake project changed the requested build type {mode!r}")


def driver_commands(build):
    # CMake's File API omits language flags from some shared library links.
    # Ask Ninja for the generated commands, including response file contents.
    ninja = ["ninja", "-C", build, "-t"]
    rules = subprocess.check_output([*ninja, "rules"], text=True).splitlines()
    for lang, driver in (("C", "CC"), ("CXX", "CXX")):
        compiler = os.environ[driver]
        for link, kinds in [
            (False, ["COMPILER"]),
            (
                True,
                ["EXECUTABLE_LINKER", "SHARED_LIBRARY_LINKER", "MODULE_LIBRARY_LINKER"],
            ),
        ]:
            prefixes = tuple(f"{lang}_{kind}__" for kind in kinds)
            selected = [name for name in rules if name.startswith(prefixes)]
            if not selected:
                continue
            entries = json.loads(
                subprocess.check_output([*ninja, "compdb", "-x", *selected])
            )
            for entry in entries:
                args = shlex.split(entry["command"])
                if compiler not in args:
                    raise ValueError(f"{entry['output']}: expected compiler {compiler}")
                flags = args[args.index(compiler) + 1 :]
                if "&&" in flags:
                    flags = flags[: flags.index("&&")]
                yield lang, link, entry["output"] if link else entry["file"], flags


def audit(build):
    mode = os.environ["CMK_BUILD_TYPE"]
    pic = os.environ["CMK_PIC"] == "ON"
    flags = {lang: shlex.split(os.environ[lang + "FLAGS"]) for lang in ("C", "CXX")}
    ldflags = shlex.split(os.environ["LDFLAGS"])
    expected = {lang: settings(args, lang == "CXX") for lang, args in flags.items()}
    counts = {}
    links = 0
    for lang, link, owner, args in driver_commands(build):
        # Upstream projects can replace the initial flags entirely. Compare
        # only what Ninja passes to the compiler against the requested settings.
        actual = settings(args, lang == "CXX")
        if link:
            links += 1
            baseline = settings(flags[lang] + ldflags, lang == "CXX")
            compare(
                owner + " link",
                baseline,
                actual,
                {"-stdlib", "-fuse-ld", "--rtlib", "--unwindlib", "sanitizers", "lto"},
            )
        else:
            counts[lang] = counts.get(lang, 0) + 1
            keys = expected[lang].keys() | actual.keys()
            if not pic:
                keys.discard("pic")
            compare(owner, expected[lang], actual, keys)

    # Detect changes to CMake's Ninja rule names instead of silently skipping
    # an entire language or link kind. Header-only projects have no commands.
    reply, cfg = codemodel(build, mode)
    units = 0
    required_links = 0
    for item in cfg["targets"]:
        target = json.loads((reply / item["jsonFile"]).read_text())
        for group in target.get("compileGroups", []):
            if group["language"] in expected:
                units += len(group["sourceIndexes"])
        if target.get("link", {}).get("language") in expected:
            required_links += 1
    if units > sum(counts.values()) or required_links > links:
        raise ValueError("Missing C/C++ commands in the Ninja build graph")
    return {
        "mode": mode,
        "commands": counts,
        "links": links,
        "settings": {lang: expected[lang] for lang in counts},
    }


if __name__ == "__main__":
    try:
        data = audit(Path.cwd())
        Path(os.environ["CMK_REPORT"]).write_text(json.dumps(data, indent=2) + "\n")
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"rules_cpp CMake audit: {error}")

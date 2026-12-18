"""Stage a private build and publish its self-contained SDK directory."""

import json
import os
import re
import shlex
import shutil
import subprocess
import sys
from pathlib import Path


def toolchain_file(path, request):
    values = {
        "CMAKE_C_COMPILER": "CC",
        "CMAKE_CXX_COMPILER": "CXX",
        "CMAKE_AR": "AR",
        "CMAKE_RANLIB": "RANLIB",
        "CMAKE_NM": "NM",
    }
    lines = [f'set({name} "$ENV{{{var}}}")' for name, var in values.items()]
    lines.append('set(CMAKE_BUILD_TYPE "$ENV{CMK_BUILD_TYPE}" CACHE STRING "")')
    if request["standard"]:
        lines += [
            f'set(CMAKE_CXX_STANDARD {request["standard"]} CACHE STRING "")',
            'set(CMAKE_CXX_EXTENSIONS OFF CACHE BOOL "")',
        ]
    if request["target"]:
        lines += [
            "set(CMAKE_SYSTEM_NAME Linux)",
            'set(CMAKE_SYSTEM_PROCESSOR "$ENV{CMK_PROCESSOR}")',
            'set(CMAKE_C_COMPILER_TARGET "$ENV{CMK_TARGET}")',
            'set(CMAKE_CXX_COMPILER_TARGET "$ENV{CMK_TARGET}")',
        ]
    if request["sysroot"]:
        lines.append('set(CMAKE_SYSROOT "$ENV{CMK_SYSROOT}")')
    path.write_text("\n".join(lines) + "\n")


def bash(request, src, work, prefixes):
    tools = work.parent / "bin"
    tools.mkdir()
    llvm = Path(request["prefix"]).absolute() / "bin"
    for name in ("cmake", "ninja"):
        program = request[name]
        if program != name:
            location = shutil.which(program)
            if location:
                (tools / name).symlink_to(Path(location).absolute())
            else:
                # A plain Make build can run on a host without CMake. Fail
                # only if the recipe actually calls the missing tool.
                missing = tools / name
                message = shlex.quote(f"Cannot locate configured {name}: {program}")
                missing.write_text(f"#!/bin/sh\necho {message} >&2\nexit 127\n")
                missing.chmod(0o755)

    prefix = work.parent / "prefix"
    prefix.mkdir()
    cmake = tools / "toolchain.cmake"
    toolchain_file(cmake, request)
    pkgconfig = [
        str(p / sub)
        for p in prefixes
        for sub in ("lib/pkgconfig", "lib64/pkgconfig", "share/pkgconfig")
        if (p / sub).is_dir()
    ]
    env = {
        "PATH": os.pathsep.join(
            [str(tools), str(llvm), os.environ.get("PATH", os.defpath)]
        ),
        "HOME": work.parent,
        "TMPDIR": work.parent,
        "CMK_PREFIX": prefix,
        "CMK_WORK": work,
        "CMK_JOBS": str(request["jobs"]),
        "CMK_PROJECT_ROOT": Path.cwd(),
        "CMAKE_PREFIX_PATH": os.pathsep.join(map(str, prefixes)),
        "PKG_CONFIG_PATH": os.pathsep.join(pkgconfig),
        "CMK_PIC": "ON" if request["pic"] else "OFF",
        "CMK_BUILD_TYPE": request["mode"],
        "CMK_TARGET": request["target"],
        "CMK_PROCESSOR": request["target"].split("-")[0],
        "CMK_SYSROOT": request["sysroot"],
        "CMK_TOOLCHAIN_FILE": cmake,
        "CFLAGS": shlex.join(request["cflags"]),
        "CXXFLAGS": shlex.join(request["cxxflags"]),
        "LDFLAGS": shlex.join(request["ldflags"]),
    }
    # CMake expects a single executable path in each tool variable.
    for name, command in request["tools"].items():
        if len(command) != 1:
            raise ValueError(f"Expected one executable for {name}, got {command}")
        env[name] = Path(command[0]).absolute() if "/" in command[0] else command[0]
    if "CMK_REPORT" in os.environ:
        env["CMK_REPORT"] = Path(os.environ["CMK_REPORT"]).absolute()
    if src:
        env["CMK_SRC"] = src
    for name, directory in request["needs"].items():
        key = "CMK_DEP_" + re.sub("[^A-Z0-9]", "_", name.upper()) + "_PREFIX"
        if not name or key in env:
            raise ValueError(f"Empty or conflicting dependency name {name!r} ({key})")
        env[key] = Path(directory).resolve()
    for key, value in request["env"].items():
        if (
            key in env
            or key.startswith("CMK_")
            or not re.fullmatch("[a-zA-Z_][a-zA-Z0-9_]*", key)
        ):
            raise ValueError(f"Invalid or reserved recipe variable {key!r}")
        env[key] = value
    subprocess.run(
        ["/bin/bash", Path(request["script"]).absolute(), *request["args"]],
        cwd=work,
        env=env,
        check=True,
    )
    return prefix


def publish(tree, output):
    if tree.is_symlink() or not tree.is_dir():
        raise ValueError("Expected an SDK directory under the package prefix")
    # cmk uses this file to pass local paths into its CMake configure step.
    # The staged directories disappear after this action.
    (tree / ".cmk-exports").unlink(missing_ok=True)
    populated = False
    for path in tree.rglob("*"):
        if path.is_symlink():
            dest = path.resolve(strict=True)
            if not dest.is_relative_to(tree) or dest in path.parents:
                raise ValueError(f"Invalid SDK symlink: {path}")
        if not populated and path.is_file():
            populated = True
    if not populated:
        raise ValueError("No files installed under the package prefix")
    shutil.copytree(tree, output)


def run(request, output, args):
    scratch = Path(os.environ["BUCK_SCRATCH_PATH"]).resolve()
    work = scratch / "work"
    work.mkdir()
    src = None
    if request["src"]:
        src = scratch / "src"
        shutil.copytree(request["src"], src)
        # Extracted archives and generated source files may be read-only.
        subprocess.run(["chmod", "-R", "u+w", src], check=True)

    prefixes = list(dict.fromkeys(Path(p).resolve() for p in args))
    for prefix in prefixes:
        if not prefix.is_dir():
            raise ValueError(f"Expected an SDK directory at {prefix}")
    publish(bash(request, src, work, prefixes), output)


if __name__ == "__main__":
    try:
        config, output, *args = sys.argv[1:]
        run(json.loads(Path(config).read_text()), Path(output), args)
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
    except (OSError, ValueError, RuntimeError) as error:
        sys.exit(f"rules_cpp package: {error}")

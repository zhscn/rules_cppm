"""Emit one JSON record per probe. Matching controls must succeed."""

import argparse
import json
import os
import subprocess as sp
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent


def invoke(directory, args, stage, required=False):
    result = sp.run(
        args, check=False, cwd=directory, stdout=sp.PIPE, stderr=sp.STDOUT, text=True
    )
    output = result.stdout
    status = "ok"
    if result.returncode:
        status = stage + "-failure"
        for pattern, kind in [
            ("internal compiler error", "compiler-crash"),
            ("PLEASE submit a bug report", "compiler-crash"),
            ("unknown argument", "unsupported"),
            ("unrecognized command-line", "unsupported"),
            ("language dialect differs", "loader-rejection"),
            ("fixed tree mismatch", "loader-rejection"),
            ("precompiled file", "loader-rejection"),
            ("CRC mismatch", "loader-rejection"),
            ("module contains OpenMP", "loader-rejection"),
        ]:
            if pattern in output:
                status = kind
                break
    elif "unused during compilation" in output or "argument ignored" in output:
        status = "ignored"
    if status != "ok":
        report(status, command=args, detail=output[-1600:])
        if required:
            raise SystemExit("matching control failed")
    return status


def report(status, **fields):
    print(json.dumps(dict(status=status, **fields), default=str), flush=True)


def matrix(root, driver, gcc, extended):
    mapping = [] if gcc else ["-fmodule-file=leaf=leaf.pcm"]
    emit = [] if gcc else ["-fmodule-output=leaf.pcm"]
    cases = [[], ["-fno-exceptions"], ["-pthread"], ["-fshort-enums"]]
    if extended:
        cases += [
            [f]
            for f in (
                "-std=c++20",
                "-std=gnu++23",
                "-fno-rtti",
                "-fno-char8_t",
                "-DCLIENT",
                "-fPIC",
                "-O3",
                "-fopenmp",
                "-mavx2",
                "-march=x86-64-v3",
                "-fsanitize-address-field-padding=1",
                "-fshort-wchar",
                "-funsigned-char",
            )
        ]
    pairs = [(a, b) for f in cases for a, b in ((f, []), ([], f), (f, f)) if f] + [
        ([], [])
    ]
    if extended:
        pairs.extend(
            [(["-mavx2"], ["-march=x86-64-v3"]), (["-march=x86-64-v3"], ["-mavx2"])]
        )
        if not gcc:
            plain = ["-fsanitize=address"]
            padded = plain + ["-fsanitize-address-field-padding=1"]
            pairs.extend([(plain, padded), (padded, plain), (padded, padded)])
    for i, (a, b) in enumerate(pairs):
        d = root / str(i)
        d.mkdir()
        required = a == b and a in cases[:4]
        status = invoke(
            d,
            driver + a + ["-DPROVIDER=42", "-c", HERE / "leaf.cppm", *emit],
            "producer",
            required,
        )
        if status == "ok":
            status = invoke(
                d, driver + b + mapping + ["-c", HERE / "main.cc"], "consumer", required
            )
        report(status, provider=a, consumer=b)


def gcc_graph(root, driver):
    (root / "mid.cppm").write_text(
        "export module mid;\nimport leaf;\nexport V get();\n"
    )
    (root / "use.cc").write_text("import mid;\nauto v=get();\n")

    def build(path, flags=(), required=True):
        return invoke(root, [*driver, *flags, "-c", path], "compile", required)

    for extra in ["", "export int changed();"]:
        (root / "leaf.cppm").write_text(
            "export module leaf;\nexport struct V{int n;};\n" + extra + "\n"
        )
        build("leaf.cppm")
        if extra:
            report(build("use.cc", required=False), case="stale indirect CMI")
        build("mid.cppm")
        build("use.cc")
    (root / "par.cppm").write_text(
        "export module par;\nexport template<class T> void loop(T*p){\n#pragma omp parallel for\nfor(int i=0;i<10;i++)p[i]=i;\n}\n"
    )
    (root / "call.cc").write_text("import par;\nvoid f(int*p){loop(p);}\n")
    build("par.cppm", ["-fopenmp"])
    report(build("call.cc", required=False), case="serialized OpenMP")
    build("call.cc", ["-fopenmp"])


def standard(root, driver, gcc):
    query = (
        "-print-file-name=libstdc++.modules.json"
        if gcc
        else "-print-library-module-manifest-path"
    )
    flags = [] if gcc else ["-stdlib=libc++"]
    result = sp.run(
        driver + flags + [query], check=False, text=True, capture_output=True
    )
    manifest = Path(result.stdout.strip())
    if not manifest.is_file():
        report("unavailable", case="std")
        return
    module = next(
        m
        for m in json.loads(manifest.read_text())["modules"]
        if m["logical-name"] == "std"
    )
    source = manifest.parent / module["source-path"]
    mapping = [] if gcc else ["-fmodule-file=std=std.pcm"]
    emit = [] if gcc else ["-fmodule-output=std.pcm"]
    for path in module.get("local-arguments", {}).get("system-include-directories", []):
        emit.extend(["-isystem", manifest.parent / path])
    invoke(
        root, driver + flags + emit + ["-c", source, "-o", "std.o"], "producer", True
    )
    (root / "vector.cc").write_text(
        "import std;\nint f(){return std::vector<int>{1}[0];}\n"
    )
    for option in ["", "-pthread", "-fno-rtti", "-funsigned-char", "-fshort-wchar"]:
        status = invoke(
            root,
            driver + flags + mapping + option.split() + ["-c", "vector.cc"],
            "consumer",
            not option,
        )
        report(status, case="std", option=option)
    if not gcc:
        return
    (root / "import.cc").write_text(
        'import std;\nextern "C" int size(){return sizeof(std::string);}\n'
    )
    (root / "header.cc").write_text(
        '#include <string>\nextern "C" int size();\nint main(){return size()!=sizeof(std::string);}\n'
    )
    for abi in ["1", "0"]:
        command = driver + ["-D_GLIBCXX_USE_CXX11_ABI=" + abi]
        status = invoke(
            root, command + ["-c", "import.cc", "header.cc"], "compile", abi == "1"
        )
        if status == "ok":
            status = invoke(
                root,
                command + ["import.o", "header.o", "std.o", "-o", "compare"],
                "link",
                abi == "1",
            )
        if status == "ok":
            status = {0: "ok", 1: "runtime-disagreement"}.get(
                sp.run(["./compare"], check=False, cwd=root).returncode,
                "runtime-failure",
            )
            if abi == "1" and status != "ok":
                raise SystemExit("standard library ABI control failed")
        report(status, case="string", abi=abi)


def cmake(root, cxx):
    for name, option in [
        ("same", ""),
        ("private", "PRIVATE_FLAGS=-pthread"),
        ("target", "APP_FLAGS=-pthread"),
        ("source", "SOURCE_FLAGS=-pthread"),
        ("warning", "APP_FLAGS=-Wall"),
        ("enum", "PRIVATE_FLAGS=-fshort-enums"),
        ("public", "PUBLIC_FLAGS=-fshort-enums"),
        ("order", "PRIVATE_FLAGS=-fexceptions;-fno-exceptions"),
        ("installed", "APP_FLAGS=-pthread"),
    ]:
        source = HERE / "consumer" if name == "installed" else HERE
        args = [
            "cmake",
            "-S",
            source,
            "-B",
            name,
            "-G",
            "Ninja",
            "-DCMAKE_CXX_COMPILER=" + cxx,
        ]
        if option:
            args.append("-D" + option)
        if name == "installed":
            args.append("-DLEAF_INSTALL_DIR=" + str(root / "prefix"))
        if name == "order":
            args.append("-DAPP_FLAGS=-fno-exceptions;-fexceptions")
        required = name in ("same", "public")
        status = invoke(root, args, "configure", required)
        if status == "ok":
            status = invoke(root, ["cmake", "--build", name], "build", required)
        if name == "same":
            invoke(
                root,
                ["cmake", "--install", name, "--prefix", root / "prefix"],
                "install",
                True,
            )
        if status == "ok":
            result = sp.check_output([root / name / "app"], text=True).split()
            if result[0].split("=")[1] != result[1].split("=")[1]:
                status = "runtime-disagreement"
                if required:
                    raise SystemExit("enum control failed")
            maps = {
                str(p.relative_to(root / name)): p.read_text()
                for p in (root / name).rglob("main.cc.o.modmap")
            }
            report(status, case=name, output=result, maps=maps)
        else:
            report(status, case=name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--clang")
    parser.add_argument("--gcc")
    parser.add_argument("--extended", action="store_true")
    args = parser.parse_args()
    if not (args.clang or args.gcc):
        parser.error("supply --clang or --gcc")
    os.environ.update(LC_ALL="C", CCACHE_DISABLE="1")
    for gcc, cxx in [(False, args.clang), (True, args.gcc)]:
        if not cxx:
            continue
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            driver = [cxx, "-std=c++23"] + (["-fmodules"] if gcc else [])
            report(
                "toolchain",
                compiler=sp.check_output([cxx, "--version"], text=True).splitlines()[0],
                target=sp.check_output([cxx, "-dumpmachine"], text=True).strip(),
            )
            matrix(root, driver, gcc, args.extended)
            if args.extended:
                if gcc:
                    gcc_graph(root, driver)
                standard(root, driver, gcc)
                report(
                    "tools",
                    cmake=sp.check_output(
                        ["cmake", "--version"], text=True
                    ).splitlines()[0],
                    ninja=sp.check_output(["ninja", "--version"], text=True).strip(),
                )
                cmake(root, cxx)

"""Create a standalone Buck2 project with a local rules_cpp cell."""

import argparse
import shutil
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def create(destination, *, with_recipes=False, with_gcc=False):
    if destination.exists() and (
        not destination.is_dir() or any(destination.iterdir())
    ):
        raise ValueError(f"{destination} must be new or empty")
    packages = ["config", "toolchains", "rules_cpp"]
    if with_recipes:
        packages.append("recipes")
    if with_gcc:
        packages.append("gcc_modules")
    for package in packages:
        if destination.resolve().is_relative_to(ROOT / "buck" / package):
            raise ValueError(f"choose a destination outside buck/{package}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        work = Path(tmp) / "project"
        work.mkdir()
        shutil.copy(ROOT / "buck2", work / "buck2")
        for name in (
            "PACKAGE",
            ".gitignore",
            ".buckconfig",
            ".clang-format",
            ".clang-tidy",
        ):
            shutil.copyfile(ROOT / name, work / name)
        for package in packages:
            shutil.copytree(
                ROOT / "buck" / package,
                work / "buck" / package,
                ignore=shutil.ignore_patterns(
                    "__pycache__", "*.pyc", ".git", "buck-out"
                ),
            )
        if with_gcc and not with_recipes:
            (work / "buck/toolchains/BUCK").write_text(
                'load("@root//buck/gcc_modules:defs.bzl", "gcc_toolchains")\n\ngcc_toolchains()\n'
            )
        elif not with_recipes:
            (work / "buck/toolchains/BUCK").write_text(
                'load(":defs.bzl", "default_toolchains")\n\ndefault_toolchains()\n'
            )
        (work / "math").mkdir()
        (work / "app").mkdir()
        (work / "math/BUCK").write_text("""load("@rules_cpp//:defs.bzl", "cpp_module")

cpp_module(
    name = "math",
    inline_tests = True,
    visibility = ["PUBLIC"],
)
""")
        (
            work / "app/BUCK"
        ).write_text("""load("@rules_cpp//:defs.bzl", "cpp_module_binary")

cpp_module_binary(name = "app", deps = ["//math:math"])
""")
        (work / "math/math.cppm").write_text("""export module math;

export int square(int n) { return n * n; }

#ifdef CPP_TEST
CPP_TEST_CASE("square a negative number") { CPP_CHECK(square(-3) == 9); }
#endif
""")
        (work / "app/main.cc").write_text("""import math;

int main() { return square(4) != 16; }
""")
        work.rename(destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument(
        "--with-recipes",
        action="store_true",
        help="Include the optional Bash and CMake rules in buck/recipes",
    )
    parser.add_argument(
        "--with-gcc",
        action="store_true",
        help="Include the GCC 16 backend in buck/gcc_modules",
    )
    args = parser.parse_args()
    create(
        args.directory.absolute(),
        with_recipes=args.with_recipes,
        with_gcc=args.with_gcc,
    )

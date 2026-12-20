"""Run a compiler action and check its project dependencies before caching it."""

import json
import os
import subprocess
import sys
from pathlib import Path

from makefile_to_dep_file import rewrite_dep_file


def compile_source(raw, depfile, *command):
    result = subprocess.run(command, check=False)
    if result.returncode:
        return result.returncode
    validate_depfile(raw, depfile)
    return 0


def validate_depfile(raw, depfile):
    rewrite_dep_file(raw, depfile)

    # Local actions can open files outside their declared inputs. Buck2 ignores
    # unknown paths in a dep file, which would leave stale objects on later edits.
    with open(os.environ["CPP_INPUTS"]) as file:
        inputs = json.load(file)
    if inputs["version"] != 1:
        sys.exit("Unsupported Buck2 action metadata version")
    declared = {entry["path"] for entry in inputs["digests"]}
    with open(depfile) as file:
        for line in file:
            path = line.rstrip("\n")
            if path not in declared and Path(path).is_symlink():
                # Prelude header trees alias individually declared inputs.
                target = os.path.relpath(os.path.realpath(path))
                if target in declared:
                    continue
            if path not in declared:
                sys.exit(
                    f"Undeclared C++ input '{path}'. Declare it in headers or a native dependency."
                )


if __name__ == "__main__":
    if sys.argv[1] == "validate":
        validate_depfile(*sys.argv[2:])
    elif sys.argv[1] == "makefile":
        sys.exit(compile_source(*sys.argv[2:]))
    else:
        sys.exit(f"Expected a makefile depfile, got {sys.argv[1]}")

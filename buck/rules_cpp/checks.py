"""Produce read-only source reports and replay diagnostics on cache hits."""

import base64
import difflib
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path


def digest(data):
    return hashlib.sha256(data).hexdigest()


def write_report(output, files, findings, targets=None):
    message = "".join(dict.fromkeys(f["message"] for f in findings))
    status = "failure" if findings else "success"
    Path(output).write_text(
        json.dumps(
            {
                "version": 1,
                "data": {"status": status, "message": message},
                "files": files,
                **({"targets": targets} if targets is not None else {}),
                "findings": findings,
            }
        )
        + "\n"
    )


def format_file(tool, style, src, output):
    original = Path(src).read_bytes()
    formatted = subprocess.check_output(
        [
            tool,
            "--Werror",
            "--fail-on-incomplete-format",
            "--style=" + style,
            "--assume-filename=" + src,
        ],
        input=original,
    )
    findings = []
    if original != formatted:
        diff = difflib.unified_diff(
            original.decode(errors="replace").splitlines(True),
            formatted.decode(errors="replace").splitlines(True),
            "a/" + src,
            "b/" + src,
        )
        findings.append(
            {
                "source": src,
                "kind": "fmt",
                "message": f"{src} needs formatting\n",
                "diff": "".join(diff),
                "digests": {src: digest(original)},
                "formatted": base64.b64encode(formatted).decode(),
            }
        )
    write_report(output, [src], findings)


def lint(tool, config, output, depfile, *command):
    from depfile import validate_depfile

    src = command[-1]
    scratch = Path(os.environ["BUCK_SCRATCH_PATH"])
    database = [{"directory": os.getcwd(), "arguments": command, "file": src}]
    (scratch / "compile_commands.json").write_text(json.dumps(database))
    fixes = scratch / "fixes.yaml"
    fixes.unlink(missing_ok=True)
    # The tooling driver strips -MD and -MF. Forward the dependency option
    # through the preprocessor so it observes tidy-only defines and ExtraArgs.
    raw = scratch / "headers.d"
    raw.unlink(missing_ok=True)
    result = subprocess.run(
        [
            tool,
            "-p",
            str(scratch),
            config,
            "--quiet",
            "--use-color=false",
            "--export-fixes=" + str(fixes),
            "--extra-arg=-Wp,-MD," + str(raw),
            src,
        ],
        check=False,
        capture_output=True,
        text=True,
    )
    diagnostics = result.stdout + result.stderr
    if result.returncode and (result.returncode != 1 or not fixes.exists()):
        sys.exit(diagnostics or f"{tool} failed with status {result.returncode}")
    if not raw.is_file() or ": " not in raw.read_text():
        sys.exit(diagnostics + f"{tool} did not produce dependencies for {src}")
    validate_depfile(depfile, raw)
    findings = []
    if fixes.exists():
        dependencies = Path(depfile).read_text().splitlines()
        findings.append(
            {
                "source": src,
                "kind": "lint",
                "message": diagnostics,
                "fixes": fixes.read_text(),
                "digests": {
                    name: digest(Path(name).read_bytes())
                    for name in dependencies
                    if not name.startswith("buck-out/")
                },
            }
        )
    elif diagnostics:
        print(diagnostics, file=sys.stderr, end="")
    write_report(output, [src], findings)


def impact(manifest, output):
    groups = json.loads(Path(manifest).read_text())
    entries = {group["label"]: group["units"] for group in groups}
    importers = {}
    for label, units in entries.items():
        for path, unit in units.items():
            for name in unit["imports"]:
                importers.setdefault(name, []).append([label, path])
    data = {"units": entries, "importers": importers}
    Path(output).write_text(json.dumps(data, indent=2) + "\n")


def merge(manifest, output):
    inputs = json.loads(Path(manifest).read_text())
    groups = inputs if isinstance(inputs, list) else [inputs]
    findings = []
    files = {}
    targets = {}
    for group in groups:
        files.update(dict.fromkeys(group["files"]))
        target = group.get("target")
        if target:
            targets[target] = None
        for path in group["reports"]:
            for finding in json.loads(Path(path).read_text())["findings"]:
                if target:
                    finding["target"] = target
                findings.append(finding)
    write_report(output, list(files), findings, list(targets) if targets else None)


def show(path, *args):
    report = json.loads(Path(path).read_text())
    if args == ("--diff",):
        for finding in report["findings"]:
            print(finding.get("diff", finding["message"]), end="")
    elif not args:
        print(report["data"]["message"], end="")
    else:
        sys.exit("expected --diff or no arguments")
    return int(report["data"]["status"] != "success")


if __name__ == "__main__":
    sys.exit(
        {
            "impact": impact,
            "fmt": format_file,
            "lint": lint,
            "merge": merge,
            "show": show,
        }[sys.argv[1]](*sys.argv[2:])
    )

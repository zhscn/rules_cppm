"""Keep source checks lazy and expose their cached results to Buck2."""

load(":build_types.bzl", "SourceChecks")

def check_config(kind, filename):
    local = glob([filename])
    return local[0] if local else read_package_value("rules_cpp." + kind)

def _tool(ctx):
    return cmd_args("/usr/bin/python3", "-B", ctx.attrs._checks)

def _reports(ctx, kind, reports, files):
    # A manifest of paths keeps argv bounded. The reports carry the content
    # dependencies, so listing writable files must not pull in their contents.
    manifest = ctx.actions.write_json("checks/" + kind + ".inputs.json", {
        "reports": reports,
        "files": files,
    })
    verdict = ctx.actions.declare_output("checks/" + kind + ".json")
    ctx.actions.run(
        cmd_args(_tool(ctx), "merge", manifest, verdict.as_output(), hidden = reports),
        category = "cpp_check_report",
        identifier = kind,
        local_only = True,
    )
    return verdict

def _view(ctx, report, units = {}):
    return [
        DefaultInfo(default_output = report, sub_targets = units),
        RunInfo(args = cmd_args(_tool(ctx), "show", report)),
    ]

def _format(ctx, tc, files):
    style = cmd_args(ctx.attrs.format_config, format = "file:{}") if ctx.attrs.format_config else "{}"
    reports = {}
    for src in files:
        path = src.short_path
        report = ctx.actions.declare_output("checks/fmt/" + path + ".json", has_content_based_path = True)
        ctx.actions.run(
            cmd_args(
                _tool(ctx), "fmt", tc.formatter, style, src, report.as_output(),
            ),
            category = "cpp_fmt",
            identifier = path,
            local_only = True,
        )
        reports[path] = report
    return reports

def source_checks(ctx, tc):
    files = {
        src.short_path: src
        for src in ctx.attrs.units + ctx.attrs.unit_headers
        if src.is_source
    }
    return SourceChecks(
        tool = ctx.attrs._checks,
        label = str(ctx.label),
        files = files,
        formats = _format(ctx, tc, files.values()),
        lint_config = ctx.attrs.lint_config,
    )

def declare_lints(ctx, spec, outputs):
    lints = {}
    for path in spec.sources:
        if not spec.gcc and path in spec.checks.files:
            report = ctx.actions.declare_output("checks/lint/" + path + ".json", has_content_based_path = True)
            outputs["lint/" + path] = report.as_output()
            lints[path] = report
    for key in ["lint-deps", "check-all-deps"]:
        tree = ctx.actions.declare_output("checks/" + key + ".json")
        outputs[key] = tree.as_output()
    return lints

def checks(ctx, spec, sub, outputs, lints):
    files = spec.checks.files.values()
    formats = spec.checks.formats

    reports = []
    validations = []
    for kind, units in [("fmt", formats), ("lint", lints)]:
        if kind == "lint":
            # clang-tidy cannot load GCC CMIs.
            if spec.gcc:
                return validations
            for key in ["lint-deps", "check-all-deps"]:
                sub[key] = _view(ctx, outputs[key].as_input())
        verdict = _reports(ctx, kind, units.values(), files)
        reports.append(verdict)
        sub[kind] = _view(ctx, verdict, {path: _view(ctx, report) for path, report in units.items()})
        if kind == "lint":
            verdict = outputs["lint-deps"].as_input()
        validations.append(ValidationSpec(name = "cpp_" + kind, validation_result = verdict, optional = True))
    sub["check-all"] = _view(ctx, _reports(ctx, "all", reports, files))
    return validations

def lint_unit(actions, spec, path, arguments, bmis, output):
    config = spec.checks.lint_config
    option = cmd_args(config, format = "--config-file={}") if config else "--config={}"
    base = "deps/cpp_tidy/" + path
    depfile = actions.declare_output(base + ".d", has_content_based_path = True)
    # Preserve all imported PCMs for tooling, including indirect BMIs that
    # experimental signature-based compilation can filter out.
    actions.run(
        cmd_args(
            "/usr/bin/python3", "-B", spec.checks.tool, "lint",
            spec.tc.tidy, option, output,
            spec.tracking.tag.tag_artifacts(depfile.as_output()), arguments,
            hidden = bmis,
        ),
        env = {"PYTHONPATH": spec.tc.dep_tools},
        category = "cpp_tidy",
        identifier = spec.label + " " + path,
        dep_files = {"headers": spec.tracking.tag},
        metadata_env_var = "CPP_INPUTS",
        metadata_path = base + ".json",
        local_only = True,
    )

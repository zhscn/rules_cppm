"""Project shared report data only for requested subtargets."""

_Report = record(
    plans = field(dict),
    lint = field(dict),
    formats = field(list[Artifact]),
)

ModuleReports = transitive_set(json_projections = {
    "plans": lambda item: item.plans,
    "lint-deps": lambda item: item.lint,
    "check-all-deps": lambda item: dict(item.lint, reports = item.formats + item.lint["reports"]),
})

def write_reports(actions, spec, outputs, children, plan, lints):
    checks = spec.checks
    lint = {
        "target": checks.label,
        "reports": lints,
        "files": [cmd_args(file, delimiter = "", ignore_artifacts = True) for file in checks.files.values()],
    }
    plans = {"label": spec.label, "units": plan}
    reports = actions.tset(
        ModuleReports,
        value = _Report(plans = plans, lint = lint, formats = checks.formats.values()),
        children = children,
    )
    actions.write_json(outputs["plan"], plan, pretty = True)
    for key in ["lint-deps", "check-all-deps"]:
        manifest = actions.write_json(key + ".inputs.json", reports.project_as_json(key), with_inputs = True)
        actions.run(
            cmd_args("/usr/bin/python3", "-B", checks.tool, "merge", manifest, outputs[key]),
            category = "cpp_check_report",
            identifier = key,
            local_only = True,
        )
    chunks = actions.write_json(
        "plans.json", reports.project_as_json("plans", ordering = "postorder"), absolute = True,
    )
    actions.run(
        cmd_args("/usr/bin/python3", "-B", checks.tool, "impact", chunks, outputs["impact"]),
        category = "cpp_impact",
        local_only = True,
    )
    return reports

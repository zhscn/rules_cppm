"""Resolve module imports independently of library and executable linkage."""

load(":build_types.bzl", "BuildInputs")
load(":compile.bzl", "compile_unit", "scan_units")
load(":graph.bzl", "resolve_units")
load(":providers.bzl", "CppModuleInfo", "ModuleIndex")
load(":reports.bzl", "write_reports")

def _plan(actions, spec, scans, deps, outputs):
    modules = {}
    published = {}
    owners = {}
    children = []
    for dep, forward in zip(deps, spec.forward):
        index = dep.providers[ModuleIndex]
        if index.reports:
            children.append(index.reports)
        for name, origin in index.owners.items():
            if name in owners and owners[name] != origin:
                fail("{}: duplicate provider of {} from {} and {}".format(spec.label, name, owners[name], origin))
            owners[name] = origin
        for name, entry in index.primaries.items():
            if name in modules and modules[name].bmi != entry.bmi:
                fail("{}: conflicting BMI variants for {}".format(spec.label, name))
            modules[name] = entry
            if forward:
                published[name] = entry

    units, needed, order = resolve_units(scans, spec, modules, owners)
    plan = {}
    for path in order:
        unit = units[path]
        plan[path] = compile_unit(actions, spec, modules, path, unit, unit.name in needed, outputs)
    lints = [v.as_input() for k, v in outputs.items() if k.startswith("lint/")]
    reports = write_reports(actions, spec, outputs, children, plan, lints)
    if spec.owner:
        published[spec.owner] = modules[spec.owner]
        owners[spec.owner] = spec.label
    return [ModuleIndex(
        primaries = published,
        owners = owners,
        reports = reports,
    )]

_compile = dynamic_actions(
    impl = _plan,
    attrs = {
        "spec": dynattrs.value(BuildInputs),
        "scans": dynattrs.dict(str, dynattrs.artifact_value()),
        "deps": dynattrs.list(dynattrs.dynamic_value()),
        "outputs": dynattrs.dict(str, dynattrs.output()),
    },
)

def plan_modules(ctx, spec, children, outputs):
    return ctx.actions.dynamic_output_new(_compile(
        spec = spec,
        scans = scan_units(ctx.actions, spec),
        deps = [d[CppModuleInfo].index for d in children],
        outputs = outputs,
    ))

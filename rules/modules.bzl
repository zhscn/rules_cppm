"""Resolve module imports independently of library and executable linkage."""

load(":build_types.bzl", "BuildInputs")
load(":compile.bzl", "compile_unit", "scan_units")
load(":graph.bzl", "resolve_units")
load(":providers.bzl", "CppModuleInfo", "ModuleCommands", "ModuleIndex")

def _plan(actions, spec, scans, deps, outputs, stdlib):
    modules = dict(stdlib.primaries)
    published = {}
    owners = {}
    for dep, forward in zip(deps, spec.forward):
        index = dep.providers[ModuleIndex]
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
    commands = {}
    for path in order:
        unit = units[path]
        plan[path], commands[path] = compile_unit(actions, spec, modules, path, unit, unit.name in needed, outputs)
    actions.write_json(outputs["plan"], plan, pretty = True)
    if spec.owner:
        published[spec.owner] = modules[spec.owner]
        owners[spec.owner] = spec.label
    return [ModuleIndex(
        primaries = published,
        owners = owners,
    ), ModuleCommands(arguments = commands)]

_compile = dynamic_actions(
    impl = _plan,
    attrs = {
        "stdlib": dynattrs.value(ModuleIndex),
        "spec": dynattrs.value(BuildInputs),
        "scans": dynattrs.dict(str, dynattrs.artifact_value()),
        "deps": dynattrs.list(dynattrs.dynamic_value()),
        "outputs": dynattrs.dict(str, dynattrs.output()),
    },
)

def plan_modules(ctx, spec, children, outputs):
    return ctx.actions.dynamic_output_new(_compile(
        spec = spec,
        stdlib = ctx.attrs._stdlib[ModuleIndex],
        scans = scan_units(ctx.actions, spec),
        deps = [d[CppModuleInfo].index for d in children],
        outputs = outputs,
    ))

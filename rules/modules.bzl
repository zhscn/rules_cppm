"""Select module providers from local P1689 scans before requesting their indices."""

load(":artifacts.bzl", "CppModule")
load(":build_types.bzl", "BuildInputs")
load(":compile.bzl", "compile_unit", "module_flags", "scan_units")
load(":graph.bzl", "UnitGraph", "resolve_units")
load(":providers.bzl", "CppModuleInfo", "ModuleCommands", "ModuleIndex")

def _compile_units(actions, spec, graph, deps, outputs, stdlib):
    modules = dict(stdlib.primaries)
    for name, dep in deps.items():
        modules[name] = dep.providers[ModuleIndex].primaries[name]

    plan = {}
    commands = {}
    bindings = {}
    for path in graph.order:
        unit = graph.units[path]
        plan[path], commands[path], inputs = compile_unit(actions, spec, modules, path, unit, unit.name in graph.needed, outputs)
        if "bindings" in outputs:
            bindings[path] = (unit.name if plan[path]["bmi"] else None, {key: file.short_path for key, file in inputs.items()})
    actions.write_json(outputs["plan"], plan, pretty = True)
    if "bindings" in outputs:
        actions.write_json(outputs["bindings"], bindings)
        return []
    primaries = {name: modules[name] for name in spec.modules}
    return [ModuleIndex(primaries = primaries, owners = graph.owners), ModuleCommands(arguments = commands)]

_compile = dynamic_actions(
    impl = _compile_units,
    attrs = {
        "stdlib": dynattrs.value(ModuleIndex),
        "spec": dynattrs.value(BuildInputs),
        "graph": dynattrs.value(UnitGraph),
        "deps": dynattrs.dict(str, dynattrs.dynamic_value()),
        "outputs": dynattrs.dict(str, dynattrs.output()),
    },
)

def _select(actions, spec, scans, candidates, owners, outputs, stdlib):
    available = dict(candidates)
    available.update(stdlib.primaries)
    graph = resolve_units(scans, spec, available, owners)
    # Only dynattrs.dynamic_value() requests a producer's index. Passing the
    # whole map that way would force every candidate before reading the scans.
    selected = {name: candidates[name] for name in graph.needed if name in candidates}
    if not selected:
        return _compile_units(actions, spec, graph, {}, outputs, stdlib)

    actions.dynamic_output_new(_compile(
        spec = spec, graph = graph, stdlib = stdlib, deps = selected, outputs = outputs,
    ))
    return []

_discover = dynamic_actions(
    impl = _select,
    attrs = {
        "stdlib": dynattrs.value(ModuleIndex),
        "spec": dynattrs.value(BuildInputs),
        "scans": dynattrs.dict(str, dynattrs.artifact_value()),
        "candidates": dynattrs.value(dict),
        "owners": dynattrs.value(dict),
        "outputs": dynattrs.dict(str, dynattrs.output()),
    },
)

# Nested dynamic actions bind the original outputs, but their providers belong
# to the nested invocation. Only readers of the index need this compact map.
# Short paths select declared artifacts within an owner, never filesystem inputs.
def _project(actions, spec, bindings, slots, owners, stdlib, local):
    primaries = {}
    commands = {}
    for path, (provided, paths) in bindings.read_json().items():
        inputs = {}
        for name, slot in paths.items():
            primary = name.split(":")[0]
            inputs[name] = stdlib.primaries[name].bmi if name in stdlib.primaries else slots[primary][slot]
        bmi = local[path] if provided else None
        if provided in spec.modules:
            primaries[provided] = CppModule(owner = spec.label + "/" + path, bmi = bmi, inputs = inputs)
        flags = module_flags(actions, spec, path, provided, bmi, inputs)
        commands[path] = cmd_args(spec.editor, flags, "-c", spec.sources[path])
    return [ModuleIndex(primaries = primaries, owners = owners), ModuleCommands(arguments = commands)]

_project_index = dynamic_actions(
    impl = _project,
    attrs = {
        "spec": dynattrs.value(BuildInputs),
        "bindings": dynattrs.artifact_value(),
        "local": dynattrs.value(dict),
        "slots": dynattrs.value(dict),
        "owners": dynattrs.value(dict),
        "stdlib": dynattrs.value(ModuleIndex),
    },
)

def _publish(actions, local, forwarded):
    index = local.providers[ModuleIndex]
    primaries = dict(index.primaries)
    for name, dep in forwarded.items():
        primaries[name] = dep.providers[ModuleIndex].primaries[name]
    return [ModuleIndex(primaries = primaries, owners = index.owners), local.providers[ModuleCommands]]

_publish_index = dynamic_actions(
    impl = _publish,
    attrs = {"local": dynattrs.dynamic_value(), "forwarded": dynattrs.dict(str, dynattrs.dynamic_value())},
)

def plan_modules(ctx, spec, children, outputs):
    stdlib = ctx.attrs._stdlib[ModuleIndex]
    owners = {}
    slots = {}
    candidates = {}
    forwarded = {}
    for child, forward in zip(children, spec.forward):
        info = child[CppModuleInfo]
        for name, origin in info.owners.items():
            if name in owners and owners[name] != origin:
                fail("{}: duplicate provider of {} from {} and {}".format(spec.label, name, owners[name], origin))
            if name in slots and slots[name] != info.slots[name]:
                fail("{}: conflicting BMI variants for {}".format(spec.label, name))
            owners[name] = origin
            slots[name] = info.slots[name]
        candidates.update(info.visible)
        if forward:
            forwarded.update(info.visible)
    bmis = {path: outputs["bmi/" + path].as_input() for path in spec.sources}
    # The scanner assigns units to modules later. All local names share
    # one target's artifact namespace, including its private partitions.
    local_slots = {bmi.short_path: bmi for bmi in bmis.values()}
    for name in spec.modules:
        if name in owners or name in stdlib.primaries:
            fail("{}: duplicate provider of {}".format(spec.label, name))
        owners[name] = spec.label
        slots[name] = local_slots
    if candidates:
        outputs["bindings"] = ctx.actions.declare_output("bindings.json").as_output()

    local = ctx.actions.dynamic_output_new(_discover(
        spec = spec, stdlib = stdlib, scans = scan_units(ctx.actions, spec),
        candidates = candidates, owners = owners, outputs = outputs,
    ))
    if candidates:
        local = ctx.actions.dynamic_output_new(_project_index(
            spec = spec, bindings = outputs["bindings"].as_input(), slots = slots, local = bmis,
            owners = owners, stdlib = stdlib,
        ))
    if not spec.modules:
        return None, local

    # Explicit index queries include all forwarded primaries. Ordinary
    # importers select the individual handles, including through a facade.
    index = local
    if forwarded:
        index = ctx.actions.dynamic_output_new(_publish_index(local = local, forwarded = forwarded))
    visible = dict(forwarded)
    for name in spec.modules:
        visible[name] = local
    info = CppModuleInfo(
        compiler = "gcc" if spec.gcc else "clang",
        index = index,
        visible = visible,
        owners = owners,
        slots = slots,
    )
    return info, local

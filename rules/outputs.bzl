"""Declare target outputs and native providers during analysis."""

load("@prelude//cxx:cxx_context.bzl", "get_cxx_toolchain_info")
load(":modules.bzl", "plan_modules")
load(":providers.bzl", "ModuleCompilationInfo", "ModuleSourceNode", "ModuleSources")

def module_outputs(ctx, spec, children):
    plan = ctx.actions.declare_output("graph.json")
    outputs = {"plan": plan.as_output()}
    deps = []
    forward = []
    graphs = []
    for dep, export in zip(children, spec.forward):
        info = dep.get(ModuleCompilationInfo)
        if info == None:
            continue
        label = str(dep.label.raw_target())
        deps.append(label)
        graphs.append(info.graph)
        if export:
            forward.append(label)
    entry = ModuleSourceNode(
        label = spec.label, sources = spec.sources, modules = spec.modules,
        module = spec.modules[0] if len(spec.modules) == 1 else "",
        deps = deps, exported_deps = forward, plan = plan,
    )
    graph = ctx.actions.tset(ModuleSources, value = entry, children = graphs)
    sub = {"plan": [DefaultInfo(default_output = plan)]}
    objects = {}
    gcno = []
    toolchain = get_cxx_toolchain_info(ctx)
    diagnostics = {}
    if not spec.gcc:
        for path in spec.sources:
            diag = ctx.actions.declare_output("__diagnostics__", path + ".diag.txt", has_content_based_path = False)
            outputs["check/" + path] = diag.as_output()
            diagnostics[path] = diag
    if toolchain.gcno_files:
        for path in spec.sources:
            note = ctx.actions.declare_output("units/" + path + ".gcno", has_content_based_path = False)
            outputs["gcno/" + path] = note.as_output()
            gcno.append(note)
    bmi_suffix = ".gcm" if spec.gcc else ".pcm"
    for kind, suffix in [("flags", ".rsp"), ("object", ".o"), ("bmi", bmi_suffix)]:
        units = {}
        for path in spec.sources:
            file = ctx.actions.declare_output("units/" + path + suffix, has_content_based_path = False)
            if kind == "object":
                objects[path] = file
            outputs[kind + "/" + path] = file.as_output()
            units[path] = [DefaultInfo(default_output = file)]
        sub[kind] = [DefaultInfo(sub_targets = units)]
    flags = {
        path: cmd_args(outputs["flags/" + path].as_input(), format = "@{}")
        for path in spec.sources
    }
    info, commands = plan_modules(ctx, spec, children, outputs)
    return struct(
        subtargets = sub, info = info, commands = commands, graph = graph,
        objects = objects, gcno = gcno, flags = flags, diagnostics = diagnostics,
    )

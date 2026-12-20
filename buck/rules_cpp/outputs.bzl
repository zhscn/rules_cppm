"""Declare target outputs and native providers during analysis."""

load("@prelude//cxx:cxx_context.bzl", "get_cxx_toolchain_info")
load(":modules.bzl", "plan_modules")
load(":providers.bzl", "CppModuleInfo", "ModuleSourceNode", "ModuleSources")

def _manifest(actions, graph, label, configuration, output):
    nodes = {node.label: node.manifest for node in graph.traverse()}
    actions.write_json(output, {
        "version": 1,
        "target": label,
        "configuration": configuration,
        "graph": nodes,
        "module": nodes[label]["module"],
        "sources": nodes[label]["sources"],
    }, absolute = True)
    return []

_write_manifest = dynamic_actions(
    impl = _manifest,
    attrs = {
        "graph": dynattrs.value(ModuleSources),
        "label": dynattrs.value(str),
        "configuration": dynattrs.value(str),
        "output": dynattrs.output(),
    },
)

def module_outputs(ctx, spec, children):
    plan = ctx.actions.declare_output("graph.json")
    outputs = {"plan": plan.as_output()}
    # Standard library modules have no project sources.
    deps = []
    forward = []
    graphs = []
    for dep, export in zip(children, spec.forward):
        graph = dep[CppModuleInfo].graph
        if graph == None:
            continue
        label = str(dep.label.raw_target())
        deps.append(label)
        graphs.append(graph)
        if export:
            forward.append(label)
    node = {"module": spec.owner, "sources": spec.sources, "deps": deps, "forward": forward}
    entry = ModuleSourceNode(label = spec.label, manifest = node, plan = plan)
    graph = ctx.actions.tset(ModuleSources, value = entry, children = graphs)
    sources = ctx.actions.declare_output("module-sources.json", has_content_based_path = False)
    ctx.actions.dynamic_output_new(_write_manifest(
        graph = graph, label = spec.label, configuration = str(ctx.label), output = sources.as_output(),
    ))
    sub = {
        "plan": [DefaultInfo(default_output = plan)],
        "module-sources": [DefaultInfo(default_output = sources, other_outputs = [graph.project_as_args("files")])],
    }
    objects = []
    gcno = []
    if get_cxx_toolchain_info(ctx).gcno_files:
        for path in spec.sources:
            note = ctx.actions.declare_output("units/" + path + ".gcno", has_content_based_path = False)
            outputs["gcno/" + path] = note.as_output()
            gcno.append(note)
    bmi_suffix = ".gcm" if spec.gcc else ".pcm"
    for kind, suffix in [("flags", ".rsp"), ("object", ".o"), ("bmi", bmi_suffix), ("prepare", "/compile_commands.json")]:
        units = {}
        for path in spec.sources:
            file = ctx.actions.declare_output("units/" + path + suffix, has_content_based_path = False)
            if kind == "object":
                objects.append(file)
            outputs[kind + "/" + path] = file.as_output()
            units[path] = [DefaultInfo(default_output = file)]
        sub[kind] = [DefaultInfo(sub_targets = units)]
    # A response file names BMIs as text. Keep each prepared command as a
    # hidden input so Prelude also materializes its generated sources and BMIs.
    flags = {
        path: cmd_args(
            outputs["flags/" + path].as_input(),
            format = "@{}",
            hidden = outputs["prepare/" + path].as_input(),
        )
        for path in spec.sources
    }
    index = plan_modules(ctx, spec, children, outputs)
    return struct(
        subtargets = sub, index = index, graph = graph,
        objects = objects, gcno = gcno, flags = flags,
    )

"""Declare target outputs, checks and native providers during analysis."""

load(":checks.bzl", "checks", "declare_lints")
load(":modules.bzl", "plan_modules")
load(":providers.bzl", "CppModuleInfo", "ModuleSources")

def _manifest(actions, graph, label, configuration, output):
    nodes = dict(graph.traverse())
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
    impact = ctx.actions.declare_output("impact.json")
    plan = ctx.actions.declare_output("graph.json")
    outputs = {"impact": impact.as_output(), "plan": plan.as_output()}
    # The standard library has no project sources. The source checker
    # recognizes std and std.compat, so these edges need no placeholder.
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
    graph = ctx.actions.tset(ModuleSources, value = (spec.label, node), children = graphs)
    sources = ctx.actions.declare_output("module-sources.json", has_content_based_path = False)
    ctx.actions.dynamic_output_new(_write_manifest(
        graph = graph, label = spec.label, configuration = str(ctx.label), output = sources.as_output(),
    ))
    sub = {
        "impact": [DefaultInfo(default_output = impact)],
        "plan": [DefaultInfo(default_output = plan)],
        "module-sources": [DefaultInfo(default_output = sources, other_outputs = [graph.project_as_args("files")])],
    }
    objects = []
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
    validations = []
    if ctx.attrs.module_checker:
        verdict = ctx.actions.declare_output("module-validation.json")
        ctx.actions.run(
            cmd_args(ctx.attrs.module_checker[RunInfo], "modules", "--advisory",
                     "--validation-output", verdict.as_output(), sources, hidden = graph.project_as_args("files")),
            category = "cpp_module_validation",
            local_only = True,
        )
        validations.append(ValidationSpec(name = "cpp_modules", validation_result = verdict))
        sub["module-check"] = [DefaultInfo(default_output = verdict)]
    lints = declare_lints(ctx, spec, outputs)
    index = plan_modules(ctx, spec, children, outputs)
    validations.extend(checks(ctx, spec, sub, outputs, lints))
    return struct(
        subtargets = sub, index = index, graph = graph,
        objects = objects, flags = flags, validations = validations,
    )

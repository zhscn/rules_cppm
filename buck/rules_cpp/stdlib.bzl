"""Build standard library modules with the configured driver's manifest."""

load("@prelude//:prelude_rule.bzl", "make_rule")
load("@prelude//cxx:cxx.bzl", library_spec = "cxx_library")
load("@prelude//cxx:cxx_context.bzl", "get_cxx_toolchain_info")
load(":artifacts.bzl", "CppModule", "gcc_mapper")
load(":native.bzl", "library")
load(":providers.bzl", "CppModuleInfo", "ModuleIndex")
load(":toolchain.bzl", "compiler_flags")

def _compile(actions, gcc, name, command, deps, obj, bmi):
    inputs = {}
    published = {}
    owners = {}
    for dep in deps:
        index = dep.providers[ModuleIndex]
        for key, module in index.primaries.items():
            inputs[key] = module.bmi
        published.update(index.primaries)
        owners.update(index.owners)
    if gcc:
        flags = cmd_args("-fmodules", gcc_mapper(actions, name, inputs, name, bmi), hidden = bmi)
    else:
        mappings = [cmd_args(artifact, format = "-fmodule-file=" + key + "={}") for key, artifact in inputs.items()]
        flags = cmd_args(mappings, cmd_args(bmi, format = "-fmodule-output={}"))
    actions.run(
        cmd_args(command, "--", flags, "-c", "-o", obj),
        category = "cpp_std", identifier = name,
    )
    owner = "rules_cpp//:" + name
    published[name] = CppModule(owner = owner, bmi = bmi.as_input(), inputs = inputs)
    owners[name] = owner
    return [ModuleIndex(primaries = published, owners = owners)]

_build = dynamic_actions(impl = _compile, attrs = {
    "gcc": dynattrs.value(bool),
    "name": dynattrs.value(str),
    "command": dynattrs.value(cmd_args),
    "deps": dynattrs.list(dynattrs.dynamic_value()),
    "obj": dynattrs.output(),
    "bmi": dynattrs.output(),
})

def _impl(ctx):
    name = ctx.label.name
    obj = ctx.actions.declare_output(name + ".o", has_content_based_path = False)
    compiler = get_cxx_toolchain_info(ctx).cxx_compiler_info
    gcc = compiler.compiler_type == "gcc"
    bmi = ctx.actions.declare_output(name + (".gcm" if gcc else ".pcm"), has_content_based_path = False)
    command = cmd_args("/usr/bin/python3", ctx.attrs._stdlib, compiler.compiler_type, name,
                       compiler.compiler, compiler_flags(compiler), "-fPIC")
    index = ctx.actions.dynamic_output_new(_build(
        gcc = gcc, name = name, command = command,
        deps = [dep[CppModuleInfo].index for dep in ctx.attrs.exported_deps],
        obj = obj.as_output(), bmi = bmi.as_output(),
    ))
    return library(ctx, [obj]) + [CppModuleInfo(compiler = compiler.compiler_type, index = index)]

standard_module = make_rule(library_spec, impl_override = _impl, extra_attrs = {
    "_stdlib": attrs.source(default = "rules_cpp//:stdlib.py"),
})

"""Build standard library modules with the configured driver's manifest."""

load("@prelude//:prelude_rule.bzl", "make_rule")
load("@prelude//cxx:cxx.bzl", library_spec = "cxx_library")
load("@prelude//cxx:cxx_context.bzl", "get_cxx_toolchain_info")
load("@prelude//python_bootstrap:toolchain.bzl", "PythonBootstrapToolchainInfo")
load(":artifacts.bzl", "CppModule", "gcc_mapper")
load(":native.bzl", "library")
load(":providers.bzl", "CppModuleInfo", "ModuleIndex")
load(":toolchain.bzl", "compiler_flags", "module_cache_upload")

def _compile(actions, gcc, name, command, deps, obj, bmi, gcno, allow_cache_upload):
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
    if gcno:
        flags.add(cmd_args(hidden = gcno))
    actions.run(
        cmd_args(command, "--", flags, "-c", "-o", obj),
        allow_cache_upload = allow_cache_upload,
        category = "cpp_std", identifier = name,
    )
    owner = "rules_cppm//:" + name
    published[name] = CppModule(owner = owner, bmi = bmi.as_input(), inputs = inputs)
    owners[name] = owner
    return [ModuleIndex(primaries = published, owners = owners)]

_build = dynamic_actions(impl = _compile, attrs = {
    "allow_cache_upload": dynattrs.value(bool | None),
    "gcc": dynattrs.value(bool),
    "name": dynattrs.value(str),
    "command": dynattrs.value(cmd_args),
    "deps": dynattrs.list(dynattrs.dynamic_value()),
    "gcno": dynattrs.option(dynattrs.output()),
    "obj": dynattrs.output(),
    "bmi": dynattrs.output(),
})

def _impl(ctx):
    name = ctx.label.name
    obj = ctx.actions.declare_output(name + ".o", has_content_based_path = False)
    toolchain = get_cxx_toolchain_info(ctx)
    gcno = ctx.actions.declare_output(name + ".gcno", has_content_based_path = False) if toolchain.gcno_files else None
    compiler = toolchain.cxx_compiler_info
    gcc = compiler.compiler_type == "gcc"
    bmi = ctx.actions.declare_output(name + (".gcm" if gcc else ".pcm"), has_content_based_path = False)
    python = ctx.attrs._python[PythonBootstrapToolchainInfo].interpreter
    command = cmd_args(python, "-B", ctx.attrs._stdlib, compiler.compiler_type, name,
                       compiler.compiler, compiler_flags(compiler), "-fPIC")
    index = ctx.actions.dynamic_output_new(_build(
        allow_cache_upload = module_cache_upload(ctx, compiler),
        gcc = gcc, name = name, command = command,
        deps = [dep[CppModuleInfo].index for dep in ctx.attrs.exported_deps],
        gcno = gcno.as_output() if gcno else None,
        obj = obj.as_output(), bmi = bmi.as_output(),
    ))
    return library(ctx, [obj], gcno = [gcno] if gcno else []) + [CppModuleInfo(compiler = compiler.compiler_type, index = index)]

standard_module = make_rule(library_spec, impl_override = _impl, extra_attrs = {
    "_python": attrs.toolchain_dep(
        default = "toolchains//:python_bootstrap", providers = [PythonBootstrapToolchainInfo], exec_group = DefaultExecGroup,
    ),
    "_stdlib": attrs.source(default = "rules_cppm//:stdlib.py"),
})

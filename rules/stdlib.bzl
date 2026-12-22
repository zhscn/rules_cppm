"""Declare standard BMIs in the target configuration, without native link inputs."""

load("@prelude//cxx:cxx_context.bzl", "get_cxx_toolchain_info")
load("@prelude//decls:toolchains_common.bzl", "toolchains_common")
load("@prelude//python_bootstrap:toolchain.bzl", "PythonBootstrapToolchainInfo")
load(":artifacts.bzl", "CppModule", "gcc_mapper")
load(":providers.bzl", "ModuleIndex")
load(":toolchain.bzl", "compiler_flags")

def _impl(ctx):
    name = ctx.label.name
    compiler = get_cxx_toolchain_info(ctx).cxx_compiler_info
    gcc = compiler.compiler_type == "gcc"
    python = ctx.attrs._python[PythonBootstrapToolchainInfo].interpreter
    modules = dict(ctx.attrs.base[ModuleIndex].primaries) if ctx.attrs.base else {}
    inputs = {key: entry.bmi for key, entry in modules.items()}
    bmi = ctx.actions.declare_output(name + (".gcm" if gcc else ".pcm"), has_content_based_path = False)
    command = cmd_args(python, "-B", ctx.attrs._stdlib, compiler.compiler_type, name,
                       compiler.compiler, compiler_flags(compiler), "-fPIC", "--")
    if gcc:
        mapper = gcc_mapper(ctx.actions, name, inputs, name, bmi.as_output())
        command.add("-fmodules", "-fmodule-only", "-c", mapper, cmd_args(hidden = bmi.as_output()))
    else:
        for key, artifact in inputs.items():
            command.add(cmd_args(artifact, format = "-fmodule-file=" + key + "={}"))
        command.add("--precompile", "-o", bmi.as_output())
    ctx.actions.run(
        command, category = "cpp_std", identifier = name,
        allow_cache_upload = compiler.allow_cache_upload,
    )
    modules[name] = CppModule(owner = str(ctx.label.raw_target()), bmi = bmi, inputs = inputs)
    return [
        DefaultInfo(default_output = bmi),
        ModuleIndex(primaries = modules, owners = {key: entry.owner for key, entry in modules.items()}),
    ]

standard_module = rule(
    impl = _impl,
    attrs = {
        "base": attrs.option(attrs.dep(providers = [ModuleIndex]), default = None),
        "_cxx_toolchain": toolchains_common.cxx(),
        "_python": toolchains_common.python_bootstrap(),
        "_stdlib": attrs.source(default = "rules_cppm//:stdlib.py"),
    },
)

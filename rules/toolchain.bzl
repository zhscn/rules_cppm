"""Tools and options for named modules."""

load("@prelude//decls:toolchains_common.bzl", "toolchains_common")
load("@prelude//python_bootstrap:toolchain.bzl", "PythonBootstrapToolchainInfo")
load("@prelude//utils:source_listing.bzl", "SourceListingInfo")

_MODULES = "toolchains//:modules"

ModuleTools = provider(fields = {
    "root": provider_field(str | Artifact),
    "experimental_non_cascading": provider_field(bool),
    "dep_processor": provider_field(RunInfo),
})

def clang_scanner(tools):
    return cmd_args(tools.root, format = "{}/bin/clang-scan-deps")

def module_cache_upload(ctx, compiler):
    # Preserve the execution platform default when neither layer selects a policy.
    override = ctx.attrs.allow_cache_upload
    return override if override != None else compiler.allow_cache_upload

def compiler_flags(info):
    """Keep the same preprocessor and compiler argument order as Prelude."""
    return cmd_args(info.preprocessor_flags or [], info.compiler_flags or [])

def toolchain_root(prefix, distribution):
    """Keep the entire SDK as an input, including files opened by the driver."""
    if (distribution == None) == (prefix == None):
        fail("Specify exactly one of prefix or distribution")
    if distribution == None:
        return prefix
    outputs = distribution[DefaultInfo].default_outputs
    if len(outputs) != 1:
        fail("{} must produce one LLVM installation directory".format(distribution.label))
    return outputs[0]

def _impl(ctx):
    a = ctx.attrs
    root = toolchain_root(a.prefix, a.distribution)

    python = a._python[PythonBootstrapToolchainInfo].interpreter
    files = a._tools[SourceListingInfo].sources
    processor = ctx.actions.copied_dir("dep_processor", {
        "depfile.py": a._depfile,
        "makefile_to_dep_file.py": files["makefile_to_dep_file.py"],
        "dep_file_utils.py": files["dep_file_utils.py"],
    })
    return [DefaultInfo(), ModuleTools(
        root = root,
        experimental_non_cascading = a.experimental_non_cascading,
        dep_processor = RunInfo(args = cmd_args(python, "-B", processor.project("depfile.py"), hidden = processor)),
    )]

module_toolchain = rule(
    impl = _impl,
    attrs = {
        "prefix": attrs.option(attrs.string(), default = None),
        "distribution": attrs.option(attrs.exec_dep(), default = None),
        "experimental_non_cascading": attrs.bool(default = False),
        "_tools": attrs.dep(default = "prelude//cxx/tools:source_listing"),
        "_python": toolchains_common.python_bootstrap(),
        "_depfile": attrs.source(default = "rules_cppm//:depfile.py"),
    },
    is_toolchain_rule = True,
)

def module_tools_dep(exec_group = None):
    return attrs.toolchain_dep(exec_group = exec_group, default = _MODULES, providers = [ModuleTools])

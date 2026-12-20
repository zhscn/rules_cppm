"""Tools and options for named modules."""

load("@prelude//configurations:rules.bzl", "config_setting")
load("@prelude//cxx:cxx_toolchain_types.bzl", "RuntimeDependencyHandling")
load("@prelude//utils:source_listing.bzl", "SourceListingInfo")

_MODULES = "toolchains//:modules"
INLINE_TESTS = _MODULES + "_tests"

ModuleTools = provider(fields = {
    "root": provider_field(str | Artifact),
    "scanner": provider_field(RunInfo),
    "runtime_dependency_handling": provider_field(str | None),
    "experimental_non_cascading": provider_field(bool),
    "dep_tools": provider_field(Artifact),
})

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

    def tool(name):
        return RunInfo(args = cmd_args(root, format = "{}/bin/" + name))

    files = a._tools[SourceListingInfo].sources
    processor = ctx.actions.copied_dir("dep_processor", {
        "depfile.py": a._depfile,
        "makefile_to_dep_file.py": files["makefile_to_dep_file.py"],
        "dep_file_utils.py": files["dep_file_utils.py"],
    })
    return [DefaultInfo(), ModuleTools(
        root = root,
        scanner = tool("clang-scan-deps"),
        runtime_dependency_handling = a.runtime_dependency_handling,
        experimental_non_cascading = a.experimental_non_cascading,
        dep_tools = processor,
    )]

_module_toolchain = rule(
    impl = _impl,
    attrs = {
        "prefix": attrs.option(attrs.string(), default = None),
        "distribution": attrs.option(attrs.exec_dep(), default = None),
        "runtime_dependency_handling": attrs.option(attrs.enum(RuntimeDependencyHandling.values()), default = None),
        "experimental_non_cascading": attrs.bool(default = False),
        "_tools": attrs.dep(default = "prelude//cxx/tools:source_listing"),
        "_depfile": attrs.source(default = "rules_cpp//:depfile.py"),
    },
    is_toolchain_rule = True,
)

def module_toolchain(name, *, test_constraints = [], visibility = ["PUBLIC"], **kwargs):
    """Register module tools and the condition for discovering inline tests."""
    _module_toolchain(name = name, visibility = visibility, **kwargs)
    # Buck2 resolves tests and target compatibility before toolchain analysis.
    # Both the module and its runner must match the same configuration.
    config_setting(name = name + "_tests", constraint_values = test_constraints, visibility = visibility)

def module_tools_dep(exec_group = None):
    return attrs.toolchain_dep(exec_group = exec_group, default = _MODULES, providers = [ModuleTools])

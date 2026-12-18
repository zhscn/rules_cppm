"""Hand declared objects to Prelude before P1689 has determined the BMI graph."""

load("@prelude//:prelude_rule.bzl", "make_rule")
load("@prelude//cxx:comp_db.bzl", "create_compilation_database", "make_compilation_db_info")
load("@prelude//cxx:compile.bzl", "cxx_objects_sub_targets")
load("@prelude//cxx:compile_types.bzl", "CxxCompileOutput", "CxxSrcCompileCommand")
load("@prelude//cxx:cxx.bzl", binary_spec = "cxx_binary", library_spec = "cxx_library")
load("@prelude//cxx:cxx_context.bzl", "get_cxx_platform_info", "get_cxx_toolchain_info")
load("@prelude//cxx:cxx_executable.bzl", "cxx_executable")
load("@prelude//cxx:cxx_library.bzl", "cxx_library_parameterized")
load("@prelude//cxx:cxx_library_utility.bzl", "cxx_attr_use_content_based_paths")
load("@prelude//cxx:cxx_sources.bzl", "get_srcs_with_flags")
load("@prelude//cxx:cxx_toolchain_types.bzl", "RuntimeDependencyHandling")
load("@prelude//cxx:cxx_types.bzl", "CxxRuleAdditionalParams", "CxxRuleConstructorParams", "CxxRuleProviderParams", "CxxRuleSubTargetParams")
load("@prelude//cxx:cxx_utility.bzl", "cxx_attrs_get_allow_cache_upload")
load("@prelude//cxx:headers.bzl", "cxx_get_regular_cxx_headers_layout")
load("@prelude//decls:common.bzl", "buck")
load("@prelude//linking:link_info.bzl", "CxxSanitizerRuntimeInfo", "LinkCommandDebugOutputInfo")
load("@prelude//linking:types.bzl", "LinkPreference")
load("@prelude//test:inject_test_run_info.bzl", "inject_test_run_info")
load(":compile.bzl", "module_inputs")
load(":outputs.bzl", "module_outputs")
load(":providers.bzl", "CppModuleInfo")
load(":toolchain.bzl", "ModuleTools", "module_tools_dep")

_TestObjects = provider(fields = {"objects": provider_field(list[Artifact])})

def _objects(objects):
    outputs = [CxxCompileOutput(object = obj) for obj in objects]
    return [DefaultInfo(sub_targets = cxx_objects_sub_targets(outputs))]

def _native_params(ctx, objects, **kwargs):
    toolchain = get_cxx_toolchain_info(ctx)
    return CxxRuleConstructorParams(
        headers_layout = cxx_get_regular_cxx_headers_layout(ctx),
        error_handler = toolchain.cxx_error_handler,
        extra_dwp_flags = ctx.attrs.extra_dwp_flags,
        separate_debug_info = ctx.attrs.separate_debug_info,
        use_content_based_paths = cxx_attr_use_content_based_paths(ctx),
        allow_cache_upload = cxx_attrs_get_allow_cache_upload(ctx.attrs, toolchain.cxx_compiler_info.allow_cache_upload),
        extra_link_input = objects,
        _cxx_toolchain = ctx.attrs._cxx_toolchain,
        **kwargs
    )

def library(ctx, objects, subtargets = {}):
    params = _native_params(
        ctx, objects,
        rule_type = "cxx_library",
        supports_stripping = ctx.attrs.supports_stripping,
        srcs = [],
        additional = CxxRuleAdditionalParams(subtargets = dict(subtargets, objects = _objects(objects))),
        generate_sub_targets = CxxRuleSubTargetParams(compilation_database = False),
        generate_providers = CxxRuleProviderParams(compilation_database = False),
    )
    return cxx_library_parameterized(ctx, params).providers

def _executable(ctx, objects, subtargets = {}, runner = False):
    toolchain = get_cxx_toolchain_info(ctx)
    runtime = ctx.attrs.runtime_dependency_handling or ctx.attrs._tools[ModuleTools].runtime_dependency_handling
    params = _native_params(
        ctx, objects,
        rule_type = "cxx_test" if runner else "cxx_binary",
        executable_name = ctx.attrs.executable_name,
        exe_allow_cache_upload = cxx_attrs_get_allow_cache_upload(ctx.attrs),
        force_remote_link_if_capable = ctx.attrs.link_execution_preference == "remote",
        link_preference = LinkPreference(ctx.attrs.link_preference),
        prefer_stripped_objects = ctx.attrs.prefer_stripped_objects,
        srcs = get_srcs_with_flags(ctx) if runner else [],
        compiler_flags = ctx.attrs.compiler_flags if runner else [],
        runtime_dependency_handling = RuntimeDependencyHandling(runtime) if runtime else toolchain.runtime_dependency_handling,
    )
    exe = cxx_executable(ctx, params, is_cxx_test = runner)
    run = cmd_args(exe.binary, hidden = exe.runtime_files)
    debug = exe.external_debug_info_artifacts if toolchain.materialize_external_debug_info else []
    sub = dict(exe.sub_targets, **subtargets)
    if not runner:
        sub["objects"] = _objects(objects)
    providers = [
        DefaultInfo(default_output = exe.binary, other_outputs = exe.runtime_files + debug, sub_targets = sub),
        exe.dist_info,
    ]
    if runner:
        test = ExternalRunnerTestInfo(type = "custom", command = [run], labels = ctx.attrs.labels)
        providers.extend(inject_test_run_info(ctx, test))
        providers.append(exe.compilation_db)
    else:
        providers.append(RunInfo(args = run))
    if exe.link_command_debug_output:
        providers.append(LinkCommandDebugOutputInfo(debug_outputs = [exe.link_command_debug_output]))
    if exe.sanitizer_runtime_files:
        providers.append(CxxSanitizerRuntimeInfo(runtime_files = exe.sanitizer_runtime_files))
    if exe.xplugins_debug_artifacts_info:
        providers.append(exe.xplugins_debug_artifacts_info)
    if exe.validation_specs:
        providers.append(ValidationInfo(validations = exe.validation_specs))
    return providers

def _database_entries(cc, local, sources, flags):
    return [
        CxxSrcCompileCommand(
            src = src,
            cxx_compile_cmd = cc,
            args = [local, flags[path], "-c", src],
            uses_content_based_paths = False,
            weight = 1,
        )
        for path, src in sources.items()
    ]

def _impl(ctx):
    owner = ctx.attrs.module
    exported = ctx.attrs.exported_deps if owner else []
    deps = ctx.attrs.deps + exported
    children = [d for d in deps if CppModuleInfo in d]
    backend = get_cxx_toolchain_info(ctx).cxx_compiler_info.compiler_type
    for dep in children:
        producer = dep[CppModuleInfo].compiler
        if producer != backend:
            fail("{}: cannot import {} modules into {}".format(ctx.label, producer, backend))
    forwarded = {d.label: True for d in exported}
    spec, cc, local = module_inputs(ctx, ctx.attrs._tools[ModuleTools], deps, [d.label in forwarded for d in children])
    outputs = module_outputs(ctx, spec, children)
    entries = _database_entries(cc, local, spec.sources, outputs.flags)
    # A module target has no separate header commands.
    database = create_compilation_database(ctx, entries, "module-commands")
    subtargets = dict(outputs.subtargets)
    subtargets["compilation-database"] = [database]
    subtargets["full-compilation-database"] = [database]
    if owner:
        providers = library(ctx, outputs.objects, subtargets)
        providers.append(CppModuleInfo(compiler = backend, index = outputs.index, graph = outputs.graph))
        if ctx.attrs.section:
            providers.append(_TestObjects(objects = outputs.objects))
    else:
        providers = _executable(ctx, outputs.objects, subtargets)
    providers.append(make_compilation_db_info(entries, [], get_cxx_toolchain_info(ctx), get_cxx_platform_info(ctx)))
    validations = list(outputs.validations)
    remaining = []
    for item in providers:
        if isinstance(item, ValidationInfo):
            validations.extend(item.validations)
        else:
            remaining.append(item)
    return remaining + [ValidationInfo(validations = validations)]

def _test_impl(ctx):
    return _executable(ctx, ctx.attrs.subject[_TestObjects].objects, runner = True)

_attrs = {
    "units": attrs.list(attrs.source()),
    "unit_headers": attrs.list(attrs.source()),
    "module": attrs.string(default = ""),
    "section": attrs.string(default = ""),
    "lint_config": attrs.option(attrs.source(), default = None),
    "format_config": attrs.option(attrs.source(), default = None),
    "module_checker": attrs.option(attrs.exec_dep(providers = [RunInfo], exec_group = DefaultExecGroup), default = None),
    "_tools": module_tools_dep(DefaultExecGroup),
    "_checks": attrs.source(default = "rules_cpp//:checks.py"),
    "_test_header": attrs.source(default = "rules_cpp//test:test.h"),
}

module_library = make_rule(library_spec, extra_attrs = _attrs, impl_override = _impl)
module_binary = make_rule(binary_spec, extra_attrs = _attrs, impl_override = _impl)
module_test = make_rule(
    binary_spec,
    extra_attrs = buck.inject_test_env_arg() | {
        "subject": attrs.dep(providers = [_TestObjects]),
        "_tools": module_tools_dep(DefaultExecGroup),
    },
    impl_override = _test_impl,
)

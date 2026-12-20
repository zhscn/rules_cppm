"""Hand declared objects to Prelude before P1689 has determined the BMI graph."""

load("@prelude//:artifact_tset.bzl", "make_artifact_tset")
load("@prelude//:prelude_rule.bzl", "make_rule")
load("@prelude//cxx:comp_db.bzl", "create_compilation_database", "make_compilation_db_info")
load("@prelude//cxx:compile.bzl", "cxx_objects_sub_targets")
load("@prelude//cxx:compile_types.bzl", "CxxCompileOutput", "CxxSrcCompileCommand")
load("@prelude//cxx:cxx.bzl", binary_spec = "cxx_binary", library_spec = "cxx_library", test_spec = "cxx_test")
load("@prelude//cxx:cxx_context.bzl", "get_cxx_platform_info", "get_cxx_toolchain_info")
load("@prelude//cxx:cxx_executable.bzl", "cxx_executable")
load("@prelude//cxx:cxx_flags.bzl", "cxx_attr_flags")
load("@prelude//cxx:cxx_library.bzl", "cxx_library_parameterized")
load("@prelude//cxx:cxx_library_utility.bzl", "cxx_attr_use_content_based_paths")
load("@prelude//cxx:cxx_sources.bzl", "get_srcs_with_flags")
load("@prelude//cxx:cxx_toolchain_types.bzl", "RuntimeDependencyHandling")
load("@prelude//cxx:cxx_types.bzl", "CxxRuleAdditionalParams", "CxxRuleConstructorParams", "CxxRuleProviderParams", "CxxRuleSubTargetParams")
load("@prelude//cxx:cxx_utility.bzl", "cxx_attrs_get_allow_cache_upload")
load("@prelude//cxx:debug.bzl", "SplitDebugMode")
load("@prelude//cxx:gcno.bzl", "GcnoFilesInfo")
load("@prelude//cxx:headers.bzl", "cxx_get_regular_cxx_headers_layout")
load("@prelude//linking:link_info.bzl", "CxxSanitizerRuntimeInfo", "LibOutputStyle", "LinkArgs", "LinkCommandDebugOutputInfo")
load("@prelude//linking:types.bzl", "LinkPreference")
load("@prelude//python:manifest.bzl", "create_manifest_for_entries")
load("@prelude//test:inject_test_run_info.bzl", "inject_test_run_info")
load("@prelude//tests:re_utils.bzl", "get_re_executors_from_props")
load("@prelude//unix:providers.bzl", "UnixEnv", "create_unix_env_info")
load(":compile.bzl", "module_inputs")
load(":outputs.bzl", "module_outputs")
load(":providers.bzl", "CppModuleInfo", "ModuleCompilationInfo")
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
        cxx_flags = cxx_attr_flags(ctx),
        extra_link_input = objects,
        extra_link_input_has_external_debug_info = toolchain.split_debug_mode == SplitDebugMode("single"),
        _cxx_toolchain = ctx.attrs._cxx_toolchain,
        **kwargs
    )

def _gcno_manifest(ctx, notes):
    manifest = ctx.actions.write("gcno.list", cmd_args(notes, delimiter = "\n"), with_inputs = True)
    return [DefaultInfo(default_output = manifest)]

def _style_outputs(style, _ctx, output):
    if style == LibOutputStyle("shared_lib") and output != None and output.dwp != None:
        return ({"dwp": [DefaultInfo(default_output = output.dwp)]}, [])
    return ({}, [])

def library(ctx, objects, subtargets = {}, gcno = []):
    sub = dict(subtargets, objects = _objects(objects))
    if gcno:
        sub["gcno"] = _gcno_manifest(ctx, gcno)
    # Static links need the original single-DWARF objects even with a normal archive.
    debug = []
    if get_cxx_toolchain_info(ctx).split_debug_mode == SplitDebugMode("single"):
        debug.append(make_artifact_tset(ctx.actions, label = ctx.label, artifacts = objects))
    params = _native_params(
        ctx, objects,
        rule_type = "cxx_library",
        supports_stripping = ctx.attrs.supports_stripping,
        srcs = [],
        additional = CxxRuleAdditionalParams(subtargets = sub, static_external_debug_info = debug),
        output_style_sub_targets_and_providers_factory = _style_outputs,
        generate_sub_targets = CxxRuleSubTargetParams(compilation_database = False),
        generate_providers = CxxRuleProviderParams(compilation_database = False, third_party_build = True),
    )
    providers = cxx_library_parameterized(ctx, params).providers
    if gcno:
        # Prelude has already merged notes from deps and exported_deps.
        for i, info in enumerate(providers):
            if isinstance(info, GcnoFilesInfo):
                providers[i] = GcnoFilesInfo(gcno_files = dedupe(info.gcno_files + gcno))
                break
    return providers

def _executable(ctx, objects, subtargets = {}, runner = False, gcno = []):
    toolchain = get_cxx_toolchain_info(ctx)
    runtime = ctx.attrs.runtime_dependency_handling or ctx.attrs._tools[ModuleTools].runtime_dependency_handling
    params = _native_params(
        ctx, objects,
        rule_type = "cxx_test" if runner else "cxx_binary",
        executable_name = ctx.attrs.executable_name,
        # The pinned executable constructor appends extra_link_args after dependencies.
        extra_link_args = [LinkArgs(flags = cmd_args(ctx.attrs.post_linker_flags))] if ctx.attrs.post_linker_flags else [],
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
    notes = dedupe(exe.gcno_files + gcno)
    if notes:
        sub["gcno"] = _gcno_manifest(ctx, notes)
    providers = [
        DefaultInfo(default_output = exe.binary, other_outputs = exe.runtime_files + debug, sub_targets = sub),
        exe.dist_info,
    ]
    if notes:
        providers.append(GcnoFilesInfo(gcno_files = notes))
    if runner:
        executors = get_re_executors_from_props(ctx)
        test = ExternalRunnerTestInfo(
            type = "custom",
            command = [run] + ctx.attrs.args,
            env = ctx.attrs.env,
            labels = ctx.attrs.labels,
            contacts = ctx.attrs.contacts,
            default_executor = executors.default_executor,
            executor_overrides = executors.executor_overrides,
            # A Git cell may have no materialized working directory on this host.
            run_from_project_root = True,
            use_project_relative_paths = executors.use_project_relative_paths,
            supports_test_execution_caching = ctx.attrs.supports_test_execution_caching,
        )
        providers.extend(inject_test_run_info(ctx, test))
        providers.append(exe.compilation_db)
    else:
        providers.append(RunInfo(args = run))
        manifest = create_manifest_for_entries(ctx = ctx, name = "unix_env", entries = [(ctx.label.name, exe.binary, "")])
        providers.append(create_unix_env_info(
            actions = ctx.actions,
            env = UnixEnv(label = ctx.label, binaries = [manifest]),
        ))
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
        providers = library(ctx, outputs.objects, subtargets, gcno = outputs.gcno)
        providers.append(CppModuleInfo(compiler = backend, index = outputs.index, graph = outputs.graph))
        if ctx.attrs.section:
            providers.append(_TestObjects(objects = outputs.objects))
    else:
        providers = _executable(ctx, outputs.objects, subtargets, gcno = outputs.gcno)
    providers.append(make_compilation_db_info(entries, [], get_cxx_toolchain_info(ctx), get_cxx_platform_info(ctx)))
    providers.append(ModuleCompilationInfo(
        commands = outputs.index, headers = ctx.attrs.unit_headers, graph = outputs.graph,
    ))
    return providers

def _test_impl(ctx):
    subject = ctx.attrs.subject
    notes = subject[GcnoFilesInfo].gcno_files if GcnoFilesInfo in subject else []
    return _executable(ctx, subject[_TestObjects].objects, runner = True, gcno = notes)

_attrs = {
    "units": attrs.list(attrs.source()),
    "unit_headers": attrs.list(attrs.source()),
    "module": attrs.string(default = ""),
    "section": attrs.string(default = ""),
    "_tools": module_tools_dep(DefaultExecGroup),
    "_test_header": attrs.source(default = "rules_cpp//test:test.h"),
}

module_library = make_rule(library_spec, extra_attrs = _attrs, impl_override = _impl)
module_binary = make_rule(binary_spec, extra_attrs = _attrs, impl_override = _impl)
module_test = make_rule(
    test_spec,
    extra_attrs = {
        "subject": attrs.dep(providers = [_TestObjects]),
        "_tools": module_tools_dep(DefaultExecGroup),
    },
    impl_override = _test_impl,
)

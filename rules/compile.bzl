"""Extend the native C++ command with the module mappings from P1689."""

load("@prelude//cxx:compile_types.bzl", "HeadersDepFiles")
load("@prelude//cxx:compile.bzl", "create_compile_cmds")
load("@prelude//cxx:cxx_context.bzl", "get_cxx_toolchain_info")
load("@prelude//cxx:cxx_flags.bzl", "cxx_attr_flags")
load("@prelude//cxx:cxx_sources.bzl", "CxxSrcWithFlags")
load("@prelude//cxx:cxx_types.bzl", "CxxRuleConstructorParams")
load("@prelude//cxx:headers.bzl", "add_headers_dep_files", "cxx_get_regular_cxx_headers_layout")
load("@prelude//cxx:preprocessor.bzl", "cxx_inherited_preprocessor_infos")
load(":artifacts.bzl", "CppModule", "gcc_mapper", "import_inputs")
load(":build_types.bzl", "BuildInputs")
load(":toolchain.bzl", "clang_scanner", "module_cache_upload")

def module_inputs(ctx, tools, deps, forward):
    sources = {file.short_path: file for file in ctx.attrs.units}
    if not sources or len(sources) != len(ctx.attrs.units):
        fail("{}: expected C++ sources with unique package-relative paths".format(ctx.label))
    owner = ctx.attrs.module
    # Prelude chooses a language by extension. A .cppm-only target needs
    # a C++ extension to request the command template. No stub is compiled.
    ordinary = [s for s in sources.values() if s.extension in [".cc", ".cpp", ".cxx"]]
    model = ordinary[0] if ordinary else ctx.actions.write("language.cc", "")
    params = CxxRuleConstructorParams(
        rule_type = "cxx_library" if owner else "cxx_binary",
        headers_layout = cxx_get_regular_cxx_headers_layout(ctx),
        srcs = [CxxSrcWithFlags(file = model)],
        compiler_flags = ctx.attrs.compiler_flags,
        preprocessor_flags = ctx.attrs.preprocessor_flags,
        lang_compiler_flags = ctx.attrs.lang_compiler_flags,
        lang_preprocessor_flags = ctx.attrs.lang_preprocessor_flags,
        cxx_flags = cxx_attr_flags(ctx),
        _cxx_toolchain = ctx.attrs._cxx_toolchain,
    )
    toolchain = get_cxx_toolchain_info(ctx)
    cc = create_compile_cmds(
        ctx.actions, ctx.label, toolchain, params, [],
        cxx_inherited_preprocessor_infos(deps), False, filename_prefix = "named/",
    ).src_compile_cmds[0].cxx_compile_cmd
    tracking = cc.headers_dep_files
    gcc = cc.compiler_type == "gcc"
    if not gcc and cc.compiler_type != "clang":
        fail("Named modules require GCC or Clang")
    if not tracking or tracking.dep_tracking_mode.value != "makefile":
        fail("Named modules require makefile header depfiles")
    # A local compiler can read undeclared files. Keep Prelude's tags and flag
    # factory, checking the resulting paths against Buck's action metadata.
    tracking = HeadersDepFiles(
        tag = tracking.tag,
        dep_tracking_mode = tracking.dep_tracking_mode,
        mk_flags = tracking.mk_flags,
        processor = cmd_args(tools.dep_processor),
    )
    # Track membership as well as individual reads for __has_include.
    headers = ctx.attrs.unit_headers
    names = ctx.actions.write("header-inputs", cmd_args(headers))
    local = cmd_args(hidden = [names, tracking.tag.tag_inputs(cmd_args(headers))])
    if gcc:
        # P1689 tracks module edges. Make depfiles must contain only textual inputs.
        local.add("-fmodules", "-Mno-modules")
    if owner:
        local.add("-fPIC")
    spec = BuildInputs(
        allow_cache_upload = module_cache_upload(ctx, toolchain.cxx_compiler_info),
        label = str(ctx.label.raw_target()),
        tc = tools,
        gcc = gcc,
        owner = owner,
        forward = forward,
        sources = sources,
        command = cmd_args(cc.base_compile_cmd, cc.argsfile.cmd_form, local),
        editor = cmd_args(cc.base_compile_cmd, cc.argsfile.args_without_file_prefix_args, local),
        tracking = tracking,
        stderr_to_file = toolchain.internal_tools.stderr_to_file,
    )
    return spec, cc, local

def _run(actions, spec, path, category, cmd, diagnostics = None):
    tags = {}
    cmd = add_headers_dep_files(actions, cmd, spec.tracking, spec.sources[path], category + "/" + path, tags)
    if diagnostics != None:
        cmd = cmd_args(spec.stderr_to_file, cmd_args(diagnostics, format = "--out={}"), cmd)
    actions.run(
        cmd, category = category, identifier = spec.label + " " + path,
        dep_files = tags,
        allow_cache_upload = spec.allow_cache_upload,
        metadata_env_var = "CPP_INPUTS",
        metadata_path = "metadata/" + category + "/" + path + ".json",
    )

def scan_units(actions, spec):
    scans = {}
    for path, src in spec.sources.items():
        scan = actions.declare_output("scans/" + path + ".json")
        if spec.gcc:
            # Before the import graph is known, keep textual includes independent
            # of any header units left in the workspace's gcm.cache.
            cmd = cmd_args(spec.command, "-fmodule-mapper=|@g++-mapper-server -r /dev/null",
                           "-x", "c++", "-E", "-fdeps-format=p1689r5",
                           cmd_args(scan.as_output(), format = "-fdeps-file={}"),
                           "-fdeps-target=" + path + ".o", src, "-o", "/dev/null")
        else:
            cmd = cmd_args(clang_scanner(spec.tc), "-format=p1689", "-o", scan.as_output(), "--",
                           spec.command, "-x", "c++", "-c", src, "-o", path + ".o")
        _run(actions, spec, path, "cpp_scan", cmd)
        scans[path] = scan
    return scans

def module_flags(actions, spec, path, name, bmi, inputs, direct = None):
    if spec.gcc:
        mapper = gcc_mapper(actions, path, inputs, name, bmi)
        return cmd_args("-x", "c++", mapper)
    flags = cmd_args("-x", "c++-module" if bmi else "c++")
    for key, pcm in inputs.items():
        arg = cmd_args(pcm, format = "-fmodule-file=" + key + "={}")
        if direct != None and key not in direct:
            arg = spec.tracking.tag.tag_inputs(arg)
        flags.add(arg)
    return flags

def compile_unit(actions, spec, modules, path, unit, imported, outputs):
    # GCC emits a CMI for every partition, even without an importer.
    emit = unit.interface or imported or (spec.gcc and unit.name != None)
    inputs = import_inputs(spec.label + "/" + path, unit.imports, modules)
    src = spec.sources[path]
    bmi = outputs["bmi/" + path]
    interface = bmi.as_input() if emit else None
    editor = module_flags(actions, spec, path, unit.name, interface, inputs)
    extra = editor
    if not spec.gcc and spec.tc.experimental_non_cascading:
        extra = module_flags(actions, spec, path, unit.name, interface, inputs, unit.imports)
    # A response file contains paths as text. Bind the imported BMIs to its
    # producer so Prelude can request a usable compilation database on a cold build.
    flags = outputs["flags/" + path]
    contents = cmd_args(editor, quote = "shell")
    if inputs or spec.gcc:
        rsp, _ = actions.write("args/" + path + ".rsp", contents, allow_args = True)
        actions.run(
            cmd_args("/bin/cp", rsp, flags, hidden = editor),
            category = "cpp_module_flags", identifier = path, local_only = True,
        )
    else:
        actions.write(flags, contents, allow_args = True)
    if not spec.gcc:
        # Bind imported BMIs directly so a changed BMI invalidates its consumers.
        check = cmd_args(spec.command, editor, "-fsyntax-only", src)
        _run(actions, spec, path, "check", check, diagnostics = outputs["check/" + path])
    cmd = cmd_args(spec.command, extra, "-c", src, "-o", outputs["object/" + path])
    if emit:
        if spec.gcc:
            cmd.add(cmd_args(hidden = bmi))
        else:
            cmd.add(cmd_args(bmi, format = "-fmodule-output={}"))
        modules[unit.name] = CppModule(owner = spec.label + "/" + path, bmi = bmi.as_input(), inputs = inputs)
    else:
        # Buck requires a binding even for subtargets that are never requested.
        actions.run(
            cmd_args("/bin/sh", "-c", 'echo "$1 does not emit a BMI. See the plan subtarget." >&2; exit 1', "bmi", path, bmi),
            category = "cpp_no_bmi", identifier = path, local_only = True,
        )
    if "gcno/" + path in outputs:
        cmd.add(cmd_args(hidden = outputs["gcno/" + path]))
    _run(actions, spec, path, "cpp_compile", cmd)
    reason = "no-provider"
    if unit.interface:
        reason = "interface"
    elif imported:
        reason = "imported-partition"
    elif unit.name:
        reason = "gcc-partition" if spec.gcc else "unused-partition"
    plan = {
        "provides": unit.name, "bmi": emit, "imports": unit.imports, "inputs": inputs.keys(),
        "indirect": [name for name in inputs if name not in unit.imports],
        "providers": {name: modules[name].owner for name in unit.imports},
        "reason": reason,
    }
    return plan, cmd_args(spec.editor, editor, "-c", src), inputs

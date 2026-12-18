"""Build install trees with a Bash script or an installable CMake project."""

load("@prelude//cxx:cxx_context.bzl", "get_cxx_toolchain_info")
load("@prelude//decls:toolchains_common.bzl", "toolchains_common")
load("@prelude//transitions:constraint_overrides.bzl", "constraint_overrides")
load("//buck/config:defs.bzl", "cpp_aliases")
load("@rules_cpp//:toolchain.bzl", "compiler_flags")
load(":toolchain.bzl", "RecipeSettings")
load(":sdk.bzl", "InstalledPackageInfo", "SdkPrefixes", "sdk_directory", "sdk_path")

def _toolchain(ctx):
    tc = ctx.attrs._tc[RecipeSettings]
    cxx = get_cxx_toolchain_info(ctx)
    linker = cxx.linker_info
    if tc.target_triple and not tc.sysroot:
        fail("External dependencies with an explicit target triple require a matching sysroot")

    def utility(name, fallback):
        # CxxToolsInfo leaves nm and ranlib on PATH.
        if isinstance(tc.prefix, Artifact):
            return cmd_args(tc.prefix, format = "{}/bin/llvm-" + name)
        return cmd_args(fallback)

    extra = ["-fPIC"] if ctx.attrs.pic else []
    return {
        "prefix": tc.prefix,
        "tools": {
            "CC": cmd_args(cxx.c_compiler_info.compiler),
            "CXX": cmd_args(cxx.cxx_compiler_info.compiler),
            "AR": cmd_args(linker.archiver),
            "NM": utility("nm", cxx.binary_utilities_info.nm),
            "RANLIB": utility("ranlib", cxx.binary_utilities_info.ranlib),
        },
        "standard": tc.standard,
        "target": tc.target_triple,
        "sysroot": tc.sysroot,
        # Fastbuild keeps assertions enabled. Projects using their own CMake
        # build types can supply those names directly.
        "mode": {"dbg": "Debug", "fastbuild": "Debug", "opt": "Release"}.get(tc.compilation_mode, tc.compilation_mode),
        "cflags": cmd_args(compiler_flags(cxx.c_compiler_info), extra),
        "cxxflags": cmd_args(compiler_flags(cxx.cxx_compiler_info), extra),
        "ldflags": cmd_args(linker.linker_flags or [], linker.post_linker_flags or []),
    }

# Apply policy before resolving the toolchain, select() and the recipe's
# dependencies. Runtime and ABI constraints always come from the consumer.
_POLICY = ["dbg", "opt", "fastbuild", "no_sanitize", "no_lto", "thin_lto", "full_lto", "no_tests"]

def _configure_build(platform, refs, attrs):
    if not attrs.build_modifiers:
        return platform
    return constraint_overrides.apply(
        platform,
        constraints = [getattr(refs, name)[ConstraintValueInfo] for name in attrs.build_modifiers],
    )

_aliases = cpp_aliases()
_build_transition = transition(
    impl = _configure_build,
    attrs = ["build_modifiers"],
    refs = {name: getattr(_aliases, name) for name in _POLICY},
)

def _recipe(ctx):
    if ctx.attrs.jobs < 1:
        fail("{}: jobs must be positive".format(ctx.label))
    children = []
    for dep in ctx.attrs.needs.values():
        if isinstance(dep, Dependency) and InstalledPackageInfo in dep:
            children.append(dep[InstalledPackageInfo].prefixes)
        else:
            children.append(ctx.actions.tset(SdkPrefixes, value = sdk_directory(ctx.label, dep)))
    search = ctx.actions.tset(SdkPrefixes, children = children)
    settings = _toolchain(ctx)
    settings.update({
        "cmake": ctx.attrs.cmake,
        "ninja": ctx.attrs.ninja,
        "jobs": ctx.attrs.jobs,
        "pic": ctx.attrs.pic,
        "src": ctx.attrs.src,
        "script": ctx.attrs.script,
        "args": ctx.attrs.args,
        "env": ctx.attrs.env,
        "needs": {name: sdk_directory(ctx.label, dep) for name, dep in ctx.attrs.needs.items()},
    })
    prefix = ctx.actions.declare_output("prefix", dir = True, has_content_based_path = True)
    sub_targets = {path: [DefaultInfo(default_output = sdk_path(prefix, path))] for path in ctx.attrs.sub_targets}
    env = {}
    if ctx.attrs.report:
        name = ctx.attrs.report
        if name in sub_targets or "/" in name or name in [".", ".."]:
            fail("{}: invalid or conflicting report name {}".format(ctx.label, name))
        report = ctx.actions.declare_output("reports/" + name + ".json", has_content_based_path = True)
        env["CMK_REPORT"] = report.as_output()
        sub_targets[name] = [DefaultInfo(default_output = report)]

    request = ctx.actions.write_json("recipe.json", settings, with_inputs = True)
    ctx.actions.run(
        cmd_args(
            "/usr/bin/python3", "-B", ctx.attrs._recipe, request, prefix.as_output(),
            search.project_as_args("paths", ordering = "bfs"),
            hidden = ctx.attrs.extra_inputs,
        ),
        env = env,
        category = "cpp_recipe",
        local_only = True,
        weight = ctx.attrs.jobs,
    )
    return [
        DefaultInfo(default_output = prefix, sub_targets = sub_targets),
        InstalledPackageInfo(
            prefixes = ctx.actions.tset(SdkPrefixes, value = prefix, children = children),
        ),
    ]

cpp_recipe = rule(
    impl = _recipe,
    cfg = _build_transition,
    attrs = {
        "_tc": attrs.toolchain_dep(default = "toolchains//:recipes", providers = [RecipeSettings]),
        "_cxx_toolchain": toolchains_common.cxx(),
        "_recipe": attrs.source(default = "//buck/recipes:recipe.py"),
        "script": attrs.source(),
        "src": attrs.option(attrs.source(allow_directory = True), default = None),
        "args": attrs.list(attrs.string(), default = []),
        "env": attrs.dict(attrs.string(), attrs.string(), default = {}),
        "extra_inputs": attrs.list(attrs.source(allow_directory = True), default = []),
        "needs": attrs.dict(attrs.string(), attrs.one_of(attrs.dep(), attrs.source(allow_directory = True)), default = {}),
        "sub_targets": attrs.list(attrs.string(), default = []),
        "report": attrs.option(attrs.string(), default = None),
        "build_modifiers": attrs.list(attrs.enum(_POLICY), default = []),
        "jobs": attrs.int(default = 2),
        "pic": attrs.bool(default = True),
        "cmake": attrs.string(default = read_root_config("rules_cpp", "cmake", "cmake")),
        "ninja": attrs.string(default = read_root_config("rules_cpp", "ninja", "ninja")),
    },
)

def _options(options):
    args = []
    for key, value in options.items():
        if "=" in key:
            fail("Invalid or reserved CMake option " + key)
        prefix = "-D" + key + "="
        args.append(select_map(value, lambda v: prefix + v))
    return args

def cmake_package(name, *, src, options = {}, offline = True, audit = False, extra_inputs = [], **kwargs):
    """Install a CMake project with Ninja. Opt into command validation with audit."""
    cpp_recipe(
        name = name,
        src = src,
        script = "//buck/recipes:install.sh",
        args = [select_map(offline, lambda enabled: "ON" if enabled else "OFF")] + select_map(options, _options),
        extra_inputs = extra_inputs + select_map(audit, lambda enabled: ["//buck/recipes:audit.py"] if enabled else []),
        report = select_map(audit, lambda enabled: "audit" if enabled else None),
        **kwargs
    )

"""Prelude support tools shared by the Clang and GCC templates."""

load("@prelude//cxx:cxx_toolchain_types.bzl", "BinaryUtilitiesInfo", "CxxPlatformInfo", "CxxToolchainInfo", "LinkerInfo")
load("@prelude//cxx:debug.bzl", "SplitDebugMode")
load("@prelude//tests:test_toolchain.bzl", "noop_test_toolchain")
load("@prelude//toolchains:genrule.bzl", "system_genrule_toolchain")
load("@prelude//toolchains:python.bzl", "system_python_bootstrap_toolchain")
load("@prelude//toolchains:remote_test_execution.bzl", "remote_test_execution_toolchain")
load("@rules_cpp//:toolchain.bzl", "toolchain_root")

def common_toolchains():
    system_genrule_toolchain(name = "genrule", visibility = ["PUBLIC"])
    system_python_bootstrap_toolchain(name = "python_bootstrap", visibility = ["PUBLIC"])
    noop_test_toolchain(name = "test", visibility = ["PUBLIC"])
    remote_test_execution_toolchain(name = "remote_test_execution", visibility = ["PUBLIC"])

def _fields(info, **overrides):
    # Preserve all fields supplied by Prelude's system and archive toolchains.
    return {k: getattr(info, k) for k in dir(info)} | overrides

def _configured_cxx(ctx):
    base = ctx.attrs.base[CxxToolchainInfo]
    platform = ctx.attrs.base[CxxPlatformInfo]
    if ctx.attrs.split:
        if base.cxx_compiler_info.compiler_type != "clang":
            fail("The split_dwarf preset requires Clang")
        if ctx.attrs.lto or base.cxx_compiler_info.supports_content_based_paths:
            fail("split_dwarf requires no_lto and fixed object paths")
        root = toolchain_root(ctx.attrs.prefix, ctx.attrs.distribution)
        dwp = RunInfo(args = cmd_args(root, format = "{}/bin/llvm-dwp"))
        # Prelude tracks original native objects as debug inputs for thin archives.
        base = CxxToolchainInfo(**_fields(
            base,
            split_debug_mode = SplitDebugMode("single"),
            binary_utilities_info = BinaryUtilitiesInfo(**_fields(base.binary_utilities_info, dwp = dwp)),
            linker_info = LinkerInfo(**_fields(base.linker_info, archive_contents = "thin")),
        ))
    if ctx.attrs.gcno:
        base = CxxToolchainInfo(**_fields(base, gcno_files = True))
    return [DefaultInfo(), base, platform]

_configured_toolchain = rule(
    impl = _configured_cxx,
    is_toolchain_rule = True,
    attrs = {
        "base": attrs.toolchain_dep(providers = [CxxToolchainInfo, CxxPlatformInfo]),
        "prefix": attrs.option(attrs.string(), default = None),
        "distribution": attrs.option(attrs.exec_dep(), default = None),
        "split": attrs.bool(),
        "lto": attrs.bool(),
        "gcno": attrs.bool(),
    },
)

def configured_toolchain(prefix = None, distribution = None, gcc = False):
    config = get_root_cell_name() + "//buck/config:"
    _configured_toolchain(
        name = "cxx",
        base = ":cxx_base",
        prefix = prefix,
        distribution = distribution,
        split = select({config + "split_dwarf[on]": True, "DEFAULT": False}),
        lto = select({config + "lto[none]": False, "DEFAULT": True}),
        gcno = select({config + "coverage[on]": gcc, "DEFAULT": False}),
        visibility = ["PUBLIC"],
    )

"""Select one set of driver flags for Prelude, the scanner and libc++."""

load("@prelude//cxx:cxx_toolchain_types.bzl", "LinkerType")
load("@prelude//toolchains:cxx.bzl", "CxxToolsInfo", "cxx_tools_info_toolchain", "system_cxx_toolchain")
load("@toolchains//:common.bzl", "common_toolchains", "configured_toolchain")
load("@rules_cpp//:toolchain.bzl", "module_toolchain", "toolchain_root")
load(":doctor.bzl", "toolchain_doctor")

def _llvm_tools_impl(ctx):
    root = toolchain_root(None, ctx.attrs.distribution)

    def tool(name):
        return cmd_args(root, format = "{}/bin/" + name)

    return [
        DefaultInfo(),
        CxxToolsInfo(
            compiler = tool("clang"),
            compiler_type = "clang",
            cxx_compiler = tool("clang++"),
            asm_compiler = tool("clang"),
            asm_compiler_type = "clang",
            archiver = tool("llvm-ar"),
            archiver_type = "gnu",
            linker = tool("clang++"),
            linker_type = LinkerType("gnu"),
        ),
    ]

# Prelude configures this target and its distribution for the execution platform.
_llvm_tools = rule(impl = _llvm_tools_impl, attrs = {"distribution": attrs.dep()})

def _select(axis, settings, default = []):
    config = get_root_cell_name() + "//buck/config:"
    values = {config + "{}[{}]".format(axis, key): value for key, value in settings.items()}
    values["DEFAULT"] = default
    return select(values)

def default_toolchains(
        prefix = None,
        standard = "23",
        compile_flags = [],
        c_flags = [],
        cxx_flags = [],
        link_flags = [],
        sysroot = "",
        target_triple = "",
        link_style = "static",
        runtime_dependency_handling = "symlink",
        recipe_toolchain = None,
        distribution = None,
        post_link_flags = [],
        link_ordering = None,
        supports_content_based_paths = False):
    """Register the project C++ toolchain and matching named-module tools."""
    common_toolchains()
    if standard not in ["23", "26"]:
        fail("Expected C++ standard 23 or 26")
    if distribution != None:
        if prefix != None:
            fail("Specify either prefix or distribution, not both")
        _llvm_tools(name = "llvm_tools", distribution = distribution)
        register = cxx_tools_info_toolchain
        tools = {"cxx_tools_info": ":llvm_tools"}
    else:
        if prefix == None:
            prefix = read_root_config("rules_cpp", "llvm_prefix", "/usr")
        if not prefix.startswith("/"):
            fail("Expected an absolute LLVM prefix")
        llvm = prefix + "/bin/"
        register = system_cxx_toolchain
        tools = {
            "compiler_type": "clang",
            "compiler": llvm + "clang",
            "cxx_compiler": llvm + "clang++",
            "linker": llvm + "clang++",
            "archiver": llvm + "llvm-ar",
            "ranlib": llvm + "llvm-ranlib",
            "nm": llvm + "llvm-nm",
        }
    target = (["--target=" + target_triple] if target_triple else []) + (["--sysroot=" + sysroot] if sysroot else [])
    runtime = _select("stdlib", {"libc++": ["-stdlib=libc++"], "libstdc++": ["-stdlib=libstdc++"]})
    sanitize = _select("sanitizer", {
        name: ["-fsanitize=" + name] for name in ["address", "thread", "undefined", "leak"]
    })
    common = target + ["-pthread"] + sanitize + _select("lto", {
        "thin": ["-flto=thin"],
        "full": ["-flto=full"],
    })
    common = common + _select("coverage", {"on": ["-fprofile-instr-generate"]})
    compile = common + ["-ffunction-sections", "-fdata-sections"] + _select("compilation_mode", {
        "dbg": ["-g"],
        "opt": ["-O2", "-g0", "-DNDEBUG"],
    }) + _select("sanitizer", {"none": []}, ["-fno-omit-frame-pointer", "-fno-sanitize-recover=all"]) + compile_flags
    compile = compile + _select("coverage", {"on": ["-fcoverage-mapping"]})
    compile = compile + _select("split_dwarf", {"on": ["-g", "-gsplit-dwarf=single"]})
    hardening = _select("hardening", {
        mode: ["-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_" + mode.upper()]
        for mode in ["none", "fast", "extensive", "debug"]
    })
    cxx = compile + ["-std=c++" + standard] + runtime + _select("stdlib", {"libc++": hardening}) + _select("exceptions", {
        "off": ["-fno-exceptions"],
    }) + _select("rtti", {"off": ["-fno-rtti"]}) + cxx_flags
    unwind_dir = read_root_config("rules_cpp", "libunwind_dir", "")
    link = common + runtime + ["-Wl,--gc-sections"] + _select("rtlib", {
        "compiler-rt": ["--rtlib=compiler-rt"],
        "libgcc": ["--rtlib=libgcc"],
    }) + _select("unwindlib", {
        "libgcc": ["--unwindlib=libgcc"],
        "libunwind": ["--unwindlib=libunwind"] + (["-L" + unwind_dir] if unwind_dir else []),
    }) + link_flags
    register(
        name = "cxx_base",
        c_flags = compile + c_flags,
        cxx_flags = cxx,
        # Both Prelude toolchains select LLD for Clang on Linux.
        link_flags = _select("linker", {"system": ["-fuse-ld=ld"]}) + link,
        link_style = link_style,
        link_ordering = link_ordering,
        post_link_flags = post_link_flags,
        supports_content_based_paths = supports_content_based_paths,
        visibility = ["PUBLIC"],
        **tools
    )
    configured_toolchain(prefix = prefix, distribution = distribution)
    module_toolchain(
        name = "modules",
        prefix = prefix,
        distribution = distribution,
        runtime_dependency_handling = runtime_dependency_handling,
        test_constraints = [get_root_cell_name() + "//buck/config:tests[on]"],
        experimental_non_cascading = _select("non_cascading", {"on": True}, False),
        visibility = ["PUBLIC"],
    )
    mode = _select("compilation_mode", {"opt": "opt", "dbg": "dbg"}, "fastbuild")
    toolchain_doctor(name = "doctor", compilation_mode = mode, sysroot = sysroot)
    if recipe_toolchain:
        recipe_toolchain(
            name = "recipes",
            prefix = prefix,
            distribution = distribution,
            standard = standard,
            target_triple = target_triple,
            sysroot = sysroot,
            compilation_mode = mode,
            visibility = ["PUBLIC"],
        )

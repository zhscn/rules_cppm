"""Linux GCC toolchain for Prelude and C++ named modules."""

load("@prelude//toolchains:cxx.bzl", "system_cxx_toolchain")
load("@toolchains//:common.bzl", "common_toolchains", "configured_toolchain")
load("@rules_cpp//:toolchain.bzl", "module_toolchain")
load("@toolchains//:doctor.bzl", "toolchain_doctor")

def gcc_toolchains(
        prefix = "/usr",
        standard = "23",
        compile_flags = [],
        cxx_flags = [],
        link_flags = [],
        c_flags = [],
        post_link_flags = [],
        link_style = "static",
        # BFD needs consumers before their archives, including diamonds.
        link_ordering = "topological",
        supports_content_based_paths = False):
    """Use one GCC installation and configuration across the target graph."""
    if not prefix.startswith("/") or standard not in ["23", "26"]:
        fail("Expected an absolute GCC prefix and standard 23 or 26")
    config = get_root_cell_name() + "//buck/config:"
    tools = prefix + "/bin/"
    common = ["-pthread"] + select({
        config + "sanitizer[{}]".format(s): ["-fsanitize=" + s]
        for s in ["address", "thread", "undefined", "leak"]
    } | {"DEFAULT": []}) + select({
        config + "lto[none]": [],
        "DEFAULT": ["-flto"],
    })
    common = common + select({config + "coverage[on]": ["--coverage"], "DEFAULT": []})
    compile = common + compile_flags + select({
        config + "compilation_mode[dbg]": ["-g"],
        config + "compilation_mode[opt]": ["-O2", "-DNDEBUG"],
        "DEFAULT": [],
    }) + select({
        config + "sanitizer[none]": [],
        "DEFAULT": ["-fno-omit-frame-pointer", "-fno-sanitize-recover=all"],
    })
    cxx = compile + ["-std=c++" + standard] + select({
        config + "exceptions[off]": ["-fno-exceptions"],
        "DEFAULT": [],
    }) + select({
        config + "rtti[off]": ["-fno-rtti"],
        "DEFAULT": [],
    }) + cxx_flags
    common_toolchains()
    system_cxx_toolchain(
        name = "cxx_base",
        link_style = link_style,
        link_ordering = link_ordering,
        post_link_flags = post_link_flags,
        supports_content_based_paths = supports_content_based_paths,
        compiler_type = "gcc",
        compiler = tools + "gcc",
        cxx_compiler = tools + "g++",
        linker = tools + "g++",
        archiver = tools + "gcc-ar",
        ranlib = tools + "gcc-ranlib",
        nm = tools + "gcc-nm",
        c_flags = compile + c_flags,
        cxx_flags = cxx,
        # Override Prelude's Linux LLD default for GCC's LTO plugin.
        link_flags = ["-fuse-ld=bfd"] + common + link_flags,
        visibility = ["PUBLIC"],
    )
    configured_toolchain(gcc = True)
    module_toolchain(
        name = "modules",
        prefix = prefix,
        runtime_dependency_handling = "symlink",
        test_constraints = [config + "tests[on]"],
    )
    toolchain_doctor()

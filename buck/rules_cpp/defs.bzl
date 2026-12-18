"""C++ named modules and executable translation units that import them."""

load(":checks.bzl", "check_config")
load(":native.bzl", "module_binary", "module_library", "module_test")
load(":toolchain.bzl", "INLINE_TESTS")

_SOURCES = ["cc", "cpp", "cxx", "c++", "cppm", "ixx", "ccm", "cxxm", "c++m", "mpp", "mxx"]
_HEADERS = ["h", "hh", "hpp", "hxx", "h++", "inc", "inl", "ipp", "tpp", "tcc"]

def _inputs(srcs, headers, options, specific):
    for key in options:
        if key not in specific and key not in [
            "compiler_flags", "preprocessor_flags", "linker_flags", "exported_linker_flags",
            "preferred_linkage", "link_style", "link_whole", "soname",
            "extra_dwp_flags", "separate_debug_info", "link_execution_preference",
            "module_checker", "format_config", "lint_config", "labels", "visibility",
            "within_view", "compatible_with", "target_compatible_with", "modifiers", "metadata",
        ]:
            fail("Unsupported module attribute '{}'. Use cxx_library for textual interfaces and the C++ toolchain for configuration.".format(key))
    options.setdefault("format_config", check_config("format_config", ".clang-format"))
    options.setdefault("lint_config", check_config("lint_config", ".clang-tidy"))
    options["units"] = srcs if srcs != None else glob(["**/*." + ext for ext in _SOURCES])
    options["unit_headers"] = headers if headers != None else glob(["**/*." + ext for ext in _HEADERS])
    return options

def cpp_module(name, module = None, srcs = None, headers = None, deps = [], exported_deps = [], inline_tests = False, **kwargs):
    """Compile one primary interface with its partitions and implementations."""
    owner = module or name
    tests = []
    section = ""
    if inline_tests:
        flag = '-DRULES_CPP_SECTION="rules_cpp_' + owner.replace("_", "_u").replace(".", "_d") + '"'
        runner = name + "-test"
        tests = select({INLINE_TESTS: [":" + runner], "DEFAULT": []})
        section = select({INLINE_TESTS: flag, "DEFAULT": ""})
        module_test(
            name = runner,
            subject = ":" + name,
            labels = kwargs.get("labels", []),
            # Buck2 configures the test as a root. Its subject inherits that configuration.
            modifiers = kwargs.get("modifiers", []),
            srcs = ["rules_cpp//test:main.cc"],
            compiler_flags = [flag],
            deps = deps + exported_deps,
            target_compatible_with = [INLINE_TESTS],
            linker_flags = ["-Wl,-z,nostart-stop-gc"] + kwargs.get("linker_flags", []) + kwargs.get("exported_linker_flags", []),
        )
    module_library(
        name = name,
        module = owner,
        deps = deps,
        exported_deps = exported_deps,
        tests = tests,
        section = section,
        **_inputs(srcs, headers, kwargs, ["archive_allow_cache_upload", "supports_stripping"])
    )

def cpp_module_binary(name, srcs = None, headers = None, deps = [], runtime_dependency_handling = None, **kwargs):
    """Scan and compile importers, then link them using Prelude's cxx_binary."""
    module_binary(
        name = name, deps = deps,
        runtime_dependency_handling = runtime_dependency_handling,
        **_inputs(srcs, headers, kwargs, [
            "allow_cache_upload", "executable_name", "link_preference", "prefer_stripped_objects",
        ])
    )

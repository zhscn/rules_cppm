"""C++ named modules and executable translation units that import them."""

load(":native.bzl", "module_binary", "module_library", "module_test")
load(":toolchain.bzl", "INLINE_TESTS")

_SOURCES = ["cc", "cpp", "cxx", "c++", "cppm", "ixx", "ccm", "cxxm", "c++m", "mpp", "mxx"]
_HEADERS = ["h", "hh", "hpp", "hxx", "h++", "inc", "inl", "ipp", "tpp", "tcc"]

_SHARED = [
    "flags", "resources", "allow_cache_upload", "link_style", "link_ordering",
    "extra_dwp_flags", "separate_debug_info", "link_execution_preference", "prefer_stripped_objects",
]
_LIBRARY = [
    "preferred_linkage", "link_whole", "soname", "supports_stripping",
    "archive_allow_cache_upload", "archive_contents", "use_archive",
    "local_linker_flags", "exported_linker_flags", "exported_post_linker_flags",
]
_BINARY = ["executable_name", "link_preference", "binary_linker_flags"]
_TEST = [
    "args", "env", "contacts", "test_rule_timeout_ms", "run_test_separately",
    "supports_test_execution_caching", "remote_execution", "network_access",
    "linker_flags", "post_linker_flags", "binary_linker_flags",
]

def _inputs(srcs, headers, options, specific):
    if "compatible_with" in options:
        fail("Use target_compatible_with for module targets. It requires all listed constraints to match.")
    for key in options:
        if key not in specific and key not in _SHARED and key not in [
            "compiler_flags", "preprocessor_flags", "lang_compiler_flags", "lang_preprocessor_flags",
            "linker_flags", "post_linker_flags",
            "labels", "visibility",
            "within_view", "target_compatible_with", "modifiers", "metadata",
        ]:
            fail("Unsupported module attribute '{}'. Use cxx_library for textual interfaces and the C++ toolchain for configuration.".format(key))
    options["units"] = srcs if srcs != None else glob(["**/*." + ext for ext in _SOURCES])
    options["unit_headers"] = headers if headers != None else glob(["**/*." + ext for ext in _HEADERS])
    return options

def cpp_module(name, module = None, srcs = None, headers = None, deps = [], exported_deps = [], inline_tests = False, test_kwargs = {}, **kwargs):
    """Compile one primary interface with its partitions and implementations."""
    owner = module or name
    tests = []
    section = ""
    if test_kwargs and not inline_tests:
        fail("test_kwargs requires inline_tests = True")
    for key in test_kwargs:
        if key not in _TEST:
            fail("Unsupported inline test attribute '{}'".format(key))
    if inline_tests:
        flag = '-DRULES_CPP_SECTION="rules_cpp_' + owner.replace("_", "_u").replace(".", "_d") + '"'
        runner = name + "-test"
        tests = select({INLINE_TESTS: [":" + runner], "DEFAULT": []})
        section = select({INLINE_TESTS: flag, "DEFAULT": ""})
        inherited = _SHARED + ["labels", "modifiers", "within_view"]
        runner_attrs = {k: kwargs[k] for k in inherited if k in kwargs}
        runner_attrs.update(test_kwargs)
        # Link the subject's objects directly. Shared-library-only flags stay on the library.
        for key in ["linker_flags", "post_linker_flags"]:
            runner_attrs[key] = kwargs.get(key, []) + kwargs.get("exported_" + key, []) + test_kwargs.get(key, [])
        runner_attrs["linker_flags"] = ["-Wl,-z,nostart-stop-gc"] + runner_attrs["linker_flags"]
        module_test(
            name = runner,
            subject = ":" + name,
            srcs = ["rules_cpp//test:main.cc"],
            compiler_flags = [flag],
            deps = deps + exported_deps,
            target_compatible_with = kwargs.get("target_compatible_with", []) + [INLINE_TESTS],
            **runner_attrs
        )
    module_library(
        name = name,
        module = owner,
        deps = deps,
        exported_deps = exported_deps,
        tests = tests,
        section = section,
        **_inputs(srcs, headers, kwargs, _LIBRARY)
    )

def cpp_module_binary(name, srcs = None, headers = None, deps = [], runtime_dependency_handling = None, **kwargs):
    """Scan and compile importers, then link them using Prelude's cxx_binary."""
    module_binary(
        name = name, deps = deps,
        runtime_dependency_handling = runtime_dependency_handling,
        **_inputs(srcs, headers, kwargs, _BINARY)
    )

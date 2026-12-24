"""C++ named modules and executable translation units that import them."""

load(":native.bzl", "module_binary", "module_library")

_SHARED = [
    "flags", "resources", "allow_cache_upload", "link_style", "link_ordering",
    "extra_dwp_flags", "separate_debug_info", "link_execution_preference", "prefer_stripped_objects",
]
_LIBRARY = [
    "preferred_linkage", "link_whole", "soname", "supports_stripping",
    "archive_allow_cache_upload", "archive_contents", "use_archive",
    "local_linker_flags", "exported_linker_flags", "exported_post_linker_flags",
]
_BINARY = ["executable_name", "link_preference", "binary_linker_flags", "runtime_dependency_handling"]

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
    options["units"] = srcs
    options["unit_headers"] = headers
    return options

def cxx_module(name, srcs, module = None, headers = [], deps = [], exported_deps = [], tests = [], modules = None, **kwargs):
    """Build one library from named modules, their partitions and implementations."""
    if modules == None:
        modules = [module if module != None else name]
    elif module != None:
        fail("{}: specify either module or modules".format(name))
    module_library(
        name = name,
        modules = modules,
        deps = deps,
        exported_deps = exported_deps,
        tests = tests,
        **_inputs(srcs, headers, kwargs, _LIBRARY)
    )

def cxx_module_binary(name, srcs, headers = [], deps = [], **kwargs):
    """Scan and compile importers, then link them using Prelude's cxx_binary."""
    module_binary(
        name = name, deps = deps,
        **_inputs(srcs, headers, kwargs, _BINARY)
    )

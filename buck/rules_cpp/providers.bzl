"""A module publishes importable names separately from native linkage."""

load(":artifacts.bzl", "CppModule")
load(":reports.bzl", "ModuleReports")

ModuleSources = transitive_set(args_projections = {"files": lambda node: node[1]["sources"].values()})

ModuleIndex = provider(fields = {
    "primaries": provider_field(dict[str, CppModule]),
    "owners": provider_field(dict[str, str]),
    "reports": provider_field(ModuleReports | None, default = None),
})

CppModuleInfo = provider(fields = {
    "compiler": provider_field(str, default = "clang"),
    "index": provider_field(DynamicValue),
    "graph": provider_field(ModuleSources | None, default = None),
})

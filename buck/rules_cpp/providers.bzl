"""A module publishes importable names separately from native linkage."""

load(":artifacts.bzl", "CppModule")

ModuleSourceNode = record(
    label = field(str),
    manifest = field(dict),
    plan = field(Artifact),
)

ModuleSources = transitive_set(args_projections = {"files": lambda node: node.manifest["sources"].values()})

ModuleIndex = provider(fields = {
    "primaries": provider_field(dict[str, CppModule]),
    "owners": provider_field(dict[str, str]),
})

CppModuleInfo = provider(fields = {
    "compiler": provider_field(str, default = "clang"),
    "index": provider_field(DynamicValue),
    "graph": provider_field(ModuleSources | None, default = None),
})

# A response file alone cannot express the artifact dependencies of a command.
# Resolve this provider from the dynamic value after imports have been scanned.
ModuleCommands = provider(fields = {
    "arguments": provider_field(dict[str, cmd_args]),
})

ModuleCompilationInfo = provider(fields = {
    "commands": provider_field(DynamicValue),
    "headers": provider_field(list[Artifact]),
    "graph": provider_field(ModuleSources),
})

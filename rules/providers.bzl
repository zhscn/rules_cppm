"""A module publishes importable names separately from native linkage."""

load(":artifacts.bzl", "CppModule")

ModuleSourceNode = record(
    label = field(str),
    # The single root used by existing path-based source checks.
    module = field(str),
    modules = field(list[str]),
    sources = field(dict[str, Artifact]),
    deps = field(list[str]),
    exported_deps = field(list[str]),
    plan = field(Artifact),
)

ModuleSources = transitive_set()

# Only objects compiled by this library, keyed by source short path.
# Native consumers still use Prelude's link providers.
ModuleObjectsInfo = provider(fields = {
    "objects": provider_field(dict[str, Artifact]),
})

ModuleIndex = provider(fields = {
    "primaries": provider_field(dict[str, CppModule]),
    "owners": provider_field(dict[str, str]),
})

CppModuleInfo = provider(fields = {
    "compiler": provider_field(str, default = "clang"),
    "index": provider_field(DynamicValue),
    # Expose names during analysis. Only visible names can request an index.
    "owners": provider_field(dict[str, str]),
    "visible": provider_field(dict[str, DynamicValue]),
    "slots": provider_field(dict[str, dict[str, Artifact]]),
})

# A response file alone cannot express the artifact dependencies of a command.
# Resolve this provider from the dynamic value after imports have been scanned.
ModuleCommands = provider(fields = {
    "arguments": provider_field(dict[str, cmd_args]),
})

ModuleCompilationInfo = provider(fields = {
    # Before scanning, append -c and the source to obtain a command with textual inputs only.
    "source_command": provider_field(cmd_args),
    "commands": provider_field(DynamicValue),
    "headers": provider_field(list[Artifact]),
    "graph": provider_field(ModuleSources),
})

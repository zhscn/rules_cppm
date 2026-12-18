"""Inputs to the module planner and its tools."""

load("@prelude//cxx:compile_types.bzl", "HeadersDepFiles")
load(":toolchain.bzl", "ModuleTools")

Unit = record(
    name = field(str | None),
    interface = field(bool),
    imports = field(list[str]),
)

SourceChecks = record(
    tool = field(Artifact),
    label = field(str),
    files = field(dict[str, Artifact]),
    formats = field(dict[str, Artifact]),
    lint_config = field(Artifact | None),
)

BuildInputs = record(
    label = field(str),
    tc = field(ModuleTools),
    gcc = field(bool),
    owner = field(str),
    forward = field(list[bool]),
    sources = field(dict[str, Artifact]),
    checks = field(SourceChecks),
    command = field(cmd_args),
    editor = field(cmd_args),
    tracking = field(HeadersDepFiles),
    root = field(cmd_args),
)

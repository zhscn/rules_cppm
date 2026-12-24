"""Inputs to the module planner and its tools."""

load("@prelude//cxx:compile_types.bzl", "HeadersDepFiles")
load(":toolchain.bzl", "ModuleTools")

Unit = record(
    name = field(str | None),
    interface = field(bool),
    imports = field(list[str]),
)

BuildInputs = record(
    allow_cache_upload = field(bool | None),
    label = field(str),
    tc = field(ModuleTools),
    gcc = field(bool),
    modules = field(list[str]),
    forward = field(list[bool]),
    sources = field(dict[str, Artifact]),
    command = field(cmd_args),
    editor = field(cmd_args),
    tracking = field(HeadersDepFiles),
    stderr_to_file = field(RunInfo),
)

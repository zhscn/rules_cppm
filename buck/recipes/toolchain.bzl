"""Describe SDK and build-system settings that cannot be inferred from driver flags."""

load("@rules_cpp//:toolchain.bzl", "toolchain_root")

RecipeSettings = provider(fields = {
    "prefix": provider_field(str | Artifact),
    "standard": provider_field(str),
    "target_triple": provider_field(str),
    "sysroot": provider_field(str),
    "compilation_mode": provider_field(str),
})

def _impl(ctx):
    return [DefaultInfo(), RecipeSettings(
        prefix = toolchain_root(ctx.attrs.prefix, ctx.attrs.distribution),
        standard = ctx.attrs.standard,
        target_triple = ctx.attrs.target_triple,
        sysroot = ctx.attrs.sysroot,
        compilation_mode = ctx.attrs.compilation_mode,
    )]

recipe_toolchain = rule(
    impl = _impl,
    attrs = {
        "prefix": attrs.option(attrs.string(), default = None),
        "distribution": attrs.option(attrs.exec_dep(), default = None),
        "standard": attrs.string(default = ""),
        "target_triple": attrs.string(default = ""),
        "sysroot": attrs.string(default = ""),
        "compilation_mode": attrs.string(),
    },
    is_toolchain_rule = True,
)

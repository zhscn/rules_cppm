"""Carry install prefixes between recipes."""

SdkPrefixes = transitive_set(args_projections = {"paths": lambda prefix: prefix})

InstalledPackageInfo = provider(fields = {
    "prefixes": provider_field(SdkPrefixes),
})

def sdk_directory(label, dep):
    if not isinstance(dep, Dependency):
        return dep
    outputs = dep[DefaultInfo].default_outputs
    if len(outputs) != 1:
        fail("{}: expected one SDK directory from {}".format(label, dep.label))
    return outputs[0]

def sdk_path(prefix, path):
    if any([part in ("", ".", "..") for part in path.split("/")]):
        fail("Expected a relative path under the SDK prefix, got '{}'".format(path))
    return prefix.project(path)

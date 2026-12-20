"""Compiler artifacts shared by toolchains, module producers and importers."""

# Inputs include hidden partitions needed to deserialize this BMI. They
# do not grant permission to import those partitions in a different target.
CppModule = record(
    owner = field(str),
    bmi = field(Artifact),
    inputs = field(dict[str, Artifact], {}),
)

def gcc_mapper(actions, path, inputs, name = None, output = None):
    # GCC reads both imported and produced CMI paths from the same mapper.
    # Writing paths does not read the files. Only compilation owns the output.
    lines = [cmd_args(bmi, format = key + " {}") for key, bmi in inputs.items()]
    if output:
        lines.append(cmd_args(output.as_input(), format = name + " {}"))
    mapper, _ = actions.write("mappers/" + path + ".map", cmd_args(lines, "", delimiter = "\n"), allow_args = True)
    return cmd_args(mapper, format = "-fmodule-mapper={}", hidden = inputs.values())

def import_inputs(source, names, modules):
    """Clang and GCC both need an unambiguous map of all reachable interfaces."""
    inputs = {}
    for name in names:
        entry = modules[name]
        for key, bmi in entry.inputs.items() + [(name, entry.bmi)]:
            if key in inputs and inputs[key] != bmi:
                fail("{}: conflicting module artifacts for {} through {}".format(source, key, name))
            inputs[key] = bmi
    return inputs

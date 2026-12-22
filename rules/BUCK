load(":stdlib.bzl", "standard_module")

export_file(name = "depfile.py", visibility = ["PUBLIC"])
export_file(name = "stdlib.py", visibility = ["PUBLIC"])

standard_module(name = "std", visibility = ["PUBLIC"])
standard_module(name = "std.compat", base = ":std", visibility = ["PUBLIC"])

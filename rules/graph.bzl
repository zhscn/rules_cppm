"""Resolve module identity, visibility and build order from P1689."""

load("@prelude//utils:graph_utils.bzl", "post_order_traversal")
load(":build_types.bzl", "Unit")

UnitGraph = record(
    units = field(dict[str, Unit]),
    needed = field(dict[str, bool]),
    order = field(list[str]),
    owners = field(dict[str, str]),
)

def resolve_units(scans, spec, available, owners):
    local = {}
    units = {}
    needed = {}
    for path, scan in scans.items():
        rules = scan.read_json()["rules"]
        if len(rules) != 1 or len(rules[0].get("provides", [])) > 1:
            fail("{}: expected one P1689 rule with at most one provider".format(path))
        rule = rules[0]
        name = None
        interface = False
        for entry in rule.get("provides", []):
            name = entry["logical-name"]
            primary = name.split(":")[0]
            if primary != spec.owner:
                fail("{}: unexpected provider {} in {}".format(path, name, spec.label))
            if name in local or name in available:
                fail("{}: duplicate provider of {} at {}".format(spec.label, name, path))
            local[name] = path
            interface = entry.get("is-interface", True)
        imports = [r["logical-name"] for r in rule.get("requires", [])]
        for dep in imports:
            needed[dep] = True
        units[path] = Unit(name = name, interface = interface, imports = imports)
    if spec.owner and (spec.owner not in local or not units[local[spec.owner]].interface):
        fail("{}: missing primary interface for {}".format(spec.label, spec.owner))

    edges = {}
    for path, unit in units.items():
        edges[path] = []
        for name in unit.imports:
            if name in local:
                edges[path].append(local[name])
            elif name not in available:
                if name in owners:
                    fail("{}: {} is provided by {} but not visible to {}. Check deps and exported_deps".format(path, name, owners[name], spec.label))
                fail("{}: missing direct dependency for {} in {}".format(path, name, spec.label))
    return UnitGraph(units = units, needed = needed, order = post_order_traversal(edges), owners = owners)

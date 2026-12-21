# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Exact Observation presence rules over selected physical occurrence descriptors."""

import base64
from contextlib import ExitStack
import hashlib
import json
import subprocess
import tarfile
import textwrap

from generate_grove_fhir_profile_validation import canonical_json

R4 = "http://hl7.org/fhir/StructureDefinition/"
MOBILE = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-observation"
CORE = "hl7.fhir.r4.core#4.0.1"
RULES = (
    ("Observation", "obs-6", R4 + "Observation", "dataAbsentReason.empty() or value.empty()",
     "9505690b7f7b64a08233949472cf6b1c777c9ace3411aedc33517ca8019745f0"),
    ("Observation", "grove-mobile-result-1", MOBILE,
     "value.exists() or component.where(value.exists() or dataAbsentReason.exists()).exists() or hasMember.exists() or dataAbsentReason.exists()",
     "ef96e4e94aa79805a5c0fbeef5207492e2f0a08141f2648d69c85b1fa5902eb5"),
    ("Observation.referenceRange", "obs-3", R4 + "Observation", "low.exists() or high.exists() or text.exists()",
     "2670b0f6c7a82205f0b0fe6ce91914870ea6db03282a0cfe67eafac35cbfb826"),
    ("Observation.referenceRange.low", "sqty-1", R4 + "SimpleQuantity", "comparator.empty()",
     "ae73f338e060c4899b2c0491aa4cc9db8439bd3f2e9b2c8af24ca1c04734c9e9"),
    ("Observation.referenceRange.high", "sqty-1", R4 + "SimpleQuantity", "comparator.empty()",
     "ae73f338e060c4899b2c0491aa4cc9db8439bd3f2e9b2c8af24ca1c04734c9e9"),
)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def definition(archive, identity):
    name = identity[1].rsplit("/", 1)[-1]
    with archive.extractfile(f"package/StructureDefinition-{name}.json") as file:
        value = json.load(file)
    require((value["url"], value["version"]) == tuple(identity[1:]), "definition identity changed")
    return value


def elements(definition):
    # Only unsliced physical paths are consulted. Slice constraints cannot substitute for them.
    unsliced = [e for e in definition["snapshot"]["element"] if e["id"] == e["path"]]
    result = {e["path"]: e for e in unsliced}
    require(len(result) == len(unsliced), "ambiguous unsliced physical path")
    return result


def constraint(element, key, source, expression, inherited=False):
    matches = [r for r in element["constraint"] if r["key"] == key]
    require(len(matches) == 1 and matches[0]["expression"] == expression, f"unproved {key}")
    rule = dict(matches[0])
    if inherited:
        require(rule.get("source") == source, f"unproved {key} source")
    else:
        require(rule.get("source", source) == source, f"unproved {key} source")
        rule["source"] = source
    return rule


def names(element):
    logical = element["path"].split(".")[-1].removesuffix("[x]")
    if element["path"].endswith("[x]"):
        result = [logical + t["code"][0].upper() + t["code"][1:] for t in element["type"]]
    else:
        result = [logical]
    return [name for value in result for name in (value, "_" + value)]


def descriptor(inherited, profile, selected, observation, path, parent_prohibited=False, prohibited_choices=(), fallback=None):
    original = observation[path]
    physical = selected[path]
    logical = path.rsplit(".", 1)[-1].removesuffix("[x]")
    choice = path.endswith("[x]")
    require(physical.get("base", {}).get("max") == original.get("base", {}).get("max")
            and not physical.get("contentReference"), f"unproved wire path {path}")
    base_types = [t["code"] for t in original["type"]]
    effective_types = [t["code"] for t in physical["type"]]
    require(effective_types and set(effective_types) <= set(base_types), f"unproved effective type {path}")
    if parent_prohibited or physical["max"] == "0" or path in prohibited_choices:
        return None
    members = inherited["members"]
    steps = tuple(part.removesuffix("[x]") for part in path.split(".")[1:])
    found = {
        f["target"] for i in profile["fieldIndexes"] for f in [inherited["fields"][i]]
        if (set(f) == {"parents", "target", "checks"}
            or (path == "Observation.value[x]" and set(f) == {"parents", "target", "checks", "rootQuantity"}
                and f["rootQuantity"]["element"] == path))
        and tuple(members[j]["logical"] for j in f["parents"] + [f["target"]]) == steps
    }
    if not found and fallback is not None:
        supported_types = {a["typeCode"] for a in members[fallback]["arms"]}
        if not supported_types.intersection(effective_types):
            # No supported arm can prove presence; the runtime can still prove physical absence.
            return None
        # The unsliced physical path remains the same through a component slice.
        found.add(fallback)
    require(len(found) == 1, f"unproved aggregate descriptor {path} {profile['identity']}")
    index = found.pop()
    member = members[index]
    require(member["logical"] == logical and member["knownNames"] == names(original)
            and member["choice"] == choice and member["repeating"] == (original["base"]["max"] == "*")
            and member["arms"], f"unproved occurrence reader {path}")
    for arm in member["arms"]:
        code = arm["typeCode"]
        require(code in effective_types and arm["name"] == (logical + code[0].upper() + code[1:] if choice else logical),
                f"unproved arm {path} {profile['identity']} {effective_types} {code}")
        if code in ("string", "dateTime", "time"):
            expected = ("primitive", "string")
        elif code == "boolean":
            expected = ("primitive", "boolean")
        elif code == "integer":
            expected = ("primitive", "number")
        else:
            require(code in ("Quantity", "CodeableConcept", "Range", "Ratio", "SampledData", "Period", "Reference", "BackboneElement"),
                    f"unproved type {code}")
            expected = ("object", "object")
        require((arm["representation"], arm["wireKind"]) == expected, f"unproved representation {path}")
    return index


def unique_child(inherited, member_index, logical):
    shape = inherited["members"][member_index]["arms"][0]["shape"]
    children = [i for i in inherited["shapes"][shape]["children"] if inherited["members"][i]["logical"] == logical]
    require(len(children) == 1, f"unproved datatype child {logical}")
    return children[0]


def inventory_applications(inventory, core_path, mobile_path):
    inherited = inventory["inheritedInvariantCoverage"]
    profiles = inherited["profiles"]
    snapshots = {tuple(s["identity"]): s for s in inventory["snapshots"]}
    structural_profiles = {tuple(p["identity"]) for p in inventory["structuralRuleCoverage"]["profiles"]}
    with ExitStack() as stack:
        archives = {}

        def package(key):
            if key not in archives:
                path = core_path if key == CORE else mobile_path if key.startswith("org.grovealliance.fhir.mobile#") else (
                    mobile_path.parent / (key.replace("#", "-") + ".tgz")
                )
                record = inventory["packages"][key]
                require(record["inClosure"] and digest(path.read_bytes()) == record["sha256"], "source package changed")
                archives[key] = stack.enter_context(tarfile.open(path))
            return archives[key]

        core = package(CORE)
        observation = elements(definition(core, (CORE, R4 + "Observation", "4.0.1")))
        simple = elements(definition(core, (CORE, R4 + "SimpleQuantity", "4.0.1")))
        quantity = elements(definition(core, (CORE, R4 + "Quantity", "4.0.1")))
        mobile = elements(definition(package("org.grovealliance.fhir.mobile#0.10.0"),
                                     ("org.grovealliance.fhir.mobile#0.10.0", MOBILE, "0.10.0")))
        require(simple["Quantity.comparator"]["max"] == "0" and quantity["Quantity.comparator"]["max"] == "1"
                and [t["code"] for t in quantity["Quantity.comparator"]["type"]] == ["code"], "unproved comparator")
        rows = []
        for path, key, source, expression, _ in RULES:
            definition_element = mobile["Observation"] if source == MOBILE else (
                simple["Quantity"] if source == R4 + "SimpleQuantity" else observation[path]
            )
            source_rule = constraint(definition_element, key, source, expression)
            if source == R4 + "SimpleQuantity":
                require(source_rule.pop("xpath") == "not(exists(f:comparator))", "unproved source comparator")
            row = {"element": path, "path": path, "kind": "constraint", "executionStatus": "unresolved",
                   "value": source_rule}
            matches = [index for index, rule in enumerate(inventory["rules"]) if rule == row]
            require(len(matches) == 1, f"unproved inventory identity {path} {key}")
            rows.append((matches[0], row))
        ids = {id_ for id_, _ in rows}
        applications = []
        range_readers = set()
        heart_rate = next(p for p in profiles if p["identity"][1].endswith("/grove-mobile-heart-rate"))
        heart_root = elements(definition(package(heart_rate["identity"][0]), heart_rate["identity"]))
        component_fallbacks = {
            path: descriptor(inherited, heart_rate, heart_root, observation, "Observation." + path)
            for path in ("component", "component.value[x]", "component.dataAbsentReason")
        }
        component_fallbacks["value[x]"] = component_fallbacks["component.value[x]"]
        for profile in profiles:
            identity = profile["identity"]
            snapshot = snapshots[tuple(identity)]
            applicable = ids.intersection(snapshot["snapshotRules"])
            if not applicable:
                continue
            included = ids.intersection(profile["unmappedRuleIDs"])
            require(included == applicable, f"presence coverage overlaps another mapping {identity}")
            require(all(s.isascii() for s in identity), "unproved profile identity encoding")
            is_mobile = included == ids
            require(is_mobile or included == {rows[0][0]}, f"partial family {identity}")
            require(snapshot["type"] == "Observation" and tuple(identity) in structural_profiles,
                    f"unproved applicability {identity}")
            selected_definition = definition(package(identity[0]), identity)
            require(selected_definition["type"] == "Observation" and not selected_definition["abstract"],
                    f"unproved concrete profile {identity}")
            selected = elements(selected_definition)
            for index, (id_, row) in enumerate(rows):
                if id_ in included:
                    path, key, source, expression, _ = RULES[index]
                    require(constraint(selected[path], key, source, expression, inherited=True) == row["value"],
                            f"rule changed at {identity} {path}")
                    if index >= 3:
                        types = selected[path]["type"]
                        require(len(types) == 1 and types[0]["code"] == "Quantity"
                                and types[0].get("profile") == [R4 + "SimpleQuantity|4.0.1"],
                                f"unproved SimpleQuantity restriction {identity}")
            prohibited_choices = set()
            for path in ("Observation.value[x]", "Observation.component.value[x]"):
                element = selected[path]
                slicing = element.get("slicing", {})
                if slicing.get("rules") == "closed" and slicing.get("discriminator") == [{"type": "type", "path": "$this"}]:
                    slices = [e for e in selected_definition["snapshot"]["element"] if e["path"] == path and e["id"] != path]
                    if slices and all(e["max"] == "0" for e in slices):
                        require({t["code"] for e in slices for t in e["type"]} == {t["code"] for t in element["type"]},
                                "unproved prohibited choice slice")
                        prohibited_choices.add(path)

            def get(path, prohibited=False):
                return descriptor(inherited, profile, selected, observation, "Observation." + path,
                                  prohibited, prohibited_choices, component_fallbacks.get(path))
            value, absent = get("value[x]"), get("dataAbsentReason")
            if is_mobile:
                member, component = get("hasMember"), get("component")
                component_value, component_absence = get("component.value[x]", component is None), get("component.dataAbsentReason", component is None)
                range_ = get("referenceRange")
                low, high, text = get("referenceRange.low"), get("referenceRange.high"), get("referenceRange.text")
                require(None not in (range_, low, high, text), "unproved range occurrence")
                comparator = unique_child(inherited, low, "comparator")
                require(comparator == unique_child(inherited, high, "comparator"), "comparator descriptor changed")
                m = inherited["members"][comparator]
                require(not m["choice"] and not m["repeating"] and m["knownNames"] == ["comparator", "_comparator"]
                        and len(m["arms"]) == 1 and (m["arms"][0]["typeCode"], m["arms"][0]["representation"],
                        m["arms"][0]["wireKind"]) == ("code", "primitive", "string"), "unproved comparator reader")
                range_readers.add((range_, low, high, text, comparator))
            else:
                member = component = component_value = component_absence = None
            applications.append((identity, (is_mobile, value, absent, member, component, component_value, component_absence)))
        require(len(range_readers) == 1, "range reader family changed")
        # Use the existing literal Extension value[x] reader for primitive companions.
        extension = elements(definition(core, (CORE, R4 + "Extension", "4.0.1")))
        candidates = [i for i, m in enumerate(inherited["members"]) if m["logical"] == "extension"
                      and len(m["arms"]) == 1 and m["arms"][0]["typeCode"] == "Extension" and m["arms"][0]["shape"] is not None]
        require(len(candidates) == 1, "unproved Extension member")
        extension_value = unique_child(inherited, candidates[0], "value")
        require(set(inherited["members"][extension_value]["knownNames"]) == set(names(extension["Extension.value[x]"])),
                "unproved Extension choice")
        return rows, applications, range_readers.pop(), extension_value


def render_presence(inventory, core_path, mobile_path, compiler):
    rows, applications, readers, extension = inventory_applications(inventory, core_path, mobile_path)
    quote = canonical_json
    range_, low, high, text, comparator = readers
    absent = {layout[2] for _, layout in applications if layout[2] is not None}
    members = {layout[3] for _, layout in applications if layout[3] is not None}
    require(len(absent) == len(members) == 1, "unproved shared root readers")
    lines = [
        "enum GeneratedStaticObservationPresenceInvariants {",
        f"    static let rangeMember = {range_}", f"    static let lowMember = {low}",
        f"    static let highMember = {high}", f"    static let textMember = {text}",
        f"    static let comparatorMember = {comparator}", f"    static let extensionValueMember = {extension}",
        f"    static let absentMember = {absent.pop()}", f"    static let hasMember = {members.pop()}",
        "    enum Context: Equatable, Sendable {", "        case rootAbsence, rootResult, range, low, high", "    }",
        "    struct Rule: Sendable {", "        let id: Int", "        let canonicalRule: String", "        let plan: Int",
        "        let context: Context", "    }",
        "    struct Plan: Sendable {", "        let sha256: String", "        let base64: String", "    }",
        "    struct Layout: Sendable {",
        "        let mobile: Bool", "        let value: Int?", "        let absent: Int?", "        let hasMember: Int?",
        "        let component: Int?", "        let componentValue: Int?", "        let componentAbsent: Int?", "    }",
        "    static let rules: [Rule] = [",
    ]
    plans = {}
    contexts = ("rootAbsence", "rootResult", "range", "low", "high")
    for (identifier, row), (_, _, _, expression, expected), context in zip(rows, RULES, contexts):
        if expression not in plans:
            plan = subprocess.run([str(compiler.resolve())], input=expression.encode(), stdout=subprocess.PIPE, check=True, timeout=20).stdout
            require(0 < len(plan) <= 524_288 and json.loads(plan)["version"] == 2 and digest(plan) == expected,
                    "compiled presence plan changed")
            plans[expression] = (len(plans), expected, base64.b64encode(plan).decode())
        index, _, _ = plans[expression]
        lines.append(f"        .init(id: {identifier}, canonicalRule: {quote(quote(row))}, plan: {index}, context: .{context}),")
    lines += ["    ]", "    static let plans: [Plan] = ["]
    for _, expected, encoded in plans.values():
        lines += [f"        .init(sha256: {quote(expected)}, base64: \"\"\"", *["            " + s for s in textwrap.wrap(encoded, 100)],
                  '            """),']
    lines += ["    ]", "    static let layouts: [Layout] = ["]
    require(len({tuple(identity) for identity, _ in applications}) == len(applications), "duplicate selected profile")
    layouts = list(dict.fromkeys(layout for _, layout in applications))
    def swift(value):
        return "nil" if value is None else quote(value)
    for mobile, value, absent, member, component, component_value, component_absent in layouts:
        lines.append(f"        .init(mobile: {swift(mobile)}, value: {swift(value)}, absent: {swift(absent)}, hasMember: {swift(member)}, "
                     f"component: {swift(component)}, componentValue: {swift(component_value)}, componentAbsent: {swift(component_absent)}),")
    lines += ["    ]", "    static let profiles: [[String]: Int] = ["]
    for identity, layout in applications:
        lines.append(f"        {quote(identity)}: {layouts.index(layout)},")
    return "\n".join(lines + ["    ]", "}", ""])

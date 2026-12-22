# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

"""Exact occurrence descriptors for the two common inherited R4 element invariants."""

from collections import defaultdict

from generate_grove_fhir_profile_validation import (
    FHIR, STRUCTURAL_WIRE_KINDS, canonical_json, element_rules, literal_absolute_url, required_imposed_profiles, rows,
)

EXPRESSIONS = {
    "ele-1": ("Element", "hasValue() or (children().count() > id.count())", "element"),
    "ext-1": ("Extension", "extension.exists() != value.exists()", "extension"),
}
CORE = "hl7.fhir.r4.core#4.0.1"
PROVED_PRIMITIVES = {
    "string", "markdown", "code", "id", "boolean", "integer", "unsignedInt", "positiveInt",
    "decimal", "dateTime", "instant", "uri", "url", "canonical",
}


def core_definition(index, source, code):
    candidates = index.resolve(source, FHIR + code + "|4.0.1")
    if len(candidates) != 1 or candidates[0][0] != CORE:
        return None
    key = candidates[0]
    resource = index.resources[key]
    return (key, rows(resource)) if resource.get("snapshot", {}).get("element") else None


def core_chain(index, source, resource_type, parts):
    definition = core_definition(index, source, resource_type)
    if definition is None:
        return None
    _, elements = definition
    path = resource_type
    previous = None
    result = []
    for field in parts:
        current = elements.get(path + "." + field)
        if current is None and previous is not None:
            types = previous.get("type", [])
            if len(types) != 1 or types[0]["code"] in {"BackboneElement", "Resource"}:
                return None
            definition = core_definition(index, source, types[0]["code"])
            if definition is None:
                return None
            _, elements = definition
            current = elements.get(types[0]["code"] + "." + field)
        if current is None or current["id"] != current["path"] or current.get("contentReference"):
            return None
        result.append((current, elements))
        previous, path = current, current["id"]
    return result


def wire_kind(code):
    if code == "Extension":
        return "object"
    return next((kind for kind, codes in STRUCTURAL_WIRE_KINDS.items() if code in codes), None)


class Projection:
    def __init__(self, index):
        self.index = index
        self.members, self.shapes, self.fields = [], [], []
        self.member_ids, self.shape_ids, self.field_ids = {}, {}, {}
        self.reasons = defaultdict(int)
        self.core_cache = {}
        self.chain_cache = {}

    @staticmethod
    def intern(table, ids, value):
        token = canonical_json(value)
        if token not in ids:
            ids[token] = len(table)
            table.append(value)
        return ids[token]

    def definition(self, source, code):
        key = (source, code)
        if key not in self.core_cache:
            self.core_cache[key] = core_definition(self.index, source, code)
        return self.core_cache[key]

    def shape(self, source, code, original, elements, *, allow_typed_extension=False, descendant_depth=0):
        if code == "BackboneElement":
            prefix = original["id"]
            child_elements = elements
        else:
            definition = self.definition(source, code)
            if definition is None:
                return None
            _, child_elements = definition
            prefix = code
        children = []
        for child in child_elements.values():
            if (child["id"] == child["path"] and child["id"].startswith(prefix + ".")
                    and child["id"].count(".") == prefix.count(".") + 1):
                field = child["id"].rsplit(".", 1)[-1]
                # The component discriminator has its own exact literal reader.
                depth = 0 if prefix == "Observation.component" and field == "code" else descendant_depth
                member = self.member(source, field, child, child, child_elements,
                                     allow_typed_extension=allow_typed_extension, descendant_depth=depth)
                if member is None:
                    return None
                children.append(member)
        if not children:
            return None
        return self.intern(self.shapes, self.shape_ids, {"children": children})

    def member(self, source, field, element, original, elements, *, target=False, allow_typed_extension=False, descendant_depth=0):
        choice = field.endswith("[x]")
        logical = field[:-3] if choice else field
        base_max = original.get("max")
        if base_max not in {"1", "*"} or original.get("sliceName"):
            return None
        # Pinned effective wire multiplicity, independent of a narrowed profile maximum.
        if element is not original and (element.get("base", {}).get("max") != base_max
                or element.get("base", {}).get("path", "").rsplit(".", 1)[-1] != field):
            return None
        core_types = [x["code"] for x in original.get("type", [])]
        selected = [x["code"] for x in element.get("type", [])]
        if len(set(core_types)) != len(core_types) or len(set(selected)) != len(selected):
            return None
        if not set(selected) <= set(core_types) or (not choice and len(core_types) > 1):
            return None
        # Core Extension.extension is an open URL-sliced aggregate. Its physical
        # child occurrences establish extension.exists(), independently of slice membership.
        aggregate_extension_child = (
            not target and element is original and original["id"] == "Extension.extension"
            and core_types == ["Extension"] and base_max == "*"
            and original.get("slicing", {}).get("rules") == "open"
            and original["slicing"].get("discriminator") == [{"type": "value", "path": "url"}]
        )
        # A typed object can carry this open aggregate independently of slice membership.
        typed_extension = (
            allow_typed_extension and original["id"] in {"Period.extension", "Quantity.extension", "SampledData.extension"}
            and core_types == ["Extension"]
            and base_max == "*" and original.get("base", {}).get("path") == "Element.extension"
            and original.get("slicing", {}).get("rules") == "open"
            and original["slicing"].get("discriminator") == [{"type": "value", "path": "url"}]
            and original["slicing"].get("ordered", False) is False
        )
        names, arms = [], []
        if not core_types and not choice:
            names = [logical, "_" + logical]
        for code in core_types:
            name = logical + code[:1].upper() + code[1:] if choice else logical
            if not name.isascii() or any(c not in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789" for c in name):
                return None
            names.extend([name, "_" + name])
            kind = wire_kind(code)
            if descendant_depth > 0 and original["id"] == "Observation.component.value[x]" and code in {"Range", "Ratio", "SampledData"}:
                kind = "object"
            if (code not in selected or kind is None or original.get("contentReference")
                    or (original.get("slicing") and not (aggregate_extension_child or typed_extension))):
                continue
            scalar = code == "http://hl7.org/fhirpath/System.String"
            representation = "scalar" if scalar else "object" if kind == "object" else "primitive"
            if representation == "primitive" and code not in PROVED_PRIMITIVES:
                continue
            if target and scalar:
                continue  # Backing Element.id is not a separately established Element occurrence.
            prove_shape = representation == "object" and (target or descendant_depth > 0)
            child_shape = (self.shape(source, code, original, elements,
                                      allow_typed_extension=allow_typed_extension
                                      and (descendant_depth > 0 or code in {"Period", "Quantity", "SampledData"}),
                                      descendant_depth=max(0, descendant_depth - 1))
                           if prove_shape else None)
            if prove_shape and child_shape is None:
                continue
            arms.append({"name": name, "wireKind": kind, "representation": representation, "shape": child_shape, "typeCode": code})
        if target and not arms:
            return None
        return self.intern(self.members, self.member_ids, {
            "logical": logical, "choice": choice, "repeating": base_max == "*",
            "knownNames": names, "arms": arms,
        })

    def path(self, identity, resource_type, parts, elements):
        key = (identity[0], resource_type, tuple(parts))
        if key not in self.chain_cache:
            self.chain_cache[key] = core_chain(self.index, *key)
        chain = self.chain_cache[key]
        if chain is None:
            return None
        descriptors = []
        for i, (original, original_elements) in enumerate(chain):
            path = ".".join([resource_type, *parts[:i + 1]])
            member = self.member(identity[0], parts[i], elements[path], original, original_elements,
                                 target=i == len(chain) - 1)
            if member is None or not self.members[member]["arms"]:
                return None
            descriptors.append(member)
        return descriptors


def fixed_extension_url(element, core_url):
    """Only the original mandatory R4 Extension.url wire member with one fixed URI."""
    if (element is None or element.get("min") != 1 or element.get("max") != "1"
            or element.get("type") != core_url.get("type") or element.get("contentReference")
            or element.get("isModifier", False) is not False
            or element.get("slicing") or element.get("base", {}).get("path") != "Extension.url"
            or set(k for k in element if k.startswith(("fixed", "pattern"))) != {"fixedUri"}):
        return None
    value = element["fixedUri"]
    return value if isinstance(value, str) and literal_absolute_url(value) else None


def extension_slice_selectors(index, source, aggregate, elements):
    """Prove every sibling of one unordered URL-discriminated Extension collection."""
    slicing = aggregate.get("slicing", {})
    if (slicing.get("discriminator") != [{"type": "value", "path": "url"}]
            or slicing.get("ordered", False) is not False or slicing.get("rules") not in {"open", "closed"}
            or aggregate.get("type") != [{"code": "Extension"}] or aggregate.get("max") == "0"
            or aggregate.get("isModifier", False) is not False
            or any(k.startswith(("fixed", "pattern")) for k in aggregate)):
        return {}
    definition = core_definition(index, source, "Extension")
    if definition is None:
        return {}
    core_key, core = definition
    core_url = core["Extension.url"]
    prefix = aggregate["id"] + ":"
    siblings = [e for e in elements.values() if e["id"].startswith(prefix) and e["path"] == aggregate["path"]]
    selectors = {}
    used = set()
    for sibling in siblings:
        name = sibling.get("sliceName")
        if (not isinstance(name, str) or not name or any(c in name for c in "/:.")
                or sibling["id"] != prefix + name or sibling.get("slicing") or sibling.get("contentReference")
                or sibling.get("base") != aggregate.get("base")
                or sibling.get("isModifier", False) is not False
                or any(k.startswith(("fixed", "pattern")) for k in sibling)):
            return {}
        types = sibling.get("type", [])
        if (len(types) != 1 or types[0].get("code") != "Extension" or set(types[0]) != {"code", "profile"}
                or len(types[0]["profile"]) != 1):
            return {}
        candidates = index.resolve(source, types[0]["profile"][0])
        if len(candidates) != 1:
            return {}
        key = candidates[0]
        profile = index.resources[key]
        if (profile.get("type") != "Extension" or profile.get("kind") != "complex-type"
                or profile.get("derivation") != "constraint" or profile.get("abstract") is True
                or profile.get("baseDefinition") not in {FHIR + "Extension", FHIR + "Extension|4.0.1"}
                or index.resolve(key[0], profile["baseDefinition"]) != [core_key]
                or not profile.get("snapshot", {}).get("element")):
            return {}
        profile_elements = rows(profile)
        root = profile_elements.get("Extension")
        if (root is None or root.get("path") != "Extension" or root.get("isModifier", False) is not False
                or any(k.startswith(("fixed", "pattern")) for k in root)):
            return {}
        url = fixed_extension_url(profile_elements.get("Extension.url"), core_url)
        if url is None or url != profile.get("url") or url in used:
            return {}
        local_url = elements.get(sibling["id"] + ".url")
        if local_url is not None and fixed_extension_url(local_url, core_url) != url:
            return {}
        used.add(url)
        selectors[sibling["id"]] = {"url": url, "profile": list(key[:3]), "element": sibling["id"]}
    return selectors


def append_url_slice_fields(projection, index, report, profiles, snapshots):
    """Extend only existing proved aggregate paths, retaining their descriptor and field indices."""
    rules = report["rules"]
    applications = 0
    for profile in profiles:
        identity = tuple(profile["identity"])
        row = snapshots[identity]
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        prohibited = set(row["prohibitedElements"])
        unmapped = set(profile["unmappedRuleIDs"])
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if identifier in unmapped and rule["kind"] == "constraint" and rule["value"].get("key") in EXPRESSIONS:
                by_element[rule["element"]].append(identifier)
        new_fields = []
        for field_index in profile["fieldIndexes"]:
            field = projection.fields[field_index]
            member = projection.members[field["target"]]
            if (member["logical"] != "extension" or not member["repeating"]
                    or [arm["typeCode"] for arm in member["arms"]] != ["Extension"]):
                continue
            aggregate_id = rules[field["checks"][0]["ruleID"]]["element"]
            aggregate = elements[aggregate_id]
            for slice_id, selector in extension_slice_selectors(index, identity[0], aggregate, elements).items():
                if slice_id in prohibited:
                    continue
                element = elements[slice_id]
                checks = []
                for identifier in by_element[slice_id]:
                    rule = rules[identifier]
                    value = rule["value"]
                    source, expression, predicate = EXPRESSIONS[value["key"]]
                    if (rule.get("path") != element["path"] or ("constraint", value) not in list(element_rules(element))
                            or value.get("expression") != expression or value.get("severity") != "error"
                            or value.get("source") not in {FHIR + source, FHIR + source + "|4.0.1"}):
                        raise ValueError(f"inherited slice invariant provenance disagreement: {identity} {slice_id}")
                    checks.append({"ruleID": identifier, "predicate": predicate})
                if checks:
                    new_fields.append(projection.intern(projection.fields, projection.field_ids, {
                        "parents": field["parents"], "target": field["target"], "checks": checks, "urlSlice": selector,
                    }))
                    unmapped -= {check["ruleID"] for check in checks}
                    applications += len(checks)
        profile["fieldIndexes"].extend(new_fields)
        profile["unmappedRuleIDs"] = sorted(unmapped)
    projection.reasons["sliceRootOrDepth"] -= applications
    return applications


EFFECTIVE_PATH = "Observation.effective[x]"


def effective_choice_slices(index, source, elements):
    """Only the exact closed singleton R4 effective[x] partition by datatype."""
    root = elements.get(EFFECTIVE_PATH)
    chain = core_chain(index, source, "Observation", ["effective[x]"])
    if root is None or chain is None:
        return None
    original, original_elements = chain[0]
    slicing = root.get("slicing", {})
    if (root.get("path") != EFFECTIVE_PATH or root.get("max") != "1"
            or any(root.get(k) for k in ("contentReference", "modifierExtension", "sliceName", "sliceIsConstraining"))
            or any(k.startswith(("fixed", "pattern")) for k in root)
            or set(slicing) - {"discriminator", "ordered", "rules", "description"}
            or slicing.get("discriminator") != [{"type": "type", "path": "$this"}]
            or slicing.get("rules") != "closed" or slicing.get("ordered", False) is not False
            or root.get("base") != original.get("base") or original.get("max") != "1"):
        return None
    types = root.get("type", [])
    if not types or any(t not in ({"code": "Period"}, {"code": "dateTime"}) for t in types):
        return None
    selected = {t["code"] for t in types}
    if len(selected) != len(types) or not selected <= {t["code"] for t in original.get("type", [])}:
        return None
    prefix = EFFECTIVE_PATH + ":"
    slices = {}
    sibling_types = set()
    for element in elements.values():
        if not element["id"].startswith(prefix) or element["path"] != EFFECTIVE_PATH:
            continue
        name = element.get("sliceName")
        if (not isinstance(name, str) or not name or any(c in name for c in "/:.")
                or element["id"] != prefix + name or element.get("slicing") or element.get("contentReference")
                or element.get("sliceIsConstraining") or element.get("modifierExtension")
                or element.get("base") != root.get("base")
                or element.get("max") not in {"0", "1"}
                or any(k.startswith(("fixed", "pattern")) for k in element)):
            return None
        types = element.get("type", [])
        if len(types) != 1 or any(t not in ({"code": "Period"}, {"code": "dateTime"}) for t in types):
            return None
        code = types[0]["code"]
        if code in sibling_types or (code not in selected and element.get("min") != 0):
            return None
        sibling_types.add(code)
        # A derived aggregate can narrow away an inherited optional sibling. That type
        # cannot supply occurrence evidence under the narrowed effective wire shape.
        if code in selected:
            slices[element["id"]] = code
    if set(slices.values()) != selected:
        return None
    return original, original_elements, slices


def effective_descendant_path(projection, index, source, elements, slice_id, code, element_id, prohibited):
    """Resolve a selected choice's explicit child path through the exact R4 datatype."""
    relative = element_id[len(slice_id) + 1:]
    url_slice = None
    if ":" in relative:
        # One terminal URL-sliced Extension aggregate, using the existing selector proof.
        if relative.count(":") != 1 or "." in relative.split(":")[1]:
            return None
        aggregate_id = element_id.rsplit(":", 1)[0]
        aggregate = elements.get(aggregate_id)
        if aggregate is None:
            return None
        url_slice = extension_slice_selectors(index, source, aggregate, elements).get(element_id)
        if url_slice is None:
            return None
        relative = relative.rsplit(":", 1)[0]
    parts = relative.split(".")
    if not parts or len(parts) > 2 or any("[" in part or part == "modifierExtension" for part in parts):
        return None
    chain = core_chain(index, source, code, parts)
    if chain is None:
        return None
    descriptors = []
    for i, (original, original_elements) in enumerate(chain):
        path = slice_id + "." + ".".join(parts[:i + 1])
        current = elements.get(path)
        if (path in prohibited or current is None or current.get("path") != EFFECTIVE_PATH + "." + ".".join(parts[:i + 1])
                or any(current.get(k) for k in ("contentReference", "sliceName", "sliceIsConstraining", "modifierExtension"))
                or (current.get("slicing") and (i != len(parts) - 1 or parts[-1] != "extension"))):
            return None
        target = i == len(parts) - 1
        member = projection.member(source, parts[i], current, original, original_elements, target=target,
                                   allow_typed_extension=True)
        if member is None or not projection.members[member]["arms"]:
            return None
        descriptors.append(member)
    return descriptors, url_slice


def append_effective_choice_fields(projection, index, report, profiles, snapshots):
    """Append the proved effectiveDateTime/Period branch, plus exact child Extension paths."""
    rules = report["rules"]
    applications = 0
    for profile in profiles:
        identity = tuple(profile["identity"])
        row = snapshots[identity]
        if row["type"] != "Observation":
            continue
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        proof = effective_choice_slices(index, identity[0], elements)
        if proof is None:
            continue
        original, original_elements, slices = proof
        root = elements[EFFECTIVE_PATH]
        prohibited = set(row["prohibitedElements"])
        if EFFECTIVE_PATH in prohibited:
            continue
        unmapped = set(profile["unmappedRuleIDs"])
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if identifier in unmapped and rule["kind"] == "constraint" and rule["value"].get("key") in EXPRESSIONS:
                by_element[rule["element"]].append(identifier)
        parent = projection.member(identity[0], "effective[x]", root, original, original_elements)
        root_target = projection.member(identity[0], "effective[x]", root, original, original_elements, target=True,
                                        allow_typed_extension=True)
        if parent is None or root_target is None:
            continue
        if ({arm["typeCode"] for arm in projection.members[parent]["arms"]} != set(slices.values())
                or {arm["typeCode"] for arm in projection.members[root_target]["arms"]} != set(slices.values())):
            continue
        for element_id, identifiers in by_element.items():
            if element_id in prohibited:
                continue
            if element_id == EFFECTIVE_PATH:
                choice = {"type": None}
                descriptors, url_slice = [root_target], None
            else:
                slice_id = element_id.split(".", 2)[:2]
                slice_id = ".".join(slice_id)
                code = slices.get(slice_id)
                if code is None or slice_id in prohibited:
                    continue
                choice = {"type": code, "element": slice_id}
                if element_id == slice_id:
                    descriptors, url_slice = [root_target], None
                else:
                    descendant = effective_descendant_path(projection, index, identity[0], elements, slice_id, code, element_id, prohibited)
                    if descendant is None:
                        continue
                    children, url_slice = descendant
                    descriptors = [parent, *children]
            checks = []
            element = elements[element_id]
            target = projection.members[descriptors[-1]]
            for identifier in identifiers:
                rule = rules[identifier]
                value = rule["value"]
                source, expression, predicate = EXPRESSIONS[value["key"]]
                if (rule.get("path") != element["path"] or ("constraint", value) not in list(element_rules(element))
                        or value.get("expression") != expression or value.get("severity") != "error"
                        or value.get("source") not in {FHIR + source, FHIR + source + "|4.0.1"}):
                    raise ValueError(f"inherited effective choice provenance disagreement: {identity} {element_id}")
                if predicate == "extension" and [arm["typeCode"] for arm in target["arms"]] != ["Extension"]:
                    continue
                checks.append({"ruleID": identifier, "predicate": predicate})
            if checks:
                field = {"parents": descriptors[:-1], "target": descriptors[-1], "checks": checks, "effectiveChoice": choice}
                if url_slice is not None:
                    field["urlSlice"] = url_slice
                profile["fieldIndexes"].append(projection.intern(projection.fields, projection.field_ids, field))
                unmapped -= {check["ruleID"] for check in checks}
                applications += len(checks)
                if element_id == EFFECTIVE_PATH:
                    projection.reasons["ambiguousTarget"] -= len(checks)
                else:
                    projection.reasons["sliceRootOrDepth"] -= len(checks)
        profile["unmappedRuleIDs"] = sorted(unmapped)
    return applications


IDENTIFIER_CHILDREN = ("use", "type", "system", "value", "period", "assigner")


def prove_identifier_binding_selector(index, row, elements, rules, field):
    """The binding descriptor owns the complete signed type-pattern selection proof."""
    from generate_grove_fhir_required_bindings import identifier_slice_occurrence, Unproved

    rule_id = field["ruleID"]
    rule = rules[rule_id]
    selector = field["identifierSlice"]
    slice_id = row["type"] + ".identifier:" + selector["name"]
    use = elements.get(slice_id + ".use")
    if (rule_id not in row["snapshotRules"] or rule["kind"] != "binding"
            or rule["element"] != slice_id + ".use" or use is None
            or rule.get("path") != use["path"] or ("binding", rule["value"]) not in list(element_rules(use))):
        raise ValueError(f"identifier selector has no exact binding obligation: {row['identity']} {slice_id}")
    try:
        proof = identifier_slice_occurrence(index, row, elements, use)
    except Unproved as error:
        raise ValueError(f"identifier selector wire proof disagreement: {row['identity']} {slice_id}") from error
    if proof != (field["name"], field["kind"], field["repeating"], selector):
        raise ValueError(f"identifier selector descriptor disagreement: {row['identity']} {slice_id}")
    return slice_id


def append_identifier_slice_fields(projection, index, report, profiles, snapshots, bindings):
    """Use only the existing proved IdentifierUse selectors and direct typed child paths."""
    rules = report["rules"]
    binding_profiles = {tuple(profile["identity"]): profile for profile in bindings["profiles"]}
    applications = 0
    for profile in profiles:
        identity = tuple(profile["identity"])
        row = snapshots[identity]
        resource_type = row["type"]
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        prohibited = set(row["prohibitedElements"])
        unmapped = set(profile["unmappedRuleIDs"])
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if identifier in unmapped and rule["kind"] == "constraint" and rule["value"].get("key") == "ele-1":
                by_element[rule["element"]].append(identifier)
        seen = set()
        for binding_index in binding_profiles[identity]["fieldIndexes"]:
            binding = bindings["fields"][binding_index]
            if "identifierSlice" not in binding:
                continue
            slice_id = prove_identifier_binding_selector(index, row, elements, rules, binding)
            if slice_id in seen:
                raise ValueError(f"duplicate identifier selector: {identity} {slice_id}")
            seen.add(slice_id)
            if slice_id in prohibited:
                continue
            original_chain = core_chain(index, identity[0], resource_type, ["identifier"])
            if original_chain is None:
                continue
            original, original_elements = original_chain[0]
            parent = projection.member(identity[0], "identifier", elements[slice_id], original, original_elements)
            if parent is None or not projection.members[parent]["arms"]:
                continue
            for leaf in ("", *IDENTIFIER_CHILDREN):
                element_id = slice_id + ("." + leaf if leaf else "")
                if element_id in prohibited or not by_element[element_id]:
                    continue
                element = elements[element_id]
                path = resource_type + ".identifier" + ("." + leaf if leaf else "")
                if (element.get("path") != path or any(element.get(k) for k in (
                        "slicing", "sliceIsConstraining", "contentReference", "modifierExtension"))
                        or (leaf and (element.get("sliceName") or any(k.startswith(element_id + ":") for k in elements)))):
                    continue
                if leaf:
                    chain = core_chain(index, identity[0], resource_type, ["identifier", leaf])
                    if chain is None:
                        continue
                    target_original, target_elements = chain[-1]
                else:
                    target_original, target_elements = original, original_elements
                if (element.get("isModifier", False) is not target_original.get("isModifier", False)
                        or element.get("isModifierReason") != target_original.get("isModifierReason")):
                    continue
                target = projection.member(identity[0], leaf or "identifier", element, target_original, target_elements, target=True)
                if target is None or not projection.members[target]["arms"]:
                    continue
                checks = []
                for identifier in by_element[element_id]:
                    rule = rules[identifier]
                    value = rule["value"]
                    source, expression, predicate = EXPRESSIONS[value["key"]]
                    if (rule.get("path") != path or ("constraint", value) not in list(element_rules(element))
                            or value.get("expression") != expression or value.get("severity") != "error"
                            or value.get("source") not in {FHIR + source, FHIR + source + "|4.0.1"}):
                        raise ValueError(f"inherited identifier invariant provenance disagreement: {identity} {element_id}")
                    checks.append({"ruleID": identifier, "predicate": predicate})
                profile["fieldIndexes"].append(projection.intern(projection.fields, projection.field_ids, {
                    "parents": [parent] if leaf else [], "target": target, "checks": checks,
                    "identifierSliceBindingField": binding_index,
                }))
                unmapped -= {check["ruleID"] for check in checks}
                applications += len(checks)
        profile["unmappedRuleIDs"] = sorted(unmapped)
    projection.reasons["sliceRootOrDepth"] -= applications
    return applications


COMPONENT_PATH = "Observation.component"
COMPONENT_CHILDREN = {"code", "value[x]", "dataAbsentReason", "interpretation", "extension", "referenceRange"}
QUANTITY_CHILDREN = {"value", "comparator", "unit", "system", "code", "extension"}
PRESSURE_COMPONENT_CODES = {"8480-6", "8462-4"}


def component_fixed_pressure_code(rules, identifiers, elements, occurrence, selector, element_id, target, prohibited):
    """Map the fixed literal only at a proved named pressure Quantity code."""
    path = occurrence + ".value[x]"
    if (element_id != path + ".code" or selector["system"] != "http://loinc.org"
            or selector["code"] not in PRESSURE_COMPONENT_CODES
            or target["repeating"] or target["choice"]
            or [arm["typeCode"] for arm in target["arms"]] != ["code"]):
        return None
    unit = elements[element_id]
    system = elements.get(path + ".system", {})
    if (unit.get("type") != [{"code": "code"}] or unit.get("fixedCode") != "mm[Hg]"
            or path + ".system" in prohibited or system.get("type") != [{"code": "uri"}]
            or system.get("fixedUri") != "http://unitsofmeasure.org"):
        return None
    for identifier in identifiers:
        rule = rules[identifier]
        if rule["kind"] == "fixedCode":
            if rule.get("path") != unit["path"] or rule["value"] != unit["fixedCode"]:
                raise ValueError(f"component fixed code inventory disagreement: {element_id}")
            return {"ruleID": identifier, "value": rule["value"]}
    return None


def component_descendant_path(projection, index, source, elements, occurrence_id, element_id, prohibited):
    """Direct component children and direct children of an explicitly selected Quantity choice."""
    relative = element_id[len(occurrence_id) + 1:].split(".")
    if (not relative or relative[0] not in COMPONENT_CHILDREN or len(relative) > 2
            or (len(relative) == 2 and (relative[0] != "value[x]" or relative[1] not in QUANTITY_CHILDREN))):
        return None
    descriptors = []
    for i, name in enumerate(relative):
        path = occurrence_id + "." + ".".join(relative[:i + 1])
        current = elements.get(path)
        if (path in prohibited or current is None or current.get("path") != COMPONENT_PATH + "." + ".".join(relative[:i + 1])
                or any(current.get(k) for k in ("contentReference", "sliceName", "sliceIsConstraining",
                                                "modifierExtension", "isModifier", "isModifierReason"))
                or (name != "extension" and any(key.startswith(path + ":") for key in elements))):
            return None
        if "slicing" in current:
            slicing = current["slicing"]
            if (i != len(relative) - 1 or name != "extension" or not isinstance(slicing, dict)
                    or set(slicing) - {"discriminator", "ordered", "rules", "description"}
                    or slicing.get("discriminator") != [{"type": "value", "path": "url"}]
                    or slicing.get("rules") != "open" or slicing.get("ordered", False) is not False):
                return None
        if i == 0:
            chain = core_chain(index, source, "Observation", ["component", name])
            if len(relative) == 2 and current.get("type") != [{"code": "Quantity"}]:
                return None
        else:
            chain = core_chain(index, source, "Quantity", [name])
        if chain is None:
            return None
        original, original_elements = chain[-1]
        if current.get("base") != original.get("base"):
            return None
        target = i == len(relative) - 1
        member = projection.member(source, name, current, original, original_elements, target=target,
                                   allow_typed_extension=True)
        if member is None or not projection.members[member]["arms"]:
            return None
        descriptors.append(member)
    return descriptors


def append_component_occurrence_fields(projection, index, report, profiles, snapshots):
    """Append inherited checks at proved named component occurrences."""
    from generate_grove_fhir_required_bindings import component_slice_selectors

    rules = report["rules"]
    partitions, partition_ids, partition_sources = [], {}, {}
    applications = fixed_applications = 0
    for profile in profiles:
        identity = tuple(profile["identity"])
        row = snapshots[identity]
        if row["type"] != "Observation":
            continue
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        proof = component_slice_selectors(index, row, elements)
        if proof is None:
            continue
        closed, selectors = proof
        prohibited = set(row["prohibitedElements"])
        if prohibited.intersection({COMPONENT_PATH, *selectors}):
            continue
        original, original_elements = core_chain(index, identity[0], "Observation", ["component"])[0]
        root = elements[COMPONENT_PATH]
        parent = projection.member(identity[0], "component", root, original, original_elements)
        root_target = projection.member(identity[0], "component", root, original, original_elements, target=True)
        if parent is None or root_target is None:
            continue
        arms = projection.members[root_target]["arms"]
        if len(arms) != 1 or arms[0]["typeCode"] != "BackboneElement" or arms[0]["shape"] is None:
            continue
        partition = {"closed": closed, "patterns": list(selectors.values()), "shape": arms[0]["shape"]}
        roles = {key: offset for offset, key in enumerate(selectors)}
        unmapped = set(profile["unmappedRuleIDs"])
        by_element, fixed_by_element = defaultdict(list), defaultdict(list)
        fixed_codes = []
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if identifier in unmapped and rule["kind"] == "constraint" and rule["value"].get("key") in EXPRESSIONS:
                by_element[rule["element"]].append(identifier)
            if identifier in unmapped and rule["kind"] == "fixedCode":
                fixed_by_element[rule["element"]].append(identifier)
        for element_id, identifiers in by_element.items():
            occurrence_id = ".".join(element_id.split(".", 2)[:2])
            if occurrence_id not in selectors or element_id in prohibited:
                continue
            if element_id == occurrence_id:
                descriptors = [root_target]
            else:
                children = component_descendant_path(projection, index, identity[0], elements, occurrence_id, element_id, prohibited)
                if children is None:
                    continue
                descriptors = [parent, *children]
            checks = []
            element = elements[element_id]
            target = projection.members[descriptors[-1]]
            for identifier in identifiers:
                rule = rules[identifier]
                value = rule["value"]
                source, expression, predicate = EXPRESSIONS[value["key"]]
                if (rule.get("path") != element["path"] or ("constraint", value) not in list(element_rules(element))
                        or value.get("expression") != expression or value.get("severity") != "error"
                        or value.get("source") not in {FHIR + source, FHIR + source + "|4.0.1"}):
                    raise ValueError(f"inherited component invariant provenance disagreement: {identity} {element_id}")
                if predicate == "extension" and [arm["typeCode"] for arm in target["arms"]] != ["Extension"]:
                    continue
                checks.append({"ruleID": identifier, "predicate": predicate})
            if checks:
                partition_index = projection.intern(partitions, partition_ids, partition)
                partition_sources.setdefault(partition_index, (identity[0], original, original_elements))
                field = {"parents": descriptors[:-1], "target": descriptors[-1], "checks": checks,
                         "componentOccurrence": {"element": occurrence_id, "partition": partition_index,
                                                 "pattern": roles[occurrence_id]}}
                field_index = projection.intern(projection.fields, projection.field_ids, field)
                profile["fieldIndexes"].append(field_index)
                if element_id in fixed_by_element and (fixed := component_fixed_pressure_code(
                    rules, fixed_by_element[element_id], elements, occurrence_id, selectors[occurrence_id], element_id,
                    target, prohibited,
                )):
                    fixed_codes.append({"fieldIndex": field_index, **fixed})
                    unmapped.remove(fixed["ruleID"])
                unmapped -= {check["ruleID"] for check in checks}
                applications += len(checks)
                projection.reasons["sliceRootOrDepth"] -= len(checks)
        if fixed_codes:
            profile["componentFixedCodes"] = fixed_codes
            fixed_applications += len(fixed_codes)
        profile["unmappedRuleIDs"] = sorted(unmapped)
    # Keep selection shapes separate from invariant targets. Read the component's
    # direct wire members, choice objects and their immediate object children.
    for partition_index, (source, original, elements) in partition_sources.items():
        selection_shape = projection.shape(source, "BackboneElement", original, elements,
                                           allow_typed_extension=True, descendant_depth=2)
        if selection_shape is None:
            raise ValueError("component selection shape disagrees with the proved core component")
        partitions[partition_index]["shape"] = selection_shape
    return applications, fixed_applications, partitions


def generated_inherited_invariants(index, report, direct, nested, bindings=None):
    for key, (source, expression, _) in EXPRESSIONS.items():
        definition = core_definition(index, CORE, source)
        if definition is None:
            raise ValueError(f"missing inherited invariant authority {source}")
        _, elements = definition
        constraint = [x for x in elements[source].get("constraint", []) if x["key"] == key]
        if len(constraint) != 1 or constraint[0]["expression"] != expression or constraint[0]["severity"] != "error":
            raise ValueError(f"unsupported inherited invariant authority {key}")

    projection = Projection(index)
    rules = report["rules"]
    snapshots = {tuple(row["identity"]): row for row in report["snapshots"]}
    nested_profiles = {tuple(row["identity"]): row for row in nested["profiles"]}
    profiles = []
    for direct_profile in direct["profiles"]:
        identity = direct_profile["identity"]
        row = snapshots[tuple(identity)]
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        sliced = {identifier.split(":", 1)[0] for identifier in elements if ":" in identifier}
        prohibited = set(row["prohibitedElements"])
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if rule["kind"] == "constraint" and rule["value"].get("key") in EXPRESSIONS:
                by_element[rule["element"]].append(identifier)
        field_indices = []
        for element_id, identifiers in by_element.items():
            element = elements[element_id]
            parts = element["path"].split(".")
            if len(parts) < 2 or len(parts) > 9 or element_id != element["path"] or parts[0] != row["type"]:
                projection.reasons["sliceRootOrDepth"] += len(identifiers)
                continue
            path = [".".join(parts[:i]) for i in range(2, len(parts) + 1)]
            ancestors = [elements.get(prefix) for prefix in path[:-1]]
            if (element_id in prohibited or any(x in prohibited for x in path[:-1])
                    or any(member is None or member["id"] != member["path"] or member.get("contentReference")
                           or member.get("slicing") or member["id"] in sliced
                           or "[" in member["id"].rsplit(".", 1)[-1] for member in ancestors)
                    or any(part in {"contained", "modifierExtension", "implicitRules"} for part in parts[1:])):
                projection.reasons["ambiguousOrProhibitedAncestor"] += len(identifiers)
                continue
            # The inherited invariant on an unsliced base Extension member applies to every
            # physical occurrence. No slice-specific constraint or child of a sliced path is projected.
            base_extension = element.get("type") == [{"code": "Extension"}] and parts[-1] == "extension"
            if (element.get("contentReference") or ((element.get("slicing") or element_id in sliced) and not base_extension)):
                projection.reasons["ambiguousTarget"] += len(identifiers)
                continue
            descriptors = projection.path(identity, row["type"], parts[1:], elements)
            if descriptors is None:
                projection.reasons["unprovedWirePath"] += len(identifiers)
                continue
            checks = []
            for identifier in identifiers:
                rule = rules[identifier]
                value = rule["value"]
                source, expression, predicate = EXPRESSIONS[value["key"]]
                if (rule.get("path") != element["path"] or ("constraint", value) not in list(element_rules(element))
                        or value.get("expression") != expression or value.get("severity") != "error"
                        or value.get("source") not in {FHIR + source, FHIR + source + "|4.0.1"}):
                    raise ValueError(f"inherited invariant provenance disagreement: {identity} {element_id}")
                if predicate == "extension" and not base_extension:
                    projection.reasons["unprovedExtensionTarget"] += 1
                    continue
                checks.append({"ruleID": identifier, "predicate": predicate})
            if checks:
                field_indices.append(projection.intern(projection.fields, projection.field_ids, {
                    "parents": descriptors[:-1], "target": descriptors[-1], "checks": checks,
                }))
        previous = nested_profiles[tuple(identity)]
        added = {check["ruleID"] for i in field_indices for check in projection.fields[i]["checks"]}
        earlier_unmapped = set(previous["unmappedRuleIDs"])
        if not added <= earlier_unmapped:
            raise ValueError(f"overlapping or unowned inherited obligation: {identity}")
        profiles.append({
            "identity": identity, "fieldIndexes": field_indices,
            "effectiveRuleCount": previous["effectiveRuleCount"],
            "unmappedRuleIDs": sorted(earlier_unmapped - added),
            "unresolvedReferenceIDs": previous["unresolvedReferenceIDs"],
            "requiredImposedProfiles": previous["requiredImposedProfiles"],
            "unresolvedProfileReferenceIDs": previous["unresolvedProfileReferenceIDs"],
            "complete": False, "executionStatus": "unresolved",
        })
    url_slice_applications = append_url_slice_fields(projection, index, report, profiles, snapshots)
    effective_choice_applications = append_effective_choice_fields(projection, index, report, profiles, snapshots)
    identifier_slice_applications = append_identifier_slice_fields(projection, index, report, profiles, snapshots, bindings) if bindings is not None else 0
    component_applications, fixed_applications, partitions = append_component_occurrence_fields(projection, index, report, profiles, snapshots)
    return {"profiles": profiles, "members": projection.members, "shapes": projection.shapes,
            "fields": projection.fields, "excludedRuleCounts": dict(sorted(projection.reasons.items())),
            "urlSliceApplications": url_slice_applications,
            "effectiveChoiceApplications": effective_choice_applications,
            "identifierSliceApplications": identifier_slice_applications,
            "componentApplications": component_applications, "componentPartitions": partitions,
            "componentFixedCodeApplications": fixed_applications,
            "scope": "Exact inherited ele-1 and ext-1 at proved unsliced paths, selected URL-discriminated Extension slices, closed effective choice slices, selected type-pattern Identifier slices, and named code-pattern Observation component slices. Includes fixed UCUM pressure codes on proved Quantity paths."}


def inherited_swift(coverage, rules, quote, array):
    lines = ["", "    // Shared wire occurrence plans for inherited element invariants.",
             "    static let inheritedInvariantMembers: [InheritedInvariantEvaluator.Member] = ["]
    for member in coverage["members"]:
        lines.append(f'        .init(logical: {quote(member["logical"])}, choice: {str(member["choice"]).lower()}, '
                     f'knownNames: {array(member["knownNames"])}, arms: [')
        for arm in member["arms"]:
            shape = "nil" if arm["shape"] is None else str(arm["shape"])
            lines.append(f'            .init(name: {quote(arm["name"])}, repeating: {str(member["repeating"]).lower()}, '
                         f'wireKind: .{arm["wireKind"]}, representation: .{arm["representation"]}, '
                         f'typeCode: {quote(arm["typeCode"])}, shape: {shape}),')
        lines.append("        ]),")
    lines.extend(["    ]", "", "    static let inheritedInvariantShapes: [InheritedInvariantEvaluator.Shape] = ["])
    for shape in coverage["shapes"]:
        known_names = sorted({name for member in shape["children"] for name in coverage["members"][member]["knownNames"]})
        lines.append(f'        .init(children: {shape["children"]}, knownNames: {array(known_names)}),')
    lines.extend(["    ]", "", "    static let inheritedComponentPartitions: [InheritedInvariantEvaluator.ComponentPartition] = ["])
    for partition in coverage["componentPartitions"]:
        lines.append(f'        .init(closed: {str(partition["closed"]).lower()}, shape: {partition["shape"]}, patterns: [')
        for pattern in partition["patterns"]:
            lines.append(f'            .init(system: {quote(pattern["system"])}, code: {quote(pattern["code"])}),')
        lines.append("        ]),")
    lines.extend(["    ]", "", "    static let inheritedInvariantFields: [InheritedInvariantEvaluator.Field] = ["])
    for field in coverage["fields"]:
        selector = f', sliceURL: {quote(field["urlSlice"]["url"])}' if "urlSlice" in field else ""
        if "identifierSliceBindingField" in field:
            selector += f', identifierSliceBindingField: {field["identifierSliceBindingField"]}'
        if (choice_type := field.get("effectiveChoice", {}).get("type")) is not None:
            selector += f', choiceType: {quote(choice_type)}'
        if occurrence := field.get("componentOccurrence"):
            selector += f', component: .init(partition: {occurrence["partition"]}, pattern: {occurrence["pattern"]})'
        lines.append(f'        .init(parents: {field["parents"]}, target: {field["target"]}{selector}, checks: [')
        for check in field["checks"]:
            identifier = check["ruleID"]
            predicate = "extensionXOR" if check["predicate"] == "extension" else check["predicate"]
            lines.append(f'            .init(id: {identifier}, canonicalRule: {quote(canonical_json(rules[identifier]))}, predicate: .{predicate}),')
        lines.append("        ]),")
    lines.extend(["    ]", "", "    static let inheritedInvariantProfiles: [[String]: InheritedInvariantEvaluator.Profile] = ["])
    for profile in coverage["profiles"]:
        lines.append(f'        {array(profile["identity"])}: .init(fields: {profile["fieldIndexes"]}, '
                     f'unmappedRuleCount: {len(profile["unmappedRuleIDs"])}),')
    lines.extend(["    ]", "", "    static let componentFixedCodes: [[String]: [StructuralRuleEvaluator.ComponentFixedCode]] = ["])
    for profile in coverage["profiles"]:
        if fixed_codes := profile.get("componentFixedCodes"):
            lines.append(f'        {array(profile["identity"])}: [')
            for check in fixed_codes:
                identifier = check["ruleID"]
                lines.append(f'            .init(field: {check["fieldIndex"]}, rule: .init(id: {identifier}, '
                             f'canonicalRule: {quote(canonical_json(rules[identifier]))}, '
                             f'predicate: .literalCode({quote(check["value"])}, allowsPressureCode: true))),')
            lines.append("        ],")
    lines.append("    ]")
    return lines

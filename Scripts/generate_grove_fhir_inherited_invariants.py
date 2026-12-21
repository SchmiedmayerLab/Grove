# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

"""Exact occurrence descriptors for the two common inherited R4 element invariants."""

from collections import defaultdict

from generate_grove_fhir_profile_validation import (
    FHIR, STRUCTURAL_WIRE_KINDS, canonical_json, element_rules, required_imposed_profiles, rows,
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

    def shape(self, source, code, original, elements, *, allow_typed_extension=False, allow_coding_extension=False):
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
                member = self.member(source, field, child, child, child_elements, target=False,
                                     allow_typed_extension=allow_typed_extension,
                                     allow_coding_extension=allow_coding_extension)
                if member is None:
                    return None
                children.append(member)
        if not children:
            return None
        return self.intern(self.shapes, self.shape_ids, {"children": children})

    def member(self, source, field, element, original, elements, *, target=False, allow_typed_extension=False,
               allow_coding_extension=False, allow_nested_extension=False):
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
        # These aggregates are reached through independently proved singleton typed choices.
        typed_extension = (
            ((allow_typed_extension and original["id"] in {"Period.extension", "Quantity.extension", "Identifier.extension"})
             or (allow_coding_extension and original["id"] in {"CodeableConcept.extension", "Coding.extension"}))
            and core_types == ["Extension"]
            and base_max == "*" and original.get("base", {}).get("path") == "Element.extension"
            and original.get("slicing", {}).get("rules") == "open"
            and original["slicing"].get("discriminator") == [{"type": "value", "path": "url"}]
            and original["slicing"].get("ordered", False) is False
        )
        nested_extension_target = (
            allow_nested_extension and target and field == "extension"
            and original["id"] in NESTED_EXTENSION_MEMBERS
            and element.get("base") == original.get("base") == {"path": "Element.extension", "min": 0, "max": "*"}
            and element.get("type") == original.get("type") == [{"code": "Extension"}]
            and element.get("slicing") == original.get("slicing")
            and original.get("slicing", {}).get("rules") == "open"
            and original["slicing"].get("discriminator") == [{"type": "value", "path": "url"}]
            and original["slicing"].get("ordered", False) is False
            and not set(original["slicing"]) - {"discriminator", "rules", "description", "ordered"}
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
            if (code not in selected or kind is None or original.get("contentReference")
                    or (original.get("slicing") and not (aggregate_extension_child or typed_extension or nested_extension_target))):
                continue
            scalar = code == "http://hl7.org/fhirpath/System.String"
            representation = "scalar" if scalar else "object" if kind == "object" else "primitive"
            if representation == "primitive" and code not in PROVED_PRIMITIVES:
                continue
            if target and scalar:
                continue  # Backing Element.id is not a separately established Element occurrence.
            child_shape = (self.shape(source, code, original, elements, allow_typed_extension=allow_typed_extension and code in {"Period", "Quantity", "Identifier"},
                                      allow_coding_extension=allow_coding_extension and code in {"CodeableConcept", "Coding"})
                           if target and representation == "object" else None)
            if target and representation == "object" and child_shape is None:
                continue
            arms.append({"name": name, "wireKind": kind, "representation": representation, "shape": child_shape, "typeCode": code})
        if target and not arms:
            return None
        return self.intern(self.members, self.member_ids, {
            "logical": logical, "choice": choice, "repeating": base_max == "*",
            "knownNames": names, "arms": arms,
        })

    def path(self, identity, resource_type, parts, elements, *, allow_nested_extension=False):
        key = (identity[0], resource_type, tuple(parts))
        if key not in self.chain_cache:
            self.chain_cache[key] = core_chain(self.index, *key)
        chain = self.chain_cache[key]
        if chain is None:
            return None
        if allow_nested_extension:
            ancestors = [original.get("type", []) for original, _ in chain[:-1]]
            if any(len(types) != 1 for types in ancestors):
                return None
            datatypes = [types[0]["code"] for types in ancestors if types[0]["code"] != "BackboneElement"]
            if "Extension" in datatypes or len(datatypes) != len(set(datatypes)):
                return None
        descriptors = []
        for i, (original, original_elements) in enumerate(chain):
            path = ".".join([resource_type, *parts[:i + 1]])
            member = self.member(identity[0], parts[i], elements[path], original, original_elements,
                                 target=i == len(chain) - 1, allow_nested_extension=allow_nested_extension)
            if member is None or not self.members[member]["arms"]:
                return None
            descriptors.append(member)
        return descriptors


def fixed_extension_url(element, core_url):
    """Only the original mandatory R4 Extension.url wire member with one fixed URI."""
    if (element is None or element.get("min") != 1 or element.get("max") != "1"
            or element.get("type") != core_url.get("type") or element.get("contentReference")
            or element.get("slicing") or element.get("base", {}).get("path") != "Extension.url"
            or set(k for k in element if k.startswith(("fixed", "pattern"))) != {"fixedUri"}):
        return None
    value = element["fixedUri"]
    if not isinstance(value, str) or not value.startswith(("http://", "https://")) or not value.isascii():
        return None
    if len(value) > 4096 or any(ord(c) < 33 or ord(c) > 126 for c in value):
        return None
    return value


def extension_slice_selectors(index, source, aggregate, elements):
    """Prove every sibling of one unordered URL-discriminated Extension collection."""
    slicing = aggregate.get("slicing", {})
    if (slicing.get("discriminator") != [{"type": "value", "path": "url"}]
            or slicing.get("ordered", False) is not False or slicing.get("rules") not in {"open", "closed"}
            or aggregate.get("type") != [{"code": "Extension"}] or aggregate.get("max") == "0"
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
        if root is None or root.get("path") != "Extension" or any(k.startswith(("fixed", "pattern")) for k in root):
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


def append_identifier_slice_fields(projection, index, report, profiles, snapshots):
    """Use only the existing proved IdentifierUse selectors and direct typed child paths."""
    rules = report["rules"]
    bindings = report["requiredBindingCoverage"]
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


COMPONENT_PATH = "Observation.component"
COMPONENT_CHILDREN = {"code", "value[x]", "dataAbsentReason", "interpretation", "extension", "referenceRange"}
QUANTITY_CHILDREN = {"value", "comparator", "unit", "system", "code", "extension"}


def component_slice_selectors(index, source, elements):
    """Prove one complete unordered code-pattern partition on the original R4 component array."""
    from generate_grove_fhir_profile_validation import scalar_pattern, structural_wire_shape

    aggregate = elements.get(COMPONENT_PATH)
    chain = core_chain(index, source, "Observation", ["component"])
    code_chain = core_chain(index, source, "Observation", ["component", "code"])
    if aggregate is None or chain is None or code_chain is None:
        return None
    original, original_elements = chain[0]
    original_code, _ = code_chain[-1]
    slicing = aggregate.get("slicing", {})
    wire = {"field": "component", "repeating": True, "wireKind": "object"}
    if (aggregate.get("path") != COMPONENT_PATH or aggregate.get("max") == "0"
            or aggregate.get("type") != [{"code": "BackboneElement"}]
            or aggregate.get("base") != original.get("base")
            or structural_wire_shape(aggregate, original, "component") != wire
            or any(aggregate.get(k) for k in ("contentReference", "modifierExtension", "sliceName", "sliceIsConstraining"))
            or any(k.startswith(("fixed", "pattern")) for k in aggregate)
            or set(slicing) - {"discriminator", "ordered", "rules", "description"}
            or slicing.get("discriminator") != [{"type": "pattern", "path": "code"}]
            or slicing.get("rules") not in {"open", "closed"} or slicing.get("ordered", False) is not False):
        return None
    prefix = COMPONENT_PATH + ":"
    selectors = {}
    seen = set()
    for sibling in elements.values():
        if not sibling["id"].startswith(prefix) or sibling["path"] != COMPONENT_PATH:
            continue
        name = sibling.get("sliceName")
        if (not isinstance(name, str) or not name or any(c in name for c in "/:.")
                or sibling["id"] != prefix + name or sibling.get("type") != [{"code": "BackboneElement"}]
                or sibling.get("base") != aggregate.get("base")
                or structural_wire_shape(sibling, original, "component") != wire
                or any(sibling.get(k) for k in ("slicing", "contentReference", "modifierExtension", "sliceIsConstraining"))
                or any(k.startswith(("fixed", "pattern")) for k in sibling)):
            return None
        code = elements.get(sibling["id"] + ".code", {})
        if (code.get("path") != COMPONENT_PATH + ".code" or code.get("min") != 1 or code.get("max") != "1"
                or code.get("type") != [{"code": "CodeableConcept"}]
                or code.get("base") != original_code.get("base")
                or structural_wire_shape(code, original_code, "code") != {"field": "code", "repeating": False, "wireKind": "object"}
                or any(code.get(k) for k in ("slicing", "contentReference", "modifierExtension", "sliceName", "sliceIsConstraining"))
                or any(k.startswith(sibling["id"] + ".code:") for k in elements)):
            return None
        try:
            pattern = scalar_pattern(code)
        except (TypeError, ValueError, KeyError):
            return None
        if (pattern is None or not all(isinstance(value, str) and value.isascii() and 0 < len(value) <= 256
                                       for value in pattern.values())):
            return None
        pair = (pattern["system"], pattern["code"])
        if pair in seen:
            return None
        seen.add(pair)
        selectors[sibling["id"]] = pattern
    if not selectors:
        return None
    return original, original_elements, selectors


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
                or any(current.get(k) for k in ("contentReference", "sliceName", "sliceIsConstraining", "modifierExtension"))
                or (current.get("slicing") and (i != len(relative) - 1 or name != "extension"))):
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
        target = i == len(relative) - 1
        member = projection.member(source, name, current, original, original_elements, target=target,
                                   allow_typed_extension=True)
        if member is None or not projection.members[member]["arms"]:
            return None
        descriptors.append(member)
    return descriptors


def append_component_occurrence_fields(projection, index, report, profiles, snapshots):
    """Extend only an independently proved code-pattern component partition."""
    rules = report["rules"]
    bindings = report["requiredBindingCoverage"]
    binding_profiles = {tuple(profile["identity"]): profile for profile in bindings["profiles"]}
    applications = 0
    for profile in profiles:
        identity = tuple(profile["identity"])
        row = snapshots[identity]
        if row["type"] != "Observation":
            continue
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        proof = component_slice_selectors(index, identity[0], elements)
        if proof is None:
            continue
        original, original_elements, selectors = proof
        binding_selectors = {}
        for binding_index in binding_profiles[identity]["fieldIndexes"]:
            field = bindings["fields"][binding_index]
            selector = field.get("componentSlice")
            if selector is None:
                continue
            slice_id = COMPONENT_PATH + ":" + selector["name"]
            pattern = selectors.get(slice_id)
            if (pattern != {key: selector[key] for key in ("system", "code")}
                    or slice_id in binding_selectors or field["ruleID"] not in row["snapshotRules"]
                    or rules[field["ruleID"]]["element"] != slice_id + ".value[x]"):
                raise ValueError(f"component binding selector disagrees with inherited proof: {identity} {slice_id}")
            binding_selectors[slice_id] = binding_index
        root = elements[COMPONENT_PATH]
        prohibited = set(row["prohibitedElements"])
        if COMPONENT_PATH in prohibited:
            continue
        unmapped = set(profile["unmappedRuleIDs"])
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if identifier in unmapped and rule["kind"] == "constraint" and rule["value"].get("key") in EXPRESSIONS:
                by_element[rule["element"]].append(identifier)
        parent = projection.member(identity[0], "component", root, original, original_elements)
        root_target = projection.member(identity[0], "component", root, original, original_elements, target=True)
        if parent is None or root_target is None:
            continue
        arms = projection.members[root_target]["arms"]
        if len(arms) != 1 or arms[0]["typeCode"] != "BackboneElement" or arms[0]["shape"] is None:
            continue
        for element_id, identifiers in by_element.items():
            if element_id in prohibited:
                continue
            occurrence_id = ".".join(element_id.split(".", 2)[:2])
            if occurrence_id != COMPONENT_PATH and occurrence_id not in selectors:
                continue
            if occurrence_id in prohibited:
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
                field = {"parents": descriptors[:-1], "target": descriptors[-1], "checks": checks,
                         "componentOccurrence": {"element": occurrence_id}}
                if occurrence_id in selectors:
                    if occurrence_id in binding_selectors:
                        pattern = {"bindingField": binding_selectors[occurrence_id]}
                    else:
                        pattern = selectors[occurrence_id]
                    field["componentOccurrence"]["pattern"] = {**pattern, "shape": arms[0]["shape"]}
                profile["fieldIndexes"].append(projection.intern(projection.fields, projection.field_ids, field))
                unmapped -= {check["ruleID"] for check in checks}
                applications += len(checks)
                if occurrence_id != COMPONENT_PATH:
                    projection.reasons["sliceRootOrDepth"] -= len(checks)
                elif element_id == COMPONENT_PATH:
                    projection.reasons["ambiguousTarget"] -= len(checks)
                else:
                    projection.reasons["ambiguousOrProhibitedAncestor"] -= len(checks)
        profile["unmappedRuleIDs"] = sorted(unmapped)
    return applications


def append_identifier_collection_fields(projection, index, report, profiles, snapshots):
    """Extend the physical Identifier aggregate and explicit Extension collections of proved slices."""
    rules = report["rules"]
    bindings = report["requiredBindingCoverage"]["fields"]
    applications = 0
    for profile in profiles:
        identity = tuple(profile["identity"])
        row = snapshots[identity]
        existing = [projection.fields[i] for i in profile["fieldIndexes"]]
        selector_indices = sorted({field["identifierSliceBindingField"] for field in existing
                                  if "identifierSliceBindingField" in field})
        if not selector_indices:
            continue
        aggregate = row["type"] + ".identifier"
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        prohibited = set(row["prohibitedElements"])
        root = elements[aggregate]
        chain = core_chain(index, identity[0], row["type"], ["identifier"])
        if chain is None or aggregate in prohibited:
            continue
        original, original_elements = chain[0]
        if (root.get("type") != [{"code": "Identifier"}] or root.get("base") != original.get("base")
                or root.get("contentReference")):
            continue
        parent = projection.member(identity[0], "identifier", root, original, original_elements)
        root_target = projection.member(identity[0], "identifier", root, original, original_elements,
                                        target=True, allow_typed_extension=True)
        if parent is None or root_target is None:
            continue
        # The preceding signed selector proof already owns every sibling pattern.
        # Aggregate fields are unconditional and use that same original repeating R4 collection.
        candidates = {aggregate: (None, "")}
        candidates.update({aggregate + "." + leaf: (None, leaf) for leaf in (*IDENTIFIER_CHILDREN, "extension")})
        for binding_index in selector_indices:
            slice_id = prove_identifier_binding_selector(index, row, elements, rules, bindings[binding_index])
            if slice_id not in prohibited:
                candidates[slice_id + ".extension"] = (binding_index, "extension")
        unmapped = set(profile["unmappedRuleIDs"])
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if identifier in unmapped and rule["kind"] == "constraint" and rule["value"].get("key") in EXPRESSIONS:
                by_element[rule["element"]].append(identifier)
        for element_id, (binding_index, leaf) in candidates.items():
            if element_id in prohibited or not by_element[element_id]:
                continue
            element = elements[element_id]
            path = aggregate + ("." + leaf if leaf else "")
            if leaf:
                if (element.get("path") != path or any(element.get(k) for k in (
                        "sliceName", "sliceIsConstraining", "contentReference", "modifierExtension"))
                        or (element.get("slicing") and leaf != "extension")):
                    continue
                if leaf == "extension":
                    slicing = element.get("slicing", {})
                    if (element.get("type") != [{"code": "Extension"}] or (slicing and (
                            set(slicing) - {"discriminator", "rules", "ordered", "description"}
                            or slicing.get("discriminator") != [{"type": "value", "path": "url"}]
                            or slicing.get("rules") not in {"open", "closed"} or slicing.get("ordered", False) is not False))):
                        continue
                child_chain = core_chain(index, identity[0], row["type"], ["identifier", leaf])
                if child_chain is None:
                    continue
                child_original, child_elements = child_chain[-1]
                if element.get("base") != child_original.get("base"):
                    continue
                target = projection.member(identity[0], leaf, element, child_original, child_elements,
                                           target=True, allow_typed_extension=True)
            else:
                target = root_target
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
                    raise ValueError(f"inherited identifier collection provenance disagreement: {identity} {element_id}")
                if predicate == "extension" and leaf != "extension":
                    continue
                checks.append({"ruleID": identifier, "predicate": predicate})
            if checks:
                field = {"parents": [parent] if leaf else [], "target": target, "checks": checks,
                         "identifierCollection": {"element": element_id}}
                if binding_index is not None:
                    field["identifierSliceBindingField"] = binding_index
                    field["identifierCollection"]["extensionSlice"] = True
                profile["fieldIndexes"].append(projection.intern(projection.fields, projection.field_ids, field))
                unmapped -= {check["ruleID"] for check in checks}
                applications += len(checks)
                if binding_index is not None:
                    projection.reasons["sliceRootOrDepth"] -= len(checks)
                elif leaf:
                    projection.reasons["ambiguousOrProhibitedAncestor"] -= len(checks)
                else:
                    projection.reasons["ambiguousTarget"] -= len(checks)
        profile["unmappedRuleIDs"] = sorted(unmapped)
    return applications


ROOT_QUANTITY = "Observation.value[x]"
CATEGORY = "Observation.category"
PRIMARY_CODING = "Observation.code.coding"
CODING_CHILDREN = ("extension", "system", "version", "code", "display", "userSelected")


def explicit_member(element, original, path, *, sliced=False, extension=False):
    """Prove the exact effective member and original wire identity."""
    if (element is None or element.get("path") != path or element.get("max") == "0"
            or element.get("base") != original.get("base") or element.get("contentReference")
            or element.get("modifierExtension") or element.get("sliceIsConstraining")
            or (element.get("sliceName") and not sliced)):
        return False
    if element.get("slicing") and not sliced:
        slicing = element["slicing"]
        if (not extension or slicing.get("discriminator") != [{"type": "value", "path": "url"}]
                or slicing.get("rules") not in {"open", "closed"} or slicing.get("ordered", False) is not False
                or set(slicing) - {"discriminator", "ordered", "rules", "description"}):
            return False
    return True


def has_value_constraint(element):
    return any(key.startswith(("fixed", "pattern")) for key in element)


def direct_slices(elements, root):
    return [element for element in elements.values()
            if element["id"].startswith(root + ":") and element["path"] == root]


def quantity_roots(index, source, elements):
    root = elements.get(ROOT_QUANTITY)
    chain = core_chain(index, source, "Observation", ["value[x]"])
    if chain is None or not explicit_member(root, chain[0][0], ROOT_QUANTITY, sliced=True):
        return []
    if (root.get("sliceName") or root.get("type") != [{"code": "Quantity"}]
            or root.get("max") != "1" or has_value_constraint(root)):
        return []
    slicing = root.get("slicing")
    siblings = direct_slices(elements, ROOT_QUANTITY)
    if not slicing:
        return [ROOT_QUANTITY] if not siblings else []
    if (slicing.get("rules") != "closed" or slicing.get("ordered", False) is not False
            or slicing.get("discriminator") != [{"type": "type", "path": "$this"}]
            or set(slicing) - {"discriminator", "ordered", "rules", "description"}
            or len(siblings) != 1):
        return []
    slice_id = ROOT_QUANTITY + ":valueQuantity"
    sibling = siblings[0]
    if (sibling["id"] != slice_id or sibling.get("sliceName") != "valueQuantity"
            or sibling.get("slicing") or sibling.get("type") != root["type"]
            or sibling.get("max") != "1" or has_value_constraint(sibling)
            or not explicit_member(sibling, chain[0][0], ROOT_QUANTITY, sliced=True)):
        return []
    return [ROOT_QUANTITY, slice_id]


def literal_coding_slices(index, source, elements, root):
    """Exact R4 value discriminators with mandatory literal system and code on every sibling."""
    category = root == CATEGORY
    datatype = "CodeableConcept" if category else "Coding"
    chain = core_chain(index, source, "Observation", root.split(".")[1:])
    aggregate = elements.get(root)
    if chain is None or not explicit_member(aggregate, chain[-1][0], root, sliced=True):
        return {}
    slicing = aggregate.get("slicing", {})
    prefix = "coding." if category else ""
    if (aggregate.get("type") != [{"code": datatype}] or aggregate.get("sliceName")
            or has_value_constraint(aggregate) or slicing.get("ordered", False) is not False
            or slicing.get("rules") not in {"open", "closed"}
            or set(slicing) - {"discriminator", "ordered", "rules", "description"}
            or sorted(slicing.get("discriminator", []), key=canonical_json) !=
               sorted([{"type": "value", "path": prefix + field} for field in ("code", "system")], key=canonical_json)):
        return {}
    selectors = {}
    for sibling in direct_slices(elements, root):
        name, identifier = sibling.get("sliceName"), sibling["id"]
        if (not isinstance(name, str) or not name or any(c in name for c in "/:.")
                or identifier != root + ":" + name or sibling.get("type") != aggregate["type"]
                or sibling.get("slicing") or has_value_constraint(sibling)
                or not explicit_member(sibling, chain[-1][0], root, sliced=True)):
            return {}
        if category:
            coding = elements.get(identifier + ".coding")
            coding_chain = core_chain(index, source, "CodeableConcept", ["coding"])
            if (coding_chain is None or not explicit_member(coding, coding_chain[0][0], root + ".coding")
                    or coding.get("type") != [{"code": "Coding"}] or coding.get("min") != 1
                    or coding.get("max") != "*" or has_value_constraint(coding)
                    or any(key.startswith(identifier + ".coding:") for key in elements)):
                return {}
        pair = {}
        for field, datatype, fixed in (("system", "uri", "fixedUri"), ("code", "code", "fixedCode")):
            path = root + "." + prefix + field
            effective = elements.get(identifier + "." + prefix + field)
            original = core_chain(index, source, "Coding", [field])
            if (original is None or not explicit_member(effective, original[0][0], path)
                    or effective.get("type") != [{"code": datatype}] or effective.get("min") != 1
                    or effective.get("max") != "1"
                    or any(key.startswith(identifier + "." + prefix + field + ":") for key in elements)
                    or {key for key in effective if key.startswith(("fixed", "pattern"))} != {fixed}):
                return {}
            value = effective[fixed]
            if not isinstance(value, str) or not value.isascii() or not 0 < len(value) <= 256 or any(ord(c) < 33 or ord(c) > 126 for c in value):
                return {}
            pair[field] = value
        if pair in selectors.values():
            return {}
        selectors[identifier] = pair
    return selectors


def root_occurrence_descriptors(projection, index, source, elements, prohibited, element_id, occurrence_id, kind):
    """Resolve an explicitly supported root/descendant to its original typed wire members."""
    path = elements[element_id]["path"]
    root_path = occurrence_id.split(":")[0]
    parts = path.split(".")[1:]
    root_parts = root_path.split(".")[1:]
    descriptors = []
    for position, name in enumerate(parts):
        plain = ".".join(["Observation", *parts[:position + 1]])
        effective_id = occurrence_id + plain[len(root_path):] if position >= len(root_parts) - 1 else plain
        effective = elements.get(effective_id)
        if effective is None or effective_id in prohibited or plain in prohibited:
            return None
        if kind == "quantity" and position > 0:
            chain = core_chain(index, source, "Quantity", [name])
        else:
            chain = core_chain(index, source, "Observation", parts[:position + 1])
        if chain is None:
            return None
        original, original_elements = chain[-1]
        target = position == len(parts) - 1
        selected_root = position == len(root_parts) - 1
        if not explicit_member(effective, original, plain, sliced=selected_root and name != "extension", extension=target and name == "extension"):
            return None
        if selected_root and name != "extension" and effective.get("max") not in {"1", "*"}:
            return None
        member = projection.member(source, name, effective, original, original_elements, target=target,
                                   allow_typed_extension=kind == "quantity", allow_coding_extension=kind != "quantity")
        if member is None or not projection.members[member]["arms"]:
            return None
        descriptors.append(member)
    return descriptors


def append_root_observation_fields(projection, index, report, profiles, snapshots):
    """Root Quantity and exact value-discriminated category/Coding occurrences only."""
    counts = defaultdict(int)
    rules = report["rules"]
    for profile in profiles:
        identity = tuple(profile["identity"])
        row = snapshots[identity]
        if row["type"] != "Observation":
            continue
        source = identity[0]
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        prohibited = set(row["prohibitedElements"])
        candidates = {}
        for root in quantity_roots(index, source, elements):
            candidates[root] = (root, "quantity", None)
            for leaf in sorted(QUANTITY_CHILDREN):
                candidates[root + "." + leaf] = (root, "quantity", None)
        for root, descendants in (
            (CATEGORY, ("extension", "coding", "text", *("coding." + child for child in CODING_CHILDREN))),
            (PRIMARY_CODING, CODING_CHILDREN),
        ):
            selectors = literal_coding_slices(index, source, elements, root)
            if not selectors:
                continue
            if root == PRIMARY_CODING:
                candidates["Observation.code.extension"] = ("Observation.code.extension", "coding", None)
            for occurrence_id, pair in [(root, None), *selectors.items()]:
                candidates[occurrence_id] = (occurrence_id, "coding", pair)
                for leaf in descendants:
                    candidates[occurrence_id + "." + leaf] = (occurrence_id, "coding", pair)
        unmapped = set(profile["unmappedRuleIDs"])
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if identifier in unmapped and rule["kind"] == "constraint" and rule["value"].get("key") in EXPRESSIONS:
                by_element[rule["element"]].append(identifier)
        for element_id, (root, kind, pair) in candidates.items():
            if element_id not in elements or element_id in prohibited or not by_element[element_id]:
                continue
            descriptors = root_occurrence_descriptors(projection, index, source, elements, prohibited, element_id, root, kind)
            if not descriptors:
                continue
            element = elements[element_id]
            checks = []
            for identifier in by_element[element_id]:
                rule = rules[identifier]
                value = rule["value"]
                authority, expression, predicate = EXPRESSIONS[value["key"]]
                if (rule.get("path") != element["path"] or ("constraint", value) not in list(element_rules(element))
                        or value.get("expression") != expression or value.get("severity") != "error"
                        or value.get("source") not in {FHIR + authority, FHIR + authority + "|4.0.1"}):
                    raise ValueError(f"inherited root Observation provenance disagreement: {identity} {element_id}")
                if predicate == "extension" and [arm["typeCode"] for arm in projection.members[descriptors[-1]]["arms"]] != ["Extension"]:
                    continue
                checks.append({"ruleID": identifier, "predicate": predicate})
            if not checks:
                continue
            if ":" in element_id:
                reason = "sliceRootOrDepth"
            elif element_id == "Observation.code.extension":
                reason = "unprovedWirePath"
            elif element_id == root:
                reason = "ambiguousTarget"
            else:
                reason = "ambiguousOrProhibitedAncestor"
            family = "rootQuantity" if kind == "quantity" else "categoryCodingOccurrence"
            field = {"parents": descriptors[:-1], "target": descriptors[-1], "checks": checks,
                     family: {"element": element_id, "previousExclusion": reason}}
            if pair:
                category = root.startswith(CATEGORY + ":")
                extension_members = []
                for datatype in (["Coding", "CodeableConcept"] if category else ["Coding"]):
                    extension_chain = core_chain(index, source, datatype, ["extension"])
                    if extension_chain is None:
                        break
                    original, original_elements = extension_chain[0]
                    member = projection.member(source, "extension", original, original, original_elements,
                                               allow_coding_extension=True)
                    if member is None or len(projection.members[member]["arms"]) != 1:
                        break
                    extension_members.append(member)
                if len(extension_members) != (2 if category else 1):
                    continue
                field["fixedCodingSlice"] = {**pair, "position": 0 if category else 1,
                                             "codingExtension": extension_members[0],
                                             "conceptExtension": extension_members[1] if category else None}
            profile["fieldIndexes"].append(projection.intern(projection.fields, projection.field_ids, field))
            unmapped -= {check["ruleID"] for check in checks}
            counts[family] += len(checks)
            projection.reasons[reason] -= len(checks)
        profile["unmappedRuleIDs"] = sorted(unmapped)
    return counts


NESTED_EXTENSION_MEMBERS = {
    "Attachment.extension", "Coding.extension", "CodeableConcept.extension",
    "Identifier.extension", "Reference.extension",
}
NESTED_EXTENSION_GUIDES = {
    "org.grovealliance.fhir.clinical-records", "org.grovealliance.fhir.questionnaire",
    "org.grovealliance.fhir.study",
}


def unsliced_inherited_exclusion(element, row, elements, sliced, prohibited):
    element_id = element["id"]
    parts = element["path"].split(".")
    if len(parts) < 2 or len(parts) > 9 or element_id != element["path"] or parts[0] != row["type"]:
        return "sliceRootOrDepth"
    path = [".".join(parts[:i]) for i in range(2, len(parts) + 1)]
    ancestors = [elements.get(prefix) for prefix in path[:-1]]
    if (element_id in prohibited or any(x in prohibited for x in path[:-1])
            or any(member is None or member["id"] != member["path"] or member.get("contentReference")
                   or member.get("slicing") or member["id"] in sliced
                   or "[" in member["id"].rsplit(".", 1)[-1] for member in ancestors)
            or any(part in {"contained", "modifierExtension", "implicitRules"} for part in parts[1:])):
        return "ambiguousOrProhibitedAncestor"
    # An unsliced base Extension member applies to every physical occurrence.
    base_extension = element.get("type") == [{"code": "Extension"}] and parts[-1] == "extension"
    if element.get("contentReference") or ((element.get("slicing") or element_id in sliced) and not base_extension):
        return "ambiguousTarget"
    return None


def append_nested_extension_fields(projection, index, report, profiles, snapshots):
    """Additional standard Element.extension arrays with no declared slices."""
    applications = 0
    rules = report["rules"]
    for profile in profiles:
        identity = profile["identity"]
        if identity[0].split("#", 1)[0] not in NESTED_EXTENSION_GUIDES:
            continue
        row = snapshots[tuple(identity)]
        elements = rows(index.resources[(*identity, "StructureDefinition")])
        sliced = {identifier.split(":", 1)[0] for identifier in elements if ":" in identifier}
        prohibited = set(row["prohibitedElements"])
        unmapped = set(profile["unmappedRuleIDs"])
        by_element = defaultdict(list)
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if (identifier in unmapped and rule["kind"] == "constraint"
                    and rule["value"].get("key") in EXPRESSIONS):
                by_element[rule["element"]].append(identifier)
        for element_id, identifiers in by_element.items():
            element = elements[element_id]
            parts = element["path"].split(".")
            if (len(parts) < 3 or parts[-1] != "extension" or element_id in sliced
                    or element.get("sliceName") or element.get("sliceIsConstraining")
                    or element.get("modifierExtension") or element.get("max") == "0"
                    or element.get("base", {}).get("path") != "Element.extension"
                    or unsliced_inherited_exclusion(element, row, elements, sliced, prohibited)):
                continue
            # This additional family only projects occurrences the original pass
            # could not describe. Keep prior field identities and indices intact.
            if projection.path(identity, row["type"], parts[1:], elements) is not None:
                continue
            descriptors = projection.path(identity, row["type"], parts[1:], elements, allow_nested_extension=True)
            if descriptors is None:
                continue
            checks = []
            for identifier in identifiers:
                rule = rules[identifier]
                value = rule["value"]
                authority, expression, predicate = EXPRESSIONS[value["key"]]
                if (rule.get("path") != element["path"] or ("constraint", value) not in list(element_rules(element))
                        or value.get("expression") != expression or value.get("severity") != "error"
                        or value.get("source") not in {FHIR + authority, FHIR + authority + "|4.0.1"}):
                    raise ValueError(f"inherited nested Extension provenance disagreement: {identity} {element_id}")
                checks.append({"ruleID": identifier, "predicate": predicate})
            profile["fieldIndexes"].append(projection.intern(projection.fields, projection.field_ids, {
                "parents": descriptors[:-1], "target": descriptors[-1], "checks": checks,
            }))
            unmapped -= set(identifiers)
            projection.reasons["unprovedWirePath"] -= len(identifiers)
            applications += len(identifiers)
        profile["unmappedRuleIDs"] = sorted(unmapped)
    return applications


def extension_root_profiles(projection, index, report):
    """Project the two inherited root rules of each concrete guide Extension.

    These are direct datatype applications. Existing resource-host occurrence
    fields and their ownership stay unchanged. Other snapshot rules remain open.
    """
    guide = {tuple(identity) for identity in report["guideProfiles"]}
    snapshots = {tuple(row["identity"]): row for row in report["snapshots"]}
    rules = report["rules"]
    plans = []
    for identity in sorted(guide):
        row = snapshots[identity]
        if row["type"] != "Extension":
            continue
        resource = index.resources[(*identity, "StructureDefinition")]
        core_key, core = core_definition(index, identity[0], "Extension")
        elements = rows(resource)
        root = elements["Extension"]
        if (row["kind"] != "complex-type" or row["derivation"] != "constraint"
                or resource.get("abstract") is True or not row["snapshotPresent"]
                or index.resolve(identity[0], resource["baseDefinition"]) != [core_key]
                or root["id"] != root["path"] or root.get("contentReference")
                or fixed_extension_url(elements.get("Extension.url"), core["Extension.url"]) != identity[1]):
            raise ValueError(f"unproved direct Extension identity: {identity}")
        checks = []
        for identifier in row["snapshotRules"]:
            rule = rules[identifier]
            if (rule["kind"] != "constraint" or rule["element"] != "Extension"
                    or rule["value"].get("key") not in EXPRESSIONS):
                continue
            value = rule["value"]
            source, expression, predicate = EXPRESSIONS[value["key"]]
            if (rule["path"] != "Extension" or ("constraint", value) not in list(element_rules(root))
                    or value.get("expression") != expression or value.get("severity") != "error"
                    or value.get("source") not in {FHIR + source, FHIR + source + "|4.0.1"}):
                raise ValueError(f"unproved Extension root invariant: {identity} {identifier}")
            checks.append({"ruleID": identifier, "predicate": predicate})
        if sorted(check["predicate"] for check in checks) != ["element", "extension"]:
            raise ValueError(f"missing or duplicate Extension root predicate: {identity}")
        counts = len(projection.members), len(projection.shapes)
        shape = projection.shape(identity[0], "Extension", root, elements)
        if shape is None or counts != (len(projection.members), len(projection.shapes)):
            raise ValueError(f"Extension root must reuse the existing R4 occurrence shape: {identity}")
        mapped = {check["ruleID"] for check in checks}
        prerequisites, unresolved = required_imposed_profiles(identity, snapshots, report["references"])
        plans.append({
            "identity": list(identity), "shape": shape, "checks": checks,
            "unmappedRuleIDs": sorted(set(row["snapshotRules"]) - mapped),
            "unresolvedReferenceCount": len(row["references"]),
            "requiredImposedProfiles": prerequisites, "unresolvedProfileReferenceIDs": unresolved,
            "complete": False, "executionStatus": "unresolved",
        })
    return plans


def generated_inherited_invariants(index, report, direct, nested):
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
            exclusion = unsliced_inherited_exclusion(element, row, elements, sliced, prohibited)
            if exclusion:
                projection.reasons[exclusion] += len(identifiers)
                continue
            base_extension = element.get("type") == [{"code": "Extension"}] and parts[-1] == "extension"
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
    identifier_slice_applications = append_identifier_slice_fields(projection, index, report, profiles, snapshots)
    effective_choice_applications = append_effective_choice_fields(projection, index, report, profiles, snapshots)
    component_applications = append_component_occurrence_fields(projection, index, report, profiles, snapshots)
    identifier_collection_applications = append_identifier_collection_fields(projection, index, report, profiles, snapshots)
    root_counts = append_root_observation_fields(projection, index, report, profiles, snapshots)
    nested_extension_applications = append_nested_extension_fields(projection, index, report, profiles, snapshots)
    root_extensions = extension_root_profiles(projection, index, report)
    return {"profiles": profiles, "members": projection.members, "shapes": projection.shapes,
            "fields": projection.fields, "excludedRuleCounts": dict(sorted(projection.reasons.items())),
            "urlSliceApplications": url_slice_applications,
            "identifierSliceApplications": identifier_slice_applications,
            "effectiveChoiceApplications": effective_choice_applications,
            "componentApplications": component_applications,
            "identifierCollectionApplications": identifier_collection_applications,
            "rootQuantityApplications": root_counts["rootQuantity"],
            "categoryCodingApplications": root_counts["categoryCodingOccurrence"],
            "nestedExtensionApplications": nested_extension_applications,
            "extensionRootProfiles": root_extensions,
            "scope": "Exact inherited ele-1 and ext-1 at proved unsliced paths, selected URL-discriminated Extension and type-pattern Identifier paths and collections, closed effective choice slices, code-pattern component paths, root Quantity and literal category/Coding occurrences, and unsliced nested Element.extension arrays in the clinical, questionnaire and study guides; other slices and references remain unresolved."}


def inherited_field_table_swift(rows):
    # Keep the unoptimized initializer within a worker thread's stack budget.
    # Independent append functions also preserve the full table and index order.
    chunk_size = 64
    chunks = range((len(rows) + chunk_size - 1) // chunk_size)
    lines = ["    static let inheritedInvariantFields: [InheritedInvariantEvaluator.Field] = {",
             "        var fields: [InheritedInvariantEvaluator.Field] = []",
             f"        fields.reserveCapacity({len(rows)})"]
    for chunk in chunks:
        lines.append(f"        appendInheritedInvariantFields{chunk}(to: &fields)")
    lines.extend(["        return fields", "    }()"])
    for chunk in chunks:
        lines.extend(["", f"    private static func appendInheritedInvariantFields{chunk}(",
                      "        to fields: inout [InheritedInvariantEvaluator.Field]",
                      "    ) {"])
        for row in rows[chunk * chunk_size:(chunk + 1) * chunk_size]:
            lines.extend(["        fields.append(" + row[0].lstrip(), *row[1:-1], "        ]))"])
        lines.append("    }")
    return lines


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
    lines.extend(["    ]", ""])
    field_rows = []
    for field in coverage["fields"]:
        selector = f', sliceURL: {quote(field["urlSlice"]["url"])}' if "urlSlice" in field else ""
        if "identifierSliceBindingField" in field:
            selector = f', identifierSliceBindingField: {field["identifierSliceBindingField"]}'
        if field.get("identifierCollection", {}).get("extensionSlice"):
            selector += ', identifierExtensionSlice: true'
        if field.get("effectiveChoice", {}).get("type") is not None:
            selector += f', choiceType: {quote(field["effectiveChoice"]["type"])}'
        pattern = field.get("componentOccurrence", {}).get("pattern")
        if pattern is not None:
            if "bindingField" in pattern:
                selector += f', componentPattern: .binding(field: {pattern["bindingField"]}, shape: {pattern["shape"]})'
            else:
                selector += f', componentPattern: .literal(system: {quote(pattern["system"])}, code: {quote(pattern["code"])}, shape: {pattern["shape"]})'
        fixed = field.get("fixedCodingSlice")
        if fixed is not None:
            concept = "nil" if fixed["conceptExtension"] is None else str(fixed["conceptExtension"])
            selector += (f', fixedCodingSlice: .init(system: {quote(fixed["system"])}, code: {quote(fixed["code"])}, '
                         f'position: {fixed["position"]}, codingExtension: {fixed["codingExtension"]}, conceptExtension: {concept})')
        row = [f'        .init(parents: {field["parents"]}, target: {field["target"]}{selector}, checks: [']
        for check in field["checks"]:
            identifier = check["ruleID"]
            predicate = "extensionXOR" if check["predicate"] == "extension" else check["predicate"]
            row.append(f'            .init(id: {identifier}, canonicalRule: {quote(canonical_json(rules[identifier]))}, predicate: .{predicate}),')
        row.append("        ]),")
        field_rows.append(row)
    lines.extend(inherited_field_table_swift(field_rows))
    lines.extend(["", "    static let inheritedInvariantProfiles: [[String]: InheritedInvariantEvaluator.Profile] = ["])
    for profile in coverage["profiles"]:
        lines.append(f'        {array(profile["identity"])}: .init(fields: {profile["fieldIndexes"]}, '
                     f'effectiveRuleCount: {profile["effectiveRuleCount"]}, unmappedRuleCount: {len(profile["unmappedRuleIDs"])}),')
    lines.extend(["    ]", "", "    static let inheritedExtensionRootProfiles: [[String]: InheritedInvariantEvaluator.ExtensionRootProfile] = ["])
    for profile in coverage["extensionRootProfiles"]:
        lines.append(f'        {array(profile["identity"])}: .init(shape: {profile["shape"]}, checks: [')
        for check in profile["checks"]:
            identifier = check["ruleID"]
            predicate = "extensionXOR" if check["predicate"] == "extension" else check["predicate"]
            lines.append(f'            .init(id: {identifier}, canonicalRule: {quote(canonical_json(rules[identifier]))}, predicate: .{predicate}),')
        imposed = "[" + ", ".join(array(identity) for identity in profile["requiredImposedProfiles"]) + "]"
        lines.append(f'        ], unmappedRuleIDs: {profile["unmappedRuleIDs"]}, '
                     f'unresolvedReferenceCount: {profile["unresolvedReferenceCount"]}, '
                     f'requiredImposedProfiles: {imposed}, unresolvedProfileReferenceIDs: {profile["unresolvedProfileReferenceIDs"]}),')
    lines.extend(["    ]"])
    return lines

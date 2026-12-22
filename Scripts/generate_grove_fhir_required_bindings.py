# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Project provably finite required bindings onto direct R4 wire occurrences."""

from collections import Counter, defaultdict
import io
import json
import tarfile

import generate_grove_fhir_profile_validation as base

CORE = "hl7.fhir.r4.core#4.0.1"
F = base.FHIR
METADATA = {F + name for name in (
    "structuredefinition-wg", "structuredefinition-standards-status", "structuredefinition-normative-version",
    "structuredefinition-fmm", "valueset-special-status",
)}
EXTERNAL = {"http://snomed.info/sct", "http://unitsofmeasure.org", "http://loinc.org"}
TYPES = {"code": "code", "Coding": "coding", "CodeableConcept": "concept"}


class Unproved(ValueError):
    """An obligation whose complete membership cannot be proved from the local closure."""


def require(condition, reason):
    if not condition:
        raise Unproved(reason)


def require_literal_rules(resource):
    require("implicitRules" not in resource and "_implicitRules" not in resource, "unknownImplicitRules")


def metadata_only(resource, allowed=METADATA):
    require_literal_rules(resource)
    require(not resource.get("modifierExtension") and isinstance(resource.get("extension", []), list), "terminologyExtension")
    for extension in resource.get("extension", []):
        require(isinstance(extension, dict) and extension.get("url") in allowed
                and len(extension) == 2
                and any(key in extension for key in ("valueString", "valueCode", "valueInteger", "valueDecimal", "valueBoolean")),
                "terminologyExtension")


def hydrate(index, archives, assets, keys):
    """Read only selected resource bodies into the existing checksum-verified index."""
    needed = defaultdict(dict)
    for key in sorted(set(keys)):
        current = index.resources[key]
        if "compose" in current or "content" in current:
            full, normalized = base.resource_fingerprints(current)
            if index.fingerprints[key] != {full: normalized}:
                raise ValueError(f"terminology body disagrees with verified inventory: {key}")
            continue
        if key in index.terminology_members:
            needed[key[0]][index.terminology_members[key]] = key
    for package, members in sorted(needed.items()):
        raw_archive = base.verified(archives[package], index.packages[package]["sha256"])
        found = set()
        with tarfile.open(fileobj=io.BytesIO(raw_archive), mode="r|gz") as archive:
            for member in archive:
                if member.name not in members:
                    continue
                if not member.isfile() or member.name in found:
                    raise ValueError(f"duplicate or invalid terminology member: {package}/{member.name}")
                found.add(member.name)
                raw = archive.extractfile(member).read()
                key = members[member.name]
                resource = json.loads(raw)
                full, normalized = base.resource_fingerprints(resource)
                if ((assets / "cache" / package / member.name).read_bytes() != raw
                        or (package, resource["url"], resource.get("version", ""), resource["resourceType"]) != key
                        or index.fingerprints[key] != {full: normalized}):
                    raise ValueError(f"terminology body disagrees with verified inventory: {key}")
                index.resources[key] = resource
        if found != set(members):
            raise ValueError(f"missing indexed terminology member: {package}")


def unique(index, source, canonical, kind, *, one_version=False):
    available = index.available(source, canonical, kind)
    selected = index.resolve(source, canonical, kind)
    require(len(selected) == 1 and selected[0][2], "unresolvedTerminologyDefinition")
    require(not one_version or len({key[2] for key in available}) == 1, "ambiguousTerminologyVersion")
    return selected[0]


def direct_occurrence(index, snapshot, elements, element):
    """Same direct, unsliced R4 wire-multiplicity boundary as the structural lane."""
    identifier = element["id"]
    path = element.get("path")
    parts = identifier.split(".")
    resource = index.resources[(*snapshot["identity"], "StructureDefinition")]
    require(snapshot["kind"] == "resource" and not resource.get("abstract"), "notConcreteResource")
    require(resource.get("fhirVersion") == "4.0.1" and all(value.isascii() for value in snapshot["identity"]), "unsupportedProfileIdentity")
    require(path == identifier and len(parts) == 2 and parts[0] == snapshot["type"] and "[" not in parts[1], "nonDirectOrChoice")
    require(not any(element.get(key) for key in ("slicing", "sliceName", "sliceIsConstraining", "contentReference"))
            and not any(key.startswith(identifier + ":") for key in elements), "sliceOrContentReference")
    types = element.get("type", [])
    require(len(types) == 1 and set(types[0]) == {"code"} and types[0]["code"] in TYPES, "unsupportedDatatype")
    kind = types[0]["code"]
    candidates = index.resolve(snapshot["identity"][0], F + snapshot["type"] + "|4.0.1")
    require(len(candidates) == 1 and candidates[0][0] == CORE, "unresolvedCoreWireShape")
    core_definition = index.resources[candidates[0]]
    require_literal_rules(core_definition)
    require(core_definition.get("fhirVersion") == "4.0.1", "unresolvedCoreWireShape")
    core = base.rows(core_definition).get(identifier, {})
    wire = element.get("base", {})
    require(wire.get("path", "").rsplit(".", 1)[-1] == parts[1] and wire.get("max") in {"1", "*"}
            and core.get("max") == wire["max"] and core.get("type") == [{"code": kind}]
            and not core.get("slicing") and not core.get("contentReference"), "unresolvedCoreWireShape")
    require(not element.get("modifierExtension"), "sliceOrContentReference")
    return parts[1], TYPES[kind], wire["max"] == "*"


def literal_concept_pattern(element, *, allows_mdc=False):
    """Read only a CodeableConcept pattern with one bare system/code Coding."""
    pattern = element.get("patternCodeableConcept")
    codings = pattern.get("coding") if isinstance(pattern, dict) else None
    if ({key for key in element if key.startswith(("fixed", "pattern"))} != {"patternCodeableConcept"}
            or not isinstance(codings, list) or len(codings) != 1 or not isinstance(codings[0], dict)
            or set(pattern) != {"coding"} or set(codings[0]) != {"system", "code"}
            or not all(isinstance(value, str) and 0 < len(value) <= 256
                       and all(33 <= ord(char) <= 126 for char in value) for value in codings[0].values())):
        return None
    system, code = codings[0]["system"], codings[0]["code"]
    if not (base.literal_absolute_url(system) or (allows_mdc and system == "urn:iso:std:iso:11073:10101")):
        return None
    return system, code


COMPONENT_PATH = "Observation.component"


def component_slice_selectors(index, snapshot, elements):
    """Prove the whole unordered R4 component code-pattern partition."""
    identity = snapshot["identity"]
    resource = index.resources[(*identity, "StructureDefinition")]
    if (snapshot["kind"] != "resource" or snapshot["type"] != "Observation" or resource.get("abstract")
            or resource.get("fhirVersion") != "4.0.1" or any(not value.isascii() for value in identity)
            or any(key in resource for key in ("implicitRules", "_implicitRules", "modifierExtension"))):
        return None
    original = base.core_structural_chain(index, identity[0], "Observation", ("component", "code"))
    if original is None:
        return None
    parent = elements.get(COMPONENT_PATH, {})
    slicing = parent.get("slicing")
    if (not isinstance(slicing, dict) or set(slicing) - {"discriminator", "ordered", "rules", "description"}
            or slicing.get("discriminator") != [{"type": "pattern", "path": "code"}]
            or slicing.get("rules") not in {"open", "closed"} or slicing.get("ordered", False) is not False):
        return None

    def supported(element, wire, field, path, type_code, *, repeating):
        return (element.get("path") == path and element.get("base") == wire.get("base")
                and element.get("type") == wire.get("type") == [{"code": type_code}]
                and base.structural_wire_shape(element, wire, field) ==
                {"field": field, "repeating": repeating, "wireKind": "object"}
                and base.structural_bounds(element, repeating) is not None and element.get("max") != "0"
                and not any(element.get(key) for key in ("isModifier", "isModifierReason", "contentReference",
                                                         "modifierExtension", "sliceIsConstraining")))

    if (not supported(parent, original[0], "component", COMPONENT_PATH, "BackboneElement", repeating=True)
            or parent.get("sliceName") or any(key.startswith(("fixed", "pattern")) for key in parent)):
        return None
    prefix = COMPONENT_PATH + ":"
    selectors = {}
    seen = set()
    for identifier, sibling in elements.items():
        if not identifier.startswith(prefix):
            continue
        name = identifier[len(prefix):]
        if "." in name and sibling.get("path") != COMPONENT_PATH:
            continue
        if (not name or not all(char.isascii() and (char.isalnum() or char in "_-") for char in name)
                or sibling.get("sliceName") != name or "slicing" in sibling
                or not supported(sibling, original[0], "component", COMPONENT_PATH, "BackboneElement", repeating=True)
                or any(key.startswith(("fixed", "pattern")) for key in sibling)):
            return None
        code_id = identifier + ".code"
        code = elements.get(code_id, {})
        pattern = literal_concept_pattern(code, allows_mdc=True)
        if (pattern is None or code.get("min") != 1 or code.get("max") != "1"
                or not supported(code, original[1], "code", COMPONENT_PATH + ".code", "CodeableConcept", repeating=False)
                or "slicing" in code or code.get("sliceName") or any(key.startswith(code_id + ":") for key in elements)):
            return None
        folded = tuple(value.lower() for value in pattern)
        if folded in seen:
            return None
        seen.add(folded)
        selectors[identifier] = {"system": pattern[0], "code": pattern[1]}
    return (slicing["rules"] == "closed", selectors) if selectors else None


def identifier_slice_occurrence(index, snapshot, elements, element):
    """Only top-level Identifier.use slices selected by one exact type Coding pattern."""
    identifier = element["id"]
    resource_type = snapshot["type"]
    root = resource_type + ".identifier"
    slice_id, dot, leaf = identifier.rpartition(".")
    require(dot and leaf == "use" and slice_id.startswith(root + ":")
            and slice_id[len(root) + 1:].isascii()
            and ":" not in slice_id[len(root) + 1:] and "/" not in slice_id
            and "." not in slice_id[len(root) + 1:]
            and element.get("path") == root + ".use", "nonDirectOrChoice")
    resource = index.resources[(*snapshot["identity"], "StructureDefinition")]
    require(snapshot["kind"] == "resource" and not resource.get("abstract")
            and resource.get("fhirVersion") == "4.0.1" and all(value.isascii() for value in snapshot["identity"]),
            "notConcreteResource")
    require_literal_rules(resource)
    parent = elements.get(root, {})
    slicing = parent.get("slicing", {})
    require(isinstance(slicing, dict) and set(slicing) <= {"discriminator", "rules", "ordered", "description"}
            and slicing.get("discriminator") == [{"type": "pattern", "path": "type"}]
            and slicing.get("rules") in {"open", "closed"} and slicing.get("ordered", False) is False,
            "unsupportedIdentifierSlicing")
    original = base.core_structural_chain(index, snapshot["identity"][0], resource_type, ("identifier", "use"))
    original_type = base.core_structural_chain(index, snapshot["identity"][0], resource_type, ("identifier", "type"))
    require(original is not None and original_type is not None and original[0].get("type") == [{"code": "Identifier"}]
            and original[1].get("type") == [{"code": "code"}]
            and original[1].get("binding", {}).get("strength") == "required"
            and original[1].get("binding", {}).get("valueSet") == "http://hl7.org/fhir/ValueSet/identifier-use|4.0.1"
            and element.get("binding", {}).get("valueSet") == "http://hl7.org/fhir/ValueSet/identifier-use|4.0.1",
            "unresolvedCoreWireShape")
    require(parent.get("path") == root and parent.get("base", {}).get("path") == original[0].get("base", {}).get("path")
            and parent.get("type") == [{"code": "Identifier"}] and parent.get("max") != "0"
            and base.structural_bounds(parent, True) is not None
            and base.structural_wire_shape(parent, original[0], "identifier") ==
            {"field": "identifier", "repeating": True, "wireKind": "object"}
            and not any(parent.get(key) for key in ("contentReference", "modifierExtension", "isModifier",
                                                     "sliceName", "sliceIsConstraining"))
            and not any(key.startswith(("fixed", "pattern")) for key in parent),
            "unresolvedCoreWireShape")
    selectors = {}
    # Check every sibling, including prohibited slices: the complete discriminator partition
    # must have distinct simple patterns. Re-slices and unknown discriminators defer.
    for name, sibling in elements.items():
        if not name.startswith(root + ":") or "." in name[len(root) + 1:]:
            continue
        role = name[len(root) + 1:]
        require(bool(role) and all(c.isascii() and (c.isalnum() or c in "_-") for c in role)
                and sibling.get("sliceName") == role
                and sibling.get("base", {}).get("path") == parent["base"]["path"]
                and not any(key.startswith(("fixed", "pattern")) for key in sibling)
                and base.structural_bounds(sibling, True) is not None
                and sibling.get("path") == root and sibling.get("type") == [{"code": "Identifier"}]
                and not any(sibling.get(key) for key in ("slicing", "contentReference", "modifierExtension", "sliceIsConstraining", "isModifier"))
                and base.structural_wire_shape(sibling, original[0], "identifier") ==
                {"field": "identifier", "repeating": True, "wireKind": "object"},
                "unsupportedIdentifierSlice")
        type_element = elements.get(name + ".type", {})
        require(type_element.get("path") == root + ".type"
                and type_element.get("min") == 1 and type_element.get("max") == "1"
                and type_element.get("type") == [{"code": "CodeableConcept"}]
                and type_element.get("base", {}).get("path") == "Identifier.type"
                and base.structural_wire_shape(type_element, original_type[1], "type") ==
                {"field": "type", "repeating": False, "wireKind": "object"}
                and not any(type_element.get(key) for key in ("slicing", "contentReference", "modifierExtension", "isModifier", "sliceName"))
                and not any(key.startswith(name + ".type:") for key in elements), "unsupportedIdentifierSlicePattern")
        selector = literal_concept_pattern(type_element)
        require(selector is not None, "unsupportedIdentifierSlicePattern")
        require(tuple(value.lower() for value in selector) not in
                {tuple(value.lower() for value in pair) for pair in selectors.values()}, "ambiguousIdentifierSlicePattern")
        selectors[name] = selector
    require(slice_id in selectors and elements[slice_id].get("max") != "0"
            and base.structural_bounds(element, False) is not None and element.get("max") != "0"
            and element.get("type") == [{"code": "code"}] and element.get("base", {}).get("path") == "Identifier.use"
            and element.get("isModifier", False) is original[1].get("isModifier", False)
            and element.get("isModifierReason") == original[1].get("isModifierReason")
            and not any(element.get(key) for key in ("slicing", "sliceName", "sliceIsConstraining", "contentReference", "modifierExtension"))
            and not any(key.startswith(slice_id + ".use:") for key in elements)
            and base.structural_wire_shape(element, original[1], "use") ==
            {"field": "use", "repeating": False, "wireKind": "string"},
            "unresolvedCoreWireShape")
    patterns = [{"name": sibling[len(root) + 1:], "system": system, "code": code}
                for sibling, (system, code) in sorted(selectors.items())]
    return "use", "code", False, {
        "name": slice_id[len(root) + 1:], "closed": slicing["rules"] == "closed", "patterns": patterns,
    }


def compose(value_set):
    metadata_only(value_set)
    require(value_set.get("status") in {"draft", "active"} and "expansion" not in value_set, "unsupportedValueSetState")
    definition = value_set.get("compose", {})
    require(set(definition) == {"include"} and len(definition["include"]) == 1, "complexCompose")
    include = definition["include"][0]
    require(set(include) <= {"system", "version", "concept"} and isinstance(include.get("system"), str), "complexCompose")
    require(include["system"] not in EXTERNAL and "|" not in include["system"] and 0 < len(include["system"].encode()) <= 1024,
            "externalTerminology")
    if "version" in include:
        require(isinstance(include["version"], str) and bool(include["version"]) and "|" not in include["version"], "unresolvedTerminologyDefinition")
    if "concept" in include:
        require(isinstance(include["concept"], list) and bool(include["concept"]) and all(
            isinstance(concept, dict) and set(concept) <= {"code", "display"} and isinstance(concept.get("code"), str)
            for concept in include["concept"]), "complexCompose")
    return include


def system_candidates(index, profile_source, value_set_key, include, supplements):
    system = include["system"]
    # Supplemental definitions can add properties affecting concept eligibility. This lane
    # deliberately does not interpret them, even when the underlying CodeSystem is complete.
    reachable = base.distances(profile_source, index.packages)
    require(not any(package in reachable for package in supplements.get(system, ())), "reachableCodeSystemSupplement")
    version = include.get("version")
    canonical = system + ("|" + version if version else "")
    owner = unique(index, value_set_key[0], canonical, "CodeSystem", one_version=not version)
    available = index.available(profile_source, system, "CodeSystem")
    versions = {key[2] for key in available}
    require(bool(versions) and all(0 < len(item.encode()) <= 256 and "|" not in item for item in versions),
            "unresolvedTerminologyDefinition")
    if version:
        selected = [unique(index, profile_source, canonical, "CodeSystem")]
        allows_implicit = versions == {version}
    else:
        require(not index.conflicts(available), "conflictingTerminologyDefinition")
        selected = [unique(index, profile_source, system + "|" + item, "CodeSystem") for item in sorted(versions)]
        allows_implicit = True
    require(owner in selected, "inconsistentSystemResolution")
    return selected, allows_implicit


def closed_codes(system, canonical):
    metadata_only(system)
    require(system.get("content") == "complete" and system.get("caseSensitive") is True and
            system.get("status") in {"draft", "active"} and bool(system.get("version")) and not system.get("supplements")
            and not system.get("compositional") and not system.get("versionNeeded"),
            "incompleteCodeSystem")
    # The only permitted concept property is the standard non-semantic comment.
    # Inactive, abstract, notSelectable and extension-defined membership remain unresolved.
    for prop in system.get("property", []):
        require(prop.get("code") == "comment" and prop.get("uri") == "http://hl7.org/fhir/concept-properties#comment"
                and prop.get("type") == "string" and not prop.get("extension") and not prop.get("modifierExtension"), "codeSystemProperty")
    pending = list(system.get("concept", []))
    require(bool(pending), "incompleteCodeSystem")
    while pending:
        concept = pending.pop()
        metadata_only(concept, {F + "codesystem-concept-comments"})
        require(set(concept) <= {"code", "display", "definition", "designation", "concept", "property", "extension", "id"}, "codeSystemProperty")
        require(all(isinstance(item, dict) and not item.get("modifierExtension") and not item.get("extension")
                    for item in concept.get("designation", [])), "terminologyExtension")
        require(all(set(prop) == {"code", "valueString"} and prop["code"] == "comment" and isinstance(prop["valueString"], str)
                    for prop in concept.get("property", [])) and
                (not concept.get("property") or bool(system.get("property"))), "codeSystemProperty")
        code = concept.get("code")
        require(isinstance(code, str) and 0 < len(code.encode()) <= 256, "unsupportedCodeLexeme")
        pending.extend(concept.get("concept", []))
    codes = base.complete_system_codes(system, canonical)
    require(system.get("count", len(codes)) == len(codes), "incompleteCodeSystem")
    return codes


def finite_membership(index, value_set_key, include, systems, allows_implicit):
    sets = []
    for key in systems:
        codes = closed_codes(index.resources[key], key[1])
        if "concept" in include:
            subset = [concept["code"] for concept in include["concept"]]
            require(len(set(subset)) == len(subset) and set(subset) <= set(codes), "unprovedExplicitConcept")
            codes = sorted(subset)
        sets.append(codes)
    require(bool(sets) and all(codes == sets[0] for codes in sets), "differentSystemVersionMembership")
    def identity(key):
        [fingerprint] = index.fingerprints[key]
        return {"identity": list(key[:3]), "sha256": fingerprint}
    return {"valueSet": identity(value_set_key), "codeSystems": [identity(key) for key in systems],
            "system": include["system"], "versions": [key[2] for key in systems],
            "allowsImplicitVersion": allows_implicit, "codes": sets[0]}


def binding_coverage(index, report, archives, assets):
    rules = report["rules"]
    candidates, profiles, reasons = [], [], Counter()
    for snapshot in report["snapshots"]:
        key = (*snapshot["identity"], "StructureDefinition")
        elements = base.rows(index.resources[key])
        profile = {"identity": snapshot["identity"], "resourceType": snapshot["type"], "fieldIndexes": [],
                   "unmapped": [], "inapplicable": [], "executionStatus": "unresolved", "complete": False}
        profiles.append(profile)
        for rule_id in snapshot["snapshotRules"]:
            rule = rules[rule_id]
            if rule["kind"] != "binding" or rule["value"].get("strength") != "required":
                continue
            element = elements[rule["element"]]
            if rule["path"] != element.get("path") or rule["value"] != element.get("binding"):
                raise ValueError(f"binding inventory disagreement: {key} {rule_id}")
            try:
                require_literal_rules(index.resources[key])
                if rule["element"] in snapshot["prohibitedElements"]:
                    profile["inapplicable"].append(rule_id)
                    continue
                if rule["element"].startswith(snapshot["type"] + ".identifier:") and rule["element"].endswith(".use"):
                    name, kind, repeating, identifier_slice = identifier_slice_occurrence(index, snapshot, elements, element)
                else:
                    name, kind, repeating = direct_occurrence(index, snapshot, elements, element)
                    identifier_slice = None
                binding = rule["value"]
                metadata_only(binding, {F + "elementdefinition-bindingName", F + "elementdefinition-isCommonBinding"})
                require(set(binding) <= {"strength", "description", "valueSet", "extension", "id"}
                        and isinstance(binding.get("valueSet"), str) and bool(binding["valueSet"]), "bindingExtensionOrMissingValueSet")
                url, separator, version = binding["valueSet"].partition("|")
                require(bool(url) and (not separator or bool(version) and "|" not in version), "bindingExtensionOrMissingValueSet")
                value_set = unique(index, key[0], binding["valueSet"], "ValueSet", one_version=not separator)
                candidates.append((profile, rule_id, name, kind, repeating, identifier_slice, value_set))
            except Unproved as error:
                profile["unmapped"].append({"ruleID": rule_id, "reason": str(error)})
    hydrate(index, archives, assets, [row[-1] for row in candidates])
    supplements = defaultdict(set)
    for key, resource in index.resources.items():
        if key[3] == "CodeSystem" and isinstance(resource.get("supplements"), str):
            supplements[resource["supplements"].split("|", 1)[0]].add(key[0])
    memberships = []
    for profile, rule_id, name, kind, repeating, identifier_slice, value_set in candidates:
        try:
            include = compose(index.resources[value_set])
            systems, implicit = system_candidates(index, profile["identity"][0], value_set, include, supplements)
            if kind == "code":
                # Primitive codes carry their system/version implicitly in the binding itself.
                implicit = True
            memberships.append((profile, rule_id, name, kind, repeating, identifier_slice, value_set, include, systems, implicit))
        except Unproved as error:
            profile["unmapped"].append({"ruleID": rule_id, "reason": str(error)})
    hydrate(index, archives, assets, [key for row in memberships for key in row[-2]])
    tables, fields, table_ids, field_ids, memo = [], [], {}, {}, {}
    def intern(values, identifiers, value):
        token = base.canonical_json(value)
        if token not in identifiers:
            identifiers[token] = len(values)
            values.append(value)
        return identifiers[token]
    # Preserve direct mapping/table indices and append the new occurrence family.
    memberships.sort(key=lambda row: row[5] is not None)
    for profile, rule_id, name, kind, repeating, identifier_slice, value_set, include, systems, implicit in memberships:
        try:
            token = (value_set, tuple(systems), implicit)
            if token not in memo:
                memo[token] = finite_membership(index, value_set, include, systems, implicit)
            table = intern(tables, table_ids, memo[token])
            descriptor = {"name": name, "kind": kind, "repeating": repeating, "ruleID": rule_id, "table": table}
            if identifier_slice is not None:
                descriptor["identifierSlice"] = identifier_slice
            field = intern(fields, field_ids, descriptor)
            profile["fieldIndexes"].append(field)
        except Unproved as error:
            profile["unmapped"].append({"ruleID": rule_id, "reason": str(error)})
    for profile in profiles:
        profile["unmapped"].sort(key=lambda item: item["ruleID"])
        reasons.update(item["reason"] for item in profile["unmapped"])
    mapped = sum(len(profile["fieldIndexes"]) for profile in profiles)
    unmapped = sum(len(profile["unmapped"]) for profile in profiles)
    prohibited = sum(len(profile["inapplicable"]) for profile in profiles)
    return {"tables": tables, "fields": fields, "profiles": profiles,
            "counts": {"mappedApplications": mapped, "mappedRuleIDs": len({field["ruleID"] for field in fields}),
                       "unmappedApplications": unmapped, "prohibitedApplications": prohibited,
                       "requiredApplications": mapped + unmapped + prohibited,
                       "mappedProfiles": sum(bool(profile["fieldIndexes"]) for profile in profiles),
                       "tableCount": len(tables), "fieldCount": len(fields), "unmappedReasons": dict(sorted(reasons.items()))},
            "scope": "Required direct unsliced R4 code, Coding and CodeableConcept and literal Identifier.use slices; closed single-system exact whole or explicit concept sets; applicable visible complete versions must agree.",
            "fingerprint": "SHA-256 of canonical JSON of profile identity and original inventory rule.",
            "nativeAdmissionQualified": False}


def binding_swift(coverage, inventory_rules):
    """Small shared table and field descriptors; per-profile application indices use existing inventory IDs."""
    def quote(value):
        return json.dumps(value, ensure_ascii=False)
    def array(values):
        return "[" + ", ".join(quote(value) for value in values) + "]"
    lines = ["", "extension GeneratedProfileValidation {", "    // Required bindings proven against the exact package closure.",
             "    static let requiredBindingTables: [RequiredBindingEvaluator.Table] = ["]
    for table in coverage["tables"]:
        lines.extend([f'        .init(system: {quote(table["system"])}, versions: {array(table["versions"])},',
                      f'              allowsImplicitVersion: {str(table["allowsImplicitVersion"]).lower()}, codes: ['])
        lines.extend(f'            {quote(code)},' for code in table["codes"])
        lines.append("        ]),")
    lines += ["    ]", "", "    static let requiredBindingFields: [RequiredBindingEvaluator.Field] = ["]
    for field in coverage["fields"]:
        lines.extend([f'        .init(name: {quote(field["name"])}, kind: .{field["kind"]}, repeating: {str(field["repeating"]).lower()},',
                      f'              table: {field["table"]}, ruleID: {field["ruleID"]},'])
        selector = field.get("identifierSlice")
        if selector:
            closed = str(selector["closed"]).lower()
            lines.append(f'              identifierSlice: .init(name: {quote(selector["name"])}, closed: {closed}, patterns: [')
            for pattern in selector["patterns"]:
                lines.append(f'                  .init(name: {quote(pattern["name"])}, system: {quote(pattern["system"])}, code: {quote(pattern["code"])}),')
            lines.append("              ]),")
        lines.append(f'              canonicalRule: {quote(base.canonical_json(inventory_rules[field["ruleID"]]))}),')
    profile_shapes, shape_ids, applications = [], {}, []
    for profile in coverage["profiles"]:
        if not profile["fieldIndexes"]:
            # A profile with no native binding mapping has no executable claim.
            continue
        shape = (profile["resourceType"], tuple(profile["fieldIndexes"]),
                 tuple(item["ruleID"] for item in profile["unmapped"]))
        if shape not in shape_ids:
            shape_ids[shape] = len(profile_shapes)
            profile_shapes.append(shape)
        applications.append((profile["identity"], shape_ids[shape]))
    lines += ["    ]", "", "    static let requiredBindingProfileShapes: [RequiredBindingEvaluator.Profile] = ["]
    for resource_type, fields, unmapped in profile_shapes:
        lines.append(f'        .init(resourceType: {quote(resource_type)}, fields: {list(fields)}, unmapped: {list(unmapped)}),')
    lines += ["    ]", "", "    static let requiredBindingProfiles: [[String]: Int] = ["]
    for identity, shape in applications:
        lines.append(f'        {array(identity)}: {shape},')
    lines += ["    ]", "}", ""]
    return "\n".join(lines)

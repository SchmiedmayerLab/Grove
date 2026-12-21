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
SOURCE_TYPE_BINDINGS = {
    "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-source-type":
        "https://grovealliance.org/fhir/healthkit/ValueSet/healthkit-source-type",
    "https://grovealliance.org/fhir/providers/StructureDefinition/provider-source-type":
        "https://grovealliance.org/fhir/providers/ValueSet/provider-source-type",
}
# Fingerprint of the verified HealthKit source-type body without its publication date.
# The signed inventory and FSH declare documentation as a link only for all 221 codes.
HEALTHKIT_DOCUMENTATION_SYSTEM = "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-source-type"
HEALTHKIT_DOCUMENTATION_FINGERPRINT = "13c74337811e812715bfea47ad2f4aac23d242f46500e5c854becaeab079f1cf"


class Unproved(ValueError):
    """An obligation whose complete membership cannot be proved from the local closure."""


def require(condition, reason):
    if not condition:
        raise Unproved(reason)


def metadata_only(resource, allowed=METADATA):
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
    require(core_definition.get("fhirVersion") == "4.0.1", "unresolvedCoreWireShape")
    core = base.rows(core_definition).get(identifier, {})
    wire = element.get("base", {})
    require(wire.get("path", "").rsplit(".", 1)[-1] == parts[1] and wire.get("max") in {"1", "*"}
            and core.get("max") == wire["max"] and core.get("type") == [{"code": kind}]
            and not core.get("slicing") and not core.get("contentReference"), "unresolvedCoreWireShape")
    require(not element.get("modifierExtension"), "sliceOrContentReference")
    return parts[1], TYPES[kind], wire["max"] == "*"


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
    parent = elements.get(root, {})
    slicing = parent.get("slicing", {})
    require(set(slicing) <= {"discriminator", "rules", "ordered", "description"}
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
    require(parent.get("type") == [{"code": "Identifier"}] and parent.get("max") != "0"
            and base.structural_wire_shape(parent, original[0], "identifier") ==
            {"field": "identifier", "repeating": True, "wireKind": "object"}
            and not parent.get("contentReference") and not parent.get("modifierExtension"),
            "unresolvedCoreWireShape")
    selectors = {}
    # Check every sibling, including prohibited slices: the complete discriminator partition
    # must have distinct simple patterns. Re-slices and unknown discriminators defer.
    for name, sibling in elements.items():
        if not name.startswith(root + ":") or "." in name[len(root) + 1:]:
            continue
        require("/" not in name and sibling.get("sliceName") == name[len(root) + 1:]
                and sibling.get("path") == root and sibling.get("type") == [{"code": "Identifier"}]
                and not any(sibling.get(key) for key in ("slicing", "contentReference", "modifierExtension", "sliceIsConstraining"))
                and base.structural_wire_shape(sibling, original[0], "identifier") ==
                {"field": "identifier", "repeating": True, "wireKind": "object"},
                "unsupportedIdentifierSlice")
        type_element = elements.get(name + ".type", {})
        pattern = type_element.get("patternCodeableConcept", {})
        codings = pattern.get("coding", [])
        require(type_element.get("path") == root + ".type"
                and type_element.get("min") == 1 and type_element.get("max") == "1"
                and type_element.get("type") == [{"code": "CodeableConcept"}]
                and base.structural_wire_shape(type_element, original_type[1], "type") ==
                {"field": "type", "repeating": False, "wireKind": "object"}
                and not any(type_element.get(key) for key in ("slicing", "contentReference", "modifierExtension"))
                and not any(key.startswith(name + ".type:") for key in elements)
                and not any(key.startswith("fixed") for key in type_element)
                and set(pattern) == {"coding"} and len(codings) == 1
                and set(codings[0]) == {"system", "code"}
                and all(isinstance(value, str) and value.isascii() and 0 < len(value) <= 256
                        for value in codings[0].values()), "unsupportedIdentifierSlicePattern")
        selector = (codings[0]["system"], codings[0]["code"])
        require(selector not in selectors.values(), "ambiguousIdentifierSlicePattern")
        selectors[name] = selector
    require(slice_id in selectors and elements[slice_id].get("max") != "0"
            and element.get("type") == [{"code": "code"}]
            and not any(element.get(key) for key in ("slicing", "sliceName", "sliceIsConstraining", "contentReference", "modifierExtension"))
            and not any(key.startswith(slice_id + ".use:") for key in elements)
            and base.structural_wire_shape(element, original[1], "use") ==
            {"field": "use", "repeating": False, "wireKind": "string"},
            "unresolvedCoreWireShape")
    system, code = selectors[slice_id]
    return "use", "code", False, {"name": slice_id[len(root) + 1:], "system": system, "code": code}


def identifier_aggregate_occurrence(index, snapshot, elements, element):
    """The aggregate required use binding applies to the complete physical Identifier collection."""
    resource_type = snapshot["type"]
    root = resource_type + ".identifier"
    resource = index.resources[(*snapshot["identity"], "StructureDefinition")]
    require(snapshot["kind"] == "resource" and not resource.get("abstract"), "notConcreteResource")
    require(resource.get("fhirVersion") == "4.0.1" and all(value.isascii() for value in snapshot["identity"]),
            "unsupportedProfileIdentity")
    require(element.get("id") == element.get("path") == root + ".use"
            and element.get("type") == [{"code": "code"}]
            and element.get("binding", {}).get("valueSet") == "http://hl7.org/fhir/ValueSet/identifier-use|4.0.1"
            and not any(element.get(key) for key in ("slicing", "sliceName", "sliceIsConstraining", "contentReference", "modifierExtension"))
            and not any(name.startswith(root + ".use:") for name in elements), "nonDirectOrChoice")
    parent = elements.get(root, {})
    core = base.core_structural_chain(index, snapshot["identity"][0], resource_type, ("identifier", "use"))
    require(core is not None and parent.get("id") == parent.get("path") == root
            and parent.get("type") == core[0].get("type") == [{"code": "Identifier"}]
            and core[1].get("type") == [{"code": "code"}]
            and core[1].get("binding", {}).get("strength") == "required"
            and core[1].get("binding", {}).get("valueSet") == "http://hl7.org/fhir/ValueSet/identifier-use|4.0.1"
            and base.structural_wire_shape(parent, core[0], "identifier") ==
            {"field": "identifier", "repeating": True, "wireKind": "object"}
            and base.structural_wire_shape(element, core[1], "use") ==
            {"field": "use", "repeating": False, "wireKind": "string"}
            and base.structural_bounds(parent, True) is not None
            and base.structural_bounds(element, False) is not None
            and not parent.get("modifierExtension") and not parent.get("contentReference"), "nonDirectOrChoice")
    # Reuse the exact signed slice proof for every active sibling. No aggregate
    # mapping is emitted if any active sibling changes the required binding.
    active = [name for name, sibling in elements.items() if name.startswith(root + ":")
              and "." not in name[len(root) + 1:] and sibling.get("max") != "0"]
    require(bool(active), "nonDirectOrChoice")
    for name in active:
        use = elements.get(name + ".use", {})
        require(use.get("binding") == element.get("binding") and use.get("max") != "0",
                "inconsistentAggregateIdentifierBinding")
        identifier_slice_occurrence(index, snapshot, elements, use)
    return "use", "code", False




# Keep the original action roster for verifying the retained coverage transition.
PLAN_ACTION_CONDITION = "PlanDefinition.action.condition.kind"
PLAN_ACTION_CODE_BINDINGS = {
    "PlanDefinition.action.priority": ("action", "request-priority", 0),
    "PlanDefinition.action.relatedAction.relationship": ("relatedAction", "action-relationship-type", 1),
    "PlanDefinition.action.participant.type": ("participant", "action-participant-type", 1),
    "PlanDefinition.action.groupingBehavior": ("action", "action-grouping-behavior", 0),
    "PlanDefinition.action.selectionBehavior": ("action", "action-selection-behavior", 0),
    "PlanDefinition.action.requiredBehavior": ("action", "action-required-behavior", 0),
    "PlanDefinition.action.precheckBehavior": ("action", "action-precheck-behavior", 0),
    "PlanDefinition.action.cardinalityBehavior": ("action", "action-cardinality-behavior", 0),
}


def plan_action_code_occurrence(index, snapshot, elements, element, references):
    """Prove the exact R4 action self-reference and selected primitive-code occurrence."""
    identity = snapshot["identity"]
    resource = index.resources[(*identity, "StructureDefinition")]
    path = element.get("id")
    root = "PlanDefinition.action"
    recursive = root + ".action"
    core_identity = [CORE, F + "PlanDefinition", "4.0.1"]
    require((path in PLAN_ACTION_CODE_BINDINGS or path == PLAN_ACTION_CONDITION)
            and element.get("path") == path, "nonDirectOrChoice")
    require(snapshot["kind"] == "resource" and snapshot["type"] == "PlanDefinition" and not resource.get("abstract")
            and resource.get("fhirVersion") == "4.0.1" and all(part.isascii() for part in identity), "notConcreteResource")
    case, value_set, minimum = ("condition", "action-condition-kind", 1) if path == PLAN_ACTION_CONDITION else PLAN_ACTION_CODE_BINDINGS[path]
    parts = path.split(".")[1:]
    core = base.core_structural_chain(index, identity[0], "PlanDefinition", parts)
    core_key = (*core_identity, "StructureDefinition")
    require(core is not None and index.resolve(identity[0], F + "PlanDefinition|4.0.1") == [core_key], "unresolvedCoreWireShape")
    core_elements = base.rows(index.resources[core_key])
    prohibited = set(snapshot["prohibitedElements"])
    recursive_member = elements.get(recursive, {})
    original_recursive = core_elements.get(recursive, {})
    canonical = recursive_member.get("contentReference")
    expected_reference = "#" + root if identity == core_identity else F + "PlanDefinition#" + root
    require(canonical == expected_reference and original_recursive.get("contentReference") == "#" + root
            and recursive_member.get("id") == recursive_member.get("path") == recursive
            and recursive_member.get("base") == original_recursive.get("base")
            and recursive_member.get("min") == original_recursive.get("min") == 0
            and recursive_member.get("max") == original_recursive.get("max") == "*"
            and not recursive_member.get("type") and not original_recursive.get("type")
            and recursive not in prohibited
            and not any(recursive_member.get(k) or original_recursive.get(k) for k in
                        ("slicing", "sliceName", "sliceIsConstraining", "extension", "modifierExtension", "representation", "isModifier"))
            and not any(n.startswith(recursive + ":") or n.startswith(recursive + ".") for n in elements),
            "unprovedRecursiveActionReference")
    resolved = [references[i] for i in snapshot["references"] if references[i]["relation"] == "contentReference"
                and references[i]["element"] == recursive]
    require(len(resolved) == 1 and resolved[0]["canonical"] == canonical and resolved[0]["resolution"] == "resolved"
            and resolved[0]["targetElement"] == root and resolved[0]["candidates"] == [core_identity]
            and resolved[0]["resourceType"] == "StructureDefinition" and resolved[0]["applicability"] == "conditional"
            and not resolved[0]["definitionConflicts"], "unprovedRecursiveActionReference")
    for i, original in enumerate(core):
        identifier = "PlanDefinition." + ".".join(parts[:i + 1])
        member = elements.get(identifier, {})
        leaf = i == len(core) - 1
        code = "code" if leaf else "BackboneElement"
        wire = {"field": parts[i], "repeating": not leaf, "wireKind": "string" if leaf else "object"}
        require(member.get("id") == member.get("path") == identifier and identifier not in prohibited
                and member.get("type") == original.get("type") == [{"code": code}]
                and member.get("base") == original.get("base")
                and base.structural_wire_shape(member, original, parts[i]) == wire
                and base.structural_bounds(member, not leaf) is not None and member.get("max") != "0"
                and not any(m.get(k) for m in (member, original) for k in
                            ("slicing", "sliceName", "sliceIsConstraining", "contentReference", "extension", "modifierExtension", "representation", "isModifier"))
                and not any(n.startswith(identifier + ":") for n in elements), "unresolvedCoreWireShape")
        if i > 0 and not leaf:
            require(member.get("min") == original.get("min") and member.get("max") == original.get("max"),
                    "inconsistentRecursiveActionCardinality")
    require(element.get("min") == core[-1].get("min") == minimum and element.get("max") == core[-1].get("max") == "1"
            and not any(n.startswith(path + ".") for n in elements)
            and element.get("binding") == core[-1].get("binding")
            and element["binding"].get("strength") == "required"
            and element["binding"].get("valueSet") == "http://hl7.org/fhir/ValueSet/" + value_set + "|4.0.1",
            "unprovedRecursiveActionBinding")
    return parts[-1], "code", False, case


def document_relationship_occurrence(index, snapshot, elements, element):
    """Only the unsliced R4 DocumentReference.relatesTo.code binding."""
    identity = snapshot["identity"]
    resource = index.resources[(*identity, "StructureDefinition")]
    root = "DocumentReference.relatesTo"
    path = root + ".code"
    require(element.get("id") == element.get("path") == path, "nonDirectOrChoice")
    require(snapshot["kind"] == "resource" and snapshot["type"] == "DocumentReference" and not resource.get("abstract")
            and resource.get("fhirVersion") == "4.0.1" and all(part.isascii() for part in identity), "notConcreteResource")
    parent = elements.get(root, {})
    core = base.core_structural_chain(index, identity[0], "DocumentReference", ("relatesTo", "code"))
    require(core is not None and parent.get("id") == parent.get("path") == root
            and parent.get("type") == core[0].get("type") == [{"code": "BackboneElement"}]
            and element.get("type") == core[1].get("type") == [{"code": "code"}]
            and parent.get("base") == core[0].get("base") and element.get("base") == core[1].get("base")
            and base.structural_wire_shape(parent, core[0], "relatesTo") ==
            {"field": "relatesTo", "repeating": True, "wireKind": "object"}
            and base.structural_wire_shape(element, core[1], "code") ==
            {"field": "code", "repeating": False, "wireKind": "string"}
            and base.structural_bounds(parent, True) is not None
            and base.structural_bounds(element, False) is not None
            and parent.get("max") != "0" and element.get("max") == "1" and element.get("min") == 1
            and not ({root, path} & set(snapshot.get("prohibitedElements", []))), "unresolvedCoreWireShape")
    require(not any(member.get(key) for member in (parent, element, *core)
                    for key in ("slicing", "sliceName", "sliceIsConstraining", "contentReference", "extension", "modifierExtension", "representation", "isModifier"))
            and not any(name.startswith(root + ":") or name.startswith(path + ":") or name.startswith(path + ".")
                        for name in elements), "sliceOrContentReference")
    require(element.get("binding") == core[1].get("binding")
            and element["binding"].get("strength") == "required"
            and element["binding"].get("valueSet") == "http://hl7.org/fhir/ValueSet/document-relationship-type|4.0.1",
            "unprovedNestedCodeBinding")
    return "code", "code", False


NESTED_PRIMITIVE_BINDINGS = {
    "Device.udiCarrier.entryType": ("deviceUDI", "udi-entry-type"),
    "Device.deviceName.type": ("deviceName", "device-nametype"),
    "Device.deviceName:applicationName.type": ("deviceApplicationName", "device-nametype"),
    "Provenance.entity.role": ("provenanceRole", "provenance-entity-role"),
    "Provenance.entity.what.identifier.use": ("provenanceIdentifierUse", "identifier-use"),
    "Bundle.identifier.use": ("bundleIdentifierUse", "identifier-use"),
}


def exact_modifier(effective, original):
    left, right = effective.get("isModifier", False), original.get("isModifier", False)
    return type(left) is bool and type(right) is bool and left == right


def exact_element(resource, identifier, path):
    selected = [row for row in resource["snapshot"]["element"] if row["id"] == identifier]
    require(len(selected) == 1 and selected[0]["path"] == path, "ambiguousNestedBindingElement")
    return selected[0]


def nested_primitive_occurrence(index, snapshot, elements, element):
    identity = snapshot["identity"]
    resource = index.resources[(*identity, "StructureDefinition")]
    case, value_set = NESTED_PRIMITIVE_BINDINGS[element["id"]]
    parts = element["path"].split(".")
    require(snapshot["kind"] == "resource" and not resource.get("abstract") and resource.get("fhirVersion") == "4.0.1"
            and resource.get("url") == identity[1] and resource.get("version", "") == identity[2]
            and resource.get("type") == snapshot["type"] == parts[0] and all(part.isascii() for part in identity), "unsupportedProfileIdentity")
    core_keys = index.resolve(identity[0], F + parts[0] + "|4.0.1")
    require(list(core_keys) == [(CORE,F+parts[0],"4.0.1","StructureDefinition")], "unresolvedCoreWireShape")
    core_resource = index.resources[core_keys[0]]
    require(core_resource.get("resourceType") == "StructureDefinition" and core_resource.get("url") == F+parts[0]
            and core_resource.get("version") == "4.0.1" and core_resource.get("type") == parts[0], "unresolvedCoreWireShape")
    core = base.core_structural_chain(index, identity[0], parts[0], tuple(parts[1:]))
    require(core is not None and len(core) == len(parts)-1, "unresolvedCoreWireShape")
    path_parts = element["id"].split(".")
    members = [exact_element(resource, ".".join(path_parts[:i]), ".".join(parts[:i])) for i in range(2,len(parts)+1)]
    require(members[-1] == element and element.get("binding") == core[-1].get("binding")
            and element["binding"].get("valueSet") == "http://hl7.org/fhir/ValueSet/" + value_set + "|4.0.1", "unprovedNestedCodeBinding")
    for pos, (effective, original, name) in enumerate(zip(members, core, parts[1:])):
        wire = "string" if pos == len(members)-1 else "object"
        repeating = pos == 0 and parts[0] != "Bundle"
        require(effective.get("base") == original.get("base") and effective.get("max") != "0"
                and exact_modifier(effective, original)
                and base.structural_wire_shape(effective, original, name) == {"field":name,"repeating":repeating,"wireKind":wire}
                and base.structural_bounds(effective,repeating) is not None
                and not any(effective.get(key) or original.get(key) for key in ("contentReference","modifierExtension","extension","representation")), "unresolvedCoreWireShape")
        actual_type, core_type = effective.get("type"), original.get("type")
        if name == "what":
            require(actual_type == [{"code":"Reference","targetProfile":[F+"Resource|4.0.1"]}]
                    and core_type == [{"code":"Reference","targetProfile":[F+"Resource"]}], "unresolvedReferenceTarget")
        else:
            require(actual_type == core_type and len(actual_type) == 1 and set(actual_type[0]) == {"code"}, "unresolvedCoreWireShape")
        require(not any(effective.get(key) or original.get(key) for key in ("slicing", "sliceName", "sliceIsConstraining"))
                or (pos == 0 and case in {"deviceName", "deviceApplicationName"}), "sliceOrContentReference")
        if case not in {"deviceName","deviceApplicationName"}:
            require(sum(row["path"] == effective["path"] for row in resource["snapshot"]["element"]) == 1,
                    "ambiguousNestedBindingElement")
    parent_path = parts[0]+"."+parts[1]
    slices = [name for name in elements if name.startswith(parent_path+":") and "." not in name[len(parent_path)+1:]]
    if slices or case == "deviceApplicationName" or members[0].get("slicing"):
        require(case in {"deviceName","deviceApplicationName"} and slices == [parent_path+":applicationName"], "unsupportedDeviceNameSlice")
        parent = exact_element(resource,parent_path,parent_path)
        selector = exact_element(resource,parent_path+":applicationName.type",parent_path+".type")
        require(parent.get("slicing") == {"discriminator":[{"type":"value","path":"type"}],"rules":"open"}
                and selector.get("patternCode") == "user-friendly-name" and selector.get("type") == core[-1].get("type")
                and selector.get("base") == core[-1].get("base") and exact_modifier(selector,core[-1])
                and selector.get("min") == 1 and selector.get("max") == "1", "unsupportedDeviceNameSlice")
    require(element.get("min") == core[-1].get("min"), "unprovedNestedCodeMinimum")
    return parts[-1], "code", False, case


def optional_binding_absence(index, report, profiles, fields):
    snapshots = {tuple(row["identity"]):row for row in report["snapshots"]}
    result = []
    for profile in profiles:
        identity = tuple(profile["identity"])
        snapshot = snapshots[identity]
        resource = index.resources[(*identity,"StructureDefinition")]
        elements = base.rows(resource)
        selected = []
        for field_index in profile["fieldIndexes"]:
            field = fields[field_index]; rule = report["rules"][field["ruleID"]]
            leaf = elements.get(rule["element"],{})
            if field["ruleID"] in (1176,1326,2731) and (field["ruleID"] != 1326 or field.get("componentAbsencePartition") is None):
                require(resource.get("url") == identity[1] and resource.get("version", "") == identity[2]
                        and resource.get("type") == snapshot["type"] == "Observation"
                        and exact_element(resource,rule["element"],rule["path"]) == leaf
                        and rule["value"] == leaf.get("binding") and field["ruleID"] in snapshot["snapshotRules"], "unprovedOptionalBindingIdentity")
                chain = base.core_structural_chain(index,identity[0],"Observation",tuple(rule["path"].split(".")[1:]))
                require(chain is not None and exact_modifier(leaf,chain[-1]), "unprovedOptionalBindingModifier")
                if len(chain) > 1:
                    require(exact_modifier(elements["Observation.component"],chain[0]), "unprovedOptionalBindingModifier")
                if field["ruleID"] == 2731:
                    require(exact_modifier(elements["Observation.component:heartRateMotionContext"],chain[0]), "unprovedOptionalBindingModifier")
            if field["ruleID"] == 1176 and leaf.get("min") == 0:
                direct_occurrence(index,snapshot,elements,leaf)
                selected.append(field_index)
            elif field["ruleID"] == 1326 and field.get("componentAbsencePartition") is None and leaf.get("min") == 0:
                component_data_absent_occurrence(index,snapshot,elements,leaf)
                if elements["Observation.component"].get("min") == 0:
                    selected.append(field_index)
            elif field["ruleID"] == 2731:
                motion_context_occurrence(index,snapshot,elements,leaf)
                root = "Observation.component"
                siblings = [row for name,row in elements.items() if name.startswith(root+":") and "." not in name[len(root)+1:]]
                if elements[root].get("min") == 0 and all(row.get("min") == 0 for row in siblings):
                    selected.append(field_index)
            elif field.get("nestedPrimitive") and field["nestedPrimitive"] != "deviceApplicationName":
                parent = elements.get(".".join(rule["path"].split(".")[:2]),{})
                if parent.get("min") == 0 and not parent.get("slicing"):
                    selected.append(field_index)
        if selected:
            result.append({"identity":list(identity),"fieldIndexes":selected})
    return result


def component_data_absent_occurrence(index, snapshot, elements, element):
    """Prove one unsliced R4 Observation.component.dataAbsentReason occurrence."""
    resource = index.resources[(*snapshot["identity"], "StructureDefinition")]
    require(snapshot["kind"] == "resource" and not resource.get("abstract"), "notConcreteResource")
    require(resource.get("fhirVersion") == "4.0.1" and all(value.isascii() for value in snapshot["identity"]),
            "unsupportedProfileIdentity")
    path = "Observation.component.dataAbsentReason"
    require(snapshot["type"] == "Observation" and element.get("id") == path and element.get("path") == path
            and element.get("binding", {}).get("valueSet") == "http://hl7.org/fhir/ValueSet/data-absent-reason",
            "nonDirectOrChoice")
    parent = elements.get("Observation.component", {})
    sliced_paths = {identifier.split(":", 1)[0] for identifier in elements if ":" in identifier}
    require(parent.get("id") == parent.get("path") == "Observation.component" and parent.get("max") != "0"
            and base.unambiguous_structural_member(parent, "component", sliced_paths)
            and base.unambiguous_structural_member(element, "dataAbsentReason", sliced_paths)
            and not any(member.get("modifierExtension") for member in (parent, element)), "nonDirectOrChoice")
    originals = base.core_structural_chain(index, snapshot["identity"][0], "Observation", ("component", "dataAbsentReason"))
    require(originals is not None and parent.get("type") == originals[0].get("type") == [{"code": "BackboneElement"}]
            and element.get("type") == originals[1].get("type") == [{"code": "CodeableConcept"}]
            and base.structural_wire_shape(parent, originals[0], "component") ==
            {"field": "component", "repeating": True, "wireKind": "object"}
            and base.structural_wire_shape(element, originals[1], "dataAbsentReason") ==
            {"field": "dataAbsentReason", "repeating": False, "wireKind": "object"}
            and base.structural_bounds(parent, True) is not None
            and base.structural_bounds(element, False) is not None, "nonDirectOrChoice")
    return "dataAbsentReason", "concept", False


def component_slice_selectors(index, snapshot, elements):
    """Exact distinct literal code patterns on the top-level R4 component array.

    Shared with inherited component occurrence proof; no general pattern evaluator.
    """
    resource = index.resources[(*snapshot["identity"], "StructureDefinition")]
    require(snapshot["kind"] == "resource" and not resource.get("abstract"), "notConcreteResource")
    require(snapshot["type"] == "Observation" and resource.get("fhirVersion") == "4.0.1"
            and all(value.isascii() for value in snapshot["identity"]), "unsupportedProfileIdentity")
    root = "Observation.component"
    parent = elements.get(root, {})
    slicing = parent.get("slicing", {})
    require(set(slicing) <= {"discriminator", "rules", "ordered", "description"}
            and slicing.get("discriminator") == [{"type": "pattern", "path": "code"}]
            and slicing.get("rules") in {"open", "closed"} and slicing.get("ordered", False) is False,
            "unsupportedComponentSlicing")
    original = base.core_structural_chain(index, snapshot["identity"][0], "Observation", ("component", "code"))
    require(original is not None and original[0].get("type") == [{"code": "BackboneElement"}]
            and original[1].get("type") == [{"code": "CodeableConcept"}]
            and parent.get("id") == parent.get("path") == root
            and parent.get("type") == [{"code": "BackboneElement"}] and parent.get("max") != "0"
            and base.structural_wire_shape(parent, original[0], "component") ==
            {"field": "component", "repeating": True, "wireKind": "object"}
            and base.structural_bounds(parent, True) is not None
            and not parent.get("contentReference") and not parent.get("modifierExtension"), "unresolvedCoreWireShape")
    selectors = {}
    for name, sibling in elements.items():
        if not name.startswith(root + ":") or "." in name[len(root) + 1:]:
            continue
        role = name[len(root) + 1:]
        require(role.isascii() and "/" not in role and ":" not in role
                and sibling.get("sliceName") == role and sibling.get("path") == root
                and sibling.get("type") == [{"code": "BackboneElement"}]
                and not any(sibling.get(key) for key in ("slicing", "contentReference", "modifierExtension", "sliceIsConstraining"))
                and base.structural_wire_shape(sibling, original[0], "component") ==
                {"field": "component", "repeating": True, "wireKind": "object"}
                and base.structural_bounds(sibling, True) is not None, "unsupportedComponentSlice")
        code_element = elements.get(name + ".code", {})
        pattern = code_element.get("patternCodeableConcept", {})
        codings = pattern.get("coding", [])
        require(code_element.get("path") == root + ".code"
                and code_element.get("min") == 1 and code_element.get("max") == "1"
                and code_element.get("type") == [{"code": "CodeableConcept"}]
                and base.structural_wire_shape(code_element, original[1], "code") ==
                {"field": "code", "repeating": False, "wireKind": "object"}
                and not any(code_element.get(key) for key in ("slicing", "contentReference", "modifierExtension"))
                and not any(key.startswith(name + ".code:") for key in elements)
                and not any(key.startswith("fixed") or (key.startswith("pattern") and key != "patternCodeableConcept")
                            for key in code_element)
                and set(pattern) == {"coding"} and len(codings) == 1
                and set(codings[0]) == {"system", "code"}
                and all(isinstance(value, str) and value.isascii() and 0 < len(value) <= 256
                        for value in codings[0].values()), "unsupportedComponentSlicePattern")
        selector = (codings[0]["system"], codings[0]["code"])
        require(selector not in selectors.values(), "ambiguousComponentSlicePattern")
        selectors[name] = selector
    return selectors


def sliced_component_absence_occurrence(index, snapshot, elements, element):
    """Prove the aggregate absence binding through an exact component partition."""
    from generate_grove_fhir_inherited_invariants import component_slice_selectors as inherited_partition

    resource = index.resources[(*snapshot["identity"], "StructureDefinition")]
    root = "Observation.component"
    path = root + ".dataAbsentReason"
    require(snapshot["kind"] == "resource" and snapshot["type"] == "Observation"
            and not resource.get("abstract") and resource.get("fhirVersion") == "4.0.1"
            and all(item.isascii() for item in snapshot["identity"]), "notConcreteResource")
    require(element.get("id") == element.get("path") == path
            and element.get("binding") == {"strength": "required", "valueSet": "http://hl7.org/fhir/ValueSet/data-absent-reason"},
            "nonDirectOrChoice")
    proof = inherited_partition(index, snapshot["identity"][0], elements)
    require(proof is not None, "unsupportedComponentSlicing")
    _, _, selectors = proof
    originals = base.core_structural_chain(index, snapshot["identity"][0], "Observation", ("component", "dataAbsentReason"))
    require(originals is not None and originals[1].get("type") == [{"code": "CodeableConcept"}], "unresolvedCoreWireShape")
    prohibited = set(snapshot["prohibitedElements"])

    def prove_leaf(identifier, leaf):
        require(leaf.get("id") == identifier and leaf.get("path") == path
                and leaf.get("type") == [{"code": "CodeableConcept"}]
                and leaf.get("base") == originals[1].get("base")
                and base.structural_wire_shape(leaf, originals[1], "dataAbsentReason") ==
                {"field": "dataAbsentReason", "repeating": False, "wireKind": "object"}
                and base.structural_bounds(leaf, False) is not None
                and leaf.get("max") in {"0", "1"}
                and leaf.get("binding") == element["binding"]
                and not any(leaf.get(key) for key in ("slicing", "sliceName", "sliceIsConstraining", "contentReference", "modifierExtension"))
                and not any(key.startswith(identifier + ":") for key in elements), "unprovedSliceAbsenceBinding")
        require((identifier in prohibited) == (leaf["max"] == "0"), "unprovedSliceAbsenceProhibition")

    prove_leaf(path, element)
    require(element["max"] == "1" and root not in prohibited, "nonDirectOrChoice")
    patterns = []
    for identifier, pattern in sorted(selectors.items()):
        require(elements[identifier].get("max") != "0" and identifier not in prohibited
                and base.structural_bounds(elements[identifier], True) is not None, "unprovedSliceAbsenceProhibition")
        leaf_id = identifier + ".dataAbsentReason"
        leaf = elements.get(leaf_id, {})
        prove_leaf(leaf_id, leaf)
        patterns.append({**pattern, "prohibited": leaf["max"] == "0"})
    return {"open": elements[root]["slicing"]["rules"] == "open", "patterns": patterns}


def typed_choice_names(original, logical, selected):
    """Known literal R4 choice fields, including primitive companions."""
    types = [item["code"] for item in original.get("type", [])]
    require(selected in types and len(types) == len(set(types))
            and all(code.isascii() and code.isalnum() for code in types), "unsupportedComponentChoice")
    names = [logical + code[:1].upper() + code[1:] for code in types]
    require(len(names) == len(set(names)), "unsupportedComponentChoice")
    return sorted(names + ["_" + name for name in names])


def concept_choice_names(original, logical):
    return typed_choice_names(original, logical, "CodeableConcept")


def motion_context_occurrence(index, snapshot, elements, element):
    root = "Observation.component:heartRateMotionContext"
    path = "Observation.component.value[x]"
    require(element.get("id") == root + ".value[x]" and element.get("path") == path
            and element.get("binding", {}).get("valueSet") ==
            "https://grovealliance.org/fhir/healthkit/ValueSet/healthkit-heart-rate-motion-context", "nonDirectOrChoice")
    selectors = component_slice_selectors(index, snapshot, elements)
    require(root in selectors and elements[root].get("max") != "0" and element.get("max") != "0"
            and element.get("type") == [{"code": "CodeableConcept"}]
            and not any(element.get(key) for key in ("slicing", "sliceName", "sliceIsConstraining", "contentReference", "modifierExtension"))
            and not any(key.startswith(root + ".value[x]:") for key in elements),
            "unsupportedComponentChoice")
    original = base.core_structural_chain(index, snapshot["identity"][0], "Observation", ("component", "value[x]"))
    require(original is not None and original[1].get("max") == "1"
            and not original[1].get("slicing") and not original[1].get("contentReference")
            and element.get("base", {}).get("path") == path and element["base"].get("max") == "1"
            and base.structural_bounds(element, False) is not None, "unresolvedCoreWireShape")
    names = concept_choice_names(original[1], "value")
    system, code = selectors[root]
    require((system, code) ==
            ("https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key", "HKMetadataKeyHeartRateMotionContext"),
            "unsupportedComponentSlicePattern")
    return "valueCodeableConcept", "concept", False, {
        "name": "heartRateMotionContext", "system": system, "code": code,
        "knownChoiceNames": names,
    }


def root_value_choice_occurrence(index, snapshot, elements, element):
    """Only the direct unsliced singleton CodeableConcept Observation value choice."""
    resource = index.resources[(*snapshot["identity"], "StructureDefinition")]
    require(snapshot["kind"] == "resource" and not resource.get("abstract"), "notConcreteResource")
    require(snapshot["type"] == "Observation" and resource.get("fhirVersion") == "4.0.1"
            and all(item.isascii() for item in snapshot["identity"]), "unsupportedProfileIdentity")
    path = "Observation.value[x]"
    require(element.get("id") == element.get("path") == path
            and element.get("type") == [{"code": "CodeableConcept"}]
            and not any(element.get(key) for key in ("slicing", "sliceName", "sliceIsConstraining", "contentReference", "modifierExtension"))
            and not any(key.startswith(path + ":") for key in elements), "nonDirectOrChoice")
    original = base.core_structural_chain(index, snapshot["identity"][0], "Observation", ("value[x]",))
    require(original is not None and original[0].get("max") == "1"
            and not original[0].get("slicing") and not original[0].get("contentReference")
            and element.get("base", {}).get("path") == path and element["base"].get("max") == "1"
            and element.get("max") != "0" and base.structural_bounds(element, False) is not None,
            "unresolvedCoreWireShape")
    return "valueCodeableConcept", "concept", False, concept_choice_names(original[0], "value")


def quantity_comparator_occurrence(index, snapshot, elements, element):
    """Prove the direct singleton Quantity arm, including the exact R4 closed Quantity slice."""
    source = snapshot["identity"][0]
    resource = index.resources[(*snapshot["identity"], "StructureDefinition")]
    require(snapshot["kind"] == "resource" and not resource.get("abstract"), "notConcreteResource")
    require(snapshot["type"] == "Observation" and resource.get("fhirVersion") == "4.0.1"
            and all(value.isascii() for value in snapshot["identity"]), "unsupportedProfileIdentity")
    path = "Observation.value[x]"
    root = elements.get(path, {})
    chain = base.core_structural_chain(index, source, "Observation", ("value[x]",))
    quantity = base.core_structural_chain(index, source, "Quantity", ("comparator",))
    require(chain is not None and quantity is not None and chain[0].get("max") == "1"
            and root.get("id") == root.get("path") == path
            and root.get("type") == [{"code": "Quantity"}] and root.get("base") == chain[0].get("base")
            and root.get("max") == "1"
            and not any(root.get(key) for key in ("sliceName", "contentReference", "modifierExtension", "sliceIsConstraining")),
            "unresolvedQuantityChoice")
    parent_id = element["id"].rsplit(".", 1)[0]
    if parent_id == path + ":valueQuantity":
        sibling = elements.get(parent_id, {})
        slicing = root.get("slicing", {})
        require(set(slicing) <= {"discriminator", "ordered", "rules", "description"}
                and slicing.get("discriminator") == [{"type": "type", "path": "$this"}]
                and slicing.get("rules") == "closed" and slicing.get("ordered", False) is False
                and sibling.get("sliceName") == "valueQuantity" and sibling.get("path") == path
                and sibling.get("type") == root.get("type") and sibling.get("base") == root.get("base")
                and sibling.get("max") == "1"
                and not any(sibling.get(key) for key in ("slicing", "contentReference", "modifierExtension", "sliceIsConstraining"))
                and {name for name in elements if name.startswith(path + ":") and "." not in name[len(path) + 1:]} == {parent_id},
                "unresolvedQuantityChoice")
    else:
        require(parent_id == path and not root.get("slicing") and not any(name.startswith(path + ":") for name in elements),
                "unresolvedQuantityChoice")
    require(element.get("path") == path + ".comparator" and element.get("type") == [{"code": "code"}]
            and element.get("binding", {}).get("valueSet") == "http://hl7.org/fhir/ValueSet/quantity-comparator|4.0.1"
            and quantity[0].get("binding", {}).get("valueSet") == element["binding"]["valueSet"]
            and element.get("max") != "0" and base.structural_bounds(element, False) is not None
            and base.structural_wire_shape(element, quantity[0], "comparator") ==
            {"field": "comparator", "repeating": False, "wireKind": "string"}
            and not any(element.get(k) for k in ("slicing", "sliceName", "contentReference", "modifierExtension", "sliceIsConstraining"))
            and not any(name.startswith(element["id"] + ":") for name in elements), "unresolvedQuantityComparator")
    return "comparator", "code", False, typed_choice_names(chain[0], "value", "Quantity")


def provider_extension_occurrence(index, snapshot, elements, element):
    """Reuse the exact inherited URL-slice proof for the required provider code."""
    from generate_grove_fhir_inherited_invariants import extension_slice_selectors

    resource = index.resources[(*snapshot["identity"], "StructureDefinition")]
    require(snapshot["kind"] == "resource" and not resource.get("abstract"), "notConcreteResource")
    require(snapshot["type"] == "Observation" and resource.get("fhirVersion") == "4.0.1"
            and all(value.isascii() for value in snapshot["identity"]), "unsupportedProfileIdentity")
    parent_id = "Observation.extension:provider"
    path = "Observation.extension.value[x]"
    url = "https://grovealliance.org/fhir/providers/StructureDefinition/provider"
    value_set = "https://grovealliance.org/fhir/providers/ValueSet/provider"
    aggregate = elements.get("Observation.extension", {})
    parent = elements.get(parent_id, {})
    selectors = extension_slice_selectors(index, snapshot["identity"][0], aggregate, elements)
    selector = selectors.get(parent_id, {})
    require(selector.get("url") == url and parent.get("max") == "1"
            and aggregate.get("base", {}).get("max") == "*" and parent.get("base") == aggregate.get("base")
            and element.get("id") == parent_id + ".value[x]" and element.get("path") == path
            and element.get("type") == [{"code": "code"}] and element.get("max") == "1"
            and element.get("binding", {}).get("valueSet") == value_set
            and element.get("base", {}).get("path") == "Extension.value[x]" and element["base"].get("max") == "1"
            and not any(element.get(key) for key in ("slicing", "sliceName", "contentReference", "modifierExtension", "sliceIsConstraining"))
            and not any(key.startswith(element["id"] + ":") for key in elements), "unresolvedProviderExtension")
    definition = index.resources[(*selector["profile"], "StructureDefinition")]
    extension = base.rows(definition).get("Extension.value[x]", {})
    original = base.core_structural_chain(index, selector["profile"][0], "Extension", ("value[x]",))
    require(original is not None and original[0].get("max") == "1"
            and extension.get("type") == element.get("type") and extension.get("binding") == element.get("binding")
            and extension.get("base") == element.get("base") and extension.get("max") == "1"
            and not any(extension.get(key) for key in ("slicing", "contentReference", "modifierExtension")),
            "unresolvedProviderExtension")
    return "valueCode", "code", False, {"url": url, "knownNames": typed_choice_names(original[0], "value", "code")}


def source_type_extension_occurrence(index, snapshot, elements, element):
    """The exact source-type Extension profile owns this required binding."""
    from generate_grove_fhir_inherited_invariants import core_definition, fixed_extension_url

    identity = snapshot["identity"]
    resource = index.resources[(*identity, "StructureDefinition")]
    source, url, _ = identity
    original = core_definition(index, source, "Extension")
    require(url in SOURCE_TYPE_BINDINGS and snapshot["kind"] == "complex-type" and snapshot["type"] == "Extension"
            and not resource.get("abstract") and resource.get("derivation") == "constraint"
            and resource.get("fhirVersion") == "4.0.1" and original is not None,
            "unresolvedSourceTypeExtension")
    core_key, core = original
    original_value = core["Extension.value[x]"]
    require(resource.get("baseDefinition") in {F + "Extension", F + "Extension|4.0.1"}
            and index.resolve(source, resource["baseDefinition"]) == [core_key]
            and fixed_extension_url(elements.get("Extension.url"), core["Extension.url"]) == url
            and element.get("id") == element.get("path") == "Extension.value[x]"
            and element.get("type") == [{"code": "code"}] and element.get("min") == 1 and element.get("max") == "1"
            and element.get("base") == original_value.get("base") and original_value.get("max") == "1"
            and element.get("binding", {}).get("valueSet") == SOURCE_TYPE_BINDINGS[url]
            and not any(element.get(k) for k in ("slicing", "sliceName", "sliceIsConstraining", "contentReference", "modifierExtension"))
            and not any(name.startswith("Extension.value[x]:") for name in elements), "unresolvedSourceTypeExtension")
    return "valueCode", "code", False, typed_choice_names(original_value, "value", "code")


def selected_source_type_extensions(index, report, profiles, fields):
    """Bind only exact concrete host slices selecting the two proved Extension profiles."""
    from generate_grove_fhir_inherited_invariants import extension_slice_selectors

    extension_fields = {}
    for profile in profiles:
        for i in profile["fieldIndexes"]:
            if fields[i].get("sourceTypeExtensionChoice"):
                extension_fields[tuple(profile["identity"])] = i
    selected, unresolved = [], []
    for snapshot in report["snapshots"]:
        identity = snapshot["identity"]
        resource = index.resources[(*identity, "StructureDefinition")]
        if snapshot["kind"] != "resource" or resource.get("abstract") or resource.get("fhirVersion") != "4.0.1":
            continue
        elements = base.rows(resource)
        root = snapshot["type"] + ".extension"
        aggregate = elements.get(root)
        if aggregate is None:
            continue
        candidates = []
        for name, element in elements.items():
            if not name.startswith(root + ":") or "." in name[len(root) + 1:] or name in snapshot["prohibitedElements"]:
                continue
            if element.get("max") == "0":
                continue
            for typ in element.get("type", []):
                for canonical in typ.get("profile", []):
                    if canonical.split("|", 1)[0] in SOURCE_TYPE_BINDINGS:
                        candidates.append(name)
        if not candidates:
            continue
        selectors = extension_slice_selectors(index, identity[0], aggregate, elements)
        for name in sorted(set(candidates)):
            selector = selectors.get(name, {})
            field = extension_fields.get(tuple(selector.get("profile", ())))
            leaf = elements.get(name + ".value[x]")
            parent = elements[name]
            if (field is None or aggregate.get("base", {}).get("max") != "*"
                    or parent.get("base") != aggregate.get("base")
                    or parent.get("max") not in {"1", "*"}
                    or name + ".value[x]" in snapshot["prohibitedElements"]
                    or (leaf is not None and (
                        leaf.get("type") != [{"code": "code"}] or leaf.get("base", {}).get("path") != "Extension.value[x]"
                        or leaf.get("base", {}).get("max") != "1" or leaf.get("max") != "1"
                        or (leaf.get("binding") is not None and leaf["binding"].get("valueSet") != SOURCE_TYPE_BINDINGS[selector["url"]])
                        or any(leaf.get(k) for k in ("slicing", "contentReference", "modifierExtension"))))):
                unresolved.append({"identity": identity, "element": name, "reason": "unprovedSourceTypeSelection"})
                continue
            selected.append({"identity": identity, "resourceType": snapshot["type"], "element": name,
                             "extensionIdentity": selector["profile"], "url": selector["url"], "fieldIndex": field})
    return {"selected": selected, "unresolved": unresolved}


def ucum_component_applicability(index, report):
    """Absence/applicability only for the exact imposed Heart Rate and inherited Vital Signs rule.

    Do not mark the required membership mapped: the UCUM terminology and actual
    validator equivalence are a separate proof.
    """
    checks = []
    targets = {F + "heartrate", F + "vitalsigns"}
    for snapshot in report["snapshots"]:
        identity = snapshot["identity"]
        if identity[0] != CORE or identity[1] not in targets or identity[2] != "4.0.1":
            continue
        elements = base.rows(index.resources[(*identity, "StructureDefinition")])
        root, path = "Observation.component", "Observation.component.value[x]"
        parent, element = elements.get(root, {}), elements.get(path, {})
        chain = base.core_structural_chain(index, identity[0], "Observation", ("component", "value[x]"))
        if (chain is None or parent.get("id") != root or parent.get("path") != root
                or parent.get("type") != [{"code": "BackboneElement"}]
                or base.structural_wire_shape(parent, chain[0], "component") !=
                {"field": "component", "repeating": True, "wireKind": "object"}
                or element.get("id") != path or element.get("path") != path
                or element.get("base") != chain[1].get("base") or chain[1].get("max") != "1"
                or element.get("type") != chain[1].get("type")
                or any(parent.get(k) or element.get(k) for k in ("slicing", "contentReference", "modifierExtension"))
                or any(n.startswith(root + ":") or n.startswith(path + ":") for n in elements)
                or parent.get("max") == "0" or element.get("max") == "0"
                or element.get("binding", {}).get("valueSet") != "http://hl7.org/fhir/ValueSet/ucum-vitals-common|4.0.1"
                or element.get("binding", {}).get("strength") != "required"):
            continue
        rule_ids = [i for i in snapshot["snapshotRules"] if report["rules"][i]["element"] == path
                    and report["rules"][i]["kind"] == "binding" and report["rules"][i]["value"] == element["binding"]]
        require(len(rule_ids) == 1, "unresolvedUCUMBindingRule")
        names = typed_choice_names(chain[1], "value", "Quantity")
        require("valueCodeableConcept" in names, "unresolvedUCUMChoice")
        checks.append({"identity": identity, "ruleID": rule_ids[0], "knownNames": names,
                       "applicableTypes": ["Quantity", "CodeableConcept"]})
    return checks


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
    # Standard comment is non-semantic. The exact HealthKit body additionally
    # carries only the documentation property attested in the signed source inventory.
    property_uris = {"comment": "http://hl7.org/fhir/concept-properties#comment"}
    if canonical == HEALTHKIT_DOCUMENTATION_SYSTEM:
        body = {key: value for key, value in system.items() if key != "date"}
        if base.resource_fingerprints(body)[0] == HEALTHKIT_DOCUMENTATION_FINGERPRINT:
            property_uris["documentation"] = (
                "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-concept-property#documentation"
            )
    for prop in system.get("property", []):
        require(prop.get("code") in property_uris and prop.get("uri") == property_uris[prop["code"]]
                and prop.get("type") == "string" and not prop.get("extension") and not prop.get("modifierExtension"), "codeSystemProperty")
    pending = list(system.get("concept", []))
    require(bool(pending), "incompleteCodeSystem")
    while pending:
        concept = pending.pop()
        metadata_only(concept, {F + "codesystem-concept-comments"})
        require(set(concept) <= {"code", "display", "definition", "designation", "concept", "property", "extension", "id"}, "codeSystemProperty")
        require(all(isinstance(item, dict) and not item.get("modifierExtension") and not item.get("extension")
                    for item in concept.get("designation", [])), "terminologyExtension")
        require(all(set(prop) == {"code", "valueString"} and prop["code"] in property_uris and isinstance(prop["valueString"], str)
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
            if rule["element"] in snapshot["prohibitedElements"]:
                profile["inapplicable"].append(rule_id)
                continue
            try:
                occurrence = {}
                if rule["element"].startswith(snapshot["type"] + ".identifier:") and rule["element"].endswith(".use"):
                    name, kind, repeating, identifier_slice = identifier_slice_occurrence(index, snapshot, elements, element)
                    occurrence["identifierSlice"] = identifier_slice
                elif (rule["element"] in PLAN_ACTION_CODE_BINDINGS
                      or (rule["element"] == PLAN_ACTION_CONDITION and report.get("guideRevision") == base.REVISION)):
                    name, kind, repeating, case = plan_action_code_occurrence(index, snapshot, elements, element, report["references"])
                    occurrence["planActionCode"] = case
                elif rule["element"] == "DocumentReference.relatesTo.code":
                    name, kind, repeating = document_relationship_occurrence(index, snapshot, elements, element)
                    occurrence["documentRelationship"] = True
                elif rule["element"] in NESTED_PRIMITIVE_BINDINGS:
                    name, kind, repeating, selector = nested_primitive_occurrence(index, snapshot, elements, element)
                    occurrence["nestedPrimitive"] = selector
                elif rule["element"] == "Observation.component.dataAbsentReason":
                    if elements.get("Observation.component", {}).get("slicing"):
                        occurrence["componentAbsencePartition"] = sliced_component_absence_occurrence(index, snapshot, elements, element)
                        name, kind, repeating = "dataAbsentReason", "concept", False
                    else:
                        name, kind, repeating = component_data_absent_occurrence(index, snapshot, elements, element)
                    occurrence["componentDataAbsentReason"] = True
                elif rule["element"] == "Observation.component:heartRateMotionContext.value[x]":
                    name, kind, repeating, selector = motion_context_occurrence(index, snapshot, elements, element)
                    occurrence["componentSlice"] = selector
                elif rule["element"] == "Observation.value[x]":
                    name, kind, repeating, choice = root_value_choice_occurrence(index, snapshot, elements, element)
                    occurrence["rootValueChoice"] = choice
                elif rule["element"] == snapshot["type"] + ".identifier.use":
                    name, kind, repeating = identifier_aggregate_occurrence(index, snapshot, elements, element)
                    occurrence["identifierAggregate"] = True
                elif rule["element"] in {"Observation.value[x].comparator", "Observation.value[x]:valueQuantity.comparator"}:
                    name, kind, repeating, choice = quantity_comparator_occurrence(index, snapshot, elements, element)
                    occurrence["quantityComparatorChoice"] = choice
                elif rule["element"] == "Observation.extension:provider.value[x]":
                    name, kind, repeating, provider = provider_extension_occurrence(index, snapshot, elements, element)
                    occurrence["providerExtension"] = provider
                elif snapshot["identity"][1] in SOURCE_TYPE_BINDINGS and rule["element"] == "Extension.value[x]":
                    name, kind, repeating, choice = source_type_extension_occurrence(index, snapshot, elements, element)
                    occurrence["sourceTypeExtensionChoice"] = choice
                else:
                    name, kind, repeating = direct_occurrence(index, snapshot, elements, element)
                binding = rule["value"]
                metadata_only(binding, {F + "elementdefinition-bindingName", F + "elementdefinition-isCommonBinding"})
                require(set(binding) <= {"strength", "description", "valueSet", "extension", "id"}
                        and isinstance(binding.get("valueSet"), str) and bool(binding["valueSet"]), "bindingExtensionOrMissingValueSet")
                url, separator, version = binding["valueSet"].partition("|")
                require(bool(url) and (not separator or bool(version) and "|" not in version), "bindingExtensionOrMissingValueSet")
                value_set = unique(index, key[0], binding["valueSet"], "ValueSet", one_version=not separator)
                candidates.append((profile, rule_id, name, kind, repeating, occurrence, value_set))
            except Unproved as error:
                profile["unmapped"].append({"ruleID": rule_id, "reason": str(error)})
    hydrate(index, archives, assets, [row[-1] for row in candidates])
    supplements = defaultdict(set)
    for key, resource in index.resources.items():
        if key[3] == "CodeSystem" and isinstance(resource.get("supplements"), str):
            supplements[resource["supplements"].split("|", 1)[0]].add(key[0])
    memberships = []
    for profile, rule_id, name, kind, repeating, occurrence, value_set in candidates:
        try:
            include = compose(index.resources[value_set])
            systems, implicit = system_candidates(index, profile["identity"][0], value_set, include, supplements)
            if kind == "code":
                # Primitive codes carry their system/version implicitly in the binding itself.
                implicit = True
            memberships.append((profile, rule_id, name, kind, repeating, occurrence, value_set, include, systems, implicit))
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
    memberships.sort(key=lambda row: (row[5].get("planActionCode") == "condition", "nestedPrimitive" in row[5], "planActionCode" in row[5], "documentRelationship" in row[5], "componentAbsencePartition" in row[5], "sourceTypeExtensionChoice" in row[5], "providerExtension" in row[5], "quantityComparatorChoice" in row[5],
                                      "identifierAggregate" in row[5], "rootValueChoice" in row[5], "componentSlice" in row[5],
                                      "componentDataAbsentReason" in row[5], bool(row[5])))
    for profile, rule_id, name, kind, repeating, occurrence, value_set, include, systems, implicit in memberships:
        try:
            token = (value_set, tuple(systems), implicit)
            if token not in memo:
                memo[token] = finite_membership(index, value_set, include, systems, implicit)
            table = intern(tables, table_ids, memo[token])
            descriptor = {"name": name, "kind": kind, "repeating": repeating, "ruleID": rule_id, "table": table}
            descriptor.update(occurrence)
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
            "selectedSourceTypeExtensions": selected_source_type_extensions(index, report, profiles, fields),
            "ucumComponentApplicability": ucum_component_applicability(index, report),
            "optionalAbsence": optional_binding_absence(index, report, profiles, fields),
            "counts": {"mappedApplications": mapped, "mappedRuleIDs": len({field["ruleID"] for field in fields}),
                       "unmappedApplications": unmapped, "prohibitedApplications": prohibited,
                       "requiredApplications": mapped + unmapped + prohibited,
                       "mappedProfiles": sum(bool(profile["fieldIndexes"]) for profile in profiles),
                       "tableCount": len(tables), "fieldCount": len(fields), "unmappedReasons": dict(sorted(reasons.items()))},
            "scope": "Required direct unsliced R4 code, Coding and CodeableConcept and literal Identifier.use slices and proved Observation.component.dataAbsentReason (unsliced or exact sliced partition) and selected motion-context value and unsliced singleton Observation value choices and proved aggregate Identifier.use, direct Quantity comparator and provider URL slice, selected source-type Extension profiles and exact unsliced DocumentReference.relatesTo.code and selected recursive PlanDefinition.action code paths; closed single-system exact whole or explicit concept sets; applicable visible complete versions must agree. Exact direct and nested optional absence and selected ordinary nested primitive bindings use the same finite membership inventory.",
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
    lines += ["    ]", ""]
    root_choices = {tuple(field["rootValueChoice"]) for field in coverage["fields"] if "rootValueChoice" in field}
    if root_choices:
        require(len(root_choices) == 1, "inconsistentRootValueChoice")
        [names] = root_choices
        lines.extend(['    static let requiredBindingRootValueChoice = InheritedInvariantEvaluator.Member(',
                      '        logical: "value", choice: true,',
                      f'        knownNames: {array(names)}, arms: [',
                      '            .init(name: "valueCodeableConcept", repeating: false, wireKind: .object, '
                      'representation: .object, typeCode: "CodeableConcept", shape: nil)',
                      '        ])', ""])
    comparator_choices = {tuple(field["quantityComparatorChoice"]) for field in coverage["fields"]
                          if "quantityComparatorChoice" in field}
    if comparator_choices:
        require(len(comparator_choices) == 1, "inconsistentQuantityComparatorChoice")
        [names] = comparator_choices
        lines.extend(['    static let requiredBindingQuantityChoice = InheritedInvariantEvaluator.Member(',
                      '        logical: "value", choice: true,',
                      f'        knownNames: {array(names)}, arms: [',
                      '            .init(name: "valueQuantity", repeating: false, wireKind: .object, '
                      'representation: .object, typeCode: "Quantity", shape: nil)',
                      '        ])', ""])
    source_choices = {tuple(field["sourceTypeExtensionChoice"]) for field in coverage["fields"]
                      if "sourceTypeExtensionChoice" in field}
    if source_choices:
        require(len(source_choices) == 1, "inconsistentSourceTypeExtensionChoice")
        [names] = source_choices
        lines.extend(['    static let requiredBindingSourceTypeChoice = InheritedInvariantEvaluator.Member(',
                      '        logical: "value", choice: true,',
                      f'        knownNames: {array(names)}, arms: [',
                      '            .init(name: "valueCode", repeating: false, wireKind: .string, '
                      'representation: .primitive, typeCode: "code", shape: nil)',
                      '        ])', ""])
    lines.append("    static let requiredBindingFields: [RequiredBindingEvaluator.Field] = [")
    for field in coverage["fields"]:
        lines.extend([f'        .init(name: {quote(field["name"])}, kind: .{field["kind"]}, repeating: {str(field["repeating"]).lower()},',
                      f'              table: {field["table"]}, ruleID: {field["ruleID"]},'])
        selector = field.get("identifierSlice")
        if selector:
            lines.append(f'              identifierSlice: .init(name: {quote(selector["name"])}, system: {quote(selector["system"])}, code: {quote(selector["code"])}),')
        if field.get("planActionCode"):
            lines.append(f'              planActionCode: .{field["planActionCode"]},')
        if field.get("documentRelationship"):
            lines.append("              documentRelationship: true,")
        if field.get("nestedPrimitive"):
            lines.append(f'              nestedPrimitive: .{field["nestedPrimitive"]},')
        if field.get("componentDataAbsentReason"):
            lines.append("              componentDataAbsentReason: true,")
        partition = field.get("componentAbsencePartition")
        if partition:
            lines.append(f'              componentAbsencePartition: .init(isOpen: {str(partition["open"]).lower()}, patterns: [')
            for pattern in partition["patterns"]:
                lines.append(f'                  .init(system: {quote(pattern["system"])}, code: {quote(pattern["code"])}, '
                             f'prohibited: {str(pattern["prohibited"]).lower()}),')
            lines.append("              ]),")
        selector = field.get("componentSlice")
        if selector:
            lines.extend([f'              componentSlice: .init(name: {quote(selector["name"])}, system: {quote(selector["system"])},',
                          f'                  code: {quote(selector["code"])}, valueChoice: .init(logical: "value", choice: true,',
                          f'                      knownNames: {array(selector["knownChoiceNames"])}, arms: [',
                          '                          .init(name: "valueCodeableConcept", repeating: false, wireKind: .object, '
                          'representation: .object, typeCode: "CodeableConcept", shape: nil)',
                          '                      ])),'])
        if field.get("rootValueChoice"):
            lines.append("              rootValueChoice: requiredBindingRootValueChoice,")
        if field.get("identifierAggregate"):
            lines.append("              identifierAggregate: true,")
        if field.get("quantityComparatorChoice"):
            lines.append("              quantityComparatorChoice: requiredBindingQuantityChoice,")
        provider = field.get("providerExtension")
        if provider:
            lines.extend([f'              providerExtension: .init(url: {quote(provider["url"])}, valueChoice: .init(',
                          '                  logical: "value", choice: true,',
                          f'                  knownNames: {array(provider["knownNames"])}, arms: [',
                          '                      .init(name: "valueCode", repeating: false, wireKind: .string, '
                          'representation: .primitive, typeCode: "code", shape: nil)',
                          '                  ])),'])
        if field.get("sourceTypeExtensionChoice"):
            lines.append("              sourceTypeExtensionChoice: requiredBindingSourceTypeChoice,")
        lines.append(f'              canonicalRule: {quote(base.canonical_json(inventory_rules[field["ruleID"]]))}),')
    profile_shapes, shape_ids, applications = [], {}, []
    for profile in coverage["profiles"]:
        if profile["resourceType"] == "Extension":
            # Standalone Extension profiles are reached only through proved host slices.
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
    lines += ["    ]", ""]
    lines.append("    static let requiredBindingOptionalAbsence: [[String]: Set<Int>] = [")
    for application in coverage.get("optionalAbsence", []):
        lines.append(f'        {array(application["identity"])}: {application["fieldIndexes"]},')
    lines += ["    ]", ""]
    plans, plan_indexes, hosts = [], {}, {}
    for selected in coverage["selectedSourceTypeExtensions"]["selected"]:
        plan = (tuple(selected["extensionIdentity"]), selected["url"], selected["fieldIndex"])
        if plan not in plan_indexes:
            plan_indexes[plan] = len(plans)
            plans.append(plan)
        key = tuple(selected["identity"])
        host = hosts.setdefault(key, {"resourceType": selected["resourceType"], "plans": []})
        host["plans"].append(plan_indexes[plan])
    lines.append("    static let requiredBindingSourceTypePlans: [RequiredBindingEvaluator.SourceTypeExtensionPlan] = [")
    for identity, url, field in plans:
        lines.append(f'        .init(identity: {array(identity)}, url: {quote(url)}, fieldIndex: {field}),')
    lines += ["    ]", "", "    static let requiredBindingSourceTypeHosts: [[String]: RequiredBindingEvaluator.SourceTypeHost] = ["]
    for identity, host in hosts.items():
        lines.append(f'        {array(identity)}: .init(resourceType: {quote(host["resourceType"])}, plans: {host["plans"]}),')
    lines += ["    ]", "", "    static let requiredBindingUCUMApplicability: [[String]: RequiredBindingEvaluator.UCUMComponentApplicability] = ["]
    for check in coverage["ucumComponentApplicability"]:
        lines.extend([f'        {array(check["identity"])}: .init(ruleID: {check["ruleID"]},',
                      f'            canonicalRule: {quote(base.canonical_json(inventory_rules[check["ruleID"]]))},',
                      '            choice: .init(logical: "value", choice: true,',
                      f'                knownNames: {array(check["knownNames"])}, arms: ['])
        for code in check["applicableTypes"]:
            lines.append(f'                    .init(name: "value{code}", repeating: false, wireKind: .object, '
                         f'representation: .object, typeCode: "{code}", shape: nil),')
        lines.append("                ])),")
    lines += ["    ]", "}", ""]
    return "\n".join(lines)

#!/usr/bin/env python3
# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Compile exact mobile heart-rate invariant plans from the pinned snapshot and inventory."""

import argparse
import base64
import gzip
import hashlib
import json
import re
from pathlib import Path
import subprocess
import tarfile
import textwrap

from generate_grove_fhir_profile_validation import (
    ENTRY_KEY_POLICY_COVERAGE_SHA256, RESOURCE_COPY_COVERAGE_SHA256, RESOURCE_COPY_REVISION, REVISION, canonical_json,
)
from generate_grove_fhir_observation_presence import render_presence

CORE = "hl7.fhir.r4.core#4.0.1"
MOBILE = "org.grovealliance.fhir.mobile#0.10.0"
SOURCE = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-observation"
PROFILE = [MOBILE, "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate", "0.10.0"]
# These projections support precisely these expressions. New semantics require another proof.
EXPRESSIONS = {
    "grove-mobile-code-system-1": (
        "code", "code.coding.exists() and code.coding.all(system = 'http://loinc.org' or "
        "system = 'urn:iso:std:iso:11073:10101' or (system.startsWith('https://grovealliance.org/fhir/') "
        "and system.contains('/CodeSystem/')))",
    ),
    "grove-mobile-body-site-1": (
        "bodySite", "bodySite.all(coding.exists() and coding.all(system = 'http://snomed.info/sct'))",
    ),
    "grove-mobile-method-1": (
        "method", "method.all(coding.exists() and coding.all(system = 'http://snomed.info/sct' or "
        "(system.startsWith('https://grovealliance.org/fhir/') and system.contains('/CodeSystem/'))))",
    ),
}
OBS7 = "value.empty() or component.code.where(coding.intersect(%resource.code.coding).exists()).empty()"
# Format-2 digests independently retained from the signed expression-plan inventory.
PLAN_DIGESTS = {
    "code": "ebc1a24834f16dc1798d57089efb53593fab95f0fdb15160c00d2d78c791a278",
    "bodySite": "dead1d9cd82b29d29c4318f59a62216b2b31848ab2999fc22426be2b6befe80c",
    "method": "77e4787e835e67d9ffdb3968d23d90866bdbd10a7cdd0a1c8cad5e40e17b3c9c",
    "component": "70bb8358c46314097d4f34c3a93f4b2a40892185c1dc6cca40bd0b5204b1d027",
}
PACKAGE_DIGESTS = {
    CORE: "ebd7731df7d36b5b7d39d5fb6c9d77b44bb7fe5742f1a2e87f164738c3289d44",
    MOBILE: "b2a87680d3d13823a7d7f8a481a92f7647a05e597595e35000a75a636ca75eba",
}


RESOURCE_COPY_MOBILE_SHA256 = "ddbde960730a1a4e8060a30e52c95dfbc42adba32f8f35b7e99f4d58edc2aa98"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def package(path, key, inventory):
    expected = (RESOURCE_COPY_MOBILE_SHA256
                if key == MOBILE and inventory["guideRevision"] == RESOURCE_COPY_REVISION else PACKAGE_DIGESTS[key])
    require(digest(path.read_bytes()) == expected == inventory["packages"][key]["sha256"],
            "package identity changed")
    return tarfile.open(path)


def definition(archive, name, url, version, resource_type):
    with archive.extractfile(f"package/StructureDefinition-{name}.json") as data:
        resource = json.load(data)
    require((resource["url"], resource["version"], resource["type"]) == (url, version, resource_type), "definition identity changed")
    return resource["snapshot"]["element"]


def element(elements, path):
    found = [e for e in elements if e["id"] == path and e["path"] == path]
    require(len(found) == 1 and not found[0].get("contentReference"), f"unproved element {path}")
    return found[0]


def wire(elements, path, type_code, maximum):
    e = element(elements, path)
    require([t["code"] for t in e["type"]] == [type_code] and e["max"] == maximum,
            f"wire shape changed: {path}")


def constraint(elements, key):
    found = [c for c in element(elements, "Observation")["constraint"] if c["key"] == key]
    require(len(found) == 1, f"missing or ambiguous invariant {key}")
    return found[0]


def obs7_members(inventory, profile, observation, source, selected):
    # Prove the physical paths before binding the inventory's reusable occurrence readers.
    for elements in (observation, source, selected):
        wire(elements, "Observation.component", "BackboneElement", "*")
        wire(elements, "Observation.component.code", "CodeableConcept", "1")
        wire(elements, "Observation.code", "CodeableConcept", "1")
    base_value = element(observation, "Observation.value[x]")
    require(base_value["max"] == "1", "obs-7 base choice changed")
    known = []
    for type_ in base_value["type"]:
        name = type_["code"]
        name = "value" + name[0].upper() + name[1:]
        known.extend((name, "_" + name))
    wire(selected, "Observation.value[x]", "Quantity", "1")
    inherited = inventory["inheritedInvariantCoverage"]
    members = inherited["members"]
    fields = [inherited["fields"][index] for index in profile["fieldIndexes"]]

    def descriptor(path):
        matches = {
            f["target"] for f in fields
            if [members[i]["logical"] for i in f["parents"] + [f["target"]]] == path
            and set(f) == {"parents", "target", "checks"}
        }
        require(len(matches) == 1, f"unproved obs-7 field path {path}")
        return matches.pop()

    def check(index, logical, name, type_code, repeating, known_names):
        m = members[index]
        require(m["logical"] == logical and m["repeating"] == repeating
                and m["choice"] == (logical != name) and m["knownNames"] == known_names
                and len(m["arms"]) == 1, f"unproved obs-7 member {logical}")
        arm = m["arms"][0]
        require(arm["name"] == name and arm["typeCode"] == type_code
                and arm["representation"] == arm["wireKind"] == "object",
                f"unproved obs-7 arm {logical}")

    value = descriptor(["value"])
    component = descriptor(["component"])
    code = descriptor(["code"])
    require(code == descriptor(["component", "code"]), "obs-7 component code path changed")
    check(value, "value", "valueQuantity", "Quantity", False, known)
    check(component, "component", "component", "BackboneElement", True, ["component", "_component"])
    check(code, "code", "code", "CodeableConcept", False, ["code", "_code"])
    shape = inherited["shapes"][members[code]["arms"][0]["shape"]]
    candidates = [index for index in shape["children"] if members[index]["logical"] == "coding"]
    require(len(candidates) == 1, "unproved obs-7 coding path")
    coding = candidates[0]
    check(coding, "coding", "coding", "Coding", True, ["coding", "_coding"])
    return value, component, code, coding


def inventory_rules(inventory, core, mobile):
    require(inventory["guideRevision"] == REVISION and inventory["nativeAdmissionQualified"] is False,
            "guide identity or qualification changed")
    require(PROFILE in inventory["guideProfiles"], "profile is unavailable")
    snapshots = [s for s in inventory["snapshots"] if s["identity"] == PROFILE]
    inherited = [p for p in inventory["inheritedInvariantCoverage"]["profiles"] if p["identity"] == PROFILE]
    require(len(snapshots) == len(inherited) == 1, "profile inventory changed")
    r4 = "http://hl7.org/fhir/StructureDefinition/"
    observation = definition(core, "Observation", r4 + "Observation", "4.0.1", "Observation")
    concept = definition(core, "CodeableConcept", r4 + "CodeableConcept", "4.0.1", "CodeableConcept")
    coding = definition(core, "Coding", r4 + "Coding", "4.0.1", "Coding")
    source = definition(mobile, "grove-mobile-observation", SOURCE, "0.10.0", "Observation")
    selected = definition(mobile, "grove-mobile-heart-rate", PROFILE[1], "0.10.0", "Observation")
    wire(concept, "CodeableConcept.coding", "Coding", "*")
    wire(coding, "Coding.system", "uri", "1")
    result = []
    for key, (field, expression) in EXPRESSIONS.items():
        for elements in (observation, source, selected):
            wire(elements, "Observation." + field, "CodeableConcept", "1")
        rule = constraint(source, key)
        require(rule == constraint(selected, key) and rule["expression"] == expression and rule["source"] == SOURCE,
                "invariant differs from the proved expression")
        row = {"element": "Observation", "path": "Observation", "kind": "constraint",
               "executionStatus": "unresolved", "value": rule}
        matches = [i for i in snapshots[0]["snapshotRules"] if inventory["rules"][i] == row]
        require(len(matches) == 1 and matches[0] in inherited[0]["unmappedRuleIDs"], "inventory rule is absent or already mapped")
        result.append((field, expression, matches[0], row))
    # The R4 root rule is inherited unchanged in both guide snapshots.
    rule = constraint(selected, "obs-7")
    base_rule = constraint(observation, "obs-7")
    require(rule == constraint(source, "obs-7") == (base_rule | {"source": r4 + "Observation"})
            and rule["expression"] == OBS7, "obs-7 expression or source changed")
    wire(coding, "Coding.code", "code", "1")
    wire(coding, "Coding.display", "string", "1")
    row = {"element": "Observation", "path": "Observation", "kind": "constraint",
           "executionStatus": "unresolved", "value": rule}
    matches = [i for i in snapshots[0]["snapshotRules"] if inventory["rules"][i] == row]
    require(len(matches) == 1 and matches[0] in inherited[0]["unmappedRuleIDs"],
            "obs-7 inventory rule is absent or already mapped")
    result.append(("component", OBS7, matches[0], row))
    return result, obs7_members(inventory, inherited[0], observation, source, selected)


def render(coverage, core_path, mobile_path, compiler):
    inventory = json.loads(coverage)
    with package(core_path, CORE, inventory) as core, package(mobile_path, MOBILE, inventory) as mobile:
        rules, (value, component, code, coding) = inventory_rules(inventory, core, mobile)
    quote = canonical_json
    header = """//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//
"""
    lines = [
        *header.splitlines(), "",
        "// Generated by Scripts/generate-grove-fhir-static-invariants.py. Do not edit by hand.",
        "// swiftlint:disable all", "",
        "enum GeneratedStaticMobileObservationInvariants {",
        f"    static let coverageSHA256 = {quote(digest(coverage))}",
        f"    static let profile = {quote(PROFILE)}",
        f"    static let canonicalProfile = {quote(quote(PROFILE))}",
        f"    static let obs7ValueMember = {value}",
        f"    static let obs7ComponentMember = {component}",
        f"    static let obs7CodeMember = {code}",
        f"    static let obs7CodingMember = {coding}",
        "    struct Rule: Sendable {", "        let field: String", "        let id: Int", "        let canonicalRule: String",
        "        let expressionSHA256: String", "        let planSHA256: String", "        let planBase64: String", "    }", "",
        "    static let rules: [Rule] = [",
    ]
    for field, expression, identifier, row in rules:
        source = expression.encode()
        command = [str(compiler.resolve())]
        if field == "component":
            command.append("--allow-resource")
        plan = subprocess.run(command, input=source, stdout=subprocess.PIPE, check=True, timeout=20).stdout
        require(0 < len(plan) <= 524_288 and json.loads(plan)["version"] == 2
                and digest(plan) == PLAN_DIGESTS[field], "compiled plan identity changed")
        encoded = base64.b64encode(plan).decode()
        lines += ["        .init(", f"            field: {quote(field)}, id: {identifier},", f"            canonicalRule: {quote(quote(row))},",
                  f"            expressionSHA256: {quote(digest(source))},", f"            planSHA256: {quote(digest(plan))},",
                  '            planBase64: """', *["            " + line for line in textwrap.wrap(encoded, 100)], '            """', "        ),"]
    return "\n".join(lines + ["    ]", "}", ""]) + "\n" + render_presence(inventory, core_path, mobile_path, compiler)


def verify_static_pins(text, coverage_sha):
    """Check pinned sidecar payloads even when a compiler is unavailable."""
    from generate_grove_fhir_audiogram_values import PIN, STUDY_CONDITION_PIN
    from generate_grove_fhir_observation_presence import RULES
    from generate_grove_fhir_domain_containment import EXPRESSIONS as DOMAIN_EXPRESSIONS
    from generate_grove_fhir_audiogram_plan import PROFILE as AUDIOGRAM_PROFILE, KEY as AUDIOGRAM_KEY, RULE as AUDIOGRAM_RULE, PLAN as AUDIOGRAM_PLAN
    expected = list(PLAN_DIGESTS.values()) + list(dict.fromkeys(row[-1] for row in RULES)) + [
        row[-1] for row in DOMAIN_EXPRESSIONS
    ]
    pins = re.findall(r'static let coverageSHA256 = "([a-f0-9]{64})"', text)
    require(pins == [coverage_sha, coverage_sha, coverage_sha], "static inventory pin changed")
    plans = re.findall(r'(?:planSHA256|sha256): "([a-f0-9]{64})",\s*(?:planBase64|base64): """\s*([A-Za-z0-9+/=\s]+?)\s*"""', text)
    require([pin for pin, _ in plans] == expected and len(expected) == 11, "static plan roster changed")
    require(all(digest(base64.b64decode("".join(payload.split()), validate=True)) == pin
                for pin, payload in plans), "static plan payload changed")
    marker = "enum GeneratedAudiogramInvariant {"
    require(text.count(marker) == 1, "audiogram plan roster changed")
    tail = text.split(marker, 1)[1]
    marker = "\nenum GeneratedAudiogramValues {"
    require(tail.count(marker) == 1, "audiogram value declaration missing or repeated")
    tail, values = tail.split(marker)
    # The exact projection binds both compiled plans and all effective slice identities to this guide.
    value_digests = {
        PIN: "a570a999a8c522d12e823bc26755add210d9c7f862c786dfc9afb378c738b258",
        STUDY_CONDITION_PIN: "d652f76b1ef034cba6b311fd4d6f7ac3c8e1e4c3db81fa9bc8c2a54d393576b9",
        ENTRY_KEY_POLICY_COVERAGE_SHA256: "636087dffd162ea0fe71ea9c05ed9b77ccab0d04ca4dafe3fe5e059ba6ad741f",
        RESOURCE_COPY_COVERAGE_SHA256: "2c5687a2170b16aa81e3d494f3f15c3f5d658b42ce5e9abe18b216113068241f",
    }
    require(digest((marker + values).encode()) == value_digests.get(coverage_sha), "audiogram value projection changed")
    audiogram = re.fullmatch(
        r'\s*static let coverageSHA256 = "([a-f0-9]{64})"\s*'
        r'static let profile = (\[[^\n]+\])\s*static let key = "([^"]+)"\s*'
        r'static let rule = ([0-9]+)\s*static let planSHA256 = "([a-f0-9]{64})"\s*'
        r'static let planBase64 = """\s*([A-Za-z0-9+/=\s]+?)\s*"""\s*}\s*', tail
    )
    require(audiogram is not None, "audiogram plan declaration changed")
    pin, profile, key, rule, plan, payload = audiogram.groups()
    require(pin == coverage_sha and json.loads(profile) == AUDIOGRAM_PROFILE and key == AUDIOGRAM_KEY
            and int(rule) == AUDIOGRAM_RULE and plan == AUDIOGRAM_PLAN, "audiogram plan identity changed")
    require(digest(base64.b64decode("".join(payload.split()), validate=True)) == plan, "audiogram plan payload changed")


def render_all(coverage, core_path, mobile_path, compiler):
    from generate_grove_fhir_domain_containment import render_domain_containment
    from generate_grove_fhir_audiogram_plan import audiogram_swift
    return render(coverage, core_path, mobile_path, compiler) + "\n" + render_domain_containment(
        coverage, core_path, core_path.parent, compiler, REVISION
    ) + audiogram_swift(json.loads(coverage), compiler)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("coverage", "core-package", "mobile-package", "compiler", "output"):
        parser.add_argument("--" + name, required=True, type=Path)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    coverage = args.coverage.read_bytes()
    if args.coverage.suffix == ".gz":
        coverage = gzip.decompress(coverage)
    generated = render_all(coverage, args.core_package, args.mobile_package, args.compiler)
    verify_static_pins(generated, digest(coverage))
    if args.check:
        require(args.output.read_text() == generated, "generated invariant plans changed")
    else:
        args.output.write_text(generated)


if __name__ == "__main__":
    main()

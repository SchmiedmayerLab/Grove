# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

"""Generate the exact ordinary conversion Provenance facts from the pinned guide closure."""

import argparse
import json
import os
from pathlib import Path

import generate_grove_fhir_profile_validation as base

ROOT = "https://grovealliance.org/fhir/"
R4 = "http://hl7.org/fhir/StructureDefinition/"
ENTITY_ROLES = "http://hl7.org/fhir/ValueSet/provenance-entity-role|4.0.1"
AGENT_TYPES = "http://hl7.org/fhir/ValueSet/provenance-agent-type|4.0.1"
AGENT_SYSTEM = "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
TERMINOLOGY = {
    ENTITY_ROLES.split("|")[0], AGENT_TYPES.split("|")[0], "http://hl7.org/fhir/provenance-entity-role",
    "http://terminology.hl7.org/CodeSystem/iso-21089-lifecycle",
    "http://terminology.hl7.org/CodeSystem/provenance-participant-type",
    ROOT + "mobile/CodeSystem/grove-identifier-role",
}


def canonical(guide, profile):
    return ROOT + guide + "/StructureDefinition/" + profile


MOBILE = canonical("mobile", "grove-mobile-conversion-provenance")
HEALTHKIT = canonical("healthkit", "healthkit-conversion-provenance")
PROVIDERS = canonical("providers", "providers-conversion-provenance")
SENSOR = canonical("sensor", "grove-sensor-conversion-provenance")
RECORD_VERSION = canonical("mobile", "grove-record-version")
APPLICATION = canonical("mobile", "grove-application-device")
HK_APPLICATION = canonical("healthkit", "healthkit-application-device")
WITHINGS_OBSERVATION = canonical("withings", "withings-observation")


def require(condition, context):
    if not condition:
        raise ValueError(f"unsupported conversion Provenance facts: {context}")


def check_card(rows, name, minimum, maximum):
    require(base.card(rows[name]) == [minimum, maximum], name)


def targets(element):
    [reference] = element["type"]
    require(reference["code"] == "Reference", element["id"])
    return reference["targetProfile"]


def exact_coding(index, source, element):
    return preferred_coding(index, source, base.coding(element))


def preferred_coding(index, source, coding):
    keys = index.available(source, coding["system"], "CodeSystem")
    require(keys and not index.conflicts(keys), coding)
    displays = set()
    for key in keys:
        system = index.resources[key]
        require(system.get("content") == "complete" and system.get("caseSensitive") is True, key)
        pending = list(system["concept"])
        found = []
        while pending:
            concept = pending.pop()
            if concept["code"] == coding["code"]:
                found.append(concept["display"])
            pending.extend(concept.get("concept", []))
        require(len(found) == 1, coding)
        displays.update(found)
    require(len(displays) == 1, coding)
    return dict(coding, display=displays.pop())


def facts(index, roots):
    def profile(url):
        key, resource = base.guide_profile(index, roots, url)
        return key[0], resource

    def inherits(source, url, ancestor):
        visited = set()
        while url not in visited:
            if url == ancestor:
                return True
            visited.add(url)
            url = index.resources[index.one(source, url)].get("baseDefinition")
            if url is None:
                return False
        return False

    profiles = {}
    common = None
    for url, parent, ordinary in [
        (MOBILE, R4 + "Provenance", R4 + "Observation"),
        (HEALTHKIT, MOBILE, canonical("healthkit", "healthkit-observation")),
        (PROVIDERS, SENSOR, WITHINGS_OBSERVATION),
    ]:
        source, resource = profile(url)
        require(resource["baseDefinition"] == parent and inherits(source, url, R4 + "Provenance"), url)
        rows = base.rows(resource)
        for field, minimum, maximum in [
            ("extension:recordVersion", 1, 1), ("target", 1, None), ("occurred[x]", 1, 1),
            ("recorded", 1, 1), ("activity", 1, 1), ("agent", 1, None),
            ("agent:assembler", 1, 1), ("agent:assembler.type", 1, 1),
            ("agent:assembler.who", 1, 1), ("entity", 1, 1), ("entity.role", 1, 1),
            ("entity.what", 1, 1), ("entity.what.reference", 0, 0),
            ("entity.what.identifier", 1, 1), ("entity.what.identifier.type", 1, 1),
            ("entity.what.identifier.system", 1, 1), ("entity.what.identifier.value", 1, 1),
        ]:
            check_card(rows, "Provenance." + field, minimum, maximum)
        require({t["code"] for t in rows["Provenance.occurred[x]"]["type"]} == {"dateTime", "Period"}, "occurred")
        require([t["code"] for t in rows["Provenance.recorded"]["type"]] == ["instant"], "recorded")
        period = base.rows(index.resources[index.one(source, R4 + "Period|4.0.1")])
        for endpoint in ("Period.start", "Period.end"):
            check_card(period, endpoint, 0, 1)
            require([t["code"] for t in period[endpoint]["type"]] == ["dateTime"], endpoint)
        require(any(c["key"] == "per-1" and c["severity"] == "error" and
                    c["expression"] == "start.hasValue().not() or end.hasValue().not() or (start <= end)"
                    for c in period["Period"]["constraint"]), "per-1")
        require(rows["Provenance.extension:recordVersion"]["type"] == [{"code": "Extension", "profile": [RECORD_VERSION]}], url)
        require(targets(rows["Provenance.agent:assembler.who"]) == [APPLICATION], "assembler")
        binding = rows["Provenance.entity.role"]["binding"]
        require(binding["strength"] == "required" and binding["valueSet"] == ENTITY_ROLES, binding)
        roles = base.complete_binding_codes(index, source, ENTITY_ROLES)
        role = rows["Provenance.entity.role"]["patternCode"]
        require(role == "source" and role in roles, role)
        target_profiles = targets(rows["Provenance.target"])
        ordinary_source = profile(ordinary)[0] if ordinary != R4 + "Observation" else source
        require(any(inherits(ordinary_source, ordinary, allowed) for allowed in target_profiles), (ordinary, target_profiles))
        # The entity agent is a base Provenance.agent content reference, not the top-level assembler slice.
        entity_agent = rows["Provenance.entity.agent"]
        require(entity_agent.get("contentReference") == R4 + "Provenance#Provenance.agent", "source agent content reference")
        check_card(rows, "Provenance.entity.agent", 0, None)
        base_provenance = base.rows(index.resources[index.one(source, R4 + "Provenance|4.0.1")])
        require(base_provenance["Provenance.entity.agent"]["contentReference"] == "#Provenance.agent", "base source agent")
        check_card(base_provenance, "Provenance.agent.who", 1, 1)
        require(R4 + "Device" in targets(base_provenance["Provenance.agent.who"]), "source agent Device target")
        binding = rows["Provenance.agent.type"]["binding"]
        require(binding["strength"] == "extensible" and binding["valueSet"] == AGENT_TYPES, "source agent binding")
        [agent_types_key] = index.resolve(source, AGENT_TYPES, "ValueSet")
        require(index.resources[agent_types_key]["compose"] == {"include": [{"system": AGENT_SYSTEM}]}, "source agent system")
        require("author" in base.complete_binding_codes(index, source, AGENT_TYPES), "author source agent")
        author = preferred_coding(index, source, {"system": AGENT_SYSTEM, "code": "author"})
        facts_here = dict(activity=exact_coding(index, source, rows["Provenance.activity"]),
                          author=author,
                          assembler=exact_coding(index, source, rows["Provenance.agent:assembler.type"]),
                          sourceRecord=exact_coding(index, source, rows["Provenance.entity.what.identifier.type"]),
                          entityRole=role, entityRoleCodes=roles)
        require(common is None or common == facts_here, url)
        common = facts_here
        profiles[url] = ordinary
    source, extension = profile(RECORD_VERSION)
    rows = base.rows(extension)
    for name, minimum, maximum in [("extension", 0, 0), ("url", 1, 1), ("value[x]", 1, 1),
                                   ("value[x].type", 1, 1), ("value[x].system", 1, 1), ("value[x].value", 1, 1)]:
        check_card(rows, "Extension." + name, minimum, maximum)
    require(rows["Extension.url"]["fixedUri"] == RECORD_VERSION, "recordVersion url")
    require([t["code"] for t in rows["Extension.value[x]"]["type"]] == ["Identifier"], "recordVersion value")
    common["recordVersion"] = exact_coding(index, source, rows["Extension.value[x].type"])
    require(inherits(profile(HK_APPLICATION)[0], HK_APPLICATION, APPLICATION), HK_APPLICATION)
    return common, profiles


def swift(common, profiles):
    def q(value):
        return json.dumps(value, ensure_ascii=False)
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
        "// Generated by Scripts/generate_grove_fhir_provenance_validation.py. Do not edit by hand.",
        "// swiftlint:disable all", "", "enum GeneratedProvenanceValidation {",
        "    struct Coding: Sendable {", "        let system: String", "        let code: String",
        "        let display: String", "    }",
        f"    static let guideRevision = {q(base.REVISION)}",
        f"    static let recordVersionURL = {q(RECORD_VERSION)}",
        f"    static let entityRole = {q(common['entityRole'])}",
        f"    static let entityRoleCodes = [{', '.join(map(q, common['entityRoleCodes']))}]",
    ]
    for name in ("activity", "assembler", "author", "sourceRecord", "recordVersion"):
        value = common[name]
        lines += [f"    static let {name} = Coding(system: {q(value['system'])}, code: {q(value['code'])}, display: {q(value['display'])})"]
    lines += ["    static let observationTargets = ["] + [
        f"        {q(url)}: {q(target)}," for url, target in sorted(profiles.items())
    ] + ["    ]",
         "    static let assemblerClaims = [" + ", ".join(map(q, [APPLICATION, HK_APPLICATION])) + "]", "}", ""]
    return "\n".join(lines)


def generate_from_packages(packages, archives, roots, closure, assets):
    index = base.load_resources(packages, archives, closure, assets, additional_terminology=TERMINOLOGY)
    return swift(*facts(index, roots))


def generate(evidence, assets):
    packages, archives, roots, closure, _ = base.load_packages(evidence, assets)
    return generate_from_packages(packages, archives, roots, closure, assets)


def generate_source(evidence, assets):
    _, packages, archives, roots, closure, _ = base.verify_public_source(evidence, assets)
    return generate_from_packages(packages, archives, roots, closure, assets)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--evidence", type=Path, default=os.environ.get("GROVE_PROFILE_GUIDE_EVIDENCE"))
    parser.add_argument("--source-evidence", type=Path, default=os.environ.get("GROVE_PROFILE_SOURCE_EVIDENCE"))
    parser.add_argument("--assets", type=Path, default=os.environ.get("GROVE_PROFILE_VALIDATOR_ASSETS"))
    args = parser.parse_args()
    destination = Path(__file__).resolve().parents[1] / "Sources/GroveFHIRContract/GeneratedProvenanceValidation.swift"
    if not args.assets or bool(args.evidence) == bool(args.source_evidence):
        parser.error("provide assets and exactly one legacy or public source evidence input")
    if args.source_evidence:
        output = generate_source(args.source_evidence, args.assets)
    else:
        output = generate(args.evidence, args.assets)
    if args.check:
        if destination.read_text() != output:
            raise SystemExit("generated Provenance facts differ")
    else:
        destination.write_text(output)


if __name__ == "__main__":
    main()

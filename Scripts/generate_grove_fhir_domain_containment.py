# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Source-verified DomainResource containment invariants and shared static plans."""

import base64
from contextlib import ExitStack
import hashlib
import json
import subprocess
import tarfile
import textwrap

from generate_grove_fhir_profile_validation import canonical_json

R4 = "http://hl7.org/fhir/StructureDefinition/"
CORE = "hl7.fhir.r4.core#4.0.1"
SOURCE = R4 + "DomainResource"
EXPRESSIONS = (
    ("dom-2", "contained.contained.empty()", "46b4649d6face002d2a0980544b0d9273f29c59ee579c831fb55c2228753876c"),
    ("dom-4", "contained.meta.versionId.empty() and contained.meta.lastUpdated.empty()",
     "7ee8a812f040edcddf8fe0a9c1e6cf6e896152b6269f6febf40bc033dc9119ba"),
    ("dom-5", "contained.meta.security.empty()", "1a07791423dd77948735ae8b6995736c93ca398bf7a0d88657867f3d18d72e8a"),
)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def definition(archive, url, version):
    name = "package/StructureDefinition-" + url.rsplit("/", 1)[-1] + ".json"
    with archive.extractfile(name) as member:
        data = member.read()
    resource = json.loads(data)
    require((resource["url"], resource["version"]) == (url, version), f"definition changed: {url}")
    return resource, name, digest(data)


def element(resource, path):
    matches = [e for e in resource["snapshot"]["element"] if e["id"] == e["path"] == path]
    require(len(matches) == 1 and not matches[0].get("contentReference"), f"unproved element: {path}")
    return matches[0]


def wire(resource, path, type_code, base_maximum):
    e = element(resource, path)
    require([t["code"] for t in e["type"]] == [type_code] and e["base"]["max"] == base_maximum,
            f"unproved wire representation: {path}")
    return e


def constraint(resource, key, expression, inherited):
    root = element(resource, resource["type"])
    matches = [r for r in root["constraint"] if r["key"] == key]
    require(len(matches) == 1 and matches[0]["expression"] == expression
            and matches[0]["severity"] == "error", f"unproved rule: {key}")
    result = dict(matches[0])
    if inherited:
        require(result.get("source") == SOURCE, f"unproved source: {key}")
    else:
        require(result.get("source", SOURCE) == SOURCE, f"unproved source: {key}")
        result["source"] = SOURCE
    return result


def resource_kinds(core):
    kinds = {}
    for member in core:
        if not member.isfile() or not member.name.startswith("package/StructureDefinition-") or not member.name.endswith(".json"):
            continue
        resource = json.load(core.extractfile(member))
        type_ = resource.get("type")
        if (resource.get("kind") != "resource" or resource.get("derivation") != "specialization"
                or resource.get("abstract") is not False or resource.get("url") != R4 + (type_ or "")):
            continue
        parent = resource.get("baseDefinition")
        require(resource["version"] == "4.0.1" and parent in (R4 + "Resource", SOURCE)
                and type_.isascii() and type_ not in kinds, "unproved concrete R4 resource kind")
        wire(resource, type_ + ".meta", "Meta", "1")
        domain = parent == SOURCE
        if domain:
            wire(resource, type_ + ".contained", "Resource", "*")
        kinds[type_] = domain
    require(kinds and not kinds["Bundle"] and kinds["Patient"], "unproved Resource/DomainResource closure")
    return kinds


def inventory_applications(inventory, core_path, packages_directory, expected_revision):
    require(inventory["guideRevision"] == expected_revision
            and inventory["nativeAdmissionQualified"] is False, "unproved coverage source")
    inherited = inventory["inheritedInvariantCoverage"]["profiles"]
    structural = {tuple(p["identity"]) for p in inventory["structuralRuleCoverage"]["profiles"]}
    snapshots = {tuple(s["identity"]): s for s in inventory["snapshots"]}
    with ExitStack() as stack:
        archives = {}

        def package(key):
            if key not in archives:
                path = core_path if key == CORE else packages_directory / (key.replace("#", "-") + ".tgz")
                record = inventory["packages"][key]
                require(record["inClosure"] and digest(path.read_bytes()) == record["sha256"], f"package changed: {key}")
                archives[key] = stack.enter_context(tarfile.open(path))
            return archives[key]

        core = package(CORE)
        domain, _, _ = definition(core, SOURCE, "4.0.1")
        meta, _, _ = definition(core, R4 + "Meta", "4.0.1")
        wire(domain, "DomainResource.contained", "Resource", "*")
        wire(domain, "DomainResource.meta", "Meta", "1")
        wire(meta, "Meta.versionId", "id", "1")
        wire(meta, "Meta.lastUpdated", "instant", "1")
        wire(meta, "Meta.security", "Coding", "*")
        source_rules = [constraint(domain, key, expression, False) for key, expression, _ in EXPRESSIONS]
        kinds = resource_kinds(core)
        groups = {}
        applications = []
        for profile in inherited:
            identity = profile["identity"]
            snapshot = snapshots[tuple(identity)]
            target = snapshot["type"]
            if not kinds.get(target, False):
                roots = [inventory["rules"][i] for i in snapshot["snapshotRules"]]
                require(not any(row["kind"] == "constraint" and row["path"] == row["element"]
                                and "." not in row["path"] and row["value"].get("key") in {k for k, _, _ in EXPRESSIONS}
                                and row["value"].get("source") == SOURCE for row in roots),
                        f"unproved DomainResource classification: {identity}")
                continue
            require(tuple(identity) in structural and all(x.isascii() for x in identity), "unproved selected profile")
            selected, member, member_digest = definition(package(identity[0]), identity[1], identity[2])
            require(selected["type"] == target and selected["kind"] == "resource" and selected["abstract"] is False,
                    "unproved concrete DomainResource")
            contained = wire(selected, target + ".contained", "Resource", "*")
            require(contained["base"]["path"] == "DomainResource.contained", "unproved contained root path")
            ids = []
            canonical_rows = []
            for source_rule, (key, expression, _) in zip(source_rules, EXPRESSIONS):
                selected_rule = constraint(selected, key, expression, True)
                require(selected_rule == source_rule, f"constraint differs: {identity} {key}")
                row = {"element": target, "path": target, "kind": "constraint",
                       "executionStatus": "unresolved", "value": selected_rule}
                matches = [i for i in snapshot["snapshotRules"] if inventory["rules"][i] == row]
                require(len(matches) == 1 and matches[0] in profile["unmappedRuleIDs"],
                        f"constraint missing or already mapped: {identity} {key}")
                ids.append(matches[0])
                canonical_rows.append(row)
            group = (tuple(ids), tuple(canonical_json(row) for row in canonical_rows))
            require(groups.setdefault(target, group) == group, f"conflicting resource rule identities: {target}")
            applications.append({"identity": identity, "resourceType": target, "ruleIDs": ids,
                                 "containedMaximum": contained["max"], "sourceMember": member,
                                 "sourceMemberSHA256": member_digest})
        require(applications, "no applicable profiles")
        return kinds, groups, applications


def render_domain_containment(coverage, core_path, packages_directory, compiler, expected_revision):
    """Render only when the owner has selected the definitive generated source coverage."""
    inventory = json.loads(coverage)
    kinds, groups, applications = inventory_applications(inventory, core_path, packages_directory, expected_revision)
    quote = canonical_json
    code = [
        "enum GeneratedStaticDomainContainmentInvariants {",
        f"    static let coverageSHA256 = {quote(digest(coverage))}",
        "    struct Rule: Sendable {", "        let id: Int", "        let canonicalRule: String",
        "        let plan: Int", "        let context: StaticDomainContainmentProjection.Context", "    }",
        "    struct Plan: Sendable {", "        let sha256: String", "        let base64: String", "    }",
        "    static let plans: [Plan] = [",
    ]
    for _, expression, expected in EXPRESSIONS:
        plan = subprocess.run([str(compiler.resolve())], input=expression.encode(), stdout=subprocess.PIPE,
                              check=True, timeout=20).stdout
        require(0 < len(plan) <= 524_288 and json.loads(plan)["version"] == 2
                and digest(plan) == expected, "compiled containment plan changed")
        code += [f"        .init(sha256: {quote(expected)}, base64: \"\"\"",
                 *["            " + line for line in textwrap.wrap(base64.b64encode(plan).decode(), 100)], '            """),']
    code += ["    ]", "    static let rulesByResourceType: [String: [Rule]] = ["]
    for resource, (ids, rows) in sorted(groups.items()):
        code.append(f"        {quote(resource)}: [")
        contexts = ("nested", "version", "security")
        code += [f"            .init(id: {identifier}, canonicalRule: {quote(row)}, plan: {index}, context: .{context}),"
                 for index, (identifier, row, context) in enumerate(zip(ids, rows, contexts))]
        code.append("        ],")
    code += ["    ]", "    static let profiles: [[String]: String] = ["]
    code += [f"        {quote(a['identity'])}: {quote(a['resourceType'])}," for a in applications]
    code += ["    ]", "    static let resourceKinds: [String: Bool] = ["]
    code += [f"        {quote(name)}: {quote(domain)}," for name, domain in sorted(kinds.items())]
    return "\n".join(code + ["    ]", "}", ""])

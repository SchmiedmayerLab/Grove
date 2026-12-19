# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

"""Inventory effective FHIR snapshot obligations from a verified, offline package closure."""

import hashlib
import io
import json
import tarfile
from collections import defaultdict, deque
from pathlib import Path

REVISION = "9979c5e1d9f2a67a05c8dcc78cf33e133f89171e"
VERSION = "0.10.0"
VALIDATOR_MANIFEST_SHA = "79ef47010577b80262c03b0e8d96ae3d62d1eb88967ef441598dc56d33539495"
PROVENANCE_SHA = "45eb7767ff735e02892bf786d7e529a6a1669ce8cd7e3ad0b416fd139eb2a29d"
FHIR = "http://hl7.org/fhir/StructureDefinition/"
GROVE = "https://grovealliance.org/fhir/"
IMPOSE = FHIR + "structuredefinition-imposeProfile"
MOBILE = GROVE + "mobile/StructureDefinition/grove-mobile-heart-rate"
HEALTHKIT = GROVE + "healthkit/StructureDefinition/healthkit-observation"
WITHINGS = GROVE + "withings/StructureDefinition/withings-observation"
HEART_RATE = FHIR + "heartrate"
VITAL_SIGNS = FHIR + "vitalsigns"
# Only the small closed bindings used for the heart-rate facts retain terminology bodies.
HEART_RATE_TERMINOLOGY = {
    "http://hl7.org/fhir/ValueSet/observation-status", "http://hl7.org/fhir/observation-status",
    *(GROVE + f"{guide}/{kind}/{name}" for guide, name in (
        ("healthkit", "healthkit-source-type"), ("healthkit", "healthkit-heart-rate-motion-context"),
        ("providers", "provider-source-type"), ("providers", "provider"),
    ) for kind in ("ValueSet", "CodeSystem")),
}

# ElementDefinition fields with direct validation semantics. Retain the full value,
# including type/profile metadata, binding extensions and complete FHIRPath expressions.
RULE_FIELDS = {
    "min", "max", "type", "slicing", "sliceIsConstraining", "binding", "constraint",
    "contentReference", "maxLength", "condition", "meaningWhenMissing", "orderMeaning",
    "defaultValue", "isModifier", "isModifierReason", "mustSupport", "extension", "modifierExtension",
}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def verified(path, expected):
    data = path.read_bytes()
    if digest(data) != expected:
        raise ValueError(f"SHA-256 mismatch: {path.name}")
    return data


def canonical_json(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def package_key(metadata):
    return metadata["name"] + "#" + metadata["version"]


def imposed(resource):
    return [entry["valueCanonical"] for entry in resource.get("extension", [])
            if entry["url"] == IMPOSE]


def load_packages(evidence: Path, assets: Path):
    manifest = json.loads(verified(assets / "manifest.json", VALIDATOR_MANIFEST_SHA))
    provenance = json.loads(verified(evidence / f"build-provenance-{VERSION}.json", PROVENANCE_SHA))
    release_bytes = verified(evidence / f"release-manifest-{VERSION}.json", provenance["releaseManifestSha256"])
    release = json.loads(release_bytes)
    if (manifest["contractRevision"], provenance["sourceRevision"], release["releaseVersion"],
            release["fhirVersion"], manifest["guideSnapshot"]["packageVersion"]) != (
            REVISION, REVISION, VERSION, "4.0.1", VERSION):
        raise ValueError("unexpected guide revision, version or FHIR release")
    release_guides = {row["packageId"]: row for row in release["guides"]}
    published_hashes = {row["packageId"]: row["sha256"] for row in provenance["packages"]}
    if set(release_guides) != set(published_hashes) or set(release_guides) != {
        row["packageId"] for row in manifest["guides"]
    }:
        raise ValueError("guide inventory disagreement")

    packages, archives, roots = {}, {}, []
    for row in manifest["bootstrap"] + manifest["guides"]:
        archive = assets / "packages" / row["file"]
        archive_bytes = verified(archive, row["sha256"])
        if "packageId" in row:
            name = row["packageId"]
            if published_hashes[name] != row["sha256"]:
                raise ValueError(f"guide archive hash disagreement: {name}")
            verified(evidence / f"{name}-{VERSION}.tgz", row["sha256"])
        with tarfile.open(fileobj=io.BytesIO(archive_bytes)) as tar:
            metadata_bytes = tar.extractfile("package/package.json").read()
        metadata = json.loads(metadata_bytes)
        key = package_key(metadata)
        if key in packages:
            raise ValueError(f"duplicate package: {key}")
        if "packageId" in row:
            if key != row["packageId"] + "#" + VERSION:
                raise ValueError(f"unexpected guide package identity: {key}")
            expected = {"hl7.fhir.r4.core#4.0.1", *release_guides[row["packageId"]]["directDependencies"]}
            actual = {name + "#" + version for name, version in metadata.get("dependencies", {}).items()}
            if expected != actual:
                raise ValueError(f"guide dependency disagreement: {key}")
            roots.append(key)
        cache = assets / "cache" / key / "package" / "package.json"
        if cache.read_bytes() != metadata_bytes:
            raise ValueError(f"cache package identity disagreement: {key}")
        packages[key] = {"sha256": row["sha256"], "dependencies": sorted(
            name + "#" + version for name, version in metadata.get("dependencies", {}).items()
        )}
        archives[key] = archive
    closure = set()
    for root in roots:
        closure.update(distances(root, packages))
    return packages, archives, sorted(roots), closure, provenance


def distances(root, packages):
    """Dependency distances within the exact package graph, with no version substitution."""
    result = {root: 0}
    pending = deque([root])
    while pending:
        key = pending.popleft()
        if key not in packages:
            raise ValueError(f"missing dependency: {key}")
        for child in packages[key]["dependencies"]:
            if child not in result:
                result[child] = result[key] + 1
                pending.append(child)
    return result


class ResourceIndex:
    def __init__(self, packages):
        self.packages = packages
        self.by_url = defaultdict(list)
        self.resources = {}
        self.fingerprints = {}
        self.distances = {}

    def add(self, package, resource, fingerprints=None):
        key = (package, resource["url"], resource.get("version", ""), resource["resourceType"])
        if fingerprints is None:
            fingerprints = resource_fingerprints(resource)
        full, without_narrative = fingerprints
        if key not in self.resources:
            self.resources[key] = resource
            self.fingerprints[key] = {}
            self.by_url[resource["resourceType"], resource["url"]].append(key)
        self.fingerprints[key][full] = without_narrative

    def available(self, source, canonical, resource_type="StructureDefinition"):
        url, _, version = canonical.partition("|")
        if source not in self.distances:
            self.distances[source] = distances(source, self.packages)
        reachable = self.distances[source]
        candidates = [key for key in self.by_url[resource_type, url]
                      if key[0] in reachable and (not version or key[2] == version)]
        return sorted(candidates, key=lambda key: (reachable[key[0]], key))

    def equivalent_core_examples(self, keys):
        return (len(keys) == 2 and {key[0] for key in keys} == {
            "hl7.fhir.r4.core#4.0.1", "hl7.fhir.r4.examples#4.0.1"
        } and all(len(self.fingerprints[key]) == 1 for key in keys)
            and len({next(iter(self.fingerprints[key].values())) for key in keys}) == 1)

    def conflicts(self, candidates):
        """Compare every reachable definition of a business version before choosing a package."""
        versions = defaultdict(list)
        for key in candidates:
            versions[key[2]].append(key)
        result = []
        for version, keys in sorted(versions.items()):
            if self.equivalent_core_examples(keys):
                continue
            definitions = [{"identity": list(key[:3]), "sha256": fingerprint}
                           for key in sorted(keys) for fingerprint in sorted(self.fingerprints[key])]
            if len({item["sha256"] for item in definitions}) > 1:
                result.append({"businessVersion": version, "definitions": definitions})
        return result

    def resolve(self, source, canonical, resource_type="StructureDefinition"):
        candidates = self.available(source, canonical, resource_type)
        if self.conflicts(candidates):
            return []
        # The R4 examples package duplicates core definitions with different generated narrative.
        # Prefer core only when the complete non-narrative resource is independently identical.
        for version in {key[2] for key in candidates}:
            keys = [key for key in candidates if key[2] == version]
            if self.equivalent_core_examples(keys):
                candidates = [key for key in candidates if key not in keys or key[0] != "hl7.fhir.r4.examples#4.0.1"]
        if candidates:
            reachable = self.distances[source]
            depth = min(reachable[key[0]] for key in candidates)
            candidates = [key for key in candidates if reachable[key[0]] == depth]
        return candidates

    def one(self, source, canonical):
        found = self.resolve(source, canonical)
        if len(found) != 1:
            raise ValueError(f"cannot uniquely resolve {canonical} from {source}: {found}")
        return found[0]


def resource_fingerprints(resource):
    return (digest(canonical_json(resource).encode()),
            digest(canonical_json({k: v for k, v in resource.items() if k != "text"}).encode()))


def load_resources(packages, archives, closure, assets):
    index = ResourceIndex(packages)
    for package in sorted(closure):
        # Read the archive itself and compare the relevant resource files with the validator's cache.
        archive_bytes = verified(archives[package], packages[package]["sha256"])
        with tarfile.open(fileobj=io.BytesIO(archive_bytes), mode="r|gz") as tar:
            for member in tar:
                if not member.isfile() or not member.name.startswith(("package/StructureDefinition-",
                        "package/ValueSet-", "package/CodeSystem-")) or not member.name.endswith(".json"):
                    continue
                raw = tar.extractfile(member).read()
                cache = assets / "cache" / package / member.name
                if cache.read_bytes() != raw:
                    raise ValueError(f"cache resource disagreement: {package}/{member.name}")
                resource = json.loads(raw)
                kind = resource.get("resourceType")
                if kind not in {"StructureDefinition", "ValueSet", "CodeSystem"} or not resource.get("url"):
                    continue
                fingerprints = resource_fingerprints(resource)
                if kind != "StructureDefinition" and resource["url"] not in HEART_RATE_TERMINOLOGY:
                    resource = {k: resource[k] for k in ("resourceType", "url", "version") if k in resource}
                index.add(package, resource, fingerprints)
    return index


def element_rules(element):
    for field, value in sorted(element.items()):
        if field in RULE_FIELDS or field.startswith(("fixed", "pattern", "minValue", "maxValue", "defaultValue")):
            if field == "constraint":
                for constraint in value:
                    yield "constraint", constraint
            else:
                yield field, value


def element_references(element):
    for item in element.get("type", []):
        code = item["code"]
        if not code.startswith("http://hl7.org/fhirpath/"):
            yield "datatype", FHIR + code, "StructureDefinition"
        for profile in item.get("profile", []):
            yield "typeProfile", profile, "StructureDefinition"
        for profile in item.get("targetProfile", []):
            yield "referenceTarget", profile, "StructureDefinition"
    value_set = element.get("binding", {}).get("valueSet")
    if value_set:
        yield "binding", value_set, "ValueSet"


def reference(index, source, relation, canonical, kind="StructureDefinition"):
    available = index.available(source, canonical, kind)
    conflicts = index.conflicts(available)
    candidates = index.resolve(source, canonical, kind)
    return {"relation": relation, "canonical": canonical, "resourceType": kind,
            "candidates": [list(key[:3]) for key in candidates],
            "availableCandidates": [list(key[:3]) for key in available],
            "definitionConflicts": conflicts,
            "resolution": "conflicting" if conflicts else "resolved" if len(candidates) == 1 else "missing" if not candidates else "ambiguous",
            "executionStatus": "unresolved"}


def content_reference(index, key, canonical):
    profile, separator, target = canonical.partition("#")
    if profile:
        ref = reference(index, key[0], "contentReference", profile)
    else:
        conflicts = index.conflicts([key])
        ref = {"relation": "contentReference", "resourceType": "StructureDefinition",
               "candidates": [] if conflicts else [list(key[:3])], "availableCandidates": [list(key[:3])],
               "definitionConflicts": conflicts,
               "resolution": "conflicting" if conflicts else "resolved", "executionStatus": "unresolved"}
    ref["canonical"] = canonical
    ref["targetElement"] = target
    if ref["resolution"] == "resolved":
        selected = (*ref["candidates"][0], "StructureDefinition")
        if not separator or not target or target not in {
            element["id"] for element in index.resources[selected].get("snapshot", {}).get("element", [])
        }:
            ref["resolution"] = "missing"
    return ref


def reachable_definition_conflicts(index, roots):
    """Inventory conflicting versions even when the conflicting definition is only a transitive dependency."""
    result = []
    for (kind, canonical), keys in sorted(index.by_url.items()):
        if len(keys) == 1 and len(index.fingerprints[keys[0]]) == 1:
            continue
        groups = {}
        for root in roots:
            for conflict in index.conflicts(index.available(root, canonical, kind)):
                token = canonical_json(conflict)
                if token not in groups:
                    groups[token] = {**conflict, "roots": []}
                groups[token]["roots"].append(root)
        result.extend({"resourceType": kind, "canonical": canonical, **group}
                      for group in groups.values())
    return result


def inventory(index, roots, packages, closure, facts):
    # Base snapshots supply provenance; their constraints are already inherited into the derived
    # snapshot. Imposed profiles apply additionally. Type profiles and datatypes apply conditionally
    # when the element/slice occurs; reference-target profiles apply to the referenced resource.
    profiles = sorted(key for key, resource in index.resources.items()
                      if key[0] in roots and resource["resourceType"] == "StructureDefinition")
    guide_profiles = list(profiles)
    pending = deque(profiles)
    seen = set()
    rules, rule_ids, snapshots = [], {}, []
    def intern(table, identifiers, value):
        token = canonical_json(value)
        if token not in identifiers:
            identifiers[token] = len(table)
            table.append(value)
        return identifiers[token]
    references, reference_ids = [], {}
    while pending:
        key = pending.popleft()
        if key in seen:
            continue
        seen.add(key)
        resource = index.resources[key]
        row = {"identity": list(key[:3]), "type": resource["type"], "kind": resource["kind"],
               "derivation": resource.get("derivation"), "snapshotRules": [], "references": [],
               "snapshotPresent": bool(resource.get("snapshot", {}).get("element"))}
        # Retain profile-level extensions, including unknown ones, without implying implementation.
        for field in ("extension", "modifierExtension", "context", "contextInvariant"):
            for value in resource.get(field, []):
                row["snapshotRules"].append(intern(rules, rule_ids, {
                    "element": "$profile", "kind": field, "value": value, "executionStatus": "unresolved"}))
        links = []
        if resource.get("baseDefinition"):
            links.append(("$profile", "base", resource["baseDefinition"], "StructureDefinition"))
        links.extend(("$profile", "imposed", url, "StructureDefinition") for url in imposed(resource))
        prohibited = set()
        for element in resource.get("snapshot", {}).get("element", []):
            if element.get("max") == "0" or any(
                element["id"].startswith((parent + ".", parent + ":", parent + "/")) for parent in prohibited
            ):
                prohibited.add(element["id"])
            for kind, value in element_rules(element):
                row["snapshotRules"].append(intern(rules, rule_ids, {
                    "element": element["id"], "path": element.get("path", element["id"]),
                    "kind": kind, "value": value, "executionStatus": "unresolved"}))
            links.extend((element["id"], rel, url, kind) for rel, url, kind in element_references(element))
            if content := element.get("contentReference"):
                links.append((element["id"], "contentReference", content, "StructureDefinition"))
        row["prohibitedElements"] = sorted(prohibited)
        for element, relation, canonical, kind in sorted(set(links)):
            ref = (content_reference(index, key, canonical) if relation == "contentReference"
                   else reference(index, key[0], relation, canonical, kind))
            if relation == "referenceTarget":
                ref["targetInstanceResolution"] = "unresolved"
            applicability = "prohibited" if element in prohibited else "profile" if element == "$profile" else "conditional"
            row["references"].append(intern(references, reference_ids, {
                "element": element, "applicability": applicability, **ref}))
            if (applicability != "prohibited" and relation in {"base", "imposed", "typeProfile", "datatype", "contentReference"}
                    and ref["resolution"] == "resolved"):
                pending.append((*ref["candidates"][0], "StructureDefinition"))
        snapshots.append(row)
    return {"schemaVersion": 2, "guideRevision": REVISION, "guideVersion": VERSION,
            "validatorManifestSHA256": VALIDATOR_MANIFEST_SHA, "buildProvenanceSHA256": PROVENANCE_SHA,
            "packages": {key: {**packages[key], "inClosure": key in closure} for key in sorted(packages)},
            "guideProfiles": [list(key[:3]) for key in guide_profiles],
            "snapshots": sorted(snapshots, key=lambda row: row["identity"]),
            "rules": rules, "references": references,
            "reachableDefinitionConflicts": reachable_definition_conflicts(index, roots),
            "resolutionPolicy": "Compare all reachable definitions of the same resource type, canonical and business version before package precedence. Conflicts and ties remain unresolved. Equivalent R4 core/examples resources prefer core.",
            "applicabilityPolicy": {
                "snapshot": "Effective inherited constraints at that profile's element and slice.",
                "base": "Inheritance provenance. Derived snapshots already state their inherited rules.",
                "imposed": "Additional effective profile, including its inherited snapshot.",
                "conditional": "Datatype and profile alternatives apply only when the matching element or reference target occurs.",
                "prohibited": "Element or ancestor has max=0. The prohibiting rule remains applicable.",
                "contentReference": "Snapshot element target identity is inventoried. Execution remains unresolved.",
                "referenceTarget": "Target profile definition identity is inventoried. Instance resolution remains unresolved.",
            },
            "heartRateProfileApplications": {
                "mobile": {"profiles": [MOBILE], "additional": [HEART_RATE], "inherited": [VITAL_SIGNS]},
                "healthKit": {"profiles": [MOBILE, HEALTHKIT], "additional": [HEART_RATE], "inherited": [VITAL_SIGNS]},
                "withings": {"profiles": [MOBILE, WITHINGS], "additional": [HEART_RATE], "inherited": [VITAL_SIGNS]},
            },
            "ruleExecutionStatus": "unresolved", "nativeAdmissionQualified": False,
            "heartRateFacts": facts}


def rows(resource):
    return {element["id"]: element for element in resource["snapshot"]["element"]}


def card(element):
    return [element["min"], None if element["max"] == "*" else int(element["max"])]


def coding(element):
    [value] = element["patternCodeableConcept"]["coding"]
    return {key: value[key] for key in ("system", "code")}


def profile_extension(index, source, element, fixed=None):
    [kind] = element["type"]
    [profile] = kind["profile"]
    if kind["code"] != "Extension":
        raise ValueError("adapter extension slice is no longer an Extension")
    definition = index.resources[index.one(source, profile)]
    value = rows(definition)["Extension.value[x]"]
    if [item["code"] for item in value["type"]] != ["code"] or card(value) != [1, 1]:
        raise ValueError(f"adapter extension is no longer a required code: {profile}")
    binding = value["binding"]
    if binding["strength"] != "required":
        raise ValueError(f"adapter extension no longer has a required binding: {profile}")
    return {"profile": profile, "cardinality": card(element), "fixedCode": fixed, "valueSet": binding["valueSet"]}


def complete_binding_codes(index, source, canonical):
    [value_set_key] = index.resolve(source, canonical, "ValueSet")
    value_set = index.resources[value_set_key]
    compose = value_set["compose"]
    [include] = compose["include"]
    if set(compose) != {"include"} or set(include) != {"system"}:
        raise ValueError(f"{canonical} is not a single complete code system")
    [system_key] = index.resolve(value_set_key[0], include["system"], "CodeSystem")
    system = index.resources[system_key]
    if system["content"] != "complete" or system["caseSensitive"] is not True:
        raise ValueError(f"{canonical} code system is not complete and case-sensitive")
    pending = list(system["concept"])
    codes = []
    while pending:
        concept = pending.pop()
        codes.append(concept["code"])
        pending.extend(concept.get("concept", []))
    if len(codes) != len(set(codes)):
        raise ValueError(f"duplicate code in {canonical}")
    return sorted(codes)


def heart_rate_facts(index, roots, evidence, provenance):
    def get(canonical):
        candidates = [key for key in index.by_url["StructureDefinition", canonical] if key[0] in roots]
        if len(candidates) != 1:
            raise ValueError(f"missing unique candidate guide profile: {canonical}")
        key = candidates[0]
        if index.one(key[0], canonical) != key:
            raise ValueError(f"candidate guide profile is not uniquely resolved: {canonical}")
        return key, index.resources[key]
    mobile_key, mobile = get(MOBILE)
    healthkit_key, healthkit = get(HEALTHKIT)
    withings_key, withings = get(WITHINGS)
    heart_key = index.one(mobile_key[0], HEART_RATE)
    heart = index.resources[heart_key]
    vital_key = index.one(heart_key[0], VITAL_SIGNS)
    if imposed(mobile) != [HEART_RATE] or heart["baseDefinition"] != VITAL_SIGNS:
        raise ValueError("heart-rate imposed/inherited profile chain changed")
    m, h, w, r = map(rows, (mobile, healthkit, withings, heart))
    v = rows(index.resources[vital_key])
    category = coding(m["Observation.category"])
    code = coding(m["Observation.code"])
    for field, expected in (("Observation.category:VSCat.coding", category),
                            ("Observation.code.coding:HeartRateCode", code)):
        for key, suffix in (("system", "fixedUri"), ("code", "fixedCode")):
            if r[field + "." + key][suffix] != expected[key]:
                raise ValueError(f"Mobile and R4 coding disagree: {field}")
    for field, suffix in (("system", "fixedUri"), ("code", "fixedCode")):
        if m["Observation.value[x]." + field][suffix] != r["Observation.value[x]:valueQuantity." + field][suffix]:
            raise ValueError(f"Mobile and R4 quantity disagree: {field}")
    effective = [item["code"] for item in m["Observation.effective[x]"]["type"]]
    if set(effective) != {"dateTime", "Period"} or {
        item["code"] for item in r["Observation.effective[x]"]["type"]
    } != set(effective):
        raise ValueError("effective choice changed")
    if [item["code"] for item in m["Observation.value[x]"]["type"]] != ["Quantity"]:
        raise ValueError("heart rate is no longer a Quantity")
    for name in ("Observation.status", "Observation.subject", "Observation.effective[x]", "Observation.value[x]",
                 "Observation.dataAbsentReason"):
        if card(m[name]) != card(r[name]):
            raise ValueError(f"Mobile and imposed cardinalities disagree: {name}")
    if card(v["Observation.category:VSCat"]) != card(r["Observation.category:VSCat"]):
        raise ValueError("R4 Vital Signs category slice changed")
    # Source precision is a producer-catalog requirement rather than a snapshot constraint.
    machine = provenance["machineContracts"]
    archive = evidence / machine["archive"]
    archive_bytes = verified(archive, machine["archiveSha256"])
    with tarfile.open(fileobj=io.BytesIO(archive_bytes)) as tar:
        catalog = json.load(tar.extractfile("catalog/measurement-catalog.json"))
        claims = json.load(tar.extractfile("catalog/profile-claims.json"))["observationAdapterClaim"]
        healthkit_catalog = json.load(tar.extractfile("catalog/healthkit-adapter.json"))
        providers_catalog = json.load(tar.extractfile("catalog/providers-adapter.json"))
    if (claims["cardinality"] != 2 or not claims["inheritedProfilesAreNotDeclared"]
            or not {HEALTHKIT, WITHINGS} <= set(claims["adapterProfiles"])
            or HEART_RATE not in claims["forbiddenExplicitProfiles"]):
        raise ValueError("heart-rate explicit profile claims changed")
    [measurement] = [row for row in catalog["measurements"] if row["id"] == "heart-rate"]
    if (catalog["canonicalRoot"] + "/" + measurement["profile"] != MOBILE
            or measurement["standardProfile"] != HEART_RATE
            or measurement["code"] != code
            or {k: measurement["category"][k] for k in ("system", "code")} != category
            or measurement["quantity"]["system"] != m["Observation.value[x].system"]["fixedUri"]
            or measurement["quantity"]["code"] != m["Observation.value[x].code"]["fixedCode"]
            or measurement["effective"] != "dateTime-or-Period"):
        raise ValueError("heart-rate measurement catalog and snapshots disagree")
    healthkit_codes = sorted(row["sourceTypeIdentifier"] for row in healthkit_catalog["rows"]
                            if row["status"] == "supported" and "heart-rate" in row.get("measurementIDs", []))
    [provider] = [row for row in providers_catalog["providers"] if row["id"] == "withings"]
    withings_codes = sorted("withings/" + row["token"] for row in provider.get("sourceTypes", []) + provider.get("groupedMappings", [])
                           if row["status"] == "supported" and any(
                               "heart-rate" in item.get("measurementIds", []) and item["status"] == "supported"
                               for item in row.get("elements", [])))
    hk_extension = profile_extension(index, healthkit_key[0], h["Observation.extension:healthKitSourceType"])
    withings_extension = profile_extension(index, withings_key[0], w["Observation.extension:providerSourceType"])
    for source, codes, binding in ((healthkit_key[0], healthkit_codes, hk_extension["valueSet"]),
                                   (withings_key[0], withings_codes, withings_extension["valueSet"])):
        if not codes or not set(codes) <= set(complete_binding_codes(index, source, binding)):
            raise ValueError(f"source catalog codes disagree with required binding: {binding}")
    motion_binding = h["Observation.component:heartRateMotionContext.value[x]"]["binding"]["valueSet"]
    policy = catalog["effectiveCanonicalization"]["sourcePrecisionOverrides"]
    if "withings" not in policy["adapters"] or policy["precision"] != "source" or policy["rounding"] != "none":
        raise ValueError("Withings source timestamp precision changed")
    selected = set()
    for key in (mobile_key, healthkit_key, withings_key):
        selected.update(distances(key[0], index.packages))
    return {
        "mobileProfile": MOBILE, "healthKitProfile": HEALTHKIT, "withingsProfile": WITHINGS,
        "adapterClaimCardinality": claims["cardinality"],
        "imposedProfiles": [HEART_RATE], "inheritedProfiles": [VITAL_SIGNS],
        "category": category, "categorySlice": card(r["Observation.category:VSCat"]),
        "code": code, "codeSlice": card(r["Observation.code.coding:HeartRateCode"]),
        "status": card(m["Observation.status"]), "statusValueSet": m["Observation.status"]["binding"]["valueSet"],
        "statusCodes": complete_binding_codes(index, mobile_key[0], m["Observation.status"]["binding"]["valueSet"]),
        "subject": card(m["Observation.subject"]), "subjectProfiles": m["Observation.subject"]["type"][0]["targetProfile"],
        "effective": card(m["Observation.effective[x]"]), "effectiveTypes": effective,
        "value": card(m["Observation.value[x]"]), "quantityValue": card(m["Observation.value[x].value"]),
        "quantityUnit": card(r["Observation.value[x]:valueQuantity.unit"]),
        "quantityComparator": card(m["Observation.value[x].comparator"]),
        "quantitySystem": m["Observation.value[x].system"]["fixedUri"],
        "quantityCode": m["Observation.value[x].code"]["fixedCode"],
        "dataAbsentReason": card(m["Observation.dataAbsentReason"]),
        "dataAbsentReasonValueSet": m["Observation.dataAbsentReason"]["binding"]["valueSet"],
        "sourceRecord": card(m["Observation.identifier:sourceRecord"]),
        "sourceOutput": card(m["Observation.identifier:sourceOutput"]),
        "healthKitSourceType": hk_extension,
        "healthKitHeartRateSourceCodes": healthkit_codes,
        "withingsProvider": profile_extension(index, withings_key[0], w["Observation.extension:provider"],
                                             w["Observation.extension:provider.value[x]"]["fixedCode"]),
        "withingsSourceType": withings_extension,
        "withingsHeartRateSourceCodes": withings_codes,
        "healthKitMotionContext": coding(h["Observation.component:heartRateMotionContext.code"]),
        "healthKitMotionContextSlice": card(h["Observation.component:heartRateMotionContext"]),
        "healthKitMotionContextValueSet": motion_binding,
        "healthKitMotionContextCodes": complete_binding_codes(index, healthkit_key[0], motion_binding),
        "preservesWithingsSourceInstant": True,
        "packages": {key: index.packages[key]["sha256"] for key in sorted(selected)},
    }


def swift(facts, coverage_sha256):
    def quote(value):
        return json.dumps(value, ensure_ascii=False)
    def array(values):
        return "[" + ", ".join(quote(value) for value in values) + "]"
    def render(key, value):
        if isinstance(value, str):
            return quote(value)
        if isinstance(value, int):
            return str(value)
        if key == "effectiveTypes":
            return "[" + ", ".join("." + {"dateTime": "dateTime", "Period": "period"}[item] for item in value) + "]"
        if key in {"imposedProfiles", "inheritedProfiles", "subjectProfiles", "statusCodes", "healthKitHeartRateSourceCodes",
                   "withingsHeartRateSourceCodes", "healthKitMotionContextCodes"}:
            return array(value)
        if isinstance(value, list):
            return f".init(minimum: {value[0]}, maximum: {value[1] if value[1] is not None else 'nil'})"
        if key == "packages":
            return "[\n" + "".join(f"            .init(identity: {quote(k)}, sha256: {quote(v)}),\n" for k, v in value.items()) + "        ]"
        if "system" in value:
            return f".init(system: {quote(value['system'])}, code: {quote(value['code'])})"
        fixed = quote(value["fixedCode"]) if value["fixedCode"] is not None else "nil"
        return (f".init(profile: {quote(value['profile'])}, cardinality: {render('card', value['cardinality'])}, "
                f"fixedCode: {fixed}, valueSet: {quote(value['valueSet'])})")
    lines = [
        "//", "// This source file is part of the Grove open-source project", "//",
        "// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)",
        "//", "// SPDX-License-Identifier: MIT", "//", "",
        "// Generated by Scripts/generate-grove-fhir-swift-contract.py. Do not edit by hand.",
        "// swiftlint:disable all", "",
        "/// Snapshot-derived facts for first-stage heart-rate validation. They do not establish rule execution or admission qualification.",
        "package enum GeneratedProfileValidation {",
        f"    package static let guideRevision = {quote(REVISION)}",
        f"    package static let guideVersion = {quote(VERSION)}",
        '    package static let fhirVersion = "4.0.1"',
        f"    package static let buildProvenanceSHA256 = {quote(PROVENANCE_SHA)}",
        f"    package static let validatorManifestSHA256 = {quote(VALIDATOR_MANIFEST_SHA)}",
        f"    package static let coverageSHA256 = {quote(coverage_sha256)}",
        "    package static let nativeAdmissionQualified = false", "",
        "    package struct Cardinality: Hashable, Sendable {",
        "        package let minimum: Int",
        "        package let maximum: Int?",
        "    }", "",
        "    package struct CodingFact: Hashable, Sendable {",
        "        package let system: String",
        "        package let code: String",
        "    }", "",
        "    package struct ExtensionFact: Hashable, Sendable {",
        "        package let profile: String",
        "        package let cardinality: Cardinality",
        "        package let fixedCode: String?",
        "        package let valueSet: String",
        "    }", "",
        "    package struct PackageIdentity: Hashable, Sendable {",
        "        package let identity: String",
        "        package let sha256: String",
        "    }", "",
        "    package enum EffectiveType: Hashable, Sendable {",
        "        case dateTime, period",
        "    }", "",
        "    package struct HeartRateFacts: Hashable, Sendable {",
    ]
    for key, value in facts.items():
        if isinstance(value, bool):
            swift_type = "Bool"
        elif isinstance(value, str):
            swift_type = "String"
        elif isinstance(value, int):
            swift_type = "Int"
        elif key == "effectiveTypes":
            swift_type = "[EffectiveType]"
        elif key in {"imposedProfiles", "inheritedProfiles", "subjectProfiles", "statusCodes", "healthKitHeartRateSourceCodes",
                   "withingsHeartRateSourceCodes", "healthKitMotionContextCodes"}:
            swift_type = "[String]"
        elif key == "packages":
            swift_type = "[PackageIdentity]"
        elif isinstance(value, list):
            swift_type = "Cardinality"
        elif "system" in value:
            swift_type = "CodingFact"
        else:
            swift_type = "ExtensionFact"
        if key == "imposedProfiles":
            lines.append("        /// Profiles directly imposed by the Mobile snapshot.")
        elif key == "inheritedProfiles":
            lines.append("        /// Profiles inherited by the imposed R4 Heart Rate profile.")
        elif key in {"quantityValue", "quantityUnit"}:
            lines.append("        /// Conditional on the optional Quantity being present.")
        elif key in {"healthKitHeartRateSourceCodes", "withingsHeartRateSourceCodes"}:
            lines.append("        /// Supported heart-rate dispatch codes from the producer catalog and required binding.")
        lines.append(f"        package let {key}: {swift_type}")
    lines.extend(["    }", "", "    package static let heartRate = HeartRateFacts("])
    for key, value in facts.items():
        expression = str(value).lower() if isinstance(value, bool) else render(key, value)
        comma = "," if key != list(facts)[-1] else ""
        lines.append(f"        {key}: {expression}{comma}")
    lines.extend(["    )", "}", ""])
    return "\n".join(lines)


def generate(evidence, assets):
    packages, archives, roots, closure, provenance = load_packages(evidence, assets)
    index = load_resources(packages, archives, closure, assets)
    facts = heart_rate_facts(index, roots, evidence, provenance)
    coverage = inventory(index, roots, packages, closure, facts)
    coverage_json = canonical_json(coverage) + "\n"
    return swift(facts, digest(coverage_json.encode())), coverage_json

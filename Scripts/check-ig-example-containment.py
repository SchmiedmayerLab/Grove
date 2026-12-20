#!/usr/bin/env python3
#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#

"""Checks that every paired grove-fhir example is contained in what Grove emits for the same input.

Each pair in PAIRS names a guide example and the golden of a case built from the values the example states, and
every content-corpus vector `guide-example/<id>` pairs the guide's example `<id>` with Grove's conversion of the
sample the reverse projection reads from it. Among Grove's resources, the one of the example's resource type whose
profiles include all of the example's profiles is the counterpart, and every element the example states must appear
there with the same value; Grove may state more.

Every output example must be paired, or listed in NOT_YET_PAIRED with why: an example the reverse projection cannot
read as unprojected, any other as unpaired. An example that is neither paired nor listed fails, and so does a listed
one that is now paired or no longer in the guide, so the lists name exactly what the check does not cover.

Identities cannot match byte for byte: the guide's examples are keyed under its own test key and naming systems,
and their digests have no published preimage. So both sides are compared after normalization:
- an identifier that carries a Grove identifier-role type keeps its type, and its system and value become
  placeholders;
- a reference becomes the resource type it resolves to: `Patient/HealthKitPatientExample` in the guide, the entry
  a `urn:uuid` names in Grove's Bundle, and a logical reference by its `type`, as Grove names the Patient; a corpus
  line pins only a graph's outputs, so a `urn:uuid` there stays unresolved;
- an example's `id` and narrative `text` are the guide's own and are not compared.

Arrays are compared as multisets: each example element must be contained in a distinct element of Grove's array,
in any order. Primitives compare as JSON values, so `72` and `72.0` differ, as they do on the wire.

Usage:
  Scripts/check-ig-example-containment.py --guides <grove-fhir> --component healthkit
"""

from __future__ import annotations

import argparse
import json
import sys
import tarfile
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
# Per component: the guides whose examples it checks, and each example paired with the golden of the case built
# from the values that example states.
PAIRS = {
    "healthkit": {
        "guides": ["healthkit"],
        "pairs": [
            {
                "guide": "healthkit",
                "resourceType": "Observation",
                "example": "HealthKitHeartRateObservationExample",
                "golden": "guide-example-heart-rate",
            },
            {
                "guide": "healthkit",
                "resourceType": "Observation",
                "example": "HealthKitMetadataObservationExample",
                "golden": "guide-example-source-metadata",
            },
            {
                "guide": "healthkit",
                "resourceType": "Observation",
                "example": "HealthkitAudiogramPanelExample",
                "golden": "guide-example-audiogram",
            },
        ],
    },
}
# Per component: the output examples the check does not cover yet, and why.
NOT_YET_PAIRED = {
    "healthkit": {
        "unprojected": {
            "Observation/HealthkitAudiogramPanelExample": "the projection does not invert an audiogram; its golden pairs it",
            "Observation/HealthkitBiologicalSexExample": "Grove does not convert characteristics yet",
            "Observation/HealthkitBloodTypeExample": "Grove does not convert characteristics yet",
            "Observation/HealthkitDateOfBirthExample": "Grove does not convert characteristics yet",
            "Observation/HealthkitFitzpatrickSkinTypeExample": "Grove does not convert characteristics yet",
            "Observation/HealthkitWheelchairUseExample": "Grove does not convert characteristics yet",
            "Observation/HealthkitFoodCorrelationExample": "Grove does not convert food correlations yet",
            "Observation/HealthkitGad7AssessmentExample": "the projection does not invert a scored assessment",
            "Observation/HealthkitPhq9AssessmentExample": "the projection does not invert a scored assessment",
            "Observation/HealthkitStateOfMindExample": "the projection does not invert a reflection",
            "Observation/HealthkitWorkoutEffortScoreExample": "two HealthKit types report the measurement",
        },
        # Hand-written examples, which no golden is built from yet.
        "unpaired": {
            "DocumentReference/HealthKitClinicalNoteRecordDocumentExample",
            "DocumentReference/HealthKitClinicalRecordAttachmentExample",
            "DocumentReference/HealthKitClinicalRecordDocumentExample",
            "DocumentReference/HealthKitDSTU2ClinicalRecordDocumentExample",
            "DocumentReference/HealthKitHeartbeatSeriesRecordingExample",
            "Observation/HealthKitBloodPressureObservationExample",
            "Observation/HealthKitBluetoothHeartRateObservationExample",
            "Observation/HealthKitECGAverageHeartRateExample",
            "Observation/HealthKitECGCorrelatedDizzinessExample",
            "Observation/HealthKitECGObservationExample",
            "Observation/HealthKitManuallyEnteredBodyWeightExample",
            "Observation/HealthKitRevisedBodyWeightObservationExample",
            "Observation/HealthKitSleepStageObservationExample",
            "Observation/HealthKitStepCountObservationExample",
        },
    },
}
GOLDENS = {"healthkit": ROOT / "Tests/GroveHealthKitFHIRTests/Resources/Goldens"}
CORPUS = {"healthkit": ROOT / "Tests/GroveHealthKitFHIRTests/Resources/ContentCorpus/content-corpus.jsonl"}
CORPUS_PREFIX = "guide-example/"
IDENTIFIER_ROLE_SYSTEM = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
# The example resource types an adapter emits as its outputs, each of whose examples must be paired or listed.
OUTPUT_TYPES = {"Observation", "DocumentReference"}
# The IG Publisher of grove-fhir 0.8.1 and later packs examples into `examples/`; earlier releases used `example/`.
EXAMPLE_FOLDERS = ("package/example/", "package/examples/")


def load_examples(guides: Path, guide: str) -> dict[str, dict[str, Any]]:
    """Every example resource in `guide`'s built package, keyed by `ResourceType/id`."""
    package = guides / guide / "output" / "package.tgz"
    if not package.exists():
        raise SystemExit(f"error: {package} is missing; build the {guide} guide first")
    examples: dict[str, dict[str, Any]] = {}
    with tarfile.open(package) as archive:
        for member in archive.getmembers():
            if not (member.isfile() and member.name.startswith(EXAMPLE_FOLDERS) and member.name.endswith(".json")):
                continue
            handle = archive.extractfile(member)
            if handle is None:
                continue
            resource = json.load(handle)
            if "resourceType" in resource and "id" in resource:
                examples[f"{resource['resourceType']}/{resource['id']}"] = resource
    return examples


def identifier_role(identifier: dict[str, Any]) -> str | None:
    """The Grove identifier role an Identifier's `type` states; `None` for anything else, a `Reference.type` included."""
    kind = identifier.get("type")
    if not isinstance(kind, dict):
        return None
    for coding in kind.get("coding", []):
        if coding.get("system") == IDENTIFIER_ROLE_SYSTEM:
            return coding.get("code")
    return None


def normalize(value: Any, resolve) -> Any:  # type: ignore[no-untyped-def]
    """`value` with identities replaced by placeholders and references by the type they resolve to."""
    if isinstance(value, list):
        return [normalize(element, resolve) for element in value]
    if not isinstance(value, dict):
        return value
    normalized = {key: normalize(element, resolve) for key, element in value.items()}
    if identifier_role(value) is not None:
        normalized["system"] = "<role system>"
        normalized["value"] = "<role value>"
    if isinstance(value.get("reference"), str):
        del normalized["reference"]
        normalized["target"] = resolve(value["reference"])
    elif isinstance(value.get("type"), str) and isinstance(value.get("identifier"), dict):
        # A logical reference names its target by business identifier, as an exchange graph names its Patient.
        del normalized["type"], normalized["identifier"]
        normalized["target"] = value["type"]
    return normalized


def contained(example: Any, grove: Any, path: str, differences: list[str]) -> bool:
    """Whether `example` is contained in `grove`, adding the first difference under each branch to `differences`."""
    if isinstance(example, dict):
        if not isinstance(grove, dict):
            differences.append(f"{path}: expected an object, Grove has {json.dumps(grove)}")
            return False
        result = True
        for key, element in example.items():
            if key not in grove:
                differences.append(f"{path}.{key}: missing from Grove's output, the example states {json.dumps(element)}")
                result = False
            elif not contained(element, grove[key], f"{path}.{key}", differences):
                result = False
        return result
    if isinstance(example, list):
        if not isinstance(grove, list):
            differences.append(f"{path}: expected an array, Grove has {json.dumps(grove)}")
            return False
        unused = list(range(len(grove)))
        result = True
        for index, element in enumerate(example):
            match = next((candidate for candidate in unused if contained(element, grove[candidate], "", [])), None)
            if match is None:
                differences.append(f"{path}[{index}]: no element of Grove's array contains {json.dumps(element)}")
                result = False
            else:
                unused.remove(match)
        return result
    if example != grove:
        differences.append(f"{path}: the example states {json.dumps(example)}, Grove {json.dumps(grove)}")
        return False
    return True


def counterpart(resources: list[dict[str, Any]], example: dict[str, Any]) -> dict[str, Any]:
    """The one resource of the example's type whose profiles include all of the example's."""
    profiles = set(example.get("meta", {}).get("profile", []))
    candidates = [
        resource
        for resource in resources
        if resource.get("resourceType") == example["resourceType"]
        and profiles <= set(resource.get("meta", {}).get("profile", []))
    ]
    if len(candidates) != 1:
        raise ValueError(f"{len(candidates)} entries of type {example['resourceType']} state the profiles {sorted(profiles)}")
    return candidates[0]


def compare(example: dict[str, Any], resources: list[dict[str, Any]], resolve) -> list[str]:  # type: ignore[no-untyped-def]
    """The differences between `example` and its counterpart among `resources`."""
    try:
        grove = counterpart(resources, example)
    except ValueError as error:
        return [str(error)]
    stated = {key: value for key, value in example.items() if key not in {"id", "text"}}
    differences: list[str] = []
    contained(
        normalize(stated, lambda reference: reference.split("/", 1)[0]),
        normalize(grove, resolve),
        example["resourceType"],
        differences,
    )
    return differences


def check_golden(example: dict[str, Any], golden: Path) -> list[str]:
    if not golden.exists():
        return [f"Grove has no golden {golden.name}"]
    bundle = json.loads(golden.read_text(encoding="utf-8"))
    entry_types = {entry.get("fullUrl"): entry.get("resource", {}).get("resourceType") for entry in bundle.get("entry", [])}
    resources = [entry.get("resource", {}) for entry in bundle.get("entry", [])]
    return compare(example, resources, lambda reference: entry_types.get(reference, reference))


def check_corpus(example: dict[str, Any], output: dict[str, Any]) -> list[str]:
    if "graphs" not in output:
        return [f"Grove does not convert the sample the example depicts: {json.dumps(output)}"]
    resources = [resource for graph in output["graphs"] for resource in graph.get("outputs", [])]
    return compare(example, resources, lambda reference: reference)


def corpus_outputs(corpus: Path) -> dict[str, dict[str, Any]]:
    """The output of each guide-example vector in the corpus, by the example id the vector names."""
    outputs: dict[str, dict[str, Any]] = {}
    with corpus.open(encoding="utf-8") as lines:
        for line in lines:
            vector = json.loads(line)
            if vector["id"].startswith(CORPUS_PREFIX):
                outputs[vector["id"].removeprefix(CORPUS_PREFIX)] = vector["output"]
    return outputs


def coverage_mismatches(unprojected: dict[str, str], listed_unprojected: set[str], unpaired: set[str], listed_unpaired: set[str]) -> list[str]:
    """Every way the uncovered examples differ from the lists: one uncovered but not listed, or listed but covered."""
    mismatches = [f"unprojected but not listed: {key}: {unprojected[key]}" for key in sorted(set(unprojected) - listed_unprojected)]
    mismatches += [f"listed as unprojected, but it projects or is gone: {key}" for key in sorted(listed_unprojected - set(unprojected))]
    mismatches += [f"unpaired but not listed: {key}" for key in sorted(unpaired - listed_unpaired)]
    mismatches += [f"listed as unpaired, but it is paired or gone: {key}" for key in sorted(listed_unpaired - unpaired)]
    return mismatches


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--guides", type=Path, required=True)
    parser.add_argument("--component", required=True)
    arguments = parser.parse_args()

    component = PAIRS.get(arguments.component)
    if component is None:
        print(f"==> no IG example pairs for {arguments.component}")
        return 0
    failed = False
    vectors = corpus_outputs(CORPUS[arguments.component])
    for guide in component["guides"]:
        examples = load_examples(arguments.guides, guide)
        results: list[tuple[str, str, list[str]]] = []
        for pair in (pair for pair in component["pairs"] if pair["guide"] == guide):
            key = f"{pair['resourceType']}/{pair['example']}"
            example = examples.get(key)
            differences = (
                [f"the guide has no example {key}"] if example is None
                else check_golden(example, GOLDENS[arguments.component] / f"{pair['golden']}.json")
            )
            results.append((key, pair["golden"], differences))
        unprojected: dict[str, str] = {}
        for identifier, output in sorted(vectors.items()):
            key = f"Observation/{identifier}"
            example = examples.get(key)
            if example is not None and "unprojected" in output:
                unprojected[key] = output["unprojected"]["error"]
                continue
            differences = [f"the guide has no example {key}"] if example is None else check_corpus(example, output)
            results.append((key, f"{CORPUS_PREFIX}{identifier}", differences))
        for key, source, differences in results:
            print(f"    {key} in {source}: {'NOT contained' if differences else 'contained'}")
            for difference in differences:
                print(f"      {difference}")
            failed = failed or bool(differences)
        paired = {key for key, _, _ in results} | set(unprojected)
        unpaired = {key for key, resource in examples.items() if resource["resourceType"] in OUTPUT_TYPES and key not in paired}
        listed = NOT_YET_PAIRED.get(arguments.component, {})
        mismatches = coverage_mismatches(unprojected, set(listed.get("unprojected", {})), unpaired, listed.get("unpaired", set()))
        for mismatch in mismatches:
            print(f"    {mismatch}")
        failed = failed or bool(mismatches)
        contained_count = sum(1 for _, _, differences in results if not differences)
        print(
            f"    {guide}: {contained_count} of {len(results)} paired examples contained; {len(unprojected)} unprojected and "
            f"{len(unpaired)} unpaired output examples, as NOT_YET_PAIRED lists them"
            if not mismatches else f"    {guide}: coverage differs from NOT_YET_PAIRED"
        )
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

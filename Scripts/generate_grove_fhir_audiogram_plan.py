# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Bind the audiogram root occurrence to its verified format-2 plan."""
import base64
import hashlib
import json
import subprocess
import textwrap

from generate_grove_fhir_audiogram_values import value_swift
from generate_grove_fhir_profile_validation import canonical_json, digest

PROFILE = ["org.grovealliance.fhir.healthkit#0.10.0",
           "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-panel", "0.10.0"]
RULE = 3350
KEY = "healthkit-audiogram-panel-1"
EXPRESSION = "cdffcc124f65376c3cba47cbb572bce8a09f88f5d35105541797d5641e67a2e0"
PLAN = "141fec7d6c9349dfe9523bb770ab42dc28937a2e82f32a44ea00bd8cb3b2b350"


def audiogram_swift(coverage, compiler):
    snapshot, = [s for s in coverage["snapshots"] if s["identity"] == PROFILE]
    rule = coverage["rules"][RULE]
    value = rule["value"]
    expression = value["expression"].encode()
    if (coverage["guideRevision"] != "66a22f1f567b31d8dce43b14ddd4713c34cea135"
            or coverage["nativeAdmissionQualified"] is not False
            or snapshot["type"] != "Observation" or RULE not in snapshot["snapshotRules"]
            or (rule["kind"], rule["element"], rule["path"]) != ("constraint", "Observation", "Observation")
            or (value["key"], value["source"], value["severity"]) != (KEY, PROFILE[1], "error")
            or hashlib.sha256(expression).hexdigest() != EXPRESSION):
        raise ValueError("Audiogram rule identity changed")
    plan = subprocess.run([str(compiler.resolve())], input=expression, stdout=subprocess.PIPE, check=True, timeout=20).stdout
    if hashlib.sha256(plan).hexdigest() != PLAN:
        raise ValueError("Audiogram expression plan changed")
    lines = textwrap.wrap(base64.b64encode(plan).decode(), 100)
    coverage_sha = digest((canonical_json(coverage) + "\n").encode())
    root = "\n".join(["", "enum GeneratedAudiogramInvariant {", f'    static let coverageSHA256 = "{coverage_sha}"',
                     f"    static let profile = {json.dumps(PROFILE)}",
                     f'    static let key = "{KEY}"', f"    static let rule = {RULE}", f'    static let planSHA256 = "{PLAN}"',
                     '    static let planBase64 = """', *["    " + line for line in lines], '    """', "}", ""])
    return root + value_swift(coverage, compiler, coverage_sha, PROFILE)

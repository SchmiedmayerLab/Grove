# This source file is part of the Grove open-source project
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
# SPDX-License-Identifier: MIT

"""Index the effective audiogram value constraints by the signed component and URL discriminators."""
import base64
import hashlib
import json
import subprocess
import textwrap

PIN = "67bdca916b18137ecef79b6ddb65b8834f6cdb15656881f7ac72ab3d65323c5f"
SPECS = {
    "frequency": ("healthkit-audiogram-frequency-1", "Quantity", "value > 0",
                  "71041bc0313e7e5053615aa253ad4e2bbd1c4106247cf567d52e0ef4b18257d0"),
    "clampingRange": ("healthkit-audiogram-clamping-1", "Range",
                      "(low.exists() or high.exists()) and ((low.exists() and high.exists()) implies (low.value < high.value))",
                      "fa07bafc4df3b17da7db639998aba3e85dfa6535a3126e42b9904262e7db6eb0"),
}


def value_swift(coverage, compiler, coverage_sha, panel):
    if coverage_sha != PIN:
        raise ValueError("Unreviewed audiogram value inventory")
    extension = [panel[0], panel[1].replace("-panel", "-sensitivity-test"), panel[2]]
    lines = ["", "enum GeneratedAudiogramValues {", f"    static let profile = {json.dumps(extension)}",
             f'    static let coverage = "{PIN}"']
    for _, kind, expr, expected in SPECS.values():
        plan = subprocess.run([str(compiler.resolve())], input=expr.encode(), stdout=subprocess.PIPE, check=True, timeout=20).stdout
        if hashlib.sha256(plan).hexdigest() != expected:
            raise ValueError("Audiogram value plan differs")
        lines.extend([f"    enum {kind} {{", f'        static let planSHA256 = "{expected}"', '        static let planBase64 = """',
                      *["        " + line for line in textwrap.wrap(base64.b64encode(plan).decode(), 100)], '        """', "    }"])
    for identity in (panel, extension):
        snapshot, = [s for s in coverage["snapshots"] if s["identity"] == identity]
        rules = [ (i, coverage["rules"][i]) for i in snapshot["snapshotRules"] ]
        def fact(element, kind):
            value, = [r["value"] for _, r in rules if r["element"] == element and r["kind"] == kind]
            return value
        groups = {}
        for i, r in rules:
            if r["kind"] != "constraint":
                continue
            for name, (key, kind, expr, _) in SPECS.items():
                if r["value"]["key"] != key:
                    continue
                path, child = r["element"].rsplit(".extension:", 1)
                if (child != name + ".value[x]" or r["value"]["source"] != extension[1] or r["value"]["expression"] != expr
                        or r["value"]["severity"] != "error" or fact(r["element"], "type") != [{"code": kind}]
                        or fact(path + ".extension:" + name + ".url", "fixedUri") != name):
                    raise ValueError("Audiogram value occurrence differs")
                code = ""
                if identity == panel:
                    component, outer = path.split(".extension:")
                    pattern = fact(component + ".code", "patternCodeableConcept")
                    coding, = pattern["coding"]
                    if (outer != "sensitivityTest" or pattern != {"coding": [{"system": "http://loinc.org", "code": coding["code"]}]}
                            or fact(path + ".url", "fixedUri") != extension[1]):
                        raise ValueError("Audiogram slice differs")
                    code = coding["code"]
                elif path != "Extension":
                    raise ValueError("Unexpected Extension parent")
                group = groups.setdefault(code, {})
                if name in group:
                    raise ValueError("Duplicate effective occurrence")
                group[name] = i
        if len(groups) != (22 if identity == panel else 1):
            raise ValueError("Audiogram value roster differs")
        def pair(g):
            return f'(frequency: {g["frequency"]}, clampingRange: {g["clampingRange"]})'
        if identity == panel:
            lines.append("    static let components: [String: (frequency: Int, clampingRange: Int)] = [")
            lines.extend(f'        "{c}": {pair(g)},' for c, g in sorted(groups.items()))
            lines.append("    ]")
        else:
            lines.append("    static let standalone = " + pair(groups[""]))
    return "\n".join(lines + ["}", ""])

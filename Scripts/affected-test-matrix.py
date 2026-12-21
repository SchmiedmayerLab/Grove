#!/usr/bin/env python3
#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#
# Maps a list of changed files to the set of affected packages and emits TWO GitHub Actions job
# matrices: one for unit tests and one for UI tests. Used by .github/workflows/tests.yml so only the
# tests of packages whose code actually changed are run — and whenever a package's unit tests run, its
# UI tests do too. Each emitted job carries a `selfHosted` bool that the workflow's `runs-on` uses to
# pick the self-hosted vs the GitHub-hosted runner. A macOS-family unit job that packages.toml does not
# pin goes to whichever pool is expected to finish it first, from the durations recorded in
# Scripts/ci-job-durations.toml (the docstring of Scripts/refresh-ci-durations.py explains the rule).
#
# The logical sub-packages are defined in the repo-root packages.toml:
#   platforms      = the platforms its unit tests run on (subject to the temporary CI_PLATFORMS limit)
#   uiTests        = the platforms its UI tests run on, straight from the UITests project's Xcode config
#                    (NOT subject to CI_PLATFORMS — absent for packages with no UITests project)
#   self-hosted-ci = which test kinds are pinned to the self-hosted runner: a subset of ["unit", "ui"].
#                    Optional; default ["ui"]. UI tests not listed run GitHub-hosted; unit tests not
#                    listed are routed by duration. Linux unit jobs always run on GitHub-hosted ubuntu
#                    (the self-hosted runner is macOS).
#   github-hosted-ci = ["unit"] pins the package's unit tests to GitHub-hosted runners. Optional.
#   extra_runner_labels = additional runner labels to require for this package's self-hosted jobs, on
#                    top of the base ["self-hosted", "macOS"]. Optional; default []. Emitted per job as
#                    `selfHostedLabels` for the workflow's `runs-on`.
#   uiParallelWorkers = how many simulator clones its UI tests are spread across. Optional; read by
#                    run-package-tests.sh, and here only to put a parallel UI job in the smoke set.
# The dir -> package map used for change detection is derived from each package's targets+tests.
#
# Usage:
#   affected-test-matrix.py <changed-files.txt>     # one path per line; or the literal __ALL__
#   git diff --name-only A B | affected-test-matrix.py
# The workflow always supplies SwiftPM `dump-package` JSON for the head revision, and for the base
# revision as well when Package.swift changed. A changed source or test file schedules its owning
# package. Set INCLUDE_TRANSITIVE_CONSUMERS below to True to also schedule every package consuming
# that target, transitively. Without the head graph the owner alone is scheduled in either mode.
#
# Only a manifest change the graph diff cannot classify runs the whole matrix; no lockfile is
# tracked (Package.resolved is ignored). Changes to the test workflow, the shared actions,
# the runner script or the Xcode scheme run a smoke set instead: one package per distinct
# configuration shape in packages.toml (platforms, UI tests, Linux targets, runner routing, parallel
# UI tests), which
# exercises every job variant without repeating it for every package. An unknown script under
# Scripts/ is an error until it is classified below, as a new target must be assigned to a package.
# The workflow temporarily passes --ignore-manifest-and-ci-changes to suspend selection from manifest
# and shared CI edits. Source/test selection and explicit __ALL__ runs remain enabled.
#
# The shared _All-<platform> test plans are for running everything in Xcode; no CI job uses them. Editing
# one schedules the packages whose test targets were added, removed or changed in it.
#
# Emits (to stdout, GITHUB_OUTPUT format):
#   matrix={"include":[{"package":"GroveAccount","platform":"macOS","selfHosted":false,"selfHostedLabels":"[...]"}, ...]}  # unit
#   ui_matrix={"include":[{"package":"GroveViews","platform":"iOS","selfHosted":true,"selfHostedLabels":"[...]"}, ...]}    # UI
#   has_jobs=true|false
#   has_ui_jobs=true|false
#   has_fhir_conformance=true|false
#   fhir_components=healthkit,providers,questionnaire,sensor
#   affected=GroveAccount,GroveViews
#   runner_note=<why Scripts/ci-job-durations.toml needs a refresh, or empty>
import argparse
import datetime
import heapq
import json
import os
import sys

# tomllib needs Python 3.11+; checking the version (rather than try-importing) also lets Pylance
# mark the rest of the file unreachable instead of flagging the import when an older interpreter is selected.
if sys.version_info < (3, 11):
    sys.exit("error: this script requires Python 3.11+ (uses tomllib)")

import tomllib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load_toml(path):
    with open(path, "rb") as file:
        return tomllib.load(file)


PKGS = load_toml(os.path.join(ROOT, "packages.toml"))

# dir (directly under Sources/ or Tests/) -> logical package, derived from each package's
# `targets` + `tests`. A change under Tests/<X>/UITests/... still routes via its <X> test dir.
def directory_to_package(packages):
    result = {}
    for package, info in packages.items():
        for directory in info.get("targets", []) + info.get("tests", []):
            result[directory] = package
    return result


DIR2PKG = directory_to_package(PKGS)

# Infrastructure every job shares; a change here is checked on the smoke set (see smoke_packages).
INFRASTRUCTURE_PREFIXES = (".github/actions/", ".swiftpm/")

# Declares one UI-test project per top-level table, keyed by logical package, so a change here can
# be diffed per table instead of fanning out into every package's tests.
UI_TEST_PROJECTS_PATH = "Tests/UITestProjects.toml"

# The test plans that span every package, diffed per test target for the same reason.
SHARED_TEST_PLAN_PREFIX = "Tests/TestPlans/_All-"

# Neither runs the FHIR conformance job. A new grove-fhir pin does, as it also edits validate-fhir-conformance.sh.
INFRASTRUCTURE_PATHS = {
    ".github/workflows/tests.yml",
    "Scripts/run-package-tests.sh",
}

# These scripts have their own static-analysis or deployment-floor checks. Editing them cannot alter
# a package's unit/UI behavior, so they should not fan out into the package test matrix.
NON_TEST_SCRIPT_PATHS = {
    "Scripts/APPLE15_RELEASES.md",
    "Scripts/affected-test-matrix.py",
    "Scripts/apple15-release.py",
    "Scripts/build-documentation.py",
    # The deleted shell entry points still appear in diffs against pre-migration branches.
    "Scripts/build-documentation.sh",
    "Scripts/build-floor.py",
    "Scripts/build-floor.sh",
    "Scripts/build_support.py",
    "Scripts/check-documentation-targets.py",
    "Scripts/check-gyb-output.sh",
    "Scripts/ci-dryrun.sh",
    # Durations only decide which runner a job uses, never what it tests.
    "Scripts/ci-job-durations.toml",
    "Scripts/cleanup-generated-artifacts.sh",
    "Scripts/documentation-screenshots.sh",
    "Scripts/generate-ui-test-projects.py",
    "Scripts/refresh-ci-durations.py",
    "Scripts/run-periphery.sh",
}

FHIR_VALIDATION_PATHS = {
    "Scripts/check-fhir-canonical-hygiene.sh",
    "Scripts/check-ig-example-containment.py",
    "Scripts/fetch-grove-fhir-release-packages.py",
    "Scripts/generate-grove-fhir-guide-example-fixtures.py",
    "Scripts/generate-grove-fhir-producer-manifest.py",
    "Scripts/generate-grove-fhir-semantic-vector-fixtures.py",
    "Scripts/generate-grove-fhir-static-invariants.py",
    "Scripts/generate-grove-fhir-swift-contract.py",
    "Scripts/grove_fhir_source_evidence.py",
    "Scripts/stage_grove_fhir_profile_assets.py",
    "Scripts/generate-grove-sensor-swift-contract.py",
    "Scripts/generate_grove_timezone_rules.py",
    "Scripts/generate_opaque_identifier_plans.py",
    "Scripts/validate-fhir-conformance.sh",
}
# The end-to-end validator is expensive, so its CI job runs only when one of these FHIR-producing or
# FHIR-consuming packages is affected (or when one of its scripts changes directly).
FHIR_PACKAGES = {
    "FHIRModelsExtensions",
    "GroveFHIR",
    "GroveHealthKitFHIR",
    "GroveQuestionnaire",
    "GroveSensorKit",
    "GroveSensorKitFHIR",
}

# Targets of those packages that only draw UI: no conformance lane emits anything from them.
FHIR_UI_DIRECTORIES = {"GroveQuestionnaireUI", "XCTGroveQuestionnaire"}

# Each producer validates only the implementation guides it implements; a shared model, generator or
# tooling change that names no producer validates every lane.
FHIR_COMPONENT_PACKAGES = {
    "healthkit": {"GroveHealthKitFHIR"},
    "questionnaire": {"GroveQuestionnaire"},
    "sensor": {"GroveSensorKit", "GroveSensorKitFHIR"},
}
# The provider converters are targets of the GroveFHIR package, whose other sources every producer shares, so their own
# directories select their lane.
FHIR_COMPONENT_DIRECTORIES = {"GroveProviderFHIR": "providers", "GroveProviderFHIRTests": "providers"}
ALL_FHIR_COMPONENTS = set(FHIR_COMPONENT_PACKAGES) | set(FHIR_COMPONENT_DIRECTORIES.values())

# TEMPORARY: source/test edits run only their owning packages' unit and UI tests. Set True to
# restore testing of all transitive consumers. Explicit full runs and manifest/infrastructure
# selection retain their own rules; an unclassified source/test directory still runs everything.
INCLUDE_TRANSITIVE_CONSUMERS = False

# TEMPORARY: limit UNIT-test scheduling to these platforms (macCatalyst/visionOS/tvOS excluded for
# now — remove from this tuple to restore). Linux runs on GitHub-hosted ubuntu.
CI_PLATFORMS = ("iOS", "macOS", "watchOS", "Linux")

# TEMPORARY: limit UI-test scheduling to these platforms. The full per-project set (from packages.toml
# `uiTests`) is iOS/iPadOS/visionOS; iPadOS + visionOS are disabled for now — add them back here to re-enable.
UI_PLATFORMS = ("iOS",)

# Recorded job durations and runner availability, regenerated by Scripts/refresh-ci-durations.py.
# Without the file every unpinned unit job stays GitHub-hosted.
JOB_DURATIONS_PATH = os.path.join(ROOT, "Scripts", "ci-job-durations.toml")
SELF_HOSTED, GITHUB_HOSTED = "self-hosted", "github-hosted"
FHIR_CONFORMANCE_JOB = "FHIR Output Conformance"
# Older durations make the matrix ask for a refresh.
STALE_DURATIONS_DAYS = 60


def unit_job_name(job):
    return f'{job["package"]} ({job["platform"]})'


def ui_job_name(job):
    return f'{job["package"]} UI ({job["platform"]})'


def load_job_durations():
    return load_toml(JOB_DURATIONS_PATH) if os.path.exists(JOB_DURATIONS_PATH) else None


def route_unit_jobs(floating, placed, durations):
    """Sets `selfHosted` on every floating unit job. The already placed jobs (UI tests, pinned unit
    tests, FHIR conformance) take each pool's runners first, longest job first. Then each floating job,
    longest first, goes to the pool whose earliest-free runner would finish it sooner; a tie stays
    GitHub-hosted. Returns one log line per floating job."""
    recorded = durations.get("minutes", {})
    default = durations.get("default_minutes", 12.0)
    speed = durations.get("self_hosted_speed", 1.0)
    slots = {pool: list(durations.get("slots", {}).get(pool, [])) for pool in (SELF_HOSTED, GITHUB_HOSTED)}
    if not slots[SELF_HOSTED]:
        return [f"{unit_job_name(job)}: {GITHUB_HOSTED} (no self-hosted slots recorded)" for job in floating]
    slots[GITHUB_HOSTED] = slots[GITHUB_HOSTED] or [0.0]
    for pool_slots in slots.values():
        heapq.heapify(pool_slots)

    def minutes(name, pool):
        entry = recorded.get(name, {})
        if pool in entry:
            return entry[pool]
        if SELF_HOSTED in entry:  # recorded only on the self-hosted runners
            return entry[SELF_HOSTED] / speed
        github_minutes = entry.get(GITHUB_HOSTED, default)
        return github_minutes * speed if pool == SELF_HOSTED else github_minutes

    for name, pool in sorted(placed, key=lambda item: (-minutes(*item), item[0])):
        heapq.heapreplace(slots[pool], slots[pool][0] + minutes(name, pool))
    log = []
    for job in sorted(floating, key=lambda job: (-minutes(unit_job_name(job), GITHUB_HOSTED), unit_job_name(job))):
        name = unit_job_name(job)
        finish = {pool: pool_slots[0] + minutes(name, pool) for pool, pool_slots in slots.items()}
        pool = SELF_HOSTED if finish[SELF_HOSTED] < finish[GITHUB_HOSTED] else GITHUB_HOSTED
        other = GITHUB_HOSTED if pool == SELF_HOSTED else SELF_HOSTED
        heapq.heapreplace(slots[pool], finish[pool])
        job["selfHosted"] = pool == SELF_HOSTED
        log.append(f"{name}: {pool}, done ~{finish[pool]:.0f} min (vs ~{finish[other]:.0f} on {other})")
    return log


def durations_note(durations, floating, today):
    """Why Scripts/ci-job-durations.toml needs a refresh, or "" when it does not."""
    problems = []
    generated = durations.get("generated")
    if isinstance(generated, datetime.date) and (today - generated).days > STALE_DURATIONS_DAYS:
        problems.append(f"recorded {(today - generated).days} days ago")
    missing = sorted(unit_job_name(job) for job in floating if unit_job_name(job) not in durations.get("minutes", {}))
    if missing:
        listed = ", ".join(missing[:5]) + (f" and {len(missing) - 5} more" if len(missing) > 5 else "")
        problems.append(f"no duration for {listed}")
    if not problems:
        return ""
    return (
        f"Scripts/ci-job-durations.toml: {'; '.join(problems)}. "
        "Refresh it as described in the docstring of Scripts/refresh-ci-durations.py."
    )


def smoke_packages(packages=None):
    """One package per distinct configuration shape: enough to exercise every job variant."""
    packages = packages or PKGS
    shapes = {}
    for name, info in packages.items():
        shape = (
            tuple(sorted(set(info["platforms"]) & set(CI_PLATFORMS))),
            tuple(sorted(set(info.get("uiTests", [])) & set(UI_PLATFORMS))),
            bool(info.get("linuxTargets")),
            tuple(sorted(info.get("self-hosted-ci", ["ui"]))),
            tuple(sorted(info.get("github-hosted-ci", []))),
            tuple(info.get("extra_runner_labels", [])),
            info.get("uiParallelWorkers", 1) > 1,
        )
        shapes.setdefault(shape, []).append(name)
    return {sorted(names, key=lambda name: (len(packages[name]["targets"]), name))[0] for names in shapes.values()}


def packages_consuming(directory, head_dump):
    """The packages owning the targets under `Sources/<directory>` or `Tests/<directory>` and every
    package consuming them, transitively. None when the graph does not know the directory."""
    targets = keyed(head_dump.get("targets", []))
    roots = {
        name for name, target in targets.items()
        if (target.get("path") or "").split("/")[1:2] == [directory] or name == directory
    }
    if not roots:
        return None
    reverse = {}
    for name, target in targets.items():
        for dependency in target_dependencies(target):
            reverse.setdefault(dependency, set()).add(name)
    reached, pending = set(roots), list(roots)
    while pending:
        for dependent in reverse.get(pending.pop(), set()):
            if dependent not in reached:
                reached.add(dependent)
                pending.append(dependent)
    return {package for package in (package_for_target(name, targets, [DIR2PKG]) for name in reached) if package}


def parse_args():
    parser = argparse.ArgumentParser()
    parser.add_argument("changed_files", nargs="?", default="-")
    parser.add_argument("--base-package-dump")
    parser.add_argument("--base-ui-test-projects")
    parser.add_argument("--base-test-plans", help="Directory with the base revision's Tests/TestPlans files.")
    parser.add_argument("--head-package-dump")
    parser.add_argument("--base-packages")
    parser.add_argument(
        "--ignore-manifest-and-ci-changes",
        action="store_true",
        help="Temporarily skip test selection caused by manifest and shared CI edits.",
    )
    parser.add_argument(
        "--fhir-only",
        action="store_true",
        help="Run every FHIR producer conformance lane without scheduling unit or UI jobs.",
    )
    return parser.parse_args()


def read_changed(path):
    if path == "-":
        return [line.strip() for line in sys.stdin if line.strip()]
    with open(path) as file:
        return [line.strip() for line in file if line.strip()]


def load_json(path):
    with open(path) as file:
        return json.load(file)


def normalized_identity(value):
    return "".join(character for character in value.lower() if character.isalnum())


def package_dependency_identity(dependency):
    for kind in ("sourceControl", "registry", "fileSystem"):
        entries = dependency.get(kind)
        if not entries:
            continue
        identity = entries[0].get("identity") if isinstance(entries[0], dict) else None
        if identity:
            return normalized_identity(identity)
    return None


def target_dependencies(target):
    dependencies = set()
    for dependency in target.get("dependencies", []):
        value = dependency.get("target") or dependency.get("byName")
        if value:
            dependencies.add(value[0])
    return dependencies


def external_package_dependencies(target):
    dependencies = set()
    for dependency in target.get("dependencies", []):
        value = dependency.get("product")
        if value and len(value) > 1 and value[1]:
            dependencies.add(normalized_identity(value[1]))
    return dependencies


def keyed(items):
    return {item["name"]: item for item in items}


def changed_keys(base, head):
    return {
        key
        for key in set(base) | set(head)
        if base.get(key) != head.get(key)
    }


class UnclassifiedTargetsError(ValueError):
    pass


def package_for_target(target_name, targets, directory_maps):
    target = targets.get(target_name, {})
    path = target.get("path", "")
    directory = None
    parts = path.split("/")
    if len(parts) >= 2 and parts[0] in ("Sources", "Tests"):
        directory = parts[1]
    candidates = [directory, target_name]
    for directory_map in directory_maps:
        for candidate in candidates:
            if candidate and candidate in directory_map:
                return directory_map[candidate]
    return None


def traits_by_name(dump):
    return {
        trait.get("name", ""): {**trait, "enabledTraits": sorted(trait.get("enabledTraits", []))}
        for trait in dump.get("traits", [])
    }


def changed_traits(base_dump, head_dump):
    """The traits whose definition or default state differs between the two manifests.

    A trait only gates the dependencies that name it, so a trait change reaches exactly the targets
    with such a dependency; toggling a trait in the `default` set counts as a change to that trait.
    """
    base, head = traits_by_name(base_dump), traits_by_name(head_dump)
    changed = {name for name in set(base) | set(head) if base.get(name) != head.get(name)}
    if "default" in changed:
        changed.discard("default")
        changed |= set(base.get("default", {}).get("enabledTraits", [])) ^ set(head.get("default", {}).get("enabledTraits", []))
    return changed


def dependency_traits(target):
    """The traits any of the target's dependencies is conditioned on."""
    traits = set()
    for dependency in target.get("dependencies", []):
        for value in dependency.values():
            condition = next((item for item in value if isinstance(item, dict)), None)
            traits.update((condition or {}).get("traits", []))
    return traits


def affected_by_manifest(base_dump, head_dump, base_packages):
    ignored_keys = {"dependencies", "packageKind", "products", "targets", "traits"}
    base_global = {key: value for key, value in base_dump.items() if key not in ignored_keys}
    head_global = {key: value for key, value in head_dump.items() if key not in ignored_keys}
    if base_global != head_global:
        changed = sorted(key for key in set(base_global) | set(head_global) if base_global.get(key) != head_global.get(key))
        sys.stderr.write(f"[affected-test-matrix] manifest: top-level keys changed ({', '.join(changed)}); running everything\n")
        return None

    base_targets = keyed(base_dump.get("targets", []))
    head_targets = keyed(head_dump.get("targets", []))
    changed_targets = changed_keys(base_targets, head_targets)

    base_products = keyed(base_dump.get("products", []))
    head_products = keyed(head_dump.get("products", []))
    for product_name in changed_keys(base_products, head_products):
        for product in (base_products.get(product_name), head_products.get(product_name)):
            if product:
                changed_targets.update(product.get("targets", []))

    def dependencies_by_identity(dump):
        result = {}
        unknown = []
        for dependency in dump.get("dependencies", []):
            identity = package_dependency_identity(dependency)
            if identity:
                result[identity] = dependency
            else:
                unknown.append(dependency)
        return result, unknown

    base_dependencies, base_unknown_dependencies = dependencies_by_identity(base_dump)
    head_dependencies, head_unknown_dependencies = dependencies_by_identity(head_dump)
    if base_unknown_dependencies != head_unknown_dependencies:
        sys.stderr.write("[affected-test-matrix] manifest: a dependency without an identity changed; running everything\n")
        return None
    changed_dependencies = changed_keys(base_dependencies, head_dependencies)
    if changed_dependencies:
        for name, target in {**base_targets, **head_targets}.items():
            if external_package_dependencies(target) & changed_dependencies:
                changed_targets.add(name)
    toggled_traits = changed_traits(base_dump, head_dump)
    if toggled_traits:
        for name, target in {**base_targets, **head_targets}.items():
            if dependency_traits(target) & toggled_traits:
                changed_targets.add(name)

    reverse_dependencies = {}
    for targets in (base_targets, head_targets):
        for name, target in targets.items():
            for dependency in target_dependencies(target):
                reverse_dependencies.setdefault(dependency, set()).add(name)

    affected_targets = set(changed_targets)
    pending = list(changed_targets)
    while pending:
        dependency = pending.pop()
        for dependent in reverse_dependencies.get(dependency, set()):
            if dependent not in affected_targets:
                affected_targets.add(dependent)
                pending.append(dependent)

    directory_maps = [DIR2PKG, directory_to_package(base_packages)]
    all_targets = {**base_targets, **head_targets}
    affected_packages = set()
    unclassified_targets = set()
    for target in affected_targets:
        package = package_for_target(target, all_targets, directory_maps)
        if package in PKGS:
            affected_packages.add(package)
        else:
            unclassified_targets.add(target)

    # A pre-existing unclassified helper may legitimately force the conservative full suite, but a
    # brand-new target must first be assigned to a logical package in packages.toml. Otherwise it
    # could silently disappear from the package-level test matrix.
    new_targets = set(head_targets) - set(base_targets)
    new_unclassified_targets = unclassified_targets & new_targets
    if new_unclassified_targets:
        names = ", ".join(sorted(new_unclassified_targets))
        raise UnclassifiedTargetsError(
            f"new Package.swift target(s) are not classified in packages.toml: {names}"
        )
    if unclassified_targets:
        names = ", ".join(sorted(unclassified_targets))
        sys.stderr.write(f"[affected-test-matrix] manifest: affected targets outside packages.toml ({names}); running everything\n")
        return None
    return affected_packages


def affected_by_ui_test_projects(base_projects):
    head_projects = load_toml(os.path.join(ROOT, UI_TEST_PROJECTS_PATH))
    changed_projects = {
        project
        for project in set(base_projects) | set(head_projects)
        if base_projects.get(project) != head_projects.get(project)
    }
    if any(project not in PKGS for project in changed_projects):
        return None
    return changed_projects


def affected_by_shared_test_plan(base_plan, head_plan):
    """The packages whose test targets differ between two versions of an _All-<platform> test plan, or None if the change is
    not limited to test targets that packages.toml knows."""
    base_targets, head_targets = (
        {entry["target"]["name"]: entry for entry in plan.get("testTargets", [])} for plan in (base_plan, head_plan)
    )
    if {**base_plan, "testTargets": None} != {**head_plan, "testTargets": None}:
        return None
    affected_packages = set()
    for name in changed_keys(base_targets, head_targets):
        if name in DIR2PKG:
            affected_packages.add(DIR2PKG[name])
        elif name in head_targets:
            return None
        # A removed test target that no package owns anymore has nothing left to test.
    return affected_packages


def affected_by_package_configuration(base_packages):
    changed_packages = {
        package
        for package in set(base_packages) | set(PKGS)
        if base_packages.get(package) != PKGS.get(package)
    }
    # A package removed from the configuration has nothing left to test.
    return {package for package in changed_packages if package in PKGS}


def fhir_components_for_packages(packages):
    return {
        component
        for component, component_packages in FHIR_COMPONENT_PACKAGES.items()
        if set(packages) & component_packages
    }


def is_ui_only(path):
    """Whether a file under Sources/ or Tests/ belongs to UI tests or to a target that only draws UI, so no FHIR output depends on it."""
    parts = path.split("/")
    return parts[1] in FHIR_UI_DIRECTORIES or (parts[0] == "Tests" and parts[2:3] == ["UITests"])


def is_fhir_validation_path(path):
    # Shared native profile generators all contribute to the conformance evidence.
    return path in FHIR_VALIDATION_PATHS or (
        path.startswith("Scripts/generate_grove_fhir_") and path.endswith(".py") and path.count("/") == 1
    )


def changes_shared_fhir(path):
    """Whether a change to `path` can affect every FHIR producer: a validation input, the manifests, or shared FHIR code."""
    if is_fhir_validation_path(path):
        return True
    if path in ("__ALL__", "packages.toml") or path.startswith(("Package.swift", "Package@")):
        return True
    parts = path.split("/")
    if len(parts) < 2 or parts[0] not in ("Sources", "Tests") or any(part.endswith(".docc") for part in parts):
        return False
    if is_ui_only(path):
        return False
    return DIR2PKG.get(parts[1]) in FHIR_PACKAGES - set().union(*FHIR_COMPONENT_PACKAGES.values())


def write_outputs(unit, ui, run_fhir_conformance, fhir_components, affected, runner_note=""):
    lines = [
        f'matrix={json.dumps({"include": unit})}',
        f'ui_matrix={json.dumps({"include": ui})}',
        f'has_jobs={"true" if unit else "false"}',
        f'has_ui_jobs={"true" if ui else "false"}',
        f'has_fhir_conformance={"true" if run_fhir_conformance else "false"}',
        f'fhir_components={",".join(sorted(fhir_components)) if fhir_components else "(none)"}',
        f'affected={",".join(sorted(affected)) if affected else "(none)"}',
        f"runner_note={runner_note}",
    ]
    sys.stdout.write("\n".join(lines) + "\n")


def main():
    args = parse_args()
    if args.fhir_only:
        write_outputs([], [], True, ALL_FHIR_COMPONENTS, set())
        sys.stderr.write(f"[affected-test-matrix] fhir_only=true fhir_components={sorted(ALL_FHIR_COMPONENTS)}\n")
        return
    changed = read_changed(args.changed_files)
    run_all = False
    run_fhir_conformance = False
    fhir_components = set()
    directory_components = set()
    directory_paths = set()
    affected = set()
    head_dump = load_json(args.head_package_dump) if args.head_package_dump else None
    for path in changed:
        is_manifest = path == "Package.swift" or path.startswith("Package@")
        is_infrastructure = path in INFRASTRUCTURE_PATHS or path.startswith(INFRASTRUCTURE_PREFIXES)
        if args.ignore_manifest_and_ci_changes and (is_manifest or is_infrastructure):
            continue
        if is_fhir_validation_path(path):
            affected.update(FHIR_PACKAGES & set(PKGS))
            run_fhir_conformance = True
            continue
        if is_infrastructure:
            affected.update(smoke_packages())
            continue
        if path in NON_TEST_SCRIPT_PATHS or path.startswith("Scripts/Tests/"):
            continue
        if path.startswith("Scripts/"):
            sys.exit(
                f"error: {path} is not classified in affected-test-matrix.py; "
                "add it to NON_TEST_SCRIPT_PATHS or INFRASTRUCTURE_PATHS"
            )
        if path.startswith(".github/"):
            # Other workflows validate their own configuration.
            continue
        if path == "__ALL__":
            run_all = True
            run_fhir_conformance = True
            fhir_components.update(ALL_FHIR_COMPONENTS)
            continue
        if is_manifest:
            # A version-specific manifest is evaluated like the main one: dump-package already picks
            # the manifest that applies to the toolchain running the tests.
            if not args.base_package_dump or not args.head_package_dump:
                run_all = True
                run_fhir_conformance = True
                continue
            try:
                manifest_affected = affected_by_manifest(
                    load_json(args.base_package_dump),
                    load_json(args.head_package_dump),
                    load_toml(args.base_packages) if args.base_packages else PKGS,
                )
            except UnclassifiedTargetsError as error:
                sys.exit(f"error: {error}")
            if manifest_affected is None:
                run_all = True
                run_fhir_conformance = True
                continue
            affected.update(manifest_affected)
            run_fhir_conformance |= bool(manifest_affected & FHIR_PACKAGES)
            fhir_components.update(fhir_components_for_packages(manifest_affected))
            continue
        if path == UI_TEST_PROJECTS_PATH:
            if not args.base_ui_test_projects:
                run_all = True
                continue
            projects_affected = affected_by_ui_test_projects(load_toml(args.base_ui_test_projects))
            if projects_affected is None:
                run_all = True
                run_fhir_conformance = True
                continue
            affected.update(projects_affected)
            continue
        if path == "packages.toml":
            if not args.base_packages:
                run_all = True
                run_fhir_conformance = True
                continue
            configuration_affected = affected_by_package_configuration(load_toml(args.base_packages))
            if configuration_affected is None:
                run_all = True
                run_fhir_conformance = True
                continue
            affected.update(configuration_affected)
            run_fhir_conformance |= bool(configuration_affected & FHIR_PACKAGES)
            fhir_components.update(fhir_components_for_packages(configuration_affected))
            continue
        if path.startswith(SHARED_TEST_PLAN_PREFIX):
            base_plan = os.path.join(args.base_test_plans, os.path.basename(path)) if args.base_test_plans else None
            head_plan = os.path.join(ROOT, path)
            # Without both versions (no base given, or a plan that was added or removed), everything runs.
            plans_affected = (
                affected_by_shared_test_plan(load_json(base_plan), load_json(head_plan))
                if base_plan and os.path.exists(base_plan) and os.path.exists(head_plan) else None
            )
            if plans_affected is None:
                run_all = True
                continue
            affected.update(plans_affected)
            continue
        if path.startswith("Tests/TestPlans/"):
            package = os.path.splitext(os.path.basename(path))[0]
            if package in PKGS:
                affected.add(package)
                run_fhir_conformance |= package in FHIR_PACKAGES
                fhir_components.update(fhir_components_for_packages({package}))
            else:
                # The plan of a package that packages.toml does not know.
                run_all = True
            continue
        parts = path.split("/")
        if len(parts) >= 2 and parts[0] in ("Sources", "Tests"):
            if parts[0] == "Sources" and any(part.endswith(".docc") for part in parts):
                continue
            packages = packages_consuming(parts[1], head_dump) if INCLUDE_TRANSITIVE_CONSUMERS and head_dump else None
            if packages is None:
                owner = DIR2PKG.get(parts[1])
                packages = {owner} if owner else None
            if packages is None:
                # Neither the graph nor packages.toml knows the directory: the same conservative answer
                # the manifest path gives for a target it cannot classify.
                sys.stderr.write(f"[affected-test-matrix] {parts[0]}/{parts[1]} is unknown; running everything\n")
                run_all = True
                run_fhir_conformance = True
                continue
            affected.update(packages)
            if is_ui_only(path):
                continue
            run_fhir_conformance |= bool(packages & FHIR_PACKAGES)
            if parts[1] in FHIR_COMPONENT_DIRECTORIES:
                directory_components.add(FHIR_COMPONENT_DIRECTORIES[parts[1]])
                directory_paths.add(path)
            fhir_components.update(fhir_components_for_packages(packages))
    # A shared validator, model or tooling change names no producer, so every lane validates, also next to a change to a
    # producer that is only a directory of the shared package.
    shared = any(changes_shared_fhir(path) for path in changed if path not in directory_paths)
    if run_fhir_conformance and not fhir_components and (shared or not directory_components):
        fhir_components.update(ALL_FHIR_COMPONENTS)
    fhir_components.update(directory_components)
    if run_all:
        affected = set(PKGS.keys())

    # `floating` unit jobs are routed by duration below; `placed` jobs already have their pool.
    unit, ui, floating, placed = [], [], [], []
    for pkg in sorted(affected):
        info = PKGS[pkg]
        # Test kinds pinned to the self-hosted runner: a subset of ["unit", "ui"], default ["ui"].
        self_hosted = info.get("self-hosted-ci", ["ui"])
        github_hosted = info.get("github-hosted-ci", [])
        if set(github_hosted) - {"unit"} or ("unit" in self_hosted and "unit" in github_hosted):
            sys.exit(f'error: {pkg} in packages.toml: github-hosted-ci may only be ["unit"], and not alongside a "unit" self-hosted-ci pin')
        # Self-hosted runner label set for this package: base labels + any package-specific extras,
        # emitted as a JSON string the workflow's `runs-on` reads via fromJson(matrix.selfHostedLabels).
        self_hosted_labels = json.dumps(["self-hosted", "macOS"] + list(info.get("extra_runner_labels", [])))
        for platform in info["platforms"]:
            if platform in CI_PLATFORMS:  # TEMPORARY unit-test platform limit (see CI_PLATFORMS above)
                # Linux unit jobs always use GitHub-hosted ubuntu (the self-hosted runner is macOS).
                job = {"package": pkg, "platform": platform,
                       "selfHosted": ("unit" in self_hosted) and platform != "Linux",
                       "selfHostedLabels": self_hosted_labels}
                unit.append(job)
                if platform == "Linux":
                    continue
                if "unit" in self_hosted or "unit" in github_hosted:
                    placed.append((unit_job_name(job), SELF_HOSTED if job["selfHosted"] else GITHUB_HOSTED))
                else:
                    floating.append(job)
        for platform in info.get("uiTests", []):  # UI tests: per-project platforms from packages.toml
            if platform not in UI_PLATFORMS:  # TEMPORARY UI-test platform limit (see UI_PLATFORMS above)
                continue
            job = {"package": pkg, "platform": platform, "selfHosted": "ui" in self_hosted,
                   "selfHostedLabels": self_hosted_labels}
            ui.append(job)
            placed.append((ui_job_name(job), SELF_HOSTED if job["selfHosted"] else GITHUB_HOSTED))
    if run_fhir_conformance:
        placed.append((FHIR_CONFORMANCE_JOB, GITHUB_HOSTED))

    durations = load_job_durations() if floating else None
    routing = route_unit_jobs(floating, placed, durations) if durations else []
    runner_note = durations_note(durations, floating, datetime.date.today()) if durations else ""

    write_outputs(unit, ui, run_fhir_conformance, fhir_components, affected, runner_note)
    sys.stderr.write(
        f"[affected-test-matrix] run_all={run_all} affected={sorted(affected)} "
        f"unit_jobs={len(unit)} ui_jobs={len(ui)} fhir_components={sorted(fhir_components)}\n"
    )
    for line in routing:
        sys.stderr.write(f"[affected-test-matrix] runner: {line}\n")
    if runner_note:
        sys.stderr.write(f"[affected-test-matrix] {runner_note}\n")

if __name__ == "__main__":
    main()

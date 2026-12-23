#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#

import contextlib
import datetime
import importlib.util
import io
import json
import pathlib
import re
import sys
import tempfile
import unittest
from unittest import mock


SCRIPT = pathlib.Path(__file__).parents[1] / "affected-test-matrix.py"
SPEC = importlib.util.spec_from_file_location("affected_test_matrix", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def target(name, dependencies=None, **values):
    return {
        "name": name,
        "dependencies": [{"target": [dependency, None]} for dependency in dependencies or []],
        **values,
    }


def external_product_target(name, package):
    return {"product": [name, package, None, None]}


def package_dependency(identity, upper_bound):
    return {
        "sourceControl": [
            {
                "identity": identity,
                "location": {"remote": [{"urlString": f"https://example.com/{identity}.git"}]},
                "productFilter": None,
                "requirement": {"range": [{"lowerBound": "1.0.0", "upperBound": upper_bound}]},
            }
        ]
    }


def package_dump(targets, products=None, dependencies=None, **values):
    return {
        "name": "Grove",
        "packageKind": {"root": ["/tmp/checkout"]},
        "targets": targets,
        "products": products or [],
        "dependencies": dependencies or [],
        **values,
    }


def run_selector(*changed_paths, extra_arguments=(), include_transitive_consumers=None):
    with tempfile.NamedTemporaryFile(mode="w") as changed_file:
        changed_file.write("\n".join(changed_paths) + "\n")
        changed_file.flush()
        original_argv = sys.argv
        sys.argv = [str(SCRIPT), changed_file.name, *extra_arguments]
        output = io.StringIO()
        selection_mode = (
            contextlib.nullcontext()
            if include_transitive_consumers is None
            else mock.patch.object(MODULE, "INCLUDE_TRANSITIVE_CONSUMERS", include_transitive_consumers)
        )
        try:
            with selection_mode, contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
                MODULE.main()
        finally:
            sys.argv = original_argv
    return dict(line.split("=", 1) for line in output.getvalue().splitlines())


class AffectedManifestTests(unittest.TestCase):
    def test_changed_target_includes_transitive_dependents(self):
        base = package_dump([
            target("GroveFoundation", settings=[]),
            target("Grove", ["GroveFoundation"]),
            target("GroveTests", ["Grove"]),
        ])
        head = package_dump([
            target("GroveFoundation", settings=[{"swift": "changed"}]),
            target("Grove", ["GroveFoundation"]),
            target("GroveTests", ["Grove"]),
        ])

        affected = MODULE.affected_by_manifest(base, head, MODULE.PKGS)

        self.assertEqual(affected, {"Grove", "GroveFoundation"})

    def test_new_product_and_target_are_mapped_to_their_package(self):
        base = package_dump([target("GroveHealthKitFHIR")])
        head = package_dump(
            [
                target("GroveHealthKitFHIR"),
                target("GroveFHIRContract"),
            ],
            products=[{"name": "GroveFHIRContract", "targets": ["GroveFHIRContract"]}],
        )

        affected = MODULE.affected_by_manifest(base, head, MODULE.PKGS)

        self.assertEqual(affected, {"GroveFHIR"})

    def test_new_unclassified_target_fails_instead_of_silently_disappearing(self):
        base = package_dump([])
        head = package_dump([target("UnclassifiedTarget")])

        with self.assertRaisesRegex(
            MODULE.UnclassifiedTargetsError,
            "UnclassifiedTarget",
        ):
            MODULE.affected_by_manifest(base, head, MODULE.PKGS)

    def test_trait_order_is_not_a_manifest_change(self):
        base = package_dump([target("GroveChat")], traits=[
            {"name": "default", "enabledTraits": ["Textual", "MLX", "DSTU2"]},
            {"name": "MLX", "enabledTraits": []},
        ])
        head = package_dump([target("GroveChat")], traits=[
            {"name": "MLX", "enabledTraits": []},
            {"name": "default", "enabledTraits": ["DSTU2", "Textual", "MLX"]},
        ])

        self.assertEqual(MODULE.affected_by_manifest(base, head, MODULE.PKGS), set())

    def test_a_toggled_trait_reaches_the_targets_it_gates(self):
        gated = target("GroveChat", path="Sources/GroveChat")
        gated["dependencies"] = [{"product": ["Textual", "textual", None, {"platformNames": [], "traits": ["Textual"]}]}]
        untouched = target("GroveAccount", path="Sources/GroveAccount")
        base = package_dump([gated, untouched], traits=[{"name": "default", "enabledTraits": ["Textual"]}])
        head = package_dump([gated, untouched], traits=[{"name": "default", "enabledTraits": []}])

        self.assertEqual(MODULE.affected_by_manifest(base, head, MODULE.PKGS), {"GroveChat"})

    def test_global_manifest_change_falls_back_to_every_package(self):
        base = package_dump([], platforms=[{"platformName": "ios", "version": "15.0"}])
        head = package_dump([], platforms=[{"platformName": "ios", "version": "18.0"}])

        self.assertIsNone(MODULE.affected_by_manifest(base, head, MODULE.PKGS))

    def test_external_dependency_change_follows_target_dependents(self):
        macro = target("GroveAccountMacros")
        macro["dependencies"] = [external_product_target("SwiftSyntaxMacros", "swift-syntax")]
        targets = [
            macro,
            target("GroveAccount", ["GroveAccountMacros"]),
            target("GroveAccountTests", ["GroveAccount"]),
        ]
        base = package_dump(targets, dependencies=[package_dependency("swift-syntax", "2.0.0")])
        head = package_dump(targets, dependencies=[package_dependency("swift-syntax", "3.0.0")])

        affected = MODULE.affected_by_manifest(base, head, MODULE.PKGS)

        self.assertEqual(affected, {"GroveAccount"})


class FHIRConformanceSelectionTests(unittest.TestCase):
    def test_validator_script_runs_only_fhir_packages_and_every_conformance_lane(self):
        result = run_selector("Scripts/validate-fhir-conformance.sh")

        self.assertEqual(result["has_fhir_conformance"], "true")
        self.assertEqual(set(result["fhir_components"].split(",")), MODULE.ALL_FHIR_COMPONENTS)
        self.assertEqual(set(result["affected"].split(",")), MODULE.FHIR_PACKAGES & set(MODULE.PKGS))

    def test_contract_generator_runs_every_conformance_lane(self):
        for path in sorted(MODULE.FHIR_VALIDATION_PATHS):
            with self.subTest(path=path):
                result = run_selector(path)

                self.assertEqual(result["has_fhir_conformance"], "true")
                self.assertEqual(set(result["fhir_components"].split(",")), MODULE.ALL_FHIR_COMPONENTS)

    def test_a_producer_change_selects_only_its_lane(self):
        for path, component in (
            ("Sources/GroveHealthKitFHIR/HealthKitFHIRExporter.swift", "healthkit"),
            ("Sources/GroveQuestionnaire/Model/Questionnaire.swift", "questionnaire"),
            ("Sources/GroveSensorKitFHIR/SensorKitConverter.swift", "sensor"),
            ("Sources/GroveProviderFHIR/OuraConversion.swift", "providers"),
            ("Tests/GroveProviderFHIRTests/OuraFHIRTests.swift", "providers"),
        ):
            with self.subTest(path=path):
                result = run_selector(path)

                self.assertEqual(result["has_fhir_conformance"], "true")
                self.assertEqual(result["fhir_components"], component)

    def test_a_provider_change_next_to_a_shared_one_selects_every_lane(self):
        # The provider converters live in the shared GroveFHIR package, so their change must not narrow a shared one.
        provider = "Sources/GroveProviderFHIR/OuraConversion.swift"
        for shared in ("Sources/GroveFHIRContract/ExchangeGraph.swift", "Scripts/validate-fhir-conformance.sh"):
            with self.subTest(shared=shared):
                self.assertEqual(set(run_selector(provider, shared)["fhir_components"].split(",")), MODULE.ALL_FHIR_COMPONENTS)
        both = run_selector(provider, "Sources/GroveHealthKitFHIR/HealthKitFHIRExporter.swift")
        self.assertEqual(both["fhir_components"], "healthkit,providers")
        documented = run_selector(provider, "Sources/GroveProviderFHIR/GroveProviderFHIR.docc/GroveProviderFHIR.md")
        self.assertEqual(documented["fhir_components"], "providers")

    def test_a_ui_only_change_runs_the_package_tests_without_conformance(self):
        for path, package in (
            ("Sources/GroveQuestionnaireUI/UI/QuestionnaireSheet.swift", "GroveQuestionnaire"),
            ("Sources/XCTGroveQuestionnaire/QuestionnaireNavigator.swift", "GroveQuestionnaire"),
            ("Tests/GroveQuestionnaireTests/UITests/TestAppUITests/QuestionKindTests.swift", "GroveQuestionnaire"),
            ("Tests/GroveFHIRTests/UITests/TestApp/TestApp.swift", "GroveFHIR"),
        ):
            with self.subTest(path=path):
                result = run_selector(path)
                self.assertEqual(result["affected"], package)
                self.assertEqual(result["has_ui_jobs"], "true")
                self.assertEqual(result["has_fhir_conformance"], "false")
                self.assertEqual(result["fhir_components"], "(none)")

    def test_a_ui_change_next_to_a_producer_change_keeps_the_producers_lane(self):
        ui = ("Sources/GroveQuestionnaireUI/UI/QuestionnaireSheet.swift", "Tests/GroveFHIRTests/UITests/TestApp/TestApp.swift")
        for producer, component in (
            ("Sources/GroveQuestionnaireFHIR/Response+ToFHIR.swift", "questionnaire"),
            ("Tests/GroveQuestionnaireTests/ConformanceFixtureTests.swift", "questionnaire"),
            ("Sources/GroveProviderFHIR/OuraConversion.swift", "providers"),
        ):
            for paths in ((*ui, producer), (producer, *ui)):
                with self.subTest(paths=paths):
                    result = run_selector(*paths)
                    self.assertEqual(result["has_fhir_conformance"], "true")
                    self.assertEqual(result["fhir_components"], component)

    def test_every_component_has_its_guides_in_the_workflow_and_the_script(self):
        root = SCRIPT.parents[1]
        workflow = (root / ".github/workflows/tests.yml").read_text()
        script = (root / "Scripts/validate-fhir-conformance.sh").read_text()
        for component in MODULE.ALL_FHIR_COMPONENTS:
            with self.subTest(component=component):
                names = re.search(rf"^    {component}\)\s+TEST_PACKAGE=.*GUIDE_NAMES=\(([^)]*)\)", script, re.MULTILINE)
                built = re.search(rf"^\s+{component}\) (add_guide .*?);;", workflow, re.MULTILINE)
                self.assertIsNotNone(names)
                self.assertIsNotNone(built)
                guides = names.group(1).split()
                self.assertEqual(re.findall(r"add_guide ([\w-]+)", built.group(1)), guides)
                for guide in guides:
                    self.assertEqual(workflow.count(f".fhir/grove-fhir/{guide}/output/package.tgz"), 2, guide)
                    self.assertIn(f"'.fhir/grove-fhir/{guide}/**'", workflow)

    def test_explicit_all_selects_every_conformance_lane(self):
        result = run_selector("__ALL__")

        self.assertEqual(set(result["affected"].split(",")), set(MODULE.PKGS))
        self.assertEqual(set(result["fhir_components"].split(",")), MODULE.ALL_FHIR_COMPONENTS)
        self.assertEqual(result["has_openapi_preprocessor"], "true")

    def test_fhir_only_schedules_every_conformance_lane_and_no_package_jobs(self):
        result = run_selector(
            "Sources/GroveHealthKitFHIR/HealthKitFHIRExporter.swift",
            extra_arguments=("--fhir-only",),
        )

        self.assertEqual(json.loads(result["matrix"]), {"include": []})
        self.assertEqual(json.loads(result["ui_matrix"]), {"include": []})
        self.assertEqual(result["has_jobs"], "false")
        self.assertEqual(result["has_ui_jobs"], "false")
        self.assertEqual(result["has_fhir_conformance"], "true")
        self.assertEqual(result["fhir_components"], "healthkit,providers,questionnaire,sensor")
        self.assertEqual(result["affected"], "(none)")

    def test_fhir_workflow_builds_each_selected_guide_set_once(self):
        workflow = (SCRIPT.parents[1] / ".github/workflows/tests.yml").read_text()
        build_step = workflow.split("- name: Build active implementation guides", 1)[1].split(
            "- name: Validate resources emitted by Grove",
            1,
        )[0]

        self.assertIn("add_guide()", build_step)
        self.assertEqual(build_step.count("./Scripts/build-guides.sh"), 1)

    def test_guide_cache_key_includes_the_resolved_contract_revision(self):
        workflow = (SCRIPT.parents[1] / ".github/workflows/tests.yml").read_text()
        cache_key_step = workflow.split("- name: Choose where the implementation guides come from", 1)[1].split(
            "- name: Restore built implementation guides",
            1,
        )[0]

        self.assertIn("RESOLVED_GROVE_FHIR_SHA", cache_key_step)

    def test_a_release_tag_skips_the_guide_build_and_its_cache(self):
        workflow = (SCRIPT.parents[1] / ".github/workflows/tests.yml").read_text()

        self.assertIn("GUIDE_SOURCE=release", workflow)
        for step in ["Restore built", "Build active", "Save built"]:
            condition = workflow.split(f"- name: {step} implementation guides\n", 1)[1].split("\n", 1)[0]
            self.assertIn("env.GROVE_FHIR_GUIDE_SOURCE != 'release'", condition)

    def test_runner_script_runs_the_smoke_set_without_conformance(self):
        result = run_selector("Scripts/run-package-tests.sh")

        self.assertEqual(result["has_fhir_conformance"], "false")
        self.assertEqual(result["fhir_components"], "(none)")
        self.assertEqual(set(result["affected"].split(",")), MODULE.smoke_packages())


class InfrastructureSelectionTests(unittest.TestCase):
    def test_source_directory_outside_every_package_runs_full_matrix(self):
        with contextlib.redirect_stderr(io.StringIO()):
            result = run_selector("Sources/NotAPackage/File.swift")

        self.assertEqual(result["has_jobs"], "true")
        self.assertEqual(set(result["affected"].split(",")), set(MODULE.PKGS))
        self.assertEqual(result["has_fhir_conformance"], "true")

    def test_the_openapi_preprocessor_is_tested_only_by_its_own_job(self):
        result = run_selector("Tools/OpenAPIPreprocessor/Package.swift")

        self.assertEqual(result["has_openapi_preprocessor"], "true")
        self.assertEqual(result["has_jobs"], "false")
        self.assertEqual(result["has_fhir_conformance"], "false")
        self.assertEqual(run_selector("Sources/Grove/Grove.swift")["has_openapi_preprocessor"], "false")

    def test_documentation_content_does_not_run_package_tests(self):
        result = run_selector("Sources/Grove/Grove.docc/GettingStarted.md")

        self.assertEqual(result["has_jobs"], "false")
        self.assertEqual(result["has_ui_jobs"], "false")
        self.assertEqual(result["affected"], "(none)")

    def test_classified_non_test_script_does_not_run_package_tests(self):
        result = run_selector("Scripts/build-documentation.py", "Scripts/build-floor.py",
                              "Scripts/build_support.py", "Scripts/build-documentation.sh",
                              "Scripts/build-floor.sh", "Scripts/apple15-release.py",
                              "Scripts/APPLE15_RELEASES.md", ".github/workflows/apple15-release.yml")

        self.assertEqual(result["has_jobs"], "false")
        self.assertEqual(result["affected"], "(none)")

    def test_tests_workflow_runs_the_smoke_set_without_conformance(self):
        result = run_selector(".github/workflows/tests.yml")

        self.assertEqual(set(result["affected"].split(",")), MODULE.smoke_packages())
        self.assertEqual(result["has_fhir_conformance"], "false")
        self.assertEqual(result["fhir_components"], "(none)")

    def test_smoke_set_covers_every_configuration_shape_once(self):
        smoke = MODULE.smoke_packages()
        shapes = {
            (tuple(sorted(info["platforms"])), tuple(sorted(info.get("uiTests", []))), bool(info.get("linuxTargets")),
             tuple(sorted(info.get("self-hosted-ci", ["ui"]))), tuple(sorted(info.get("github-hosted-ci", []))),
             tuple(info.get("extra_runner_labels", [])), info.get("uiParallelWorkers", 1) > 1)
            for name, info in MODULE.PKGS.items() if name in smoke
        }
        self.assertEqual(len(shapes), len(smoke))
        self.assertLess(len(smoke) * 2, len(MODULE.PKGS))

    def test_shared_local_action_runs_the_smoke_set(self):
        result = run_selector(".github/actions/setup/action.yml")

        self.assertEqual(set(result["affected"].split(",")), MODULE.smoke_packages())

    def test_unknown_script_must_be_classified(self):
        with self.assertRaises(SystemExit):
            run_selector("Scripts/new-build-tool.sh")

    def test_version_specific_manifest_is_treated_as_the_manifest(self):
        result = run_selector("Package@swift-6.1.swift")

        self.assertEqual(set(result["affected"].split(",")), set(MODULE.PKGS))
        self.assertEqual(result["has_fhir_conformance"], "true")
        self.assertEqual(set(result["fhir_components"].split(",")), MODULE.ALL_FHIR_COMPONENTS)


class SharedTestPlanSelectionTests(unittest.TestCase):
    """The _All-<platform> test plans are diffed per test target, so a targeted change stays targeted."""

    PLAN = "Tests/TestPlans/_All-iOS.xctestplan"
    HEAD = json.loads((pathlib.Path(MODULE.ROOT) / PLAN).read_text())

    def run_with_base(self, base_plan):
        with tempfile.TemporaryDirectory() as base_directory:
            (pathlib.Path(base_directory) / pathlib.Path(self.PLAN).name).write_text(json.dumps(base_plan))
            return run_selector(self.PLAN, extra_arguments=("--base-test-plans", base_directory))

    def head_without(self, *names):
        remaining = [entry for entry in self.HEAD["testTargets"] if entry["target"]["name"] not in names]
        self.assertEqual(len(remaining), len(self.HEAD["testTargets"]) - len(names))
        return {**self.HEAD, "testTargets": remaining}

    def entry(self, name, **values):
        return {"target": {"containerPath": "container:", "identifier": name, "name": name}, **values}

    def assert_runs_everything(self, result):
        self.assertEqual(set(result["affected"].split(",")), set(MODULE.PKGS))
        self.assertEqual(result["has_fhir_conformance"], "false")

    def test_an_added_test_target_affects_only_its_package(self):
        result = self.run_with_base(self.head_without("GroveLegacyIdentifiersTests"))

        self.assertEqual(result["affected"], "GroveLegacyIdentifiers")
        self.assertEqual(result["has_fhir_conformance"], "false")

    def test_a_removed_test_target_affects_the_package_that_still_owns_it(self):
        # ThreadLocalTests stands in for a target that the head plan no longer lists.
        head = self.head_without("ThreadLocalTests")
        self.assertEqual(MODULE.affected_by_shared_test_plan(self.HEAD, head), {"ThreadLocal"})

    def test_a_removed_test_target_without_an_owner_affects_nothing(self):
        base = {**self.HEAD, "testTargets": [*self.HEAD["testTargets"], self.entry("GroveRemovedTests")]}

        self.assertEqual(self.run_with_base(base)["affected"], "(none)")

    def test_changed_options_of_a_test_target_affect_only_its_package(self):
        base = self.head_without("ThreadLocalTests")
        base["testTargets"].append(self.entry("ThreadLocalTests", skippedTests=["ThreadLocalTests"]))

        self.assertEqual(self.run_with_base(base)["affected"], "ThreadLocal")

    def test_reordered_test_targets_affect_nothing(self):
        base = {**self.HEAD, "testTargets": self.HEAD["testTargets"][::-1]}

        self.assertEqual(self.run_with_base(base)["affected"], "(none)")

    def test_an_added_test_target_without_an_owner_stays_conservative(self):
        head = {**self.HEAD, "testTargets": [*self.HEAD["testTargets"], self.entry("GroveUnownedTests")]}

        self.assertIsNone(MODULE.affected_by_shared_test_plan(self.HEAD, head))

    def test_changed_plan_options_stay_conservative(self):
        self.assert_runs_everything(self.run_with_base({**self.HEAD, "defaultOptions": {"codeCoverage": True}}))

    def test_without_a_base_version_stays_conservative(self):
        self.assert_runs_everything(run_selector(self.PLAN))
        with tempfile.TemporaryDirectory() as empty_directory:
            self.assert_runs_everything(run_selector(self.PLAN, extra_arguments=("--base-test-plans", empty_directory)))

    def test_a_removed_plan_stays_conservative(self):
        with tempfile.TemporaryDirectory() as base_directory:
            plan = "_All-removed.xctestplan"
            (pathlib.Path(base_directory) / plan).write_text(json.dumps(self.HEAD))
            self.assert_runs_everything(run_selector(f"Tests/TestPlans/{plan}", extra_arguments=("--base-test-plans", base_directory)))


class UITestProjectsSelectionTests(unittest.TestCase):
    """The UI-test project manifest is diffed per table, so a targeted change stays targeted."""

    HEAD = pathlib.Path(MODULE.ROOT) / MODULE.UI_TEST_PROJECTS_PATH

    def run_with_base(self, base_content):
        with tempfile.NamedTemporaryFile(mode="w", suffix=".toml") as base_file:
            base_file.write(base_content)
            base_file.flush()
            return run_selector(
                MODULE.UI_TEST_PROJECTS_PATH,
                extra_arguments=("--base-ui-test-projects", base_file.name),
            )

    def test_without_a_base_version_stays_conservative(self):
        result = run_selector(MODULE.UI_TEST_PROJECTS_PATH)

        self.assertEqual(set(result["affected"].split(",")), set(MODULE.PKGS))

    def test_a_changed_table_affects_only_its_package(self):
        base = self.HEAD.read_text().replace("[GroveLLM]", "[GroveLLM]\nremoved_marker = true", 1)
        self.assertNotEqual(base, self.HEAD.read_text())

        result = self.run_with_base(base)

        self.assertEqual(result["affected"], "GroveLLM")

    def test_an_untouched_manifest_affects_nothing(self):
        result = self.run_with_base(self.HEAD.read_text())

        self.assertEqual(result["affected"], "(none)")

    def test_an_unclassified_table_stays_conservative(self):
        base = self.HEAD.read_text() + '\n[NotAPackage]\napp_products = ["Grove"]\n'

        result = self.run_with_base(base)

        self.assertEqual(set(result["affected"].split(",")), set(MODULE.PKGS))


class SourceChangeSelectionTests(unittest.TestCase):
    """The source selection toggle controls both unit and UI consumer jobs."""

    def run_with_head(self, *changed_paths, head, include_transitive_consumers=None):
        with tempfile.NamedTemporaryFile(mode="w", suffix=".json") as head_file:
            head_file.write(json.dumps(head))
            head_file.flush()
            return run_selector(
                *changed_paths,
                extra_arguments=("--head-package-dump", head_file.name),
                include_transitive_consumers=include_transitive_consumers,
            )

    def test_source_changes_include_consumers_only_when_enabled(self):
        head = package_dump([
            target("GroveFoundation", path="Sources/GroveFoundation"),
            target("GroveChat", ["GroveFoundation"], path="Sources/GroveChat"),
            target("GroveLLM", ["GroveChat"], path="Sources/GroveLLM"),
            target("GroveHealthKitFHIR", ["GroveFoundation"], path="Sources/GroveHealthKitFHIR"),
            target("GroveAccount", path="Sources/GroveAccount"),
        ])
        for enabled, expected in (
            (False, {"GroveFoundation"}),
            (True, {"GroveFoundation", "GroveChat", "GroveLLM", "GroveHealthKitFHIR"}),
        ):
            with self.subTest(include_transitive_consumers=enabled):
                result = self.run_with_head(
                    "Sources/GroveFoundation/LocalPreferences/LocalPreferenceKey.swift",
                    head=head, include_transitive_consumers=enabled,
                )

                self.assertEqual(set(result["affected"].split(",")), expected)
                for matrix in ("matrix", "ui_matrix"):
                    self.assertEqual({job["package"] for job in json.loads(result[matrix])["include"]}, expected)
                self.assertEqual(result["has_fhir_conformance"], "true" if enabled else "false")

    def test_multiple_changed_source_and_test_targets_select_their_owners_when_consumers_are_disabled(self):
        head = package_dump([
            target("GroveLocalization", path="Sources/GroveLocalization"),
            target("GroveFoundationTests", path="Tests/GroveFoundationTests"),
            target("GroveAccountTests", path="Tests/GroveAccountTests"),
            target("GroveLLMOpenAI", ["GroveLocalization"], path="Sources/GroveLLMOpenAI"),
            target("GroveViews", ["GroveLocalization"], path="Sources/GroveViews"),
        ])
        result = self.run_with_head(
            "Sources/GroveLocalization/Localization.swift",
            "Tests/GroveFoundationTests/LocalPreferenceTests.swift",
            "Tests/GroveAccountTests/AccountTests.swift",
            "Sources/GroveLLMOpenAI/Client.swift",
            head=head, include_transitive_consumers=False,
        )

        expected = {"GroveFoundation", "GroveAccount", "GroveLLM"}
        self.assertEqual(set(result["affected"].split(",")), expected)
        for matrix in ("matrix", "ui_matrix"):
            self.assertEqual({job["package"] for job in json.loads(result[matrix])["include"]}, expected)

    def test_a_shared_module_without_an_owner_uses_full_fallback_unless_consumers_are_enabled(self):
        head = package_dump([
            target("GroveUnownedModule", path="Sources/GroveUnownedModule"),
            target("GroveFoundation", ["GroveUnownedModule"], path="Sources/GroveFoundation"),
            target("GroveChat", ["GroveFoundation"], path="Sources/GroveChat"),
        ])
        for enabled in (False, True):
            with self.subTest(include_transitive_consumers=enabled):
                result = self.run_with_head(
                    "Sources/GroveUnownedModule/Module.swift",
                    head=head, include_transitive_consumers=enabled,
                )

                if enabled:
                    expected = {"GroveFoundation", "GroveChat"}
                    self.assertEqual(set(result["affected"].split(",")), expected)
                    for matrix in ("matrix", "ui_matrix"):
                        self.assertEqual({job["package"] for job in json.loads(result[matrix])["include"]}, expected)
                else:
                    self.assertEqual(result, run_selector("__ALL__"))

    def test_legacy_identifiers_schedule_only_their_own_package(self):
        result = run_selector("Sources/GroveLegacyIdentifiers/LegacyStorage.swift")

        self.assertEqual(result["affected"], "GroveLegacyIdentifiers")
        self.assertEqual(result["has_ui_jobs"], "false")
        self.assertEqual(result["has_fhir_conformance"], "false")

    def test_shared_target_schedules_its_consumers_and_no_more(self):
        """A target every package does not consume must not schedule every package."""
        dump = {
            "targets": [
                {"name": "Vault", "dependencies": []},
                {"name": "GroveViews", "dependencies": [{"target": ["Vault"]}]},
                {"name": "GroveChat", "dependencies": [{"target": ["GroveViews"]}]},
                {"name": "GroveBluetooth", "dependencies": []},
            ]
        }
        packages = MODULE.packages_consuming("Vault", dump)
        self.assertIn("GroveViews", packages)
        self.assertIn("GroveChat", packages)
        self.assertNotIn("GroveBluetooth", packages)

    def test_target_absent_from_the_graph_refuses_to_answer(self):
        self.assertIsNone(MODULE.packages_consuming("NotInGraph", {"targets": []}))

    def test_without_the_head_graph_only_the_owner_is_scheduled(self):
        for enabled in (False, True):
            with self.subTest(include_transitive_consumers=enabled):
                result = run_selector("Sources/GroveChat/ChatView.swift", include_transitive_consumers=enabled)

                self.assertEqual(result["affected"], "GroveChat")


class IgnoredSharedChangeTests(unittest.TestCase):
    ARGUMENTS = ("--ignore-manifest-and-ci-changes",)

    def test_shared_changes_alone_do_not_schedule_tests_when_ignored(self):
        paths = (
            "Package.swift",
            "Package@swift-6.1.swift",
            ".github/actions/setup/action.yml",
            ".swiftpm/xcode/xcshareddata/xcschemes/Grove.xcscheme",
            ".github/workflows/tests.yml",
            "Scripts/run-package-tests.sh",
        )
        for path in paths:
            with self.subTest(path=path):
                result = run_selector(path, extra_arguments=self.ARGUMENTS)

                self.assertEqual(result["affected"], "(none)")
                self.assertEqual(json.loads(result["matrix"])["include"], [])
                self.assertEqual(json.loads(result["ui_matrix"])["include"], [])
                self.assertEqual(result["has_fhir_conformance"], "false")
                self.assertEqual(result["fhir_components"], "(none)")

    def test_a_new_grove_fhir_pin_runs_every_conformance_lane_when_shared_changes_are_ignored(self):
        # test_grove_fhir_pin.py keeps the workflow's ref and the script's pin the same, so a new pin edits both.
        result = run_selector(".github/workflows/tests.yml", "Scripts/validate-fhir-conformance.sh", extra_arguments=self.ARGUMENTS)

        self.assertEqual(result["has_fhir_conformance"], "true")
        self.assertEqual(set(result["fhir_components"].split(",")), MODULE.ALL_FHIR_COMPONENTS)

    def test_source_selection_toggle_applies_when_shared_changes_are_ignored(self):
        head = package_dump([
            target("GroveChat", path="Sources/GroveChat"),
            target("GroveLLM", ["GroveChat"], path="Sources/GroveLLM"),
            target("GroveAccount", path="Sources/GroveAccount"),
            target("GroveAccountTests", ["GroveAccount"], path="Tests/GroveAccountTests"),
        ])
        with tempfile.NamedTemporaryFile(mode="w", suffix=".json") as head_file:
            head_file.write(json.dumps(head))
            head_file.flush()
            for enabled in (False, True):
                for path, expected in (
                    ("Sources/GroveChat/ChatView.swift", {"GroveChat", "GroveLLM"} if enabled else {"GroveChat"}),
                    ("Tests/GroveAccountTests/AccountTests.swift", {"GroveAccount"}),
                ):
                    with self.subTest(path=path, include_transitive_consumers=enabled):
                        result = run_selector(
                            "Package.swift", ".github/workflows/tests.yml", path,
                            extra_arguments=(*self.ARGUMENTS, "--head-package-dump", head_file.name),
                            include_transitive_consumers=enabled,
                        )

                        self.assertEqual(set(result["affected"].split(",")), expected)
                        for matrix in ("matrix", "ui_matrix"):
                            self.assertEqual(
                                {job["package"] for job in json.loads(result[matrix])["include"]}, expected,
                            )

    def test_explicit_full_run_overrides_ignored_shared_changes(self):
        expected = run_selector("__ALL__")
        for enabled in (False, True):
            with self.subTest(include_transitive_consumers=enabled):
                result = run_selector(
                    "__ALL__", "Package.swift", extra_arguments=self.ARGUMENTS,
                    include_transitive_consumers=enabled,
                )

                self.assertEqual(result, expected)
                self.assertEqual(set(result["affected"].split(",")), set(MODULE.PKGS))
                self.assertEqual(result["has_fhir_conformance"], "true")

    def test_package_configuration_changes_remain_package_specific(self):
        head = pathlib.Path(MODULE.ROOT, "packages.toml").read_text()
        base = head.replace("[GroveLLM]", "[GroveLLM]\nremoved_marker = true", 1)
        self.assertNotEqual(base, head)
        with tempfile.NamedTemporaryFile(mode="w", suffix=".toml") as base_file:
            base_file.write(base)
            base_file.flush()
            result = run_selector(
                "packages.toml",
                extra_arguments=(*self.ARGUMENTS, "--base-packages", base_file.name),
            )

        self.assertEqual(result["affected"], "GroveLLM")


class RunnerRoutingTests(unittest.TestCase):
    def test_self_hosted_unit_and_ui_jobs_use_base_and_package_labels(self):
        result = run_selector("__ALL__")
        for matrix in ("matrix", "ui_matrix"):
            with self.subTest(matrix=matrix):
                jobs = [job for job in json.loads(result[matrix])["include"] if job["selfHosted"]]
                self.assertTrue(jobs, "The routing assertion must cover emitted self-hosted jobs")
                for job in jobs:
                    with self.subTest(package=job["package"], platform=job["platform"]):
                        labels = json.loads(job["selfHostedLabels"])
                        self.assertEqual(
                            labels,
                            ["self-hosted", "macOS"] + list(MODULE.PKGS[job["package"]].get("extra_runner_labels", [])),
                        )

    def test_runtime_assertions_uses_standard_self_hosted_runners(self):
        result = run_selector("Sources/RuntimeAssertions/Assertions.swift")
        jobs = json.loads(result["matrix"])["include"]

        self.assertTrue(jobs)
        for job in jobs:
            self.assertEqual(job["package"], "RuntimeAssertions")
            self.assertTrue(job["selfHosted"])
            self.assertEqual(json.loads(job["selfHostedLabels"]), ["self-hosted", "macOS"])

    def test_linux_jobs_remain_github_hosted(self):
        result = run_selector("__ALL__")
        linux_jobs = [job for job in json.loads(result["matrix"])["include"] if job["platform"] == "Linux"]

        self.assertTrue(linux_jobs)
        self.assertTrue(all(not job["selfHosted"] for job in linux_jobs))

    def test_unpinned_unit_jobs_remain_github_hosted_without_durations(self):
        with mock.patch.object(MODULE, "JOB_DURATIONS_PATH", "/nonexistent/ci-job-durations.toml"):
            result = run_selector("__ALL__")
        jobs = json.loads(result["matrix"])["include"]

        self.assertEqual(
            {job["package"] for job in jobs if job["selfHosted"]},
            {package for package, info in MODULE.PKGS.items() if "unit" in info.get("self-hosted-ci", [])},
        )
        self.assertEqual(result["runner_note"], "")

    def test_unpinned_unit_jobs_follow_recorded_durations(self):
        durations = {"slots": {"self-hosted": [0.0] * 8, "github-hosted": [60.0]}, "minutes": {}}
        with durations_file(durations):
            result = run_selector("Sources/GroveFHIR/File.swift")
        jobs = {job["platform"]: job for job in json.loads(result["matrix"])["include"]}

        self.assertTrue(jobs["iOS"]["selfHosted"])
        self.assertTrue(jobs["macOS"]["selfHosted"])
        self.assertFalse(jobs["Linux"]["selfHosted"])

    def test_github_hosted_pin_keeps_unit_jobs_github_hosted(self):
        durations = {"slots": {"self-hosted": [0.0] * 8, "github-hosted": [60.0]}, "minutes": {}}
        pinned = {**MODULE.PKGS["GroveFHIR"], "github-hosted-ci": ["unit"]}
        with durations_file(durations), mock.patch.dict(MODULE.PKGS, {"GroveFHIR": pinned}):
            result = run_selector("Sources/GroveFHIR/File.swift")

        self.assertTrue(all(not job["selfHosted"] for job in json.loads(result["matrix"])["include"]))

    def test_conflicting_unit_pins_are_rejected(self):
        conflicting = {**MODULE.PKGS["GroveFHIR"], "self-hosted-ci": ["unit", "ui"], "github-hosted-ci": ["unit"]}
        with mock.patch.dict(MODULE.PKGS, {"GroveFHIR": conflicting}), self.assertRaises(SystemExit):
            run_selector("Sources/GroveFHIR/File.swift")

    def test_committed_durations_are_well_formed(self):
        durations = MODULE.load_job_durations()

        self.assertIsNotNone(durations)
        self.assertIsInstance(durations["generated"], datetime.date)
        for pool in (MODULE.SELF_HOSTED, MODULE.GITHUB_HOSTED):
            self.assertTrue(durations["slots"][pool], pool)
            self.assertTrue(all(isinstance(minutes, float) for minutes in durations["slots"][pool]))
        for name, pools in durations["minutes"].items():
            with self.subTest(job=name):
                self.assertTrue(pools)
                self.assertLessEqual(set(pools), {MODULE.SELF_HOSTED, MODULE.GITHUB_HOSTED})


def unit_job(package, platform="iOS"):
    return {"package": package, "platform": platform, "selfHosted": False}


@contextlib.contextmanager
def durations_file(durations):
    lines = [f'generated = {datetime.date.today().isoformat()}', "[slots]"]
    lines += [f'{pool} = {json.dumps(slots)}' for pool, slots in durations["slots"].items()]
    lines.append("[minutes]")
    lines += [
        f'{json.dumps(name)} = {{ {", ".join(f"{pool} = {value}" for pool, value in pools.items())} }}'
        for name, pools in durations["minutes"].items()
    ]
    with tempfile.NamedTemporaryFile(mode="w", suffix=".toml") as file:
        file.write("\n".join(lines) + "\n")
        file.flush()
        with mock.patch.object(MODULE, "JOB_DURATIONS_PATH", file.name):
            yield


class DurationRoutingTests(unittest.TestCase):
    def test_each_job_goes_to_the_pool_that_finishes_it_first(self):
        durations = {
            "slots": {"self-hosted": [0.0], "github-hosted": [10.0]},
            "minutes": {"Long (iOS)": {"github-hosted": 30.0}, "Short (iOS)": {"github-hosted": 5.0}},
        }
        long_job, short_job = unit_job("Long"), unit_job("Short")

        MODULE.route_unit_jobs([short_job, long_job], [], durations)

        # Long first: Macs finish at 30, GitHub at 40. Short then: Macs at 35, GitHub at 15.
        self.assertTrue(long_job["selfHosted"])
        self.assertFalse(short_job["selfHosted"])

    def test_placed_jobs_occupy_runners_first(self):
        durations = {
            "slots": {"self-hosted": [0.0], "github-hosted": [10.0]},
            "minutes": {"App UI (iOS)": {"self-hosted": 50.0}, "App (iOS)": {"github-hosted": 20.0}},
        }
        job = unit_job("App")

        MODULE.route_unit_jobs([job], [("App UI (iOS)", MODULE.SELF_HOSTED)], durations)

        self.assertFalse(job["selfHosted"])

    def test_a_tie_stays_github_hosted(self):
        durations = {"slots": {"self-hosted": [5.0], "github-hosted": [5.0]}, "minutes": {}}
        job = unit_job("App")

        MODULE.route_unit_jobs([job], [], durations)

        self.assertFalse(job["selfHosted"])

    def test_unrecorded_pool_scales_by_speed_and_default(self):
        durations = {
            "slots": {"self-hosted": [10.0], "github-hosted": [0.0]},
            "self_hosted_speed": 0.5,
            "default_minutes": 30.0,
            "minutes": {"Known (iOS)": {"github-hosted": 30.0}},
        }
        known, unknown = unit_job("Known"), unit_job("Unknown", "macOS")

        log = MODULE.route_unit_jobs([known, unknown], [], durations)

        # Known: Macs 10 + 15, GitHub 0 + 30. Unknown: Macs 25 + 15, GitHub 0 + 30.
        self.assertTrue(known["selfHosted"])
        self.assertFalse(unknown["selfHosted"])
        self.assertEqual(log[0], "Known (iOS): self-hosted, done ~25 min (vs ~30 on github-hosted)")

    def test_without_self_hosted_slots_every_job_stays_github_hosted(self):
        job = unit_job("App")

        MODULE.route_unit_jobs([job], [], {"slots": {"github-hosted": [60.0]}, "minutes": {}})

        self.assertFalse(job["selfHosted"])

    def test_note_asks_for_a_refresh_when_stale_or_incomplete(self):
        today = datetime.date(2026, 12, 31)
        recorded = {"generated": datetime.date(2026, 12, 1), "minutes": {"Known (iOS)": {"github-hosted": 1.0}}}
        stale = {**recorded, "generated": datetime.date(2026, 10, 1)}

        self.assertEqual(MODULE.durations_note(recorded, [unit_job("Known")], today), "")
        self.assertIn("recorded 91 days ago", MODULE.durations_note(stale, [unit_job("Known")], today))
        note = MODULE.durations_note(recorded, [unit_job(f"New{index}") for index in range(7)], today)
        self.assertIn("no duration for New0 (iOS), New1 (iOS), New2 (iOS), New3 (iOS), New4 (iOS) and 2 more", note)
        self.assertIn("Scripts/refresh-ci-durations.py", note)


if __name__ == "__main__":
    unittest.main()

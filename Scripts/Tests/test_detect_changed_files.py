#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#

import os
import pathlib
import subprocess
import tempfile
import unittest

from test_affected_test_matrix import run_selector


SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "detect-changed-files.sh"
LEGACY = "Sources/ResearchKitOnFHIR/Legacy.swift"
LAYER = "Sources/GroveFHIRContract/Layer"


class ChangedFilesTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.repository = pathlib.Path(directory.name)
        self.git("init", "--bare", "--quiet", "--initial-branch=main")
        self.git("symbolic-ref", "HEAD", "refs/heads/checkout")

    def git(self, *args, data=None):
        return subprocess.run(
            ["git", *args], cwd=self.repository, input=data,
            text=True, capture_output=True, check=True,
        ).stdout.strip()

    def commit(self, files, *parents):
        # Fixture objects are created in a disposable bare repository using a fixed identity.
        self.git("read-tree", "--empty")
        for path, content in files.items():
            blob = self.git("hash-object", "-w", "--stdin", data=content)
            self.git("update-index", "--add", "--cacheinfo", f"100644,{blob},{path}")
        tree = self.git("write-tree")
        parent_lines = "".join(f"parent {parent}\n" for parent in parents)
        identity = "Fixture <fixture@example.invalid> 1700000000 +0000"
        return self.git(
            "hash-object", "-t", "commit", "-w", "--stdin",
            data=f"tree {tree}\n{parent_lines}author {identity}\ncommitter {identity}\n\nfixture\n",
        )

    def detect(self, checkout, base="", head="", **overrides):
        self.git("update-ref", "HEAD", checkout)
        output = self.repository / "output"
        output.write_text("")
        env = dict(os.environ, GITHUB_OUTPUT=str(output), GITHUB_EVENT_NAME="pull_request",
                   GITHUB_REF="refs/pull/232/merge", GITHUB_SHA=checkout,
                   GROVE_CI_PR_BASE_SHA=base, GROVE_CI_PR_HEAD_SHA=head,
                   GROVE_CI_STACK_PRESENT="false", GROVE_CI_STACK_POSITION="",
                   GROVE_CI_STACK_BASE_REF="", GROVE_CI_STACK_BASE_SHA="",
                   GROVE_CI_DEFAULT_BRANCH="main",
                   GROVE_CI_BEFORE_SHA="", GROVE_CI_RUN_ALL="false")
        env.update(overrides)
        result = subprocess.run(["bash", str(SCRIPT)], cwd=self.repository, env=env,
                                text=True, capture_output=True, check=True)
        return (
            (self.repository / "changed.txt").read_text().splitlines(),
            dict(line.split("=", 1) for line in output.read_text().splitlines()),
            result.stdout,
        )

    @staticmethod
    def stack_environment(base, position, ref="main"):
        return {
            "GROVE_CI_STACK_PRESENT": "true",
            "GROVE_CI_STACK_BASE_SHA": base,
            "GROVE_CI_STACK_POSITION": str(position),
            "GROVE_CI_STACK_BASE_REF": ref,
        }

    def assert_broad(self, result):
        self.assert_selection(result, "", ["__ALL__"])
        self.assertIn("::warning::", result[2])

    def assert_selection(self, result, base, paths, manifest=False, packages=False, ui=False):
        changed, flags, _ = result
        self.assertEqual(set(changed), set(paths))
        self.assertEqual(flags, {
            "base_sha": base, "manifest_changed": str(manifest).lower(),
            "packages_changed": str(packages).lower(),
            "ui_test_projects_changed": str(ui).lower(),
        })

    def test_ordinary_pr_and_resolution_only_files(self):
        base = self.commit({"Package.swift": "before"})
        files = {"Package.swift": "after", "packages.toml": "changed",
                 "Tests/UITestProjects.toml": "changed"}
        head = self.commit(files, base)
        merge = self.commit({**files, "Sources/GroveFHIRContract/Resolution.swift": "resolved"}, base, head)
        self.assert_selection(self.detect(merge, base, head), base,
                              [*files, "Sources/GroveFHIRContract/Resolution.swift"],
                              manifest=True, packages=True, ui=True)

    def test_three_stack_layers_exclude_trunk_and_predecessors(self):
        root_files = {LEGACY: "old", "Package.swift": "old"}
        root = self.commit(root_files)
        trunk_files = {"Package.swift": "updated", "packages.toml": "trunk"}
        trunk = self.commit(trunk_files, root)
        later_trunk = self.commit({**trunk_files, "trunk-only": "later"}, trunk)
        self.git("update-ref", "refs/remotes/origin/main", later_trunk)
        raw_parent, merge_parent = root, trunk
        for layer in range(1, 4):
            with self.subTest(layer=layer):
                path = f"{LAYER}{layer}.swift"
                root_files[path] = trunk_files[path] = str(layer)
                head = self.commit(root_files, raw_parent)
                merge = self.commit(trunk_files, merge_parent, head)
                base = trunk if layer == 1 else raw_parent
                env = self.stack_environment(root, layer)
                result = self.detect(merge, base, head, **env)
                self.assert_selection(result, merge_parent, [path])
                if layer == 1:
                    # The event may still name the stack's original trunk SHA.
                    self.assert_selection(self.detect(merge, root, head, **env), trunk, [path])
                else:
                    self.assert_broad(self.detect(merge, base, head))
                raw_parent, merge_parent = head, merge

    def test_unverified_merge_falls_back(self):
        base = self.commit({"base": "base"})
        head = self.commit({"head": "head"}, base)
        other = self.commit({"other": "other"})
        merge = self.commit({"head": "head"}, base, head)
        octopus = self.commit({"head": "head"}, base, head, other)
        missing = "a" * 40
        missing_parent = self.commit({"head": "head"}, missing, head)
        cases = [
            (merge, base, other, {}),
            (merge, other, head, {}),
            (merge, missing, head, {}),
            (merge, base, missing, {}),
            (merge, base, head, {"GITHUB_SHA": head}),
            (merge, base, head, {"GITHUB_REF": "refs/heads/topic"}),
            (merge, base, head, {"GROVE_CI_STACK_BASE_SHA": other}),
            (merge, base, head, {"GROVE_CI_STACK_BASE_SHA": missing}),
            (head, base, head, {}),
            (octopus, base, head, {}),
            (missing_parent, base, head, {}),
        ]
        for checkout, event_base, event_head, overrides in cases:
            with self.subTest(checkout=checkout, base=event_base, head=event_head, overrides=overrides):
                result = self.detect(checkout, event_base, event_head, **overrides)
                self.assert_broad(result)

    def test_ordinary_pr_rejects_unexpected_descendant_and_contained_head(self):
        base = self.commit({"base": "base"})
        head = self.commit({"head": "head"}, base)
        descendant = self.commit({"unexpected": "hidden"}, base)
        merge = self.commit({"head": "head"}, descendant, head)
        self.assert_broad(self.detect(merge, base, head))

        containing_base = self.commit({"head": "head", "base": "new"}, head)
        redundant = self.commit({"head": "head", "base": "new"}, containing_base, head)
        self.assert_broad(self.detect(redundant, containing_base, head))

    def test_stack_rejects_wrong_predecessor_position_and_trunk(self):
        root = self.commit({"root": "root"})
        trunk = self.commit({"root": "root", "trunk": "trunk"}, root)
        first = self.commit({"first": "layer"}, root)
        second = self.commit({"first": "layer", "second": "layer"}, first)
        first_merge = self.commit({"trunk": "trunk", "first": "layer"}, trunk, first)
        merge = self.commit({"trunk": "trunk", "first": "layer", "second": "layer"}, first_merge, second)
        self.git("update-ref", "refs/remotes/origin/main", trunk)
        env = self.stack_environment(root, 2)
        self.assert_selection(self.detect(merge, first, second, **env), first_merge, ["second"])

        # A descendant of the event base is insufficient evidence of the immediate predecessor.
        wrong_raw = self.commit({"first": "layer", "unverified": "path"}, first)
        wrong_first_merge = self.commit({"trunk": "trunk", "unverified": "path"}, trunk, wrong_raw)
        wrong_merge = self.commit({"trunk": "trunk", "second": "layer"}, wrong_first_merge, second)
        self.assert_broad(self.detect(wrong_merge, first, second, **env))

        for change in (
            {"GROVE_CI_STACK_POSITION": "1"}, {"GROVE_CI_STACK_POSITION": "3"},
            {"GROVE_CI_STACK_POSITION": ""}, {"GROVE_CI_STACK_POSITION": "0"},
            {"GROVE_CI_STACK_POSITION": "99999999999999999999"},
            {"GROVE_CI_STACK_BASE_REF": ""}, {"GROVE_CI_STACK_BASE_REF": "missing"},
            {"GROVE_CI_STACK_BASE_REF": "main~1"}, {"GROVE_CI_STACK_BASE_SHA": ""},
            {"GROVE_CI_STACK_BASE_SHA": first}, {"GROVE_CI_STACK_BASE_SHA": "a" * 40},
            {"GROVE_CI_STACK_PRESENT": "false"}, {"GROVE_CI_STACK_PRESENT": ""},
        ):
            with self.subTest(change=change):
                self.assert_broad(self.detect(merge, first, second, **(env | change)))

        # The claimed trunk must be on the first-parent history of the named remote ref.
        unrelated = self.commit({"other": "tip"})
        side_merge = self.commit({"other": "tip", "trunk": "trunk"}, unrelated, trunk)
        self.git("update-ref", "refs/remotes/origin/other", side_merge)
        self.assert_broad(self.detect(merge, first, second, **self.stack_environment(root, 2, ref="other")))
        self.git("symbolic-ref", "refs/remotes/origin/alias", "refs/remotes/origin/main")
        self.assert_broad(self.detect(merge, first, second, **self.stack_environment(root, 2, ref="alias")))

    def test_stack_rejects_overstated_position_and_contained_head(self):
        root = self.commit({"root": "root"})
        trunk_contribution = self.commit({"contribution": "on trunk"}, root)
        trunk = self.commit({"contribution": "on trunk", "trunk": "merged"}, root, trunk_contribution)
        self.git("update-ref", "refs/remotes/origin/main", trunk)
        head = self.commit({"contribution": "on trunk", "current": "layer"}, trunk_contribution)
        merge = self.commit({"contribution": "on trunk", "trunk": "merged", "current": "layer"}, trunk, head)
        # The actual trunk is itself a merge and its second parent matches the supplied base.
        # It still cannot be counted as an unmerged predecessor.
        self.assert_broad(self.detect(merge, trunk_contribution, head, **self.stack_environment(root, 2)))
        self.assert_selection(self.detect(merge, trunk, head, **self.stack_environment(root, 1)), trunk, ["current"])
        self.assert_broad(self.detect(merge, trunk_contribution, head, **self.stack_environment(root, 1)))

        first = self.commit({"first": "layer"}, root)
        second = self.commit({"first": "layer", "second": "layer"}, first)
        containing_trunk = self.commit({"first": "layer", "second": "layer", "trunk": "already merged"}, second)
        self.git("update-ref", "refs/remotes/origin/main", containing_trunk)
        predecessor = self.commit({"first": "layer", "second": "layer"}, containing_trunk, first)
        redundant = self.commit({"first": "layer", "second": "layer"}, predecessor, second)
        self.assert_broad(self.detect(redundant, first, second, **self.stack_environment(root, 2)))

    def test_stack_rejects_unrelated_earlier_raw_head(self):
        root = self.commit({"root": "root"})
        trunk = self.commit({"trunk": "trunk"}, root)
        first = self.commit({"first": "layer"}, root)
        second = self.commit({"second": "layer"}, first)
        third = self.commit({"third": "layer"}, second)
        unrelated = self.commit({"unrelated": "raw"}, root)
        wrong_first_merge = self.commit({"unverified": "path"}, trunk, unrelated)
        second_merge = self.commit({"second": "layer"}, wrong_first_merge, second)
        third_merge = self.commit({"third": "layer"}, second_merge, third)
        self.git("update-ref", "refs/remotes/origin/main", trunk)
        self.assert_broad(self.detect(third_merge, second, third, **self.stack_environment(root, 3)))

    def test_shallow_history_cannot_prove_non_ancestry(self):
        root = self.commit({"root": "root"})
        base = self.commit({"base": "base"}, root)
        head = self.commit({"head": "head"}, root)
        merge = self.commit({"head": "head"}, base, head)
        self.assert_selection(self.detect(merge, base, head), base, ["base", "head"])
        (self.repository / "shallow").write_text(f"{base}\n")
        self.assert_broad(self.detect(merge, base, head))

    def test_run_all_and_fhir_only(self):
        checkout = self.commit({"Package.swift": "fixture"})
        result = self.detect(checkout, GROVE_CI_RUN_ALL="true")
        self.assert_selection(result, "", ["__ALL__"])
        all_jobs = run_selector(*result[0], extra_arguments=("--ignore-manifest-and-ci-changes",))
        self.assertEqual(all_jobs["has_jobs"], "true")
        self.assertEqual(all_jobs["has_ui_jobs"], "true")
        fhir_only = run_selector(*result[0], extra_arguments=("--fhir-only",))
        self.assertEqual(fhir_only["has_jobs"], "false")
        self.assertEqual(fhir_only["has_ui_jobs"], "false")
        self.assertEqual(fhir_only["has_fhir_conformance"], "true")

    def test_workflow_wires_same_baseline_to_graph_and_selector(self):
        workflow = (SCRIPT.parents[1] / ".github/workflows/tests.yml").read_text()
        self.assertIn("run: bash Scripts/detect-changed-files.sh", workflow)
        for key, field in (
            ("POSITION", "position"), ("BASE_REF", "base.ref"), ("BASE_SHA", "base.sha")
        ):
            self.assertIn(f"GROVE_CI_STACK_{key}: ${{{{ github.event.pull_request.stack.{field} }}}}", workflow)
        self.assertIn("GROVE_CI_STACK_PRESENT: ${{ github.event.pull_request.stack != null }}", workflow)
        self.assertIn("BASE_SHA: ${{ steps.changes.outputs.base_sha }}", workflow)
        self.assertIn('git worktree add --detach "$BASE_WORKTREE" "$BASE_SHA"', workflow)
        self.assertIn("ARGS+=(--fhir-only)", workflow)
        result = run_selector("Scripts/detect-changed-files.sh",
                              extra_arguments=("--ignore-manifest-and-ci-changes",))
        self.assertEqual(result["has_fhir_conformance"], "true")

    def test_non_pr_pushes_and_dispatch(self):
        root = self.commit({"root": "root"})
        trunk = self.commit({"root": "root", "Package.swift": "trunk"}, root)
        branch = self.commit({"root": "root", "topic": "topic"}, root)
        self.git("update-ref", "refs/heads/main", trunk)
        self.git("remote", "add", "origin", str(self.repository))
        self.assert_selection(self.detect(branch, GITHUB_EVENT_NAME="push",
                                          GITHUB_REF="refs/heads/topic"), root, ["topic"])
        self.assert_selection(self.detect(trunk, GITHUB_EVENT_NAME="push", GITHUB_REF="refs/heads/main",
                                          GROVE_CI_BEFORE_SHA=root), root, ["Package.swift"], manifest=True)
        for before in ("", "0" * 40, "a" * 40):
            self.assert_selection(self.detect(trunk, GITHUB_EVENT_NAME="push",
                                              GITHUB_REF="refs/heads/main", GROVE_CI_BEFORE_SHA=before),
                                  "", ["__ALL__"])
        self.assert_selection(self.detect(trunk, GITHUB_EVENT_NAME="workflow_dispatch",
                                          GITHUB_REF="refs/heads/main"), "", ["__ALL__"])

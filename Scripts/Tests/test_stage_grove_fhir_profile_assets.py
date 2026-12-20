# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

import io
import json
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parents[1]))
import stage_grove_fhir_profile_assets as staging


PROFILE = staging.profile
GUIDE = "org.grovealliance.fhir.mobile"
CORE = "hl7.fhir.r4.core"


def write_json(path, value):
    path.write_text(json.dumps(value), encoding="utf-8")
    return PROFILE.digest(path.read_bytes())


def write_archive(path, files):
    with tarfile.open(path, "w:gz") as archive:
        for name, value in files.items():
            raw = json.dumps(value).encode()
            member = tarfile.TarInfo(name)
            member.size = len(raw)
            archive.addfile(member, io.BytesIO(raw))
    return PROFILE.digest(path.read_bytes())


def synthetic_device_version_catalog():
    mobile = PROFILE.GROVE + "mobile/StructureDefinition/"
    concepts = {code: {"display": "Synthetic " + code, "status": "verified"}
                for code in ("531974", "531975", "531976")}
    projection = [[PROFILE.MDC_SYSTEM, code, concepts[code]["display"]] for code in sorted(concepts)]
    return {
        "schemaVersion": 0, "system": PROFILE.MDC_SYSTEM, "concepts": concepts,
        "deviceVersion": {
            "r4Path": "Device.version.type.coding", "edition": "synthetic-edition", "language": "en",
            "producerRequiresVersion": True, "versionlessDisplayCheck": "exact-match-only",
            "profiles": {
                mobile + "grove-recording-device": {"role": "recording-device", "slices": {
                    "hardwareVersion": "531974", "softwareVersion": "531975", "firmwareVersion": "531976"}},
                mobile + "grove-application-device": {"role": "application", "slices": {"applicationVersion": "531975"}},
                PROFILE.GROVE + "healthkit/StructureDefinition/healthkit-application-device": {
                    "role": "application", "slices": {"applicationVersion": "531975"}},
            },
            "source": {"version": "synthetic-source",
                       "projectionSHA256": PROFILE.digest(PROFILE.canonical_json(projection).encode())},
        },
    }


class StageProfileAssetsTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.guides = self.root / "guides"
        self.guides.mkdir()
        self.evidence = self.root / "external-evidence"
        self.bootstrap = self.root / "external-bootstrap"
        self.output = self.root / "staged"
        self.manifest_path = self.root / "manifest.json"
        self.evidence.mkdir()
        self.bootstrap.mkdir()
        version = PROFILE.VERSION
        self.guide_name = f"{GUIDE}-{version}.tgz"
        self.core_name = f"{CORE}-4.0.1.tgz"
        self.machine_name = f"grove-fhir-machine-contracts-{version}.tar.gz"
        self.provenance_name = f"build-provenance-{version}.json"
        self.release_name = f"release-manifest-{version}.json"
        core_hash = write_archive(self.bootstrap / self.core_name, {
            "package/package.json": {"name": CORE, "version": "4.0.1", "dependencies": {}},
        })
        self.guide_hash = write_archive(self.evidence / self.guide_name, {
            "package/package.json": {"name": GUIDE, "version": version, "dependencies": {CORE: "4.0.1"}},
            "package/StructureDefinition-example.json": {"resourceType": "StructureDefinition", "url": "https://example.org/test"},
        })
        machine_hash = write_archive(self.evidence / self.machine_name, {
            "catalog/measurement-catalog.json": {}, "catalog/profile-claims.json": {"observationAdapterClaim": {}},
            "catalog/healthkit-adapter.json": {}, "catalog/providers-adapter.json": {},
            PROFILE.MDC_CATALOG: synthetic_device_version_catalog(),
            "catalog/exchange-protocol.json": {},
        })
        release_hash = write_json(self.evidence / self.release_name, {
            "releaseVersion": version, "fhirVersion": "4.0.1", "guides": [{"packageId": GUIDE, "directDependencies": []}],
        })
        provenance_hash = write_json(self.evidence / self.provenance_name, {
            "sourceRevision": PROFILE.REVISION, "releaseVersion": version, "releaseManifestSha256": release_hash,
            "packages": [{"packageId": GUIDE, "sha256": self.guide_hash}],
            "machineContracts": {"archive": self.machine_name, "archiveSha256": machine_hash},
        })
        self.guide_file = f"mobile-{version}.tgz"
        manifest_hash = write_json(self.manifest_path, {
            "contractRevision": PROFILE.REVISION, "guideSnapshot": {"packageVersion": version},
            "bootstrap": [{"file": self.core_name, "sha256": core_hash}],
            "guides": [{"file": self.guide_file, "sha256": self.guide_hash, "packageId": GUIDE}],
        })
        # This unrelated file is in the input artifact but outside the public profile closure.
        (self.evidence / "unlisted-canary.tgz").write_bytes(b"not a package")
        (self.bootstrap / "unlisted-canary.tgz").write_bytes(b"not a package")
        self.sums = {self.guide_name: self.guide_hash, self.machine_name: machine_hash,
                     self.release_name: release_hash, self.provenance_name: provenance_hash,
                     "unlisted-canary.tgz": PROFILE.digest(b"not a package")}
        self.write_sums()
        patcher = patch.multiple(PROFILE, VALIDATOR_MANIFEST_SHA=manifest_hash, PROVENANCE_SHA=provenance_hash,
                                 SOURCE_EVIDENCE_SHA=None)
        patcher.start()
        self.addCleanup(patcher.stop)
        patcher = patch.object(staging, "verify_guides_checkout")
        patcher.start()
        self.addCleanup(patcher.stop)
        self.installed = []
        patcher = patch.object(staging, "install_package", side_effect=self.install)
        patcher.start()
        self.addCleanup(patcher.stop)

    def write_sums(self):
        (self.evidence / "SHA256SUMS").write_text("".join(f"{digest}  {name}\n" for name, digest in self.sums.items()), encoding="utf-8")

    def install(self, _guides, cache, archive):
        self.installed.append(archive.name)
        with tarfile.open(archive, "r:gz") as package:
            metadata = json.load(package.extractfile("package/package.json"))
            root = cache / PROFILE.package_key(metadata)
            for entry in package:
                if entry.isfile():
                    target = root / entry.name
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(package.extractfile(entry).read())

    def run_stage(self):
        staging.stage(self.guides, self.evidence, self.manifest_path, self.bootstrap, self.output)

    def assert_rejected(self, pattern):
        with self.assertRaisesRegex((ValueError, OSError), pattern):
            self.run_stage()
        self.assertFalse(self.output.exists())
        self.assertEqual(self.installed, [])

    def test_stages_public_subset_and_verifies_cache(self):
        self.run_stage()
        receipt = json.loads((self.output / "receipt.json").read_text())
        self.assertEqual((receipt["packageCount"], receipt["guideCount"], receipt["closureCount"]), (2, 1, 2))
        assets = self.output / "validator-assets"
        self.assertEqual((assets / "manifest.json").read_bytes(), self.manifest_path.read_bytes())
        self.assertEqual((assets / "packages" / self.guide_file).read_bytes(), (self.evidence / self.guide_name).read_bytes())
        self.assertEqual((assets / "packages" / self.core_name).read_bytes(), (self.bootstrap / self.core_name).read_bytes())
        self.assertEqual(set(self.installed), {self.core_name, self.guide_file})
        self.assertEqual(set(p.name for p in (assets / "packages").iterdir()), set(self.installed))
        self.assertEqual(set(p.name for p in (self.output / "guide-evidence").iterdir()),
                         {"SHA256SUMS", self.guide_name, self.machine_name, self.provenance_name, self.release_name})

    def test_staged_checksums_are_exact_and_independent_of_external_order_and_extras(self):
        def snapshot(output):
            return {path.relative_to(output): path.read_bytes() for path in output.rglob("*") if path.is_file()}

        manifest_bytes = self.manifest_path.read_bytes()
        self.run_stage()
        staged_evidence = self.output / "guide-evidence"
        expected = "".join(f"{PROFILE.digest(path.read_bytes())}  {path.name}\n"
                           for path in sorted(staged_evidence.iterdir()) if path.name != "SHA256SUMS")
        self.assertEqual((staged_evidence / "SHA256SUMS").read_text(), expected)
        self.assertNotIn("unlisted-canary.tgz", expected)
        first = snapshot(self.output)

        # The required checksums stay identical. Reorder them, replace an unrelated checksum,
        # and add a well-formed entry whose file does not exist in the input or staged evidence.
        self.sums = dict(reversed(list(self.sums.items())))
        self.sums["unlisted-canary.tgz"] = "1" * 64
        self.sums["absent-qa.json"] = "2" * 64
        self.write_sums()
        external_sums = (self.evidence / "SHA256SUMS").read_bytes()
        self.output = self.root / "second-stage"
        self.run_stage()
        self.assertEqual(snapshot(self.output), first)
        self.assertEqual((self.evidence / "SHA256SUMS").read_bytes(), external_sums)
        self.assertEqual(self.manifest_path.read_bytes(), manifest_bytes)

    def test_manifest_digest(self):
        self.manifest_path.write_bytes(self.manifest_path.read_bytes() + b"\n")
        self.assert_rejected("SHA-256 mismatch: manifest.json")

    def test_provenance_digest(self):
        (self.evidence / self.provenance_name).write_bytes(b"{}")
        self.assert_rejected("SHA-256 mismatch: build-provenance")

    def test_release_checksum_disagrees_even_when_bytes_match(self):
        self.sums[self.guide_name] = "0" * 64
        self.write_sums()
        self.assert_rejected("release checksum disagreement")

    def test_duplicate_checksum_row(self):
        sums = self.evidence / "SHA256SUMS"
        sums.write_text(sums.read_text() + f"{self.guide_hash}  {self.guide_name}\n")
        self.assert_rejected("duplicate release checksum")

    def test_bootstrap_archive_digest(self):
        (self.bootstrap / self.core_name).write_bytes(b"wrong")
        self.assert_rejected("SHA-256 mismatch")

    def test_guide_archive_digest(self):
        (self.evidence / self.guide_name).write_bytes(b"wrong")
        self.assert_rejected("SHA-256 mismatch")

    def test_machine_contract_digest(self):
        (self.evidence / self.machine_name).write_bytes(b"wrong")
        self.assert_rejected("SHA-256 mismatch")

    def test_missing_guide_archive(self):
        (self.evidence / self.guide_name).unlink()
        self.assert_rejected("expected a regular file")

    def test_symbolic_link_to_archive_refused(self):
        source = self.bootstrap / self.core_name
        renamed = source.with_suffix(".original")
        source.rename(renamed)
        source.symlink_to(renamed)
        self.assert_rejected("expected a regular file")

    def test_existing_output_preserved(self):
        self.output.mkdir()
        sentinel = self.output / "sentinel"
        sentinel.write_text("preserve")
        with self.assertRaises(FileExistsError):
            self.run_stage()
        self.assertEqual(sentinel.read_text(), "preserve")
        self.assertEqual(self.installed, [])

    def test_output_cannot_be_inside_input(self):
        self.output = self.evidence / "staged"
        self.assert_rejected("outside the input directories")

    def test_wrong_provenance_revision_even_with_valid_digest(self):
        path = self.evidence / self.provenance_name
        provenance = json.loads(path.read_bytes())
        provenance["sourceRevision"] = "wrong"
        self.sums[self.provenance_name] = write_json(path, provenance)
        self.write_sums()
        with patch.object(PROFILE, "PROVENANCE_SHA", self.sums[self.provenance_name]):
            self.assert_rejected("unexpected guide revision")

    def test_corrupt_cache_resource_denied_after_install(self):
        original = self.install

        def corrupt(guides, cache, archive):
            original(guides, cache, archive)
            if archive.name == self.guide_file:
                (cache / f"{GUIDE}#{PROFILE.VERSION}" / "package/StructureDefinition-example.json").write_bytes(b"{}")

        with patch.object(staging, "install_package", side_effect=corrupt):
            with self.assertRaisesRegex(ValueError, "cache resource disagreement"):
                self.run_stage()
        self.assertFalse(self.output.exists())
        self.assertEqual(len(self.installed), 2)


class SourceCheckoutTests(unittest.TestCase):
    def test_unpinned_checkout_refused(self):
        with patch.object(staging.subprocess, "check_output", return_value=b"wrong\n"):
            with self.assertRaisesRegex(ValueError, "not the pinned guide revision"):
                staging.verify_guides_checkout(Path("/unused"))


    def test_dirty_cache_helper_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            script = root / "Scripts/cache-fhir-package.cjs"
            script.parent.mkdir()
            script.write_text("changed")
            with patch.object(staging.subprocess, "check_output", side_effect=[(PROFILE.REVISION + "\n").encode(), b"pinned"]):
                with self.assertRaisesRegex(ValueError, "cache helper checkout has changed"):
                    staging.verify_guides_checkout(root)



if __name__ == "__main__":
    unittest.main()

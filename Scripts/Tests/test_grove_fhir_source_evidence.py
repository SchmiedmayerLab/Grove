# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

import io
import json
from pathlib import Path
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parents[1]))
import grove_fhir_source_evidence as public
import stage_grove_fhir_profile_assets as staging


VERSION = "0.10.0"
REVISION = "1" * 40
GUIDE = "org.grovealliance.fhir.mobile"
CORE = "hl7.fhir.r4.core"
EXTRA = "example.unreachable"
EXTENSION = "hl7.fhir.uv.extensions.r4"
CATALOG = "catalog/timezone-catalog.json"
SCHEMA = "catalog/timezone-catalog.schema.json"


def json_bytes(value):
    return json.dumps(value, sort_keys=True).encode()


def archive(files):
    result = io.BytesIO()
    with tarfile.open(fileobj=result, mode="w:gz") as tar:
        for name, raw in files.items():
            member = tarfile.TarInfo(name)
            member.size = len(raw)
            tar.addfile(member, io.BytesIO(raw))
    return result.getvalue()


def package(name, version, dependencies):
    return archive({"package/package.json": json_bytes({"name": name, "version": version, "dependencies": dependencies})})


def sums(files):
    return "".join(f"{public.sha(data)}  {name}\n" for name, data in sorted(files.items())).encode()


class SourceEvidenceTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.bootstrap = self.root / "bootstrap"
        self.bootstrap.mkdir()
        self.staged = self.root / "staged"
        self.staged.mkdir()
        self.guide = GUIDE + "-" + VERSION + ".tgz"
        self.core = CORE + "-4.0.1.tgz"
        self.extra = EXTRA + "-1.0.0.tgz"
        guide = package(GUIDE, VERSION, {CORE: "4.0.1"})
        core = package(CORE, "4.0.1", {})
        (self.bootstrap / self.core).write_bytes(core)
        self.release_name = f"release-manifest-{VERSION}.json"
        self.index_name = f"machine-contract-index-{VERSION}.json"
        self.archive_name = f"grove-fhir-machine-contracts-{VERSION}.tar.gz"
        self.provenance_name = f"build-provenance-{VERSION}.json"
        extension_file = EXTENSION + "-5.4.0.tgz"
        extension_digest = "3" * 64
        self.wheel = self.root / "tzdata-2026.6-py2.py3-none-any.whl"
        self.wheel.write_bytes(b"synthetic wheel payload")
        wheel = {"file": self.wheel.name, "sha256": public.sha(self.wheel.read_bytes())}
        catalog = json_bytes({"source": {"wheel": wheel["file"], "wheelSHA256": wheel["sha256"]},
                              "extension": {"package": EXTENSION + "#5.4.0", "packageSHA256": extension_digest}})
        release = {"releaseVersion": VERSION, "fhirVersion": "4.0.1",
                   "guides": [{"packageId": GUIDE, "directDependencies": []}],
                   "normativeCatalogs": [{"path": CATALOG, "schema": SCHEMA}]}
        release_bytes = json_bytes(release)
        machine = {"catalog/release-manifest.json": release_bytes, CATALOG: catalog, SCHEMA: b"{}"}
        index = json_bytes({"schemaVersion": 0, "kind": "machine-contract-index", "sourceRevision": REVISION, "releaseVersion": VERSION, "fhirVersion": "4.0.1",
                            "artifacts": {name: {"sha256": public.sha(data), "size": len(data)} for name, data in machine.items()}})
        machine["machine-contract-index.json"] = index
        machine_bytes = archive(machine)
        provenance = {
            "schemaVersion": 1, "sourceRevision": REVISION, "releaseVersion": VERSION, "fhirVersion": "4.0.1",
            "lane": "offline-structural", "canonicalPublicationPerformed": False,
            "releaseManifestSha256": public.sha(release_bytes),
            "machineContracts": {"archive": self.archive_name, "archiveSha256": public.sha(machine_bytes),
                                 "index": self.index_name, "indexSha256": public.sha(index), "entryCount": 3},
            "packages": [{"packageId": GUIDE, "version": VERSION, "sha256": public.sha(guide)}],
            "dependencyBootstrap": {"publicFHIRArchives": [
                {"packageId": CORE, "version": "4.0.1", "file": self.core, "sha256": public.sha(core)},
                {"packageId": EXTRA, "version": "1.0.0", "file": self.extra, "sha256": "0" * 64},
                {"packageId": EXTENSION, "version": "5.4.0", "file": extension_file, "sha256": extension_digest},
            ], "publicTimezone": {"catalog": CATALOG, "catalogSha256": public.sha(catalog),
                                   "wheel": wheel, "extensionArchive": extension_file}},
        }
        self.files = {self.guide: guide, self.release_name: release_bytes, self.index_name: index,
                      self.archive_name: machine_bytes, self.provenance_name: json_bytes(provenance)}
        self.path = self.root / "source.tar.gz"

    def write(self, *, checksum=True):
        files = dict(self.files)
        if checksum:
            files["SHA256SUMS"] = sums(files)
        self.path.write_bytes(archive(files))
        return public.sha(self.path.read_bytes())

    def read(self):
        return public.read_source(self.path, self.write(), public.sha(self.files[self.provenance_name]), REVISION, VERSION)

    def test_active_stage_verifies_cache_and_preserves_existing_output(self):
        archive_sha = self.write()
        provenance_sha = public.sha(self.files[self.provenance_name])
        output = self.root / "candidate"

        def install_package(_guides, cache, archive_path):
            raw = public.package_metadata(archive_path.read_bytes(), archive_path.name)
            manifest = json.loads(raw)
            target = cache / (manifest["name"] + "#" + manifest["version"]) / "package/package.json"
            target.parent.mkdir(parents=True)
            target.write_bytes(raw)

        def stage(destination):
            staging.stage_source(self.root / "guides", self.path, self.bootstrap, self.wheel, destination)

        with (patch.multiple(
            staging.profile, REVISION=REVISION, SOURCE_EVIDENCE_SHA=archive_sha, PROVENANCE_SHA=provenance_sha
        ), patch.object(staging, "verify_guides_checkout"),
            patch.object(staging, "install_package", side_effect=install_package),
            patch.object(public, "timezone_swift", return_value="compiled timezone rules"),
            patch.object(staging.profile, "catalogs_from_files")):
            stage(output)
            assets = output / "validator-assets"
            receipt = (output / "receipt.json").read_bytes()
            self.assertEqual(json.loads(receipt)["closureCount"], 2)
            self.assertEqual(json.loads(receipt)["sourceEvidenceSHA256"], archive_sha)
            self.assertEqual(set(file.name for file in (assets / "packages").iterdir()), {self.guide, self.core})
            with self.assertRaises(FileExistsError):
                stage(output)
            self.assertEqual((output / "receipt.json").read_bytes(), receipt)
            with patch.object(staging, "install_package"):
                bad_cache = self.root / "bad-cache"
                with self.assertRaises(ValueError):
                    stage(bad_cache)
                self.assertFalse(bad_cache.exists())
            self.wheel.write_bytes(b"wrong wheel")
            bad_wheel = self.root / "bad-wheel"
            with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                stage(bad_wheel)
            self.assertFalse(bad_wheel.exists())

    def test_stage_refuses_unpinned_checkout(self):
        with patch.object(staging.subprocess, "check_output", return_value=b"wrong\n"):
            with self.assertRaisesRegex(ValueError, "not the pinned guide revision"):
                staging.verify_guides_checkout(self.root)

    def test_stage_refuses_modified_cache_helper(self):
        script = self.root / "Scripts/cache-fhir-package.cjs"
        script.parent.mkdir()
        script.write_text("changed")
        commits = [(staging.profile.REVISION + "\n").encode(), b"pinned"]
        with patch.object(staging.subprocess, "check_output", side_effect=commits):
            with self.assertRaisesRegex(ValueError, "cache helper checkout has changed"):
                staging.verify_guides_checkout(self.root)

    def test_closure_stages_only_reachable_packages(self):
        source = self.read()
        packages, archives, roots, closure, metadata = public.package_closure(source, self.bootstrap, self.staged)
        self.assertEqual(roots, [GUIDE + "#" + VERSION])
        self.assertEqual(closure, {GUIDE + "#" + VERSION, CORE + "#4.0.1"})
        self.assertEqual(set(path.name for path in self.staged.iterdir()), {self.guide, self.core})
        self.assertEqual(set(archives), set(packages))
        self.assertEqual(public.package_closure(source, self.staged)[:4], (packages, archives, roots, closure))
        cache = self.root / "cache"
        for key, content in metadata.items():
            path = cache / key / "package/package.json"
            path.parent.mkdir(parents=True)
            path.write_bytes(content)
        public.verify_cache(cache, metadata)
        (self.staged / "extra.tgz").write_bytes(b"extra")
        with self.assertRaisesRegex(ValueError, "reachable closure"):
            public.package_closure(source, self.staged)
        (self.staged / "extra.tgz").unlink()
        (cache / "extra").mkdir()
        with self.assertRaisesRegex(ValueError, "reachable closure"):
            public.verify_cache(cache, metadata)
        (cache / "extra").rmdir()
        (cache / roots[0] / "package/package.json").write_bytes(b"wrong")
        with self.assertRaisesRegex(ValueError, "cache package identity"):
            public.verify_cache(cache, metadata)
        (self.staged / self.core).write_bytes(b"wrong")
        with self.assertRaisesRegex(ValueError, "checksum mismatch"):
            public.package_closure(source, self.staged)

    def test_pin_and_revision_are_required(self):
        digest = self.write()
        with self.assertRaisesRegex(ValueError, "no public source-evidence"):
            public.read_source(self.path, None, public.sha(self.files[self.provenance_name]), REVISION, VERSION)
        with self.assertRaisesRegex(ValueError, "checksum mismatch"):
            public.read_source(self.path, "0" * 64, public.sha(self.files[self.provenance_name]), REVISION, VERSION)
        with self.assertRaisesRegex(ValueError, "identity"):
            public.read_source(self.path, digest, public.sha(self.files[self.provenance_name]), "2" * 40, VERSION)

    def test_flat_archive_refuses_unlisted_and_unsafe_members(self):
        files = dict(self.files)
        files["SHA256SUMS"] = sums(files)
        files["unlisted.json"] = b"extra"
        with self.assertRaisesRegex(ValueError, "inventory"):
            public.verify_sums(files)
        with self.assertRaisesRegex(ValueError, "unsafe"):
            public.archive_files(archive({"../outside": b"x"}), flat=True)
        with self.assertRaisesRegex(ValueError, "unsafe"):
            public.archive_files(archive({"catalog/../outside": b"x"}), flat=False)
        with self.assertRaisesRegex(ValueError, "unsafe"):
            public.archive_files(archive({"/absolute": b"x"}), flat=False)

    def test_rejects_changed_machine_archive_and_duplicate_dependency_pin(self):
        old = self.files[self.archive_name]
        self.files[self.archive_name] = b"tampered"
        with self.assertRaisesRegex(ValueError, "checksum mismatch"):
            self.read()
        self.files[self.archive_name] = old
        source = self.read()
        rows = source.provenance["dependencyBootstrap"]["publicFHIRArchives"]
        rows.append(rows[0])
        with self.assertRaisesRegex(ValueError, "duplicate public package"):
            public.pins(source)

    def test_missing_reachable_pin_fails(self):
        source = self.read()
        source.provenance["dependencyBootstrap"]["publicFHIRArchives"].pop(0)
        with self.assertRaisesRegex(ValueError, "missing public dependency pin"):
            public.package_closure(source, self.bootstrap, self.staged)

    def test_requires_offline_structural_lane(self):
        provenance = json.loads(self.files[self.provenance_name])
        for lane in ("online-terminology", "unknown"):
            with self.subTest(lane=lane):
                provenance["lane"] = lane
                self.files[self.provenance_name] = json_bytes(provenance)
                with self.assertRaisesRegex(ValueError, "source build lane"):
                    self.read()

    def test_rejects_missing_or_mismatched_timezone_provenance(self):
        original = self.files[self.provenance_name]
        for field, value, message in (
            ("publicTimezone", None, "timezone provenance"),
            ("catalog", "catalog/other.json", "timezone provenance"),
            ("catalogSha256", "0" * 64, "catalog checksum"),
            ("wheel", {"file": "other.whl", "sha256": "4" * 64}, "wheel identity"),
            ("wheel", {"file": "tzdata-2026.6-py2.py3-none-any.whl", "sha256": "0" * 64}, "wheel identity"),
            ("extensionArchive", "other.tgz", "extension archive"),
        ):
            with self.subTest(field=field, value=value):
                provenance = json.loads(original)
                bootstrap = provenance["dependencyBootstrap"]
                if field == "publicTimezone":
                    del bootstrap[field]
                else:
                    bootstrap["publicTimezone"][field] = value
                self.files[self.provenance_name] = json_bytes(provenance)
                with self.assertRaisesRegex(ValueError, message):
                    self.read()
        for change in ("missing", "duplicate", "sha256", "packageId", "version"):
            with self.subTest(extension_pin=change):
                provenance = json.loads(original)
                rows = provenance["dependencyBootstrap"]["publicFHIRArchives"]
                if change == "missing":
                    rows.pop()
                elif change == "duplicate":
                    rows.append(dict(rows[-1]))
                else:
                    rows[-1][change] = "wrong"
                self.files[self.provenance_name] = json_bytes(provenance)
                with self.assertRaisesRegex(ValueError, "extension archive"):
                    self.read()

    def test_package_closure_refuses_unsafe_or_ambiguous_members(self):
        original = self.files[self.provenance_name]
        cases = (
            ("../outside.json", tarfile.REGTYPE),
            ("/absolute.json", tarfile.REGTYPE),
            ("package/../other.json", tarfile.REGTYPE),
            ("package/./other.json", tarfile.REGTYPE),
            ("package//other.json", tarfile.REGTYPE),
            ("package/link", tarfile.SYMTYPE),
            ("package/link", tarfile.LNKTYPE),
            ("package/package.json", tarfile.REGTYPE),
            ("package/resource.json", tarfile.REGTYPE),
            ("package/fifo", tarfile.FIFOTYPE),
            ("package/PACKAGE.json", tarfile.REGTYPE),
            ("Package/resource.json", tarfile.REGTYPE),
            ("package/package.json/child", tarfile.REGTYPE),
        )
        for name, kind in cases:
            with self.subTest(name=name, kind=kind):
                output = io.BytesIO()
                metadata = json_bytes({"name": GUIDE, "version": VERSION, "dependencies": {CORE: "4.0.1"}})
                with tarfile.open(fileobj=output, mode="w:gz") as tar:
                    member = tarfile.TarInfo("package/package.json")
                    member.size = len(metadata)
                    tar.addfile(member, io.BytesIO(metadata))
                    member = tarfile.TarInfo(name)
                    member.type = kind
                    if kind in {tarfile.SYMTYPE, tarfile.LNKTYPE}:
                        member.linkname = "package/package.json"
                    tar.addfile(member)
                    if name == "package/resource.json":
                        tar.addfile(member)
                raw = output.getvalue()
                provenance = json.loads(original)
                provenance["packages"][0]["sha256"] = public.sha(raw)
                self.files[self.provenance_name] = json_bytes(provenance)
                self.files[self.guide] = raw
                source = self.read()
                with self.assertRaisesRegex(ValueError, "unsafe or duplicate|file/directory collision|ambiguous package archive path"):
                    public.package_closure(source, self.bootstrap, self.staged)
                self.assertFalse(list(self.staged.iterdir()))
                path = self.staged / self.guide
                path.write_bytes(raw)
                with self.assertRaisesRegex(ValueError, "unsafe or duplicate|file/directory collision|ambiguous package archive path"):
                    public.package_closure(source, self.staged)
                path.unlink()

#!/usr/bin/env python3
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

"""Stage the exact public profile-candidate inputs from existing offline artifacts."""

from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
from pathlib import Path

import generate_grove_fhir_profile_validation as profile


def regular_file(path: Path) -> Path:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"expected a regular file: {path}")
    return path


def verified(path: Path, expected: str) -> bytes:
    return profile.verified(regular_file(path), expected)


def checksums(data: bytes) -> dict[str, str]:
    result = {}
    for line in data.decode("utf-8").splitlines():
        if not line:
            continue
        match = re.fullmatch(r"([0-9a-f]{64})  ([^/\\]+)", line)
        if not match or match[2] in result or match[2] in {".", ".."}:
            raise ValueError("malformed or duplicate release checksum entry")
        result[match[2]] = match[1]
    return result


def verify_guides_checkout(guides: Path) -> None:
    def git(*args: str) -> bytes:
        return subprocess.check_output(["git", "-C", str(guides), *args])

    if git("rev-parse", "HEAD").decode().strip() != profile.REVISION:
        raise ValueError("cache helper checkout is not the pinned guide revision")
    for name in ("Scripts/cache-fhir-package.cjs", "package.json", "package-lock.json"):
        if regular_file(guides / name).read_bytes() != git("show", f"{profile.REVISION}:{name}"):
            raise ValueError(f"cache helper checkout has changed: {name}")


def install_package(guides: Path, cache: Path, archive: Path) -> None:
    subprocess.run(["node", str(guides / "Scripts/cache-fhir-package.cjs"), "--cache-root", str(cache), str(archive)],
                   check=True, stdout=subprocess.DEVNULL)


def stage(guides: Path, evidence: Path, manifest_path: Path, bootstrap: Path, output: Path) -> None:
    if profile.SOURCE_EVIDENCE_SHA is not None:
        raise ValueError("the current guide pin requires public source evidence")
    if any(output.resolve().is_relative_to(source.resolve()) for source in (guides, evidence, bootstrap)):
        raise ValueError("stage output must be outside the input directories")
    verify_guides_checkout(guides)
    manifest_bytes = verified(manifest_path, profile.VALIDATOR_MANIFEST_SHA)
    manifest = json.loads(manifest_bytes)
    rows = manifest["bootstrap"] + manifest["guides"]
    filenames = [row["file"] for row in rows]
    if (len(set(filenames)) != len(filenames)
            or any(not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.+-]*\.tgz", name) for name in filenames)):
        raise ValueError("invalid or duplicate validator package filename")
    version = profile.VERSION
    provenance_name = f"build-provenance-{version}.json"
    release_name = f"release-manifest-{version}.json"
    provenance_bytes = verified(evidence / provenance_name, profile.PROVENANCE_SHA)
    provenance = json.loads(provenance_bytes)
    release_bytes = verified(evidence / release_name, provenance["releaseManifestSha256"])
    release = json.loads(release_bytes)
    if (manifest["contractRevision"], provenance["sourceRevision"], provenance["releaseVersion"],
            release["releaseVersion"], release["fhirVersion"], manifest["guideSnapshot"]["packageVersion"]) != (
            profile.REVISION, profile.REVISION, version, version, "4.0.1", version):
        raise ValueError("unexpected guide revision, version or FHIR release")
    sums = checksums(regular_file(evidence / "SHA256SUMS").read_bytes())

    def release_asset(name: str, expected: str) -> bytes:
        if sums.get(name) != expected:
            raise ValueError(f"release checksum disagreement: {name}")
        return verified(evidence / name, expected)

    machine = provenance["machineContracts"]
    machine_name = f"grove-fhir-machine-contracts-{version}.tar.gz"
    if machine["archive"] != machine_name:
        raise ValueError("unexpected machine contract archive name")
    guide_hashes = {row["packageId"]: row["sha256"] for row in provenance["packages"]}
    if set(guide_hashes) != {row["packageId"] for row in manifest["guides"]}:
        raise ValueError("guide inventory disagreement")
    # The external checksum list must agree with the pinned release metadata.
    if sums.get(provenance_name) != profile.PROVENANCE_SHA or sums.get(release_name) != provenance["releaseManifestSha256"]:
        raise ValueError("release metadata checksum disagreement")

    # The output belongs exclusively to this invocation. Never reuse or modify a previously staged directory.
    output.mkdir(mode=0o700)
    try:
        staged_evidence = output / "guide-evidence"
        assets = output / "validator-assets"
        packages = assets / "packages"
        cache = assets / "cache"
        staged_evidence.mkdir()
        packages.mkdir(parents=True)
        cache.mkdir()
        (staged_evidence / provenance_name).write_bytes(provenance_bytes)
        (staged_evidence / release_name).write_bytes(release_bytes)
        (staged_evidence / machine_name).write_bytes(release_asset(machine_name, machine["archiveSha256"]))
        (assets / "manifest.json").write_bytes(manifest_bytes)
        for row in manifest["bootstrap"]:
            (packages / row["file"]).write_bytes(verified(bootstrap / row["file"], row["sha256"]))
        for row in manifest["guides"]:
            name = f"{row['packageId']}-{version}.tgz"
            if guide_hashes[row["packageId"]] != row["sha256"]:
                raise ValueError(f"guide archive hash disagreement: {name}")
            archive = release_asset(name, row["sha256"])
            (staged_evidence / name).write_bytes(archive)
            (packages / row["file"]).write_bytes(archive)
        # Every file in the fresh evidence directory came from a verified input.
        # Its checksum list describes this public subset, independent of external ordering or extras.
        staged_checksums = "".join(
            f"{profile.digest(path.read_bytes())}  {path.name}\n" for path in sorted(staged_evidence.iterdir())
        )
        (staged_evidence / "SHA256SUMS").write_text(staged_checksums, encoding="utf-8")
        for row in rows:
            install_package(guides, cache, packages / row["file"])

        # Use the same archive, dependency, cache byte and contract checks as the profile-candidate gate.
        inventory, archives, roots, closure, verified_provenance = profile.load_packages(staged_evidence, assets)
        profile.load_resources(inventory, archives, closure, assets)
        profile.producer_catalogs(staged_evidence, verified_provenance)
        receipt = {
            "guideRevision": profile.REVISION, "releaseVersion": version,
            "validatorManifestSHA256": profile.VALIDATOR_MANIFEST_SHA, "buildProvenanceSHA256": profile.PROVENANCE_SHA,
            "packageCount": len(inventory), "guideCount": len(roots), "closureCount": len(closure),
        }
        (output / "receipt.json").write_text(json.dumps(receipt, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    except BaseException:
        shutil.rmtree(output)
        raise


def stage_source(guides: Path, archive: Path, bootstrap: Path, wheel: Path, output: Path) -> None:
    import grove_fhir_source_evidence as public

    if any(output.resolve().is_relative_to(source.resolve()) for source in (guides, bootstrap)):
        raise ValueError("stage output must be outside the input directories")
    verify_guides_checkout(guides)
    source = public.read_source(archive, profile.SOURCE_EVIDENCE_SHA, profile.PROVENANCE_SHA, profile.REVISION, profile.VERSION)
    name = public.wheel_name(source)
    if wheel.name != name:
        raise ValueError("expected the exact public timezone wheel filename")
    catalog = json.loads(source.machine["catalog/timezone-catalog.json"])
    wheel_bytes = public.checked_file(wheel, catalog["source"]["wheelSHA256"])
    output.mkdir(mode=0o700)
    try:
        assets = output / "validator-assets"
        packages = assets / "packages"
        cache = assets / "cache"
        packages.mkdir(parents=True)
        cache.mkdir()
        _, archives, _, _, _ = public.package_closure(source, bootstrap, packages)
        (assets / name).write_bytes(wheel_bytes)
        # Verify the exact wheel, catalog and extension before installing the cache.
        public.timezone_swift(source, archives, assets / name)
        for package in sorted(archives.values()):
            install_package(guides, cache, package)

        # Recheck the public archive and staged bytes through the same entrance as profile-candidate.
        _, inventory, archives, roots, closure, _ = profile.verify_public_source(archive, assets)
        profile.load_resources(inventory, archives, closure, assets)
        profile.catalogs_from_files(source.machine)
        receipt = {
            "guideRevision": profile.REVISION, "releaseVersion": profile.VERSION,
            "sourceEvidenceSHA256": profile.SOURCE_EVIDENCE_SHA, "buildProvenanceSHA256": profile.PROVENANCE_SHA,
            "timezoneWheelSHA256": catalog["source"]["wheelSHA256"],
            "guideCount": len(roots), "packageCount": len(inventory), "closureCount": len(closure),
        }
        (output / "receipt.json").write_text(json.dumps(receipt, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    except BaseException:
        shutil.rmtree(output)
        raise


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--guides", type=Path, required=True, help="pinned grove-fhir checkout with Node dependencies installed")
    evidence = parser.add_mutually_exclusive_group(required=True)
    evidence.add_argument("--guide-evidence", type=Path, help="legacy immutable release evidence directory")
    evidence.add_argument("--source-evidence-archive", type=Path, help="pinned public source-build evidence archive")
    parser.add_argument("--validator-manifest", type=Path, help="exact legacy validator manifest")
    parser.add_argument("--timezone-wheel", type=Path, help="pinned public timezone wheel for a source archive")
    parser.add_argument("--bootstrap-archives", type=Path, required=True, help="already downloaded, pinned package archives")
    parser.add_argument("--output", type=Path, required=True, help="new directory for verified evidence, cache and receipt")
    args = parser.parse_args()
    try:
        if args.source_evidence_archive:
            if args.validator_manifest or not args.timezone_wheel:
                parser.error("public source staging requires the timezone wheel and no validator manifest")
            stage_source(args.guides.resolve(), args.source_evidence_archive, args.bootstrap_archives, args.timezone_wheel, args.output)
        else:
            if not args.validator_manifest or args.timezone_wheel:
                parser.error("legacy staging requires the validator manifest and no timezone wheel")
            stage(args.guides.resolve(), args.guide_evidence, args.validator_manifest, args.bootstrap_archives, args.output)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Unable to stage profile assets: {error}\n")
    print(f"Verified profile-candidate inputs in {args.output}")


if __name__ == "__main__":
    main()

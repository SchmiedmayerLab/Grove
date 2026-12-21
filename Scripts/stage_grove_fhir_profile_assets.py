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
import shutil
import subprocess
from pathlib import Path

import generate_grove_fhir_profile_validation as profile


def regular_file(path: Path) -> Path:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"expected a regular file: {path}")
    return path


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
    parser.add_argument("--source-evidence-archive", type=Path, required=True, help="pinned public source-build evidence archive")
    parser.add_argument("--timezone-wheel", type=Path, required=True, help="pinned public timezone wheel")
    parser.add_argument("--bootstrap-archives", type=Path, required=True, help="already downloaded, pinned package archives")
    parser.add_argument("--output", type=Path, required=True, help="new directory for verified evidence, cache and receipt")
    args = parser.parse_args()
    try:
        stage_source(args.guides.resolve(), args.source_evidence_archive, args.bootstrap_archives, args.timezone_wheel, args.output)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Unable to stage profile assets: {error}\n")
    print(f"Verified profile-candidate inputs in {args.output}")


if __name__ == "__main__":
    main()

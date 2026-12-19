# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

"""Verify the public guide source-build evidence and derive its exact package closure."""

from __future__ import annotations

from dataclasses import dataclass
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import tarfile
import tempfile

ASSET_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]*")
DIGEST = re.compile(r"[a-f0-9]{64}")


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def checked(data: bytes, digest: str, name: str) -> bytes:
    if not DIGEST.fullmatch(digest) or sha(data) != digest:
        raise ValueError(f"source evidence checksum mismatch: {name}")
    return data


def checked_file(path: Path, digest: str) -> bytes:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"expected regular artifact: {path.name}")
    return checked(path.read_bytes(), digest, path.name)


def archive_files(data: bytes, *, flat: bool) -> dict[str, bytes]:
    result = {}
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
        for member in archive:
            name = member.name
            path = PurePosixPath(name)
            safe = ASSET_NAME.fullmatch(name) if flat else (
                path.as_posix() == name and not path.is_absolute() and
                all(ASSET_NAME.fullmatch(part) for part in path.parts)
            )
            if not safe or not member.isfile() or name in result:
                raise ValueError(f"unsafe or duplicate source archive member: {name}")
            result[name] = archive.extractfile(member).read()
    return result


def verify_sums(files: dict[str, bytes]) -> None:
    sums = {}
    for line in files["SHA256SUMS"].decode("utf8").splitlines():
        match = re.fullmatch(r"([a-f0-9]{64})  ([A-Za-z0-9][A-Za-z0-9._+-]*)", line)
        if not match or match[2] in sums or match[2] == "SHA256SUMS":
            raise ValueError("invalid or duplicate source evidence checksum")
        sums[match[2]] = match[1]
    if set(files) != sums.keys() | {"SHA256SUMS"}:
        raise ValueError("source archive inventory disagrees with SHA256SUMS")
    for name, expected in sums.items():
        checked(files[name], expected, name)


@dataclass(frozen=True)
class SourceEvidence:
    files: dict[str, bytes]
    provenance: dict
    release: dict
    machine: dict[str, bytes]


def read_source(path: Path, archive_sha: str | None, provenance_sha: str, revision: str, version: str) -> SourceEvidence:
    if archive_sha is None:
        raise ValueError("no public source-evidence archive is pinned; repin after the reviewed guide build")
    files = archive_files(checked_file(path, archive_sha), flat=True)
    verify_sums(files)
    name = f"build-provenance-{version}.json"
    provenance = json.loads(checked(files[name], provenance_sha, name))
    release_name = f"release-manifest-{version}.json"
    release = json.loads(checked(files[release_name], provenance["releaseManifestSha256"], release_name))
    if (provenance["schemaVersion"], provenance["sourceRevision"], provenance["releaseVersion"], provenance["fhirVersion"],
            release["releaseVersion"], release["fhirVersion"]) != (1, revision, version, "4.0.1", version, "4.0.1"):
        raise ValueError("unexpected public source evidence identity")
    if provenance["lane"] != "offline-structural" or provenance["canonicalPublicationPerformed"] is not False:
        raise ValueError("unexpected source build lane")
    machine = provenance["machineContracts"]
    archive_name = f"grove-fhir-machine-contracts-{version}.tar.gz"
    index_name = f"machine-contract-index-{version}.json"
    if (machine["archive"], machine["index"]) != (archive_name, index_name):
        raise ValueError("unexpected machine contract identity")
    index_bytes = checked(files[index_name], machine["indexSha256"], index_name)
    index = json.loads(index_bytes)
    contents = archive_files(checked(files[archive_name], machine["archiveSha256"], archive_name), flat=False)
    if (index["schemaVersion"], index["kind"], index["sourceRevision"], index["releaseVersion"], index["fhirVersion"]) != (
            0, "machine-contract-index", revision, version, "4.0.1"):
        raise ValueError("unexpected machine contract index identity")
    declared = index["artifacts"]
    if (contents.pop("machine-contract-index.json") != index_bytes or len(declared) != machine["entryCount"]
            or set(contents) != declared.keys()):
        raise ValueError("machine contract archive/index disagreement")
    for item, record in declared.items():
        if len(contents[item]) != record["size"]:
            raise ValueError(f"machine contract size disagreement: {item}")
        checked(contents[item], record["sha256"], item)
    if contents["catalog/release-manifest.json"] != files[release_name]:
        raise ValueError("machine and source release manifests disagree")
    source = SourceEvidence(files, provenance, release, contents)
    wheel_name(source)
    return source


@dataclass(frozen=True)
class PackagePin:
    name: str
    version: str
    file: str
    digest: str
    guide: bool

    @property
    def key(self) -> str:
        return self.name + "#" + self.version


def pins(source: SourceEvidence) -> tuple[dict[str, PackagePin], dict[str, dict]]:
    registry = {}
    filenames = set()
    release_guides = {row["packageId"]: row for row in source.release["guides"]}
    if len(release_guides) != len(source.release["guides"]):
        raise ValueError("duplicate release guide")
    groups = [(source.provenance["dependencyBootstrap"]["publicFHIRArchives"], False),
              (source.provenance["packages"], True)]
    for rows, guide in groups:
        for row in rows:
            name, version = row["packageId"], row["version"]
            filename = f"{name}-{version}.tgz"
            if (not ASSET_NAME.fullmatch(name) or not ASSET_NAME.fullmatch(version)
                    or not DIGEST.fullmatch(row["sha256"]) or (not guide and row["file"] != filename)):
                raise ValueError("invalid public package pin")
            pin = PackagePin(name, version, filename, row["sha256"], guide)
            if pin.key in registry or filename in filenames:
                raise ValueError("duplicate public package identity or filename")
            registry[pin.key] = pin
            filenames.add(filename)
    guides = [pin for pin in registry.values() if pin.guide]
    if ({pin.name for pin in guides} != release_guides.keys() or len(guides) != len(release_guides)
            or any(pin.version != source.provenance["releaseVersion"] for pin in guides)):
        raise ValueError("public guide inventory disagreement")
    return registry, release_guides


def package_metadata(raw: bytes, filename: str) -> bytes:
    """Check every tar member before passing the archive to the cache installer."""
    members = {}
    spellings = {}
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:gz") as archive:
        for member in archive:
            name = member.name
            path = PurePosixPath(name)
            key = name.lower()
            if (path.as_posix() != name or path.is_absolute() or not path.parts
                    or any(part in {".", ".."} or not re.fullmatch(r"[A-Za-z0-9._+-]+", part) for part in path.parts)
                    or member.type not in {tarfile.REGTYPE, tarfile.AREGTYPE, tarfile.DIRTYPE}
                    or key in members):
                raise ValueError(f"unsafe or duplicate package archive member: {filename}: {name}")
            for ancestor in (path, *path.parents):
                spelling = ancestor.as_posix()
                if spellings.setdefault(spelling.lower(), spelling) != spelling:
                    raise ValueError(f"ambiguous package archive path: {filename}: {name}")
            members[key] = member
        for key, member in members.items():
            for parent in PurePosixPath(key).parents:
                if str(parent) in members and not members[str(parent)].isdir():
                    raise ValueError(f"package archive file/directory collision: {filename}: {member.name}")
        metadata = members.get("package/package.json")
        if metadata is None or metadata.name != "package/package.json" or not metadata.isfile():
            raise ValueError(f"missing package metadata: {filename}")
        return archive.extractfile(metadata).read()


def package_closure(source: SourceEvidence, package_directory: Path, destination: Path | None = None):
    """Use the source graph's exact pins. Stage only reachable packages, or verify an already staged directory."""
    registry, release_guides = pins(source)
    roots = sorted(pin.key for pin in registry.values() if pin.guide)
    pending = list(roots)
    packages, archives, metadata_bytes = {}, {}, {}
    while pending:
        key = pending.pop()
        if key in packages:
            continue
        if key not in registry:
            raise ValueError(f"missing public dependency pin: {key}")
        pin = registry[key]
        if pin.guide:
            raw = checked(source.files[pin.file], pin.digest, pin.file)
            if destination is None and checked_file(package_directory / pin.file, pin.digest) != raw:
                raise ValueError(f"staged guide bytes differ: {pin.file}")
        else:
            raw = checked_file(package_directory / pin.file, pin.digest)
        metadata_bytes[key] = package_metadata(raw, pin.file)
        metadata = json.loads(metadata_bytes[key])
        if (metadata["name"], metadata["version"]) != (pin.name, pin.version):
            raise ValueError(f"public package identity mismatch: {pin.file}")
        dependencies = sorted(name + "#" + version for name, version in metadata.get("dependencies", {}).items())
        if pin.guide and set(dependencies) != {"hl7.fhir.r4.core#4.0.1", *release_guides[pin.name]["directDependencies"]}:
            raise ValueError(f"public guide dependency disagreement: {pin.file}")
        packages[key] = {"sha256": pin.digest, "dependencies": dependencies}
        path = (destination or package_directory) / pin.file
        if destination is not None:
            with path.open("xb") as output:
                output.write(raw)
        archives[key] = path
        pending.extend(dependencies)
    if destination is None and {path.name for path in package_directory.iterdir()} != {path.name for path in archives.values()}:
        raise ValueError("staged package directory differs from the reachable closure")
    return packages, archives, roots, set(packages), metadata_bytes


def verify_cache(cache: Path, metadata: dict[str, bytes]) -> None:
    if {path.name for path in cache.iterdir()} != metadata.keys():
        raise ValueError("staged cache differs from the reachable closure")
    for key, raw in metadata.items():
        path = cache / key / "package/package.json"
        if path.is_symlink() or not path.is_file() or path.read_bytes() != raw:
            raise ValueError(f"cache package identity disagreement: {key}")


def wheel_name(source: SourceEvidence) -> str:
    catalog_path = "catalog/timezone-catalog.json"
    rows = [row for row in source.release["normativeCatalogs"] if row["path"] == catalog_path]
    if len(rows) != 1 or catalog_path not in source.machine or rows[0]["schema"] not in source.machine:
        raise ValueError("timezone catalog is not registered in the public machine contract")
    record = source.provenance["dependencyBootstrap"].get("publicTimezone")
    if not isinstance(record, dict) or record.get("catalog") != catalog_path:
        raise ValueError("missing or invalid public timezone provenance")
    raw = source.machine[catalog_path]
    if record.get("catalogSha256") != sha(raw):
        raise ValueError("public timezone catalog checksum disagreement")
    catalog = json.loads(raw)
    name = catalog["source"]["wheel"]
    digest = catalog["source"]["wheelSHA256"]
    if not ASSET_NAME.fullmatch(name) or not name.endswith(".whl") or not DIGEST.fullmatch(digest):
        raise ValueError("invalid timezone wheel identity")
    if record.get("wheel") != {"file": name, "sha256": digest}:
        raise ValueError("public timezone wheel identity disagreement")
    extension = catalog["extension"]
    extension_file = extension["package"].replace("#", "-") + ".tgz"
    rows = [row for row in source.provenance["dependencyBootstrap"]["publicFHIRArchives"]
            if row["file"] == extension_file]
    if (record.get("extensionArchive") != extension_file or len(rows) != 1
            or rows[0]["packageId"] + "#" + rows[0]["version"] != extension["package"]
            or rows[0]["sha256"] != extension["packageSHA256"]):
        raise ValueError("public timezone extension archive disagreement")
    return name


def timezone_swift(source: SourceEvidence, archives: dict[str, Path], wheel: Path) -> str:
    # The separately reviewed native timezone generator owns catalog/wheel pins and deterministic rendering.
    import generate_grove_timezone_rules as timezone_rules

    raw = source.machine["catalog/timezone-catalog.json"]
    catalog = json.loads(raw)
    if wheel.is_symlink() or not wheel.is_file() or wheel.name != wheel_name(source):
        raise ValueError("expected the exact public timezone wheel")
    checked_file(wheel, catalog["source"]["wheelSHA256"])
    extension = catalog["extension"]
    archive_path = archives[extension["package"]]
    archive_bytes = checked_file(archive_path, extension["packageSHA256"])
    with tarfile.open(fileobj=io.BytesIO(archive_bytes), mode="r:gz") as archive:
        member = archive.getmember("package/StructureDefinition-timezone.json")
        if not member.isfile():
            raise ValueError("unexpected timezone extension resource")
        definition = json.loads(checked(archive.extractfile(member).read(), extension["resourceSHA256"], member.name))
    if (definition["url"], definition["version"]) != (extension["url"], extension["version"]):
        raise ValueError("timezone extension identity disagreement")
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "timezone-catalog.json"
        path.write_bytes(raw)
        zones, links, _ = timezone_rules.load(path, wheel)
        return timezone_rules.render(zones, links)

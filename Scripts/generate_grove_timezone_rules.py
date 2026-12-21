# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT

"""Generate compact native timezone rules from the exact offline Grove catalog and public wheel."""

import argparse
import base64
import calendar
import hashlib
import io
import json
import re
import struct
import textwrap
import zipfile
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

CATALOG_SHA = "12160c96042b426076b03c261abcd36b81f446c586d21181e5ffac7a48ef14a2"
WHEEL_SHA = "0a10eec6e13ef16b627fabed9a5f2ba61a62b1c67f327305f4e7e412a70b4aec"
EDITION = "2026f"
VERSION = "2026.6"
PREFIX = "tzdata/zoneinfo/"
HEADER = struct.Struct(">4sc15x6I")
TYPE = struct.Struct(">iBB")
EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)
NAME = r"(?:[A-Za-z]{3,}|<[A-Za-z0-9+\-]+>)"
CLOCK = r"[+-]?\d{1,3}(?::\d{2}(?::\d{2})?)?"
TAIL = re.compile(
    rf"(?P<std>{NAME})(?P<offset>{CLOCK})(?:(?P<dst>{NAME})(?P<dstoffset>{CLOCK})?,(?P<start>[^,]+),(?P<end>[^,]+))?"
)
MONTH_RULE = re.compile(rf"M(\d{{1,2}})\.([1-5])\.([0-6])(?:/({CLOCK}))?")


@dataclass(frozen=True)
class Rule:
    month: int
    week: int
    weekday: int
    seconds: int


@dataclass(frozen=True)
class Tail:
    standard: int
    daylight: int
    start: Rule | None
    end: Rule | None


@dataclass(frozen=True)
class Zone:
    before: int
    transitions: tuple[tuple[int, int], ...]
    tail: str


def verified(data: bytes, expected: str) -> bytes:
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError("Pinned timezone artifact digest mismatch")
    return data


def block_header(data: bytes, start: int) -> tuple[bytes, tuple[int, ...]]:
    magic, version, *counts = HEADER.unpack_from(data, start)
    if magic != b"TZif" or version not in (b"2", b"3"):
        raise ValueError("Unsupported TZif format")
    return version, tuple(counts)


def block_size(counts: tuple[int, ...], width: int) -> int:
    utc, standard, leap, transitions, types, abbreviations = counts
    return (width + 1) * transitions + 6 * types + abbreviations + (width + 4) * leap + standard + utc


def parse_tzif(data: bytes) -> Zone:
    version, counts = block_header(data, 0)
    second = HEADER.size + block_size(counts, 4)
    other, counts = block_header(data, second)
    if version != other:
        raise ValueError("Inconsistent TZif headers")
    utc, standard, leap, count, types, abbreviations = counts
    if utc or standard or leap or not 1 <= types <= 256:
        raise ValueError("Unsupported TZif leap or indicator data")
    start = second + HEADER.size
    times = struct.unpack_from(f">{count}q", data, start)
    indices = data[start + 8 * count:start + 9 * count]
    info = [TYPE.unpack_from(data, start + 9 * count + 6 * i) for i in range(types)]
    if len(indices) != count or any(i >= types for i in indices) or any(d not in (0, 1) or a >= abbreviations for _, d, a in info):
        raise ValueError("Invalid TZif type data")
    if any(a >= b for a, b in zip(times, times[1:])):
        raise ValueError("Unordered TZif transitions")
    transitions = tuple((time, info[index][0]) for time, index in zip(times, indices))
    # TZif prehistory selects the first standard type, or the first transition type if none exists.
    before = next((offset for offset, dst, _ in info if not dst), transitions[0][1] if transitions else info[-1][0])
    tail_bytes = data[start + block_size(counts, 8):]
    if not tail_bytes.startswith(b"\n") or not tail_bytes.endswith(b"\n") or len(tail_bytes) < 3:
        raise ValueError("Missing TZif future rule")
    tail = tail_bytes[1:-1].decode("ascii")
    return Zone(before, transitions, tail)


def clock_seconds(text: str) -> int:
    sign = -1 if text.startswith("-") else 1
    hour, *rest = map(int, text.lstrip("+-").split(":"))
    if hour > 167 or any(not 0 <= n < 60 for n in rest):
        raise ValueError("Unsupported POSIX time")
    return sign * (hour * 3600 + sum(n * scale for n, scale in zip(rest, (60, 1))))


def month_rule(text: str) -> Rule:
    match = MONTH_RULE.fullmatch(text)
    if not match or not 1 <= int(match[1]) <= 12:
        raise ValueError(f"Unsupported POSIX transition rule: {text}")
    return Rule(int(match[1]), int(match[2]), int(match[3]), clock_seconds(match[4] or "2"))


def parse_tail(text: str) -> Tail:
    match = TAIL.fullmatch(text)
    if not match:
        raise ValueError(f"Unsupported POSIX timezone tail: {text}")
    # POSIX offsets are west of UTC; TZif and the wire use seconds east.
    standard = -clock_seconds(match["offset"])
    if match["dst"] is None:
        return Tail(standard, standard, None, None)
    daylight = -clock_seconds(match["dstoffset"]) if match["dstoffset"] else standard + 3600
    return Tail(standard, daylight, month_rule(match["start"]), month_rule(match["end"]))


def load(catalog_path: Path, wheel_path: Path) -> tuple[dict[str, Zone], dict[str, str], dict[str, bytes]]:
    catalog = json.loads(verified(catalog_path.read_bytes(), CATALOG_SHA))
    source = catalog["source"]
    if (source["ianaEdition"], source["distributionVersion"], source["wheelSHA256"]) != (EDITION, VERSION, WHEEL_SHA):
        raise ValueError("Unexpected timezone source")
    with zipfile.ZipFile(io.BytesIO(verified(wheel_path.read_bytes(), WHEEL_SHA))) as wheel:
        zi = verified(wheel.read(PREFIX + "tzdata.zi"), source["tzdataZiSHA256"]).decode("utf8")
        index = verified(wheel.read("tzdata/zones"), source["zoneIndexSHA256"]).decode("ascii").splitlines()
        version = wheel.read("tzdata/__init__.py").decode("ascii")
        if zi.splitlines()[0] != f"# version {EDITION}" or f'IANA_VERSION = "{EDITION}"' not in version.splitlines() or f'__version__ = "{VERSION}"' not in version.splitlines():
            raise ValueError("Unexpected wheel version")
        zones = {line.split()[1] for line in zi.splitlines() if line.startswith("Z ")}
        links = {line.split()[2]: line.split()[1] for line in zi.splitlines() if line.startswith("L ")}
        if zones != catalog["zones"].keys() or links != catalog["links"] or set(index) != zones | links.keys() or len(index) != len(set(index)):
            raise ValueError("Catalog and wheel zone/link inventory differ")
        raw = {name: verified(wheel.read(PREFIX + name), digest) for name, digest in sorted(catalog["zones"].items())}
        for alias, target in sorted(links.items()):
            if wheel.read(PREFIX + alias) != raw[target]:
                raise ValueError(f"Alias TZif differs: {alias}")
        parsed = {name: parse_tzif(data) for name, data in raw.items()}
    if (len(parsed), len(links), sum(len(z.transitions) for z in parsed.values()), len({z.tail for z in parsed.values()})) != (345, 253, 17085, 94):
        raise ValueError("Unexpected pinned rule counts")
    return parsed, dict(sorted(links.items())), raw


def pack(zones: dict[str, Zone], links: dict[str, str]) -> tuple[bytes, dict[str, int], str]:
    times = sorted({t for zone in zones.values() for t, _ in zone.transitions})
    offsets = sorted({o for zone in zones.values() for _, o in zone.transitions} | {z.before for z in zones.values()})
    tails = {name: parse_tail(name) for name in sorted({z.tail for z in zones.values()})}
    indexes = [{v: i for i, v in enumerate(values)} for values in (times, offsets, tails)]
    time_index, offset_index, tail_index = indexes
    transitions, zone_rows = [], []
    for zone in zones.values():
        zone_rows.append((len(transitions), len(zone.transitions), offset_index[zone.before], tail_index[zone.tail]))
        transitions.extend((time_index[t], offset_index[o]) for t, o in zone.transitions)
    packed = bytearray()
    for fmt, values in ((">q", times), (">i", offsets)):
        for value in values:
            packed.extend(struct.pack(fmt, value))
    for row in transitions:
        packed.extend(struct.pack(">HH", *row))
    for row in zone_rows:
        packed.extend(struct.pack(">HHHH", *row))
    for tail in tails.values():
        packed.extend(struct.pack(">ii", tail.standard, tail.daylight))
        for rule in (tail.start, tail.end):
            packed.extend(struct.pack(">BBBi", rule.month, rule.week, rule.weekday, rule.seconds) if rule else bytes(7))
    names = {name: index for index, name in enumerate(zones)}
    names.update({alias: names[target] for alias, target in links.items()})
    name_text = "\n".join(f"{name}|{names[name]}" for name in sorted(names))
    counts = dict(timeCount=len(times), offsetCount=len(offsets), transitionCount=len(transitions),
                  zoneCount=len(zones), tailCount=len(tails), nameCount=len(names))
    return bytes(packed), counts, name_text


def render(zones: dict[str, Zone], links: dict[str, str]) -> str:
    packed, counts, names = pack(zones, links)
    payload = base64.b64encode(packed).decode("ascii").rstrip("=")
    header = """//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//
"""
    lines = [
        *header.splitlines(), "",
        "// Generated by Scripts/generate_grove_timezone_rules.py. Do not edit by hand.",
        "// swiftlint:disable all", "",
        "enum GeneratedTimezoneRules {",
        f'    static let edition = "{EDITION}"',
        f'    static let catalogSHA256 = "{CATALOG_SHA}"',
        f'    static let wheelSHA256 = "{WHEEL_SHA}"',
    ]
    lines += [f"    static let {key} = {value}" for key, value in counts.items()]
    lines += [f"    static let byteCount = {len(packed)}", '    static let names = """']
    lines += ["    " + line for line in names.splitlines()]
    lines += ['    """', '    static let payload = """']
    lines += ["    " + line for line in textwrap.wrap(payload, width=96)]
    lines += ['    """', "}", ""]
    return "\n".join(lines)


def transition(year: int, rule: Rule, before: int) -> int:
    first, length = calendar.monthrange(year, rule.month)
    day = 1 + (rule.weekday - (first + 1) % 7) % 7 + 7 * (rule.week - 1)
    if day > length:
        day -= 7
    return (date(year, rule.month, day) - EPOCH.date()).days * 86400 + rule.seconds - before


def reference_vectors(zones: dict[str, Zone], links: dict[str, str], raw: dict[str, bytes], output: Path) -> int:
    # All names, explicit transition seconds and recurring future wall-time boundaries.
    names = {name: name for name in zones} | links
    count = 0
    with output.open("w", encoding="ascii") as stream:
        for name, canonical in sorted(names.items()):
            zone = zones[canonical]
            tz = ZoneInfo.from_file(io.BytesIO(raw[canonical]), key=name)
            seconds = {-62104060800, -1, 0, 1780000000}  # Year 2, pre-epoch, epoch and a recent instant.
            for timestamp, _ in zone.transitions:
                seconds.update((timestamp - 1, timestamp, timestamp + 1))
            tail = parse_tail(zone.tail)
            for year in (2030, 2050, 2100, 2400, 9998):
                for month in (1, 7):
                    seconds.add((date(year, month, 15) - EPOCH.date()).days * 86400)
                if tail.start and tail.end:
                    for rule, before in ((tail.start, tail.standard), (tail.end, tail.daylight)):
                        timestamp = transition(year, rule, before)
                        if not zone.transitions or timestamp > zone.transitions[-1][0]:
                            seconds.update((timestamp - 1, timestamp, timestamp + 1))
            for timestamp in sorted(seconds):
                offset = (EPOCH + timedelta(seconds=timestamp)).astimezone(tz).utcoffset()
                if offset is None:
                    raise ValueError("Reference offset unavailable")
                stream.write(f"{name}\t{timestamp}\t{int(offset.total_seconds())}\n")
                count += 1
    return count


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog", type=Path, required=True)
    parser.add_argument("--wheel", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parents[1] / "Sources/GroveFHIRContract/GeneratedTimezoneRules.swift")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--reference-vectors", type=Path)
    args = parser.parse_args()
    zones, links, raw = load(args.catalog, args.wheel)
    rendered = render(zones, links)
    if args.check:
        if args.output.read_text() != rendered:
            raise SystemExit("Generated timezone rules are stale")
    else:
        args.output.write_text(rendered)
    if args.reference_vectors:
        print(f"Reference vectors: {reference_vectors(zones, links, raw, args.reference_vectors)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Deck Release metadata protection, adapted from CueFlip's Mach-O scrubbers.

Retain Swift reflection records and nonempty labels for SwiftUI/Combine. Rewrite
only source-owned metadata, in place and at equal byte length, before signing.
ObjC class names, selectors, coding keys and ordinary business strings stay intact.
No CueFlip source tree, payloads, keys or third-party Python packages are required.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile

from macho_ivar_scrub import ivar_labels

MAGIC = b"\xcf\xfa\xed\xfe"
FAT = b"\xca\xfe\xba\xbe"
FAT64 = b"\xca\xfe\xba\xbf"
KEEP_FIELDS = set("value values index count data name body size text title date time type kind "
                  "item items view width height color font image label icon error result state "
                  "start first last next left right offset frame bounds origin center content context".split())
KEEP_TYPES = {"CodingKeys", "DefaultStringInterpolation"}
FILE_ID = re.compile(rb"(?:Deck|SQLite)/[A-Za-z0-9_+./-]+\.swift")
BUILD_SUFFIXES = {".swiftmodule", ".swiftinterface", ".swiftdoc", ".swiftsourceinfo",
                  ".o", ".a", ".bc", ".ll", ".profraw", ".profdata", ".bcsymbolmap"}


class Image:
    """Bound every load command, section and relative pointer to its own slice."""

    def __init__(self, data, base, length):
        self.data, self.base, self.length = data, base, length
        self.sections, self.commands, self.uuid = [], [], b""
        self.check(0, 32)
        if data[base:base + 4] != MAGIC:
            raise ValueError("expected a little-endian 64-bit Mach-O slice")
        self.cpu, = self.unpack("<I", 4)
        count, command_bytes = self.unpack("<II", 16)
        self.check(32, command_bytes)
        cursor, end = 32, 32 + command_bytes
        for _ in range(count):
            if cursor + 8 > end:
                raise ValueError("truncated load command")
            command, size = self.unpack("<II", cursor)
            if size < 8 or size % 8 or cursor + size > end:
                raise ValueError("invalid load command size")
            self.commands.append((command, cursor, size))
            if command == 0x1B:
                if size != 24 or self.uuid:
                    raise ValueError("invalid UUID command")
                self.uuid = data[base + cursor + 8:base + cursor + 24]
            if command == 0x19:
                if size < 72:
                    raise ValueError("truncated segment command")
                nsects, = self.unpack("<I", cursor + 64)
                if 72 + nsects * 80 != size:
                    raise ValueError("invalid section table")
                for index in range(nsects):
                    off = cursor + 72 + index * 80
                    name, segment, addr, length, fileoff = self.unpack("<16s16sQQI", off)
                    flags, = self.unpack("<I", off + 64)
                    if flags & 0xFF not in (1, 12, 18):  # zero-fill has no file bytes
                        self.check(fileoff, length)
                        self.sections.append((name.rstrip(b"\0"), segment.rstrip(b"\0"),
                                              addr, length, base + fileoff, flags))
            cursor += size
        if cursor != end:
            raise ValueError("load command count/size mismatch")

    def check(self, offset, size):
        if offset < 0 or size < 0 or offset + size > self.length:
            raise ValueError("Mach-O reference outside its slice")

    def unpack(self, fmt, offset):
        self.check(offset, struct.calcsize(fmt))
        return struct.unpack_from(fmt, self.data, self.base + offset)

    def file_offset(self, address, size=1):
        for _, _, start, length, off, _ in self.sections:
            if start <= address and address + size <= start + length:
                return off + address - start
        raise ValueError("Swift metadata pointer outside file-backed sections")

    def cstring(self, address):
        off = self.file_offset(address)
        section = next(s for s in self.sections if s[4] <= off < s[4] + s[3])
        end = self.data.find(b"\0", off, section[4] + section[3])
        if end < 0:
            raise ValueError("unterminated metadata string")
        return off, self.data[off:end]

    def relative(self, address):
        off = self.file_offset(address, 4)
        delta, = struct.unpack_from("<i", self.data, off)
        return address + delta if delta else None

    def descriptors(self):
        """Follow ABI type/protocol records; never search arbitrary constant bytes."""
        seen = set()

        def context(address, stack):
            if address is None:
                return None
            if address in stack or len(stack) > 64:
                raise ValueError("cyclic Swift context descriptor")
            off = self.file_offset(address, 8)
            flags, parent = struct.unpack_from("<Ii", self.data, off)
            kind = flags & 0x1F
            # Context parents use RelativeIndirectablePointer. Indirect parents
            # can point into dyld fixups; never guess their authenticated value.
            if parent & 1:
                return None
            module = context(address + 4 + parent, stack | {address}) if parent else None
            if kind in (0, 3, 16, 17, 18):
                name_address = self.relative(address + 8)
                if name_address is None:
                    raise ValueError("missing Swift context name")
                name_off, name = self.cstring(name_address)
                if kind == 0:
                    module = name
                if module == b"Deck" and kind != 0:
                    seen.add((name_off, name))
            return module

        for name, _, addr, length, off, _ in self.sections:
            if name not in (b"__swift5_types", b"__swift5_protos"):
                continue
            if length % 4:
                raise ValueError("invalid Swift descriptor reference table")
            for index in range(0, length, 4):
                delta, = struct.unpack_from("<i", self.data, off + index)
                if delta & 1:  # indirect type records are deliberately excluded
                    continue
                if delta:
                    context(addr + index + delta, set())
        # Optimized objects can retain nominal descriptors which are absent from
        # __swift5_types (for example unused private Sendable structs). Decode
        # aligned candidates in the compiler's descriptor section as well. A
        # candidate must still have a valid name pointer and a parent chain all
        # the way to Deck; never replace an arbitrary constant-pool match.
        for name, _, addr, length, off, _ in self.sections:
            if name != b"__constg_swiftt":
                continue
            for index in range(0, max(0, length - 11), 4):
                flags, = struct.unpack_from("<I", self.data, off + index)
                if flags & 0x1F not in (3, 16, 17, 18):
                    continue
                try:
                    context(addr + index, set())
                except ValueError:
                    continue
        return seen


def images(data):
    if data[:4] == MAGIC:
        return [Image(data, 0, len(data))]
    if data[:4] not in (FAT, FAT64) or len(data) < 8:
        raise ValueError("unsupported or truncated Mach-O")
    count, = struct.unpack_from(">I", data, 4)
    width = 32 if data[:4] == FAT64 else 20
    table_end = 8 + count * width
    if not 0 < count <= 16 or table_end > len(data):
        raise ValueError("invalid universal slice table")
    result, ranges = [], []
    for index in range(count):
        fmt = ">IIQQII" if width == 32 else ">IIIII"
        cpu, _, base, length, align, *_ = struct.unpack_from(fmt, data, 8 + index * width)
        if (base < table_end or length < 32 or base + length > len(data) or align > 31
                or base % (1 << align) or any(base < b and base + length > a for a, b in ranges)):
            raise ValueError("invalid or overlapping universal slice")
        item = Image(data, base, length)
        if item.cpu != cpu:
            raise ValueError("universal CPU type mismatch")
        result.append(item)
        ranges.append((base, base + length))
    return result


def source_names(root):
    root = Path(root)
    paths = [path for path in root.rglob("*.swift")
             if not {".release-protection", ".benchmarks", "Benchmarks"}.intersection(path.relative_to(root).parts)]
    if not paths:
        raise ValueError("no Swift sources; refusing an empty protection policy")
    types, fields, keep_types, keep = set(), set(), set(), set(KEEP_FIELDS)
    for path in paths:
        code = path.read_text(encoding="utf-8")
        declared_types = set(re.findall(r"\b(?:class|struct|enum|actor|protocol)\s+([A-Za-z_][A-Za-z0-9_]*)", code))
        declared_fields = set(re.findall(r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)", code))
        types.update(declared_types)
        fields.update(declared_fields)
        # Metadata.appintents resolves these types by their original mangled
        # names, and binds parameters/entities using their reflection labels.
        if re.search(r"\bimport\s+AppIntents\b", code):
            keep_types.update(declared_types)
            keep.update(declared_fields)
        keep.update(re.findall(r"@(?:Parameter|Property)\b[^{}]*?\bvar\s+(\w+)", code))
    return types - KEEP_TYPES - keep_types, {name for name in fields if len(name) >= 4} - keep


def alias(value, salt):
    digest = hashlib.shake_256(b"deck-private-name-v1\0" + salt + value).digest(len(value))
    return bytes((65 if 65 <= char <= 90 else 97) + digest[i] % 26
                 if 65 <= char <= 90 or 97 <= char <= 122 else char
                 for i, char in enumerate(value))


def alias_candidates(value, salt):
    yield alias(value, salt)
    for attempt in range(1, 1024):
        yield alias(value, salt + b"\0retry" + attempt.to_bytes(4, "big"))


def reflection_base(value):
    return value.decode("utf-8").removeprefix("$__lazy_storage_$_").lstrip("_")


def type_aliases(names, salt, fields=()):
    aliases, used = {}, set(names)
    for name in sorted(names):
        for candidate in alias_candidates(name, salt):
            if candidate not in used and reflection_base(candidate) not in fields:
                aliases[name] = candidate
                used.add(candidate)
                break
        else:
            raise ValueError("unable to generate distinct type aliases")
    return aliases


def plan(data, types, fields, ivars=()):
    edits, stats = {}, {}
    type_bytes = {name.encode() for name in types}
    for image in images(data):
        aliases = type_aliases(type_bytes, image.uuid, fields)

        def replace(off, value, category):
            replacement = aliases.get(value)
            if replacement is None:
                if reflection_base(value) in fields:
                    # Preserve a common alias for the same raw label across sections.
                    for candidate in alias_candidates(value, image.uuid):
                        if reflection_base(candidate) not in fields:
                            replacement = candidate
                            break
                    else:
                        raise ValueError("unable to generate private reflection alias")
                    aliases[value] = replacement
                else:
                    replacement = alias(value, image.uuid)
            if replacement == value:
                raise ValueError("unchanged private name")
            for index, byte in enumerate(replacement):
                at = off + index
                if at in edits and edits[at] != byte:
                    raise ValueError("overlapping metadata replacements disagree")
                edits[at] = byte
            stats[category] = stats.get(category, 0) + 1

        for off, name in image.descriptors():
            if name in type_bytes:
                replace(off, name, "type_names")
        for section, _, _, length, off, _ in image.sections:
            segment = data[off:off + length]
            if section == b"__swift5_reflstr":
                cursor = 0
                for value in segment.split(b"\0"):
                    if reflection_base(value) in fields:
                        replace(off + cursor, value, "reflection_labels")
                    cursor += len(value) + 1
            elif section == b"__objc_methname":
                cursor = 0
                for value in segment.split(b"\0"):
                    if value.decode("utf-8") in ivars:
                        replace(off + cursor, value, "ivar_labels")
                    cursor += len(value) + 1
            elif section == b"__swift5_typeref":
                # Only explicitly Deck-qualified textual manglings. Symbolic
                # references follow the descriptors and need no byte changes.
                for match in re.finditer(rb"4Deck[^\x00]*", segment):
                    for token in sorted(type_bytes, key=len, reverse=True):
                        for found in re.finditer(rb"(?<![0-9])" + str(len(token)).encode() + re.escape(token), match[0]):
                            start = off + match.start() + found.end() - len(token)
                            replace(start, token, "type_references")
            elif section == b"__cstring":
                for match in FILE_ID.finditer(segment):
                    replace(off + match.start(), match[0], "source_paths")
                # Swift also constant-folds type descriptions into diagnostics.
                # Exclude AppIntents types and ordinary strings/error domains by
                # requiring every component to name an eligible Swift type.
                for match in re.finditer(rb"\bDeck\.(?:[A-Z][A-Za-z0-9_]*)(?:\.[A-Z][A-Za-z0-9_]*)*", segment):
                    parts = match[0].split(b".")[1:]
                    if not all(part in type_bytes for part in parts):
                        continue
                    cursor = off + match.start() + 5
                    for part in parts:
                        replace(cursor, part, "diagnostic_type_names")
                        cursor += len(part) + 1
                for match in re.finditer(rb"\(([A-Za-z_][A-Za-z0-9_]*) in _[0-9A-F]{32}\)", segment):
                    if match[1] in type_bytes:
                        replace(off + match.start(), match[0], "private_type_diagnostics")
    return edits, stats


def scrub(path, sources, verify=False):
    data = path.read_bytes()
    names = source_names(sources)
    # Validate the complete image before invoking the external metadata decoder.
    images(data)
    ivars = ivar_labels(path, names[1])
    edits, stats = plan(data, *names, ivars)
    if verify:
        if edits:
            raise ValueError("readable private metadata remains: " + json.dumps(stats))
        return stats
    updated = bytearray(data)
    for off, byte in edits.items():
        updated[off] = byte
    # Reparse and rescan before any write, including all universal slices.
    if plan(bytes(updated), *names, ivars)[0]:
        raise ValueError("metadata verification failed before write")
    if edits:
        fd, temp = tempfile.mkstemp(prefix=".deck-scrub-", dir=path.parent)
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(updated)
            os.chmod(temp, path.stat().st_mode)
            os.replace(temp, path)
        finally:
            if os.path.exists(temp):
                os.unlink(temp)
    return stats


def audit_app(app, sources, before_strip=False):
    import plistlib
    with (app / "Contents/Info.plist").open("rb") as stream:
        executable = plistlib.load(stream)["CFBundleExecutable"]
    main = app / "Contents/MacOS" / executable
    scrub(main, sources, verify=True)
    findings, measured = [], []
    for path in sorted(app.rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        relative = str(path.relative_to(app))
        if ".release-protection" in path.relative_to(app).parts:
            findings.append(relative + ": private build support in app bundle")
        if path.suffix in BUILD_SUFFIXES or ".dSYM/" in relative or path.name.endswith(".debug.dylib") or path.name == "__preview.dylib":
            findings.append(relative + ": build artifact")
        with path.open("rb") as stream:
            magic = stream.read(4)
        if magic not in (MAGIC, FAT, FAT64):
            continue
        data = path.read_bytes()
        if before_strip and path == main:
            # Run the same Apple strip on an external copy. Keep the actual
            # linked image untouched until Xcode has generated its private dSYM.
            with tempfile.TemporaryDirectory(prefix="deck-strip-audit-") as temp:
                copy = Path(temp) / "image"
                copy.write_bytes(data)
                subprocess.run(["xcrun", "strip", "-u", "-r", str(copy)], check=True, capture_output=True)
                data = copy.read_bytes()
        for image in images(data):
            sizes = {}
            for name, segment, _, length, _, flags in image.sections:
                sizes[segment.decode("ascii") + "," + name.decode("ascii")] = length
                if length and (segment in (b"__DWARF", b"__LLVM", b"__LLVM_COV")
                               or name in (b"__swift_ast", b"__bitcode", b"__bundle", b"__cmdline")
                               or flags & 0x02000000):
                    findings.append(relative + ": embedded debug/Swift AST/LLVM data")
            for command, off, size in image.commands:
                if path == main and command in (0x26, 0x80000033):
                    if size != 16:
                        raise ValueError("invalid optional map/export command")
                    start, length = image.unpack("<II", off + 8)
                    image.check(start, length)
                    if any(data[image.base + start:image.base + start + length]):
                        findings.append(relative + ": optional function map/export names")
                if command != 2:
                    continue
                if size != 24:
                    raise ValueError("invalid symbol table command")
                symoff, count, stroff, strsize = image.unpack("<IIII", off + 8)
                image.check(symoff, count * 16)
                image.check(stroff, strsize)
                for index in range(count):
                    string_index, kind = image.unpack("<IB", symoff + index * 16)
                    if string_index >= strsize:
                        raise ValueError("invalid symbol string index")
                    end = data.find(b"\0", image.base + stroff + string_index, image.base + stroff + strsize)
                    if end < 0:
                        raise ValueError("unterminated symbol string")
                    name = data[image.base + stroff + string_index:end]
                    debug = kind & 0xE0 and (kind != 0x3C or name != b"radr://5614542")
                    if debug or (path == main and kind & 0x0E in (2, 10, 14) and name.startswith((b"_$s", b"_$S", b"__T"))):
                        findings.append(relative + ": unstripped debug/application Swift symbols")
                        break
            measured.append({"image": relative, "cpu": image.cpu,
                             "arch": {0x01000007: "x86_64", 0x0100000C: "arm64"}.get(image.cpu, "unknown"),
                             "sections": sizes})
    if findings:
        raise ValueError("Release audit failed: " + "; ".join(sorted(set(findings))))
    return {"images": measured, "audit": "passed"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--sources", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--verify", action="store_true")
    parser.add_argument("--audit-app", action="store_true")
    parser.add_argument("--before-strip", action="store_true")
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    try:
        result = audit_app(args.path, args.sources, args.before_strip) if args.audit_app else scrub(args.path, args.sources, args.verify)
        output = json.dumps(result, ensure_ascii=False, sort_keys=True)
        if args.report:
            args.report.parent.mkdir(parents=True, exist_ok=True)
            args.report.write_text(output + "\n", encoding="utf-8")
        print(output)
    except (OSError, ValueError, struct.error, UnicodeError, KeyError, subprocess.CalledProcessError) as error:
        if args.report:
            args.report.parent.mkdir(parents=True, exist_ok=True)
            args.report.write_text(json.dumps({"audit": "failed", "error": str(error)}) + "\n", encoding="utf-8")
        print("Deck Release protection: " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

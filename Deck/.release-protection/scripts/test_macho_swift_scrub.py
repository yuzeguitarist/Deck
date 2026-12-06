"""Real compiler/runtime regression tests plus fail-closed parser checks."""

import hashlib
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import macho_swift_scrub as tool
from macho_ivar_scrub import parse_ivar_labels


class ProtectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="deck-metadata-tests-")
        cls.root = Path(cls.temp.name)
        cls.sources = Path(__file__).parent / "fixtures"
        cls.binary = cls.root / "probe"
        subprocess.run(["xcrun", "swiftc", "-O", "-g", "-parse-as-library", "-module-name", "Deck",
                        "-Xlinker", "-no_exported_symbols", "-Xlinker", "-no_function_starts",
                        *map(str, sorted(cls.sources.glob("*.swift"))), "-o", str(cls.binary)],
                       check=True, capture_output=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def copy_binary(self, name):
        path = self.root / name
        shutil.copy2(self.binary, path)
        return path

    def run_probe(self, path):
        subprocess.run(["codesign", "--force", "--sign", "-", str(path)], check=True, capture_output=True)
        result = subprocess.run([str(path)], check=True, capture_output=True, text=True)
        self.assertIn("runtime probe passed", result.stdout)

    def test_runtime_and_idempotence(self):
        binary = self.copy_binary("runtime")
        self.run_probe(binary)
        before = binary.read_bytes()
        stats = tool.scrub(binary, self.sources)
        self.assertGreater(stats["type_names"], 0)
        self.assertGreater(stats["reflection_labels"], 0)
        after = binary.read_bytes()
        self.assertEqual(len(before), len(after))
        # Independent whole-string scan catches descriptors which a runtime
        # registration-table-only verifier would silently miss.
        for image in tool.images(after):
            for name, _, _, length, off, _ in image.sections:
                if name != b"__const":
                    continue
                strings = set(after[off:off + length].split(b"\0"))
                self.assertFalse(strings & {name.encode() for name in tool.source_names(self.sources)[0]})
        for first, second in zip(tool.images(before), tool.images(after)):
            for section in first.sections:
                name, _, _, length, off, _ = section
                if name == b"__objc_classname":
                    self.assertEqual(before[off:off + length], after[off:off + length])
            self.assertEqual(first.uuid, second.uuid)
        self.assertEqual(tool.scrub(binary, self.sources, verify=True), {})
        digest = hashlib.sha256(binary.read_bytes()).digest()
        self.assertEqual(tool.scrub(binary, self.sources), {})
        self.assertEqual(hashlib.sha256(binary.read_bytes()).digest(), digest)
        self.run_probe(binary)

    def test_universal_slices_and_thinning(self):
        intel = self.root / "intel"
        subprocess.run(["xcrun", "swiftc", "-target", "x86_64-apple-macos14", "-O", "-g",
                        "-Xlinker", "-no_exported_symbols", "-Xlinker", "-no_function_starts",
                        "-parse-as-library", "-module-name", "Deck",
                        *map(str, sorted(self.sources.glob("*.swift"))), "-o", str(intel)],
                       check=True, capture_output=True)
        binary = self.root / "universal"
        subprocess.run(["xcrun", "lipo", "-create", str(self.binary), str(intel), "-output", str(binary)],
                       check=True, capture_output=True)
        self.assertEqual(len(tool.images(binary.read_bytes())), 2)
        stats = tool.scrub(binary, self.sources)
        self.assertGreater(stats["type_names"], 0)
        self.run_probe(binary)
        for arch in ("arm64", "x86_64"):
            thin = self.root / ("thin-" + arch)
            subprocess.run(["xcrun", "lipo", str(binary), "-thin", arch, "-output", str(thin)],
                           check=True, capture_output=True)
            self.assertEqual(tool.scrub(thin, self.sources, verify=True), {})

    def test_verification_rejects_unprotected_binary(self):
        with self.assertRaisesRegex(ValueError, "readable private metadata"):
            tool.scrub(self.binary, self.sources, verify=True)

    def test_truncated_commands_do_not_write(self):
        binary = self.copy_binary("truncated")
        data = bytearray(binary.read_bytes())
        struct.pack_into("<I", data, 36, len(data))
        binary.write_bytes(data)
        before = binary.read_bytes()
        with self.assertRaises(ValueError):
            tool.scrub(binary, self.sources)
        self.assertEqual(binary.read_bytes(), before)

    def test_universal_slice_must_not_escape_its_bounds(self):
        raw = self.binary.read_bytes()
        header = struct.pack(">II", 0xCAFEBABE, 1)
        arch = struct.pack(">IIIII", 0x0100000C, 0, 32, 32, 0)
        bad = header + arch + b"\0" * 4 + raw
        with self.assertRaises(ValueError):
            tool.images(bad)

    def test_empty_source_policy_rejected(self):
        empty = self.root / "empty"
        empty.mkdir(exist_ok=True)
        with self.assertRaisesRegex(ValueError, "no Swift sources"):
            tool.scrub(self.binary, empty)

    def test_type_alias_collisions_are_resolved_deterministically(self):
        names = {b"L", b"U", b"PrivateType"}
        salt = next(i.to_bytes(4, "big") for i in range(10000)
                    if tool.alias(b"L", i.to_bytes(4, "big")) == tool.alias(b"U", i.to_bytes(4, "big")))
        aliases = tool.type_aliases(names, salt)
        self.assertEqual(aliases, tool.type_aliases(set(reversed(sorted(names))), salt))
        self.assertEqual(len(set(aliases.values())), len(names))
        self.assertFalse(set(aliases.values()) & names)
        self.assertTrue(all(len(name) == len(value) for name, value in aliases.items()))
        reserved = tool.reflection_base(aliases[b"PrivateType"])
        revised = tool.type_aliases(names, salt, {reserved})
        self.assertNotIn(reserved, {tool.reflection_base(value) for value in revised.values()})

    def test_reflection_alias_does_not_create_protected_name(self):
        salt = b"panel-alias!" + (553_527).to_bytes(4, "big")
        self.assertEqual(tool.alias(b"peer", salt), b"snap")
        label = b"peer\0"
        data = label * 2
        image = SimpleNamespace(uuid=salt, descriptors=lambda: (), sections=(
            (b"__swift5_reflstr", b"__TEXT", 0, len(label), 0, 0),
            (b"__objc_methname", b"__TEXT", 0, len(label), len(label), 0),
        ))
        fields = {"peer", "snap"}
        with patch.object(tool, "images", return_value=[image]):
            edits, _ = tool.plan(data, set(), fields, fields)
            updated = bytes(edits.get(off, byte) for off, byte in enumerate(data))
            self.assertEqual(updated[:len(label)], updated[len(label):])
            self.assertNotIn(tool.reflection_base(updated[:len(label) - 1]), fields)
            self.assertEqual(tool.plan(updated, set(), fields, fields), ({}, {}))

    def test_support_and_benchmarks_are_not_shipping_sources(self):
        root = self.root / "source-policy"
        root.mkdir()
        (root / "App.swift").write_text("struct ShippingState { var shippingCounter: Int }", encoding="utf-8")
        for directory in (".release-protection", ".benchmarks", "Benchmarks"):
            target = root / directory
            target.mkdir()
            (target / "Probe.swift").write_text("struct PrivateProbe { var excludedCounter: Int }", encoding="utf-8")
        types, fields = tool.source_names(root)
        self.assertEqual(types, {"ShippingState"})
        self.assertEqual(fields, {"shippingCounter"})

    def test_shipping_audit_and_nested_artifact(self):
        import plistlib
        app = self.root / "Probe.app"
        executable = app / "Contents/MacOS/Probe"
        executable.parent.mkdir(parents=True)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Probe"}))
        shutil.copy2(self.binary, executable)
        tool.scrub(executable, self.sources)
        digest = hashlib.sha256(executable.read_bytes()).digest()
        self.assertEqual(tool.audit_app(app, self.sources, before_strip=True)["audit"], "passed")
        self.assertEqual(hashlib.sha256(executable.read_bytes()).digest(), digest)
        subprocess.run(["xcrun", "strip", "-u", "-r", str(executable)], check=True, capture_output=True)
        self.assertEqual(tool.audit_app(app, self.sources)["audit"], "passed")
        artifact = app / "Contents/Resources/nested/Foo.swiftmodule"
        artifact.parent.mkdir(parents=True)
        artifact.write_bytes(b"private build information")
        with self.assertRaisesRegex(ValueError, "build artifact"):
            tool.audit_app(app, self.sources)
        artifact.unlink()
        support = app / "Contents/Resources/.release-protection/README.md"
        support.parent.mkdir(parents=True)
        support.write_text("private build tooling", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "private build support"):
            tool.audit_app(app, self.sources)

    def test_debug_build_phase_is_a_noop(self):
        result = subprocess.run(["/bin/sh", str(Path(__file__).parent / "protect_release.sh")],
                                env={**os.environ, "CONFIGURATION": "Debug"}, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_app_intents_policy_preserves_runtime_names(self):
        types, fields = tool.source_names(self.sources)
        self.assertNotIn("RuntimeBoundIntent", types)
        self.assertNotIn("retainedParameter", fields)
        self.assertIn("ProtectedSnapshot", types)

    def test_ivar_selector_and_suffix_sharing_excluded(self):
        metadata = "\n".join([
            "        name 0x100000 _TtC4Deck12ProtectedBox",
            "        ivars 0x100100",
            "            count 3",
            "            name 0x100200 privateCounter",
            "            name 0x100220 sharedSelector",
            "            name 0x100240 _suffixName",
            "Contents of (__DATA,__objc_selrefs) section",
            "    0x100220 sharedSelector",
            "    0x100241 suffixName",
        ])
        self.assertEqual(parse_ivar_labels(metadata, {"privateCounter", "sharedSelector", "suffixName"}),
                         {"privateCounter"})
        with self.assertRaisesRegex(ValueError, "incomplete"):
            parse_ivar_labels(metadata.replace("count 3", "count 4"), {"privateCounter"})

    def test_release_build_phase_rejects_disabled_stripping(self):
        result = subprocess.run(["/bin/sh", str(Path(__file__).parent / "protect_release.sh")],
                                env={**os.environ, "CONFIGURATION": "Release", "STRIP_STYLE": "debugging"},
                                capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"Release requires", result.stderr)


if __name__ == "__main__":
    unittest.main()

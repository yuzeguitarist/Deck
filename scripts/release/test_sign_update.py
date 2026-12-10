# Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
import base64
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sign_update  # noqa: E402


class SignUpdateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.openssl = sign_update.find_openssl()
        self.priv = self.root / "test-priv.pem"
        subprocess.run(
            [self.openssl, "genpkey", "-algorithm", "ED25519", "-out", str(self.priv)],
            check=True,
            capture_output=True,
        )
        der = subprocess.check_output(
            [self.openssl, "pkey", "-in", str(self.priv), "-pubout", "-outform", "DER"],
            stderr=subprocess.DEVNULL,
        )
        self.pub_b64 = base64.b64encode(der[-32:]).decode("ascii")
        self.dmg = self.root / "Deck.dmg"
        self.dmg.write_bytes(b"fake-dmg-bytes-for-unit-test")
        self.sig = self.root / "Deck.dmg.sig"

    def tearDown(self):
        self.tmp.cleanup()

    def test_sign_and_verify_roundtrip(self):
        env = sign_update.sign_artifact(self.dmg, "v1.4.8", self.priv, self.sig)
        self.assertEqual(env["version"], "1.4.8")
        self.assertEqual(env["file"], "Deck.dmg")
        verified = sign_update.verify_artifact(
            self.dmg, "1.4.8", self.sig, public_keys={sign_update.DEFAULT_KEY_ID: self.pub_b64}
        )
        self.assertEqual(verified["sha256"], env["sha256"])

    def test_rejects_version_rollback_substitution(self):
        sign_update.sign_artifact(self.dmg, "1.4.8", self.priv, self.sig)
        with self.assertRaises(ValueError):
            sign_update.verify_artifact(
                self.dmg, "1.4.9", self.sig, public_keys={sign_update.DEFAULT_KEY_ID: self.pub_b64}
            )

    def test_rejects_tampered_artifact(self):
        sign_update.sign_artifact(self.dmg, "1.4.8", self.priv, self.sig)
        self.dmg.write_bytes(b"tampered-dmg")
        with self.assertRaises(ValueError):
            sign_update.verify_artifact(
                self.dmg, "1.4.8", self.sig, public_keys={sign_update.DEFAULT_KEY_ID: self.pub_b64}
            )

    def test_rejects_tampered_signature_envelope(self):
        sign_update.sign_artifact(self.dmg, "1.4.8", self.priv, self.sig)
        data = json.loads(self.sig.read_text(encoding="utf-8"))
        raw = bytearray(base64.b64decode(data["signature"]))
        raw[0] ^= 0xFF
        data["signature"] = base64.b64encode(bytes(raw)).decode("ascii")
        self.sig.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaises(ValueError):
            sign_update.verify_artifact(
                self.dmg, "1.4.8", self.sig, public_keys={sign_update.DEFAULT_KEY_ID: self.pub_b64}
            )

    def test_pinned_public_key_is_valid_32_bytes(self):
        raw = base64.b64decode(sign_update.PINNED_PUBLIC_KEYS[sign_update.DEFAULT_KEY_ID], validate=True)
        self.assertEqual(len(raw), 32)


if __name__ == "__main__":
    unittest.main()

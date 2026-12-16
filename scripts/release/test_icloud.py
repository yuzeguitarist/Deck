# Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
import base64
from datetime import datetime, timedelta, timezone
from pathlib import Path
import plistlib
import sys
import tempfile
import types
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import icloud  # noqa: E402


NOW = datetime(2026, 12, 16, 12, 0, tzinfo=timezone.utc)
CERT = b"fake-developer-id-cert-der-bytes"


def sample_profile(**overrides) -> dict:
    entitlements = {
        "com.apple.application-identifier": "9A3Z3BZGG8.com.yuzeguitar.Deck",
        "com.apple.developer.team-identifier": "9A3Z3BZGG8",
        "com.apple.developer.aps-environment": "production",
        "com.apple.developer.icloud-container-identifiers": ["iCloud.app.deckclip.Deck"],
        "com.apple.developer.icloud-container-environment": ["Production"],
        "com.apple.developer.icloud-services": "*",
        "keychain-access-groups": ["9A3Z3BZGG8.*"],
    }
    entitlements.update(overrides.pop("entitlements", {}))
    profile = {
        "Name": "Deck Developer ID",
        "TeamIdentifier": ["9A3Z3BZGG8"],
        "ExpirationDate": NOW + timedelta(days=365),
        "DeveloperCertificates": [CERT],
        "Entitlements": entitlements,
    }
    profile.update(overrides)
    return profile


class ReleaseICloudTests(unittest.TestCase):
    def test_valid_developer_id_profile_passes(self):
        icloud.validate_profile_data(sample_profile(), team="9A3Z3BZGG8", identity_certs={CERT}, now=NOW)
        # Single-string environment and explicit CloudKit list are also valid.
        profile = sample_profile(
            entitlements={
                "com.apple.developer.icloud-container-environment": "Production",
                "com.apple.developer.icloud-services": ["CloudKit"],
                "keychain-access-groups": ["9A3Z3BZGG8.com.yuzeguitar.Deck"],
            }
        )
        icloud.validate_profile_data(profile, team="9A3Z3BZGG8", identity_certs={CERT}, now=NOW)

    def test_rejects_development_and_invalid_profiles(self):
        cases = {
            "expired": sample_profile(ExpirationDate=NOW - timedelta(seconds=1)),
            "development": sample_profile(entitlements={"com.apple.developer.aps-environment": "development"}),
            "get-task-allow": sample_profile(entitlements={"get-task-allow": True}),
            "Production": sample_profile(entitlements={"com.apple.developer.icloud-container-environment": ["Development"]}),
            "container": sample_profile(entitlements={"com.apple.developer.icloud-container-identifiers": ["iCloud.other"]}),
            "CloudKit": sample_profile(entitlements={"com.apple.developer.icloud-services": ["CloudDocuments"]}),
            "keychain-access-groups": sample_profile(entitlements={"keychain-access-groups": ["OTHER.com.yuzeguitar.Deck"]}),
            "certificate": sample_profile(DeveloperCertificates=[b"another-cert"]),
            "application-identifier": sample_profile(entitlements={"com.apple.application-identifier": "9A3Z3BZGG8.other"}),
            "team": sample_profile(TeamIdentifier=["OTHERTEAM0"]),
        }
        for expected, profile in cases.items():
            with self.subTest(expected):
                with self.assertRaises(icloud.Problem) as raised:
                    icloud.validate_profile_data(profile, team="9A3Z3BZGG8", identity_certs={CERT}, now=NOW)
                self.assertIn(expected, str(raised.exception))

    def test_find_profile_picks_newest_valid_profile(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            invalid = root / "dev.provisionprofile"
            older = root / "older.provisionprofile"
            newer = root / "newer.provisionprofile"
            for path in (invalid, older, newer):
                path.write_bytes(b"stub")
            profiles = {
                invalid: sample_profile(entitlements={"com.apple.developer.aps-environment": "development"}),
                older: sample_profile(ExpirationDate=NOW + timedelta(days=30)),
                newer: sample_profile(ExpirationDate=NOW + timedelta(days=300)),
            }
            found = icloud.find_profile(
                team="9A3Z3BZGG8",
                identity_certs={CERT},
                search_dirs=(root,),
                decoder=profiles.__getitem__,
                now=NOW,
            )
            self.assertEqual(found, newer)

    def test_render_and_verify_entitlements_roundtrip(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            template = root / "Deck-iCloud.entitlements"
            output = root / "resolved.entitlements"
            template_data = {
                "com.apple.developer.aps-environment": "$(DECK_APS_ENVIRONMENT)",
                "com.apple.developer.icloud-container-environment": "$(DECK_ICLOUD_ENVIRONMENT)",
                "com.apple.developer.icloud-container-identifiers": ["iCloud.app.deckclip.Deck"],
                "com.apple.developer.icloud-services": ["CloudKit"],
                "com.apple.security.app-sandbox": False,
                "com.apple.security.files.user-selected.read-write": True,
                "keychain-access-groups": ["$(AppIdentifierPrefix)com.yuzeguitar.Deck"],
            }
            with template.open("wb") as file:
                plistlib.dump(template_data, file, fmt=plistlib.FMT_XML)

            base = root / "base.entitlements"
            with base.open("wb") as file:
                plistlib.dump(
                    {
                        "com.apple.security.network.client": True,
                        "com.apple.security.network.server": True,
                    },
                    file,
                    fmt=plistlib.FMT_XML,
                )

            resolved = icloud.render_entitlements(template, output, team="9A3Z3BZGG8", base_path=base)
            with output.open("rb") as file:
                loaded = plistlib.load(file)
            self.assertEqual(loaded, resolved)
            self.assertTrue(loaded["com.apple.security.network.client"])
            self.assertTrue(loaded["com.apple.security.network.server"])
            icloud.verify_signed_entitlements(loaded, team="9A3Z3BZGG8")

            tampered = dict(loaded)
            tampered["com.apple.developer.icloud-container-environment"] = "Development"
            with self.assertRaises(icloud.Problem):
                icloud.verify_signed_entitlements(tampered, team="9A3Z3BZGG8")

    def test_identity_certificates_supports_sha1_hash_and_common_name(self):
        other = b"other-developer-id-cert-der-bytes"
        cert_fingerprint = "A" * 40
        other_fingerprint = "B" * 40
        security_output = (
            f"SHA-256 hash: {'1' * 64}\n"
            f"SHA-1 hash: {cert_fingerprint}\n"
            "-----BEGIN CERTIFICATE-----\n"
            + base64.b64encode(CERT).decode("ascii")
            + "\n-----END CERTIFICATE-----\n"
            f"SHA-256 hash: {'2' * 64}\n"
            f"SHA-1 hash: {other_fingerprint}\n"
            "-----BEGIN CERTIFICATE-----\n"
            + base64.b64encode(other).decode("ascii")
            + "\n-----END CERTIFICATE-----\n"
        )
        commands = []

        def fake_runner(command, **_kwargs):
            commands.append(command)
            return types.SimpleNamespace(returncode=0, stdout=security_output)

        matched = icloud.identity_certificates(cert_fingerprint.lower(), runner=fake_runner)
        self.assertEqual(matched, {CERT})
        self.assertEqual(commands[-1], ["/usr/bin/security", "find-certificate", "-Z", "-a", "-p"])

        self.assertEqual(icloud.identity_certificates("0" * 40, runner=fake_runner), set())

        by_name = icloud.identity_certificates("Developer ID Application: Deck (9A3Z3BZGG8)", runner=fake_runner)
        self.assertEqual(by_name, {CERT, other})
        self.assertEqual(
            commands[-1],
            ["/usr/bin/security", "find-certificate", "-c", "Developer ID Application: Deck (9A3Z3BZGG8)", "-a", "-p"],
        )


if __name__ == "__main__":
    unittest.main()

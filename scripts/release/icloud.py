#!/usr/bin/env python3
# Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
"""Validates Developer ID provisioning profiles and renders Production iCloud entitlements for Deck releases.

    python3 scripts/release/icloud.py find --team 9A3Z3BZGG8 [--identity "Developer ID Application: ..."]
    python3 scripts/release/icloud.py validate --profile path/to/Deck.provisionprofile --team 9A3Z3BZGG8 [--identity ...]
    python3 scripts/release/icloud.py render --template Config/Deck-iCloud.entitlements --output path.plist --team 9A3Z3BZGG8
    python3 scripts/release/icloud.py verify --entitlements path.plist --profile path/to/embedded.provisionprofile --team 9A3Z3BZGG8
"""

import argparse
import base64
from datetime import datetime, timezone
from pathlib import Path
import plistlib
import re
import subprocess
import sys


BUNDLE_IDENTIFIER = "com.yuzeguitar.Deck"
CONTAINER_IDENTIFIER = "iCloud.app.deckclip.Deck"
DEFAULT_PROFILE_DIRS = (
    Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
    Path.home() / "Library/MobileDevice/Provisioning Profiles",
)
PLACEHOLDER_RE = re.compile(r"\$\([^)]+\)")
SHA1_HASH_RE = re.compile(r"^[0-9A-Fa-f]{40}$")
PEM_CERT_RE = re.compile(
    r"-----BEGIN CERTIFICATE-----\s*(.*?)\s*-----END CERTIFICATE-----",
    re.S,
)


class Problem(Exception):
    pass


def decode_profile(profile_path: Path) -> dict:
    """Extracts and parses the embedded plist of a CMS-signed .provisionprofile."""
    if not profile_path.is_file():
        raise Problem(f"provisioning profile not found: {profile_path}")
    result = subprocess.run(
        ["/usr/bin/security", "cms", "-D", "-i", str(profile_path)],
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        detail = result.stderr.decode("utf-8", errors="replace").strip()
        raise Problem(f"could not decode provisioning profile {profile_path}: {detail}")
    try:
        data = plistlib.loads(result.stdout)
    except Exception as error:
        raise Problem(f"invalid plist in provisioning profile {profile_path}: {error}") from error
    if not isinstance(data, dict):
        raise Problem(f"unexpected provisioning profile payload in {profile_path}")
    return data


def parse_security_certificates(output: str, *, sha1_hash: str | None = None) -> set[bytes]:
    """Parses PEM certificates from `security find-certificate`, optionally filtering by SHA-1 header."""
    if sha1_hash is None:
        return {base64.b64decode("".join(match.split())) for match in PEM_CERT_RE.findall(output)}
    target = sha1_hash.upper()
    certs: set[bytes] = set()
    current_sha1: str | None = None
    in_pem = False
    pem_lines: list[str] = []
    for line in output.splitlines():
        stripped = line.strip()
        if not in_pem:
            if stripped.startswith("SHA-1 hash:"):
                current_sha1 = stripped.split(":", 1)[1].strip().upper()
            elif stripped == "-----BEGIN CERTIFICATE-----":
                in_pem = True
                pem_lines = []
        elif stripped == "-----END CERTIFICATE-----":
            in_pem = False
            if current_sha1 == target:
                certs.add(base64.b64decode("".join(pem_lines)))
            current_sha1 = None
            pem_lines = []
        else:
            pem_lines.append(stripped)
    return certs


def identity_certificates(identity: str, *, runner=subprocess.run) -> set[bytes]:
    """Reads DER certificate bytes for a signing identity (common name or 40-char SHA-1 hash)."""
    cleaned = identity.strip()
    if not cleaned:
        return set()
    if SHA1_HASH_RE.fullmatch(cleaned):
        command = ["/usr/bin/security", "find-certificate", "-Z", "-a", "-p"]
        sha1_filter = cleaned.upper()
    else:
        command = ["/usr/bin/security", "find-certificate", "-c", cleaned, "-a", "-p"]
        sha1_filter = None
    result = runner(
        command,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return set()
    return parse_security_certificates(result.stdout, sha1_hash=sha1_filter)


def _as_utc(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


def _list_values(value) -> list:
    if isinstance(value, list):
        return value
    if value is None:
        return []
    return [value]


def _authorizes_keychain_group(allowed: list, expected: str, team: str) -> bool:
    return expected in allowed or f"{team}.*" in allowed or "*" in allowed


def validate_profile_data(
    profile: dict,
    *,
    team: str,
    bundle_id: str = BUNDLE_IDENTIFIER,
    container: str = CONTAINER_IDENTIFIER,
    identity_certs: set[bytes] | None = None,
    now: datetime | None = None,
) -> None:
    """Checks that a provisioning profile authorizes a Developer ID Production iCloud build."""
    expected_app_id = f"{team}.{bundle_id}"
    current = _as_utc(now or datetime.now(timezone.utc))

    expiration = profile.get("ExpirationDate")
    if not isinstance(expiration, datetime):
        raise Problem("provisioning profile has no ExpirationDate")
    if _as_utc(expiration) <= current:
        raise Problem(f"provisioning profile expired on {_as_utc(expiration).isoformat()}")

    teams = _list_values(profile.get("TeamIdentifier"))
    if team not in teams:
        raise Problem(f"provisioning profile team {teams!r} does not include {team}")

    entitlements = profile.get("Entitlements")
    if not isinstance(entitlements, dict):
        raise Problem("provisioning profile has no Entitlements dictionary")

    if entitlements.get("get-task-allow"):
        raise Problem("provisioning profile allows debugging (get-task-allow); need a Developer ID profile")

    app_id = entitlements.get("com.apple.application-identifier")
    if app_id != expected_app_id:
        raise Problem(f"provisioning profile application-identifier is {app_id!r}, expected {expected_app_id!r}")

    team_id = entitlements.get("com.apple.developer.team-identifier")
    if team_id != team:
        raise Problem(f"provisioning profile team-identifier is {team_id!r}, expected {team!r}")

    aps = entitlements.get("com.apple.developer.aps-environment")
    if aps != "production":
        raise Problem(f"provisioning profile aps-environment is {aps!r}, expected 'production'")

    containers = _list_values(entitlements.get("com.apple.developer.icloud-container-identifiers"))
    if container not in containers:
        raise Problem(f"provisioning profile does not authorize CloudKit container {container!r}")

    environments = _list_values(entitlements.get("com.apple.developer.icloud-container-environment"))
    if "Production" not in environments:
        raise Problem(f"provisioning profile icloud-container-environment {environments!r} does not allow 'Production'")

    services = _list_values(entitlements.get("com.apple.developer.icloud-services"))
    if "*" not in services and "CloudKit" not in services:
        raise Problem(f"provisioning profile icloud-services {services!r} does not allow CloudKit")

    keychain_groups = _list_values(entitlements.get("keychain-access-groups"))
    if not _authorizes_keychain_group(keychain_groups, expected_app_id, team):
        raise Problem(f"provisioning profile keychain-access-groups {keychain_groups!r} does not allow {expected_app_id!r}")

    if identity_certs is not None:
        if not identity_certs:
            raise Problem("could not read certificate bytes for the selected signing identity")
        profile_certs = {bytes(cert) for cert in _list_values(profile.get("DeveloperCertificates")) if isinstance(cert, (bytes, bytearray))}
        if not (identity_certs & profile_certs):
            raise Problem("provisioning profile does not match the Developer ID signing certificate")


def find_profile(
    *,
    team: str,
    bundle_id: str = BUNDLE_IDENTIFIER,
    container: str = CONTAINER_IDENTIFIER,
    identity_certs: set[bytes] | None = None,
    search_dirs: tuple[Path, ...] = DEFAULT_PROFILE_DIRS,
    decoder=decode_profile,
    now: datetime | None = None,
) -> Path:
    """Finds the newest valid Developer ID iCloud provisioning profile in search_dirs."""
    candidates: list[tuple[datetime, Path]] = []
    reasons: list[str] = []
    for folder in search_dirs:
        if not folder.is_dir():
            continue
        for path in sorted(folder.glob("*.provisionprofile")):
            try:
                profile = decoder(path)
                validate_profile_data(
                    profile,
                    team=team,
                    bundle_id=bundle_id,
                    container=container,
                    identity_certs=identity_certs,
                    now=now,
                )
            except Problem as error:
                reasons.append(f"{path.name}: {error}")
                continue
            candidates.append((_as_utc(profile["ExpirationDate"]), path))

    if not candidates:
        detail = f" ({'; '.join(reasons[:5])})" if reasons else ""
        raise Problem(
            f"no valid Developer ID provisioning profile found for {team}.{bundle_id} with Production CloudKit{detail}. "
            "Create a Developer ID Application profile for com.yuzeguitar.Deck in Apple Developer and set PROVISIONING_PROFILE or install it."
        )
    candidates.sort(key=lambda item: item[0], reverse=True)
    return candidates[0][1]


def _substitute_placeholders(value, replacements: dict[str, str]):
    if isinstance(value, str):
        for old, new in replacements.items():
            value = value.replace(old, new)
        match = PLACEHOLDER_RE.search(value)
        if match:
            raise Problem(f"unresolved entitlement placeholder {match.group(0)!r} in {value!r}")
        return value
    if isinstance(value, list):
        return [_substitute_placeholders(item, replacements) for item in value]
    if isinstance(value, dict):
        return {k: _substitute_placeholders(v, replacements) for k, v in value.items()}
    return value


def render_entitlements(
    template_path: Path,
    output_path: Path,
    *,
    team: str,
    bundle_id: str = BUNDLE_IDENTIFIER,
    base_path: Path | None = None,
    aps_environment: str = "production",
    icloud_environment: str = "Production",
) -> dict:
    """Resolves Config/Deck-iCloud.entitlements (merging optional base entitlements) for Developer ID signing."""
    merged: dict = {}
    if base_path is not None and base_path.is_file():
        with base_path.open("rb") as file:
            base = plistlib.load(file)
        if not isinstance(base, dict):
            raise Problem(f"unexpected base entitlements: {base_path}")
        merged.update(base)

    with template_path.open("rb") as file:
        raw = plistlib.load(file)
    if not isinstance(raw, dict):
        raise Problem(f"unexpected entitlements template: {template_path}")

    replacements = {
        "$(DECK_APS_ENVIRONMENT)": aps_environment,
        "$(DECK_ICLOUD_ENVIRONMENT)": icloud_environment,
        "$(AppIdentifierPrefix)": f"{team}.",
    }
    resolved = _substitute_placeholders(raw, replacements)
    merged.update(resolved)
    merged["com.apple.application-identifier"] = f"{team}.{bundle_id}"
    merged["com.apple.developer.team-identifier"] = team
    if merged.get("get-task-allow"):
        raise Problem("resolved release entitlements must not include get-task-allow")

    output_path.parent.mkdir(parents=True, exist_ok=True)
    with output_path.open("wb") as file:
        plistlib.dump(merged, file, fmt=plistlib.FMT_XML, sort_keys=True)
    return merged


def verify_signed_entitlements(
    entitlements: dict,
    *,
    team: str,
    bundle_id: str = BUNDLE_IDENTIFIER,
    container: str = CONTAINER_IDENTIFIER,
) -> None:
    """Verifies the entitlements extracted from a signed Release Deck.app."""
    expected_app_id = f"{team}.{bundle_id}"
    if entitlements.get("get-task-allow"):
        raise Problem("signed Release Deck.app allows debuggers to attach (get-task-allow)")

    required = {
        "com.apple.application-identifier": expected_app_id,
        "com.apple.developer.team-identifier": team,
        "com.apple.developer.aps-environment": "production",
        "com.apple.developer.icloud-container-environment": "Production",
        "com.apple.developer.icloud-container-identifiers": [container],
        "com.apple.developer.icloud-services": ["CloudKit"],
        "keychain-access-groups": [expected_app_id],
    }
    for key, expected in required.items():
        actual = entitlements.get(key)
        if actual != expected:
            raise Problem(f"signed Deck.app entitlement {key} is {actual!r}, expected {expected!r}")


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description="Validate Developer ID iCloud profile and entitlements for Deck.")
    subparsers = parser.add_subparsers(dest="command", required=True)

    p_find = subparsers.add_parser("find")
    p_find.add_argument("--team", required=True)
    p_find.add_argument("--bundle-id", default=BUNDLE_IDENTIFIER)
    p_find.add_argument("--container", default=CONTAINER_IDENTIFIER)
    p_find.add_argument("--identity", default="")

    p_validate = subparsers.add_parser("validate")
    p_validate.add_argument("--profile", required=True, type=Path)
    p_validate.add_argument("--team", required=True)
    p_validate.add_argument("--bundle-id", default=BUNDLE_IDENTIFIER)
    p_validate.add_argument("--container", default=CONTAINER_IDENTIFIER)
    p_validate.add_argument("--identity", default="")

    p_render = subparsers.add_parser("render")
    p_render.add_argument("--template", required=True, type=Path)
    p_render.add_argument("--base", type=Path, default=None)
    p_render.add_argument("--output", required=True, type=Path)
    p_render.add_argument("--team", required=True)
    p_render.add_argument("--bundle-id", default=BUNDLE_IDENTIFIER)

    p_verify = subparsers.add_parser("verify")
    p_verify.add_argument("--entitlements", required=True, type=Path)
    p_verify.add_argument("--profile", required=True, type=Path)
    p_verify.add_argument("--team", required=True)
    p_verify.add_argument("--bundle-id", default=BUNDLE_IDENTIFIER)
    p_verify.add_argument("--container", default=CONTAINER_IDENTIFIER)

    args = parser.parse_args(argv)
    if args.command == "find":
        certs = identity_certificates(args.identity) if args.identity else None
        print(find_profile(team=args.team, bundle_id=args.bundle_id, container=args.container, identity_certs=certs))
    elif args.command == "validate":
        certs = identity_certificates(args.identity) if args.identity else None
        validate_profile_data(
            decode_profile(args.profile),
            team=args.team,
            bundle_id=args.bundle_id,
            container=args.container,
            identity_certs=certs,
        )
    elif args.command == "render":
        render_entitlements(args.template, args.output, team=args.team, bundle_id=args.bundle_id, base_path=args.base)
    elif args.command == "verify":
        validate_profile_data(
            decode_profile(args.profile),
            team=args.team,
            bundle_id=args.bundle_id,
            container=args.container,
        )
        with args.entitlements.open("rb") as file:
            entitlements = plistlib.load(file)
        verify_signed_entitlements(
            entitlements,
            team=args.team,
            bundle_id=args.bundle_id,
            container=args.container,
        )


if __name__ == "__main__":
    try:
        main()
    except Problem as error:
        sys.exit(f"error: {error}")

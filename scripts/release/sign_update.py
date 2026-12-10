#!/usr/bin/env python3
# Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
"""Sign and verify Deck release artifacts with Ed25519 (deck-update-v1).

Canonical message signed by Ed25519:
    deck-update-v1\n
    version=<version>\n
    file=<asset_name>\n
    sha256=<lowercase_64_hex>\n
    size=<byte_size>\n

Uses OpenSSL (Ed25519 rawin) so both macOS and Ubuntu release runners need zero
third-party Python cryptography packages.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

FORMAT = "deck-update-v1"
DEFAULT_KEY_ID = "ed25519-2026-1"
# Public keys pinned in Deck/Core/Updates/UpdateReleaseSignature.swift.
PINNED_PUBLIC_KEYS: dict[str, str] = {
    "ed25519-2026-1": "6GZ35HFAaT2u2GYVnzrFG1Zvv/HqQSl80ihf+BQx8Wg=",
}
# DER SubjectPublicKeyInfo prefix for Ed25519 (RFC 8410).
ED25519_SPKI_PREFIX = bytes.fromhex("302a300506032b6570032100")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
VERSION_RE = re.compile(r"^\d+\.\d+(?:\.\d+)?$")


def find_openssl() -> str:
    """Prefer OpenSSL 3+ (Homebrew on macOS if /usr/bin/openssl is LibreSSL)."""
    candidates = [
        "/opt/homebrew/opt/openssl@3/bin/openssl",
        "/usr/local/opt/openssl@3/bin/openssl",
        shutil.which("openssl"),
    ]
    for candidate in candidates:
        if not candidate or not Path(candidate).is_file():
            continue
        try:
            out = subprocess.check_output([candidate, "version"], text=True, stderr=subprocess.DEVNULL)
        except OSError:
            continue
        if out.startswith("OpenSSL "):
            return candidate
    raise RuntimeError("OpenSSL 3+ with Ed25519 support is required")


def sha256_and_size(path: Path) -> tuple[str, int]:
    digest = hashlib.sha256()
    total = 0
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
            total += len(chunk)
    return digest.hexdigest(), total


def normalize_version(version: str) -> str:
    clean = version.strip().lstrip("vV")
    if not VERSION_RE.match(clean):
        raise ValueError(f"invalid version: {version!r}")
    parts = clean.split(".")
    if len(parts) == 2:
        parts.append("0")
    return ".".join(str(int(p)) for p in parts)


def canonical_message(version: str, asset_name: str, sha256_hex: str, size: int) -> bytes:
    clean_version = normalize_version(version)
    if not asset_name or "/" in asset_name or "\\" in asset_name or "\n" in asset_name:
        raise ValueError(f"invalid asset name: {asset_name!r}")
    clean_sha = sha256_hex.strip().lower()
    if not SHA256_RE.match(clean_sha):
        raise ValueError(f"invalid sha256: {sha256_hex!r}")
    if size < 0:
        raise ValueError(f"invalid size: {size}")
    return f"{FORMAT}\nversion={clean_version}\nfile={asset_name}\nsha256={clean_sha}\nsize={size}\n".encode("utf-8")


def public_key_pem_from_raw_b64(raw_b64: str) -> bytes:
    raw = base64.b64decode(raw_b64, validate=True)
    if len(raw) != 32:
        raise ValueError(f"Ed25519 public key must be 32 bytes, got {len(raw)}")
    der = ED25519_SPKI_PREFIX + raw
    b64_der = base64.b64encode(der).decode("ascii")
    lines = [b64_der[i : i + 64] for i in range(0, len(b64_der), 64)]
    return ("-----BEGIN PUBLIC KEY-----\n" + "\n".join(lines) + "\n-----END PUBLIC KEY-----\n").encode("ascii")


def sign_artifact(
    artifact: Path,
    version: str,
    private_key_pem: Path,
    output: Path,
    key_id: str = DEFAULT_KEY_ID,
) -> dict[str, object]:
    sha_hex, size = sha256_and_size(artifact)
    clean_version = normalize_version(version)
    msg = canonical_message(clean_version, artifact.name, sha_hex, size)
    openssl = find_openssl()
    with tempfile.TemporaryDirectory(prefix="deck-ed25519-") as tmp:
        tmp_dir = Path(tmp)
        msg_path = tmp_dir / "msg.bin"
        sig_path = tmp_dir / "sig.bin"
        msg_path.write_bytes(msg)
        subprocess.run(
            [openssl, "pkeyutl", "-sign", "-inkey", str(private_key_pem), "-rawin", "-in", str(msg_path), "-out", str(sig_path)],
            check=True,
            capture_output=True,
        )
        raw_sig = sig_path.read_bytes()
    if len(raw_sig) != 64:
        raise RuntimeError(f"unexpected Ed25519 signature length: {len(raw_sig)}")
    envelope: dict[str, object] = {
        "format": FORMAT,
        "keyId": key_id,
        "version": clean_version,
        "file": artifact.name,
        "sha256": sha_hex,
        "size": size,
        "signature": base64.b64encode(raw_sig).decode("ascii"),
    }
    output.write_text(json.dumps(envelope, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return envelope


def verify_artifact(
    artifact: Path,
    version: str,
    signature_file: Path,
    public_keys: dict[str, str] | None = None,
) -> dict[str, object]:
    keys = public_keys if public_keys is not None else PINNED_PUBLIC_KEYS
    envelope = json.loads(signature_file.read_text(encoding="utf-8"))
    if not isinstance(envelope, dict):
        raise ValueError("signature envelope is not a JSON object")
    if envelope.get("format") != FORMAT:
        raise ValueError(f"unsupported signature format: {envelope.get('format')!r}")
    key_id = envelope.get("keyId")
    if not isinstance(key_id, str) or key_id not in keys:
        raise ValueError(f"unknown signing keyId: {key_id!r}")

    sha_hex, size = sha256_and_size(artifact)
    clean_version = normalize_version(version)
    if envelope.get("version") != clean_version:
        raise ValueError(f"version mismatch: expected {clean_version!r}, got {envelope.get('version')!r}")
    if envelope.get("file") != artifact.name:
        raise ValueError(f"file mismatch: expected {artifact.name!r}, got {envelope.get('file')!r}")
    if str(envelope.get("sha256", "")).lower() != sha_hex:
        raise ValueError("sha256 mismatch")
    if envelope.get("size") != size:
        raise ValueError(f"size mismatch: expected {size}, got {envelope.get('size')!r}")

    sig_b64 = envelope.get("signature")
    if not isinstance(sig_b64, str):
        raise ValueError("missing signature field")
    raw_sig = base64.b64decode(sig_b64, validate=True)
    if len(raw_sig) != 64:
        raise ValueError(f"invalid signature byte length: {len(raw_sig)}")

    msg = canonical_message(clean_version, artifact.name, sha_hex, size)
    pub_pem = public_key_pem_from_raw_b64(keys[key_id])
    openssl = find_openssl()
    with tempfile.TemporaryDirectory(prefix="deck-ed25519-verify-") as tmp:
        tmp_dir = Path(tmp)
        msg_path = tmp_dir / "msg.bin"
        sig_path = tmp_dir / "sig.bin"
        pub_path = tmp_dir / "pub.pem"
        msg_path.write_bytes(msg)
        sig_path.write_bytes(raw_sig)
        pub_path.write_bytes(pub_pem)
        proc = subprocess.run(
            [openssl, "pkeyutl", "-verify", "-pubin", "-inkey", str(pub_path), "-rawin", "-in", str(msg_path), "-sigfile", str(sig_path)],
            capture_output=True,
        )
        if proc.returncode != 0:
            raise ValueError("Ed25519 signature verification failed")
    return envelope


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    s_cmd = sub.add_parser("sign", help="Sign a release artifact")
    s_cmd.add_argument("--artifact", required=True, type=Path)
    s_cmd.add_argument("--version", required=True)
    s_cmd.add_argument("--key", required=True, type=Path)
    s_cmd.add_argument("--output", required=True, type=Path)
    s_cmd.add_argument("--key-id", default=DEFAULT_KEY_ID)

    v_cmd = sub.add_parser("verify", help="Verify a release artifact against its .sig envelope")
    v_cmd.add_argument("--artifact", required=True, type=Path)
    v_cmd.add_argument("--version", required=True)
    v_cmd.add_argument("--signature", required=True, type=Path)
    v_cmd.add_argument("--public-key-b64", default=None)

    args = parser.parse_args(argv)
    if args.command == "sign":
        sign_artifact(args.artifact, args.version, args.key, args.output, key_id=args.key_id)
        return 0
    keys = {DEFAULT_KEY_ID: args.public_key_b64} if args.public_key_b64 else None
    verify_artifact(args.artifact, args.version, args.signature, public_keys=keys)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # noqa: BLE001
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)

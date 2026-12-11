#!/usr/bin/env python3
"""Check staged or committed Git blobs without reading working-tree files."""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
MAX_SIZE = 10 * 1024 * 1024
BLOCKED_DIRS = {
    ".aws", ".build", ".cache", ".codex", ".cursor", ".idea", ".kube", ".ssh",
    ".spotlight-v100", ".swiftpm", ".trashes", ".venv", ".vscode", ".wrangler",
    "__macosx", "__pycache__", "build", "deriveddata",
    "node_modules", "xcuserdata",
}
BLOCKED_NAMES = {
    ".ds_store", ".git-credentials", ".netrc", ".npmrc", ".pypirc", ".token",
    ".terraformrc", ".vault-token", ".zsh_history", ".bash_history",
    "credentials.json", "id_dsa", "id_ecdsa", "id_ed25519", "id_rsa",
    "deck-update-signing-private.pem", "deck-update-signing.key",
    "icon\r", "thumbs.db", "desktop.ini",
}
BLOCKED_SUFFIXES = (
    ".7z", ".app", ".bak", ".cer", ".crt", ".db", ".db-shm", ".db-wal",
    ".dmg", ".dmp", ".dsym", ".ed25519",
    ".gz", ".ipa", ".ips", ".jks", ".key", ".keychain", ".keychain-db", ".keystore",
    ".log", ".mobileprovision", ".p8", ".p12", ".pem", ".pfx", ".pkg",
    ".profdata", ".profraw", ".provisionprofile", ".pyc", ".rar", ".sqlite",
    ".sqlite-shm", ".sqlite-wal", ".sqlite3", ".sqlite3-shm", ".sqlite3-wal",
    ".swp", ".tar", ".tfstate", ".tfstate.backup", ".xcarchive",
    ".xcuserstate", ".xz", ".zip",
)


# Placeholder names that examples and tests may use in a home folder path.
PERSONAL = (
    ("home folder path", re.compile(
        rb"(?:/Users|/home|[A-Za-z]:\\{1,2}Users)(?:/|\\{1,2})(?!(?:example|me|runner|Shared|username)\b)[A-Za-z0-9][\w.-]*")),
    ("temporary folder of a user", re.compile(rb"/var/folders/[a-z0-9_]{2}/[a-z0-9_]{20,}")),
    ("personal email address", re.compile(
        rb"(?i)[a-z0-9._%+-]+@(?:gmail|googlemail|icloud|me|mac|outlook|hotmail|live|yahoo|proton|protonmail|qq|foxmail|163|126)"
        rb"\.(?:com|me|cn)\b")),
    ("embedded private key header", re.compile(
        rb"-----BEGIN (?:ENCRYPTED |OPENSSH |RSA |EC )?PRIVATE KEY-----")),
)
# Pictures made for others to publish carry pixels and a color profile, nothing else.
PUBLISHED_PICTURES = "press/"
PNG_METADATA = {b"tEXt", b"zTXt", b"iTXt", b"eXIf", b"tIME"}
JPEG_METADATA = {0xE1: "EXIF or XMP", 0xED: "Photoshop data", 0xFE: "comment"}
WEBP_METADATA = {b"EXIF", b"XMP "}


def git(*args):
    return subprocess.check_output(("git", *args), cwd=ROOT, stderr=subprocess.PIPE)


def records(data):
    return iter(data.rstrip(b"\0").split(b"\0")) if data else iter(())


def changes(*args):
    entries = records(git(*args, "--raw", "-z", "--no-abbrev", "--no-renames", "--diff-filter=ACMT"))
    for metadata in entries:
        path = next(entries)
        _, mode, _, oid, _ = metadata.split()
        yield os.fsdecode(path), oid.decode(), mode


def snapshot(revision):
    for record in records(git("ls-tree", "-rz", "--full-tree", revision)):
        metadata, path = record.split(b"\t", 1)
        mode, _, oid = metadata.split()
        yield os.fsdecode(path), oid.decode(), mode


def versions(args):
    if args.staged:
        yield "staged", changes("diff", "--cached")
    elif args.snapshot:
        head = git("rev-parse", "--verify", "--end-of-options", f"{args.snapshot}^{{commit}}").decode().strip()
        yield head, snapshot(head)
    else:
        base, head = args.range
        # Inspect the final tree and every incoming commit, including files deleted later.
        yield head, snapshot(head)
        for line in git("rev-list", "--parents", f"{base}..{head}").decode().splitlines():
            commit, *parents = line.split()
            yield commit, changes(
                "diff-tree", "-r", "--no-commit-id", "--root", *parents[:1], commit
            )


def prohibited(path):
    parts = PurePosixPath(path.lower()).parts
    name = parts[-1]
    return (
        any(part in BLOCKED_DIRS or part.startswith(".backup-") for part in parts[:-1])
        or any(part.endswith((".app", ".dsym", ".xcarchive")) for part in parts[:-1])
        or name in BLOCKED_NAMES
        or name.endswith(BLOCKED_SUFFIXES)
        or name == ".dev.vars" or name.startswith(".dev.vars.")
        or name.startswith("run-") and name.endswith(".json")
        or (name == ".env" or name.startswith(".env."))
        and name not in {".env.example", ".env.sample", ".env.template"}
        or path.lower() in {
            ".claude/settings.local.json", ".docker/config.json", "config/secrets.xcconfig",
            "release.sh", "background.png",
            "deck.xcodeproj/xcshareddata/xcdebugger/breakpoints_v2.xcbkptlist",
        }
        or parts[:2] == ("deckclip", "target")
        or ".benchmarks" in parts[:-1]
        or parts[0] == "benchmarks" and "results" in parts[1:-1]
        or name.startswith("cursor-") and name.endswith(".md")
        or name.startswith(("orbit-bridge-53129", "orbitbridge-53129"))
        or name.startswith("deck-update-signing")
        or ".ed25519" in name
    )


def scan(command, finding_exit):
    result = subprocess.run(command, cwd=ROOT, capture_output=True, timeout=180)
    if result.returncode not in {0, finding_exit}:
        raise RuntimeError(f"{command[0]} failed (exit {result.returncode})")
    return result.stdout


def report_path(file, content):
    source = Path(file)
    if source.is_absolute():
        source = source.relative_to(content)
    revision, *parts = source.parts
    return revision, "/".join(parts)


def credential_findings(content, empty):
    output = scan((
        "gitleaks", "dir", "--config", str(ROOT / ".gitleaks.toml"),
        "--gitleaks-ignore-path", str(empty), "--ignore-gitleaks-allow",
        "--redact=100", "--no-banner", "--report-format=json", "--report-path=-",
        str(content),
    ), 1)
    for finding in json.loads(output):
        revision, path = report_path(finding["File"], content)
        yield revision, path, finding["StartLine"], finding["RuleID"]

    output = scan((
        "trufflehog", "filesystem", "--json", "--no-verification", "--fail",
        "--fail-on-scan-errors", str(content),
    ), 183)
    for line in output.splitlines():
        finding = json.loads(line)
        file = finding["SourceMetadata"]["Data"]["Filesystem"]
        revision, path = report_path(file["file"], content)
        detector = finding["DetectorName"]
        # The URL rejection test contains one fixed, deliberately fake credential.
        if (
            detector == "URI"
            and path == "DeckTests/Integration/AIProviders/RegressionTests.swift"
            and hashlib.sha256(finding["Raw"].encode()).hexdigest()
            == "8e78b54b59e620e093abb7d075e5f900bfa9d4f97dd120f9f241a0d75d631300"
        ):
            continue
        yield revision, path, file["line"], detector


def image_metadata(data):
    """Names of the blocks in a PNG, JPEG or WebP that describe its origin instead of its pixels."""
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        offset = 8
        while offset + 8 <= len(data):
            kind = data[offset + 4:offset + 8]
            if kind in PNG_METADATA:
                yield kind.decode()
            offset += 12 + int.from_bytes(data[offset:offset + 4], "big")
    elif data.startswith(b"\xff\xd8"):
        offset = 2
        while offset + 4 <= len(data) and data[offset] == 0xFF and data[offset + 1] != 0xDA:
            if data[offset + 1] in JPEG_METADATA:
                yield JPEG_METADATA[data[offset + 1]]
            offset += 2 + int.from_bytes(data[offset + 2:offset + 4], "big")
    elif data.startswith(b"RIFF") and data[8:12] == b"WEBP":
        offset = 12
        while offset + 8 <= len(data):
            kind, size = data[offset:offset + 4], int.from_bytes(data[offset + 4:offset + 8], "little")
            if kind in WEBP_METADATA:
                yield kind.decode().strip()
            offset += 8 + size + size % 2


def personal_findings(content):
    """Personal details are reported by line only; the report must not repeat them."""
    for file in sorted(path for path in content.rglob("*") if path.is_file()):
        data = file.read_bytes()
        revision, path = report_path(file, content)
        for rule, pattern in PERSONAL:
            for match in pattern.finditer(data):
                yield revision, path, data.count(b"\n", 0, match.start()) + 1, rule
        for block in image_metadata(data) if path.startswith(PUBLISHED_PICTURES) else ():
            yield revision, path, 1, f"image metadata ({block})"


def check(args):
    for tool in ("gitleaks", "trufflehog"):
        if shutil.which(tool) is None:
            raise RuntimeError(f"{tool} is required. See CONTRIBUTING.md.")
    failures = 0
    seen = set()
    with tempfile.TemporaryDirectory(prefix="deck-git-check-") as directory:
        content = Path(directory).resolve() / "blobs"
        empty = content.parent / "empty"
        empty.mkdir()
        for revision, entries in versions(args):
            for path, oid, mode in entries:
                if (path, oid, mode) in seen:
                    continue
                seen.add((path, oid, mode))
                reason = None
                if prohibited(path):
                    reason = "prohibited path"
                elif mode != b"160000":
                    size = int(git("cat-file", "-s", oid))
                    if size > MAX_SIZE:
                        reason = f"{size:,} bytes exceeds 10 MiB"
                    else:
                        if path.startswith("/") or ".." in path.split("/"):
                            raise RuntimeError("invalid Git path")
                        dest = content / revision / path
                        dest.parent.mkdir(parents=True, exist_ok=True)
                        dest.write_bytes(git("cat-file", "blob", oid))
                if reason:
                    print(f"{revision} {ascii(path)}: {reason}", file=sys.stderr)
                    failures += 1
        if content.exists():
            for revision, path, line, rule in (*personal_findings(content), *credential_findings(content, empty)):
                print(f"{revision} {ascii(path)}:{line}: {ascii(rule)}", file=sys.stderr)
                failures += 1
    if failures:
        print(f"Git hygiene failed with {failures} finding(s).", file=sys.stderr)
        return 1
    print(f"Git hygiene passed ({len(seen)} Git entries checked).")
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--staged", action="store_true")
    source.add_argument("--snapshot", metavar="COMMIT")
    source.add_argument("--range", nargs=2, metavar=("BASE", "HEAD"))
    args = parser.parse_args()
    try:
        sys.exit(check(args))
    except (OSError, RuntimeError, subprocess.SubprocessError, ValueError, KeyError) as error:
        # Scanner stdout/stderr can contain credential material, even on failure.
        message = str(error) if type(error) is RuntimeError else type(error).__name__
        print(f"Git hygiene could not complete ({message}).", file=sys.stderr)
        sys.exit(2)

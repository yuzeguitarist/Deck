#!/usr/bin/env python3
"""Apply the reviewed Release integration patches to Deck's adjacent project."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


TARGETS = (("Deck.xcodeproj/project.pbxproj", "project.patch"), ("release.sh", "release.patch"))


def integrate(root, check_only=False):
    patches = Path(__file__).resolve().parent / "integration"
    if not check_only and (root / "scripts/release-protection").resolve() != patches.parent:
        raise ValueError("the project must use the Deck source checkout containing this installer")
    prepared, status, originals = [], [], {}
    # Stage on the same volume so validated replacements can be atomic.
    # No original file changes until every patch and syntax check succeeds.
    with tempfile.TemporaryDirectory(prefix=".deck-release-install-", dir=root) as temp:
        staging = Path(temp)
        for relative, patch_name in TARGETS:
            original = root / relative
            if not original.is_file() or original.is_symlink():
                raise ValueError("expected an existing regular file: " + relative)
            originals[original] = original.read_bytes()
            staged = staging / relative
            staged.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(original, staged)
            command = ["/usr/bin/patch", "--batch", "-p1", "-d", str(staging), "-i", str(patches / patch_name)]
            forward = subprocess.run(command + ["--dry-run", "--forward"], capture_output=True, text=True)
            if forward.returncode:
                reverse = subprocess.run(command + ["--dry-run", "--reverse"], capture_output=True, text=True)
                if reverse.returncode:
                    raise ValueError("integration patch does not match " + relative + "; no original files changed")
                status.append(relative + ": already installed")
            else:
                subprocess.run(command + ["--forward"], check=True, capture_output=True)
                prepared.append((staged, original))
                status.append(relative + (": ready" if check_only else ": installed"))
        subprocess.run(["/usr/bin/plutil", "-lint", str(staging / TARGETS[0][0])], check=True, capture_output=True)
        subprocess.run(["/bin/bash", "-n", str(staging / TARGETS[1][0])], check=True, capture_output=True)
        if not check_only:
            if any(path.read_bytes() != data for path, data in originals.items()):
                raise ValueError("project files changed during validation; no original files changed")
            for staged, original in prepared:
                os.replace(staged, original)
    return status


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project-root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--check", action="store_true", help="validate without changing project/release files")
    args = parser.parse_args()
    try:
        for status in integrate(args.project_root.resolve(), args.check):
            print(status)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print("Deck Release integration: " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

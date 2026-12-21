#!/usr/bin/env python3
"""Mutation testing harness for Deck's Swift Core verification modules.

Compiles the target `Deck/Core/` files and their `DeckTests/Unit/` suites in an isolated
SwiftPM package, verifies baseline tests pass (GREEN), verifies explicit pre-fix historical-bug
mutants FAIL (RED), and systematically mutates every operator, branch, boolean condition,
and boundary constant to enforce a 100% mutant kill rate (0 surviving mutants).
"""

from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]

TARGETS = [
    (
        "Deck/Core/Panel/HistoryWheelDelta.swift",
        "DeckTests/Unit/Panel/HistoryWheelDeltaTests.swift",
    ),
    (
        "Deck/Core/Panel/HistoryViewportPagingPolicy.swift",
        "DeckTests/Unit/Panel/HistoryViewportPagingTests.swift",
    ),
    (
        "Deck/Core/Panel/PasteDeliveryGuardCore.swift",
        "DeckTests/Unit/Panel/PasteDeliveryGuardTests.swift",
    ),
    (
        "Deck/Core/Settings/AppIconAppearanceResolver.swift",
        "DeckTests/Unit/Settings/AppIconAppearanceTests.swift",
    ),
]

# Explicit pre-fix historical-bug mutants: each reverts one fixed invariant back to the
# pre-fix defect and MUST be killed (RED) by the unit/property test suites.
HISTORICAL_BUG_MUTANTS = [
    (
        "Deck/Core/Panel/HistoryWheelDelta.swift",
        "wheel-mixed-axis-cancellation",
        "return horizontal ? -x : y",
        "return abs(y) >= abs(x) * 0.8 ? x + y * 1.15 : -x",
    ),
    (
        "Deck/Core/Panel/HistoryViewportPagingPolicy.swift",
        "bug1-fixed-page-size-24",
        "return min(upperBound, max(lowerBound, desired))",
        "return lowerBound",
    ),
    (
        "Deck/Core/Panel/HistoryViewportPagingPolicy.swift",
        "bug1-cached-has-more-const-50",
        "return expectedPageSize > 0 && cachedCount >= expectedPageSize",
        "return cachedCount == 50",
    ),
    (
        "Deck/Core/Panel/HistoryViewportPagingPolicy.swift",
        "bug1-suppress-underfilled-visibility",
        "return isViewportUnderfilled(contentExtent: contentExtent, viewportExtent: viewportExtent)",
        "return false",
    ),
    (
        "Deck/Core/Panel/PasteDeliveryGuardCore.swift",
        "bug2-no-context-menu-outside-click-guard",
        "activeMenuCount == 0 else {",
        "true else {",
    ),
    (
        "Deck/Core/Panel/PasteDeliveryGuardCore.swift",
        "bug2-no-cooperative-yield-activation",
        "return .yieldThenActivate(pid: target.pid)",
        "return .activateDirectly(pid: target.pid)",
    ),
    (
        "Deck/Core/Panel/PasteDeliveryGuardCore.swift",
        "bug2-settings-window-blocks-paste-return",
        "if !forPasteDelivery {",
        "if true {",
    ),
    (
        "Deck/Core/Panel/PasteDeliveryGuardCore.swift",
        "bug2-plain-dismiss-steals-focus-from-other-app",
        "if let frontmost, !frontmost.isDeck {",
        "if false {",
    ),
    (
        "Deck/Core/Panel/PasteDeliveryGuardCore.swift",
        "bug2-no-held-shift-conflict-wait",
        "conflictingFlags != 0 && elapsedMilliseconds < maxWaitMilliseconds",
        "false",
    ),
    (
        "Deck/Core/Panel/PasteDeliveryGuardCore.swift",
        "bug2-unisolated-memopt-defaults",
        'return "com.yuzeguitar.Deck.memopt.\\(processIdentifier).\\(suffix)"',
        "return nil",
    ),
    (
        "Deck/Core/Settings/AppIconAppearanceResolver.swift",
        "bug3-dark-mode-serves-light-icon",
        'return ["AppIconDark@2x", "AppIconDark"]',
        'return ["AppIconLight@2x", "AppIconLight"]',
    ),
    (
        "Deck/Core/Settings/AppIconAppearanceResolver.swift",
        "bug3-single-cache-ignores-variant",
        "entries[key]",
        "entries.values.first",
    ),
]

# Line-level operator & logic mutation rules applied across executable Swift lines.
MUTATION_RULES = [
    (" == ", " != "),
    (" != ", " == "),
    (" <= ", " < "),
    (" >= ", " > "),
    (" < ", " <= "),
    (" > ", " >= "),
    (" && ", " || "),
    (" || ", " && "),
    (" + ", " - "),
    (" - ", " + "),
    (" * ", " / "),
    ("return true", "return false"),
    ("return false", "return true"),
    ("max(1, ", "max(2, "),
    ("max(2, ", "max(3, "),
    ("max(0, ", "max(1, "),
    ("max(64, ", "max(128, "),
    ("max(0.0625, ", "max(0.125, "),
]


@dataclass(frozen=True)
class Mutant:
    file_rel: str
    name: str
    mutated_text: str


def is_mutable_code_line(line: str) -> bool:
    stripped = line.strip()
    if not stripped or stripped.startswith("//") or stripped.startswith("/*") or stripped.startswith("*"):
        return False
    if stripped.startswith(("import ", "struct ", "enum ", "case ", "init(", "let ", "private var ", "private(set) var ")):
        # Allow `let ` lines that perform computation (contain `=`), skip pure stored property declarations.
        if stripped.startswith("let ") and "=" in stripped:
            return True
        return False
    # Skip FNV-1a hash constant line (bit-mixing constants tested via distinctness, not exact arithmetic).
    if "14_695_981_039_346_656_037" in stripped or "1_099_511_628_211" in stripped:
        return False
    return True


def generate_mutants() -> list[Mutant]:
    mutants: list[Mutant] = []

    # 1. Explicit pre-fix historical bug mutants
    for file_rel, label, target, replacement in HISTORICAL_BUG_MUTANTS:
        text = (ROOT / file_rel).read_text(encoding="utf-8")
        if target not in text:
            raise RuntimeError(f"Historical mutant {label} target not found in {file_rel}: {target!r}")
        mutants.append(Mutant(file_rel, f"historical:{label}", text.replace(target, replacement, 1)))

    # 2. Systematic source-level operator/branch mutants
    for file_rel, _ in TARGETS:
        lines = (ROOT / file_rel).read_text(encoding="utf-8").splitlines(keepends=True)
        for idx, line in enumerate(lines):
            if not is_mutable_code_line(line):
                continue
            # Strip trailing inline comment before scanning
            code_part = line.split("//", 1)[0]
            for old, new in MUTATION_RULES:
                start = 0
                occ = 0
                while True:
                    pos = code_part.find(old, start)
                    if pos == -1:
                        break
                    occ += 1
                    mutated_line = line[:pos] + new + line[pos + len(old) :]
                    mutated_lines = list(lines)
                    mutated_lines[idx] = mutated_line
                    label = f"{Path(file_rel).stem}:L{idx + 1}#{occ}({old.strip()}->{new.strip()})"
                    mutants.append(Mutant(file_rel, label, "".join(mutated_lines)))
                    start = pos + len(old)
    return mutants


def build_package(pkg_dir: Path) -> None:
    (pkg_dir / "Sources/DeckCoreMutants").mkdir(parents=True, exist_ok=True)
    (pkg_dir / "Tests/DeckCoreMutantsTests").mkdir(parents=True, exist_ok=True)
    (pkg_dir / "Package.swift").write_text(
        """// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeckCoreMutants",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "DeckCoreMutants"),
        .testTarget(name: "DeckCoreMutantsTests", dependencies: ["DeckCoreMutants"]),
    ]
)
""",
        encoding="utf-8",
    )
    for core_rel, test_rel in TARGETS:
        shutil.copy2(ROOT / core_rel, pkg_dir / "Sources/DeckCoreMutants" / Path(core_rel).name)
        test_src = (ROOT / test_rel).read_text(encoding="utf-8")
        test_src = test_src.replace("import Testing", "import Testing\n@testable import DeckCoreMutants", 1)
        (pkg_dir / "Tests/DeckCoreMutantsTests" / Path(test_rel).name).write_text(test_src, encoding="utf-8")


def run_swift_test(pkg_dir: Path) -> tuple[int, str]:
    proc = subprocess.run(
        ["swift", "test", "--quiet"],
        cwd=pkg_dir,
        capture_output=True,
        text=True,
        timeout=90,
    )
    return proc.returncode, proc.stdout + proc.stderr


def evaluate_mutant(mutant: Mutant, base_template: Path) -> tuple[Mutant, str, str]:
    work = Path(tempfile.mkdtemp(prefix="deck-mut-"))
    try:
        shutil.copytree(base_template, work / "pkg", symlinks=True, ignore=shutil.ignore_patterns(".build"))
        pkg_dir = work / "pkg"
        target_path = pkg_dir / "Sources/DeckCoreMutants" / Path(mutant.file_rel).name
        target_path.write_text(mutant.mutated_text, encoding="utf-8")
        rc, output = run_swift_test(pkg_dir)
        if rc == 0:
            return mutant, "SURVIVED", output
        if "error:" in output and "Test run" not in output and "Test Suite" not in output:
            return mutant, "UNCOMPILABLE", output
        return mutant, "KILLED", output
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main() -> int:
    template_root = Path(tempfile.mkdtemp(prefix="deck-mut-base-"))
    try:
        base_pkg = template_root / "pkg"
        build_package(base_pkg)
        baseline_pkg = template_root / "baseline"
        shutil.copytree(base_pkg, baseline_pkg, symlinks=True)
        rc, out = run_swift_test(baseline_pkg)
        if rc != 0:
            print("Baseline swift test FAILED:", file=sys.stderr)
            print(out, file=sys.stderr)
            return 1
        print("Baseline Swift Core tests: GREEN")

        mutants = generate_mutants()
        print(f"Generated {len(mutants)} mutants ({len(HISTORICAL_BUG_MUTANTS)} historical + {len(mutants) - len(HISTORICAL_BUG_MUTANTS)} systematic)")

        killed = 0
        uncompilable = 0
        survived: list[Mutant] = []

        with ThreadPoolExecutor(max_workers=6) as pool:
            futures = [pool.submit(evaluate_mutant, m, base_pkg) for m in mutants]
            for fut in as_completed(futures):
                mutant, status, output = fut.result()
                if status == "KILLED":
                    killed += 1
                elif status == "UNCOMPILABLE":
                    uncompilable += 1
                else:
                    survived.append(mutant)
                    print(f"SURVIVED: {mutant.name}", file=sys.stderr)

        viable = killed + len(survived)
        rate = (100.0 * killed / viable) if viable else 0.0
        print(
            f"Mutation testing summary: {killed}/{viable} viable mutants killed ({rate:.1f}%), "
            f"{uncompilable} uncompilable skipped, {len(survived)} survived."
        )
        if killed == 0 or survived:
            return 1
        return 0
    finally:
        shutil.rmtree(template_root, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())

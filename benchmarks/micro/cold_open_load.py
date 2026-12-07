#!/usr/bin/env python3
"""Pair isolated, windowless Deck startup and search/update runs."""

import argparse
import json
import mmap
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import time


FIRST_PAGE = b"MEMOPT_FIRST_PAGE "


def benchmark_binary(path):
    binary = path.resolve(strict=True)
    with binary.open("rb") as file, mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as image:
        if image.find(FIRST_PAGE) < 0:
            raise ValueError(f"{binary} lacks the isolated cold-open benchmark")
    return binary


def run_case(binary, fixture, mode, storage, pair):
    library = storage / "Deck"
    library.mkdir(parents=True)
    seed = fixture / "Deck.sqlite3"
    destination = library / seed.name
    copied = subprocess.run(["/bin/cp", "-c", seed, destination], capture_output=True, check=False)
    if copied.returncode != 0:
        shutil.copyfile(seed, destination)

    environment = {key: value for key, value in os.environ.items() if not key.startswith("DECK_MEMOPT_")}
    environment.update(
        DECK_MEMOPT_STORAGE=str(storage), DECK_MEMOPT_FIXTURE=str(fixture),
        DECK_MEMOPT_SCENARIO="cold-open-load", DECK_MEMOPT_RUN=str(pair),
    )
    started = time.monotonic_ns()
    deadline = started / 1e9 + 120
    first_page = None
    pending = b""
    with (storage / "benchmark.log").open("wb") as log:
        with subprocess.Popen(
            ["/usr/bin/nice", "-n", "5", binary, "-searchMode", mode],
            env=environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        ) as process:
            try:
                while True:
                    remaining = max(0, deadline - time.monotonic())
                    if not select.select([process.stdout], [], [], remaining)[0]:
                        raise TimeoutError(f"Cold-open benchmark timed out. See {log.name}")
                    chunk = os.read(process.stdout.fileno(), 65536)
                    received = time.monotonic_ns()
                    if not chunk:
                        break
                    log.write(chunk)
                    lines = (pending + chunk).split(b"\n")
                    pending = lines.pop()
                    if first_page is None and any(line.startswith(FIRST_PAGE) for line in lines):
                        first_page = (received - started) / 1e6
                if process.wait(timeout=max(0, deadline - time.monotonic())) != 0 or first_page is None:
                    raise RuntimeError(f"Cold-open benchmark failed. See {log.name}")
            except BaseException:
                if process.poll() is None:
                    process.kill()
                raise

    report = json.loads((storage / "cold-open-load.json").read_text())
    return {"external_launch_to_first_page_ms": first_page, **report}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", required=True, type=Path)
    parser.add_argument("--candidate", required=True, type=Path)
    parser.add_argument("--fixture", required=True, type=Path)
    parser.add_argument("--mode", choices=("exact", "mixed", "semantic"), default="semantic")
    parser.add_argument("--pairs", type=int, default=3)
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("--pairs must be at least one")
    binaries = {
        "baseline": benchmark_binary(args.baseline), "candidate": benchmark_binary(args.candidate),
    }
    fixture = args.fixture.resolve(strict=True)
    marker = json.loads((fixture / "marker.json").read_text())
    working = Path(tempfile.mkdtemp(prefix="deck-cold-paired-"))
    print(working, flush=True)
    reports = []
    for pair in range(1, args.pairs + 1):
        trial = {}
        for side in (("baseline", "candidate") if pair % 2 else ("candidate", "baseline")):
            report = run_case(binaries[side], fixture, args.mode, working / f"{pair}-{side}", pair)
            if report["fixture_item_count"] != marker["count"] or report["persistence_sha256"] != marker["persistence"]:
                raise ValueError(f"{side} fixture integrity changed in pair {pair}")
            trial[side] = report
            reports.append({"side": side, "pair": pair, **report})
            (working / "paired.json").write_text(json.dumps(reports, indent=2) + "\n")
            print(f"{pair} {side}: {report['external_launch_to_first_page_ms']:.2f} ms", flush=True)
        baseline, candidate = trial["baseline"], trial["candidate"]
        if any(baseline[key] != candidate[key] for key in ("first_page_count", "first_page_sha256")):
            raise ValueError(f"Initial history differed in pair {pair}")
        old_samples = baseline["mixed_searches"]["samples"]
        new_samples = candidate["mixed_searches"]["samples"]
        if [sample["keyword"] for sample in old_samples] != [sample["keyword"] for sample in new_samples]:
            raise ValueError(f"Search workload differed in pair {pair}")
        changed_pages = sum(old["first_page_sha256"] != new["first_page_sha256"]
                            for old, new in zip(old_samples, new_samples))
        if changed_pages and args.mode == "exact":
            raise ValueError(f"{changed_pages} exact result pages differed in pair {pair}")
        print(f"{pair}: {changed_pages}/{len(old_samples)} search result pages changed", flush=True)


if __name__ == "__main__":
    main()

"""Compare vec0 results and query latency against an unmodified Git revision.

Run with Homebrew Python 3.12+ and Homebrew SQLite on macOS, for example:
    python3 benchmarks/sqlite/vector_top_k.py --baseline-ref 6849fe2
"""

from argparse import ArgumentParser
from array import array
from contextlib import closing
from math import ceil, sqrt
from pathlib import Path
from random import Random
from statistics import median
from tempfile import TemporaryDirectory
from time import perf_counter
import sqlite3
import subprocess


ROOT = Path(__file__).resolve().parents[2]
VECTOR_DIR = ROOT / "Deck/ThirdParty/sqlite-vec"


def baseline_source(revision, name):
    """The file as it was at a revision, wherever it was kept then."""
    tracked = subprocess.check_output(
        ["git", "ls-tree", "-r", "--name-only", revision], cwd=ROOT, text=True).splitlines()
    path = next(path for path in tracked if path.rsplit("/", 1)[-1] == name)
    return subprocess.check_output(["git", "show", f"{revision}:{path}"], cwd=ROOT)


def build_extension(source, destination, sqlite_include):
    subprocess.run(
        ["xcrun", "clang", "-O3", "-DNDEBUG", "-DSQLITE_VEC_OMIT_FS",
         "-I", str(sqlite_include), "-dynamiclib", str(source), "-o", str(destination)],
        check=True,
    )


def open_database(uri, extension):
    db = sqlite3.connect(uri, uri=True)
    db.enable_load_extension(True)
    db.load_extension(str(extension), entrypoint="sqlite3_vec_init")
    db.enable_load_extension(False)
    db.execute("PRAGMA mmap_size = 134217728")
    return db


def unit_vector(random, dimensions):
    values = [random.uniform(-1, 1) for _ in range(dimensions)]
    magnitude = sqrt(sum(value * value for value in values))
    return array("f", (value / magnitude for value in values)).tobytes()


def make_fixture(db):
    random = Random(78439)
    vectors = [unit_vector(random, 512) for _ in range(1024)]
    db.executescript("""
        CREATE VIRTUAL TABLE dense USING vec0(embedding float[512]);
        CREATE VIRTUAL TABLE edge USING vec0(embedding float[2], chunk_size=4096);
        CREATE VIRTUAL TABLE small USING vec0(embedding float[2], chunk_size=8);
        CREATE TABLE eligible(id INTEGER, category INTEGER, PRIMARY KEY (category, id));
    """)
    db.executemany("INSERT INTO dense(embedding) VALUES (?)",
                   ((random.choice(vectors),) for _ in range(16 * 1024 + 37)))
    edge = [(i % 5 * 0.25, -0.0 if i % 2 else 0.0) for i in range(4493)]
    edge[-3:] = [(float("nan"), 0.0), (float("inf"), 0.0), (-float("inf"), 0.0)]
    db.executemany("INSERT INTO edge(embedding) VALUES (?)",
                   ((array("f", values).tobytes(),) for values in edge))
    db.executemany("INSERT INTO small(embedding) VALUES (?)",
                   ((array("f", values).tobytes(),) for values in edge[:27]))
    db.execute("DELETE FROM dense WHERE rowid IN (13, 513, 1050, 2048, 1665, 16420)")
    db.execute("DELETE FROM edge WHERE rowid IN (3, 3999, 4281)")
    db.executemany("INSERT INTO eligible VALUES (?, 1)",
                   ((rowid,) for rowid in range(51, 16 * 1024 + 37, 97)))
    db.executemany("INSERT INTO eligible VALUES (?, 3)",
                   ((rowid,) for rowid in range(4300, 4494)))
    db.executemany("INSERT INTO eligible VALUES (?, 4)",
                   ((rowid,) for rowid in (1, 45, 5050, 5051, 16421)))
    db.commit()
    return vectors[:3]


def search(db, table, query, k, constraint=""):
    return db.execute(
        f"SELECT rowid, distance FROM {table} "
        f"WHERE embedding MATCH ? {constraint} ORDER BY distance LIMIT ?",
        (query, k),
    ).fetchall()


def assert_equal(expected, candidate, case):
    # Float hex preserves the sign of zero and handles infinity. SQLite
    # returns NULL for NaN distances.
    def exact(rows):
        return [(rowid, distance.hex() if distance is not None else None)
                for rowid, distance in rows]

    if exact(expected) != exact(candidate):
        raise AssertionError(f"Different rowids, ordering or distances for {case}")


def compare(baseline, candidate, queries, samples):
    zero = array("f", [0.0, -0.0]).tobytes()
    sparse = "AND rowid IN (SELECT id FROM eligible WHERE category = 1)"
    empty = "AND rowid IN (SELECT id FROM eligible WHERE category = 2)"
    nonfinite = "AND rowid IN (SELECT id FROM eligible WHERE category = 3)"
    skipped_chunks = "AND rowid IN (SELECT id FROM eligible WHERE category = 4)"
    cases = [
        ("edge", zero, 4096, ""),
        ("edge", zero, 800, "AND distance <= 1"),
        ("edge", zero, 800, nonfinite),
        ("small", zero, 800, ""),
        ("dense", queries[0], 600, sparse),
        ("dense", queries[0], 600, skipped_chunks + " AND distance < 1.4"),
        ("dense", queries[0], 800, empty),
        ("dense", queries[0], 800, "AND distance < 1.4"),
    ]
    for table, query, k, constraint in cases:
        assert_equal(search(baseline, table, query, k, constraint),
                     search(candidate, table, query, k, constraint),
                     (table, k, constraint))

    print(f"SQLite {sqlite3.sqlite_version}, 16,415 live 512D rows, {samples} paired samples per k")
    print("search            baseline p50/p95 (ms)   candidate p50/p95 (ms)   p50 speedup")
    timings = [(f"k={k}", k, "") for k in (50, 127, 128, 600, 800)]
    timings.extend([("filtered empty", 800, empty), ("filtered sparse", 800, skipped_chunks)])
    for label, k, constraint in timings:
        for db in (baseline, candidate):
            search(db, "dense", queries[0], k, constraint)
        times = [[], []]
        for i in range(samples):
            query = queries[i % len(queries)]
            pair = [None, None]
            for variant in (i % 2, 1 - i % 2):
                db = (baseline, candidate)[variant]
                start = perf_counter()
                pair[variant] = search(db, "dense", query, k, constraint)
                times[variant].append((perf_counter() - start) * 1000)
            assert_equal(*pair, ("dense", label, i))
        p50 = [median(values) for values in times]
        p95 = [sorted(values)[ceil(0.95 * samples) - 1] for values in times]
        print(f"{label:<17} {p50[0]:>9.3f}/{p95[0]:<12.3f} {p50[1]:>9.3f}/{p95[1]:<13.3f} "
              f"{p50[0] / p50[1]:>7.2f}x")


def assert_invalid_filtered_blob(extension):
    with closing(open_database(":memory:", extension)) as db:
        db.execute("CREATE VIRTUAL TABLE broken USING vec0(embedding float[2], chunk_size=8)")
        query = array("f", [0.0, 0.0]).tobytes()
        db.executemany("INSERT INTO broken(embedding) VALUES (?)", [(query,)] * 9)
        db.execute("UPDATE broken_vector_chunks00 SET vectors = X'00' WHERE rowid = 2")
        try:
            search(db, "broken", query, 8, "AND rowid IN (1, 2)")
        except sqlite3.DatabaseError as error:
            if "vectors blob size doesn't match" in str(error):
                return
            raise
        raise AssertionError("A malformed vector blob in an excluded chunk escaped size validation")


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--baseline-ref", required=True, help="Git revision before the change")
    parser.add_argument("--samples", type=int, default=20)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    sqlite_prefix = subprocess.check_output(["brew", "--prefix", "sqlite"], text=True).strip()
    sqlite_include = Path(sqlite_prefix) / "include"
    with TemporaryDirectory(prefix="deck-vector-top-k-") as temp_dir:
        temp = Path(temp_dir)
        for name in ("sqlite-vec.c", "sqlite-vec.h"):
            (temp / name).write_bytes(baseline_source(args.baseline_ref, name))
        baseline = temp / "baseline.dylib"
        candidate = temp / "candidate.dylib"
        build_extension(temp / "sqlite-vec.c", baseline, sqlite_include)
        build_extension(VECTOR_DIR / "sqlite-vec.c", candidate, sqlite_include)
        for extension in (baseline, candidate):
            assert_invalid_filtered_blob(extension)
        uri = (temp / "vectors.sqlite3").as_uri()
        with closing(open_database(uri, baseline)) as writer:
            queries = make_fixture(writer)
        with closing(open_database(uri + "?mode=ro", baseline)) as before, \
             closing(open_database(uri + "?mode=ro", candidate)) as after:
            compare(before, after, queries, args.samples)


if __name__ == "__main__":
    main()

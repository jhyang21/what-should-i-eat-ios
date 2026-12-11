"""The prototype freeze (PREREGISTRATION.md, amendment 8).

An engine's hash covers its whole folder: the top folder under
`research/engine-next/` that holds the engine file (for example `bayes/` for
`bayes/bayes/harness_engine.py`), every file in it except Python's caches.
Line endings are folded to LF first, so a checkout on Windows and the git
blob give the same hash. `heldout/frozen_engines.json` lists the hashes the
final run accepts; `heldout/run_final.py` refuses any other engine.

    python -I -B bench/freeze.py path/to/engine.py          # an engine's folder and hash
    python -I -B bench/freeze.py --commit COMMIT FOLDER     # a folder's hash as committed
"""
import hashlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
FROZEN = os.path.join(ROOT, "heldout", "frozen_engines.json")
SKIP_DIRS = {"__pycache__", ".pytest_cache", ".ipynb_checkpoints"}
SKIP_EXT = (".pyc", ".pyo")


def digest(files):
    """files: (path relative to the engine folder, bytes) pairs, any order."""
    h = hashlib.sha256()
    for rel, data in sorted((rel.replace("\\", "/"), data) for rel, data in files):
        body = data.replace(b"\r\n", b"\n")
        h.update(rel.encode("utf-8") + b"\0" + hashlib.sha256(body).digest())
    return h.hexdigest()


def skipped(rel):
    parts = rel.replace("\\", "/").split("/")
    return any(p in SKIP_DIRS for p in parts[:-1]) or parts[-1].endswith(SKIP_EXT)


def folder_files(folder):
    for dp, dirs, fs in os.walk(folder):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        for f in fs:
            rel = os.path.relpath(os.path.join(dp, f), folder)
            if not skipped(rel):
                with open(os.path.join(dp, f), "rb") as fh:
                    yield rel, fh.read()


def engine_folder(engine_path):
    """The top folder under the bench root that holds the engine: the ancestor
    whose parent holds bench/interface.py (every prototype branch has one). An
    engine outside any bench root is its own folder."""
    p = os.path.dirname(os.path.realpath(engine_path))
    if os.path.isfile(os.path.join(p, "bench", "interface.py")):
        raise ValueError(f"{os.path.basename(engine_path)} sits in the bench root; put an engine in its own folder")
    d = p
    while True:
        parent = os.path.dirname(d)
        if parent == d:
            return p
        if os.path.isfile(os.path.join(parent, "bench", "interface.py")):
            return d
        d = parent


def engine_hash(engine_path):
    folder = engine_folder(engine_path)
    return folder, digest(folder_files(folder))


def frozen():
    with open(FROZEN, encoding="utf-8") as f:
        return json.load(f)["engines"]


def check(engine_path):
    """The frozen entry for this engine, or SystemExit naming the hash."""
    folder, h = engine_hash(engine_path)
    for e in frozen():
        if e["hash"] == h:
            return e
    raise SystemExit(f"engine {engine_path}: folder hash {h} is not in heldout/frozen_engines.json; "
                     "the final run takes frozen engines only (PREREGISTRATION.md, amendment 8)")


def commit_files(commit, folder):
    """The files of research/engine-next/<folder>/ as committed, read from git."""
    import subprocess

    def g(*a):
        return subprocess.run(["git", *a], cwd=ROOT, capture_output=True, check=True).stdout
    pre = f"research/engine-next/{folder}/"
    for row in g("ls-tree", "-r", "-z", "--full-tree", commit, pre).split(b"\0"):
        if row:
            meta, path = row.split(b"\t", 1)
            rel = path.decode("utf-8")[len(pre):]
            if not skipped(rel):
                yield rel, g("cat-file", "blob", meta.split()[2].decode())


if __name__ == "__main__":
    if sys.argv[1:2] == ["--commit"]:                 # --commit COMMIT FOLDER: hash a folder as committed
        files = list(commit_files(sys.argv[2], sys.argv[3]))
        print(sys.argv[3], len(files), digest(files))
    else:
        for p in sys.argv[1:]:
            print(*engine_hash(p))

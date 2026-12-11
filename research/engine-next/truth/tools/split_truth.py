"""Split the persona label set into the open dev set and the private test set.

    python -I -B truth/tools/split_truth.py PERSONAS.json COLLECT_DIR ATTR_DIR DEV_DIR TEST_DIR

PERSONAS.json holds every persona; COLLECT_DIR holds grades.json and
answers.json from `judge_runs.py collect`; ATTR_DIR holds the blind
attribute ratings (rater_<judge>.json). DEV_DIR (truth/ in the repo) and
TEST_DIR (the private folder, never the repo) each get personas.json,
grades.json, answers.json and attributes/; then run calibrate_answers.py on
each.

Rule (PREREGISTRATION amendment 5): within each persona kind, order the
personas by SHA-256 of SPLIT_SALT and the id; the first round(n * TEST_SHARE)
go to test, the rest to dev. The control personas are open
(truth/control_personas.json), carry no grades here, and are not split.
"""
import hashlib
import json
import os
import shutil
import sys

SPLIT_SALT = "engine-next-split/"
TEST_SHARE = 1 / 3              # amendment 5: a third of each kind is held out


def split(personas):
    """(dev ids, test ids), each sorted."""
    by_kind = {}
    for p in personas:
        by_kind.setdefault(p["kind"], []).append(p["id"])
    dev, test = [], []
    for kind in sorted(by_kind):
        ids = sorted(by_kind[kind], key=lambda i: hashlib.sha256((SPLIT_SALT + i).encode()).hexdigest())
        n = round(len(ids) * TEST_SHARE)
        test += ids[:n]
        dev += ids[n:]
    return sorted(dev), sorted(test)


def _read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _write(obj, path, compact=False):
    """compact for the grade table (one number per dish), as judge_runs.py writes it."""
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, sort_keys=True,
                  **({"separators": (",", ":")} if compact else {"indent": 1}))
        f.write("\n")


def write_set(ids, doc, grades, answers, attr_dir, out):
    keep = set(ids)
    os.makedirs(os.path.join(out, "attributes"), exist_ok=True)
    _write({**doc, "personas": [p for p in doc["personas"] if p["id"] in keep]}, os.path.join(out, "personas.json"))
    _write({"dish_ids": grades["dish_ids"],
            "grades": {j: {p: v for p, v in per.items() if p in keep} for j, per in grades["grades"].items()}},
           os.path.join(out, "grades.json"), compact=True)
    _write({j: {p: v for p, v in per.items() if p in keep} for j, per in answers.items()},
           os.path.join(out, "answers.json"))
    for fn in sorted(os.listdir(attr_dir)):
        if fn.startswith("rater_") and fn.endswith(".json"):
            shutil.copyfile(os.path.join(attr_dir, fn), os.path.join(out, "attributes", fn[len("rater_"):]))


def main(personas_path, collect_dir, attr_dir, dev_dir, test_dir):
    doc = _read(personas_path)
    grades = _read(os.path.join(collect_dir, "grades.json"))
    answers = _read(os.path.join(collect_dir, "answers.json"))
    dev, test = split(doc["personas"])
    write_set(dev, doc, grades, answers, attr_dir, dev_dir)
    write_set(test, doc, grades, answers, attr_dir, test_dir)
    print(len(dev), "dev;", len(test), "test")


if __name__ == "__main__":
    if len(sys.argv) != 6:
        raise SystemExit(__doc__)
    main(*sys.argv[1:])

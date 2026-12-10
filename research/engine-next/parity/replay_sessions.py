"""Session parity: replay the Swift engine's sessions through the Python port.

Reads the JSONL that `wsie-parity sessions` writes (see README.md), builds
the same context for engines/baseline, feeds it the same answers, skips and
refinements, and compares every step: question ids and option ids, and the
whole slate (primary and alternatives with reason, contrast and wildcard
flag), plus `noDishes` and `noImprovement` outcomes. It also checks the
prior and slot fit through the dump's FNV hashes, so a mismatch can be
placed before or after the first question.

    python -I -B parity/replay_sessions.py DUMP.jsonl [--summary parity/results/sessions_summary.json]
        [--sample parity/results/sample_sessions.jsonl]

Exit code 0 when at least 99.5% of sessions are identical.
"""
from __future__ import annotations

import argparse
import json
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

from bench.catalogue import load_catalogue                      # noqa: E402
from bench.interface import Answer, Context, HistoryEvent        # noqa: E402
from engines.baseline import make_engine                         # noqa: E402
from engines.baseline.core import Posterior                      # noqa: E402
from engines.baseline.prior import season_of                     # noqa: E402

# The brief's bar: at least 99.5% of sessions identical.
TARGET = 0.995
# Sample sessions copied to the test fixture: one per category, small history.
SAMPLE_CATEGORIES = ("plain", "presets", "history", "instant", "refine", "skip")
SAMPLE_MAX_BYTES = 6000


def hexbits(x: float) -> str:
    return struct.pack(">d", x).hex()


def fnv(text: str) -> str:
    """Fnv.hash (DishEngine/CatalogueIndex.swift): FNV-1a 64 over UTF-8."""
    h = 0xCBF29CE484222325
    for b in text.encode("utf-8"):
        h ^= b
        h = (h * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return f"{h:016x}"


def check_header(header: dict, engine) -> list:
    """The catalogue numbers must decode to the same doubles in both."""
    core = engine.core
    problems = []
    if [d["id"] for d in header["dishes"]] != core.ids:
        return ["dish id lists differ"]
    for row, d, fam in zip(header["dishes"], core.dishes, core.family):
        if row["popularity"] != hexbits(float(d["popularity"])):
            problems.append(f"{d['id']}: popularity")
        if row["availability"] != int(d["availability"]):
            problems.append(f"{d['id']}: availability")
        if row["family"] != fam:
            problems.append(f"{d['id']}: family")
        if row["slots"] != {k: hexbits(float(v)) for k, v in sorted(d["slots"].items())}:
            problems.append(f"{d['id']}: slots")
        seasons = d.get("seasons") or None
        want = None if seasons is None else {k: hexbits(float(v)) for k, v in sorted(seasons.items())}
        if row["seasons"] != want and not (row["seasons"] == {} and want is None):
            problems.append(f"{d['id']}: seasons")
        if row["attr"] != {k: int(v) for k, v in sorted(d["attr"].items())}:
            problems.append(f"{d['id']}: attr")
    return problems


def build_context(rec: dict, ids, mode="guided") -> Context:
    c = rec["context"]
    loc = c["local"]
    allowed = frozenset(i for i, bit in zip(ids, c["allowed"]) if bit == "1")
    history = tuple(HistoryEvent(e["dishId"], e["type"], float(e["timestamp"]), None, e["mode"])
                    for e in c["history"])
    return Context(
        now=float(c["now"]), local_minutes=loc["minuteOfDay"], weekday=loc["weekday"] - 1, month=loc["month"],
        hemisphere=c["hemisphere"],
        season=season_of(loc["month"], c["hemisphere"], {"spring": (3, 4, 5), "summer": (6, 7, 8),
                                                          "autumn": (9, 10, 11), "winter": (12, 1, 2)}) or "",
        presets=tuple(c["presets"]), allowed=allowed, history=history, seed=int(c["seed"]), mode=mode,
        previous_opener=c["previousOpener"], user_state=None,
        temperature_c=None if c["temperatureC"] is None else float(c["temperatureC"]))


def prior_hashes(session) -> tuple:
    """The same text Dumper.sessions hashes: id=hex(p) over the allowed prior,
    and id=hex(slot fit) over every dish."""
    base = session.state.base
    core = base.core
    allowed = [i for i in range(len(core.ids)) if base.allowed[i]]
    post = Posterior.from_logw(base.prior.log_prior, allowed)
    p = {core.ids[i]: post.p[k] for k, i in enumerate(post.indices)}
    prior_text = "".join(f"{i}={hexbits(p[i])}\n" for i in sorted(p))
    fit_text = "".join(f"{i}={hexbits(base.prior.slot_fit[n])}\n" for n, i in enumerate(core.ids))
    return fnv(prior_text), fnv(fit_text)


def replay(rec: dict, engine) -> dict | None:
    """None when every step matches, else the first difference."""
    ids = engine.core.ids
    ctx = build_context(rec, ids)
    s = engine.start(ctx)
    ph, fh = prior_hashes(s)
    where = {"n": rec["n"], "category": rec["category"]}
    if ph != rec["context"]["priorHash"] or fh != rec["context"]["slotFitHash"]:
        where["priorMismatch"] = {"prior": ph != rec["context"]["priorHash"],
                                  "slotFit": fh != rec["context"]["slotFitHash"]}
    for k, op in enumerate(rec["ops"]):
        kind = op["op"]
        if kind == "start":
            got = s.detail()
        elif kind == "answer":
            s.answer(Answer(op["question"], (op["option"],)))
            got = s.detail()
        elif kind == "recommendNow":
            s.recommend_now()
            got = s.detail()
        elif kind == "refine":
            got = s.refine_detail(op["refinement"], op["dishId"])
        else:
            raise ValueError(f"unknown op {kind}")
        if got != op["step"]:
            where.update(op=k, opKind=kind, expected=op["step"], got=got)
            return where
    # Instant sessions: mode "instant" must give the step that start + recommendNow gave.
    if rec["context"]["mode"] == "instant":
        si = engine.start(build_context(rec, ids, mode="instant"))
        want = next(op["step"] for op in rec["ops"] if op["op"] == "recommendNow")
        if si.detail() != want:
            where.update(op="instant-mode", expected=want, got=si.detail())
            return where
    return None if "priorMismatch" not in where else where


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("dump")
    ap.add_argument("--summary")
    ap.add_argument("--sample")
    args = ap.parse_args(argv)
    with open(args.dump, encoding="utf-8") as f:
        records = [json.loads(line) for line in f if line.strip()]
    header, sessions = records[0], [r for r in records[1:] if r.get("kind") == "session"]
    engine = make_engine(load_catalogue())
    header_problems = check_header(header, engine)
    for p in header_problems:
        print("header:", p)

    mismatches = []
    by_cat = {}
    ops = {}
    for rec in sessions:
        bad = replay(rec, engine)
        cat = by_cat.setdefault(rec["category"], {"sessions": 0, "identical": 0})
        cat["sessions"] += 1
        for op in rec["ops"]:
            key = f"{op['op']}->{op['step']['type']}"
            ops[key] = ops.get(key, 0) + 1
        if bad is None:
            cat["identical"] += 1
        else:
            mismatches.append(bad)
            print(json.dumps(bad)[:1500])
    total = len(sessions)
    same = total - len(mismatches)
    rate = same / total if total else 0.0
    print(f"sessions identical: {same} / {total} ({rate:.2%}); header problems: {len(header_problems)}")
    for k in sorted(by_cat):
        print(f"  {k:8s} {by_cat[k]['identical']}/{by_cat[k]['sessions']}")

    if args.summary:
        summary = {"dump_seed": header.get("seed"), "sessions": total, "identical": same,
                   "rate": round(rate, 6), "target": TARGET, "header_problems": header_problems,
                   "by_category": by_cat, "ops": dict(sorted(ops.items())),
                   "mismatches": mismatches}
        with open(args.summary, "w", encoding="utf-8") as f:
            json.dump(summary, f, indent=1, sort_keys=True)
            f.write("\n")
    if args.sample:
        bad_n = {m["n"] for m in mismatches}
        picked = []
        for cat in SAMPLE_CATEGORIES:
            for rec in sessions:
                line = json.dumps(rec, separators=(",", ":"))
                if rec["category"] == cat and rec["n"] not in bad_n and len(line) <= SAMPLE_MAX_BYTES \
                        and (cat not in ("history", "instant") or rec["context"]["history"]) \
                        and (cat != "refine" or any(o["step"]["type"] == "noImprovement" for o in rec["ops"])):
                    picked.append(line)
                    break
        with open(args.sample, "w", encoding="utf-8") as f:
            small = {k: v for k, v in header.items() if k != "dishes"}   # the dish rows are 80 KB
            f.write(json.dumps(small, separators=(",", ":")) + "\n")
            for line in picked:
                f.write(line + "\n")
    return 0 if rate >= TARGET and not header_problems else 1


if __name__ == "__main__":
    sys.exit(main())

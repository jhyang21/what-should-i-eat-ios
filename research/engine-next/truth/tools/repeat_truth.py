"""Repeat ratings (PREREGISTRATION 8.3): build the runs, then pool them.

    python -I -B truth/tools/repeat_truth.py make    PRIVATE_DIR PERSONAS.json GRADES.json
    python -I -B truth/tools/repeat_truth.py collect PRIVATE_DIR OUT_DIR [PERSONA_ID ...]

`make` writes PRIVATE_DIR/repeat/labels/runs/<judge>_<batch>.json: each
persona's story, time, day, month and diet, and its "liked" list (dishes any
panel judge graded 2 or more for it) under fresh opaque keys. The key map
goes to PRIVATE_DIR/repeat/labels/keymaps/.

`collect` reads the outputs that passed the method audit (intake.py
--repeat), pools opus and sonnet, and writes OUT_DIR/repeat.json (only the
personas named, if any are named; so the dev truth gets dev personas only)
plus an agreement report. Pooling rule: a staple or routine counts only when
both judges name it; tolerance is the mean of the two. A persona with low
agreement, or missing from either judge, gets no repeat behaviour.

The prompt (repeat_prompt.md) and this file are frozen by hash in the
amendment 4 entry before the first rating run.
"""
import hashlib
import json
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, ROOT)
sys.path.insert(0, HERE)

from bench.catalogue import load_catalogue  # noqa: E402
from judge_runs import PERSONA_FIELDS, menu_view  # noqa: E402

JUDGES = ("opus", "sonnet")         # no third vote: the haiku write route is blocked (VALIDITY.md)
PERSONAS_PER_RUN = 9                # 72 graded personas -> 8 batches -> 16 runs, inside the approved 19
LIKED_GRADE = 2                     # 8.3: staples come from the persona's own grade 2+ list
MAX_STAPLES, MAX_ROUTINES = 5, 2    # 8.3
WEEKDAYS = ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")
TOLERANCE_WORDS = ("no", "probably not", "probably", "yes")     # steps 0..3 -> 0, 1/3, 2/3, 1
TOLERANCE_DAYS = ("1", "3", "7", "14")
LOW_JACCARD = 1 / 3                 # 8.3: below this, the judges do not agree on the persona
MAX_STEP_GAP = 1                    # 8.3: tolerance answers more than one step apart = low agreement
HABIT_STAPLES = 2                   # 8.3: habit = 2+ pooled staples or a pooled routine
VARIETY_TOLERANCE_7 = 1 / 3         # 8.3: variety = tolerance at 7 days of 1/3 or less
# Amendment 6 (2026-12-10): the per-part floor failed on dev for both parts
# (staples mean J 0.19 over 29 named, routines 0.32 over 11). Frozen here so
# the test set gets the same boredom-only truth. Owner: the prereg; it changes
# only by a dated amendment with new judges.
DEV_DROPPED_PARTS = ("staples", "routines")
MIN_KEY_DIGITS = 4                  # opaque dish keys look like k4821 (as in the grading runs)
KEY_SPARSITY = 10                   # keys fill at most a tenth of their space


def run_seed(judge, batch):
    return int(hashlib.sha256(f"repeat/{judge}/{batch}".encode()).hexdigest()[:16], 16)


def opaque_keys(rng, need):
    """`need` distinct numeric keys, all the same width, filling at most
    1/KEY_SPARSITY of the space so a key says nothing about its dish. A width
    of w digits holds 9 * 10**(w-1) keys: four digits up to 900 keys, wider
    for a bigger catalogue."""
    width = MIN_KEY_DIGITS
    while 9 * 10 ** (width - 1) < need * KEY_SPARSITY:
        width += 1
    return rng.sample(range(10 ** (width - 1), 10 ** width), need)


def run_text(name, personas):
    """The run file as JSON with one liked dish a line, so the judge's Read
    tool shows whole dishes and a batch fits in a few reads."""
    def one(x):
        return json.dumps(x, ensure_ascii=False)
    blocks = []
    for p in personas:
        head = one({k: v for k, v in p.items() if k != "liked"})[:-1]
        blocks.append(head + ', "liked": [\n' + ",\n".join(one(i) for i in p["liked"]) + "\n]}")
    return '{"run": ' + one(name) + ', "personas": [\n' + ",\n".join(blocks) + "\n]}\n"


def read_json(path, encoding="utf-8"):
    with open(path, encoding=encoding) as f:
        return json.load(f)


def write_json(obj, path, **kw):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, **kw)


def base(private):
    return os.path.join(private, "repeat", "labels")


def make(private, personas_path, grades_path):
    cat = load_catalogue()
    view = {d["id"]: v for d, v in zip(cat.dishes, menu_view(cat))}
    g = read_json(grades_path)
    ids, grades = g["dish_ids"], g["grades"]

    def liked(pid):
        return sorted({d for j in grades if pid in grades[j]
                       for d, x in zip(ids, grades[j][pid]) if x >= LIKED_GRADE})

    # A persona no judge graded has no liked list to rate (batch 19; amendment 5).
    # Batches are cut by position in this list and existing run files are kept,
    # so the list must not change order once runs exist.
    personas = [p for p in read_json(personas_path)["personas"] if any(p["id"] in grades[j] for j in grades)]
    L = base(private)
    for sub in ("runs", "keymaps"):
        os.makedirs(os.path.join(L, sub), exist_ok=True)
    made = 0
    for judge in JUDGES:
        for b in range(0, len(personas), PERSONAS_PER_RUN):
            name = f"{judge}_{b // PERSONAS_PER_RUN:02d}"
            if os.path.exists(os.path.join(L, "runs", name + ".json")):
                continue                  # never overwrite a run
            rng = random.Random(run_seed(judge, b // PERSONAS_PER_RUN))
            batch = personas[b:b + PERSONAS_PER_RUN]
            likes = [liked(p["id"]) for p in batch]
            keys = iter(opaque_keys(rng, sum(map(len, likes))))
            out, keymap = [], {}
            for p, mine in zip(batch, likes):
                rng.shuffle(mine)
                items = []
                for d in mine:
                    k = f"k{next(keys)}"
                    v = view[d]
                    items.append({"key": k, "name": v["name"], "cuisine": v["cuisine"], "course": v["course"],
                                  "blurb": v["blurb"]})
                    keymap[k] = d
                out.append({**{f: p[f] for f in PERSONA_FIELDS}, "liked": items})
            with open(os.path.join(L, "runs", name + ".json"), "w", encoding="utf-8") as f:
                f.write(run_text(name, out))
            write_json(keymap, os.path.join(L, "keymaps", name + ".json"))
            made += 1
    print(made, "runs")


def parse(out, run, keymap):
    """{persona id: rating} from one output. A broken output raises
    ValueError(persona id or None, reason), so the caller can keep a persona
    of the other set out of its report."""
    if not isinstance(out, dict) or out.get("run") != run["run"]:
        raise ValueError(None, "the answer names another run")
    liked = {p["id"]: {i["key"] for i in p["liked"]} for p in run["personas"]}
    res = {}
    for pid in liked:
        try:
            r = out["personas"][pid]
            staples = list(r["staples"])
            routines = [tuple(x) for x in r["routines"]]
            if len(staples) > MAX_STAPLES or len(routines) > MAX_ROUTINES:
                raise ValueError("too many staples or routines")
            if any(k not in liked[pid] for k in staples + [k for _, k in routines]):
                raise ValueError("a key outside its liked list")
            if any(len(x) != 2 or x[0] not in WEEKDAYS for x in routines):
                raise ValueError("bad routine")
            tol = {d: TOLERANCE_WORDS.index(r["tolerance"][d]) for d in TOLERANCE_DAYS}
        except (KeyError, TypeError, ValueError) as e:
            raise ValueError(pid, str(e) if isinstance(e, ValueError) else f"missing or malformed {e}") from e
        res[pid] = {"staples": {keymap[k] for k in staples},
                    "routines": {(w, keymap[k]) for w, k in routines}, "steps": tol}
    return res


def jaccard(a, b):
    """None when neither judge named anything: that is no evidence of
    agreement (amendment 6, revised), so it neither counts as 1 nor as low agreement."""
    return None if not a and not b else len(a & b) / len(a | b)


def pool(a, b):
    """8.3: pooled profile of one persona from two judges, with its agreement."""
    js, jr = jaccard(a["staples"], b["staples"]), jaccard(a["routines"], b["routines"])
    gap = max(abs(a["steps"][d] - b["steps"][d]) for d in TOLERANCE_DAYS)
    agree = {"staples_jaccard": js, "routines_jaccard": jr, "tolerance_gap": gap}
    if any(j is not None and j < LOW_JACCARD for j in (js, jr)) or gap > MAX_STEP_GAP:
        return None, agree
    routines = {}
    for w, d in sorted(a["routines"] & b["routines"]):
        routines.setdefault(w, d)                 # two shared routines on one weekday: the first by dish id
    tol = {d: (a["steps"][d] + b["steps"][d]) / 2 / (len(TOLERANCE_WORDS) - 1) for d in TOLERANCE_DAYS}
    staples = sorted(a["staples"] & b["staples"])
    return {"staples": staples, "routines": sorted(routines.items()), "tolerance": tol,
            "habit": len(staples) >= HABIT_STAPLES or bool(routines),
            "variety": tol["7"] <= VARIETY_TOLERANCE_7}, agree


def collect(private, out_dir, only=()):
    L = base(private)
    named = set(only)
    ratings, report = {j: {} for j in JUDGES}, {"runs": {}, "personas": {}}
    for fn in sorted(os.listdir(os.path.join(L, "runs"))):     # every planned run, answered or not
        name, judge = fn[:-5], fn.split("_")[0]
        audit_path, out_path = os.path.join(L, "audit", fn), os.path.join(L, "out", fn)
        audit = read_json(audit_path) if os.path.exists(audit_path) else {"pass": False}
        rec = {"audit_pass": bool(audit.get("pass")), "format_ok": False}
        if not os.path.exists(out_path):
            got, rec["error"] = {}, "could not decide" if audit.get("could_not_decide") else "no answer"
        else:
            try:
                got = parse(read_json(out_path, "utf-8-sig"), read_json(os.path.join(L, "runs", fn)),
                            read_json(os.path.join(L, "keymaps", fn)))
                rec["format_ok"] = True
            except (OSError, UnicodeDecodeError, json.JSONDecodeError) as e:     # before ValueError: subclasses
                got, rec["error"] = {}, f"unreadable answer: {type(e).__name__}"
            except ValueError as e:
                pid, why = e.args if len(e.args) == 2 else (None, str(e))
                # The open report must not name a persona of the test set.
                shown = pid is None or not named or pid in named
                got, rec["error"] = {}, (f"{pid}: {why}" if pid else why) if shown else "a persona outside this set"
        rec["accepted"] = rec["audit_pass"] and rec["format_ok"]
        report["runs"][name] = rec
        if rec["accepted"] and judge in ratings:
            ratings[judge].update(got)
    profiles = {}
    # The report covers only the set it is written beside (dev or test); a named
    # persona no accepted run rated shows as missing_judge.
    everyone = sorted(named or set().union(*[set(r) for r in ratings.values()]))
    for pid in everyone:
        if not all(pid in ratings[j] for j in JUDGES):
            report["personas"][pid] = {"missing_judge": True}
            continue
        prof, agree = pool(*(ratings[j][pid] for j in JUDGES))
        report["personas"][pid] = {**agree, "low_agreement": prof is None}
        if prof is not None:
            profiles[pid] = prof
    rated = [v for v in report["personas"].values() if "staples_jaccard" in v]

    def mean(xs):
        xs = list(xs)
        return sum(xs) / len(xs) if xs else None            # None, not 0, when there is nothing to average

    agreement = {"personas_rated_by_both": len(rated),
                 "tolerance_within_one_step": mean(v["tolerance_gap"] <= MAX_STEP_GAP for v in rated),
                 "low_agreement_share": mean(v["low_agreement"] for v in rated),
                 "variety": sum(p["variety"] for p in profiles.values())}
    for part in ("staples", "routines"):                    # only where at least one judge named one
        js = [v[f"{part}_jaccard"] for v in rated if v[f"{part}_jaccard"] is not None]
        agreement.update({f"{part}_named_by_either": len(js), f"mean_{part}_jaccard": mean(js),
                          f"{part}_jaccard_1": sum(j == 1 for j in js), f"{part}_jaccard_0": sum(j == 0 for j in js)})
    # Floor per part (amendment 6): a part (staples, routines) whose mean Jaccard,
    # over personas where either judge named one, is below LOW_JACCARD is emptied
    # from every profile. Who is memoryless does not change. Tolerance stays.
    # A part dropped on dev stays dropped in every set, so dev and test hold the same kind of truth.
    # DEV_DROPPED_PARTS names both parts today, so the computed floor changes nothing; it stays
    # as the written rule for a set rated by new judges.
    dropped = [p for p in ("staples", "routines") if p in DEV_DROPPED_PARTS or
               (agreement[f"mean_{p}_jaccard"] is not None and agreement[f"mean_{p}_jaccard"] < LOW_JACCARD)]
    for prof in profiles.values():
        for part in dropped:
            prof[part] = []
        prof["habit"] = len(prof["staples"]) >= HABIT_STAPLES or bool(prof["routines"])
    agreement.update(parts_dropped=dropped, habit=sum(p["habit"] for p in profiles.values()),
                     boredom_curve=sum(any(v < 1 for v in p["tolerance"].values()) for p in profiles.values()))
    report["agreement"] = agreement
    memoryless = {"staples": [], "routines": [], "tolerance": {d: 1.0 for d in TOLERANCE_DAYS},
                  "habit": False, "variety": False}
    personas = {pid: profiles.get(pid, memoryless) for pid in everyone}
    os.makedirs(out_dir, exist_ok=True)
    write_json({"personas": personas}, os.path.join(out_dir, "repeat.json"), indent=0, sort_keys=True)
    write_json(report, os.path.join(out_dir, "repeat_report.json"), indent=1, sort_keys=True)
    print(json.dumps(report["agreement"]))


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "make":
        make(*sys.argv[2:5])
    elif cmd == "collect":
        collect(sys.argv[2], sys.argv[3], sys.argv[4:])
    else:
        raise SystemExit(__doc__)

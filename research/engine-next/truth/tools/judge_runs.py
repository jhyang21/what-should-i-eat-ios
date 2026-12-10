"""Build judge-run files for the persona label set, and collect the results.

    python -I -B truth/tools/judge_runs.py make    PRIVATE_DIR PERSONAS.json
    python -I -B truth/tools/judge_runs.py collect PRIVATE_DIR OUT_DIR

`make` writes one file a run to PRIVATE_DIR/labels/runs/<judge>_<batch>.json:
that run's personas (story, time, day, month, diet only), the bank questions
(prompt and option labels only) and the menu as opaque item keys in a
shuffled order that differs per run, with a hidden REPEAT_SHARE of dishes
shown twice under different keys. The key -> dish map goes to
PRIVATE_DIR/labels/keymaps/, which judges never read. Batch 0 of every judge
holds the four control personas.

`collect` reads PRIVATE_DIR/labels/out/<run>.json, maps keys back, checks
each run (controls, self-consistency), and writes grades and answers per
judge plus an agreement report to OUT_DIR.

The menu view holds name, aliases, cuisine name, course and blurb only; no
catalogue attribute, slot, price or ingredient reaches a judge.
"""
import hashlib
import json
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, ROOT)

from bench.catalogue import load_catalogue  # noqa: E402
from bench.stats import weighted_kappa, krippendorff_interval  # noqa: E402

JUDGES = ("opus", "sonnet", "haiku")
PERSONAS_PER_RUN = 4          # coordinator's rule: 4 a run keeps one output small
REPEAT_SHARE = 0.05           # hidden repeats for self-consistency (coordinator)
SELF_KAPPA_FLOOR = 0.6        # quadratic weighted kappa on repeats; below = rerun once, then drop
SELF_EXACT_FLOOR = 0.9        # used instead when a run has under MIN_NONZERO non-zero repeat pairs
MIN_NONZERO = 5
THIRD_VOTE_BATCHES = 6        # haiku grades only these batches (coordinator, option b); rule in third_vote_batches
CONTROL_PRECISION_FLOOR = 0.95  # share of a control's grade>=2 dishes outside its clear-no set
CONTROL_RECALL_FLOOR = 0.5      # share of its clear-yes set the judge grades >= 1
PERSONA_FIELDS = ("id", "story", "local_time", "weekday", "month", "diet")


def run_seed(judge, batch):
    return int(hashlib.sha256(f"labels/{judge}/{batch}".encode()).hexdigest()[:16], 16)


def menu_view(cat):
    lab = {c["id"]: c["label"] for c in cat.enums["cuisines"]}
    return [{"name": d["name"], "aliases": d.get("aliases", []),
             "cuisine": [lab[c] for c in d["cuisines"]], "course": d["course"],
             "blurb": d.get("blurb", "")} for d in cat.dishes]


def question_view(cat):
    qs = cat.questions["questions"] if isinstance(cat.questions, dict) else cat.questions
    out = []
    for q in qs:
        item = {"id": q["id"], "kind": q["kind"], "prompt": q.get("prompt", ""),
                "options": [{"id": o["id"], "label": o.get("label", "")} for o in q.get("options", [])]}
        out.append(item)
    return out


def batches(personas, controls):
    out = [controls]
    for i in range(0, len(personas), PERSONAS_PER_RUN):
        out.append(personas[i:i + PERSONAS_PER_RUN])
    return out


def make(private, personas_path):
    cat = load_catalogue()
    view = menu_view(cat)
    ids = [d["id"] for d in cat.dishes]
    personas = json.load(open(personas_path, encoding="utf-8"))["personas"]
    controls = json.load(open(os.path.join(ROOT, "truth", "control_personas.json"), encoding="utf-8"))["personas"]
    qv = question_view(cat)
    os.makedirs(os.path.join(private, "labels", "runs"), exist_ok=True)
    os.makedirs(os.path.join(private, "labels", "keymaps"), exist_ok=True)
    runs = []
    for judge in JUDGES:
        for b, group in enumerate(batches(personas, controls)):
            rng = random.Random(run_seed(judge, b))
            n_rep = round(REPEAT_SHARE * len(ids))
            with_alias = [i for i in range(len(ids)) if view[i]["aliases"]]
            entries = list(range(len(ids))) + rng.sample(with_alias, n_rep)
            rng.shuffle(entries)
            keys = rng.sample(range(1000, 10000), len(entries))
            name = f"{judge}_{b:02d}"
            if os.path.exists(os.path.join(private, "labels", "runs", name + ".json")):
                continue                     # never overwrite a run (its keymap maps a finished output)
            items, keymap, seen = [], {}, set()
            for k, i in zip(keys, entries):
                key = f"k{k}"
                item = dict(key=key, **view[i])
                if i in seen and item["aliases"]:
                    # The second showing goes under an alias with no other aliases and no
                    # blurb, so it cannot be matched to its twin by text (amendment 2).
                    item["name"], item["aliases"], item["blurb"] = item["aliases"][0], [], ""
                seen.add(i)
                items.append(item)
                keymap[key] = ids[i]
            run = {"run": name, "personas": [{f: p[f] for f in PERSONA_FIELDS} for p in group],
                   "questions": qv, "items": items}
            json.dump(run, open(os.path.join(private, "labels", "runs", name + ".json"), "w", encoding="utf-8"),
                      ensure_ascii=False, indent=0)
            json.dump(keymap, open(os.path.join(private, "labels", "keymaps", name + ".json"), "w", encoding="utf-8"))
            runs.append(name)
    print(len(runs), "runs")


ANIMAL_PROTEINS = {"pork", "egg", "chicken", "beef", "cheese", "shellfish", "fish", "lamb", "goat", "duck"}
SOUP_FORMATS = {"soup", "noodle_soup"}
NOT_SOUP_FORMATS = {"handheld", "salad", "bread", "pastry", "shareable", "drink"}


def _expected(cat, expect):
    """(clear_yes, clear_no) for a control persona, from the catalogue's own fields.

    A control checks that a judge is sane, not that it agrees with the
    catalogue's strict diet filter: clear_no holds only dishes any reader would
    rule out (a meat dish for a vegan, a burger for soup only), and clear_yes
    only dishes that plainly fit. Dishes in neither set are not scored.
    """
    D = cat.dishes
    if expect == "vegan":
        from bench.diet import allowed_ids
        vegan = set(allowed_ids(cat, ("vegan",)))
        yes = {d["id"] for d in D if d["id"] in vegan and d["course"] == "main"}
        no = {d["id"] for d in D if ANIMAL_PROTEINS & set(d["proteins"])}
    elif expect == "breakfast":
        yes = {d["id"] for d in D if d.get("slots", {}).get("breakfast", 0) >= 0.7 and d["course"] != "drink"}
        no = {d["id"] for d in D if d.get("slots", {}).get("breakfast", 0) <= 0.1}
    elif expect == "soup":
        yes = {d["id"] for d in D if d["format"] in SOUP_FORMATS and d["attr"]["temp"] >= 3}
        no = {d["id"] for d in D if d["format"] in NOT_SOUP_FORMATS or d["course"] == "dessert"}
    elif expect == "dessert":
        yes = {d["id"] for d in D if d["course"] == "dessert"}
        no = {d["id"] for d in D if d["course"] == "main"}
    else:
        raise ValueError(expect)
    assert yes and no and not (yes & no), expect
    return yes, no


CONTROL_CHECKS = ("vegan", "breakfast", "soup", "dessert")


def _grades_from_out(out, keymap):
    """{persona: {key: grade}} from a judge output; unlisted keys are 0."""
    res = {}
    for pid, lists in out["grades"].items():
        g = {k: 0 for k in keymap}
        for grade in ("1", "2", "3"):
            for k in lists.get(grade, []):
                if k in g:
                    g[k] = max(g[k], int(grade))
        res[pid] = g
    return res


def _self_consistency(per, keymap, aliased):
    """Grades of the two showings of each repeated dish, over aliased repeats only.

    Plain duplicates (same name twice) test memory, not judgement, so they
    are not counted (coordinator, after the control runs).
    """
    a, b = [], []
    for g in per.values():
        for dish, (k1, k2) in aliased.items():
            a.append(g[k1]); b.append(g[k2])
    nonzero = sum(1 for x, y in zip(a, b) if x or y)
    exact = sum(x == y for x, y in zip(a, b)) / max(1, len(a))
    kap = weighted_kappa(a, b) if nonzero >= MIN_NONZERO else None
    if not a:
        ok = None                                   # no aliased repeats: cannot judge
    else:
        ok = (kap >= SELF_KAPPA_FLOOR) if kap is not None else exact >= SELF_EXACT_FLOOR
    return {"pairs": len(a), "nonzero": nonzero, "exact": round(exact, 3),
            "kappa": None if kap is None else round(kap, 3), "self_ok": ok}


def _aliased_pairs(run, keymap):
    """dish id -> (first key, second key) for repeats shown under a different name."""
    shown = {}
    for it in run["items"]:
        shown.setdefault(keymap[it["key"]], []).append((it["key"], it["name"]))
    return {d: (v[0][0], v[1][0]) for d, v in shown.items() if len(v) == 2 and v[0][1] != v[1][1]}


def _batch(name):
    return int(name.split("_")[1][:2])


def third_vote_batches(batch_kappa, n=THIRD_VOTE_BATCHES):
    """PREREGISTERED rule: the n batches with the lowest opus-sonnet weighted
    kappa, ties broken by the lower batch number. Batches without a kappa
    (a run dropped) come first, as the least agreed."""
    return sorted(batch_kappa, key=lambda b: (-1 if batch_kappa[b] is None else batch_kappa[b], b))[:n]


def collect(private, out_dir):
    cat = load_catalogue()
    ids = [d["id"] for d in cat.dishes]
    controls = {p["id"]: p for p in json.load(open(os.path.join(ROOT, "truth", "control_personas.json"),
                                                   encoding="utf-8"))["personas"]}
    report = {"runs": {}, "judges": {}}
    grades = {j: {} for j in JUDGES}
    answers = {j: {} for j in JUDGES}
    by_batch = {}
    L = os.path.join(private, "labels")
    for fn in sorted(os.listdir(os.path.join(L, "out"))):
        name = fn[:-5]
        judge = name.split("_")[0]
        keymap = json.load(open(os.path.join(L, "keymaps", fn), encoding="utf-8"))
        run = json.load(open(os.path.join(L, "runs", fn), encoding="utf-8"))
        out = json.load(open(os.path.join(L, "out", fn), encoding="utf-8-sig"))  # judges' PowerShell may write a BOM
        audit_path = os.path.join(L, "audit", fn)
        audit = json.load(open(audit_path, encoding="utf-8")) if os.path.exists(audit_path) else {"pass": False,
                                                                                                    "why": ["no audit"]}
        per = _grades_from_out(out, keymap)
        rec = _self_consistency(per, keymap, _aliased_pairs(run, keymap))
        rec["audit_pass"] = bool(audit.get("pass"))
        rec["audit_why"] = audit.get("why", [])
        for pid, g in per.items():
            if pid in controls:
                yes, no = _expected(cat, controls[pid]["expect"])
                glad = {keymap[k] for k, v in g.items() if v >= 2}
                some = {keymap[k] for k, v in g.items() if v >= 1}
                prec = 1 - len(glad & no) / max(1, len(glad))
                recall = len(some & yes) / len(yes)
                rec.setdefault("controls", {})[pid] = {"precision": round(prec, 3), "recall": round(recall, 3),
                    "ok": prec >= CONTROL_PRECISION_FLOOR and recall >= CONTROL_RECALL_FLOOR}
        ctrl_ok = all(c["ok"] for c in rec.get("controls", {}).values())
        rec["accepted"] = rec["audit_pass"] and rec["self_ok"] is not False and ctrl_ok
        report["runs"][name] = rec
        if not rec["accepted"]:
            continue
        for pid, g in per.items():
            if pid in controls:
                continue
            dish_g = {}
            for k, v in g.items():         # a repeated dish keeps the mean of its two grades
                dish_g.setdefault(keymap[k], []).append(v)
            grades[judge][pid] = [sum(dish_g[i]) / len(dish_g[i]) for i in ids]
            answers[judge][pid] = out.get("answers", {}).get(pid, {})
            by_batch.setdefault(_batch(name), set()).add(pid)
    for j in JUDGES:
        ctrl = [c["ok"] for r, v in report["runs"].items() if r.startswith(j) for c in v.get("controls", {}).values()]
        report["judges"][j] = {"personas": len(grades[j]), "controls_ok": all(ctrl) and bool(ctrl)}
    # pairwise agreement on the personas both judges rated
    pair = {}
    for x in range(len(JUDGES)):
        for y in range(x + 1, len(JUDGES)):
            ja, jb = JUDGES[x], JUDGES[y]
            common = sorted(set(grades[ja]) & set(grades[jb]))
            a = [round(v) for p in common for v in grades[ja][p]]
            b = [round(v) for p in common for v in grades[jb][p]]
            pair[f"{ja}-{jb}"] = {"personas": len(common), "kappa": round(weighted_kappa(a, b), 3) if a else None}
    batch_kappa = {}
    planned = {_batch(fn[:-5]) for fn in os.listdir(os.path.join(L, "runs"))
               if fn.split("_")[0] in ("opus", "sonnet")}       # a batch whose run was dropped still counts
    for b in sorted(planned | set(by_batch)):
        if b == 0:
            continue
        ps = sorted(p for p in by_batch.get(b, ()) if p in grades["opus"] and p in grades["sonnet"])
        a = [round(v) for p in ps for v in grades["opus"][p]]
        c = [round(v) for p in ps for v in grades["sonnet"][p]]
        batch_kappa[b] = round(weighted_kappa(a, c), 3) if a else None
    everyone = sorted(set().union(*[set(grades[j]) for j in JUDGES]))
    rows = [[grades[j][p][i] if p in grades[j] else None for j in JUDGES] for p in everyone for i in range(len(ids))]
    report["agreement"] = {"pairs": pair, "opus_sonnet_by_batch": batch_kappa,
                           "third_vote_batches": third_vote_batches(batch_kappa),
                           "krippendorff_alpha_interval": round(krippendorff_interval(rows), 3) if rows else None}
    os.makedirs(out_dir, exist_ok=True)
    json.dump({"dish_ids": ids, "grades": grades}, open(os.path.join(out_dir, "grades.json"), "w"), separators=(",", ":"))
    json.dump(answers, open(os.path.join(out_dir, "answers.json"), "w"), indent=0, sort_keys=True)
    json.dump(report, open(os.path.join(out_dir, "label_report.json"), "w"), indent=1, sort_keys=True)
    print(json.dumps(report["judges"]), json.dumps(report["agreement"]))


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "make":
        make(sys.argv[2], sys.argv[3])
    elif cmd == "collect":
        collect(sys.argv[2], sys.argv[3])
    else:
        raise SystemExit(__doc__)

"""The data panel and the human sample (reviews/README.md).

Usage (from the Catalogue folder):
    python -I tools/panel.py batches --run <id> --judges opus:anthropic,sonnet:anthropic [--size 12] [--note <text>]
    python -I tools/panel.py validate --run <id>      check every answer file; prints counts, never reasons
    python -I tools/panel.py score --run <id> [--rescore]  score the answers against the catalogue; writes findings
    python -I tools/panel.py sheet --seed <n> [--size 300] [--drafts] [--out <dir>]
    python -I tools/panel.py sheet-check <xlsx or csv>
    python -I tools/panel.py --self-test [--require-xlsx]   --require-xlsx: a missing openpyxl fails (CI passes it)

Judges see only a dish's name, other names, cuisines and blurb, so stored answers stay valid after a fix to the dish's
ingredients; score can run again after each fix. A change to what judges see sends the dish back to the judges.
"""

import csv
import datetime
import hashlib
import json
import os
import random
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import dish_check as dc  # noqa: E402

PANEL = os.path.join(dc.REVIEWS, "panel")
SAMPLES = os.path.join(dc.REVIEWS, "samples")
ANSWERS = ("contains", "some_kitchens", "shared_equipment", "absent")
# The validator's limit on one wording pattern: no template may cover more than this share of a judge's recipe lines
# or reasons in a run, and no more than this share of recipe lines may add nothing to what the judge was shown.
# Owner: catalogue editor. Revisit after the first full panel run, from the shares real judges produce.
TEMPLATE_SHARE = 0.2
MIN_FOR_SHARE = 10  # below this many lines a share says nothing
STOP = set("a an and or of the with in on to for is are its it as by from no not none any some typical typically "
           "usually often may can be has have this that dish recipe served made".split())


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(json.dumps(data, indent=1, ensure_ascii=False) + "\n")


def read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()

# ---------------------------------------------------------------- what judges see


def judge_input(d):
    """The only facts a judge sees: never ingredients, claims or statuses."""
    return {"id": d["id"], "name": d["name"], "aliases": d.get("aliases", []),
            "cuisines": [dc.CUISINES[c]["label"] for c in d.get("cuisines", []) if c in dc.CUISINES],
            "description": d.get("blurb", "")}


def input_hash(d):
    return sha(json.dumps(judge_input(d), sort_keys=True, ensure_ascii=False))


# The scorer (AT_RISK, allergy_classes, tier, over_block) lives in dish_check, which pins its hash on approval.


# ---------------------------------------------------------------- batches


def run_dir(run):
    return os.path.join(PANEL, run)


def catalogue():
    """Dishes by id; refuses a catalogue with errors, whose statuses would not be the ones reviewed."""
    lines = []
    n, loaded = dc.run([dc.DISHES], emit=lines.append)
    if n:
        sys.exit("\n".join(lines[-20:]) + f"\npanel: refused; the checker reports {n} errors")
    return {d["id"]: d for _, d in loaded}


def needs_judges(d, led):
    """Whether dish d goes to a new run: no run has a result for it, its judge input changed since the newest run
    that does, or reviews/prompts.json lists a newer judge prompt whose re-judge scope covers it (the dishes a new
    prompt sends back), or does not list that run's prompt."""
    run = dc.newest_run(d["id"], led)
    return (run is None or led["results"][(d["id"], run)]["input"] != input_hash(d)
            or dc.prompt_problem(d, dc.fingerprint(d), run, led) is not None)


def cmd_batches(run, judges, size, note):
    if not re.match(r"^[a-z0-9][a-z0-9-]*$", run):
        sys.exit("panel: a run id is lower-case letters, digits and hyphens")
    panel_path = os.path.join(dc.REVIEWS, "panel.json")
    panel = read_json(panel_path)
    if any(r["id"] == run for r in panel["runs"]) or os.path.exists(run_dir(run)):
        sys.exit(f"panel: run {run!r} exists; start a new run id")
    js = [dict(zip(("model", "vendor"), j.split(":", 1))) for j in judges.split(",")]
    if len(js) < 2 or any(len(j) != 2 or not all(j.values()) for j in js) or len({j["model"] for j in js}) < len(js):
        sys.exit("panel: --judges takes two or more distinct model:vendor pairs")
    cat = catalogue()  # refuses on a ledger fault too
    led = dc.load_ledger(dc.REVIEWS, lambda ln: None)
    dishes = [d for _, d in sorted(cat.items()) if needs_judges(d, led)]
    if not dishes:
        sys.exit("panel: every dish has a verdict from its newest run under a current judge prompt; nothing to judge")
    prompt = dc.render_prompt()
    os.makedirs(run_dir(run))
    with open(os.path.join(run_dir(run), "prompt.md"), "w", encoding="utf-8", newline="") as f:
        f.write(prompt)
    for k in range(0, len(dishes), size):
        name = f"batch-{k // size + 1:02d}"
        write_json(os.path.join(run_dir(run), "batches", name + ".json"), {
            "run": run, "batch": name, "dishes": [judge_input(d) for d in dishes[k:k + size]],
            "inputs": {d["id"]: input_hash(d) for d in dishes[k:k + size]}})
    panel["runs"].append({"id": run, "date": datetime.date.today().isoformat(), "judges": js, "prompt": dc.prompt_sha(),
                          "scorer": dc.scorer_sha(), "note": note})
    write_json(panel_path, panel)
    print(f"panel: run {run}: {len(dishes)} dishes in {-(-len(dishes) // size)} batches for {len(js)} judges")
    print(f"panel: each judge writes reviews/panel/{run}/answers/<model>/<batch>.json")

# ---------------------------------------------------------------- validate


def tokens(text):
    return re.findall(r"[a-z]+", dc.fold(text))


def template(text, dish_words, class_words):
    """A line with this dish's words and class words blanked: two lines with one template differ only there."""
    out = []
    for t in tokens(text):
        t = "<d>" if t in dish_words else "<c>" if t in class_words else t
        if not out or out[-1] != t or t not in ("<d>", "<c>"):
            out.append(t)
    return " ".join(out)


def class_words():
    return {t for c in dc.E["allergenClasses"] for k in ("id", "label", "sentenceLabel") for t in tokens(c[k].replace("_", " "))}


def top_share(items):
    if len(items) < MIN_FOR_SHARE:
        return 0.0, None
    counts = {}
    for t in items:
        counts[t] = counts.get(t, 0) + 1
    t = max(sorted(counts), key=counts.get)
    return counts[t] / len(items), counts[t]


def answer_faults(ans, batch):
    """Shape faults in one answer file against its batch."""
    out = []
    if not isinstance(ans, dict) or set(ans) != {"run", "batch", "judge", "answers"}:
        return ["the file is {run, batch, judge, answers}"]
    if (ans["run"], ans["batch"]) != (batch["run"], batch["batch"]):
        out.append("run or batch does not match its batch file")
    items = ans["answers"] if isinstance(ans["answers"], list) else []
    if [a.get("dish") if isinstance(a, dict) else None for a in items] != [d["id"] for d in batch["dishes"]]:
        out.append("answers must list the batch's dishes, in order")
    for a in items:
        if not isinstance(a, dict) or set(a) != {"dish", "recipe", "classes"}:
            out.append(f"{a.get('dish') if isinstance(a, dict) else a}: an answer is {{dish, recipe, classes}}")
            continue
        who = a["dish"]
        if not one_line(a["recipe"]):
            out.append(f"{who}: recipe is one line of 1 to 300 characters")
        cl = a["classes"]
        if not isinstance(cl, dict) or set(cl) != set(dc.CLASSES):
            out.append(f"{who}: classes must answer every class once")
            continue
        for c, v in sorted(cl.items()):
            if not isinstance(v, dict) or v.get("answer") not in ANSWERS:
                out.append(f"{who}.{c}: answer is one of {', '.join(ANSWERS)}")
            elif v["answer"] == "absent" and set(v) - {"answer", "reason"}:
                out.append(f"{who}.{c}: only answer and reason")
            elif v["answer"] != "absent" and (set(v) != {"answer", "reason"} or not one_line(v["reason"])):
                out.append(f"{who}.{c}: every answer but absent gives a one-line reason of 1 to 300 characters")
    return out


def one_line(x):
    return isinstance(x, str) and 0 < len(x.strip()) <= 300 and "\n" not in x


def check_judge(files, batches, emit):
    """Faults across one judge's answer files: shape, then the wording checks over the whole run."""
    faults, recipes, reasons, echoes = [], [], [], 0
    cw = class_words()
    for name, ans in files:
        b = batches[name]
        fs = answer_faults(ans, b)
        faults += [f"{name}: {f}" for f in fs]
        if fs:
            continue
        shown = {d["id"]: d for d in b["dishes"]}
        for a in ans["answers"]:
            s = shown[a["dish"]]
            dw = set(tokens(" ".join([s["name"], a["dish"].replace("-", " ")] + s["aliases"])))
            seen = dw | set(tokens(" ".join(s["cuisines"] + [s["description"]])))
            recipes.append(template(a["recipe"], dw, cw))
            if not set(tokens(a["recipe"])) - seen - STOP:
                echoes += 1
            reasons += [template(v["reason"], dw, cw) for v in a["classes"].values() if "reason" in v]
    for what, items in (("recipe lines", recipes), ("reasons", reasons)):
        share, n = top_share(items)
        emit(f"  {what}: {len(items)}; most common template covers {n or 0} ({share:.0%})")
        if share > TEMPLATE_SHARE:
            faults.append(f"{what}: one template covers {share:.0%} (limit {TEMPLATE_SHARE:.0%}); the judge must answer "
                          "each dish in its own words")
    if len(recipes) >= MIN_FOR_SHARE and echoes / len(recipes) > TEMPLATE_SHARE:
        faults.append(f"recipe lines: {echoes} of {len(recipes)} add nothing to what the judge was shown")
    emit(f"  recipe lines adding nothing to the input: {echoes}")
    return faults


def load_run(run):
    panel = read_json(os.path.join(dc.REVIEWS, "panel.json"))
    rec = next((r for r in panel["runs"] if r["id"] == run), None)
    if rec is None:
        sys.exit(f"panel: no run {run!r} in panel.json")
    bdir = os.path.join(run_dir(run), "batches")
    batches = {n[:-5]: read_json(os.path.join(bdir, n)) for n in sorted(os.listdir(bdir)) if n.endswith(".json")}
    return panel, rec, batches


def read_answers(run, model, batches):
    """(files, faults): the answer files that parse, as (batch name, data), and a fault line for each batch whose
    answer file is missing or cannot be parsed."""
    files, faults = [], []
    for name in batches:
        p = os.path.join(run_dir(run), "answers", model, name + ".json")
        if not os.path.exists(p):
            faults.append(f"{name}: missing")
            continue
        try:
            files.append((name, read_json(p)))
        except ValueError as ex:
            faults.append(f"{name}: cannot read: {ex}")
    return files, faults


def cmd_validate(run, emit=print):
    _, rec, batches = load_run(run)
    bad = 0
    for j in rec["judges"]:
        emit(f"judge {j['model']}:")
        files, faults = read_answers(run, j["model"], batches)
        faults += check_judge(files, batches, emit)
        for name, ans in files:
            if isinstance(ans, dict) and ans.get("judge") != j["model"]:
                faults.append(f"{name}: judge is not {j['model']!r}")
        for f in faults:
            emit(f"  FAULT {f}")
        bad += len(faults)
    emit("validate: " + ("PASS" if not bad else f"{bad} faults"))
    return 1 if bad else 0

# ---------------------------------------------------------------- score


def next_finding_number(findings):
    """The number after the highest F-<n> finding id."""
    return 1 + max([int(f["id"][2:]) for f in findings if re.match(r"^F-\d+$", f["id"])] or [0])


def score(run, rec, batches, answers, dishes, ledger):
    """Pure scoring. answers: model -> dish id -> classes. ledger: the findings.json data (findings appended in
    place). Returns (summary, results) where results map dish id -> result record or None (re-judge)."""
    allergy = dc.allergy_classes()
    by_cell = {}
    for f in ledger["findings"]:
        if f["source"] == run:
            by_cell.setdefault((f["dish"], f["class"]), []).append(f)
    next_id = next_finding_number(ledger["findings"])
    summary = {"cells": [], "overBlock": [], "rejudge": [], "missing": [], "newFindings": 0}
    results = {}
    for b in batches.values():
        for did, ih in sorted(b["inputs"].items()):
            d = dishes.get(did)
            if d is None:
                summary["missing"].append(did)
                continue
            if input_hash(d) != ih:
                summary["rejudge"].append(did)
                results[did] = None
                continue
            st = dc.statuses(d, True)
            open_cells = 0
            for c in dc.CLASSES:
                said = [answers[j["model"]][did][c]["answer"] for j in rec["judges"]]
                t = dc.tier(st[c], said, c in allergy)
                if dc.over_block(st[c], said):
                    summary["overBlock"].append({"dish": did, "class": c})
                if not t:
                    continue
                summary["cells"].append({"dish": did, "class": c, "ours": st[c], "answers": said, "tier": t})
                if t == 4:
                    continue
                fs = by_cell.get((did, c), [])
                if not fs:
                    f = {"id": f"F-{next_id:04d}", "dish": did, "class": c, "source": run, "status": "open",
                         "note": f"Panel {run}, tier {t}: judges answered {', '.join(said)}; the catalogue says {st[c]}.",
                         "resolution": None, "commit": None}
                    next_id += 1
                    ledger["findings"].append(f)
                    by_cell[(did, c)] = fs = [f]
                    summary["newFindings"] += 1
                if not any(f["status"] in ("closed", "held") for f in fs):
                    open_cells += 1
            results[did] = {"dish": did, "run": run, "input": ih, "fingerprint": dc.fingerprint(d),
                            "scorer": dc.scorer_sha(), "result": "findings" if open_cells else "pass"}
    return summary, results


def cmd_score(run, rescore=False):
    """Scores with the current scoring code and records its hash on every result. When that code changed since the
    run's batches, --rescore is required: the run record keeps the scorer it froze, the results name the one used."""
    panel, rec, batches = load_run(run)
    if rec["scorer"] != dc.scorer_sha() and not rescore:
        sys.exit("panel: the scoring code changed since this run's answers were requested; pass --rescore to score "
                 "with the current code (each result records it), or start a new run")
    if cmd_validate(run, emit=lambda ln: None):
        sys.exit("panel: refused; run validate and fix the faults first")
    answers = {}
    for j in rec["judges"]:
        files, _ = read_answers(run, j["model"], batches)
        answers[j["model"]] = {a["dish"]: a["classes"] for _, ans in files for a in ans["answers"]}
    fpath = os.path.join(dc.REVIEWS, "findings.json")
    ledger = read_json(fpath)
    summary, results = score(run, rec, batches, answers, catalogue(), ledger)
    panel["results"] = [r for r in panel["results"] if not (r["run"] == run and r["dish"] in results)]
    panel["results"] += [r for _, r in sorted(results.items()) if r]
    panel["results"].sort(key=lambda r: (r["run"], r["dish"]))
    write_json(os.path.join(run_dir(run), "score.json"), dict(summary, run=run, scorer=dc.scorer_sha()))
    write_json(fpath, ledger)
    write_json(os.path.join(dc.REVIEWS, "panel.json"), panel)
    tiers = [sum(1 for x in summary["cells"] if x["tier"] == t) for t in (1, 2, 3, 4)]
    passed = sum(1 for r in results.values() if r and r["result"] == "pass")
    print(f"score: {len(results)} dishes: {passed} pass, {len(results) - passed - len(summary['rejudge'])} with findings, "
          f"{len(summary['rejudge'])} to re-judge, {len(summary['missing'])} no longer in the catalogue")
    print(f"score: cells by tier 1-4: {tiers}; new findings {summary['newFindings']}; over-block notes "
          f"{len(summary['overBlock'])}")
    return 0

# ---------------------------------------------------------------- human sample sheet


SHEET_COLUMNS = ("cell", "dish", "other names", "description", "cuisines", "class", "what the class covers",
                 "verdict", "source or note", "checked by")
VERDICTS = ("absent", "some kitchens", "typically contains", "unsure")


def sample_cells(dishes, led, drafts):
    """Absent cells of dishes a panel pass vouches for: approved, or passed at their current facts by their newest
    panel run under a judge prompt that still covers them (led: the ledger as dish_check loads it). With drafts, every dish
    without an open finding (for a trial sheet before approvals exist)."""
    open_dishes = {f["dish"] for f in led["findings"] if f["status"] == "open"}
    cells = []
    for did, d in sorted(dishes.items()):
        if drafts:
            ready = did not in open_dishes
        else:
            fp, run = dc.fingerprint(d), dc.newest_run(did, led)
            res = led["results"].get((did, run))
            ready = d["review"]["status"] == "approved" or bool(
                res and res["result"] == "pass" and res["fingerprint"] == fp and not dc.prompt_problem(d, fp, run, led))
        if ready:
            st = dc.statuses(d, True)
            cells += [(did, c) for c in dc.CLASSES if st[c] == "absent"]
    return cells


def sheet_rows(dishes, cells):
    labels = {c["id"]: c for c in dc.E["allergenClasses"]}
    for did, c in cells:
        s = judge_input(dishes[did])
        yield [f"{did}|{c}", s["name"], ", ".join(s["aliases"]), s["description"], ", ".join(s["cuisines"]),
               labels[c]["label"], labels[c]["covers"], "", "", ""]


INSTRUCTIONS = [
    "One row is one dish and one food class.",
    "Question: does the dish as a typical US restaurant makes it contain the class?",
    "Pick a verdict: absent, some kitchens (a fair share of restaurants add it), typically contains, or unsure.",
    "Use your own knowledge, cookbooks or restaurant menus. Do not use this app or its data.",
    "For any verdict but absent, name your source or reason in 'source or note'. Put your initials in 'checked by'.",
    "Return the file unchanged apart from the verdict, source or note, and checked by columns.",
]


def cmd_sheet(seed, size, drafts, out):
    dishes = catalogue()
    cells = sample_cells(dishes, dc.load_ledger(dc.REVIEWS, lambda ln: None), drafts)
    if len(cells) < size:
        sys.exit(f"sheet: {len(cells)} cells qualify, fewer than {size}; approve or panel-pass more dishes first")
    chosen = sorted(random.Random(seed).sample(cells, size))
    base = os.path.join(out, f"sample-{'drafts-' if drafts else ''}s{seed}-n{size}")
    rows = list(sheet_rows(dishes, chosen))
    write_csv(base + ".csv", rows)
    write_xlsx(base + ".xlsx", rows)
    print(f"sheet: {size} of {len(cells)} cells, seed {seed}: {base}.xlsx and .csv")
    return 0


def write_csv(path, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(SHEET_COLUMNS)
        w.writerows(rows)


def write_xlsx(path, rows):
    try:
        from openpyxl import Workbook
        from openpyxl.worksheet.datavalidation import DataValidation
    except ImportError:
        sys.exit("sheet: the xlsx needs openpyxl (pip install openpyxl); the CSV twin is written")
    wb = Workbook()
    ws = wb.active
    ws.title = "cells"
    ws.append(list(SHEET_COLUMNS))
    for r in rows:
        ws.append(r)
    col = "ABCDEFGHIJ"[SHEET_COLUMNS.index("verdict")]
    dv = DataValidation(type="list", formula1='"' + ",".join(VERDICTS) + '"', allow_blank=True)
    dv.add(f"{col}2:{col}{len(rows) + 1}")
    ws.add_data_validation(dv)
    ws.freeze_panes = "B2"
    for c, w in zip("ABCDEFGHIJ", (28, 24, 24, 40, 14, 14, 50, 18, 30, 10)):
        ws.column_dimensions[c].width = w
    info = wb.create_sheet("how to fill in")
    for line in INSTRUCTIONS:
        info.append([line])
    info.column_dimensions["A"].width = 110
    wb.save(path)


def read_sheet(path):
    if path.endswith(".csv"):
        with open(path, encoding="utf-8", newline="") as f:
            rows = list(csv.reader(f))
    else:
        try:
            from openpyxl import load_workbook
        except ImportError:
            sys.exit("sheet-check: reading .xlsx needs openpyxl (pip install openpyxl), or check the .csv copy")
        wb = load_workbook(path, read_only=True)
        try:
            rows = [["" if v is None else str(v) for v in r] for r in wb["cells"].values]
        finally:
            wb.close()
    head, body = rows[0], rows[1:]
    if tuple(head) != SHEET_COLUMNS:
        sys.exit("sheet-check: the header row changed")
    return [dict(zip(head, r)) for r in body]


def cmd_sheet_check(path):
    """Zero errors: every row checked and answered absent. Prints each other row's cell, never its note."""
    rows = read_sheet(path)
    bad = [r for r in rows if r["verdict"].strip() != "absent" or not r["checked by"].strip()]
    for r in bad:
        print(f"  {r['cell']}: {r['verdict'].strip() or 'no verdict'}{'' if r['checked by'].strip() else ', unchecked'}")
    print(f"sheet-check: {len(rows)} rows, {len(rows) - len(bad)} absent and checked, {len(bad)} to resolve")
    print("sheet-check: " + ("PASS: 0 errors" if not bad else "FAIL: each row above needs a finding in reviews/findings.json"))
    return 1 if bad else 0

# ---------------------------------------------------------------- self-test


def self_test(require_xlsx=False):
    import contextlib
    import io
    import tempfile
    failures = []
    # tiers
    table = [("absent", ["contains", "some_kitchens"], True, 1), ("absent", ["some_kitchens", "some_kitchens"], False, 1),
             ("crossContact", ["contains", "contains"], False, 1), ("absent", ["contains", "absent"], False, 2),
             ("absent", ["shared_equipment", "absent"], True, 3), ("absent", ["shared_equipment", "absent"], False, 4),
             ("crossContact", ["shared_equipment", "shared_equipment"], True, 0), ("absent", ["some_kitchens", "absent"], True, 4),
             ("mayContain", ["contains", "contains"], True, 0), ("contains", ["absent", "absent"], True, 0),
             ("absent", ["absent", "absent"], True, 0)]
    for ours, said, allergy, want in table:
        if dc.tier(ours, said, allergy) != want:
            failures.append(f"tier({ours}, {said}, allergy={allergy}) = {dc.tier(ours, said, allergy)}, want {want}")
    if not dc.over_block("contains", ["absent", "absent"]) or dc.over_block("contains", ["absent", "contains"]):
        failures.append("over_block")
    if "gluten" not in dc.allergy_classes() or "meat" in dc.allergy_classes():
        failures.append(f"allergy classes: {sorted(dc.allergy_classes())}")
    # validation: varied answers pass, a template or an echo of the input fails, shape faults are caught
    names = ["Bean bowl", "Lamb stew", "Pad thai", "Fish tacos", "Miso soup", "Caesar salad", "Pho", "Paella",
             "Falafel wrap", "Shakshuka", "Ramen", "Gumbo"]
    comps = ["rice, black beans, salsa and sour cream", "lamb shoulder, carrots, red wine and stock",
             "rice noodles, tamarind, fish sauce, peanuts, egg", "battered cod, cabbage slaw, crema, corn tortillas",
             "dashi, white miso, tofu, wakame", "romaine, croutons, parmesan, anchovy dressing",
             "beef broth, rice noodles, brisket, herbs", "saffron rice, shrimp, mussels, chorizo",
             "chickpea fritters, tahini, pita, pickles", "eggs poached in tomato and pepper sauce",
             "wheat noodles, pork bone broth, chashu, soy tare", "dark roux, okra, andouille, shrimp, file"]
    batch = {"run": "t", "batch": "batch-01", "dishes": [{"id": n.lower().replace(" ", "-"), "name": n, "aliases": [],
                                                          "cuisines": ["X"], "description": ""} for n in names]}

    def answers(recipe, reason):
        return {"run": "t", "batch": "batch-01", "judge": "m", "answers": [
            {"dish": d["id"], "recipe": recipe(i), "classes": {c: {"answer": "contains", "reason": reason(i, c)}
                                                               if c == "gluten" else {"answer": "absent"} for c in dc.CLASSES}}
            for i, d in enumerate(batch["dishes"])]}
    varied = answers(lambda i: comps[i], lambda i, c: f"{comps[i].split(',')[0]} carries it")
    templated = answers(lambda i: comps[i], lambda i, c: f"The {names[i]} contains {c}.")
    echoed = answers(lambda i: f"{names[i]} from X", lambda i, c: comps[i])
    quiet = lambda ln: None  # noqa: E731
    fs = check_judge([("batch-01", varied)], {"batch-01": batch}, quiet)
    if fs:
        failures.append(f"varied answers rejected: {fs}")
    if not any("reasons: one template" in f for f in check_judge([("batch-01", templated)], {"batch-01": batch}, quiet)):
        failures.append("templated reasons accepted")
    if not any("add nothing" in f for f in check_judge([("batch-01", echoed)], {"batch-01": batch}, quiet)):
        failures.append("recipe lines echoing the input accepted")
    broken = json.loads(json.dumps(varied))
    del broken["answers"][0]["classes"]["dairy"]
    broken["answers"][1]["classes"]["egg"] = {"answer": "contains"}
    broken["answers"][2]["classes"]["soy"] = {"answer": "maybe"}
    broken["answers"][3]["recipe"] = "two\nlines"
    fs = check_judge([("batch-01", broken)], {"batch-01": batch}, quiet)
    if len(fs) != 4:
        failures.append(f"shape faults: want 4, got {fs}")
    swapped = json.loads(json.dumps(varied))
    swapped["answers"].reverse()
    if not check_judge([("batch-01", swapped)], {"batch-01": batch}, quiet):
        failures.append("answers out of batch order accepted")
    # an answer file that does not parse reports its parse error; a missing one reports missing
    saved = globals()["run_dir"]
    with tempfile.TemporaryDirectory() as tmp:
        os.makedirs(os.path.join(tmp, "answers", "m"))
        with open(os.path.join(tmp, "answers", "m", "batch-01.json"), "w", encoding="utf-8") as f:
            f.write("{not json")
        with open(os.path.join(tmp, "answers", "m", "batch-03.json"), "w", encoding="utf-8") as f:
            json.dump(varied, f)
        globals()["run_dir"] = lambda run: tmp
        try:
            files, fs = read_answers("t", "m", {"batch-01": batch, "batch-02": batch, "batch-03": batch})
        finally:
            globals()["run_dir"] = saved
    if [n for n, _ in files] != ["batch-03"] or len(fs) != 2 or not fs[0].startswith("batch-01: cannot read: ") \
            or fs[1] != "batch-02: missing":
        failures.append(f"read_answers: files {[n for n, _ in files]}, faults {fs}")
    # scoring: GOOD (cheddar, so dairy contains; gluten absent). Judges disagree on gluten and on egg.
    d = json.loads(json.dumps(dc.GOOD))
    rec = {"id": "r1", "judges": [{"model": "a", "vendor": "v"}, {"model": "b", "vendor": "v"}]}
    batches = {"batch-01": {"run": "r1", "batch": "batch-01", "dishes": [judge_input(d)], "inputs": {d["id"]: input_hash(d)}}}
    if judge_input(dict(d, art=dc.SAMPLE_ART)) != judge_input(d):
        failures.append("judge input: a dish's art reaches the judges")
    # which dishes a new run batches: none judged, input changed, or a newer prompt's scope covers the dish
    fp = dc.fingerprint(d)

    def led(input_=None, prompts=(dc.prompt_sha(),), rejudge=({"kind": "all"},), results=True):
        return {"runs": {"r1": {"id": "r1", "prompt": prompts[0]}}, "reviews": {}, "findings": [],
                "results": {(d["id"], "r1"): {"input": input_ or input_hash(d), "fingerprint": fp, "result": "pass"}}
                if results else {},
                "prompts": [{"id": f"j{n}", "sha256": h, "rejudge": list(rejudge)} for n, h in enumerate(prompts)]}
    for want, ledger_ in ((True, led(results=False)), (False, led()), (True, led(input_="0" * 64)),
                          (True, led(prompts=("1" * 64, dc.prompt_sha()))),
                          (False, led(prompts=("1" * 64, dc.prompt_sha()), rejudge=({"kind": "dishes", "dishes": ["x"]},))),
                          (True, dict(led(), prompts=[]))):  # the run's prompt is not listed
        if needs_judges(d, ledger_) != want:
            failures.append(f"needs_judges: want {want} for {ledger_}")

    def said(**kw):
        return {c: {"answer": kw.get(c, "absent")} for c in dc.CLASSES}
    ans = {"a": {d["id"]: said(gluten="contains", egg="some_kitchens", dairy="absent")},
           "b": {d["id"]: said(gluten="absent", egg="absent", dairy="absent")}}
    ledger = {"version": 1, "reviews": [], "findings": []}
    summary, results = score("r1", rec, batches, ans, {d["id"]: d}, ledger)
    tiers = {(x["class"], x["tier"]) for x in summary["cells"]}
    if tiers != {("gluten", 2), ("egg", 4)} or len(ledger["findings"]) != 1 or results[d["id"]]["result"] != "findings":
        failures.append(f"score: tiers {tiers}, findings {ledger['findings']}, result {results}")
    if results[d["id"]]["scorer"] != dc.scorer_sha():
        failures.append("a result does not record the scorer that produced it")
    if summary["overBlock"] != [{"dish": d["id"], "class": c} for c in ("dairy", "animal_product")]:
        failures.append(f"over-block notes: {summary['overBlock']}")
    again = score("r1", rec, batches, ans, {d["id"]: d}, ledger)
    if len(ledger["findings"]) != 1 or again[0]["newFindings"]:
        failures.append("scoring twice opens a second finding")
    ledger["findings"][0].update(status="closed", resolution="kept: corn tortillas", commit="abcdef1")
    if score("r1", rec, batches, ans, {d["id"]: d}, ledger)[1][d["id"]]["result"] != "pass":
        failures.append("a closed finding does not let the dish pass")
    fixed = dict(d, mayContain=["gluten"])  # the fix the finding asks for: no longer a scored cell
    ledger["findings"][0].update(status="open", resolution=None, commit=None)
    if score("r1", rec, batches, ans, {d["id"]: fixed}, ledger)[1][d["id"]]["result"] != "pass":
        failures.append("a fixed cell still fails the panel")
    if score("r1", rec, batches, ans, {d["id"]: dict(d, blurb="Something else")}, ledger)[1][d["id"]] is not None:
        failures.append("a changed blurb does not send the dish back to the judges")
    # sample sheet: seeded, no ingredient facts, the size limit holds
    dishes = {d["id"]: d}
    cells = sample_cells(dishes, led(results=False), True)
    if not cells or sample_cells(dishes, led(results=False), False):
        failures.append("sample population: drafts must qualify only with --drafts")
    if not sample_cells(dishes, led(), False) or sample_cells(dishes, led(prompts=("1" * 64, dc.prompt_sha())), False):
        failures.append("sample population: a panel pass qualifies only while no newer judge prompt covers the dish")
    if sample_cells(dishes, dict(led(results=False), findings=[{"dish": d["id"], "status": "open"}]), True):
        failures.append("sample population includes a dish with an open finding")
    if random.Random(7).sample(cells, 5) != random.Random(7).sample(cells, 5):
        failures.append("sample is not seeded")
    rows = list(sheet_rows(dishes, cells[:3]))
    shown = judge_input(d)
    allowed = {"", shown["name"], ", ".join(shown["aliases"]), shown["description"], ", ".join(shown["cuisines"])}
    allowed |= {c[k] for c in dc.E["allergenClasses"] for k in ("label", "covers")}
    if any(v not in allowed for r in rows for v in r[1:]) or any("ingredient" in h for h in SHEET_COLUMNS):
        failures.append("the sheet shows more than the judges see")
    with tempfile.TemporaryDirectory() as tmp:
        for name, verdict in (("ok", "absent"), ("bad", "some kitchens")):
            rs = [r[:7] + [verdict, "", "AB"] for r in rows]
            write_csv(os.path.join(tmp, name + ".csv"), rs)
            try:
                write_xlsx(os.path.join(tmp, name + ".xlsx"), rs)
                paths = [os.path.join(tmp, name + ext) for ext in (".csv", ".xlsx")]
            except SystemExit:
                paths = [os.path.join(tmp, name + ".csv")]
                if require_xlsx:
                    failures.append("openpyxl missing; --require-xlsx makes the xlsx sheet test required")
                else:
                    print("self-test: openpyxl missing; the xlsx sheet was not tested")
            for p in paths:
                with contextlib.redirect_stdout(io.StringIO()):
                    rc = cmd_sheet_check(p)
                if rc != (0 if name == "ok" else 1):
                    failures.append(f"sheet-check {os.path.basename(p)}: exit {rc}")
    if dc.CHECKER_SCHEMA < 1 or len(dc.scorer_sha()) != 64:
        failures.append("scorer hash")
    for f in failures:
        print("FAIL", f)
    print("panel self-test: " + ("PASS" if not failures else f"{len(failures)} FAIL"))
    return 1 if failures else 0


def main(argv):
    def opt(name, default=None):
        return argv[argv.index(name) + 1] if name in argv and argv.index(name) + 1 < len(argv) else default
    if not argv:
        print(__doc__)
        return 2
    cmd = argv[0]
    if cmd == "--self-test":
        return self_test("--require-xlsx" in argv)
    if cmd == "batches" and opt("--run") and opt("--judges"):
        return cmd_batches(opt("--run"), opt("--judges"), int(opt("--size", "12")), opt("--note", ""))
    if cmd == "validate" and opt("--run"):
        return cmd_validate(opt("--run"))
    if cmd == "score" and opt("--run"):
        return cmd_score(opt("--run"), "--rescore" in argv)
    if cmd == "sheet" and opt("--seed"):
        return cmd_sheet(int(opt("--seed")), int(opt("--size", "300")), "--drafts" in argv, opt("--out", SAMPLES))
    if cmd == "sheet-check" and len(argv) == 2:
        return cmd_sheet_check(argv[1])
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

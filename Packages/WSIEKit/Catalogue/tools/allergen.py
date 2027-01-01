"""The allergen round (reviews/README.md, "The allergen round").

Usage (from the Catalogue folder):
    python -B tools/allergen.py packets --round <id> [--stale]       write the rendered prompt and one packet per cuisine
    python -B tools/allergen.py check --round <id> [--cuisine <id>]  check return files; prints counts, never notes
    python -B tools/allergen.py record --round <id> --cuisine <id>   record the review and its findings in findings.json
    python -B tools/allergen.py --self-test

A reviewer sees the dish record (its review and art aside) and its ingredients, so a review covers a dish only at the
fingerprint its packet gave. A later change to the dish needs a reviewer again: --stale writes packets only for dishes
no allergen review covers at their current fingerprint.
"""

import copy
import datetime
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import panel as pn  # noqa: E402
import strict_json  # noqa: E402

dc = pn.dc
PROMPT = os.path.join(dc.REVIEWS, "allergen-prompt.md")
ROUNDS = os.path.join(dc.REVIEWS, "allergen")
FINDINGS = os.path.join(dc.REVIEWS, "findings.json")
WANTS = dc.PINS  # contains, mayContain, adaptable, crossContact: what a finding may ask for
RETURN_KEYS = {"round", "cuisine", "reviewer", "dishes", "overBlock"}


def round_dir(rnd):
    return os.path.join(ROUNDS, rnd)


def review_id(rnd, cuisine):
    return f"{rnd}-{cuisine}"


def by_cuisine():
    """Dishes by cuisine file; refuses a catalogue with errors, whose statuses would not be the ones reviewed."""
    lines = []
    n, loaded = dc.run([dc.DISHES], emit=lines.append)
    if n:
        sys.exit("\n".join(lines[-20:]) + f"\nallergen: refused; the checker reports {n} errors")
    out = {}
    for path, d in loaded:
        out.setdefault(os.path.basename(path)[:-len(".json")], []).append(d)
    return {c: sorted(ds, key=lambda d: d["id"]) for c, ds in out.items()}


def covered(ledger):
    """(dish, fingerprint) pairs some allergen review covers."""
    return {(c["dish"], c["fingerprint"]) for r in ledger["reviews"] if r["kind"] == "allergen" for c in r["dishes"]}


def packet_entry(d):
    """What a reviewer sees of one dish: everything its statuses rest on."""
    names = dc.strings([d.get("name")]) + dc.strings(d.get("aliases"))
    ings, cus = dc.strings(d.get("ingredients")), dc.strings(d.get("cuisines"))
    named = sorted(set(ings) | set(dc.strings(d.get("sometimes"))) | set(dc.strings(d.get("absentChecked"))))
    return {"dish": d["id"], "fingerprint": dc.fingerprint(d),
            "record": dc.reviewed_facts(d),
            "ingredients": {i: dc.INGS[i] for i in named},
            "cuisineMayContain": dc.cuisine_defaults(d),
            "rules": [f"hidden:{r['id']}" for r in dc.RULES if dc.rule_matches(r["match"], d, names, ings, cus)]
            + [f"equipment:{q['id']}" for q in dc.equipment_rules(d, names)],
            "statuses": dc.statuses(d, True)}


def cmd_packets(rnd, stale):
    if not re.match(r"^[a-z0-9][a-z0-9-]*$", rnd):
        sys.exit("allergen: a round id is lower-case letters, digits and hyphens")
    if os.path.exists(round_dir(rnd)):
        sys.exit(f"allergen: round {rnd!r} exists; start a new round id")
    ledger = strict_json.read(FINDINGS)
    cuisines = by_cuisine()
    taken = sorted({r["id"] for r in ledger["reviews"]} & {review_id(rnd, c) for c in cuisines})
    if taken:
        sys.exit(f"allergen: review ids {taken} exist in findings.json; start a new round id")
    cov = covered(ledger)
    prompt = dc.render(PROMPT)
    os.makedirs(round_dir(rnd))
    with open(os.path.join(round_dir(rnd), "prompt.md"), "w", encoding="utf-8", newline="") as f:
        f.write(prompt)
    written = 0
    for cu, dishes in sorted(cuisines.items()):
        ds = [d for d in dishes if not stale or (d["id"], dc.fingerprint(d)) not in cov]
        if ds:
            pn.write_json(os.path.join(round_dir(rnd), "packets", cu + ".json"), {
                "round": rnd, "cuisine": cu, "prompt": pn.sha(prompt), "dishes": [packet_entry(d) for d in ds]})
            written += len(ds)
    n = len(os.listdir(os.path.join(round_dir(rnd), "packets"))) if written else 0
    print(f"allergen: round {rnd}: {written} dishes in {n} cuisine packets")
    print(f"allergen: each reviewer writes reviews/allergen/{rnd}/returns/<cuisine>.json")

# ---------------------------------------------------------------- check


def return_faults(ret, packet):
    """Shape faults in one return file against its packet, then the wording check over its lines."""
    if not isinstance(ret, dict) or set(ret) != RETURN_KEYS:
        return ["the file is {" + ", ".join(sorted(RETURN_KEYS)) + "}"]
    out = []
    if (ret["round"], ret["cuisine"]) != (packet["round"], packet["cuisine"]):
        out.append("round or cuisine does not match the packet")
    if not (isinstance(ret["reviewer"], str) and ret["reviewer"].strip()):
        out.append("reviewer names the model")
    shown = {e["dish"]: e for e in packet["dishes"]}
    items = ret["dishes"] if isinstance(ret["dishes"], list) else []
    if [a.get("dish") if isinstance(a, dict) else None for a in items] != [e["dish"] for e in packet["dishes"]]:
        out.append("dishes must list the packet's dishes, in order")
    cw, checked, notes = pn.class_words(), [], []
    for a in items:
        if not isinstance(a, dict) or set(a) != {"dish", "fingerprint", "checked", "findings"} or a["dish"] not in shown:
            out.append(f"{a.get('dish') if isinstance(a, dict) else a}: a dish is {{dish, fingerprint, checked, findings}}")
            continue
        who, e = a["dish"], shown[a["dish"]]
        dw = set(pn.tokens(" ".join([e["record"]["name"], who.replace("-", " ")] + e["record"].get("aliases", []))))
        if a["fingerprint"] != e["fingerprint"]:
            out.append(f"{who}: fingerprint differs from the packet")
        if not pn.one_line(a["checked"]):
            out.append(f"{who}: checked is one line of 1 to 300 characters")
        else:
            checked.append(pn.template(a["checked"], dw, cw))
        if not isinstance(a["findings"], list):
            out.append(f"{who}: findings is a list")
            continue
        for k, f in enumerate(a["findings"]):
            where = f"{who}.findings[{k}]"
            if not isinstance(f, dict) or set(f) != {"class", "want", "note"}:
                out.append(f"{where}: a finding is {{class, want, note}}")
                continue
            if not pn.one_line(f["note"]):
                out.append(f"{where}: note is one line of 1 to 300 characters")
            else:
                notes.append(pn.template(f["note"], dw, cw))
            if f["class"] is None:
                if f["want"] is not None:
                    out.append(f"{where}: want is null when class is null")
            elif f["class"] not in dc.CLASSES:
                out.append(f"{where}: unknown class")
            elif f["want"] not in WANTS or dc.RANK[f["want"]] <= dc.RANK[e["statuses"][f["class"]]]:
                out.append(f"{where}: want is one of {', '.join(WANTS)} and stricter than the packet's "
                           f"{e['statuses'][f['class']]}")
    if not isinstance(ret["overBlock"], list):
        out.append("overBlock is a list")
    else:
        for k, o in enumerate(ret["overBlock"]):
            where = f"overBlock[{k}]"
            if not isinstance(o, dict) or set(o) != {"dish", "class", "note"}:
                out.append(f"{where}: an over-block note is {{dish, class, note}}")
            elif o["dish"] not in shown or o["class"] not in dc.CLASSES or shown[o["dish"]]["statuses"][o["class"]] == "absent":
                out.append(f"{where}: names a dish of the packet and a class the packet does not call absent")
            elif not pn.one_line(o["note"]):
                out.append(f"{where}: note is one line of 1 to 300 characters")
    for what, lines in (("checked lines", checked), ("finding notes", notes)):
        share, _ = pn.top_share(lines)
        if share > pn.TEMPLATE_SHARE:
            out.append(f"{what}: one template covers {share:.0%} (limit {pn.TEMPLATE_SHARE:.0%}); the reviewer must "
                       "write each dish in its own words")
    return out


def load_pair(rnd, cu):
    """(packet, return or None, faults)."""
    packet = strict_json.read(os.path.join(round_dir(rnd), "packets", cu + ".json"))
    path = os.path.join(round_dir(rnd), "returns", cu + ".json")
    if not os.path.exists(path):
        return packet, None, ["missing"]
    try:
        ret = strict_json.read(path)
    except ValueError as ex:
        return packet, None, [f"cannot read: {ex}"]
    return packet, ret, return_faults(ret, packet)


def cmd_check(rnd, only=None):
    pdir = os.path.join(round_dir(rnd), "packets")
    if not os.path.isdir(pdir):
        sys.exit(f"allergen: no round {rnd!r}")
    names = [n[:-len(".json")] for n in sorted(os.listdir(pdir)) if n.endswith(".json")]
    if only is not None and only not in names:
        sys.exit(f"allergen: round {rnd!r} has no packet for {only!r}")
    bad = 0
    for cu in [only] if only else names:
        packet, ret, faults = load_pair(rnd, cu)
        found = sum(len(a["findings"]) for a in ret["dishes"]) if ret is not None and not faults else 0
        over = len(ret["overBlock"]) if ret is not None and not faults else 0
        print(f"{cu}: {len(packet['dishes'])} dishes; " + (f"{len(faults)} faults" if faults else
                                                             f"OK, {found} findings, {over} over-block notes"))
        for f in faults:
            print(f"  {cu}: {f}")
        bad += bool(faults)
    return 1 if bad else 0

# ---------------------------------------------------------------- record


def record(rnd, packet, ret, dishes, ledger, today):
    """Adds the review and its findings to ledger (findings.json data) in place. The review covers each dish whose
    current fingerprint still equals the packet's; findings are recorded for every dish. Returns the dishes that
    changed since the packet."""
    rid = review_id(rnd, packet["cuisine"])
    cover, moved = [], []
    for a in ret["dishes"]:
        d = dishes.get(a["dish"])
        if d is not None and dc.fingerprint(d) == a["fingerprint"]:
            cover.append({"dish": a["dish"], "fingerprint": a["fingerprint"]})
        else:
            moved.append(a["dish"])
    if cover:
        ledger["reviews"].append({
            "id": rid, "kind": "allergen", "date": today, "by": f"allergen reviewer ({ret['reviewer'].strip()})",
            "dishes": cover, "note": f"Allergen round {rnd}, {packet['cuisine']}: reviewer prompt "
                                     f"{packet['prompt'][:12]}; return file reviews/allergen/{rnd}/returns/"
                                     f"{packet['cuisine']}.json."})
    n = pn.next_finding_number(ledger["findings"])
    for a in ret["dishes"]:
        for f in a["findings"]:
            ledger["findings"].append({
                "id": f"F-{n:04d}", "dish": a["dish"], "class": f["class"], "source": rid, "status": "open",
                "note": dc.want_note(f["want"], f["note"]), "resolution": None, "commit": None})
            n += 1
    return moved


def cmd_record(rnd, cu):
    packet, ret, faults = load_pair(rnd, cu)
    if faults:
        sys.exit(f"allergen: refused; {cu} has {len(faults)} faults; run check")
    ledger = strict_json.read(FINDINGS)
    if any(r["id"] == review_id(rnd, cu) for r in ledger["reviews"]):
        sys.exit(f"allergen: review {review_id(rnd, cu)!r} is already recorded")
    before = len(ledger["findings"])
    moved = record(rnd, packet, ret, pn.catalogue(), ledger, datetime.date.today().isoformat())
    if len(moved) == len(ret["dishes"]):
        sys.exit("allergen: refused; every dish changed since its packet; write new packets with --stale")
    pn.write_json(FINDINGS, ledger)
    print(f"allergen: {review_id(rnd, cu)}: covers {len(ret['dishes']) - len(moved)} dishes; "
          f"{len(ledger['findings']) - before} findings opened; {len(ret['overBlock'])} over-block notes in the return")
    if moved:
        print(f"allergen: changed since the packet, not covered: {', '.join(moved)}")
    return 0

# ---------------------------------------------------------------- self-test


def self_test():
    failures = []
    d = copy.deepcopy(dc.GOOD)
    e = packet_entry(d)
    if "review" in e["record"] or e["statuses"] != dc.statuses(d, True) or set(e["ingredients"]) < set(d["ingredients"]):
        failures.append(f"packet entry: {sorted(e)}")
    if packet_entry(dict(d, art=dc.SAMPLE_ART)) != e:
        failures.append("packet entry: a dish's art reaches the reviewer")
    packet = {"round": "a1", "cuisine": "american", "prompt": "0" * 64, "dishes": [e]}
    absent = next(c for c in dc.CLASSES if e["statuses"][c] == "absent")
    marked = next(c for c in dc.CLASSES if e["statuses"][c] != "absent")

    def ret(**kw):
        r = {"round": "a1", "cuisine": "american", "reviewer": "opus", "overBlock": [],
             "dishes": [{"dish": d["id"], "fingerprint": e["fingerprint"], "checked": "Stock, frying oil and the sauce.",
                         "findings": [{"class": absent, "want": "mayContain", "note": "Some kitchens add it."},
                                      {"class": None, "want": None, "note": "The adaptable removal is not real."}]}]}
        for k, v in kw.items():
            if k in r:
                r[k] = v
            else:
                r["dishes"][0][k] = v
        return r
    if return_faults(ret(), packet):
        failures.append(f"a good return has faults: {return_faults(ret(), packet)}")
    bad = {
        "extra key": dict(ret(), extra=1),
        "other round": ret(round="a2"),
        "no reviewer": ret(reviewer=" "),
        "missing dish": ret(dishes=[]),
        "other fingerprint": ret(fingerprint="1" * 64),
        "two-line checked": ret(checked="one\ntwo"),
        "looser want": ret(findings=[{"class": marked, "want": "crossContact", "note": "n"}]
                           if e["statuses"][marked] != "crossContact" else [{"class": marked, "want": "absent", "note": "n"}]),
        "want on a null class": ret(findings=[{"class": None, "want": "contains", "note": "n"}]),
        "unknown class": ret(findings=[{"class": "red_meat", "want": "contains", "note": "n"}]),
        "over-block on absent": ret(overBlock=[{"dish": d["id"], "class": absent, "note": "n"}]),
    }
    for what, r in bad.items():
        if not return_faults(r, packet):
            failures.append(f"return fault not caught: {what}")
    if not return_faults(ret(overBlock=[{"dish": d["id"], "class": marked, "note": "n"}]), packet) == []:
        failures.append("a good over-block note has faults")
    # wording: one template over many dishes fails
    many = []
    for i in range(12):
        x = copy.deepcopy(d)
        x["id"], x["name"] = f"dish-{i}", f"Dish {i}"
        many.append(packet_entry(x))
    pk = dict(packet, dishes=many)
    same = {"round": "a1", "cuisine": "american", "reviewer": "opus", "overBlock": [],
            "dishes": [{"dish": x["dish"], "fingerprint": x["fingerprint"], "checked": "Checked every class.",
                        "findings": []} for x in many]}
    if not any("one template" in f for f in return_faults(same, pk)):
        failures.append("templated checked lines accepted")
    # record: coverage at the packet's fingerprint only; findings for every dish; ids continue
    ledger = {"version": 1, "reviews": [], "findings": [{"id": "F-0007", "dish": "x", "class": None, "source": "s",
                                                          "status": "open", "note": "n", "resolution": None, "commit": None}]}
    moved = record("a1", packet, ret(), {d["id"]: d}, ledger, "2026-12-10")
    rv = ledger["reviews"][-1] if ledger["reviews"] else {}
    if moved or rv.get("id") != "a1-american" or not dc.reviewed_at(rv, d["id"], dc.fingerprint(d)):
        failures.append(f"record: review {rv}, moved {moved}")
    new = ledger["findings"][1:]
    if [f["id"] for f in new] != ["F-0008", "F-0009"] or {f["source"] for f in new} != {"a1-american"} \
            or dc.want_of(new[0]["note"]) != "mayContain":
        failures.append(f"record findings: {new}")
    ledger = {"version": 1, "reviews": [], "findings": []}
    changed = dict(d, blurb="Something else")
    if record("a1", packet, ret(), {d["id"]: changed}, ledger, "2026-12-10") != [d["id"]] or ledger["reviews"] \
            or len(ledger["findings"]) != 2:
        failures.append("a dish changed since its packet was covered, or its findings were dropped")
    if not os.path.isfile(PROMPT) or "{classes}" not in open(PROMPT, encoding="utf-8").read():
        failures.append("reviews/allergen-prompt.md is missing or has no {classes}")
    elif "{classes}" in dc.render(PROMPT) or "`nonkosher_meat`" not in dc.render(PROMPT):
        failures.append("the rendered allergen prompt does not list the classes")
    print("allergen self-test: " + ("PASS" if not failures else "FAIL"))
    for f in failures:
        print("  " + f)
    return 1 if failures else 0


def main(argv):
    def opt(name, default=None):
        return argv[argv.index(name) + 1] if name in argv and argv.index(name) + 1 < len(argv) else default
    if argv == ["--self-test"]:
        return self_test()
    cmd = argv[0] if argv else None
    if cmd == "packets" and opt("--round"):
        return cmd_packets(opt("--round"), "--stale" in argv)
    if cmd == "check" and opt("--round"):
        return cmd_check(opt("--round"), opt("--cuisine"))
    if cmd == "record" and opt("--round") and opt("--cuisine"):
        return cmd_record(opt("--round"), opt("--cuisine"))
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

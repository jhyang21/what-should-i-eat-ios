"""The single coded verdict (PREREGISTRATION section 4 and 8.6, amendments 9 and 10).

Input: the one-shot summaries of the full tier under the three time models
(run.py summary.json, each with both noise rates) and the lives summary of
the full life tier (lives_summary.json). Output, per prototype:

- first session (section 4): "better", "depends on ..." (not a win), "not
  better" or "no verdict" (a run missing, not the full tier, a failed sanity
  card, or the prototype disqualified);
- first-session non-inferiority (amendment 10): the same reading with "above
  the margin" (run.NI_MARGIN, -2.0 points) in place of "positive": "non-
  inferior", "depends on ...", "not non-inferior" or "no verdict";
- learning (8.6): the claim under memoryless truth at `flip`, with the Guard
  2 label, which never blocks it;
- better next engine: "better" and the learning claim, and nothing else
  (reading (a) of ruling 3). Each part is also reported alone;
- learning upgrade (amendment 10, weaker, added after dev results were
  seen): "non-inferior" and the learning claim;
- outcome: the stronger of the two that holds, or "neither".

Section 4 items 1 to 3 are read from run.py's own `better` (or `noninferior`)
for the primary cell: the middle time model at `flip`. Item 4 asks, in every
cell (each time model, each noise rate, pooled and each of the six
families), for a point difference above the claim's threshold. A failed
cell makes the result "depends on" that cell. Item 5 is this verdict
computed on the test run.
"""
import json
import os

from .stats import ALPHA, WORLD_WINS

TIME_MODELS = ("fast", "middle", "slow")
NOISES = ("flip", "flip_low")
PRIMARY = ("middle", "flip")
LIFE_RUN = "memoryless/flip"
LIFE_PARTS = (("H1_pass", "H1 (late harm)"), ("H2_pass", "H2 (early loss)"), ("late_gate", "late step-time gate"),
              ("learn_pass", "late gain against the baseline"), ("guard1_pass", "Guard 1 (against repeat-last)"))
NO_TASTE = "unsteady"       # the life family with no stable taste: its early and late rows print on every board
# The two first-session readings: run.py's flag for items 1 to 3, the cell
# threshold for item 4, and the words for each answer.
SUPERIORITY = {"flag": "better", "p": "primary_p_holm", "wins": "world_wins", "above": 0.0,
               "yes": "better", "no": "not better"}


def noninferiority(margin):
    return {"flag": "noninferior", "p": "noninferior_p_holm", "wins": "worlds_above_margin", "above": margin,
            "yes": "non-inferior", "no": "not non-inferior"}


def cells(oneshot, name):
    """{(time model, noise): {"pooled": diff, family: diff}} and the reasons
    no verdict can be read (empty when every cell is there)."""
    reasons, out = [], {}
    for tm in TIME_MODELS:
        s = oneshot.get(tm)
        if s is None or s.get("tier") != "full":
            reasons.append(f"time model {tm}: no full-tier run")
            continue
        for nz in NOISES:
            run = s["runs"].get(nz)
            if run is None:
                reasons.append(f"time model {tm}, noise {nz}: not run")
                continue
            if not run["sanity"]["valid"]:
                reasons.append(f"time model {tm}, noise {nz}: a sanity card failed; the run is not read")
                continue
            arm, base = run["arms"].get(name), run["arms"].get("baseline")
            if arm is None or "disqualified" in arm or base is None or "disqualified" in base:
                reasons.append(f"time model {tm}, noise {nz}: {name} or the baseline did not run "
                               f"({(arm or {}).get('disqualified', 'missing')})")
                continue
            cell = {"pooled": arm["vs_baseline"]["diff"]}
            for fam, x in arm["by_family"].items():
                cell[fam] = x - base["by_family"][fam]
            out[(tm, nz)] = cell
    return out, reasons


def first_session(oneshot, name, rule=SUPERIORITY):
    """oneshot: {time model: summary}. Returns {"verdict", "reasons", "cells"}."""
    found, reasons = cells(oneshot, name)
    out = {"verdict": "no verdict", "reasons": reasons, "cells": found}
    if reasons:
        return out
    run = oneshot[PRIMARY[0]]["runs"][PRIMARY[1]]
    v, primary = run["verdict"].get(name), run["arms"][name]
    out["primary"] = {"diff": primary["vs_baseline"]["diff"], "lo": primary["vs_baseline"]["lo"],
                      "hi": primary["vs_baseline"]["hi"],
                      "p_holm": v and v[rule["p"]],
                      "detectable_at_test": (primary.get("persona_power") or {}).get("detectable_at_test")}
    if not (v and v.get(rule["flag"])):
        out["verdict"] = rule["no"]
        out["reasons"].append("items 1 to 3 fail in the primary cell (middle time model, flip): "
                              + ", ".join(why_not(v, primary, rule)))
        return out
    failed = [f"{tm}/{nz} {part}" for (tm, nz), cell in sorted(found.items())
              for part, x in cell.items() if not x > rule["above"]]
    if failed:
        out["verdict"] = "depends on " + "; ".join(failed)
        out["reasons"].append(f"item 4: no point difference above {rule['above']:+.2f} in " + "; ".join(failed))
        return out
    out["verdict"] = rule["yes"]
    return out


def why_not(v, arm, rule):
    """Which of items 1 to 3 fail, for the report (run.py's flag decides)."""
    if not v:
        return ["no verdict for this arm"]
    p, wins = v[rule["p"]], arm.get(rule["wins"], 0)
    out = []
    if not arm["vs_baseline"]["diff"] > rule["above"]:
        out.append(f"no difference above {rule['above']:+.2f}")
    if not p < ALPHA:
        out.append(f"Holm p {p:.4f}" + (" (a gain below the detectable gain is not detected)" if rule is SUPERIORITY else ""))
    if wins < WORLD_WINS:
        out.append(f"worlds above {rule['above']:+.2f}: {wins}/{len(arm.get('world_diffs', []))}")
    out += [f"guardrail {g}" for g, x in v["guardrails"].items() if not x.get("pass_")]
    out += [f"gate {g}" for g, ok in v["gates"].items() if not ok]
    return out or ["sanity cards not shown (amendment 8)"]


def learning(lives, name):
    """lives: lives_summary.json. Returns {"claim": True/False/None, "reasons", "label", "no_taste"}."""
    if lives is None or lives.get("tier") != "full":
        return {"claim": None, "reasons": ["no full-tier life run"], "label": None}
    run = lives["runs"].get(LIFE_RUN)
    if run is None:
        return {"claim": None, "reasons": [f"no {LIFE_RUN} run"], "label": None}
    if name in run.get("disqualified", {}):
        return {"claim": False, "reasons": [f"disqualified: {run['disqualified'][name]}"], "label": None}
    c = run["prototypes"].get(name)
    if c is None or c.get("learns_better") is None:
        return {"claim": None, "reasons": ["no claim computed for this arm"], "label": None}
    g2 = c.get("guard2") or {}
    return {"claim": bool(c["learns_better"]), "reasons": [label for key, label in LIFE_PARTS if not c.get(key)],
            "label": g2.get("label"), "boredom_personas": g2.get("boredom_personas"),
            "no_taste": no_taste(run, name)}


def no_taste(run, name):
    """The point difference against the baseline in the no-taste life family,
    per session bucket (guided), or None when either arm lacks it."""
    a, b = (run["arms"].get(k) or {} for k in (name, "baseline"))
    try:
        return [x[NO_TASTE] - y[NO_TASTE] for x, y in zip(a["guided"], b["guided"])]
    except (KeyError, TypeError):
        return None


def verdict(oneshot, lives, names, margin):
    """Every prototype's verdict. Better next engine = first session "better"
    and the learning claim (reading (a)); learning upgrade = first session
    "non-inferior" within `margin` and the learning claim (amendment 10)."""
    out = {}
    for n in names:
        fs, lv = first_session(oneshot, n), learning(lives, n)
        ni = first_session(oneshot, n, noninferiority(margin))
        best = fs["verdict"] == "better" and lv["claim"] is True
        upgrade = ni["verdict"] == "non-inferior" and lv["claim"] is True
        out[n] = {"first_session": fs, "first_session_noninferior": ni, "learning": lv,
                  "better_next_engine": best, "learning_upgrade": upgrade,
                  "outcome": "better next engine" if best else "learning upgrade" if upgrade else "neither"}
    return out


def load(folder):
    """The runs run_final.py writes: <folder>/<time model>/summary.json and <folder>/lives/lives_summary.json."""
    def read(*p):
        path = os.path.join(folder, *p)
        if not os.path.exists(path):
            return None
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    oneshot = {tm: s for tm in TIME_MODELS if (s := read(tm, "summary.json")) is not None}
    return oneshot, read("lives", "lives_summary.json")


def board(v, margin):
    out = ["# Verdict (PREREGISTRATION section 4 and 8.6, amendments 9 and 10)", "",
           "Better next engine = first-session verdict \"better\" and the learning claim. Learning upgrade "
           f"(amendment 10; weaker, added after dev results were seen) = first-session non-inferiority within "
           f"{-margin * 100:.1f} points and the learning claim. Each part is also reported alone. Boredom-only "
           "truth carries no claim and no veto (Guard 2 is a label).", ""]
    for n, r in v.items():
        fs, ni, lv = r["first_session"], r["first_session_noninferior"], r["learning"]
        claim = {True: "yes", False: "no", None: "no claim"}[lv["claim"]]
        nt = lv.get("no_taste")
        out += [f"## {n}: {r['outcome']}", "",
                f"- First session: **{fs['verdict']}**" + (f" ({'; '.join(fs['reasons'])})" if fs["reasons"] else ""),
                f"- First session, non-inferior within {-margin * 100:.1f} points: **{ni['verdict']}**"
                + (f" ({'; '.join(ni['reasons'])})" if ni["reasons"] else ""),
                f"- Learns better than the baseline: **{claim}**"
                + (f" (fails: {', '.join(lv['reasons'])})" if lv["reasons"] else "")
                + (f"; label: {lv['label']} ({lv.get('boredom_personas')} personas with a boredom curve)"
                   if lv.get("label") else ""),
                f"- No-taste lives ({NO_TASTE}), point difference by session bucket: "
                + (", ".join(f"{x * 100:+.1f}" for x in nt) if nt else "n/a"),
                f"- Better next engine: **{'yes' if r['better_next_engine'] else 'no'}**; "
                f"learning upgrade: **{'yes' if r['learning_upgrade'] else 'no'}**", ""]
    return "\n".join(out)


def write(folder, names, margin):
    oneshot, lives = load(folder)
    v = verdict(oneshot, lives, names, margin)
    os.makedirs(folder, exist_ok=True)

    def flat(fs):
        return {**fs, "cells": {f"{tm}/{nz}": c for (tm, nz), c in fs["cells"].items()}}
    with open(os.path.join(folder, "verdict.json"), "w", encoding="utf-8") as f:
        json.dump({n: {**r, "first_session": flat(r["first_session"]),
                       "first_session_noninferior": flat(r["first_session_noninferior"])} for n, r in v.items()},
                  f, indent=1, sort_keys=True)
    with open(os.path.join(folder, "verdict.md"), "w", encoding="utf-8") as f:
        f.write(board(v, margin))
    return v

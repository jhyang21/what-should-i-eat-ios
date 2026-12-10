"""How far can the shipped taste formula move the prior at all?

No simulator: a scripted log of the clearest possible taste. In every
session the person sees four dishes (one Thai, three others) and accepts the
Thai one; every third session they also eat it. We then measure the share of
the prior's mass that lands on Thai dishes at the next lunch, for the shipped
formula, for each of its parts switched, and for the personal engine.

    python -I -B exp_scale.py
"""

from __future__ import annotations

import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from wsie_personal import catalogue
from wsie_personal import events as ev
from wsie_personal import provenance
from wsie_personal.baseline import BaselineEngine
from wsie_personal.personal import PersonalEngine

DAY = 1440
TARGET = "thai"


def scripted_log(cat, sessions):
    thai = [i for i in range(cat.n) if TARGET in cat.cuisines_of[i]]
    other = [i for i in range(cat.n) if TARGET not in cat.cuisines_of[i]]
    hist = []
    for s in range(sessions):
        t = 3 * DAY + s * DAY + (12 * 60 + 30 if s % 2 == 0 else 19 * 60)
        d = thai[(s * 5) % len(thai)]
        shown = [d] + [other[(s * 31 + k * 97) % len(other)] for k in range(3)]
        for x in shown:
            hist.append(ev.Event(x, ev.IMPRESSION, t, None, "instant", s + 1))
        hist.append(ev.Event(d, ev.ACCEPTED, t + 1, None, "instant", s + 1))
        if s % 3 == 0:
            hist.append(ev.Event(d, ev.EATEN, t + 90, None, "instant", s + 1))
    return hist, set(thai)


def mass(logits, members):
    m = max(logits)
    w = [math.exp(x - m) for x in logits]
    return sum(w[i] for i in members) / sum(w)


def spread(xs, members):
    a = [xs[i] for i in members]
    b = [xs[i] for i in range(len(xs)) if i not in members]
    return sum(a) / len(a) - sum(b) / len(b)


def main():
    cat = catalogue.load()
    variants = [
        ("shipped", {}),
        ("no repeat penalty", {"rep_off": True}),
        ("impressions out of the denominator", {"impressions_in_den": False}),
        ("sum over features, not mean", {"feature_sum": True}),
        ("both, no repeat penalty", {"impressions_in_den": False, "feature_sum": True, "rep_off": True}),
    ]
    lines = ["# exp_scale  " + str(provenance.stamp()),
             "Scripted person: accepts the one Thai dish of four shown, every session.",
             "Thai mass = prior share on the %d Thai dishes at the next lunch (cold share in the first row)."
             % len(scripted_log(cat, 1)[1]),
             "gap = mean personal term on Thai dishes minus mean on the rest (nats).", ""]
    cold_now = 3 * DAY + 12 * 60 + 30
    base0, _ = BaselineEngine(cat).prior(cold_now, [])
    thai = scripted_log(cat, 1)[1]
    lines.append("cold prior: Thai mass %.1f%%" % (100 * mass(base0, thai)))
    lines.append("%-40s %s" % ("sessions", "".join("%22d" % n for n in (5, 10, 50))))
    rows = {}
    for n in (5, 10, 50):
        hist, thai = scripted_log(cat, n)
        now = (3 + n) * DAY + 12 * 60 + 30
        cold, _ = BaselineEngine(cat).with_config(rep_off=True).prior(now, [])
        for name, kw in variants:
            e = BaselineEngine(cat).with_config(**kw)
            lp, _ = e.prior(now, hist)
            off, _ = e.with_config(taste_off=True).prior(now, hist)
            gap = spread([lp[i] - off[i] for i in range(cat.n)], thai)
            rows.setdefault(name, []).append("%6.1f%% gap %+5.2f" % (100 * mass(lp, thai), gap))
        pe = PersonalEngine(cat)
        lp, _ = pe.prior(now, hist)
        gap = spread([lp[i] - cold[i] for i in range(cat.n)], thai)
        rows.setdefault("personal engine", []).append("%6.1f%% gap %+5.2f" % (100 * mass(lp, thai), gap))
    for name, cells in rows.items():
        lines.append("%-40s %s" % (name, "".join("%22s" % c for c in cells)))
    # Why the gap is small: every take is a positive reward, so features
    # shared by most dishes rise too, and the sum variant pins every dish to
    # the clip.
    hist, thai = scripted_log(cat, 50)
    now = 53 * DAY + 12 * 60 + 30
    lines.append("")
    for name, kw in (("shipped, no repeat penalty", {"rep_off": True}),
                     ("sum, no impressions, no repeat penalty",
                      {"feature_sum": True, "impressions_in_den": False, "rep_off": True})):
        e = BaselineEngine(cat).with_config(**kw)
        lp, _ = e.prior(now, hist)
        off, _ = e.with_config(taste_off=True).prior(now, hist)
        d = sorted(lp[i] - off[i] for i in range(cat.n))
        at_clip = sum(1 for x in d if x >= e.cfg.clip - 1e-9) / cat.n
        lines.append("after 50 sessions, %s: personal(d) min %.2f, median %.2f, max %.2f; %.0f%% of dishes at the clip"
                     % (name, d[0], d[len(d) // 2], d[-1], 100 * at_clip))
    text = "\n".join(lines)
    print(text)
    with open(os.path.join("results", "exp_scale.txt"), "w", encoding="utf-8") as f:
        f.write(text + "\n")


if __name__ == "__main__":
    main()

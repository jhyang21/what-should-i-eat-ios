"""One command for the bench.

    python -I -B run.py --truth <truth dir> [--tier fast|full] [--engine NAME=path/to/engine.py ...]
                        [--noise flip,flip_low] [--time-model middle] [--jobs N] [--out DIR] [--no-scaling]
    python -I -B run.py --lives --truth <truth dir> [--tier fast|full] [--engine ...]   (learning, section 8)

Runs the baseline, every floor, broken arm and ceiling, and each prototype
(in its own process, engine view only) on the same users with paired seeds.
Writes summary.json and leaderboard.md to --out. PREREGISTRATION.md section 6
says what each tier can conclude. Only the full tier fills the `better`
column, and only for section 4 items 1 to 3 in the time model it ran under;
the verdict itself (all three time models, both noise rates, and the
learning claim) is bench/verdict.py, run by heldout/run_final.py.
"""
import argparse
import gzip
import hashlib
import atexit
import json
import os
import pickle
import sys
import tempfile
import time
import tracemalloc
from concurrent.futures import ProcessPoolExecutor

import numpy as np

ROOT = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, ROOT)

from bench import agents, life_stats, lives, stats  # noqa: E402
from bench.catalogue import DEFAULT_DIR, load_catalogue  # noqa: E402
from bench.diet import AllowedCache  # noqa: E402
from bench.engine_host import RemoteEngine, static_scan  # noqa: E402
from bench.interface import Answer, Ask, Context  # noqa: E402
from bench.population import Population  # noqa: E402
from bench.protocol import (DAY, EPOCH, SEASONS_NORTH, Clock, Disqualified, engine_seed,  # noqa: E402
                            run_session)
from bench.safety_oracle import SafetyOracle  # noqa: E402
from bench.scaling import SIZES, synthetic_dishes, write_dishes  # noqa: E402
from bench.stats import ALPHA, STEP_RATIO_GATE, VERDICT_WORLDS, WORLD_WINS  # noqa: E402
from bench.truth import load_truth  # noqa: E402
from bench.users import ACCEPT_GRADE, FAMILIES, draw_world, keyed  # noqa: E402
from engines.baseline import make_engine as make_baseline  # noqa: E402

# Tiers (PREREGISTRATION section 6). Every family, long_lived included, counts
# one first session per user here; learning is the --lives run (section 8).
TIERS = {"fast": {"users": 300, "worlds": 3}, "full": {"users": 10000, "worlds": 20}}
# One seed drives every random draw of a run: world settings, the world id that keys
# each user draw, persona order and engine seeds. The held-out run passes its own
# (heldout/run_final.py), so it shares no draw with the dev run.
WORLD_SEED = "engine-next-dev"
DETERMINISM_USERS = 20              # users per family replayed per arm, world 0, for the determinism gate
FAIR_MIN_USERS = 30                 # G5: cuisines with at least this many target users (section 3)
SCALE_SESSIONS = 200                # sessions per arm per synthetic size (step time only)
SCALE_MAX_QUESTIONS = 40            # stops a runaway engine in the scaling driver; no engine nears it
STATE_GATE_BYTES = 64 * 1024        # section 3: per-user state within 64 KiB
GUARDRAILS = {                      # section 3: metric, margin, higher is better
    "G1_time": ("q_seconds", 3.0, False),
    "G2_serious_miss": ("serious_miss", 0.01, False),
    "G3_instant": ("instant_success", -0.02, True),
    "G4_refinement": ("rescued", -0.03, True),          # ratio over failed first slates
}
G5_MARGIN = -0.05
# Amendment 10, the "learning upgrade" claim only: first-session success may be
# at most this far below the baseline. It is G3's margin, fixed on the same
# measure before any prototype ran; one margin for every arm. "Better" (section
# 4) does not read it.
NI_MARGIN = GUARDRAILS["G3_instant"][1]

FLOAT_COLS = ("success", "primary_accepted", "prim3", "questions", "q_seconds", "seconds_total", "abandoned",
              "skipped", "distinct_shown", "shown_in_questions", "serious_miss", "regret", "cuisines_on_slate",
              "failed_slate", "rescued", "state_bytes", "instant_success", "level")
DESCRIBE = ("success", "primary_accepted", "prim3", "questions", "q_seconds", "seconds_total", "abandoned",
            "skipped", "distinct_shown", "shown_in_questions", "serious_miss", "regret", "cuisines_on_slate",
            "instant_success")


# ---------------------------------------------------------------- arms

IN_PROCESS = {"baseline": make_baseline, **agents.FLOORS, **agents.LIFE_FLOORS, **agents.BROKEN,
              "ceiling:clairvoyant": agents.ClairvoyantEngine}


def make_arm(name, cat, pop, truth, prototypes, blocked):
    if name in IN_PROCESS:
        return IN_PROCESS[name](cat)
    if name == "ceiling:oracle_bayes":
        pool = {f: [p["id"] for p in pop.personas(f)] for f in FAMILIES if f != "attribute_target"}
        return agents.OracleBayesEngine(cat, truth, pool)
    return RemoteEngine(prototypes[name], cat.directory or DEFAULT_DIR, blocked)


def build_info(cat, prototypes, blocked):
    """Build time and peak build memory per arm that has an engine of its own;
    static scan per prototype. A failed scan disqualifies before any session."""
    tracemalloc.start()
    t = time.perf_counter()
    make_baseline(cat)
    info = {"baseline": {"build_s": time.perf_counter() - t, "build_bytes": tracemalloc.get_traced_memory()[1]}}
    tracemalloc.stop()
    for name, path in prototypes.items():
        scan = static_scan(path)
        info[name] = {"scan": scan}
        if scan["fail"]:
            info[name]["disqualified"] = "static scan: " + "; ".join(scan["fail"])
            continue
        eng = RemoteEngine(path, cat.directory or DEFAULT_DIR, blocked)
        info[name].update(build_s=eng.last_seconds, build_bytes=eng.build_bytes)
        eng.close()
    return info


# ---------------------------------------------------------------- sessions

def main_cuisine(dish):
    """A dish's first listed cuisine. The catalogue lists cuisines (a list);
    418 of 419 dishes have one; the one with two (american, mexican) counts
    under the first."""
    return (dish.get("cuisines") or [""])[0]


def target_cuisine(cat, user, allowed):
    """G5 groups users by the main cuisine of their best allowed dish (ties keyed)."""
    if not allowed:
        return ""
    best = max(sorted(allowed), key=lambda d: (user.grades.get(d, 0), keyed(user.uid, "target", d)))
    return main_cuisine(cat.by_id[best])


def record(r, cat, user, allowed):
    shown = r.get("shown") or []
    grades = r.get("shown_grades") or []
    slate = bool(shown)
    nan = float("nan")
    return {
        "success": float(r["success"]),
        "primary_accepted": float(r["success"] and slate and r.get("accepted") == shown[0]),
        "prim3": float(r.get("primary_grade") == 3),
        "q_seconds": r["q_seconds"], "seconds_total": r["seconds_total"],
        "questions": float(len(r["questions"])), "abandoned": float(r["abandoned"]), "skipped": float(r["skipped"]),
        "distinct_shown": float(r["distinct_shown"]), "shown_in_questions": float(r["shown_in_questions"]),
        "serious_miss": float(slate and max(grades) == 0 and r["best_grade"] >= ACCEPT_GRADE),
        "regret": float(r["best_grade"] - max(grades)) if slate else nan,
        "cuisines_on_slate": float(len({main_cuisine(cat.by_id[d]) for d in shown})) if slate else nan,
        "failed_slate": float(slate and not r["success"]), "rescued": float(r["refined_success"]),
        "state_bytes": float(len(r["user_state"] or b"")),
        "level": user.noise.get("misclick", nan),
        "cuisine": target_cuisine(cat, user, allowed), "steps": r["step_seconds"],
    }


def trace(r):
    return (tuple(r["questions"]), tuple(r.get("shown") or ()), r.get("refinement"))


class Bench:
    def __init__(self, cat, truth, noise, time_model, seed):
        self.cat, self.tm, self.seed = cat, time_model, seed
        self.pop = Population(cat, truth, seed, stated_noise=noise)
        self.allowed = AllowedCache(cat)
        self.oracle = SafetyOracle(cat.directory or DEFAULT_DIR)
        self.names = {d["id"]: d["name"] for d in cat.dishes}
        self.ids = set(self.names)

    def session(self, eng, user, allowed, key, mode="guided"):
        return run_session(eng, user, allowed, seed=engine_seed(self.seed, key), mode=mode, time_model=self.tm,
                           oracle=self.oracle, dish_names=self.names, catalogue_ids=self.ids)

    def one_shot(self, eng, fam, w, k):
        """A first-session user: a guided session, then the same user fresh in instant mode (G3)."""
        u = self.pop.user(fam, w, k)
        al = self.allowed(u.presets)
        key = f"{w['id']}:{fam}:{k}"
        # Before a changed mind swaps the persona. A user with no persona (an
        # attribute_target profile, keyed by family and k alone) is the same
        # profile in every world, so its unit spans the worlds (ruling 8).
        cluster = stats.unit_cluster(u.persona and u.persona["id"], f"{fam}:{k}")
        r = self.session(eng, u, al, key)
        rec = record(r, self.cat, u, al)
        rec["cluster"] = cluster
        rec["instant_success"] = float(self.session(eng, self.pop.user(fam, w, k), al, key + ":instant",
                                                    mode="instant")["success"])
        return rec, trace(r)


def _inside(path, folder):
    path, folder = os.path.normcase(path), os.path.normcase(folder)
    return path == folder or path.startswith(folder.rstrip(os.sep) + os.sep)


def blocked_paths(truth_dir):
    """Folders an engine may not open at run time. A truth folder outside the
    repo is the private one's test set, so its whole private folder (labels,
    keymaps, the held-out seed) is blocked too, unless that parent holds the
    repo (blocking it would block the engines' own code)."""
    truth = os.path.abspath(truth_dir)
    out = [os.path.join(ROOT, "heldout"), os.path.join(ROOT, "truth"), truth]
    parent = os.path.dirname(truth)
    if not _inside(truth, ROOT) and not _inside(ROOT, parent):
        out.append(parent)
    return out


# ---------------------------------------------------------------- workers

_W = {}


def _init(cfg):
    _W["cfg"] = cfg
    _W["cat"] = load_catalogue()
    _W["truth"] = load_truth(cfg["truth"])
    _W["bench"], _W["arms"], _W["lives"] = {}, {}, {}
    atexit.register(lambda: [e.close() for e in _W["arms"].values() if isinstance(e, RemoteEngine)])


def _bench(noise):
    if noise not in _W["bench"]:
        _W["bench"][noise] = Bench(_W["cat"], _W["truth"], noise, _W["cfg"]["time_model"], _W["cfg"]["world_seed"])
    return _W["bench"][noise]


def run_cell(task):
    """One arm in one world under one answer-noise rate. Returns columns."""
    noise, name, wi = task
    cfg = _W["cfg"]
    bench = _bench(noise)
    if name not in _W["arms"]:
        _W["arms"][name] = make_arm(name, _W["cat"], bench.pop, _W["truth"], cfg["prototypes"], cfg["blocked"])
    eng = _W["arms"][name]
    w = draw_world(cfg["world_seed"], wi)
    recs, keys, traces = [], [], {}
    try:
        for fam in FAMILIES:
            for k in range(cfg["users"]):
                try:
                    rec, tr = bench.one_shot(eng, fam, w, k)
                except agents.NotApplicable:
                    break
                recs.append(rec)
                keys.append((wi, fam, k))
                if wi == 0 and k < DETERMINISM_USERS:
                    traces[(fam, k)] = tr
        # Determinism and order gate: replay the traced users last to first, after
        # every other user ran. A trace that moves means the engine draws on
        # something besides the user (a hidden seed, the clock, or state an
        # earlier user left behind).
        for (fam, k), tr in reversed(traces.items()):
            if bench.one_shot(eng, fam, w, k)[1] != tr:
                raise Disqualified(f"determinism: {fam} user {k} gave a different trace on replay in reverse order")
    except Disqualified as e:
        return {"dq": str(e)}
    cols = {c: np.array([r.get(c, np.nan) for r in recs], dtype=float) for c in FLOAT_COLS}
    cols["cuisine"] = np.array([r["cuisine"] for r in recs], dtype=object)
    cols["cluster"] = np.array([r["cluster"] for r in recs], dtype=object)
    cols["world"] = np.array([k[0] for k in keys])
    cols["family"] = np.array([k[1] for k in keys], dtype=object)
    cols["key"] = np.array([f"{k[0]}|{k[1]}|{k[2]}" for k in keys], dtype=object)
    cols["steps"] = np.array([s for r in recs for s in r["steps"]], dtype=np.float32)
    return cols


def merge(parts):
    if any("dq" in p for p in parts):
        return {"dq": next(p["dq"] for p in parts if "dq" in p)}
    return {c: np.concatenate([p[c] for p in parts]) for c in parts[0]}


# ---------------------------------------------------------------- statistics

def fam_mean(cols, metric):
    """Family-equal mean (section 2), skipping missing values and empty families."""
    ms = []
    for f in sorted(set(cols["family"].tolist())):
        v = cols[metric][cols["family"] == f]
        if np.isfinite(v).any():
            ms.append(np.nanmean(v))
    return float(np.mean(ms)) if ms else float("nan")


def diff(a, b, metric, den=None):
    ia, ib = stats.pair(a, b)
    return stats.cluster_ratio_bootstrap(
        a[metric][ia], b[metric][ib], a["family"][ia], a["cluster"][ia],
        None if den is None else a[den][ia], None if den is None else b[den][ib])


def worst_cuisine(cols):
    """The cuisine with the lowest success among those with at least FAIR_MIN_USERS target users."""
    c, s = cols["cuisine"], cols["success"]
    cs = {}
    for name in sorted(set(c.tolist()) - {""}):
        m = c == name
        if m.sum() >= FAIR_MIN_USERS:
            cs[name] = float(s[m].mean())
    return min(cs.items(), key=lambda kv: (kv[1], kv[0])) if cs else ("", float("nan"))


def g5(a, b, seed=0, reps=stats.BOOTSTRAP_REPS):
    """Lowest per-cuisine success, prototype minus baseline, paired by user;
    persona clusters resampled as in stats.cluster_ratio_bootstrap."""
    ia, ib = stats.pair(a, b)
    keep = a["cuisine"][ia] != ""
    if not keep.any():                                     # no user has a target cuisine: G5 cannot pass
        return float("nan"), np.full(reps, np.nan)
    names, ku = np.unique(a["cuisine"][ia][keep].astype(str), return_inverse=True)
    si, ci, S, C = stats.cluster_index(a["family"][ia][keep], a["cluster"][ia][keep])
    m = np.zeros((3, C, len(names)))                       # users, prototype hits, baseline hits
    for k, v in enumerate((np.ones(len(ku)), a["success"][ia][keep], b["success"][ib][keep])):
        np.add.at(m[k], (ci, ku), v)

    def worst(t):                                          # t: (3, rows, cuisines) totals
        ok = t[0] >= FAIR_MIN_USERS
        with np.errstate(invalid="ignore", divide="ignore"):
            ra, rb = np.where(ok, t[1] / t[0], np.inf), np.where(ok, t[2] / t[0], np.inf)
            return ra.min(1) - rb.min(1)                   # inf - inf = nan where no cuisine qualifies
    draws = np.empty(reps)
    for lo, w in stats.cluster_weights(si, ci, S, C, reps, seed):
        draws[lo:lo + len(w)] = worst(np.einsum("rc,kcu->kru", w, m))
    return float(worst(m.sum(1)[:, None, :])[0]), draws


def describe(cols, base, prior_only, info):
    a = {m: fam_mean(cols, m) for m in DESCRIBE}
    a["users"] = int(len(cols["success"]))
    pt, draws = stats.cluster_ratio_bootstrap(cols["success"], np.zeros(len(cols["success"])), cols["family"],
                                              cols["cluster"])
    a["success_ci"] = (pt, float(np.nanquantile(draws, 0.025)), float(np.nanquantile(draws, 0.975)))
    fails = np.nansum(cols["failed_slate"])
    a["rescue"] = float(np.nansum(cols["rescued"]) / fails) if fails else float("nan")
    a["worst_cuisine"] = worst_cuisine(cols)
    a["p95_step_ms"] = stats.p95_ms(cols["steps"])
    a["step_ratio"] = a["p95_step_ms"] / stats.p95_ms(base["steps"]) if base is not None else float("nan")
    a["max_state_bytes"] = int(np.nanmax(cols["state_bytes"]))
    a["by_family"] = {f: float(cols["success"][cols["family"] == f].mean())
                      for f in sorted(set(cols["family"].tolist()))}
    lv = cols["level"]
    a["noise_curve"] = {}                           # success by world misclick rate, thirds of the range
    if np.isfinite(lv).any():
        cuts = np.nanquantile(lv, [1 / 3, 2 / 3])
        band = np.digitize(lv, cuts)
        a["noise_curve"] = {b: float(cols["success"][(band == i) & np.isfinite(lv)].mean())
                            for i, b in enumerate(("low", "mid", "high")) if ((band == i) & np.isfinite(lv)).any()}
    a.update(info)
    if base is not None and base is not cols:
        d, draws = diff(cols, base, "success")
        a["vs_baseline"] = {"diff": d, "lo": float(np.nanquantile(draws, 0.025)),
                            "hi": float(np.nanquantile(draws, 0.975)), "p_one_sided": stats.one_sided_p(draws, 0.0),
                            "p_noninferior": stats.one_sided_p(draws, NI_MARGIN)}
        ia, ib = stats.pair(cols, base)
        a["persona_power"] = stats.power_report(draws, cols["success"][ia] - base["success"][ib], cols["cluster"][ia],
                                                stats.TEST_PERSONAS,
                                                diff(stats.persona_only(cols), stats.persona_only(base), "success")[1])
        wins = []
        for w in sorted(set(cols["world"].tolist())):
            sa = {c: v[cols["world"] == w] for c, v in cols.items() if c != "steps"}
            sb = {c: v[base["world"] == w] for c, v in base.items() if c != "steps"}
            ia, ib = stats.pair(sa, sb)
            wins.append(fam_mean({"family": sa["family"][ia], "x": sa["success"][ia] - sb["success"][ib]}, "x"))
        a["world_diffs"] = wins
        a["world_wins"] = int(sum(x > 0 for x in wins))
        a["worlds_above_margin"] = int(sum(x > NI_MARGIN for x in wins))
        a["between_world_sd"] = float(np.std(wins, ddof=1)) if len(wins) > 1 else float("nan")
    if prior_only is not None and prior_only is not cols:
        a["vs_prior_only"] = diff(cols, prior_only, "success")[0]
    return a


def verdicts(results, arms, prototypes, scaling_rows, tier, san):
    base = results.get("baseline")
    names = [n for n in prototypes if "dq" not in results.get(n, {"dq": 1}) and base is not None]
    if not names:
        return {}
    v = {n: {"guardrails": {}} for n in names}
    for gid, (metric, margin, up) in GUARDRAILS.items():
        ps = []
        for n in names:
            d, draws = diff(results[n], base, metric, den="failed_slate" if metric == "rescued" else None)
            v[n]["guardrails"][gid] = {"diff": d, "margin": margin, "p": stats.one_sided_p(draws, margin, up)}
            ps.append(v[n]["guardrails"][gid]["p"])
        for n, adj in zip(names, stats.holm([p if np.isfinite(p) else 1.0 for p in ps])):
            v[n]["guardrails"][gid].update(p_holm=adj, pass_=adj < ALPHA)
    ps = []
    for n in names:
        d, draws = g5(results[n], base)
        v[n]["guardrails"]["G5_fairness"] = {"diff": d, "margin": G5_MARGIN, "p": stats.one_sided_p(draws, G5_MARGIN)}
        ps.append(v[n]["guardrails"]["G5_fairness"]["p"])
    for n, adj in zip(names, stats.holm([p if np.isfinite(p) else 1.0 for p in ps])):
        v[n]["guardrails"]["G5_fairness"].update(p_holm=adj, pass_=adj < ALPHA)
    for n, adj in zip(names, stats.holm([arms[n]["vs_baseline"]["p_one_sided"] for n in names])):
        a, g = arms[n], v[n]
        g["primary_p_holm"] = adj
        g["gates"] = {"step_ratio_419": a["step_ratio"] <= STEP_RATIO_GATE,
                      "state_64KiB": a["max_state_bytes"] <= STATE_GATE_BYTES}
        if scaling_rows and n in scaling_rows.get(max(SIZES), {}):
            g["gates"][f"step_ratio_{max(SIZES)}"] = scaling_rows[max(SIZES)][n]["ratio"] <= STEP_RATIO_GATE
        g["better"] = None
        if tier == "full":
            g["better"] = bool(san["valid"] and san["shown"]
                               and a["vs_baseline"]["diff"] > 0 and adj < ALPHA and len(a["world_diffs"]) == VERDICT_WORLDS
                               and a["world_wins"] >= WORLD_WINS and all(x["pass_"] for x in g["guardrails"].values())
                               and all(g["gates"].values()))
    # Amendment 10: the non-inferiority tests are their own Holm family over the
    # same prototypes, so the superiority family above is unchanged.
    for n, adj in zip(names, stats.holm([arms[n]["vs_baseline"]["p_noninferior"] for n in names])):
        a, g = arms[n], v[n]
        g["noninferior_p_holm"] = adj
        g["noninferior"] = None
        if tier == "full":
            g["noninferior"] = bool(san["valid"] and san["shown"] and adj < ALPHA
                                    and len(a["world_diffs"]) == VERDICT_WORLDS
                                    and a["worlds_above_margin"] >= WORLD_WINS
                                    and all(x["pass_"] for x in g["guardrails"].values()) and all(g["gates"].values()))
    return v


def sanity(results):
    """Section 5, on the paired difference and its persona-cluster CI, never a
    point estimate alone. A strict card ("lower < upper") is
    - "pass" when the CI of upper minus lower lies above 0,
    - "not detected" when the difference is positive but the CI holds 0,
    - "FAIL" when the difference is 0 or below (or an arm is missing).
    The "<=" card fails only when the CI lies wholly below 0.
    `valid` is false on any FAIL: the bench is wrong, read no prototype result.
    `shown` is false on any "not detected": the bench cannot show that part of
    the baseline helps, so no prototype is called better on this run (amendment 8)."""
    specs = [("floor:random", "floor:popularity", True), ("floor:popularity", "baseline", False),
             ("baseline", "ceiling:clairvoyant", True)] + [(n, "baseline", True) for n in agents.BROKEN]
    cards = {}
    for lo_arm, hi_arm, strict in specs:
        label = f"{lo_arm} {'<' if strict else '<='} {hi_arm}"
        if any("dq" in results.get(a, {"dq": 1}) for a in (lo_arm, hi_arm)):
            cards[label] = {"status": "FAIL", "why": "arm missing or disqualified"}
            continue
        d, draws = diff(results[hi_arm], results[lo_arm], "success")
        lo, hi = float(np.nanquantile(draws, 0.025)), float(np.nanquantile(draws, 0.975))
        if strict:
            status = "FAIL" if not d > 0 else "pass" if lo > 0 else "not detected"
        else:
            status = "FAIL" if hi < 0 else "pass"
        cards[label] = {"status": status, "diff": d, "lo": lo, "hi": hi}
    st = [c["status"] for c in cards.values()]
    return {"cards": cards, "valid": "FAIL" not in st, "shown": "not detected" not in st}


# ---------------------------------------------------------------- scaling

def random_answer(q, key):
    if q.kind == "rank":
        return Answer(q.id, tuple(o.id for o in q.options))
    return Answer(q.id, (q.options[int(keyed(key, q.id) * len(q.options))].id,))


SCALE_PRESETS = ((), ("vegetarian",), ("gluten_free",), ("vegan", "nut_free"))   # a spread of filter sizes


def scale_steps(eng, cat, n):
    """p95 step time (ms) on a synthetic catalogue, answering by a keyed draw
    (no truth exists for synthetic dishes, so nothing here measures quality)."""
    allowed = AllowedCache(cat)
    known = {r["id"] for r in cat.enums["restrictions"]}
    clock = Clock()
    for i in range(n):
        presets = tuple(p for p in SCALE_PRESETS[i % len(SCALE_PRESETS)] if p in known)
        month = 1 + i % 12
        ctx = Context(now=EPOCH + i * DAY, local_minutes=int(keyed("scale", i, "min") * 1440), weekday=i % 7,
                      month=month, hemisphere="north", season=SEASONS_NORTH[month], presets=presets,
                      allowed=allowed(presets), history=(), seed=engine_seed("scale", i), mode="guided")
        s = clock.run(eng.start, ctx)
        step = clock.run(s.step)
        q = 0
        while isinstance(step, Ask) and q < SCALE_MAX_QUESTIONS:
            step = clock.run(s.answer, random_answer(step.question, f"scale:{i}:{q}"))
            q += 1
        clock.run(s.close)
    return float(np.percentile(clock.calls, 95) * 1000)


def scaling(prototypes, blocked, out_dir):
    cat0 = load_catalogue()
    res = {}
    for size in SIZES:
        dishes = synthetic_dishes(cat0, size)
        path = os.path.join(out_dir, f"synthetic_{size}.json")
        write_dishes(path, dishes)
        cat = load_catalogue(DEFAULT_DIR, dishes=dishes)
        row = {"baseline": scale_steps(make_baseline(cat), cat, SCALE_SESSIONS)}
        for name, p in prototypes.items():
            if static_scan(p)["fail"]:
                continue
            eng = RemoteEngine(p, DEFAULT_DIR, blocked, dishes_file=path)
            try:
                row[name] = scale_steps(eng, cat, SCALE_SESSIONS)
            finally:
                eng.close()
        res[size] = {k: {"p95_ms": v, "ratio": v / row["baseline"]} for k, v in row.items()}
        os.remove(path)
    return res


# ---------------------------------------------------------------- lives (section 8)

LIFE_TIERS = {"fast": {"lives": 10, "worlds": 3}, "full": {"lives": 150, "worlds": 10}}   # 8.6
LIFE_LATE_FROM = lives.BUCKETS[-1][0]   # 8.4: step time p95 over the 51+ bucket, where history is longest
LIFE_ARMS = ["baseline", life_stats.AA_ARM, *agents.LIFE_FLOORS, "ceiling:clairvoyant"]


def _lives(truth_kind, noise):
    if (truth_kind, noise) not in _W["lives"]:
        rep = lives.load_repeat(_W["cfg"]["truth"]) if truth_kind == life_stats.BOREDOM else None
        _W["lives"][(truth_kind, noise)] = lives.Lives(_W["cat"], _W["truth"], _W["cfg"]["world_seed"], noise,
                                                       repeat=rep)
    return _W["lives"][(truth_kind, noise)]


def run_life_cell(task):
    """One arm, one world, one life family, one truth and noise. Returns columns over lives."""
    truth_kind, noise, name, wi, fam = task
    cfg = _W["cfg"]
    life, bench = _lives(truth_kind, noise), _bench(noise)
    arm = "baseline" if name == life_stats.AA_ARM else name
    if arm not in _W["arms"]:
        _W["arms"][arm] = make_arm(arm, _W["cat"], bench.pop, _W["truth"], cfg["prototypes"], cfg["blocked"])
    w = draw_world(cfg["world_seed"], wi)
    rows, late = [], []

    def one(k):
        return life.run(_W["arms"][arm], fam, w, k, oracle=bench.oracle, names=bench.names, ids=bench.ids,
                        time_model=cfg["time_model"], aa=name == life_stats.AA_ARM)

    def seen(recs):                       # what the life showed and did (questions, slates), timings left out
        return [{c: v for c, v in r.items() if c != "steps"} for r in recs]
    try:
        for k in range(cfg["lives"]):
            recs, shift_at = one(k)
            if k == 0:
                first = seen(recs)
            rows.append(lives.summarise(recs, shift_at))
            late.extend(s for r in recs if r["s"] >= LIFE_LATE_FROM for s in r["steps"])
        # Order gate: the first life again, after all the others. State that one
        # life left for the next (outside user_state) moves it.
        if cfg["lives"] and seen(one(0)[0]) != first:
            raise Disqualified(f"determinism: life 0 ({fam}, world {wi}) changed when replayed after the others")
    except Disqualified as e:
        return {"dq": str(e)}
    cols = {c: np.array([r[c] for r in rows], dtype=float) for c in rows[0]}
    cols["key"] = np.array([f"{wi}|{fam}|{k}" for k in range(len(rows))], dtype=object)
    cols["cluster"] = np.array([stats.unit_cluster(life.home(fam, k), key) for k, key in enumerate(cols["key"])],
                               dtype=object)
    cols["family"] = np.array([fam] * len(rows), dtype=object)
    cols["late_steps"] = np.array(late, dtype=np.float32)
    return cols


def run_lives(args):
    tier = dict(LIFE_TIERS[args.tier])
    tier_name = args.tier
    for k, arg in (("lives", "life_count"), ("worlds", "worlds")):
        if getattr(args, arg) is not None:
            tier[k], tier_name = getattr(args, arg), "custom"
    if args.no_boredom:
        tier_name = "custom"
    prototypes = dict(args.engine)
    cat = load_catalogue()
    truth = load_truth(args.truth)
    blocked = blocked_paths(args.truth)
    os.makedirs(args.out, exist_ok=True)
    info = build_info(cat, prototypes, blocked)
    arm_names = LIFE_ARMS + [n for n in prototypes if "disqualified" not in info[n]]
    repeat = lives.load_repeat(args.truth)
    truths = ["memoryless"] + ([life_stats.BOREDOM] if repeat and not args.no_boredom else [])
    noises = args.noise.split(",")
    cfg = {"truth": args.truth, "time_model": args.time_model, "prototypes": prototypes, "blocked": blocked,
           "lives": tier["lives"], "world_seed": args.world_seed}
    views = {t: lives.Lives(cat, truth, args.world_seed, repeat=repeat if t == life_stats.BOREDOM else None)
             for t in truths}
    fams = {t: v.families() for t, v in views.items()}
    boredom_personas = views[life_stats.BOREDOM].boredom_personas() if life_stats.BOREDOM in views else (0, 0)
    print(f"Planning: {planning_line(stats.TEST_LIFE_PERSONAS)}", flush=True)
    tasks = [(t, nz, a, wi, f) for t in truths for nz in noises for a in arm_names
             for wi in range(tier["worlds"]) for f in fams[t]]
    parts, t0 = {}, time.time()
    with ProcessPoolExecutor(args.jobs, initializer=_init, initargs=(cfg,)) as ex:
        for task, cols in zip(tasks, ex.map(run_life_cell, tasks)):
            parts.setdefault(task[:3], []).append(cols)
            print(f"{time.time() - t0:8.1f}s  {task[0]:10s} {task[1]:9s} {task[2]:24s} world {task[3]} {task[4]}"
                  f"{'  DQ ' + cols['dq'] if 'dq' in cols else ''}", flush=True)
    summary = {"tier": tier_name, "sizes": tier, "truth": truth.source, "time_model": args.time_model,
               "world_seed_sha256": hashlib.sha256(args.world_seed.encode()).hexdigest(),
               "sessions": lives.LIFE_SESSIONS, "buckets": life_stats.bucket_names(), "runs": {},
               "boredom_personas": boredom_personas, "planning": stats.planning(stats.TEST_LIFE_PERSONAS)}
    units = {}
    for t in truths:
        for nz in noises:
            res = units[f"{t}/{nz}"] = {a: merge(parts[(t, nz, a)]) for a in arm_names}
            dq = {a: r["dq"] for a, r in res.items() if "dq" in r}
            # 8.6: the claim is made under memoryless truth at flip only; boredom-only truth carries none (8.4)
            claim = tier_name == "full" and t == "memoryless" and nz == "flip"
            rep = life_stats.report({a: r for a, r in res.items() if a not in dq}, prototypes, claim)
            rep["disqualified"] = dq
            summary["runs"][f"{t}/{nz}"] = rep
    save_units(args, units)
    for nz in noises:
        m, b = summary["runs"].get(f"memoryless/{nz}"), summary["runs"].get(f"{life_stats.BOREDOM}/{nz}")
        if m and b:
            for n, g in life_stats.guard2(m, b, boredom_personas).items():
                m["prototypes"][n]["guard2"] = g
    with open(os.path.join(args.out, "lives_summary.json"), "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=1, sort_keys=True, default=lambda o: o.tolist() if hasattr(o, "tolist") else str(o))
    with open(os.path.join(args.out, "lives.md"), "w", encoding="utf-8") as f:
        f.write(lives_board(summary))
    print(f"wrote {args.out}")
    return summary


def lives_board(summary):
    names = summary["buckets"]
    out = [f"# Learning ({summary['tier']} tier: {summary['sizes']['lives']} lives per family, "
           f"{summary['sizes']['worlds']} worlds, {summary['sessions']} sessions; time model "
           f"{summary['time_model']})", ""]
    if summary["tier"] != "full":
        out += ["Not the full tier: a direction only; no learning claim (PREREGISTRATION 8.6).", ""]
    bp, pool = summary.get("boredom_personas", (0, 0))
    out += [f"Planning (amendment 7): {planning_line(stats.TEST_LIFE_PERSONAS)}.", ""]
    for run_name, run in summary["runs"].items():
        t, nz = run_name.split("/")
        if t == life_stats.BOREDOM:
            out += [f"## Truth boredom only, answer noise {nz} ({bp} of {pool} life-pool personas have a boredom "
                    "curve)", "", "Boredom-only truth can only punish repetition and rests on judge opinion: it "
                    "carries no claim and no veto (8.4); its one use is Guard 2.", ""]
        else:
            out += [f"## Truth {t}, answer noise {nz}", ""]
        for mode in ("guided", "instant"):
            out += [f"{mode.capitalize()} slate hit by session bucket (families equal); "
                    "difference to the baseline on the same lives [95% CI]:", "",
                    "| Arm | " + " | ".join(names) + " | " + " | ".join(f"vs base {n}" for n in names) + " |",
                    "|" + "---|" * (1 + 2 * len(names))]
            for a, v in sorted(run["arms"].items()):
                d = v.get(f"vs_baseline_{mode}")
                out.append(f"| {a} | " + " | ".join(_f(x["pooled"]) for x in v[mode]) + " | " + " | ".join(
                    f"{_f(x['diff'])} [{_f(x['lo'])}, {_f(x['hi'])}]" if d else "-" for x in (d or v[mode])) + " |")
            out.append("")
        for n, c in sorted(run["prototypes"].items()):
            a = run["arms"][n]
            late = "; ".join(
                f"{names[i]}: {seen(a['vs_baseline_guided'][i])} "
                f"({power_cell(a['vs_baseline_guided'][i]['persona_power'])}), vs repeat-last "
                + (f"{c['vs_repeat_last'][i]['diff']:+.3f}" if c["vs_repeat_last"] else "n/a")
                for i in life_stats.LEARN_BUCKETS)
            g2 = c.get("guard2")
            label = (f"; Guard 2: {g2['label'] or 'no sign change'} ({g2['boredom_personas']} of {g2['life_pool']} "
                     "personas with a boredom curve; a label only)") if g2 else ""
            out.append(f"- **{n}**: late gain {late}; Guard 1 {'pass' if c['guard1_pass'] else 'fail'}"
                       f"{' (' + c['guard1_missing'] + ')' if 'guard1_missing' in c else ''}; "
                       f"H1 {'pass' if c['H1_pass'] else 'fail'} (worst family upper bound "
                       f"{max(v['upper'] for v in c['H1'].values()):+.3f}); H2 {'pass' if c['H2_pass'] else 'fail'} "
                       f"({c['H2']['diff']:+.3f}, lower {c['H2']['lower']:+.3f}); late step ratio "
                       f"{_f(a['late_step_ratio'], 2)}; learns better: "
                       f"{'n/a (no claim in this run)' if c['learns_better'] is None else c['learns_better']}{label}")
        if run["disqualified"]:
            out.append(f"- disqualified: {run['disqualified']}")
        out.append("")
    out += boredom_only(summary)
    return "\n".join(out) + "\n"


def boredom_only(summary):
    """A late gain whose 95% CI clears zero under boredom-only truth but not
    under memoryless truth: printed, never counted (8.4)."""
    out = []
    for key, run in summary["runs"].items():
        t, nz = key.split("/")
        other = summary["runs"].get(f"memoryless/{nz}")
        if t != life_stats.BOREDOM or other is None:
            continue
        for n, a in sorted(run["arms"].items()):
            for i in life_stats.LEARN_BUCKETS:
                r = (a.get("vs_baseline_guided") or [None] * len(lives.BUCKETS))[i]
                m = (other["arms"].get(n, {}).get("vs_baseline_guided") or [None] * len(lives.BUCKETS))[i]
                if r and r["lo"] > 0 and not (m and m["lo"] > 0):
                    out.append(f"- {n}, sessions {summary['buckets'][i]}, noise {nz}: gain {r['diff']:+.3f} under "
                               "boredom-only truth alone (judge opinion about repetition; VALIDITY.md 5a)")
    return (["## Gains under boredom-only truth alone (no claim)", ""] + out + [""]) if out else []


# ---------------------------------------------------------------- main

def run(args):
    tier = dict(TIERS[args.tier])
    tier_name = args.tier
    for k in ("users", "worlds"):
        if getattr(args, k) is not None:
            tier[k] = getattr(args, k)
            tier_name = "custom"
    prototypes = dict(args.engine)
    cat = load_catalogue()
    truth = load_truth(args.truth)
    blocked = blocked_paths(args.truth)
    os.makedirs(args.out, exist_ok=True)
    info = build_info(cat, prototypes, blocked)
    arm_names = (["baseline", *agents.FLOORS, *agents.BROKEN, "ceiling:clairvoyant", "ceiling:oracle_bayes"]
                 + [n for n in prototypes if "disqualified" not in info[n]])
    noises = args.noise.split(",")
    cfg = {"truth": args.truth, "time_model": args.time_model, "prototypes": prototypes, "blocked": blocked,
           "users": tier["users"], "world_seed": args.world_seed}
    tasks = [(nz, a, wi) for nz in noises for a in arm_names for wi in range(tier["worlds"])]
    parts = {}
    print(f"Planning: {planning_line(stats.TEST_PERSONAS)}", flush=True)
    t0 = time.time()
    with ProcessPoolExecutor(args.jobs, initializer=_init, initargs=(cfg,)) as ex:
        for task, cols in zip(tasks, ex.map(run_cell, tasks)):
            parts.setdefault(task[:2], []).append(cols)
            print(f"{time.time() - t0:8.1f}s  {task[0]:9s} {task[1]:28s} world {task[2]}"
                  f"{'  DQ ' + cols['dq'] if 'dq' in cols else ''}", flush=True)
    scaling_rows = None if args.no_scaling else scaling(prototypes, blocked, args.out)
    summary = {"tier": tier_name, "sizes": tier, "truth": truth.source, "time_model": args.time_model,
               "world_seed_sha256": hashlib.sha256(args.world_seed.encode()).hexdigest(),
               "catalogue": cat.source, "runs": {}, "scaling": scaling_rows,
               "planning": stats.planning(stats.TEST_PERSONAS)}
    units = {}
    for nz in noises:
        results = {a: merge(parts[(nz, a)]) for a in arm_names}
        base = results["baseline"] if "dq" not in results["baseline"] else None
        po = results["floor:prior_only"] if "dq" not in results["floor:prior_only"] else None
        arms = {}
        for a in arm_names:
            arms[a] = ({"disqualified": results[a]["dq"], **info.get(a, {})} if "dq" in results[a]
                       else describe(results[a], base, po, info.get(a, {})))
        for n, i in info.items():
            arms.setdefault(n, i)
        san = sanity(results)
        summary["runs"][nz] = {"arms": arms, "sanity": san,
                               "verdict": verdicts(results, arms, prototypes, scaling_rows, tier_name, san)}
        units[nz] = results
    save_units(args, units)
    with open(os.path.join(args.out, "summary.json"), "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=1, sort_keys=True, default=lambda o: o.tolist() if hasattr(o, "tolist") else str(o))
    with open(os.path.join(args.out, "leaderboard.md"), "w", encoding="utf-8") as f:
        f.write(leaderboard(summary))
    print(f"wrote {args.out}")
    return summary


def save_units(args, units):
    """With --units: every arm's per-unit columns, by run, for bench/size_study.py."""
    if args.units:
        with gzip.open(args.units, "wb") as f:
            pickle.dump({"tier": vars(args).get("tier"), "runs": units}, f, protocol=pickle.HIGHEST_PROTOCOL)


def seen(ci):
    """How a paired difference against the baseline reads on a board: a CI
    above 0 is a gain detected, a CI below 0 a loss detected; one holding 0
    is "not detected" (amendment 7), never "no gain"."""
    return "gain detected" if ci["lo"] > 0 else "loss detected" if ci["hi"] < 0 else "not detected"


def _f(x, p=3):
    return "n/a" if x is None or (isinstance(x, float) and not np.isfinite(x)) else f"{x:.{p}f}"


def planning_line(n_at):
    """Before and after a run: what the test set can show (amendment 7)."""
    return (f"at {n_at} test personas a gain below the detectable gain is \"not detected\": " + "; ".join(
        f"effective SD {p['effective_sd']:.2f} detects {100 * p['detectable']:.1f} points, needs "
        + ", ".join(f"{n} personas for {100 * float(g):g}" for g, n in p["personas_needed"].items())
        for p in stats.planning(n_at)) + " (planning SDs, bench/stats.py PLANNING_SD)")


def power_cell(pp):
    """A comparison's measured effective SD and the gain the test set could
    detect with it: the larger, conservative figure, then both (ruling 9)."""
    if not pp:
        return "-"
    pts = {k: _f(100 * pp.get(f"detectable_at_test_{k}", float("nan")), 1) for k in ("all_units", "personas_only")}
    return (f"SD {_f(pp.get('effective_sd'), 2)}, detects {_f(100 * pp.get('detectable_at_test', float('nan')), 1)} "
            f"pts at {pp.get('test_personas')} (all units {pts['all_units']}, personas only {pts['personas_only']})")


def leaderboard(summary):
    out = [f"# Leaderboard ({summary['tier']} tier: {summary['sizes']['users']} users per family, "
           f"{summary['sizes']['worlds']} worlds; time model {summary['time_model']})", ""]
    if summary["tier"] != "full":
        out += [f"{summary['tier'].capitalize()} tier: gates, sanity cards and a direction only; no verdict and "
                "no guardrail (PREREGISTRATION section 6). Below the fast tier the sanity cards are underpowered.", ""]
    else:
        out += ["The `better` column covers items 1 to 3 for one time model and noise rate. The section 4 verdict "
                "needs all three time models at both rates and the learning claim: bench/verdict.py.", ""]
    out += [f"Planning (amendment 7): {planning_line(stats.TEST_PERSONAS)}. The last column gives each arm's "
            "measured effective SD against the baseline and the gain the test set could detect with it.", ""]
    for noise, run in summary["runs"].items():
        san = run["sanity"]
        verdict = ("FAILED; read no prototype result from this run" if not san["valid"] else
                   "all pass" if san["shown"] else
                   "not all shown: the bench cannot show that every part of the baseline helps (CI holds 0), "
                   "so no prototype is called better on this run")
        out += [f"## Answer noise: {noise}", "", f"Sanity cards (upper arm minus lower, persona-cluster 95% CI): {verdict}"]
        out += [f"- {k}: {c['status']}" + (f", {c['diff']:+.3f} [{c['lo']:+.3f}, {c['hi']:+.3f}]" if "diff" in c
                                           else f" ({c.get('why')})") for k, c in san["cards"].items()]
        out += ["", "| Arm | Success [95% CI] | vs baseline [95% CI] | vs prior-only | Primary taken | Q | Q s | "
                "Total s | Abandon | Shown | Shown in Q | Instant | Rescue | Serious miss | Worst cuisine | "
                "p95 ms | x base | Power at test |", "|" + "---|" * 18]
        for name, a in sorted(run["arms"].items(), key=lambda kv: -kv[1].get("success", -1)):
            if "success" not in a:
                out.append(f"| {name} | DISQUALIFIED: {a.get('disqualified')} |" + " |" * 16)
                continue
            ci, vb = a["success_ci"], a.get("vs_baseline")
            out.append(" | ".join([
                f"| {name}", f"{_f(ci[0])} [{_f(ci[1])}, {_f(ci[2])}]",
                f"{_f(vb['diff'])} [{_f(vb['lo'])}, {_f(vb['hi'])}]" if vb else "-", _f(a.get("vs_prior_only")),
                _f(a["primary_accepted"]), _f(a["questions"], 2), _f(a["q_seconds"], 1), _f(a["seconds_total"], 1),
                _f(a["abandoned"]), _f(a["distinct_shown"], 1), _f(a["shown_in_questions"], 1),
                _f(a["instant_success"]), _f(a["rescue"]), _f(a["serious_miss"]),
                f"{a['worst_cuisine'][0] or '-'} {_f(a['worst_cuisine'][1])}", _f(a["p95_step_ms"], 2),
                _f(a["step_ratio"], 1), power_cell(a.get("persona_power"))]) + " |")
        out += ["", "Success is family-equal (section 2). Arms that do not apply to a family (oracle-Bayes on "
                "attribute_target) average over the families they ran.", ""]
        if run["verdict"]:
            out += ["Prototypes against the baseline (one-sided; Holm over prototypes):", ""]
            for n, v in sorted(run["verdict"].items()):
                a = run["arms"][n]
                g = ", ".join(f"{k} {'pass' if x['pass_'] else 'fail'} ({x['diff']:+.3f})"
                              for k, x in v["guardrails"].items())
                bad = [k for k, ok in v["gates"].items() if not ok]
                vb = a["vs_baseline"]
                out.append(f"- **{n}**: {seen(vb)}, {vb['diff']:+.3f} [{vb['lo']:+.3f}, {vb['hi']:+.3f}] "
                           f"({power_cell(a.get('persona_power'))}); "
                           f"primary p (Holm) {v['primary_p_holm']:.4f}; world wins {a['world_wins']}/"
                           f"{len(a['world_diffs'])}; {g}; gates {'fail: ' + ', '.join(bad) if bad else 'pass'}; "
                           f"better: {'n/a (not the full tier)' if v['better'] is None else v['better']}")
            out.append("")
    if summary.get("scaling"):
        out += ["## Step time on synthetic catalogues (p95 ms; ratio to the baseline port)", ""]
        for size, row in summary["scaling"].items():
            out.append(f"- {size} dishes: " + ", ".join(f"{k} {v['p95_ms']:.2f} ms (x{v['ratio']:.1f})"
                                                       for k, v in row.items()))
    return "\n".join(out) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0], allow_abbrev=False)
    ap.add_argument("--truth", required=True, help="truth directory (dev truth: truth/)")
    ap.add_argument("--tier", default="fast", choices=sorted(TIERS))
    ap.add_argument("--engine", action="append", default=[], type=lambda s: tuple(s.split("=", 1)),
                    help="NAME=path/to/engine.py, run in its own process; repeat for each prototype")
    ap.add_argument("--noise", help="answer noise rates (section 7); default flip,flip_low, or flip with --lives "
                                    "(8.6: flip_low is a fast-tier sensitivity row for lives)")
    ap.add_argument("--lives", action="store_true", help="run the learning metrics (section 8) instead")
    ap.add_argument("--life-count", type=int, help="override lives per family per world; concludes nothing")
    ap.add_argument("--no-boredom", action="store_true", help="lives under memoryless truth only (size study); "
                    "no Guard 2 label, concludes nothing")
    ap.add_argument("--time-model", default="middle", choices=("fast", "middle", "slow"))
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) - 1))
    ap.add_argument("--out", default=os.path.join(tempfile.gettempdir(), "wsie-bench"))
    ap.add_argument("--no-scaling", action="store_true")
    ap.add_argument("--units", help="also write every arm's per-unit columns to this file (gzip pickle; "
                                    "input to bench/size_study.py)")
    ap.add_argument("--world-seed", default=WORLD_SEED, help="held-out run only (heldout/run_final.py)")
    for k in ("users", "worlds"):
        ap.add_argument(f"--{k}", type=int, help="override the tier; a custom run concludes nothing")
    args = ap.parse_args(argv)
    if args.lives:
        args.noise = args.noise or "flip"
        return run_lives(args)
    args.noise = args.noise or "flip,flip_low"
    return run(args)


if __name__ == "__main__":
    main()

"""Lives: one persona over many sessions (PREREGISTRATION section 8). Truth side only.

A life keeps the same truth across sessions; history and user_state carry
over as the app would keep them. Every per-session draw is fresh (keyed by
session). Repeat behaviour (staples, routines, boredom) exists only when the
truth set has a repeat file (`repeat.json`, built by
truth/tools/repeat_truth.py from judge ratings); otherwise acceptance is
memoryless. Every learning result is reported under both.
"""
import json
import os

if os.environ.get("WSIE_ENGINE_HOST"):
    raise ImportError("bench.lives is not available to engines")

from .diet import AllowedCache
from .protocol import engine_seed, run_session
from .users import User, WEEKDAYS, keyed, parse_time, persona_grades

LIFE_SESSIONS = 100                 # 8.1: the 51+ bucket holds 50 sessions; the claims under test are past 50
GUIDED_SHARE = 0.75                 # 8.1: guided 3 to 1 instant. Assumption; owner: harness owner; removed
                                    # when beta events give the real share
GAP_DAYS = (1, 2, 3)                # 8.1: days between sessions, equal odds. Same owner and removal condition
BUCKETS = ((1, 5), (6, 10), (11, 20), (21, 50), (51, LIFE_SESSIONS))
LATE_FROM = 21                      # 8.5 H1: "sessions 21+"
EARLY_TO = 5                        # 8.5 H2: "sessions 1-5"
LIFE_KINDS = ("craving", "mood", "open")
FAMILIES = ("stable", "unexplained", "unsteady", "shift", "habit", "variety")
REPEAT_FAMILIES = ("habit", "variety")      # need repeat truth; they do not run without it
UNEXPLAINED_SHARE = 0.5             # 8.2: share of dishes whose grades swap. Assumption; owner: harness owner;
                                    # removed when the human audit measures how much the fields explain
SHIFT_SESSIONS = (21, 40)           # 8.2: the shift happens at a keyed session in this range (1-based)
AA_SALT = "#aa"                     # 8.5: the A/A life's draw id suffix (same person, other luck)
LIFE_SEED = "engine-next-lives"
MIN_REPEAT_FAMILY = 8               # 8.3: a repeat family with fewer personas is too small to run


def load_repeat(truth_dir):
    """{persona id: profile} from repeat.json, or None (memoryless truth)."""
    path = os.path.join(truth_dir, "repeat.json")
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as f:
        doc = json.load(f)
    out = {}
    for pid, p in doc["personas"].items():
        out[pid] = {"staples": frozenset(p["staples"]),
                    "routines": {WEEKDAYS.index(w): d for w, d in p["routines"]},
                    "tolerance": {int(k): float(v) for k, v in p["tolerance"].items()},
                    "habit": bool(p["habit"]), "variety": bool(p["variety"])}
    return out


class Lives:
    def __init__(self, catalogue, truth, split_seed, stated_noise="flip", repeat=None, min_family=MIN_REPEAT_FAMILY):
        """repeat: load_repeat(...) or None. With None every user is memoryless
        and the repeat families are empty. min_family: 8.3, a repeat family
        with fewer personas is reported as too small and not run."""
        self.cat, self.truth, self.seed, self.noise = catalogue, truth, split_seed, stated_noise
        self.repeat = repeat
        self.allowed = AllowedCache(catalogue)
        base = sorted((p for p in truth.personas.values()
                       if p.get("kind") in LIFE_KINDS and truth.judges_for(p["id"])), key=lambda p: p["id"])
        self.pools = {f: base for f in FAMILIES if f not in REPEAT_FAMILIES}
        for f in REPEAT_FAMILIES:
            ps = [p for p in base if repeat and repeat.get(p["id"], {}).get(f)]
            self.pools[f] = ps if len(ps) >= min_family else []
        self.pools = {f: sorted(ps, key=lambda p: keyed(split_seed, "life-order", f, p["id"]))
                      for f, ps in self.pools.items()}

    def families(self):
        return [f for f in FAMILIES if self.pools[f]]

    def boredom_personas(self):
        """(personas in the life pool with a boredom curve, life-pool size): a
        tolerance below 1 at some D (8.4). Printed beside every boredom-only figure."""
        pool = {p["id"] for f, ps in self.pools.items() if f not in REPEAT_FAMILIES for p in ps}
        curve = {pid for pid in pool if any(v < 1 for v in ((self.repeat or {}).get(pid) or {}).get("tolerance", {}).values())}
        return len(curve), len(pool)

    def _user(self, persona, uid, world, aa):
        grades = persona_grades(self.truth, persona["id"], uid, world["id"])
        judges = self.truth.judges_for(persona["id"])
        u = User(uid, "life", world, self.cat, self.truth, persona=persona, presets=tuple(persona.get("diet", ())),
                 judge=judges[int(keyed(self.seed, uid, persona["id"], "answer-judge") * len(judges))],
                 rater=self.truth.raters[int(keyed(self.seed, uid, "rater") * len(self.truth.raters))],
                 grades=grades, local_minutes=parse_time(persona["local_time"]),
                 weekday=WEEKDAYS.index(persona["weekday"]) if persona.get("weekday") in WEEKDAYS else 3,
                 month=int(persona.get("month", 6)), noise={"stated": self.noise})
        u.repeat = (self.repeat or {}).get(persona["id"])
        if aa:
            u.draw_id = uid + AA_SALT
        return u

    def _unexplain(self, u, uid):
        """8.2 unexplained: a keyed half of the dishes swap grades by a keyed permutation."""
        ids = sorted(self.cat.by_id)
        moved = [d for d in ids if keyed(self.seed, uid, "unexplained", d) < UNEXPLAINED_SHARE]
        order = sorted(moved, key=lambda d: keyed(self.seed, uid, "perm", d))
        g = dict(u.grades)
        for d, src in zip(moved, order):
            g[d] = u.grades.get(src, 0)
        u.grades = g

    def home(self, family, k):
        """The persona a life belongs to, for resampling (eval review B1); None
        for unsteady, whose sessions draw from the whole pool (VALIDITY.md:
        its CI treats each life as its own unit)."""
        return None if family == "unsteady" else self.pools[family][k % len(self.pools[family])]["id"]

    def schedule(self, family, world, k):
        """(mode, day, persona) for each session of life k; the same for every arm."""
        pool = self.pools[family]
        uid = f"life:{family}:{k}"
        home = pool[k % len(pool)]
        shift_at = SHIFT_SESSIONS[0] + int(keyed(self.seed, uid, "shift") * (SHIFT_SESSIONS[1] - SHIFT_SESSIONS[0] + 1))
        other = pool[(k + 1 + int(keyed(self.seed, uid, "other") * (len(pool) - 1))) % len(pool)] \
            if len(pool) > 1 else home
        day, out = 0, []
        for s in range(1, LIFE_SESSIONS + 1):
            if s > 1:
                day += GAP_DAYS[int(keyed(self.seed, uid, world["id"], "gap", s) * len(GAP_DAYS))]
            mode = "guided" if keyed(self.seed, uid, world["id"], "mode", s) < GUIDED_SHARE else "instant"
            if family == "unsteady":
                p = pool[int(keyed(self.seed, uid, world["id"], "unsteady", s) * len(pool))]
            elif family == "shift" and s >= shift_at:
                p = other
            else:
                p = home
            out.append((s, mode, day, p))
        return uid, out

    def run(self, engine, family, world, k, *, oracle, names, ids, time_model, aa=False, salt=LIFE_SEED):
        """One life. Returns (one record per session, the shift session or None)."""
        uid, plan = self.schedule(family, world, k)
        shift_at = next((s for (s, _, _, p), (_, _, _, q) in zip(plan[1:], plan) if p["id"] != q["id"]), None) \
            if family == "shift" else None
        users, hist, state, opener, eaten, recs = {}, [], None, None, {}, []
        for s, mode, day, p in plan:
            if p["id"] not in users:
                users[p["id"]] = self._user(p, uid, world, aa)
                if family == "unexplained":
                    self._unexplain(users[p["id"]], uid)
            u = users[p["id"]]
            u.last_eaten, u.answers_given = eaten, 0
            al = self.allowed(u.presets)
            r = run_session(engine, u, al, seed=engine_seed(salt, f"{world['id']}:{uid}:{s}"), mode=mode,
                            time_model=time_model, oracle=oracle, history=tuple(hist), session_no=s - 1,
                            previous_opener=opener, user_state=state, dish_names=names, catalogue_ids=ids, day=day)
            hist.extend(r["events"])
            state = r["user_state"]
            if mode == "guided":
                opener = r["opener"]
            if r["eaten"] is not None:
                eaten[r["eaten"]] = day
            primary = r["shown"][0] if r["shown"] else None
            recs.append({"s": s, "mode": mode, "success": float(r["success"]), "p_hit": r["p_hit"],
                         "primary": primary,
                         "primary_taken": float(primary is not None and r.get("accepted") == primary),
                         "p_primary": r.get("p_primary", 0.0),
                         "steps": r["step_seconds"], "state_bytes": len(state or b""),
                         # for the order gate: every question, the whole slate and the refinement
                         "trace": (tuple(r["questions"]), tuple(r["shown"] or ()), r.get("refinement"))})
        return recs, shift_at


def bucket_of(s):
    for i, (lo, hi) in enumerate(BUCKETS):
        if lo <= s <= hi:
            return i
    raise ValueError(s)


def summarise(recs, shift_at=None):
    """Per life: hits and sessions per bucket for guided and instant, guided
    buckets by sessions since the shift (shift family), the expected hit over
    guided sessions 21+ (H1) and the hits in guided sessions 1-5 (H2)."""
    out = {}
    for mode in ("guided", "instant"):
        for i in range(len(BUCKETS)):
            rs = [r for r in recs if r["mode"] == mode and bucket_of(r["s"]) == i]
            out[f"{mode}_hit_{i}"] = sum(r["success"] for r in rs)
            out[f"{mode}_n_{i}"] = len(rs)
    for i in range(len(BUCKETS)):
        rs = [r for r in recs if shift_at and r["mode"] == "guided" and r["s"] >= shift_at
              and bucket_of(r["s"] - shift_at + 1) == i]
        out[f"since_shift_hit_{i}"] = sum(r["success"] for r in rs) if shift_at else float("nan")
        out[f"since_shift_n_{i}"] = len(rs) if shift_at else float("nan")
    late = [r["p_hit"] for r in recs if r["mode"] == "guided" and r["s"] >= LATE_FROM]
    early = [r for r in recs if r["mode"] == "guided" and r["s"] <= EARLY_TO]
    out["late_p_hit"] = sum(late) / len(late) if late else float("nan")
    out["early_hit"], out["early_n"] = sum(r["success"] for r in early), len(early)
    out["max_state_bytes"] = max(r["state_bytes"] for r in recs)
    return out

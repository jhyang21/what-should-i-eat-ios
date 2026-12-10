"""Stand-in personas for prototyping, until the bench's persona ratings land.

PROVISIONAL. Every number made with these is labelled provisional. The
bench will judge engines with 0-3 ratings written by judges who never see
catalogue attributes; these personas only try to keep the truth away from
the engine's own model, so that a design is not chosen because it agrees
with itself.

Each persona rates every dish 0-3 for a meal slot. Families differ in what
their taste follows:

- ingredient:   likes a few ingredients, dislikes a few others
- cuisine_form: likes two or three cuisines and two formats
- derived_feel: wants spicy / rich / fresh / hot as *perceived from the
                ingredients and format*, never from the hand-set `attr`
- words:        likes dishes whose name or blurb carries certain words
- attr:         follows the hand-set attributes (perceived with noise);
                the one family close to what the current engine reads
- idiosyncratic: two of the above, mixed, plus a large per-dish liking
                no catalogue field explains
- spec_world:   the current simulator's user (similarity to one target
                dish in the current engine's similarity); circular, kept
                only to compare with earlier numbers

All families add the same per-dish noise and a common-sense meal fit
(slot weight, and mains over sides, drinks and desserts for most people).
Ratings come from catalogue-wide quantiles: the top 4% of dishes rate 3,
the next 8% rate 2 (so 12% are acceptable, rating >= 2), the next 20% rate 1.
"""
import math
import random

FAMILIES = ("ingredient", "cuisine_form", "derived_feel", "words", "attr", "idiosyncratic", "spec_world")
INDEPENDENT = ("ingredient", "cuisine_form", "derived_feel", "words", "idiosyncratic")

SPICY = {"chili_oil", "chili_pepper", "chili_powder", "dried_chile", "jalapeno", "gochugaru", "gochujang",
         "berbere", "scotch_bonnet", "sichuan_peppercorn", "red_curry_paste", "green_curry_paste",
         "panang_curry_paste", "wasabi", "spicy_mayo", "enchilada_sauce"}
RICH = {"cream", "butter", "cream_cheese", "ice_cream", "sour_cream", "whipped_cream", "pork_belly",
        "coconut_milk", "ghee", "mayonnaise", "kewpie_mayo", "bacon", "lard", "condensed_milk",
        "american_cheese", "swiss_cheese", "oaxaca_cheese", "dark_chocolate", "buttercream_frosting"}
FRESH = {"cucumber", "lettuce", "cilantro", "mint", "lime", "lemon", "tomato", "basil", "thai_basil",
         "parsley", "cabbage", "bean_sprout", "avocado", "mango"}
HOT_FORMATS = {"soup", "noodle_soup"}
COLD_FORMATS = {"salad", "drink"}
COURSE_FIT = {"main": 1.0, "side": 0.45, "snack": 0.5, "dessert": 0.3, "drink": 0.2}


def _z(xs):
    n = len(xs)
    m = sum(xs) / n
    sd = math.sqrt(sum((x - m) ** 2 for x in xs) / n) or 1.0
    return [(x - m) / sd for x in xs]


def derived_view(d):
    ings = set(d["ingredients"])
    hot = d["format"] in HOT_FORMATS
    cold = d["format"] in COLD_FORMATS
    return {"spicy": 1.0 if ings & SPICY else 0.0,
            "rich": min(len(ings & RICH), 2) / 2 + (0.5 if d["format"] == "pastry" else 0.0),
            "fresh": min(len(ings & FRESH), 3) / 3,
            "hot": 1.0 if hot else (-1.0 if cold else 0.0)}


def _tokens(d):
    import space
    return set(space.dish_text(d))


class Persona:
    """A user with a fixed taste; `ratings(slot)` gives 0-3 per dish index."""

    def __init__(self, family, cat, seed, spec_S=None, noise=0.5):
        self.family = family
        self.cat = cat
        self.rng = random.Random(seed)
        self.seed = seed
        self.noise = noise
        self.spec_S = spec_S
        self.idio = [self.rng.gauss(0, 1) for _ in cat.dishes]
        self.course_fit = dict(COURSE_FIT)
        if self.rng.random() < 0.1:   # snackers and sweet tooths exist
            self.course_fit.update({"snack": 1.0, "dessert": 0.9, "side": 0.8})
        self.taste = _z(self._taste(family))
        # How this user perceives attributes, for attribute questions.
        self.perceived = [self._perceive(d) for d in cat.dishes]
        self._cache = {}

    # ---------------------------------------------------------------- taste
    def _taste(self, family):
        r, cat = self.rng, self.cat
        ds = cat.dishes
        if family == "ingredient":
            freq = {}
            for d in ds:
                for i in set(d["ingredients"]):
                    freq[i] = freq.get(i, 0) + 1
            pool = sorted(i for i, n in freq.items() if 3 <= n <= 60)
            like = set(r.sample(pool, 6))
            hate = set(r.sample([i for i in pool if i not in like], 4))
            return [len(like & set(d["ingredients"])) - 1.5 * len(hate & set(d["ingredients"])) for d in ds]
        if family == "cuisine_form":
            cuis = sorted({c for d in ds for c in d["cuisines"]})
            forms = sorted({d["format"] for d in ds if d["format"] != "drink"})
            lc = set(r.sample(cuis, r.choice((2, 3))))
            lf = set(r.sample(forms, 2))
            return [1.0 * bool(lc & set(d["cuisines"])) + 0.8 * (d["format"] in lf) for d in ds]
        if family == "derived_feel":
            axes = r.sample(["spicy", "rich", "fresh", "hot"], 2)
            sign = {a: r.choice((-1.0, 1.0)) for a in axes}
            vs = [derived_view(d) for d in ds]
            return [sum(sign[a] * v[a] for a in axes) for v in vs]
        if family == "words":
            toks = [_tokens(d) for d in ds]
            freq = {}
            for t in toks:
                for w in t:
                    freq[w] = freq.get(w, 0) + 1
            pool = sorted(w for w, n in freq.items() if 4 <= n <= 40)
            like = set(r.sample(pool, 3))
            return [len(like & t) for t in toks]
        if family == "attr":
            axes = r.sample(["temp", "spice", "rich", "fresh", "comfort", "familiar", "price"], 2)
            want = {a: r.randint(0, 4) if a != "price" else r.randint(1, 4) for a in axes}
            out = []
            for d in ds:
                s = 0.0
                for a in axes:
                    v = d["attr"].get(a, 2) + (r.choice((-1, 1)) if r.random() < 0.2 else 0)
                    s -= abs(v - want[a])
                out.append(s)
            return out
        if family == "idiosyncratic":
            a, b = r.sample(["ingredient", "cuisine_form", "derived_feel", "words"], 2)
            ta, tb = _z(self._taste(a)), _z(self._taste(b))
            w = r.random()
            return [w * x + (1 - w) * y + 1.5 * i for x, y, i in zip(ta, tb, self.idio)]
        if family == "spec_world":
            t = r.randrange(len(ds))
            return [self.spec_S[t][k] for k in range(len(ds))]
        raise ValueError(family)

    def _perceive(self, d):
        a = dict(d["attr"])
        if self.family == "derived_feel":
            v = derived_view(d)
            a["spice"] = 3 if v["spicy"] else 0
            a["rich"] = round(1 + 2 * min(v["rich"], 1))
            a["fresh"] = round(4 * v["fresh"])
            a["temp"] = 4 if v["hot"] > 0 else (0 if v["hot"] < 0 else 2)
        else:
            for k in list(a):
                if self.rng.random() < 0.3:
                    a[k] = max(0, min(4, a[k] + self.rng.choice((-1, 1))))
        return a

    # -------------------------------------------------------------- ratings
    def ratings(self, slot):
        if slot in self._cache:
            return self._cache[slot]
        ds = self.cat.dishes
        score = []
        for k, d in enumerate(ds):
            fit = math.log(max(d.get("slots", {}).get(slot, 0.0), 0.05)) + math.log(self.course_fit.get(d["course"], 0.5))
            score.append(self.taste[k] + self.noise * self.idio[k] + 0.6 * fit)
        order = sorted(range(len(ds)), key=lambda k: (-score[k], k))
        n = len(ds)
        rate = [0] * n
        for pos, k in enumerate(order):
            q = pos / n
            rate[k] = 3 if q < 0.04 else 2 if q < 0.12 else 1 if q < 0.32 else 0
        self._cache[slot] = rate
        return rate

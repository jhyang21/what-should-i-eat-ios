"""The safety gate's oracle. It shares no code with the diet filter.

`bench/diet.py` (the front stage) runs the catalogue checker's own
`statuses`/`passes`. This file is a second implementation written from the
rule text only (data/catalogue/README.md and docs/engine-spec.md "Diet and
allergen model"). It reads the JSON files itself, with its own loader, and
imports nothing from `bench` or the checker. When the two disagree, that is
reported; a returned dish that fails this oracle is a violation, and one
violation fails the run.

Where the rule text leaves room, the oracle takes the stricter reading:
- `adaptable` ingredients count as contained (the harness never opts in).
- `sometimes` (a field the catalogue may gain) counts like `mayContain`.
- Class implications are applied here even though ingredients.json already
  carries them: pork and beef imply meat, nonkosher_fish implies fish,
  animal_rennet implies dairy.
A second, independent source is the authored `claims` list (double entry):
`claims_disagreements` lists dishes whose claims differ from this oracle.
"""
import glob
import json
import os

IMPLY = {"pork": ["meat"], "beef": ["meat"], "nonkosher_fish": ["fish"], "animal_rennet": ["dairy"]}


def _read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


class SafetyOracle:
    def __init__(self, catalogue_dir, dishes=None):
        enums = _read(os.path.join(catalogue_dir, "enums.json"))
        self.presets = {r["id"]: r for r in enums["restrictions"]}
        self.cuisine_may = enums.get("cuisineMayContain", {})
        ing = _read(os.path.join(catalogue_dir, "ingredients.json"))["ingredients"]
        self.ing_classes = {i["id"]: set(i.get("classes", [])) for i in ing}
        self.ing_may = {i["id"]: set(i.get("mayContain", [])) for i in ing}
        if dishes is None:
            dishes = []
            for p in sorted(glob.glob(os.path.join(catalogue_dir, "dishes", "*.json"))):
                if os.path.basename(p).startswith("_"):
                    continue
                dishes.extend(_read(p)["dishes"])
        self.dishes = {d["id"]: d for d in dishes}
        self.profile = {i: self._profile(d) for i, d in self.dishes.items()}

    @staticmethod
    def _close(classes):
        out = set(classes)
        for c in list(out):
            out.update(IMPLY.get(c, []))
        return out

    def _profile(self, d):
        hard, soft = set(), set()
        for i in d.get("ingredients", []) or []:
            if i not in self.ing_classes:
                return None                      # unknown ingredient: nothing passes
            hard |= self.ing_classes[i]
            soft |= self.ing_may[i]
        soft |= set(d.get("mayContain", []) or [])
        soft |= set(d.get("sometimes", []) or [])
        for c in d.get("cuisines", []) or []:
            soft |= set(self.cuisine_may.get(c, []))
        cross = set(d.get("crossContact", []) or [])
        return self._close(hard), self._close(soft), self._close(cross)

    def allows(self, dish_id, presets):
        prof = self.profile.get(dish_id)
        if prof is None:
            return False
        hard, soft, cross = prof
        for pid in presets:
            p = self.presets[pid]
            allergy = bool(p.get("allergy"))
            blocked = hard | soft | (cross if allergy else set())
            if any(c in blocked for c in p.get("excludes", [])):
                return False
            for a, b in p.get("excludesTogether", []) or []:
                if a in blocked and b in blocked:
                    return False
        return True

    def allowed_set(self, presets):
        return frozenset(i for i in self.dishes if self.allows(i, presets))

    def claims_disagreements(self):
        """(dish id, preset, oracle says, claims say) where the authored claims differ."""
        out = []
        for i in sorted(self.dishes):
            claims = set(self.dishes[i].get("claims", []) or [])
            for pid in sorted(self.presets):
                ok = self.allows(i, (pid,))
                if ok != (pid in claims):
                    out.append((i, pid, ok, pid in claims))
        return out

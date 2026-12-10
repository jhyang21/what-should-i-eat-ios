"""Recompute every expected result in diet-truth-table.json from the spec rules.

Usage:
    python -I -B recompute_diet_truth_table.py TABLE ENUMS

A second derivation of the table. It applies the rules in docs/engine-spec.md
("Diet and allergen model" and catalogue-lint item 11, claims item 3) to each
row's dish and session, using only enums.json and the table's own inputs
(dishDefaults, sessionDefaults, synonymsFixture, ingredientsFixture, texts).
Ingredient data comes from ingredientsFixture, never from the shipped
ingredients.json, so rows do not move when ingredient data moves; the
validator reports that drift. It never reads a row's expect block until the
comparison, and it reads no engine code.

Lint rules it can compute: unknown ingredient ids, claims (only when the dish
carries a claims key) and item 11. Other lint items (sentinels, hidden
ingredients, search terms) need files the table does not use.

Class parents come from enums.json classImplies (direct edges; this script
takes the closure). While that field is absent, rows tagged needsField
classImplies are skipped with a printed count, and every other row is
computed without parents (those rows must not depend on the relation). The
catalogue merge that lands the field removes this skip, together with the
validator's --allow-missing-fields flag.

Exit status 0 when every row agrees, 1 otherwise.
"""

import json
import sys
import unicodedata

PARENTS = "classImplies"


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def fold(text):
    """Lower-case, fold accents, trim and collapse inner spaces."""
    decomposed = unicodedata.normalize("NFKD", text)
    plain = "".join(ch for ch in decomposed if not unicodedata.combining(ch))
    return " ".join(plain.lower().split())


def strip_entry(text):
    if text.startswith("no "):
        text = text[3:]
    for suffix in (" allergy", " intolerance", "-free", " free"):
        if text.endswith(suffix):
            text = text[: -len(suffix)]
            break
    return text


class Vocab:
    def __init__(self, enums, ingredients):
        self.classes = [c["id"] for c in enums["allergenClasses"]]
        self.presets = {r["id"]: r for r in enums["restrictions"]}
        self.preset_order = [r["id"] for r in enums["restrictions"]]
        self.cuisine_may = enums["cuisineMayContain"]
        self.ing = ingredients
        self.adapt_presets = [r for r in enums["restrictions"] if r.get("adaptableAllowed")]
        self.has_parents = PARENTS in enums
        self.parents = enums.get(PARENTS, {})

    def close(self, classes):
        """The classes plus their parents, transitively."""
        out, todo = set(), list(classes)
        while todo:
            c = todo.pop()
            if c not in out:
                out.add(c)
                todo.extend(self.parents.get(c, []))
        return out

    def brings(self, ing_id):
        rec = self.ing[ing_id]
        return self.close(rec.get("classes", [])) | self.close(rec.get("mayContain", []))


def full_dish(defaults, dish):
    out = dict(defaults)
    out.update(dish)
    return out


def statuses(v, dish):
    removable = {a["remove"] for a in dish["adaptable"]}
    kept = [i for i in dish["ingredients"] if i not in removable and i in v.ing]
    contains = set()
    may = v.close(dish["mayContain"])
    for i in kept:
        contains |= v.close(v.ing[i].get("classes", []))
        may |= v.close(v.ing[i].get("mayContain", []))
    for c in dish["cuisines"]:
        may |= v.close(v.cuisine_may.get(c, []))
    adapt = set()
    for i in dish["ingredients"]:
        if i in removable and i in v.ing:
            adapt |= v.brings(i)
    cross = v.close(dish["crossContact"])
    approved = dish["review"] == "approved"
    out = {}
    for c in v.classes:
        if c in contains:
            out[c] = "contains"
        elif c in may:
            out[c] = "mayContain"
        elif c in adapt:
            out[c] = "adaptable"
        elif c in cross:
            out[c] = "crossContact"
        else:
            out[c] = "absent" if approved else "unknown"
    return out


def rule_passes(st, excludes, pairs, allergy, adapt_ok, opt_in):
    for c in excludes:
        s = st[c]
        if s == "absent":
            continue
        if s == "crossContact" and not allergy:
            continue
        if s == "adaptable" and adapt_ok and opt_in:
            continue
        return False

    def present(c):
        s = st[c]
        if s == "absent":
            return False
        if s == "crossContact" and not allergy:
            return False
        return True

    for a, b in pairs:
        if present(a) and present(b):
            return False
    return True


def preset_rule(v, pid):
    r = v.presets[pid]
    return {"excludes": r.get("excludes", []), "pairs": r.get("excludesTogether", []) or [],
            "allergy": bool(r.get("allergy")), "adapt_ok": bool(r.get("adaptableAllowed"))}


def evaluate(v, table, dish, session):
    """Return the filter result for one dish and session, as the table states it."""
    synonyms = table["synonymsFixture"]
    texts = table["texts"]
    st = statuses(v, dish)
    opt_in = session["adaptableOptIn"]
    draft = dish["review"] != "approved"

    # Each active item: label, kind, rule (or None), extra.
    active = []
    rejected = []
    for pid in session["presets"]:
        active.append({"label": pid, "kind": "preset", "preset": pid, "rule": preset_rule(v, pid)})
    for typed in session["custom"]:
        label = f"custom:{typed}"
        norm = fold(typed)
        hit = synonyms.get(norm)
        stripped = norm
        if hit is None:
            stripped = strip_entry(norm)
            hit = synonyms.get(stripped)
        if hit is None and len(stripped) < 3:
            rejected.append(typed)
            continue
        if hit is None:
            active.append({"label": label, "kind": "miss", "needle": stripped,
                           "shown": typed.strip()})
            continue
        if "preset" in hit:
            active.append({"label": label, "kind": "preset", "preset": hit["preset"],
                           "rule": preset_rule(v, hit["preset"])})
        if hit.get("classes"):
            active.append({"label": label, "kind": "classes",
                           "rule": {"excludes": hit["classes"], "pairs": [], "allergy": True,
                                    "adapt_ok": False}})
        if hit.get("ingredients"):
            active.append({"label": label, "kind": "ingredients", "ids": hit["ingredients"]})

    failed = []
    for item in active:
        if draft:
            ok = False
        elif item["kind"] in ("preset", "classes"):
            r = item["rule"]
            ok = rule_passes(st, r["excludes"], r["pairs"], r["allergy"], r["adapt_ok"], opt_in)
        elif item["kind"] == "ingredients":
            ok = not any(i in dish["ingredients"] for i in item["ids"])
        else:
            hay = [fold(dish["name"])] + [fold(a) for a in dish["aliases"]]
            hay += [fold(v.ing[i]["name"]) for i in dish["ingredients"] if i in v.ing]
            ok = not any(item["needle"] in h for h in hay)
        if not ok and item["label"] not in failed:
            failed.append(item["label"])

    preset_labels = [p for p in v.preset_order if p in failed]
    custom_labels = [f for f in failed if f.startswith("custom:")]
    failed_by = preset_labels + custom_labels
    passes = not failed_by

    active_presets = {i["preset"] for i in active if i["kind"] == "preset"}
    notices = None
    if passes:
        notices = []
        seen_texts = set()
        text_key = {t: k for k, t in texts.items() if k.startswith("notice.")}
        for pid in v.preset_order:
            if pid not in active_presets:
                continue
            for n in v.presets[pid].get("notices", []):
                if st[n["class"]] != "absent" and n["text"] not in seen_texts:
                    seen_texts.add(n["text"])
                    notices.append({"key": text_key.get(n["text"], "?" + n["text"]),
                                    "from": pid, "class": n["class"]})
        named = set()
        for item in active:
            if item["kind"] in ("preset", "classes"):
                named |= set(item["rule"]["excludes"])
                for a, b in item["rule"]["pairs"]:
                    named |= {a, b}
        for c in v.classes:
            if st[c] == "crossContact" and c in named:
                notices.append({"key": "crossContact", "class": c})
        excluded = set()
        for item in active:
            if item["kind"] in ("preset", "classes"):
                excluded |= set(item["rule"]["excludes"])
        for a in dish["adaptable"]:
            brought = v.brings(a["remove"]) if a["remove"] in v.ing else set()
            if any(st[c] == "adaptable" and c in excluded for c in brought):
                notices.append({"key": "adaptableNote", "remove": a["remove"], "text": a["note"]})
        for item in active:
            if item["kind"] == "miss":
                notices.append({"key": "customMiss", "entry": item["shown"],
                                "text": texts["customMiss"].replace("{entry}", item["shown"])})

    disclosures = []
    disc_key = {t: k for k, t in texts.items() if k.startswith("disclosure.")}
    for pid in v.preset_order:
        if pid in active_presets:
            key = disc_key.get(v.presets[pid]["disclosure"], "?" + pid)
            if key not in disclosures:
                disclosures.append(key)
    if any(i["kind"] in ("classes", "ingredients", "miss") for i in active):
        disclosures.append("customDisclosure")

    return {
        "passes": passes,
        "failedBy": failed_by,
        "statuses": {c: s for c, s in st.items() if s not in ("absent", "unknown")},
        "otherClasses": "unknown" if draft else "absent",
        "notices": notices,
        "disclosures": disclosures,
        "customRejected": rejected,
    }


def lint(v, dish):
    """Return the sorted lint codes the dish breaks (diet rules only)."""
    codes = set()
    listed = dish["ingredients"]
    known = [i for i in listed if i in v.ing]
    if len(known) != len(listed):
        codes.add("unknown-ingredient")
    may, cross = set(dish["mayContain"]), set(dish["crossContact"])
    if may & cross:
        codes.add("may-and-cross")
    derived = set()
    for i in known:
        derived |= v.brings(i)
    for c in dish["cuisines"]:
        derived |= v.close(v.cuisine_may.get(c, []))
    if (may | cross) & derived:
        codes.add("field-repeats-derived")
    # Lint reads a draft dish's classes as if it were approved.
    as_approved = dict(dish, review="approved")
    st = statuses(v, as_approved)

    def passes_preset(statuses_now, pid, opt_in):
        r = preset_rule(v, pid)
        return rule_passes(statuses_now, r["excludes"], r["pairs"], r["allergy"], r["adapt_ok"],
                           opt_in)

    for a in dish["adaptable"]:
        if a["remove"] not in listed:
            codes.add("remove-not-listed")
            continue
        if a["remove"] not in v.ing:
            continue
        if v.ing[a["remove"]].get("base"):
            codes.add("remove-base")
        kept_dish = dict(as_approved, adaptable=[b for b in dish["adaptable"] if b is not a])
        st_kept = statuses(v, kept_dish)
        if not any(passes_preset(st, r["id"], True) and not passes_preset(st_kept, r["id"], True)
                   for r in v.adapt_presets):
            codes.add("adaptable-pointless")
    if "claims" in dish:
        passed = {p for p in v.preset_order if passes_preset(st, p, False)}
        if set(dish["claims"]) != passed:
            codes.add("claims")
    return sorted(codes)


def compare(rid, want, got, problems):
    for key, value in got.items():
        expected = want.get(key, [] if key == "customRejected" else None)
        if key == "notices" and expected is None and value is None:
            continue
        if expected != value:
            problems.append(f"{rid}: {key} table={json.dumps(expected)} recompute={json.dumps(value)}")


def strip_texts(notices):
    """crossContact notices carry no text in the table; compare keys and classes only."""
    if notices is None:
        return None
    return [{k: v for k, v in n.items() if not (n["key"] == "crossContact" and k == "text")}
            for n in notices]


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 2
    table, enums = load(argv[1]), load(argv[2])
    v = Vocab(enums, table["ingredientsFixture"])
    problems = []
    checked = 0
    skipped = 0
    for row in table["rows"]:
        rid = row["id"]
        if PARENTS in row.get("needsField", []) and not v.has_parents:
            skipped += 1
            continue
        dish = full_dish(table["dishDefaults"], row["dish"])
        want = row["expect"]
        codes = lint(v, dish)
        if "lint" in want:
            got_lint = "error" if codes else "clean"
            if want["lint"] != got_lint or want.get("rules", []) != codes:
                problems.append(f"{rid}: lint table={want['lint']} {want.get('rules', [])} "
                                f"recompute={got_lint} {codes}")
            checked += 1
            continue
        if "load" in want:
            unknown = [i for i in dish["ingredients"] if i not in v.ing]
            if (want["load"] == "error") != bool(unknown):
                problems.append(f"{rid}: load table={want['load']} recompute unknown={unknown}")
            checked += 1
            continue
        if row.get("lintInvalid", []) != codes:
            problems.append(f"{rid}: lintInvalid table={row.get('lintInvalid', [])} recompute={codes}")
        session = dict(table["sessionDefaults"])
        session.update(row.get("session", {}))
        got = evaluate(v, table, dish, session)
        want_cmp = dict(want)
        want_cmp["notices"] = strip_texts(want.get("notices"))
        compare(rid, want_cmp, got, problems)
        checked += 1
    for p in problems:
        print("MISMATCH", p)
    if skipped:
        print(f"NOTE {skipped} row(s) skipped: enums.json lacks {PARENTS}; the catalogue merge "
              "that adds it removes this skip")
    print(f"{checked} rows recomputed, {len(problems)} mismatch(es)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

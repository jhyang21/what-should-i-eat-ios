"""Recompute every filter result in diet-truth-table.json from the spec rules.

Usage:
    python -I -B recompute_diet_truth_table.py TABLE ENUMS SYNONYMS

A second derivation of the table. It applies the rules in docs/engine-spec.md
("Diet and allergen model") to each row's dish and session, using only
enums.json and the table's own inputs (dishDefaults, sessionDefaults,
synonymsFixture, ingredientsFixture, texts). Ingredient data comes from
ingredientsFixture; the validator holds that fixture to the shipped
ingredients.json. It reads a row's expect block only to compare, and it reads
no engine or checker code.

SYNONYMS is the shipped synonyms.json; its terms, its wrapper words
(`wrappers`) and its list separators (`separators`) drive the custom-entry
lookup, so no wrapper word or separator lives in this file. Every row with
custom entries is computed twice, once with synonymsFixture, wrappersFixture
and separatorsFixture and once with the shipped file. The two
must agree, except for rows listed in deliberateDifferences.synonymRows, which
must differ. An entry-check row (an entry, no dish) states what
Engine.checkEntry returns; it is computed both ways too and never listed.

Lint is not computed here: lint_diet_truth_table.py runs every row dish
through the catalogue checker, which owns the lint rules. That script imports
this file for the claims each row dish passes.

Exit status 0 when every row agrees, 1 otherwise.
"""

import json
import sys
import unicodedata

TABLE_SHAPE = {"rows": list, "texts": dict, "dishDefaults": dict, "sessionDefaults": dict,
               "synonymsFixture": dict, "wrappersFixture": dict, "separatorsFixture": list,
               "ingredientsFixture": dict,
               "deliberateDifferences": dict}


def load(path):
    """Return (data, error); never raises on a missing or broken file."""
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f), None
    except (OSError, ValueError) as e:
        return None, f"cannot read {path}: {e}"


# Unicode White_Space (PropList.txt). Python's str.split() also splits on
# U+001C-U+001F, which are not White_Space, so the spec's trim is spelled out.
WHITE_SPACE = frozenset(map(chr, [*range(0x09, 0x0E), 0x20, 0x85, 0xA0, 0x1680, *range(0x2000, 0x200B),
                                  0x2028, 0x2029, 0x202F, 0x205F, 0x3000]))


def squeeze(text):
    """Trim White_Space at both ends; each inner run becomes one space."""
    words, word = [], ""
    for ch in text + " ":
        if ch in WHITE_SPACE:
            if word:
                words.append(word)
            word = ""
        else:
            word += ch
    return " ".join(words)


def trim(text):
    """Step 1's trim: White_Space and punctuation (general category P) off both ends, then squeeze."""
    def edge(ch):
        return ch in WHITE_SPACE or unicodedata.category(ch) in ("Pc", "Pd", "Ps", "Pe", "Pi", "Pf", "Po")

    start, end = 0, len(text)
    while start < end and edge(text[start]):
        start += 1
    while end > start and edge(text[end - 1]):
        end -= 1
    return squeeze(text[start:end])


def fold(text):
    """Case-fold, NFKD, drop nonspacing marks and format characters, trim (White_Space and punctuation), collapse."""
    decomposed = unicodedata.normalize("NFKD", text.casefold())
    plain = "".join(ch for ch in decomposed if unicodedata.category(ch) not in ("Mn", "Cf"))
    return trim(plain)


def peel(text, wrappers):
    """Remove one wrapper word (longest prefix first, else longest suffix): (rest, word), or None when none applies."""
    for p in sorted(wrappers["prefixes"], key=len, reverse=True):
        rest = text.partition(p + " ")[2] if text.startswith(p + " ") else ""
        if rest:
            return trim(rest), p
    for s in sorted(wrappers["suffixes"], key=len, reverse=True):
        tail = s if s.startswith("-") else " " + s
        if text.endswith(tail) and len(text) > len(tail):
            return trim(text[: -len(tail)]), s
    return None


def separator_end(typed, at, sep):
    """Where sep, matched in typed from index at, ends; -1 when it does not match there.

    ASCII case is ignored; a space in sep matches a run of White_Space."""
    i = at
    for c in sep:
        if c == " ":
            j = i
            while j < len(typed) and typed[j] in WHITE_SPACE:
                j += 1
            if j == i:
                return -1
            i = j
        elif i < len(typed) and (typed[i].lower() if "A" <= typed[i] <= "Z" else typed[i]) == c:
            i += 1
        else:
            return -1
    return i


def split_parts(typed, separators):
    """Custom entries step 3: the (start, end) spans of the parts, cut at every separator, left to right."""
    spans, start, i = [], 0, 0
    while i < len(typed):
        end = max((separator_end(typed, i, s) for s in separators), default=-1)
        if end > i:
            spans.append((start, i))
            start = i = end
        else:
            i += 1
    return spans + [(start, len(typed))]


def string_lists_ok(data, keys):
    """data is an object whose keys each hold a list of strings."""
    return isinstance(data, dict) and all(
        isinstance(data.get(k), list) and all(isinstance(w, str) for w in data[k]) for k in keys)


def shipped_synonyms(data):
    """The shipped synonyms.json as {term: entry}, empty lists dropped."""
    return {e["term"]: {k: v for k, v in e.items() if k != "term" and v} for e in data["synonyms"]}


class Vocab:
    def __init__(self, enums, ingredients):
        self.classes = [c["id"] for c in enums["allergenClasses"]]
        self.presets = {r["id"]: r for r in enums["restrictions"]}
        self.preset_order = [r["id"] for r in enums["restrictions"]]
        self.cuisine_may = enums["cuisineMayContain"]
        self.ing = ingredients
        self.parents = enums["classImplies"]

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


def is_approved(dish):
    """The engine reads review.status only."""
    return dish["review"]["status"] == "approved"


def statuses(v, dish):
    removable = {a["remove"] for a in dish["adaptable"]}
    contains, adapt = set(), set()
    may = v.close(dish["mayContain"])
    for i in dish["ingredients"]:
        if i not in v.ing:
            continue
        if i in removable:
            adapt |= v.brings(i)
        else:
            contains |= v.close(v.ing[i].get("classes", []))
            may |= v.close(v.ing[i].get("mayContain", []))
    for i in dish["sometimes"]:
        if i in v.ing:
            may |= v.brings(i)
    for c in dish["cuisines"]:
        may |= v.close(v.cuisine_may.get(c, []))
    cross = v.close(dish["crossContact"])
    approved = is_approved(dish)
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


def rule_passes(st, rule, opt_in):
    def present(c):
        return st[c] != "absent" and (rule["allergy"] or st[c] != "crossContact")

    for c in rule["excludes"]:
        if present(c) and not (st[c] == "adaptable" and rule["adapt_ok"] and opt_in):
            return False
    return not any(present(a) and present(b) for a, b in rule["pairs"])


def preset_rule(v, pid):
    r = v.presets[pid]
    return {"excludes": r.get("excludes", []), "pairs": r.get("excludesTogether") or [],
            "allergy": bool(r.get("allergy")), "adapt_ok": bool(r.get("adaptableAllowed"))}


def claims(v, dish):
    """The presets the dish passes with the opt-in off, read as approved (lint item 3)."""
    st = statuses(v, dict(dish, review={"status": "approved"}))
    return [p for p in v.preset_order if rule_passes(st, preset_rule(v, p), False)]


def resolve(words, typed):
    """Return (hit, text, peeled) for one custom entry: hit is None on a miss; text is the term or the peeled text;
    peeled lists the words peeled off, in order.

    A term that carries a preset is a hit only on the text before any peel."""
    synonyms, wrappers, _ = words
    text, peeled = fold(typed), []
    while True:
        hit = synonyms.get(text) if len(text) >= 2 else None
        if hit is not None and not (peeled and "preset" in hit):
            return hit, text, peeled
        step = peel(text, wrappers)
        if step is None:
            return None, text, peeled
        text = step[0]
        peeled.append(step[1])


def without_format(typed):
    """The entry as typed with every format character (general category Cf) removed: custom entries step 0."""
    return "".join(ch for ch in typed if unicodedata.category(ch) != "Cf")


def shown(typed):
    """The entry or part as typed, White_Space trimmed at both ends: what the miss notice quotes."""
    return typed.strip("".join(WHITE_SPACE))


def resolve_entry(words, typed):
    """Custom entries steps 0 to 3: [(shown, hit, text)], one item per result.

    Each part also peels the word separators as prefixes and suffixes. A part
    that folds to nothing or to a lone wrapper or separator word is dropped;
    with no part left the entry stays whole. A part is short when it misses
    with a peeled text under 3 scalars; each run of consecutive short parts
    is joined into one result, from its first part's start to its last
    part's end, and checked again without a cut. If any of these lookups
    peeled a wrapper word, or a dropped part was a lone wrapper word, no
    result hits a preset term: each such result is a miss on that term."""
    typed = without_format(typed)
    synonyms, wrappers, separators = words
    hit, text, _ = resolve(words, typed)
    if hit is None:
        seps = [s.strip(" ") for s in separators if s.startswith(" ")]
        peels = {"prefixes": wrappers["prefixes"] + seps, "suffixes": wrappers["suffixes"] + seps}
        lone = set(peels["prefixes"]) | {s.removeprefix("-") for s in peels["suffixes"]}
        wrapper_words = set(wrappers["prefixes"]) | set(wrappers["suffixes"])
        folds = [(a, b, fold(typed[a:b])) for a, b in split_parts(typed, separators)]
        spans = [(a, b) for a, b, f in folds if f and f not in lone]
        negated = any(f in {w.removeprefix("-") for w in wrapper_words} for _, _, f in folds)
        if spans:
            def check(a, b):
                nonlocal negated
                hit, text, peeled = resolve((synonyms, peels, separators), typed[a:b])
                negated = negated or not wrapper_words.isdisjoint(peeled)
                return shown(typed[a:b]), hit, text

            results = [check(a, b) for a, b in spans]
            short = [h is None and len(t) < 3 for _, h, t in results] + [False]
            out, run_start = [], None
            for n, (a, b) in enumerate(spans):
                if not short[n]:
                    out.append(results[n])
                    continue
                if run_start is None:
                    run_start = a
                if not short[n + 1]:
                    out.append(check(run_start, b))
                    run_start = None
            if negated:
                out = [(s, None, t) if h is not None and "preset" in h else (s, h, t) for s, h, t in out]
            return out
    return [(shown(typed), hit, text)]


def check_entry(texts, words, typed):
    """What Engine.checkEntry returns (custom entries step 7), as an entry-check row states it."""
    out = []
    for part, hit, text in resolve_entry(words, typed):
        if hit is not None:
            out.append({"part": part, "entryCheck": "recognised", "term": text})
        elif len(text) < 3:
            out.append({"part": part, "entryCheck": "rejected"})
        else:
            out.append({"part": part, "entryCheck": "notRecognised",
                        "notice": texts["customMiss"].replace("{entry}", part)})
    return {"parts": out}


def evaluate(v, texts, words, dish, session):
    """Return (result, problems) for one dish and session, as the table states it."""
    problems = []
    st = statuses(v, dish)
    opt_in = session["adaptableOptIn"]
    draft = not is_approved(dish)

    # Each active item has a label and a kind: preset or classes (both carry a
    # rule), ingredients, or miss.
    active, rejected = [], []
    for pid in session["presets"]:
        active.append({"label": pid, "kind": "preset", "preset": pid, "rule": preset_rule(v, pid)})
    for typed in session["custom"]:
        # Every part of an entry acts under the entry's own label.
        label, any_active = f"custom:{typed}", False
        for part, hit, text in resolve_entry(words, typed):
            if hit is None:
                if len(text) >= 3:
                    any_active = True
                    active.append({"label": label, "kind": "miss", "needle": text, "shown": part})
                continue
            any_active = True
            if "preset" in hit:
                active.append({"label": label, "kind": "preset", "preset": hit["preset"],
                               "rule": preset_rule(v, hit["preset"])})
            if hit.get("classes"):
                active.append({"label": label, "kind": "classes",
                               "rule": {"excludes": hit["classes"], "pairs": [], "allergy": True,
                                        "adapt_ok": False}})
            if hit.get("ingredients"):
                active.append({"label": label, "kind": "ingredients", "ids": hit["ingredients"]})
        if not any_active:
            rejected.append(typed)

    carried = dish["ingredients"] + dish["sometimes"]
    failed = []
    for item in active:
        if draft:
            ok = False
        elif item["kind"] in ("preset", "classes"):
            ok = rule_passes(st, item["rule"], opt_in)
        elif item["kind"] == "ingredients":
            ok = not any(i in carried for i in item["ids"])
        else:
            hay = [fold(dish["name"])] + [fold(a) for a in dish["aliases"]]
            hay += [fold(v.ing[i]["name"]) for i in carried if i in v.ing]
            ok = not any(item["needle"] in h for h in hay)
        if not ok and item["label"] not in failed:
            failed.append(item["label"])

    preset_labels = [p for p in v.preset_order if p in failed]
    failed_by = preset_labels + [f for f in failed if f.startswith("custom:")]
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
                    if n["text"] not in text_key:
                        problems.append(f"texts lacks the {pid} notice {n['text']!r}")
                    notices.append({"key": text_key.get(n["text"]), "from": pid, "class": n["class"]})
        named, excluded = set(), set()
        for item in active:
            if item["kind"] == "preset":
                named |= set(item["rule"]["excludes"])
                for a, b in item["rule"]["pairs"]:
                    named |= {a, b}
            if item["kind"] in ("preset", "classes"):
                excluded |= set(item["rule"]["excludes"])
        cross = v.close(dish["crossContact"])
        for c in v.classes:
            # An adaptable class the dish passed through the opt-in is judged
            # again after removal: crossContact when the dish names it there.
            rejudged = st[c] == "adaptable" and opt_in and c in cross
            if c in named and (st[c] == "crossContact" or rejudged):
                notices.append({"key": "crossContact", "class": c})
        for a in dish["adaptable"]:
            brought = v.brings(a["remove"]) if a["remove"] in v.ing else set()
            if any(st[c] == "adaptable" and c in excluded for c in brought):
                notices.append({"key": "adaptableNote", "remove": a["remove"], "text": a["note"]})
        quoted = []
        for item in active:
            if item["kind"] == "miss" and item["shown"] not in quoted:
                quoted.append(item["shown"])
        notices += [{"key": "customMiss", "entry": q, "text": texts["customMiss"].replace("{entry}", q)}
                    for q in quoted]

    disclosures = []
    disc_key = {t: k for k, t in texts.items() if k.startswith("disclosure.")}
    for pid in v.preset_order:
        if pid in active_presets:
            text = v.presets[pid]["disclosure"]
            if text not in disc_key:
                problems.append(f"texts lacks the {pid} disclosure {text!r}")
            elif disc_key[text] not in disclosures:
                disclosures.append(disc_key[text])
    if any(i["kind"] in ("classes", "ingredients", "miss") for i in active):
        disclosures.append("customDisclosure")

    result = {
        "passes": passes,
        "failedBy": failed_by,
        "statuses": {c: s for c, s in st.items() if s not in ("absent", "unknown")},
        "otherClasses": "unknown" if draft else "absent",
        "notices": notices,
        "disclosures": disclosures,
    }
    if rejected:
        result["customRejected"] = rejected
    return result, problems


def differences(want, got):
    """Keys where the table and the recompute differ, extra keys on either side included."""
    return [f"{k} table={json.dumps(want.get(k))} recompute={json.dumps(got.get(k))}"
            for k in sorted(set(want) | set(got)) if want.get(k) != got.get(k)]


def table_shape(table):
    """Faults that stop the run before any row is read."""
    if not isinstance(table, dict):
        return ["the table is not a JSON object"]
    return [f"top-level {key!r} missing or not a {kind.__name__}"
            for key, kind in TABLE_SHAPE.items() if not isinstance(table.get(key), kind)]


def main(argv):
    if len(argv) != 4:
        print(__doc__)
        return 2
    (table, e1), (enums, e2), (shipped, e3) = load(argv[1]), load(argv[2]), load(argv[3])
    faults = [e for e in (e1, e2, e3) if e]
    if not faults:
        faults = table_shape(table)
        if not isinstance(enums, dict) or "classImplies" not in enums:
            faults.append("enums.json lacks classImplies")
        if not isinstance(shipped, dict) or not isinstance(shipped.get("synonyms"), list):
            faults.append("synonyms.json has no synonyms list")
        else:
            if not string_lists_ok(shipped.get("wrappers"), ("prefixes", "suffixes")):
                faults.append("synonyms.json has no wrappers {prefixes, suffixes} as lists of strings")
            if not string_lists_ok(shipped, ("separators",)):
                faults.append("synonyms.json has no separators list of strings")
        if not faults and not string_lists_ok(table["wrappersFixture"], ("prefixes", "suffixes")):
            faults.append("wrappersFixture is not {prefixes, suffixes} as lists of strings")
        if not faults and not string_lists_ok(table, ("separatorsFixture",)):
            faults.append("separatorsFixture is not a list of strings")
    if faults:
        for f in faults:
            print("ERROR", f)
        return 1
    v = Vocab(enums, table["ingredientsFixture"])
    fixture_words = (table["synonymsFixture"], table["wrappersFixture"], table["separatorsFixture"])
    shipped_words = (shipped_synonyms(shipped), shipped["wrappers"], shipped["separators"])
    expected_to_differ = {d.get("row") for d in table["deliberateDifferences"].get("synonymRows", [])}
    problems, checked, both = [], 0, 0
    for n, row in enumerate(table["rows"]):
        rid = row.get("id") if isinstance(row, dict) else None
        rid = rid if isinstance(rid, str) else f"rows[{n}]"
        if isinstance(row, dict) and isinstance(row.get("entry"), str) and isinstance(row.get("expect"), dict):
            checked += 1
            both += 1
            for label, words in (("", fixture_words), ("with shipped synonyms.json, ", shipped_words)):
                got = check_entry(table["texts"], words, row["entry"])
                problems += [f"{rid}: {label}{d}" for d in differences(row["expect"], got)]
            continue
        if not (isinstance(row, dict) and isinstance(row.get("dish"), dict)
                and isinstance(row.get("expect"), dict)):
            problems.append(f"{rid}: needs a dish (or an entry) and an expect object")
            continue
        dish, want = {**table["dishDefaults"], **row["dish"]}, row["expect"]
        if "lint" in want:
            continue
        checked += 1
        if "load" in want:
            unknown = [i for i in dish["ingredients"] + dish["sometimes"] if i not in v.ing]
            if (want["load"] == "error") != bool(unknown):
                problems.append(f"{rid}: load table={want['load']} recompute unknown={unknown}")
            continue
        session = {**table["sessionDefaults"], **row.get("session", {})}
        got, notes = evaluate(v, table["texts"], fixture_words, dish, session)
        problems += [f"{rid}: {p}" for p in notes]
        problems += [f"{rid}: {d}" for d in differences(want, got)]
        if session["custom"]:
            both += 1
            with_shipped, notes = evaluate(v, table["texts"], shipped_words, dish, session)
            problems += [f"{rid}: {p}" for p in notes]
            differs = differences(want, with_shipped)
            if rid in expected_to_differ and not differs:
                problems.append(f"{rid}: listed in deliberateDifferences.synonymRows but agrees "
                                "with the shipped synonyms.json; drop the entry")
            elif rid not in expected_to_differ:
                problems += [f"{rid}: with shipped synonyms.json, {d}" for d in differs]
    for p in problems:
        print("MISMATCH", p)
    print(f"{checked} rows recomputed ({both} also with the shipped synonyms.json), "
          f"{len(problems)} mismatch(es)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

"""Check the shape of diet-truth-table.json and that every id it uses exists.

Usage:
    python -I -B validate_diet_truth_table.py TABLE ENUMS [INGREDIENTS] [--allow-missing-fields]

TABLE is diet-truth-table.json and ENUMS the catalogue's enums.json. The
script checks shape and vocabulary only; recompute_diet_truth_table.py checks
the expected results.

Ingredient ids and data come from the table's ingredientsFixture. INGREDIENTS,
the shipped ingredients.json, is optional: when given, each fixture record is
compared with the shipped one, and every difference is printed as a drift
warning, never an error. The spec owner refreshes the fixture when a spec
example changes (see diet-truth-table.README.md).

Rows tagged needsField depend on vocabulary fields the catalogue owner adds
(allergenClasses[].sentenceLabel, top-level classImplies, top-level
customDisclosure). A missing field is an error; --allow-missing-fields turns it
into a warning. The flag belongs to the catalogue merge: the PR that lands
these fields removes the flag and its use in CI.
"""

import json
import os
import re
import sys

STATUSES = {"contains", "mayContain", "adaptable", "crossContact", "absent", "unknown"}
ROW_KEYS = {"id", "area", "spec", "about", "dish", "session", "expect", "assumes",
            "lintInvalid", "openQuestion", "needsField", "unknownIdOnPurpose"}
DISH_KEYS = {"name", "aliases", "cuisines", "ingredients", "mayContain", "crossContact",
             "adaptable", "review", "claims"}
SESSION_KEYS = {"presets", "custom", "adaptableOptIn"}
FILTER_EXPECT_KEYS = {"passes", "failedBy", "statuses", "otherClasses", "notices",
                      "disclosures", "customRejected"}
LINT_CODES = {"unknown-ingredient", "claims", "may-and-cross", "field-repeats-derived",
              "remove-not-listed", "remove-base", "adaptable-pointless"}
SENTENCE_LABEL = "allergenClasses[].sentenceLabel"
CUSTOM_DISCLOSURE = "customDisclosure"
PARENTS = "classImplies"
FIELDS = {SENTENCE_LABEL, PARENTS, CUSTOM_DISCLOSURE}
DISCLOSURE_ORDER = ["disclosure.typical", "disclosure.soy_free", "disclosure.halal",
                    "disclosure.kosher", CUSTOM_DISCLOSURE]
NOTICE_GROUP = {"notice.animal_rennet": 0, "notice.kosher_alcohol": 0, "crossContact": 1,
                "adaptableNote": 2, "customMiss": 3}
TOP_KEYS = ("version", "derivedFrom", "statusValues", "dishDefaults", "sessionDefaults",
            "texts", "textsFromVocabulary", "specSections", "readings", "synonymsFixture",
            "ingredientsFixture", "rows", "decisions", "openQuestions")
INGREDIENT_FIELDS = ("name", "classes", "mayContain", "base")
ID_RE = re.compile(r"^[A-Z]{2}[0-9]{2}$")

errors = []
warnings = []


def err(where, msg):
    errors.append(f"{where}: {msg}")


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def check_ingredients_fixture(table, vocab):
    fixture = table["ingredientsFixture"]
    if list(fixture) != sorted(fixture):
        err("ingredientsFixture", "ids not sorted")
    for iid, rec in fixture.items():
        where = f"ingredientsFixture[{iid}]"
        if set(rec) - set(INGREDIENT_FIELDS) or not {"name", "classes"} <= set(rec):
            err(where, f"keys {sorted(rec)}; name and classes required, mayContain and base optional")
            continue
        if not isinstance(rec["name"], str) or not rec["name"]:
            err(where, "name must be a non-empty string")
        for field in ("classes", "mayContain"):
            for c in rec.get(field, []):
                if c not in vocab["classes"]:
                    err(where, f"{field} class {c!r} not in vocabulary")
        if "base" in rec and rec["base"] is not True:
            err(where, "base is true or absent")
    used, on_purpose = set(), set()
    for item in table["rows"] + table["decisions"] + table["openQuestions"]:
        holder = item if "dish" in item else item.get("case", {})
        used |= set(holder.get("dish", {}).get("ingredients", []))
        on_purpose |= set(holder.get("unknownIdOnPurpose", []))
    for entry in table["synonymsFixture"].values():
        used |= set(entry.get("ingredients", []))
    for iid in sorted(set(fixture) - used):
        err(f"ingredientsFixture[{iid}]", "no row, case or synonym uses it")
    for iid in sorted(set(fixture) & on_purpose):
        err(f"ingredientsFixture[{iid}]", "listed as unknownIdOnPurpose, so it must stay out")


def ingredient_drift(fixture, shipped_path):
    """Differences between the fixture and the shipped records. Warnings only."""
    shipped = {i["id"]: i for i in load(shipped_path)["ingredients"]}
    drift = []
    for iid, rec in fixture.items():
        if iid not in shipped:
            drift.append(f"{iid}: not in the shipped ingredients.json")
            continue
        for field in INGREDIENT_FIELDS:
            mine, theirs = rec.get(field), shipped[iid].get(field)
            if mine != theirs:
                drift.append(f"{iid}.{field}: fixture {json.dumps(mine)}, shipped {json.dumps(theirs)}")
    return drift


def check_dish(where, dish, vocab, allowed_unknown=()):
    if not isinstance(dish, dict):
        err(where, "dish is not an object")
        return
    for k in dish:
        if k not in DISH_KEYS:
            err(where, f"unknown dish key {k!r}")
    for ing in dish.get("ingredients", []):
        if ing not in vocab["ingredients"] and ing not in allowed_unknown:
            err(where, f"ingredient {ing!r} not in vocabulary")
    for field in ("mayContain", "crossContact"):
        for c in dish.get(field, []):
            if c not in vocab["classes"]:
                err(where, f"{field} class {c!r} not in vocabulary")
    for c in dish.get("cuisines", []):
        if c not in vocab["cuisines"]:
            err(where, f"cuisine {c!r} not in vocabulary")
    for p in dish.get("claims", []):
        if p not in vocab["presets"]:
            err(where, f"claim {p!r} not a preset")
    for a in dish.get("adaptable", []):
        if set(a) != {"remove", "note"}:
            err(where, f"adaptable entry keys {sorted(a)}")
        elif a["remove"] not in dish.get("ingredients", []):
            err(where, f"adaptable remove {a['remove']!r} not in the dish's ingredients")
    if dish.get("review", "approved") not in {"approved", "draft"}:
        err(where, f"review {dish.get('review')!r}")


def check_session(where, session, vocab):
    if not isinstance(session, dict):
        err(where, "session is not an object")
        return
    for k in session:
        if k not in SESSION_KEYS:
            err(where, f"unknown session key {k!r}")
    for p in session.get("presets", []):
        if p not in vocab["presets"]:
            err(where, f"preset {p!r} not in vocabulary")
    if not all(isinstance(c, str) for c in session.get("custom", [])):
        err(where, "custom entries must be strings")
    if not isinstance(session.get("adaptableOptIn", False), bool):
        err(where, "adaptableOptIn must be a boolean")


def check_notices(where, row, expect, session, vocab, texts, synonyms):
    if not expect["passes"]:
        err(where, "a failing row asserts no notices (use null)")
    dish = row["dish"]
    notes = {a["remove"]: a["note"] for a in dish.get("adaptable", [])}
    reachable = set(session.get("presets", []))
    for typed in session.get("custom", []):
        hit = synonyms.get(" ".join(typed.lower().split()))
        if hit and "preset" in hit:
            reachable.add(hit["preset"])
    order_keys = []
    for n in expect["notices"]:
        key = n.get("key")
        if key not in NOTICE_GROUP:
            err(where, f"unknown notice key {key!r}")
            continue
        if key == "crossContact":
            if set(n) != {"key", "class"}:
                err(where, "crossContact notice keys must be key and class")
            if expect["statuses"].get(n.get("class")) != "crossContact":
                err(where, f"crossContact notice for {n.get('class')!r} without that status")
            if SENTENCE_LABEL not in row.get("needsField", []):
                err(where, f"crossContact notice needs needsField {SENTENCE_LABEL}")
            order_keys.append((1, vocab["class_order"].index(n["class"])))
        elif key == "adaptableNote":
            if notes.get(n.get("remove")) != n.get("text"):
                err(where, "adaptableNote does not match a dish adaptable entry")
            order_keys.append((2, 0))
        elif key == "customMiss":
            if n.get("entry") not in [c.strip() for c in session.get("custom", [])]:
                err(where, "customMiss entry is not a trimmed session entry")
            elif n.get("text") != texts["customMiss"].replace("{entry}", n["entry"]):
                err(where, "customMiss text is wrong")
            order_keys.append((3, 0))
        else:
            if n.get("from") not in reachable:
                err(where, f"notice {key} from an inactive preset")
            if expect["statuses"].get(n.get("class")) is None:
                err(where, f"notice {key} for a class the row leaves absent")
            order_keys.append((0, vocab["presets"].index(n["from"])
                               if n.get("from") in vocab["presets"] else 0))
    if order_keys != sorted(order_keys):
        err(where, "notices out of order (restriction, cross-contact, adaptable, miss)")


def check_filter_row(where, row, vocab, texts, synonyms):
    expect = row["expect"]
    check_session(where, row.get("session", {}), vocab)
    if set(expect) - FILTER_EXPECT_KEYS or not (FILTER_EXPECT_KEYS - {"customRejected"}) <= set(expect):
        err(where, f"expect keys {sorted(expect)}")
        return
    session = row.get("session", {})
    if not isinstance(expect["passes"], bool):
        err(where, "passes must be a boolean")
    if expect["passes"] != (expect["failedBy"] == []):
        err(where, "passes and failedBy disagree")
    active = set(session.get("presets", [])) | {f"custom:{c}" for c in session.get("custom", [])}
    for f in expect["failedBy"]:
        if f not in active:
            err(where, f"failedBy {f!r} is not an active restriction or entry")
    fb_presets = [f for f in expect["failedBy"] if not f.startswith("custom:")]
    if fb_presets != [p for p in vocab["presets"] if p in fb_presets]:
        err(where, "failedBy presets not in preset order")
    if expect["failedBy"] != fb_presets + [f for f in expect["failedBy"] if f.startswith("custom:")]:
        err(where, "failedBy: presets first, then custom entries")
    for c, s in expect["statuses"].items():
        if c not in vocab["classes"]:
            err(where, f"status class {c!r} not in vocabulary")
        if s not in STATUSES - {"absent", "unknown"}:
            err(where, f"status {s!r} must be a non-default status")
    if expect["otherClasses"] not in {"absent", "unknown"}:
        err(where, "otherClasses must be absent or unknown")
    review = row["dish"].get("review", "approved")
    if (expect["otherClasses"] == "unknown") != (review == "draft"):
        err(where, "otherClasses must be unknown exactly for draft dishes")
    for c in expect.get("customRejected", []):
        if c not in session.get("custom", []):
            err(where, f"customRejected {c!r} is not a session entry")
    if expect["notices"] is not None:
        check_notices(where, row, expect, session, vocab, texts, synonyms)
    elif expect["passes"]:
        err(where, "a passing row must state its notices")
    for d in expect["disclosures"]:
        if d not in DISCLOSURE_ORDER:
            err(where, f"disclosure {d!r} unknown")
    if expect["disclosures"] != [k for k in DISCLOSURE_ORDER if k in expect["disclosures"]]:
        err(where, "disclosures out of order")
    if (CUSTOM_DISCLOSURE in expect["disclosures"]) != (CUSTOM_DISCLOSURE in row.get("needsField", [])):
        err(where, f"needsField {CUSTOM_DISCLOSURE} must match its use in disclosures")


def main(argv):
    allow_missing = "--allow-missing-fields" in argv
    args = [a for a in argv if a != "--allow-missing-fields"]
    if len(args) not in (3, 4):
        print(__doc__)
        return 2
    table = load(args[1])
    enums = load(args[2])

    vocab = {
        "classes": {c["id"] for c in enums["allergenClasses"]},
        "class_order": [c["id"] for c in enums["allergenClasses"]],
        "presets": [r["id"] for r in enums["restrictions"]],
        "cuisines": {c["id"] for c in enums["cuisines"]},
        "ingredients": set(table.get("ingredientsFixture", {})),
    }
    drift = ingredient_drift(table["ingredientsFixture"], args[3]) if len(args) == 4 else []
    texts = table["texts"]
    synonyms = table["synonymsFixture"]

    # Vocabulary fields the rows depend on.
    present = {
        SENTENCE_LABEL: all(isinstance(c.get("sentenceLabel"), str) and c["sentenceLabel"]
                            for c in enums["allergenClasses"]),
        PARENTS: isinstance(enums.get("classImplies"), dict)
        and all(child in vocab["classes"] and isinstance(parents, list)
                and all(p in vocab["classes"] and p != child for p in parents)
                for child, parents in enums["classImplies"].items()),
        CUSTOM_DISCLOSURE: isinstance(enums.get("customDisclosure"), str)
        and bool(enums["customDisclosure"]),
    }
    for field, ok in present.items():
        if not ok:
            msg = f"enums.json lacks {field}"
            if allow_missing:
                warnings.append(msg)
            else:
                err("vocabulary", msg)

    for key in TOP_KEYS:
        if key not in table:
            err("table", f"missing top-level key {key!r}")
    for key in table:
        if key not in TOP_KEYS:
            err("table", f"unknown top-level key {key!r}")
    if set(table["statusValues"]) != STATUSES:
        err("table", "statusValues differ from the six statuses")
    check_ingredients_fixture(table, vocab)

    by_id = {r["id"]: r for r in enums["restrictions"]}
    for pid, key in (("vegetarian", "disclosure.typical"), ("soy_free", "disclosure.soy_free"),
                     ("halal", "disclosure.halal"), ("kosher", "disclosure.kosher")):
        if by_id[pid]["disclosure"] != texts[key]:
            err("texts", f"{key} differs from enums.json {pid} disclosure")
    notice_texts = {n["text"] for r in enums["restrictions"] for n in r.get("notices", [])}
    for key in ("notice.animal_rennet", "notice.kosher_alcohol"):
        if texts[key] not in notice_texts:
            err("texts", f"{key} not found among enums.json notices")
    if texts["crossContact"] != enums.get("crossContactNotice"):
        err("texts", "crossContact differs from enums.json crossContactNotice")

    for word, entry in synonyms.items():
        where = f"synonymsFixture[{word}]"
        if word != " ".join(word.lower().split()):
            err(where, "key is not normalized")
        if len(word) < 2:
            err(where, "key is shorter than the 2-character lookup floor, so it can never match")
        for ing in entry.get("ingredients", []):
            if ing not in vocab["ingredients"]:
                err(where, f"ingredient {ing!r} not in vocabulary")
        classes = entry.get("classes", [])
        for c in classes:
            if c not in vocab["classes"]:
                err(where, f"class {c!r} not in vocabulary")
        if classes != [c for c in vocab["class_order"] if c in classes]:
            err(where, "classes not in class order")
        if "preset" in entry and entry["preset"] not in vocab["presets"]:
            err(where, f"preset {entry['preset']!r} not in vocabulary")
    if list(synonyms) != sorted(synonyms):
        err("synonymsFixture", "keys not sorted")

    readings = {r["id"] for r in table["readings"]}
    open_ids = [q["id"] for q in table["openQuestions"]]
    decision_ids = [d["id"] for d in table["decisions"]]

    seen = set()
    order = []
    for row in table["rows"]:
        rid = row.get("id", "?")
        where = f"row {rid}"
        if not ID_RE.match(rid):
            err(where, "id format")
        if rid in seen:
            err(where, "duplicate id")
        seen.add(rid)
        order.append(rid)
        for k in row:
            if k not in ROW_KEYS:
                err(where, f"unknown row key {k!r}")
        for k in ("area", "spec", "about", "dish", "expect"):
            if k not in row:
                err(where, f"missing {k!r}")
        for s in row.get("spec", []):
            if s not in table["specSections"]:
                err(where, f"spec key {s!r} not defined")
        for r in row.get("assumes", []):
            if r not in readings:
                err(where, f"reading {r!r} not defined")
        for code in row.get("lintInvalid", []):
            if code not in LINT_CODES:
                err(where, f"lint code {code!r} unknown")
        if "openQuestion" in row and row["openQuestion"] not in open_ids:
            err(where, f"openQuestion {row['openQuestion']!r} not listed")
        needs = row.get("needsField", [])
        if needs != sorted(set(needs)) or not set(needs) <= FIELDS:
            err(where, f"needsField {needs}")
        check_dish(where, row.get("dish"), vocab, row.get("unknownIdOnPurpose", ()))
        expect = row.get("expect", {})
        if "lint" in expect or "load" in expect:
            if "session" in row:
                err(where, "lint and load rows take no session")
            if "lint" in expect:
                if expect["lint"] not in {"error", "clean"} or set(expect) - {"lint", "rules"}:
                    err(where, "lint expect is {lint: error|clean, rules}")
                rules = expect.get("rules", [])
                if (expect["lint"] == "error") != bool(rules) or not set(rules) <= LINT_CODES:
                    err(where, "an error row lists its rules; a clean row lists none")
            elif expect != {"load": "error"}:
                err(where, "load expect is {load: error}")
            continue
        check_filter_row(where, row, vocab, texts, synonyms)

    for prev, cur in zip(order, order[1:]):
        if prev[:2] == cur[:2] and int(cur[2:]) != int(prev[2:]) + 1:
            err(f"row {cur}", f"not numbered after {prev}")
    prefixes = [rid[:2] for rid in order]
    blocks = [p for i, p in enumerate(prefixes) if i == 0 or prefixes[i - 1] != p]
    if len(set(blocks)) != len(blocks):
        err("rows", "an area prefix appears in two separate blocks")

    for name, ids in (("decisions", decision_ids), ("openQuestions", open_ids)):
        if len(set(ids)) != len(ids):
            err(name, "duplicate ids")
    for entry in table["decisions"] + table["openQuestions"]:
        where = f"{entry['id']}"
        for rid in entry.get("rows", []):
            if rid not in seen:
                err(where, f"row {rid!r} does not exist")
        case = entry.get("case", {})
        if "dish" in case:
            check_dish(where, case["dish"], vocab, case.get("unknownIdOnPurpose", ()))
        if "session" in case:
            check_session(where, case["session"], vocab)

    for w in warnings:
        print("WARNING", w)
    # Drift never fails the run: the rows test rules against the fixture.
    # On GitHub Actions each line becomes a warning annotation.
    prefix = ("::warning title=Diet truth table ingredient drift::"
              if os.environ.get("GITHUB_ACTIONS") == "true" else "DRIFT ")
    for d in drift:
        print(prefix + d)
    if drift:
        print(f"{len(drift)} difference(s) between ingredientsFixture and the shipped "
              "ingredients.json; the spec owner decides whether a spec example changes")
    if errors:
        for e in errors:
            print("ERROR", e)
        print(f"{len(errors)} error(s)")
        return 1
    counts = {}
    for rid in order:
        counts[rid[:2]] = counts.get(rid[:2], 0) + 1
    needing = {f: sum(f in r.get("needsField", []) for r in table["rows"]) for f in sorted(FIELDS)}
    print(f"OK: {len(order)} rows, {len(decision_ids)} decisions, {len(open_ids)} open questions")
    print(" ".join(f"{k}={v}" for k, v in counts.items()))
    print("rows waiting on a field: " + ", ".join(f"{k} {v}" for k, v in needing.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

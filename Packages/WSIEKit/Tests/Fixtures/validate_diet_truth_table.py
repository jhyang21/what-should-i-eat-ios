"""Check the shape of diet-truth-table.json and that every id it uses exists.

Usage:
    python -I -B validate_diet_truth_table.py TABLE ENUMS INGREDIENTS

TABLE is diet-truth-table.json. ENUMS and INGREDIENTS are the catalogue's
enums.json and ingredients.json. The script checks shape and vocabulary only.
It does not compute any expected result.
"""

import json
import re
import sys

STATUSES = {"contains", "mayContain", "adaptable", "crossContact", "absent", "unknown"}
ROW_KEYS = {"id", "area", "spec", "about", "dish", "session", "expect", "assumes",
            "lintMayReject", "disclosuresAmbiguous", "unknownIdOnPurpose"}
DISH_KEYS = {"name", "aliases", "cuisines", "ingredients", "mayContain", "crossContact",
             "adaptable", "review", "claims"}
SESSION_KEYS = {"presets", "custom", "adaptableOptIn"}
FILTER_EXPECT_KEYS = {"passes", "failedBy", "statuses", "otherClasses", "notices",
                      "noticesOrdered", "disclosures"}
ID_RE = re.compile(r"^[A-Z]{2}[0-9]{2}$")

errors = []


def err(where, msg):
    errors.append(f"{where}: {msg}")


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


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


def main(argv):
    if len(argv) != 4:
        print(__doc__)
        return 2
    table = load(argv[1])
    enums = load(argv[2])
    ingredients = load(argv[3])

    vocab = {
        "classes": {c["id"] for c in enums["allergenClasses"]},
        "presets": [r["id"] for r in enums["restrictions"]],
        "cuisines": {c["id"] for c in enums["cuisines"]},
        "ingredients": {i["id"] for i in ingredients["ingredients"]},
    }
    labels = {c["id"]: c["label"] for c in enums["allergenClasses"]}
    texts = table["texts"]

    for key in ("version", "derivedFrom", "statusValues", "dishDefaults", "sessionDefaults",
                "texts", "specSections", "readings", "synonymsFixture", "rows", "ambiguous"):
        if key not in table:
            err("table", f"missing top-level key {key!r}")
    if set(table["statusValues"]) != STATUSES:
        err("table", "statusValues differ from the six statuses")

    # Disclosure and notice texts must equal the vocabulary's texts.
    by_id = {r["id"]: r for r in enums["restrictions"]}
    for pid, key in (("vegetarian", "disclosure.typical"), ("soy_free", "disclosure.soy_free"),
                     ("halal", "disclosure.halal"), ("kosher", "disclosure.kosher")):
        if by_id[pid]["disclosure"] != texts[key]:
            err("texts", f"{key} differs from enums.json {pid} disclosure")
    notice_texts = {n["text"] for r in enums["restrictions"] for n in r.get("notices", [])}
    for key in ("notice.animal_rennet", "notice.kosher_alcohol"):
        if texts[key] not in notice_texts:
            err("texts", f"{key} not found among enums.json notices")

    readings = {r["id"] for r in table["readings"]}
    ambiguous_ids = [a["id"] for a in table["ambiguous"]]
    if ambiguous_ids != sorted(ambiguous_ids) or len(set(ambiguous_ids)) != len(ambiguous_ids):
        err("ambiguous", "ids not unique and in order")
    ambiguous = set(ambiguous_ids)

    for word, entry in table["synonymsFixture"].items():
        where = f"synonymsFixture[{word}]"
        if word != word.lower().strip():
            err(where, "key is not normalized")
        for ing in entry.get("ingredients", []):
            if ing not in vocab["ingredients"]:
                err(where, f"ingredient {ing!r} not in vocabulary")
        for c in entry.get("classes", []):
            if c not in vocab["classes"]:
                err(where, f"class {c!r} not in vocabulary")
        if "preset" in entry and entry["preset"] not in vocab["presets"]:
            err(where, f"preset {entry['preset']!r} not in vocabulary")
    if list(table["synonymsFixture"]) != sorted(table["synonymsFixture"]):
        err("synonymsFixture", "keys not sorted")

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
        for k in ("lintMayReject", "disclosuresAmbiguous"):
            if k in row and row[k] not in ambiguous:
                err(where, f"{k} {row[k]!r} not in ambiguous list")
        check_dish(where, row.get("dish"), vocab, row.get("unknownIdOnPurpose", ()))
        expect = row.get("expect", {})

        if "lint" in expect:
            if expect["lint"] not in {"error", "clean"}:
                err(where, "lint must be error or clean")
            if "session" in row:
                err(where, "lint rows take no session")
            continue

        check_session(where, row.get("session", {}), vocab)
        if set(expect) - FILTER_EXPECT_KEYS or not {"passes", "failedBy", "statuses",
                                                     "otherClasses", "notices",
                                                     "disclosures"} <= set(expect):
            err(where, f"expect keys {sorted(expect)}")
            continue
        if not isinstance(expect["passes"], bool):
            err(where, "passes must be a boolean")
        if expect["passes"] != (expect["failedBy"] == []):
            err(where, "passes and failedBy disagree")
        session = row.get("session", {})
        active = set(session.get("presets", [])) | {f"custom:{c}" for c in session.get("custom", [])}
        for f in expect["failedBy"]:
            if f not in active:
                err(where, f"failedBy {f!r} is not an active restriction or entry")
        fb_presets = [f for f in expect["failedBy"] if not f.startswith("custom:")]
        if fb_presets != [p for p in vocab["presets"] if p in fb_presets]:
            err(where, "failedBy presets not in preset order")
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
        if expect["notices"] is not None:
            if not expect["passes"]:
                err(where, "a failing row asserts no notices (use null)")
            for n in expect["notices"]:
                key = n.get("key")
                if key == "crossContact":
                    want = texts["crossContact"].replace("{class}", labels[n["class"]])
                    if n.get("text") != want:
                        err(where, f"crossContact text for {n['class']!r} is wrong")
                    if expect["statuses"].get(n["class"]) != "crossContact":
                        err(where, f"crossContact notice for {n['class']!r} without that status")
                elif key == "customMiss":
                    want = texts["customMiss"].replace("{entry}", n["entry"])
                    if n.get("text") != want or n["entry"] not in session.get("custom", []):
                        err(where, "customMiss notice text or entry is wrong")
                elif key in ("notice.animal_rennet", "notice.kosher_alcohol"):
                    if n.get("from") not in session.get("presets", []):
                        err(where, f"notice {key} from an inactive preset")
                    if expect["statuses"].get(n.get("class")) != "contains":
                        err(where, f"notice {key} without its class at contains")
                else:
                    err(where, f"unknown notice key {key!r}")
        if expect["disclosures"] is None:
            if "disclosuresAmbiguous" not in row:
                err(where, "null disclosures need disclosuresAmbiguous")
        else:
            order_keys = ["disclosure.typical", "disclosure.soy_free", "disclosure.halal",
                          "disclosure.kosher"]
            for d in expect["disclosures"]:
                if d not in order_keys:
                    err(where, f"disclosure {d!r} unknown")
            if expect["disclosures"] != [k for k in order_keys if k in expect["disclosures"]]:
                err(where, "disclosures out of preset order")

    # Rows must stay grouped by area prefix and numbered in order.
    for prev, cur in zip(order, order[1:]):
        if prev[:2] == cur[:2] and int(cur[2:]) != int(prev[2:]) + 1:
            err(f"row {cur}", f"not numbered after {prev}")
    prefixes = [rid[:2] for rid in order]
    if len({p for p in prefixes}) != len([p for i, p in enumerate(prefixes)
                                          if i == 0 or prefixes[i - 1] != p]):
        err("rows", "an area prefix appears in two separate blocks")

    for amb in table["ambiguous"]:
        case = amb.get("case", {})
        if "dish" in case:
            check_dish(f"ambiguous {amb['id']}", case["dish"], vocab,
                       case.get("unknownIdOnPurpose", ()))
        if "session" in case:
            check_session(f"ambiguous {amb['id']}", case["session"], vocab)

    if errors:
        for e in errors:
            print("ERROR", e)
        print(f"{len(errors)} error(s)")
        return 1
    counts = {}
    for rid in order:
        counts[rid[:2]] = counts.get(rid[:2], 0) + 1
    print(f"OK: {len(order)} rows, {len(table['ambiguous'])} ambiguous cases")
    print(" ".join(f"{k}={v}" for k, v in counts.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

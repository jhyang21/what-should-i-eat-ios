"""Readable reasons, from templates only.

A reason cites the card the user picked that is closest to the shown dish
in the view the session leans on, and states only what is true of both
dishes: the shared cuisine, the shared format, shared ingredients, or
attribute words that hold for both (value >= 3 for a "high" word, <= 1 for
a "low" word). With no picks it falls back to the context.
"""

HIGH = {"temp": "warm", "spice": "spicy", "rich": "rich", "fresh": "fresh", "comfort": "comforting",
        "speed": "quick"}
LOW = {"temp": "cool", "spice": "mild", "rich": "light"}
FORMAT_WORDS = {"bowl": "A bowl", "noodles": "Noodles", "noodle_soup": "Noodle soup", "soup": "Soup",
                "rice": "Rice", "handheld": "Something handheld", "plate": "A full plate", "salad": "A salad",
                "bread": "Bread", "shareable": "Something to share", "pastry": "Something sweet",
                "drink": "A drink"}
SLOT_WORDS = {"breakfast": "breakfast", "brunch": "brunch", "lunch": "lunch", "afternoon": "the afternoon",
              "dinner": "dinner", "late": "a late bite"}


def _attr_words(a, b):
    out = []
    for k, w in HIGH.items():
        if a["attr"].get(k, 0) >= 3 and b["attr"].get(k, 0) >= 3:
            out.append(w)
    for k, w in LOW.items():
        if a["attr"].get(k, 0) <= 1 and b["attr"].get(k, 0) <= 1:
            out.append(w)
    return out


def _join(words):
    return words[0] if len(words) == 1 else f"{words[0]} and {words[1]}"


def _cap(s):
    return s[:1].upper() + s[1:]


def reason(d, view, picked, cat, ingredient_names, idf, slot):
    """`d`: the dish shown. `view`: the view the posterior leans on.
    `picked`: catalogue dishes the user chose on cards, most similar first."""
    if not picked:
        return f"Popular for {SLOT_WORDS.get(slot, 'right now')}."
    if picked[0]["id"] == d["id"]:
        return "You picked it."
    p = picked[0]
    like = f"like the {p['name']} you picked"
    shared_c = [c for c in d["cuisines"] if c in p["cuisines"]]
    if view == "cuisine" and shared_c:
        return f"{cat.cuisine_label[shared_c[0]]}, {like}."
    if view == "form" and d["format"] == p["format"]:
        return f"{FORMAT_WORDS.get(d['format'], 'Same kind of dish')}, {like}."
    if view == "whole" and d["format"] == p["format"] and shared_c:
        return f"{FORMAT_WORDS.get(d['format'], 'Same kind of dish')}, {like}."
    if view in ("ingredients", "words"):
        shared = sorted(set(d["ingredients"]) & set(p["ingredients"]), key=lambda i: (-idf.get(i, 0), i))
        if len(shared) >= 2:
            names = [ingredient_names.get(i, i.replace("_", " ")).lower() for i in shared[:2]]
            return f"{_cap(_join(names))}, {like}."
    words = _attr_words(d, p)
    if words:
        return f"{_cap(_join(words[:2]))}, {like}."
    if shared_c:
        return f"{cat.cuisine_label[shared_c[0]]}, {like}."
    if d["format"] == p["format"]:
        return f"{FORMAT_WORDS.get(d['format'], 'Same kind of dish')}, {like}."
    return f"Close to the {p['name']} you picked."

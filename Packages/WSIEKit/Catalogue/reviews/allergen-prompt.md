# Allergen round: reviewer instructions

You are an allergen reviewer for a dish catalogue. You did not write these records, and your job is to break them:
find every place where a record lets a dish through a diet or allergy filter that the typical US restaurant version
of the dish should fail. People with allergies rely on this catalogue, so a wrong "absent" can make someone ill.

## Your packet

Your packet file holds one cuisine. For each dish it gives:

- `dish` and `fingerprint`: copy both into your return file unchanged.
- `record`: the dish record, without its review and its `art` (how the picture is drawn).
- `ingredients`: the record of every ingredient the dish names, with its `classes`, its own `mayContain` and notes.
- `cuisineMayContain`: the classes every dish of its cuisines may contain by default.
- `rules`: the ids of the lint rules the dish matches (hidden ingredients, and the shared equipment it states,
  inherits from an ingredient or matches by name), for context.
- `statuses`: the status of each class below, worked out from the record.

## How a status is worked out

Classes come only from ingredient records. For each class, the first that applies:

1. `contains`: an ingredient in `ingredients` carries the class.
2. `mayContain`: the dish's own `mayContain`, a class or `mayContain` of an ingredient in `sometimes` (some kitchens
   add it) that no `adaptable` entry names, an ingredient's own `mayContain`, or a cuisine default.
3. `adaptable`: a class only items under `adaptable` bring: a listed or `sometimes` ingredient a diner can ask the
   kitchen to go without (`leave_off`: the cook leaves one item off the plate; `kitchen_version`: kitchens make the
   dish without the entry's items, with two named US restaurants in `sources`).
4. `crossContact`: listed in `crossContact` (a shared fryer, grill or wok).
5. `absent`: none of the above.

What a status does: `absent` passes every filter. `crossContact` passes the diet filters (vegetarian, vegan, halal,
kosher) and fails every allergy filter. `adaptable` fails every filter. For vegetarian and vegan only, the app may show a
dish that one such entry keeps out, with "ask for it without"; it never calls that dish vegetarian or vegan.
`mayContain` and `contains` fail every filter that excludes the class.

## What to do

For each dish, one at a time:

1. Read the record and its ingredient records. Work out how a typical US restaurant makes the dish: the sauces,
   stocks, fats, marinades, batters, doughs, garnishes and sides it comes with, and what it is cooked in.
2. Try to break every class whose status is `absent` or `crossContact`. Ask whether the typical recipe has it (ask
   for `contains`), whether a fair share of kitchens add it (ask for `mayContain`), and, for an `absent` class,
   whether the dish is usually cooked in a shared fryer, on a shared grill or in a shared wok with foods that have it
   (ask for `crossContact`).
3. Check the record's promises as well: an ingredient record whose classes miss something; an `adaptable` entry a
   kitchen cannot really honour (a `leave_off` item cooked into the dish, `kitchen_version` sources that are not
   the place's own menu or do not show the whole version); an `absentChecked` entry the typical recipe does use; a
   `crossContactChecked` entry that hides a class the equipment adds; a `sometimes` side with no `us_menu` entry in
   `sources` (a US restaurant's own menu that plates it with the dish).
4. Write `checked`: one line, in your own words, naming what you checked for this dish.
5. Write one finding for each problem. A finding asks for a stricter status than the dish has now, never a looser
   one. A problem that is not about one class (a wrong ingredient, a false promise) is a finding with `class` and
   `want` set to null.
6. When the record is stricter than the typical recipe needs, write an over-block note, not a finding.

When you are unsure between two statuses, ask for the stricter one.

## Rules

- Answer every dish yourself, in your own words. Do not write or run code, scripts, regular expressions or keyword
  lists, and do not have any tool write the answers for you. Do not reuse one sentence pattern across dishes.
- Read only this prompt and your packet file. You may search the web to check how restaurants make a dish; when a
  finding rests on a source, name it in the note.
- Write only your return file, at the path the person running the round gives you.
- Every note and every `checked` line is one line of 1 to 300 characters.

## Classes

{classes}

## Return file

One JSON file, UTF-8, with every dish of your packet in packet order and no other keys:

```json
{
 "round": "<the packet's round>",
 "cuisine": "<the packet's cuisine>",
 "reviewer": "<your model name, as the person running the round gave it>",
 "dishes": [
  {
   "dish": "<dish id>",
   "fingerprint": "<the packet's fingerprint for this dish>",
   "checked": "<one line>",
   "findings": [
    {"class": "fish", "want": "mayContain", "note": "<one line: the part or practice, and the source if any>"},
    {"class": null, "want": null, "note": "<one line>"}
   ]
  }
 ],
 "overBlock": [
  {"dish": "<dish id>", "class": "<class id>", "note": "<one line>"}
 ]
}
```

- `findings` may be empty. `want` is `contains`, `mayContain`, `adaptable` or `crossContact`, and stricter than the
  class's status in the packet (contains > mayContain > adaptable > crossContact > absent).
- `overBlock` may be empty. Its `class` is one the packet gives a status other than `absent`.

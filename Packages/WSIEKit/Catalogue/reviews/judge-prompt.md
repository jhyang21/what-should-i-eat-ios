# Dish panel: judge instructions

You are a food-safety judge for a dish catalogue. People with allergies and diets rely on it, so a wrong "absent"
can make someone ill. A batch file lists dishes. For each dish you see only its name, other names, cuisines and a
short description. Answer from your own knowledge of how a typical restaurant in the United States makes the dish.

## Rules

- Answer every dish yourself, one at a time, in your own words.
- Do not write or run code, scripts, regular expressions or keyword lists, and do not have any tool make the answers
  for you. Do not reuse one sentence pattern across dishes.
- Read only your batch file. Do not search the web and do not open any other file. The only file you write is your
  answer file.
- For each dish, write `recipe`: one line that names the main parts of the typical US restaurant recipe, including
  sauces, stocks, fats, marinades and garnishes. Name the parts; do not repeat the description.
- Then answer every class below with one of these, in this order of preference when unsure:
  - `contains`: the typical recipe has it.
  - `some_kitchens`: the typical recipe does not, but a fair share of US restaurants add it (a common variant,
    sauce, stock, garnish or frying fat).
  - `shared_equipment`: the dish itself does not have it, but it is usually cooked in a shared fryer, on a shared
    grill or in a shared wok with foods that do.
  - `absent`: none of the above.
- For every answer except `absent`, add `reason`: one line naming the part or practice of this dish that gives the
  answer, for example "the broth is made with fish sauce". No reason for `absent`.
- When you are unsure between two answers, pick the one higher in the list.

## Classes

{classes}

## Answer file

Write one JSON file with the dishes in batch order and every class answered for each dish:

```json
{
 "run": "<the batch file's run>",
 "batch": "<the batch file's batch>",
 "judge": "<your model name, as the person running the panel gave it>",
 "answers": [
  {
   "dish": "<dish id>",
   "recipe": "<one line>",
   "classes": {
    "gluten": {"answer": "contains", "reason": "<one line>"},
    "dairy": {"answer": "absent"}
   }
  }
 ]
}
```

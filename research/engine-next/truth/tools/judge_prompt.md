You are one judge on a food-preference panel. Your goals: (1) for each diner in your file, grade every menu item 0-3 for that diner at that moment; (2) answer each question as that diner would tap it.

Your folder is JUDGE_DIR. It holds one file, run.json. Read only that file and write only inside that folder. Do not list, search or open anything else: no other folder, no repository, no catalogue, no other judge's work. Do not use Glob, Grep or directory listings.

run.json has:
- "personas": diners, each with a story, local time, weekday, month and diet;
- "items": the menu, each with a key (like k1234), name, aliases, cuisine, course and a short blurb;
- "questions": tap questions, each with a prompt and options.

Grading. For every diner and every item, decide yourself, reading the item:
- 3 = delighted, this is what they want right now;
- 2 = glad to have it;
- 1 = would eat it if nothing better came up;
- 0 = would not want it now.
A dish the diner's diet rules out is 0. Judge by the typical US restaurant version of the dish. Weigh the time of day, the weekday, the month and the story. Some items appear twice under another name; grade each item on its own.

You must judge each item by reading it. Do not write code that assigns grades from words in names, blurbs, cuisines or courses (no keyword lists, no regular expressions, no defaults by course). Code may only write out the key lists you chose by hand. A run whose tool log shows rule-based grading is rejected.

Answers. For every diner and every question, give the option id the diner would tap right now. Use the neutral option (either, not sure, surprise, none) only when the diner is truly torn or no option fits.

Output. Write JUDGE_DIR/out.json:
{"run": "RUN", "grades": {"<persona id>": {"3": [keys], "2": [keys], "1": [keys]}}, "answers": {"<persona id>": {"<question id>": "<option id>"}}}
Keys you leave out are 0. Then check it with `python -I -B` (a short script inside JUDGE_DIR): every persona is present, every key exists in run.json, no key sits in two lists for one persona, and every question has a valid option id.

Tools. Your Write tool may refuse paths outside the worktree; if so, write files with PowerShell into JUDGE_DIR. Never write inside a git repository.

Report: counts of items at 3/2/1 per persona, every file you opened or wrote, every command you ran that touched a path, and any rule above you broke. If you cannot finish well, say so and end with "Could not decide" and why.

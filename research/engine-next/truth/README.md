# truth/ — the open dev truth

Engines never read this folder: `bench/truth.py` refuses to load inside the
engine host, and the host's audit hook refuses to open any file here.
The test set has the same files and lives in a private folder outside the
repo (`heldout/README.md`).

| File | What | Who made it, from what |
|---|---|---|
| `personas.json` | 50 dev personas: story, local time, weekday, month, diet, kind, and the author's own `acceptable` and `best` lists | An independent rater (a language model) that read only the menu view: name, aliases, cuisine, course, blurb. No attribute values, engine code or dish files (`author_note` in the file). |
| `grades.json` | Per judge (opus, sonnet), per persona, a 0-3 grade for every dish | The judge panel, blind to attributes, in shuffled batches with opaque keys and hidden repeat items (`tools/judge_runs.py`, `tools/judge_prompt.md`, PREREGISTRATION section L). Only runs that passed the method audit (`tools/audit_judge.py`) and the self-consistency floor are in. |
| `answers.json` | Per judge, per persona, the option tapped on each bank question | The same judge runs. |
| `attributes/<judge>.json` | Eight 0-4 scales per dish | One rater per model, from name, cuisine, course, aliases and blurb only (`rater_note` in the file). |
| `answer_noise.json` | How often a stated answer differs from the one the grades imply | `tools/calibrate_answers.py`, on this set alone. |
| `control_personas.json` | Four control personas in every judge's batch 00 | Written to check the judges; never graded into the truth, never split. |

## The split (PREREGISTRATION amendment 5)

`tools/split_truth.py`: within each persona kind (craving, open, mood,
constraint), order the personas by SHA-256 of `engine-next-split/` and the
id; the first third, rounded, go to the test set. 74 personas give 50 dev
and 24 test. Two personas (batch 19) have no accepted judge run, so the
population skips them: 49 dev and 23 test are in use.

## Rebuild

From the private folder's collected label set (`judge_runs.py collect`):

    python -I -B truth/tools/split_truth.py PERSONAS.json COLLECT_DIR ATTR_DIR truth PRIVATE_DIR/test
    python -I -B truth/tools/calibrate_answers.py truth
    python -I -B truth/tools/calibrate_answers.py PRIVATE_DIR/test

Repeat behaviour (staples, routines, tolerance; PREREGISTRATION 8.3) comes
from `tools/repeat_truth.py` and `tools/repeat_prompt.md`, written to
`repeat.json` in each set once the rating runs pass their audit.

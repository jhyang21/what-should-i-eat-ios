"""The harness time model. Engines never set or see these numbers.

A question costs: tap + reading + choosing.
- tap: a fixed cost per screen (look, reach, tap).
- reading: seconds per word of the prompt and of every option label (dish
  options are read as their dish names).
- choosing: Hick-Hyman, b * log2(n + 1) over the n options a person must
  weigh. A rank answer needs n - 1 such choices.
A slate costs reading its four names and reasons; a refinement costs a tap
plus reading the new slate. Every dish shown anywhere (a picture in a
question, a slate, a refined slate) is read by name at the word rate, the
same for every engine (PREREGISTRATION.md section 7).

Three models (fast, middle, slow readers) run in every verdict; a ranking
that flips between them is reported as "depends on real timing".

Sources for the middle model, and why the others bracket it:
- reading: adults read silent English at about 238 words a minute
  (Brysbaert 2019, J. Memory and Language 109), so 0.25 s a word.
  Fast 0.18 s (330 wpm), slow 0.40 s (150 wpm, a distracted phone reader).
- choosing: Hick-Hyman slopes run 0.15-0.2 s a bit for plain stimuli; a
  preference choice ("which would I like?") is slower, so the slope is set
  to 0.6 s a bit (fast 0.3, slow 1.0). This is the least known number here.
- tap: 0.8 / 1.2 / 2.0 s, the time to find and press a large target after
  deciding (Fitts-law movement on a phone is under 0.5 s; the rest is
  looking).
Owner: the harness owner. Removal condition: replace all three models with
the medians and spread measured in the five-person test or beta events
`question_shown`/`answered` (VALIDITY.md), then keep fast/slow as the 20th
and 80th percentiles.
"""
import math
import re

NEUTRAL_ROLES = ("either", "not_sure", "none", "surprise")

TIME_MODELS = {
    "fast":   {"tap": 0.8, "word": 0.18, "bit": 0.3, "refine_tap": 0.8},
    "middle": {"tap": 1.2, "word": 0.25, "bit": 0.6, "refine_tap": 1.2},
    "slow":   {"tap": 2.0, "word": 0.40, "bit": 1.0, "refine_tap": 2.0},
}
DEFAULT_MODEL = "middle"

_WORD = re.compile(r"[A-Za-z0-9À-ɏ']+")


def words(text):
    return len(_WORD.findall(text or ""))


def option_text(option, dish_names):
    """What a person reads for one option: its label, or the dish names it shows."""
    if option.match and set(option.match) == {"dishes"}:
        return " ".join(dish_names.get(i, i) for i in option.match["dishes"])
    return option.label


def question_seconds(question, dish_names, model=DEFAULT_MODEL):
    m = TIME_MODELS[model]
    texts = [question.prompt] + [option_text(o, dish_names) for o in question.options]
    reading = m["word"] * sum(words(t) for t in texts)
    weighed = sum(1 for o in question.options if o.role not in NEUTRAL_ROLES)
    if question.kind == "ternary":
        weighed = 2                     # yes or no
    choices = max(1, weighed - 1) if question.kind == "rank" else 1
    choosing = choices * m["bit"] * math.log2(weighed + 1)
    return m["tap"] + reading + choosing


def slate_seconds(recommendation, dish_names, model=DEFAULT_MODEL):
    m = TIME_MODELS[model]
    picks = (recommendation.primary,) + tuple(recommendation.alternatives)
    text = " ".join(dish_names.get(p.dish_id, p.dish_id) + " " + (p.reason or "") for p in picks)
    return m["word"] * words(text) + m["bit"] * math.log2(len(picks) + 1)


def refine_seconds(model=DEFAULT_MODEL):
    return TIME_MODELS[model]["refine_tap"]

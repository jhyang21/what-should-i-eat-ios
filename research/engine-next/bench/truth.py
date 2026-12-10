"""The truth view and the judge view. Only simulated users and the scorer read this.

Engines never import this module: it refuses to load inside the engine host
(WSIE_ENGINE_HOST is set there), and the host's audit hook refuses to open
any file under truth/ or the private folder.

A truth set has four parts, all made without the catalogue's attribute values
(see truth/README.md for who made each and from what):
- personas: story, local time, weekday, month, diet, kind.
- grades: per judge, per persona, a 0-3 grade for every dish (judge view).
- answers: per judge, per persona, the option each persona taps on each bank
  question (answer tables).
- attributes: per rater, eight 0-4 scales for every dish (rated blind).
- answer_noise: how often a stated answer differs from the one the grades
  imply, measured on the bank questions (truth/tools/calibrate_answers.py).

The dev set lives in truth/ (open). The test set lives in the private folder
outside the repo (heldout/README.md); `load_truth(directory)` reads either.
"""
import json
import os

if os.environ.get("WSIE_ENGINE_HOST"):
    raise ImportError("bench.truth is not available to engines")

HERE = os.path.dirname(os.path.abspath(__file__))
DEV_DIR = os.path.join(os.path.dirname(HERE), "truth")
ATTR_ORDER = ("temp", "spice", "rich", "fresh", "familiar", "speed", "comfort", "price")


class Truth:
    def __init__(self, personas, grades, answers, attributes, dish_ids, source, answer_noise=None):
        self.answer_noise = answer_noise  # stated-answer noise from the bank (bench.users.calibrate_answer_noise)
        self.personas = {p["id"]: p for p in personas}
        self.grades = grades            # judge -> persona -> list[float] over dish_ids
        self.answers = answers          # judge -> persona -> {question id: option id}
        self.attributes = attributes    # rater -> dish id -> {attr: value}
        self.dish_ids = dish_ids
        self.index = {d: i for i, d in enumerate(dish_ids)}
        self.source = source

    @property
    def judges(self):
        return sorted(j for j in self.grades if self.grades[j])

    @property
    def raters(self):
        return sorted(self.attributes)

    def judges_for(self, persona_id):
        return [j for j in self.judges if persona_id in self.grades[j]]


def _read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def load_truth(directory=DEV_DIR):
    personas = _read(os.path.join(directory, "personas.json"))["personas"]
    g = _read(os.path.join(directory, "grades.json"))
    answers = _read(os.path.join(directory, "answers.json"))
    attributes = {}
    adir = os.path.join(directory, "attributes")
    for fn in sorted(os.listdir(adir)):
        if fn.endswith(".json"):
            raw = _read(os.path.join(adir, fn))
            order = raw.get("order", list(ATTR_ORDER))
            attributes[fn[:-5]] = {d: dict(zip(order, v)) for d, v in raw["ratings"].items()}
    keep = {p["id"] for p in personas}
    grades = {j: {p: v for p, v in per.items() if p in keep} for j, per in g["grades"].items()}
    answers = {j: {p: v for p, v in per.items() if p in keep} for j, per in answers.items()}
    noise_path = os.path.join(directory, "answer_noise.json")
    noise = _read(noise_path) if os.path.exists(noise_path) else None   # absent only while calibrating
    return Truth(personas, grades, answers, attributes, g["dish_ids"], directory, noise)

"""Measure stated-answer noise on the bank questions and write answer_noise.json.

    python -I -B truth/tools/calibrate_answers.py <truth dir>

A persona's bank answers come from its judge's answer table (what it says).
Any other question is answered from its grades (what it would choose). This
tool measures how often the two disagree on the bank questions, so that
computed answers carry the same disagreement (bench.users.User._stated).
Run it on each truth set after its grades and answers change; the dev and
test sets are measured separately.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))

from bench.catalogue import load_catalogue  # noqa: E402
from bench.diet import AllowedCache  # noqa: E402
from bench.truth import load_truth  # noqa: E402
from bench.users import calibrate_answer_noise  # noqa: E402


def main(directory):
    cat = load_catalogue()
    truth = load_truth(directory)
    out = calibrate_answer_noise(cat, truth, AllowedCache(cat))
    out["note"] = ("flip = share of (judge, persona, bank question) where the stated tap differs from the "
                   "tap the grades imply; neutral_share = share of those where the stated tap is neutral; "
                   "flip_low = share of (persona, bank question) where two judges tap differently "
                   "(sensitivity row)")
    with open(os.path.join(directory, "answer_noise.json"), "w", encoding="utf-8") as f:
        json.dump(out, f, indent=1, sort_keys=True)
        f.write("\n")
    print(json.dumps(out))


if __name__ == "__main__":
    main(sys.argv[1])

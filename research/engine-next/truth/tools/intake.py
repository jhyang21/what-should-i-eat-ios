"""Take in one finished judge run: audit its method, then copy its output.

    python -I -B truth/tools/intake.py [--repeat] JUDGE_ROOT TRANSCRIPT_DIR PRIVATE_DIR RUN=AGENT_ID [RUN=AGENT_ID ...]

For each run: audit JUDGE_ROOT/RUN against TRANSCRIPT_DIR/agent-AGENT_ID.jsonl
(the result goes to PRIVATE_DIR/labels/audit/RUN.json), then copy
JUDGE_ROOT/RUN/out.json to PRIVATE_DIR/labels/out/RUN.json. The copy happens
whether or not the audit passes; `collect` refuses runs that failed it, and
the report counts them. With --repeat the run is a repeat rating
(truth/tools/repeat_truth.py): its files live under PRIVATE_DIR/repeat/labels,
the judge may only read (any other tool fails the audit), and its answer is
the last ```json block of its final report, which intake writes straight to
PRIVATE_DIR/repeat/labels/out/RUN.json (a re-intake overwrites it; no answer
removes it, so a stale answer never survives).
"""
import json
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from audit_judge import (REPEAT_FIELDS, REPEAT_TOOLS, REPEAT_WRITES, audit, handback_json,  # noqa: E402
                         handback_message)


def main(judge_root, transcripts, private, pairs, repeat=False):
    rule = {"writes": REPEAT_WRITES, "fields": REPEAT_FIELDS, "only_tools": REPEAT_TOOLS} if repeat else {}
    if repeat:
        private = os.path.join(private, "repeat")
    for pair in pairs:
        run, agent = pair.split("=")
        folder = os.path.join(judge_root, run)
        transcript = os.path.join(transcripts, f"agent-{agent}.jsonl")
        res = audit(transcript, folder, **rule)
        res["run"], res["agent"] = run, agent
        os.makedirs(os.path.join(private, "labels", "out"), exist_ok=True)
        dest = os.path.join(private, "labels", "out", run + ".json")
        if repeat:                              # repeat judges return their answer, never write
            answer = handback_json(transcript)
            res["could_not_decide"] = "could not decide" in handback_message(transcript).casefold()
            if answer is None:
                if os.path.exists(dest):
                    os.remove(dest)
            else:
                with open(dest, "w", encoding="utf-8") as f:
                    json.dump(answer, f, indent=1)
        elif os.path.exists(os.path.join(folder, "out.json")):
            shutil.copyfile(os.path.join(folder, "out.json"), dest)
        os.makedirs(os.path.join(private, "labels", "audit"), exist_ok=True)
        with open(os.path.join(private, "labels", "audit", run + ".json"), "w", encoding="utf-8") as f:
            json.dump(res, f, indent=1)
        print(run, "PASS" if res["pass"] else "FAIL", "out" if os.path.exists(dest) else "NO OUTPUT", res["why"][:4])


if __name__ == "__main__":
    rep = sys.argv[1] == "--repeat"
    a = sys.argv[2:] if rep else sys.argv[1:]
    main(a[0], a[1], a[2], a[3:], repeat=rep)

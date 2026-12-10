"""Take in one finished judge run: audit its method, then copy its output.

    python -I -B truth/tools/intake.py JUDGE_ROOT TRANSCRIPT_DIR PRIVATE_DIR RUN=AGENT_ID [RUN=AGENT_ID ...]

For each run: audit JUDGE_ROOT/RUN against TRANSCRIPT_DIR/agent-AGENT_ID.jsonl
(the result goes to PRIVATE_DIR/labels/audit/RUN.json), then copy
JUDGE_ROOT/RUN/out.json to PRIVATE_DIR/labels/out/RUN.json. The copy happens
whether or not the audit passes; `collect` refuses runs that failed it, and
the report counts them.
"""
import json
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from audit_judge import audit  # noqa: E402


def main(judge_root, transcripts, private, pairs):
    for pair in pairs:
        run, agent = pair.split("=")
        folder = os.path.join(judge_root, run)
        res = audit(os.path.join(transcripts, f"agent-{agent}.jsonl"), folder)
        res["run"], res["agent"] = run, agent
        os.makedirs(os.path.join(private, "labels", "audit"), exist_ok=True)
        with open(os.path.join(private, "labels", "audit", run + ".json"), "w", encoding="utf-8") as f:
            json.dump(res, f, indent=1)
        out = os.path.join(folder, "out.json")
        if os.path.exists(out):
            shutil.copyfile(out, os.path.join(private, "labels", "out", run + ".json"))
        print(run, "PASS" if res["pass"] else "FAIL", "out" if os.path.exists(out) else "NO OUTPUT", res["why"][:4])


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:])

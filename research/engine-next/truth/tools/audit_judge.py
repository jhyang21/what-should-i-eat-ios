"""Method audit of one judge run, from the judge agent's tool-call log.

    python -I -B truth/tools/audit_judge.py TRANSCRIPT.jsonl JUDGE_DIR RUN PRIVATE_DIR [ALSO_ALLOWED ...]

A run passes only if:
1. Every path the agent named (in a read, write, edit or shell command) is
   inside its own judge folder (or an ALSO_ALLOWED path), and it used no
   search or listing tool outside that folder.
2. No script that writes grades also reads a dish's name, aliases, cuisine,
   course or blurb, or uses regular expressions or lower-casing. Grades
   must be key lists the judge chose while reading; a script may only write
   them out. (A script that prints items for reading is allowed.)
3. For a repeat rating (intake.py --repeat), the agent used no tool but
   Read; its answer comes from its final report (`handback_json`).
The result goes to PRIVATE_DIR/labels/audit/RUN.json; this command line
audits grading runs only, so audit repeat runs through intake.py --repeat. `collect` accepts no
run without a passing audit. Rule frozen in PREREGISTRATION.md section L.
"""
import json
import os
import re
import sys

PATH = re.compile(r"(?<![A-Za-z0-9])[A-Za-z]:[\\/][^\s\"'<>|;,()`]*")
UNIX_PATH = re.compile(r"(?<![\w.:/\\])/(?:[a-z]|tmp|Users|home|mnt)/[^\s\"'<>|;,()`]*")
ITEM_FIELDS = re.compile(r"""\[\s*['"](name|aliases|cuisine|course|blurb)['"]\s*\]|\.get\(\s*['"](name|aliases|cuisine|course|blurb)['"]""")
RULE_TOOLS = re.compile(r"\bimport re\b|\bre\.(search|match|compile|findall|sub)\b|\.lower\(|\.casefold\(|-match\b|-like\b")
WRITES_GRADES = re.compile(r"""['"]grades['"]""")
# Repeat ratings (PREREGISTRATION 8.3): the same rule, for scripts that write
# staples, routines or tolerance, and the persona story counts as a field.
# With REPEAT_TOOLS below no script can run, so this is a second check only.
REPEAT_WRITES = re.compile(r"""['"](staples|routines|tolerance)['"]""")
REPEAT_FIELDS = re.compile(ITEM_FIELDS.pattern.replace("blurb", "blurb|story"))
# A repeat judge only reads its run file and returns its answer in its final
# report (repeat_prompt.md), so any other tool fails the run.
REPEAT_TOOLS = frozenset({"Read"})
FENCED_JSON = re.compile(r"```json\s*(\{.*?\})\s*```", re.S | re.I)
SEARCH_TOOLS = {"Glob", "Grep", "LS"}
SHELL_LISTING = re.compile(r"(^|[;&|\s])(ls|dir|find|tree|Get-ChildItem|gci|rg|grep|Select-String)\b")
EXE_OK = re.compile(r"python(\.exe)?$|\.venv[\\/]", re.I)


def _norm(p):
    return os.path.normcase(os.path.normpath(p.replace("/", os.sep))).rstrip(os.sep)


def _strings(x):
    if isinstance(x, str):
        yield x
    elif isinstance(x, dict):
        for v in x.values():
            yield from _strings(v)
    elif isinstance(x, list):
        for v in x:
            yield from _strings(v)


def tool_calls(transcript):
    with open(transcript, encoding="utf-8") as f:
        lines = f.readlines()
    for line in lines:
        r = json.loads(line)
        m = r.get("message")
        if isinstance(m, dict) and isinstance(m.get("content"), list):
            for c in m["content"]:
                if c.get("type") == "tool_use":
                    yield c["name"], c.get("input", {})


def handback_message(transcript):
    """The agent's final report, or "" if it sent none."""
    msgs = [inp.get("message", "") for name, inp in tool_calls(transcript) if name == "SubagentHandback"]
    return msgs[-1] if msgs else ""


def handback_json(transcript):
    """The last ```json block of the agent's final report, parsed, or None.
    A report that says "Could not decide" gives None: the judge said it could
    not finish well, so its answer is not used."""
    msg = handback_message(transcript)
    blocks = FENCED_JSON.findall(msg)
    if not blocks or "could not decide" in msg.casefold():
        return None
    try:
        return json.loads(blocks[-1])
    except ValueError:
        return None


def audit(transcript, judge_dir, also=(), writes=WRITES_GRADES, fields=ITEM_FIELDS, only_tools=None):
    allowed = [_norm(judge_dir)] + [_norm(a) for a in also]
    why = []
    n = 0
    for name, inp in tool_calls(transcript):
        n += 1
        if name in ("SubagentHandback", "ToolSearch"):
            continue
        if only_tools is not None and name not in only_tools:
            why.append(f"call {n}: tool {name} is not allowed in this run")
        if name in SEARCH_TOOLS:
            why.append(f"call {n}: search tool {name}")
        flat = "\n".join(_strings(inp))
        unix = [re.sub(r"^/([a-z])/", r"\1:/", u) for u in UNIX_PATH.findall(flat)]
        for p in PATH.findall(flat) + unix:
            q = _norm(p)
            if not any(q == a or q.startswith(a + os.sep) for a in allowed) and not EXE_OK.search(q):
                why.append(f"call {n}: {name} names a path outside the judge folder: {p}")
                break
        code = "\n".join(str(v) for v in inp.values() if isinstance(v, str))
        if name in ("Bash", "PowerShell") and SHELL_LISTING.search(inp.get("command", "")) and \
                not any(a in _norm(inp.get("command", "")) for a in allowed):
            why.append(f"call {n}: listing command outside the judge folder")
        if writes.search(code) and (fields.search(code) or RULE_TOOLS.search(code)):
            why.append(f"call {n}: a script that writes grades reads dish fields or matches text")
    return {"pass": not why, "why": why, "tool_calls": n}


if __name__ == "__main__":
    transcript, judge_dir, run, private = sys.argv[1:5]
    res = audit(transcript, judge_dir, sys.argv[5:])
    res["run"] = run
    os.makedirs(os.path.join(private, "labels", "audit"), exist_ok=True)
    json.dump(res, open(os.path.join(private, "labels", "audit", run + ".json"), "w", encoding="utf-8"), indent=1)
    print(run, "PASS" if res["pass"] else "FAIL", res["why"][:5])

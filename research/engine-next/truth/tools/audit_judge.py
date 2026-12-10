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
The result goes to PRIVATE_DIR/labels/audit/RUN.json. `collect` accepts no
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
    for line in open(transcript, encoding="utf-8"):
        r = json.loads(line)
        m = r.get("message")
        if isinstance(m, dict) and isinstance(m.get("content"), list):
            for c in m["content"]:
                if c.get("type") == "tool_use":
                    yield c["name"], c.get("input", {})


def audit(transcript, judge_dir, also=()):
    allowed = [_norm(judge_dir)] + [_norm(a) for a in also]
    why = []
    n = 0
    for name, inp in tool_calls(transcript):
        n += 1
        if name in ("SubagentHandback", "ToolSearch"):
            continue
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
        if WRITES_GRADES.search(code) and (ITEM_FIELDS.search(code) or RULE_TOOLS.search(code)):
            why.append(f"call {n}: a script that writes grades reads dish fields or matches text")
    return {"pass": not why, "why": why, "tool_calls": n}


if __name__ == "__main__":
    transcript, judge_dir, run, private = sys.argv[1:5]
    res = audit(transcript, judge_dir, sys.argv[5:])
    res["run"] = run
    os.makedirs(os.path.join(private, "labels", "audit"), exist_ok=True)
    json.dump(res, open(os.path.join(private, "labels", "audit", run + ".json"), "w", encoding="utf-8"), indent=1)
    print(run, "PASS" if res["pass"] else "FAIL", res["why"][:5])

"""Scan the prototype writers' agent transcripts for any look at the private folder.

    python -I -B heldout/writer_audit.py SESSION_DIR --writer NAME=AGENT_ID ... [--out heldout/writer_audit.json]

SESSION_DIR is the coordinating session's transcript folder: its
`subagents/` holds one `<agent>.jsonl` transcript and one `.meta.json` per
agent. A writer is the agent whose worktree holds the prototype's branch
(AGENT_ID, the hex id in the worktree's name); its scope is that agent and
every agent below it (`parentAgentId`), or that ran in its worktree
(`inheritedWorktreePath`).

For each writer the output gives counts and agent labels only, never content:
- tool calls in scope, and how many of them name the private folder in any
  argument (path, pattern or command): `strict` matches its name,
  `loose` also matches near spellings and globs that could reach it;
- tool results in scope whose text names the folder (a directory listing
  that showed it, for example): an agent saw the name, not the files;
- agents outside the scope (the coordinating session included) whose edit
  tool calls name the writer's worktree, a second writer the freeze would not
  know of, and, apart, those whose shell commands name it (read or write: a
  shell command's intent is not parsed).

The control is audit, not prevention (VALIDITY.md, section 5b): the folder
is readable on disk by any agent on this machine. A prototype whose writer
cannot be scanned is labelled "writer not audited" in the output.
"""
import argparse
import datetime
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PRIVATE = "wsie-eval-private"
STRICT = re.compile(re.escape(PRIVATE), re.I)
# Near spellings and globs: "eval-priv", "wsie-eval*", "*-private", "wsie*priv".
LOOSE = re.compile(r"eval[-_ ]?priv|wsie[-_]eval|[-_*]private\b|wsie[^\s\"']{0,12}priv", re.I)
EDIT_TOOLS = {"Edit", "Write", "NotebookEdit", "MultiEdit"}
SHELL_TOOLS = {"Bash", "PowerShell"}
MAIN = "main"                       # the coordinating session's own transcript, SESSION_DIR + ".jsonl"


def lines(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            try:
                yield json.loads(line)
            except json.JSONDecodeError:
                continue


def blocks(rec):
    msg = rec.get("message") or {}
    content = msg.get("content")
    return content if isinstance(content, list) else []


def result_text(block):
    c = block.get("content")
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        return " ".join(x.get("text", "") for x in c if isinstance(x, dict))
    return ""


def scan(path, worktree_ids):
    calls = strict = loose = seen = 0
    touches = {w: {"edit": 0, "shell": 0} for w in worktree_ids}
    for rec in lines(path):
        for b in blocks(rec):
            if b.get("type") == "tool_use":
                calls += 1
                arg = json.dumps(b.get("input", {}), ensure_ascii=False)
                strict += bool(STRICT.search(arg))
                loose += bool(STRICT.search(arg) or LOOSE.search(arg))
                kind = "edit" if b.get("name") in EDIT_TOOLS else "shell" if b.get("name") in SHELL_TOOLS else None
                if kind:
                    for w in worktree_ids:
                        touches[w][kind] += w in arg
            elif b.get("type") == "tool_result":
                seen += bool(STRICT.search(result_text(b)))
    return {"tool_calls": calls, "strict": strict, "loose": loose, "results_naming_folder": seen}, touches


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("session")
    ap.add_argument("--writer", action="append", default=[], help="NAME=AGENT_ID")
    ap.add_argument("--out", default=os.path.join(ROOT, "heldout", "writer_audit.json"))
    args = ap.parse_args(argv)
    sub = os.path.join(args.session, "subagents")
    meta = {}
    for m in glob.glob(os.path.join(sub, "*.meta.json")):
        aid = os.path.basename(m)[:-len(".meta.json")].removeprefix("agent-")
        with open(m, encoding="utf-8") as f:
            meta[aid] = json.load(f)
    writers = dict(w.split("=", 1) for w in args.writer)
    wt_ids = {name: "agent-" + aid for name, aid in writers.items()}

    def scope(root):
        out = {root}
        grew = True
        while grew:
            grew = False
            for aid, j in meta.items():
                inherited = os.path.basename(j.get("inheritedWorktreePath") or "")
                if aid not in out and (j.get("parentAgentId") in out or inherited == "agent-" + root):
                    out.add(aid)
                    grew = True
        return out

    scanned, touches_by = {}, {}
    paths = {aid: os.path.join(sub, f"agent-{aid}.jsonl") for aid in meta}
    paths[MAIN] = os.path.normpath(args.session) + ".jsonl"
    meta.setdefault(MAIN, {"name": "coordinator (main session)"})
    for aid, path in paths.items():
        if os.path.exists(path):
            scanned[aid], touches_by[aid] = scan(path, list(wt_ids.values()))
    report = {"scanned_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
              "private_folder": PRIVATE, "transcripts_in_session": len(scanned), "writers": []}
    label = lambda a: (meta.get(a) or {}).get("name") or (meta.get(a) or {}).get("description") or a  # noqa: E731
    for name, aid in sorted(writers.items()):
        if aid not in meta or aid not in scanned:
            report["writers"].append({"prototype": name, "agent": aid, "status": "writer not audited",
                                      "why": "no transcript for this agent in the session folder"})
            continue
        agents = sorted(scope(aid))
        missing = [a for a in agents if a not in scanned]
        total = {k: sum(scanned[a][k] for a in agents if a in scanned) for k in scanned[aid]}
        outside = {a: t[wt_ids[name]] for a, t in touches_by.items() if a not in agents}
        edits = sorted({label(a) for a, t in outside.items() if t["edit"]})
        shells = sorted({label(a) for a, t in outside.items() if t["shell"]})
        report["writers"].append({
            "prototype": name, "agent": aid, "label": label(aid),
            "status": "writer not audited" if missing else ("clean" if total["strict"] == 0 else "NAMED THE FOLDER"),
            "agents_in_scope": len(agents), "agents_without_transcript": len(missing),
            **total,
            "agents_naming_folder": sorted({label(a) for a in agents if a in scanned and scanned[a]["strict"]}),
            # agents outside the scope that edited files in, or ran shell commands naming, its worktree
            "other_agents_editing_its_worktree": edits,
            "other_agents_naming_its_worktree_in_shell": shells})
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(report, f, indent=1)
        f.write("\n")
    for w in report["writers"]:
        print(w["prototype"], w["status"], {k: w.get(k) for k in ("agents_in_scope", "tool_calls", "strict", "loose",
                                                                    "results_naming_folder")})


if __name__ == "__main__":
    main(sys.argv[1:])

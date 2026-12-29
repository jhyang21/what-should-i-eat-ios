"""Read GitHub workflow files for scripts/preflight.py, scripts/screenshots/tour_scope.py and their tests.

Standard library only, so it reads a YAML subset: block mappings and sequences, plain
scalars (also over several lines; this reader refuses one with ':' before a space or tab
or at a line's end, which YAML refuses too in a block value), one-line quoted scalars,
one-line flow sequences of scalars, the empty mapping `{}`, `|` and `>` block scalars,
and comments. Anything else raises WorkflowError:
the reader fails closed, so a shape it does not know fails the parity test until someone
teaches this reader to read it.

read(path) gives a Workflow: each job with the runner it was traced to, every command
of every `run:` step on a runner that is not macOS (with its folder and env), every
`uses:` step with its inputs, each job's container, and every `if:` and
`continue-on-error:`. A local reusable workflow (`uses: ./...` on a job) is read too,
its jobs named `job/inner`; inputs (`with:`) to a called workflow raise.
"""

import re
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class WorkflowError(ValueError):
    pass


# --- YAML subset ------------------------------------------------------------------

KEY = re.compile(r"^([A-Za-z0-9_.-]+):(?:[ ]+(.*))?$")
BLOCK_INDICATORS = {"|": "literal", "|-": "literal", "|+": "literal", ">": "folded", ">-": "folded", ">+": "folded"}


def _fold(lines):
    """Folded text: lines joined by spaces, each blank line a line break."""
    text = ""
    for line in lines:
        if not line:
            text += "\n"
        else:
            text += line if not text or text.endswith("\n") else " " + line
    return text


def _cut_comment(text):
    """A plain scalar ends at ' #'."""
    m = re.search(r"(^|\s)#", text)
    return (text[:m.start()] if m else text).rstrip()


def _plain(text, where):
    """A plain scalar's line without its comment. This reader refuses the line if it holds
    ':' before a space or tab or at its end. In a block value YAML refuses it too, and
    GitHub then runs no job of the workflow; elsewhere YAML may read a mapping, which this
    reader does not read."""
    text = _cut_comment(text)
    if re.search(r":(?:\s|$)", text):
        raise WorkflowError(f"{where}: this reader refuses ':' then a space or tab, or ':' at a "
                            "line's end, in a plain scalar; quote the scalar")
    return text


def _quoted(text, where):
    """(value, rest) for a scalar that opens with a quote on this line."""
    q = text[0]
    i, out = 1, []
    while i < len(text):
        ch = text[i]
        if q == "'" and ch == "'":
            if text[i + 1:i + 2] == "'":
                out.append("'")
                i += 2
                continue
            return "".join(out), text[i + 1:]
        if q == '"' and ch == "\\":
            nxt = text[i + 1:i + 2]
            escapes = {'"': '"', "\\": "\\", "/": "/", "n": "\n", "t": "\t"}
            if nxt not in escapes:
                raise WorkflowError(f"{where}: escape \\{nxt} is not read here")
            out.append(escapes[nxt])
            i += 2
            continue
        if q == '"' and ch == '"':
            return "".join(out), text[i + 1:]
        out.append(ch)
        i += 1
    raise WorkflowError(f"{where}: a quoted scalar must close on its line")


def _scalar_word(text, where):
    text = text.strip()
    if not text:
        raise WorkflowError(f"{where}: empty item")
    if text[0] in "'\"":
        value, rest = _quoted(text, where)
        if rest.strip():
            raise WorkflowError(f"{where}: text after a quoted scalar")
        return value
    if text[0] in "&*!%@`{[|>?":
        raise WorkflowError(f"{where}: {text[0]!r} is not read here")
    return _plain(text, where)


class _Reader:
    def __init__(self, text, name):
        self.lines = text.replace("\r\n", "\n").split("\n")
        self.name = name
        self.i = 0

    def where(self, i=None):
        return f"{self.name} line {(self.i if i is None else i) + 1}"

    def peek(self):
        """(indent, content) of the next line that is not blank or a comment."""
        while self.i < len(self.lines):
            raw = self.lines[self.i]
            body = raw.lstrip(" ")
            if body and not body.startswith("#"):
                if body[0] == "\t":
                    raise WorkflowError(f"{self.where()}: tab indent")
                return len(raw) - len(body), body.rstrip()
            self.i += 1
        return None

    def document(self):
        value = self.node(-1)
        if self.peek() is not None:
            raise WorkflowError(f"{self.where()}: unexpected text")
        if not isinstance(value, dict):
            raise WorkflowError(f"{self.name}: a workflow is a mapping")
        return value

    def node(self, parent):
        nxt = self.peek()
        if nxt is None or nxt[0] <= parent:
            return None
        indent, content = nxt
        if content == "-" or content.startswith("- "):
            return self.sequence(indent)
        return self.mapping(indent)

    def mapping(self, indent):
        out = {}
        while True:
            nxt = self.peek()
            if nxt is None or nxt[0] < indent:
                return out
            if nxt[0] > indent:
                raise WorkflowError(f"{self.where()}: unexpected indent")
            content = nxt[1]
            if content == "-" or content.startswith("- "):
                raise WorkflowError(f"{self.where()}: a sequence where a key belongs")
            m = KEY.match(content)
            if not m:
                raise WorkflowError(f"{self.where()}: not a `key: value` line: {content}")
            key = m.group(1)
            if key in out:
                raise WorkflowError(f"{self.where()}: key {key} twice")
            self.i += 1
            out[key] = self.value(m.group(2), indent)

    def sequence(self, indent):
        out = []
        while True:
            nxt = self.peek()
            if nxt is None or nxt[0] < indent:
                return out
            if nxt[0] > indent:
                raise WorkflowError(f"{self.where()}: unexpected indent")
            content = nxt[1]
            if not (content == "-" or content.startswith("- ")):
                return out
            rest = content[1:].lstrip(" ")
            if not rest:
                self.i += 1
                out.append(self.node(indent))
            elif KEY.match(rest):
                # `- key: value`: a mapping whose keys sit where `key` starts.
                inner = indent + len(content) - len(rest)
                self.lines[self.i] = " " * inner + rest
                out.append(self.mapping(inner))
            else:
                self.i += 1
                out.append(self.value(rest, indent))

    def value(self, rest, indent):
        start = self.i - 1
        if rest is None or not _cut_comment(rest):
            nxt = self.peek()
            if nxt is not None and nxt[0] == indent and (nxt[1] == "-" or nxt[1].startswith("- ")):
                return self.sequence(indent)
            return self.node(indent)
        if rest[0] in "|>":
            indicator = _cut_comment(rest)
            if indicator not in BLOCK_INDICATORS:
                raise WorkflowError(f"{self.where(start)}: block indicator {indicator!r} is not read here")
            return self.block(indent, BLOCK_INDICATORS[indicator])
        if rest[0] == "[":
            text = _cut_comment(rest)
            if not text.endswith("]") or any(c in text[1:-1] for c in "[]{}"):
                raise WorkflowError(f"{self.where(start)}: only one-line flow sequences of scalars are read")
            inner = text[1:-1].strip()
            return [_scalar_word(part, self.where(start)) for part in inner.split(",")] if inner else []
        if rest[0] in "'\"":
            value, after = _quoted(rest, self.where(start))
            if _cut_comment(after):
                raise WorkflowError(f"{self.where(start)}: text after a quoted scalar")
            self.no_continuation(indent, start)
            return value
        if _cut_comment(rest) == "{}":
            return {}
        if rest[0] in "&*!%@`{?":
            raise WorkflowError(f"{self.where(start)}: {rest[0]!r} is not read here")
        # A plain scalar continues on every following line indented deeper than its key.
        parts = [_plain(rest, self.where(start))]
        while self.i < len(self.lines):
            raw = self.lines[self.i]
            body = raw.lstrip(" ")
            if not body:
                parts.append("")
                self.i += 1
                continue
            if len(raw) - len(body) <= indent:
                break
            if body.startswith("#"):
                raise WorkflowError(f"{self.where()}: comment inside a plain scalar")
            parts.append(_plain(body, self.where()))
            self.i += 1
        while parts and not parts[-1]:
            parts.pop()
        return _fold(parts)

    def no_continuation(self, indent, start):
        nxt = self.peek()
        if nxt is not None and nxt[0] > indent:
            raise WorkflowError(f"{self.where(start)}: a quoted scalar must close on its line")

    def block(self, indent, style):
        body = []
        while self.i < len(self.lines):
            raw = self.lines[self.i]
            if raw.strip() and len(raw) - len(raw.lstrip(" ")) <= indent:
                break
            body.append(raw)
            self.i += 1
        while body and not body[-1].strip():
            body.pop()
        if not body:
            return ""
        inner = min(len(b) - len(b.lstrip(" ")) for b in body if b.strip())
        first = next(len(b) - len(b.lstrip(" ")) for b in body if b.strip())
        if first != inner:
            raise WorkflowError(f"{self.where()}: a block's first line must be its least indented")
        lines = [b[inner:] if b.strip() else "" for b in body]
        if style == "literal":
            return "\n".join(lines)
        if any(line.startswith(" ") for line in lines):
            raise WorkflowError(f"{self.where()}: deeper lines in a folded block are not read here")
        return _fold(lines)


def load(text, name="workflow"):
    return _Reader(text, name).document()


# --- run: commands -----------------------------------------------------------------

ASSIGN = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)=(\"[^\"`$()]*\"|[^\s\"'`$;|&<>()]*)$")
# Where a command starts: a line's start, after ; & | ( { ! or after then/do/else.
AT_COMMAND = r"(?:^|[;&|({!]\s*|\b(?:then|do|else)\s+)"
ANY_ASSIGN = re.compile(AT_COMMAND + r"([A-Za-z_][A-Za-z0-9_]*)=")
# A name with a capital letter may be one the runner, its image or a set-up action
# exports (PATH, HOME, CI, GITHUB_*, RUNNER_*, pythonLocation, LANG...); setting it changes
# what later commands see, so it raises. Local names in a run block are lower case.
EXPORTED_LIKE = re.compile(r"[A-Z]")
SET_COMMAND = re.compile(AT_COMMAND + r"set\b")
# The `set` lines that only make a block stop sooner or print more: -e, -u, -x, -o pipefail.
SET_DROPPED = re.compile(r"^set(?: -[eux]+| -[eux]*o pipefail)+$")
# An echo that runs nothing ($( or `) and writes no file is dropped.
DROPPED = re.compile(r"^(?:fi|then|else|done|exit [1-9][0-9]*|echo (?:[^|&;<>`$]|\$(?!\())*)$")
# Lines that change what later commands see, in a way a list of lines cannot show, raise.
# A write to $GITHUB_PATH does too, but it is an echo with a redirect, so it is kept as a
# line: it must be listed in a preflight step's `ci`, where its effect is written down.
RAISED = [
    (re.compile(r"\bGITHUB_ENV\b"), "writes to GITHUB_ENV change later steps' env"),
    (re.compile(AT_COMMAND + r"export\b"), "`export` changes the env of later commands"),
    (re.compile(AT_COMMAND + r"(source|\.)\s"), "a sourced file is not read here"),
]


def _check_assignments(lines, exported):
    """An assignment must feed a later line of its block, and must not set a name the
    step's env gives or a name with a capital letter (see EXPORTED_LIKE)."""
    for i, line in enumerate(lines):
        for name in ANY_ASSIGN.findall(line):
            if name in exported or EXPORTED_LIKE.search(name):
                raise WorkflowError(f"not read here (sets {name}, which the env gives or may give): {line}")
            use = re.compile(r"\$\{?" + name + r"\b")
            if not any(use.search(later) for later in lines[i + 1:]):
                raise WorkflowError(f"not read here (sets {name}, which no later line uses): {line}")


def commands(text, exported=()):
    """The command lines of one `run:` block: `\\` continuations joined; blank lines,
    comments, `set` with only -e, -u, -x and -o pipefail, `echo` with no `|`, `&`, `;`,
    redirect, `$(` or backtick, `exit N` (N > 0) and lone `fi`/`then`/`else`/`done`
    dropped; a literal assignment made once in the block dropped and its $name and
    ${name} uses in later lines expanded. These raise: a line that writes GITHUB_ENV,
    exports, sources a file or runs any other `set`; an assignment no later line uses, or
    to a name in `exported` (the step's env) or with a capital letter; and a use of an expanded
    name inside single quotes, where bash would not expand it."""
    joined, held = [], ""
    for raw in text.split("\n"):
        line = raw.strip()
        if line.endswith("\\"):
            held += line[:-1].rstrip() + " "
            continue
        joined.append((held + line).strip())
        held = ""
    if held:
        joined.append(held.strip())
    lines = [line for line in joined if line and not line.startswith("#")]
    for line in lines:
        for pattern, why in RAISED:
            if pattern.search(line):
                raise WorkflowError(f"not read here ({why}): {line}")
        if SET_COMMAND.search(line) and not SET_DROPPED.match(line):
            raise WorkflowError(f"not read here (only set -e, -u, -x and -o pipefail are): {line}")
    _check_assignments(lines, set(exported))
    values, out = {}, []
    for line in lines:
        for name, value in values.items():
            use = re.compile(r"\$(?:\{" + name + r"\}|" + name + r"\b)")
            if any(use.search(quoted) for quoted in re.findall(r"'[^']*'", line)):
                raise WorkflowError(f"not read here (${name} inside single quotes): {line}")
            line = use.sub(lambda _: value, line)
        m = ASSIGN.match(line)
        if m and sum(len(re.findall(r"\b" + m.group(1) + "=", other)) for other in lines) == 1:
            values[m.group(1)] = m.group(2).strip('"')
            continue
        if DROPPED.match(line) or SET_DROPPED.match(line):
            continue
        out.append(line)
    return out


# --- workflows -------------------------------------------------------------------------

WORKFLOW_KEYS = {"name", "run-name", "on", "permissions", "concurrency", "env", "defaults", "jobs"}
JOB_KEYS = {"name", "runs-on", "uses", "with", "secrets", "needs", "if", "permissions", "concurrency",
            "outputs", "env", "defaults", "steps", "timeout-minutes", "continue-on-error", "container"}
STEP_KEYS = {"name", "id", "if", "uses", "with", "run", "env", "shell", "working-directory",
             "continue-on-error", "timeout-minutes"}
# The shells a run step may use. Every command here is read as bash would run it; the
# preflight steps run the same programs without a shell.
SHELLS = {None, "bash"}
NEEDS_OUTPUT = re.compile(r"^\$\{\{\s*needs\.([\w-]+)\.outputs\.([\w-]+)\s*\}\}$")
JOBS_OUTPUT = re.compile(r"^\$\{\{\s*jobs\.([\w-]+)\.outputs\.([\w-]+)\s*\}\}$")
STEPS_OUTPUT = re.compile(r"^\$\{\{\s*steps\.([\w-]+)\.outputs\.([\w-]+)\s*\}\}$")
ENV_FILE_TO_OUTPUT = re.compile(r"(\.github/[\w.-]+\.env)\b.*\$GITHUB_OUTPUT")


@dataclass(frozen=True)
class Command:
    job: str
    cwd: str
    line: str
    env: tuple  # sorted (name, value) pairs: workflow, job and step env


@dataclass(frozen=True)
class Uses:
    job: str
    action: str  # without @ref
    inputs: tuple  # sorted (name, value) pairs of `with:`


@dataclass
class Job:
    name: str
    runner: str = ""  # the label, as traced; "" for a job that calls a workflow
    macos: bool = False


@dataclass(frozen=True)
class Condition:
    job: str
    step: str  # the step's name (or id, or action); "" for the job itself
    key: str  # "if" or "continue-on-error"
    value: str


@dataclass
class Workflow:
    jobs: dict = field(default_factory=dict)
    commands: list = field(default_factory=list)
    uses: list = field(default_factory=list)
    containers: dict = field(default_factory=dict)  # job: {"image": ..., "env": {...}}
    conditions: list = field(default_factory=list)


CONDITION_KEYS = ("if", "continue-on-error")
CONTAINER_KEYS = {"image", "env"}


def env_file(path):
    """KEY=value lines of a .github/*.env file."""
    out = {}
    for line in Path(path).read_text(encoding="utf-8").split("\n"):
        m = re.match(r"^([A-Z_]+)=(.*)$", line)
        if m:
            out[m.group(1)] = m.group(2).strip()
    return out


def _check_keys(mapping, allowed, where):
    if not isinstance(mapping, dict):
        raise WorkflowError(f"{where}: expected a mapping")
    unknown = sorted(set(mapping) - allowed)
    if unknown:
        raise WorkflowError(f"{where}: keys not read here: {', '.join(unknown)}")


def _defaults(value, where):
    if value is None:
        return {}
    _check_keys(value, {"run"}, where)
    _check_keys(value["run"], {"shell", "working-directory"}, where + ".run")
    return value["run"]


def _env(value, where):
    if value is None:
        return {}
    if not isinstance(value, dict):
        raise WorkflowError(f"{where}: env must be a mapping")
    return {k: "" if v is None else str(v) for k, v in value.items()}


def _inputs(value, where):
    if value is None:
        return ()
    if not isinstance(value, dict):
        raise WorkflowError(f"{where}: with must be a mapping")
    return tuple(sorted(value.items()))


def _container(value, where):
    """A job's container as {"image": ..., "env": {...}}; a bare string is its image."""
    if isinstance(value, str):
        value = {"image": value}
    _check_keys(value, CONTAINER_KEYS, where)
    return {"image": value.get("image"), "env": _env(value.get("env"), where + " env")}


def _conditions(job, step, mapping):
    return [Condition(job, step, key, str(mapping[key])) for key in CONDITION_KEYS if key in mapping]


def _cwd(value):
    value = (value or ".").strip().rstrip("/")
    return "." if value in ("", ".", "./") else value


def is_macos(label, root=ROOT):
    """A macOS runner: a `macos-*` label, or the one .github/macos.env picks."""
    return label.startswith("macos") or label == env_file(root / ".github" / "macos.env").get("MACOS_RUNNER")


def read(path, root=ROOT, prefix="", text=None):
    """The Workflow in `path` (or in `text`, named by `path`); called workflows are read
    from `root`."""
    path = Path(path)
    doc = load(path.read_text(encoding="utf-8") if text is None else text, path.name)
    _check_keys(doc, WORKFLOW_KEYS, path.name)
    wf_env = _env(doc.get("env"), f"{path.name} env")
    wf_defaults = _defaults(doc.get("defaults"), f"{path.name} defaults")
    jobs = doc.get("jobs") or {}
    out = Workflow()
    for name, job in jobs.items():
        where = f"{path.name} job {name}"
        _check_keys(job, JOB_KEYS, where)
        full = prefix + name
        if "uses" in job:
            ref = job["uses"]
            if "with" in job:
                raise WorkflowError(f"{where}: inputs to a called workflow are not read here")
            out.conditions += _conditions(full, "", job)
            if ref.startswith("./"):
                inner = read(root / ref[2:], root, full + "/")
                out.jobs.update(inner.jobs)
                out.commands += inner.commands
                out.uses += inner.uses
                out.containers.update(inner.containers)
                out.conditions += inner.conditions
            else:
                # A remote workflow cannot be read here: preflight must list it.
                out.uses.append(Uses(full, ref.split("@")[0], ()))
            out.jobs[full] = Job(full)
            continue
        label = runner(job.get("runs-on"), jobs, root, where)
        macos = is_macos(label, root)
        out.jobs[full] = Job(full, label, macos)
        if not macos and not label.startswith("ubuntu"):
            raise WorkflowError(f"{where}: runner {label} is neither Linux nor macOS; teach preflight it")
        defaults = {**wf_defaults, **_defaults(job.get("defaults"), where + " defaults")}
        job_env = {**wf_env, **_env(job.get("env"), where + " env")}
        container_env = {}
        if "container" in job:
            out.containers[full] = _container(job["container"], where + " container")
            container_env = out.containers[full]["env"]
        out.conditions += _conditions(full, "", job)
        for n, step in enumerate(job.get("steps") or []):
            sname = (isinstance(step, dict) and (step.get("name") or step.get("id")
                                                 or step.get("uses", "").split("@")[0])) or str(n + 1)
            swhere = f"{where} step {sname}"
            _check_keys(step, STEP_KEYS, swhere)
            out.conditions += _conditions(full, sname, step)
            if "uses" in step:
                out.uses.append(Uses(full, step["uses"].split("@")[0], _inputs(step.get("with"), swhere)))
                continue
            if "run" not in step:
                raise WorkflowError(f"{swhere}: neither run nor uses")
            if macos:
                continue  # preflight compares no macOS command, so its run blocks are not read
            shell = step.get("shell", defaults.get("shell"))
            if shell not in SHELLS:
                raise WorkflowError(f"{swhere}: shell {shell} is not read here")
            cwd = _cwd(step.get("working-directory", defaults.get("working-directory")))
            # Job and step env reach a container step through `docker exec -e`, over the container's.
            step_env = {**container_env, **job_env, **_env(step.get("env"), swhere + " env")}
            env = tuple(sorted(step_env.items()))
            try:
                lines = commands(str(step["run"]), step_env)
            except WorkflowError as ex:
                raise WorkflowError(f"{swhere}: {ex}") from None
            out.commands += [Command(full, cwd, line, env) for line in lines]
    return out


def runner(value, jobs, root, where):
    """The label of a job's runs-on: a literal label, or a reusable workflow's output
    traced to the .github/*.env file its step reads."""
    if not isinstance(value, str) or not value:
        raise WorkflowError(f"{where}: runs-on must be one label")
    if "${{" not in value:
        return value
    m = NEEDS_OUTPUT.match(value)
    if not m:
        raise WorkflowError(f"{where}: runs-on {value} cannot be traced")
    dep, output = m.groups()
    ref = (jobs.get(dep) or {}).get("uses", "")
    if not ref.startswith("./"):
        raise WorkflowError(f"{where}: runs-on reads job {dep}, which calls no local workflow")
    called = load((root / ref[2:]).read_text(encoding="utf-8"), ref)
    try:
        expr = called["on"]["workflow_call"]["outputs"][output]["value"]
        job_name, job_output = JOBS_OUTPUT.match(expr).groups()
        job = called["jobs"][job_name]
        step_id, key = STEPS_OUTPUT.match(job["outputs"][job_output]).groups()
        step = next(s for s in job["steps"] if s.get("id") == step_id)
    except (KeyError, TypeError, AttributeError, StopIteration):
        raise WorkflowError(f"{where}: runs-on {value} cannot be traced through {ref}") from None
    for line in commands(str(step.get("run", ""))):
        hit = ENV_FILE_TO_OUTPUT.search(line.replace('"', ""))
        if hit:
            values = env_file(root / hit.group(1))
            if key in values:
                return values[key]
    raise WorkflowError(f"{where}: runs-on {value}: no .github/*.env line gives {key}")

"""Run an engine in a child process that cannot read the truth.

    parent:  eng = RemoteEngine("engines/stub.py", catalogue_dir, blocked=[...])
             session = eng.start(context)   # same Session protocol as in-process

The child:
- gets no path on its command line and a minimal environment (ENV_KEEP):
  the engine module, catalogue and blocked folders arrive as the first
  stdin line, before any engine code runs;
- sets WSIE_ENGINE_HOST, so bench.truth, bench.users and bench.population
  refuse to import;
- installs an audit hook (sys.addaudithook) that refuses any event whose
  path argument lies under a blocked folder (truth/, heldout/, the private
  folder; paths resolved with realpath for opens, so short names and links
  do not get round it), and refuses sockets, subprocesses, `_winapi` and
  ctypes calls (BLOCKED_EVENTS), and native modules from outside the Python
  install and this venv (code the hook could not see). numpy is imported
  before the hook, as its import loads kernel32 through ctypes;
- loads its own copy of the catalogue (the engine view only);
- talks JSON lines on the original stdout; anything the engine prints goes to
  stderr.
Each reply carries the seconds spent inside the engine call, so latency
excludes the pipe.

`static_scan` reads the engine's source before a run. An import of the truth
side fails the run. Other hits (SUSPECT) are advisory: they are listed for a
human to read and fail nothing; the audit hook is the guard.
"""
import ast
import copy
import enum
import importlib.machinery
import importlib.util
import json
import os
import re
import subprocess
import sys
import types

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

FORBIDDEN_IMPORTS = re.compile(r"\b(bench\.(truth|users|population|safety_oracle)"
                               r"|from \.(truth|users|population|safety_oracle)"
                               r"|from\s+bench\s+import\s+[^\n]*\b(truth|users|population|safety_oracle))\b")
SUSPECT = re.compile(r"wsie-eval-private|heldout|labels[\\/]|truth[\\/]|\bsocket\b|\bsubprocess\b|urllib|http\.client")
NATIVE = (".pyd", ".dll", ".so", ".dylib")
# Audit events refused outright, by exact name or by prefix ending in ".".
BLOCKED_EVENTS = ("socket.connect", "socket.bind", "socket.sendto", "socket.sendmsg", "subprocess.Popen",
                  "os.system", "os.exec", "os.posix_spawn", "os.spawn", "os.startfile", "_winapi.",
                  "ctypes.dlopen", "ctypes.dlsym", "ctypes.call_function", "ctypes.cdata", "ctypes.string_at",
                  "ctypes.wstring_at",
                  # no writes of any kind: a file, a folder name, a time stamp or an
                  # environment variable could carry state from one user to the next
                  "os.mkdir", "os.rename", "os.remove", "os.rmdir", "os.link", "os.symlink", "os.truncate",
                  "os.chmod", "os.utime", "os.putenv", "os.unsetenv", "shutil.")
WRITE_FLAGS = os.O_WRONLY | os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_TRUNC
# Frequent events that never carry a path: skipped first, so the hook adds
# little to an engine's timed steps (deepcopy alone raises builtins.id per object).
PATHLESS_EVENTS = frozenset(("builtins.id", "sys._getframe", "sys._getframemodulename", "object.__getattr__",
                             "object.__setattr__", "object.__delattr__", "exec", "marshal.loads", "marshal.dumps"))
# Environment the child keeps: what Python on Windows needs to start, nothing
# that could name a folder of the bench's.
ENV_KEEP = ("SYSTEMROOT", "WINDIR", "PATH", "PATHEXT", "COMSPEC", "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE",
            "OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS")


def engine_loader(module_path, trusted):
    """A function that imports the engine's entry file and returns the module.

    An entry file with relative imports loads as `folder.module`: the folder
    becomes a package bound to that exact path, so no other folder of the
    same name on sys.path can stand in for it and nothing is added to
    sys.path. Any other entry file loads on its own, so a frozen engine
    without relative imports loads exactly as when it was frozen. A package name already imported, or one the standard library or
    an installed library (under `trusted`, namespace packages included) uses,
    is refused."""
    d = os.path.dirname(os.path.abspath(module_path))
    folder, stem = os.path.basename(d), os.path.splitext(os.path.basename(module_path))[0]
    with open(module_path, encoding="utf-8") as f:
        relative = any(isinstance(n, ast.ImportFrom) and n.level for n in ast.walk(ast.parse(f.read())))
    if not relative:
        spec = importlib.util.spec_from_file_location("engine_under_test", module_path)
        mod = importlib.util.module_from_spec(spec)
        return lambda: (spec.loader.exec_module(mod), mod)[1]
    if not (folder.isidentifier() and stem.isidentifier()):
        raise ImportError(f"{folder}/{stem} uses relative imports but is not an importable package path")
    found = importlib.util.find_spec(folder)
    where = [found.origin] if found and found.origin else list(found.submodule_search_locations or []) if found else []
    if (folder in sys.modules or folder in sys.stdlib_module_names
            or any(_under(_real(p), trusted) for p in where)):
        raise ImportError(f"engine package {folder!r} has the name of a module the bench or Python uses")
    init = os.path.join(d, "__init__.py")
    if os.path.isfile(init):
        spec = importlib.util.spec_from_file_location(folder, init, submodule_search_locations=[d])
    else:
        spec = importlib.machinery.ModuleSpec(folder, None, is_package=True)
        spec.submodule_search_locations = [d]

    def load():
        pkg = importlib.util.module_from_spec(spec)
        sys.modules[folder] = pkg
        if spec.loader:                   # an __init__.py; without one the package is empty
            spec.loader.exec_module(pkg)
        return importlib.import_module(f"{folder}.{stem}")
    return load


def static_scan(path):
    files = [path] if os.path.isfile(path) else [os.path.join(dp, f) for dp, _, fs in os.walk(path)
                                                  for f in fs if f.endswith(".py")]
    hard, soft = [], []
    for f in sorted(files):
        with open(f, encoding="utf-8") as fh:
            src = fh.read()
        for m in FORBIDDEN_IMPORTS.finditer(src):
            hard.append(f"{os.path.relpath(f, ROOT)}: {m.group(0)}")
        for m in SUSPECT.finditer(src):
            soft.append(f"{os.path.relpath(f, ROOT)}: {m.group(0)}")
    return {"fail": hard, "review": soft}


class RemoteSession:
    def __init__(self, host, sid):
        self.host, self.sid = host, sid
        self.last_seconds = None

    def _call(self, method, arg=None):
        r = self.host.request({"op": "call", "sid": self.sid, "method": method, "arg": self.host.enc(arg)})
        self.last_seconds = r["t"]
        return self.host.dec(r["ok"])

    def step(self):
        return self._call("step")

    def answer(self, a):
        return self._call("answer", a)

    def recommend_now(self):
        return self._call("recommend_now")

    def refine(self, r):
        return self._call("refine", r)

    def feedback(self, e):
        return self._call("feedback", e)

    def close(self):
        return self._call("close")


class RemoteEngine:
    def __init__(self, module_path, catalogue_dir, blocked=(), dishes_file=None):
        from . import wire
        self.enc, self.dec = wire.enc, wire.dec
        env = {k: os.environ[k] for k in ENV_KEEP if k in os.environ}
        env["WSIE_ENGINE_HOST"] = "1"
        self.proc = subprocess.Popen([sys.executable, "-I", "-B", os.path.abspath(__file__)], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, env=env, text=True, encoding="utf-8", bufsize=1)
        hello = self.request({"module": os.path.abspath(module_path), "catalogue": os.path.abspath(catalogue_dir),
                              "dishes": dishes_file and os.path.abspath(dishes_file),
                              "blocked": [os.path.abspath(b) for b in blocked]})
        self.name = hello["name"]
        self.last_seconds = hello["t"]            # build time until the first start
        self.build_bytes = hello["mem"]

    def request(self, msg):
        self.proc.stdin.write(json.dumps(msg) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError("engine host died; see stderr")
        r = json.loads(line)
        if "err" in r:
            raise RuntimeError(f"engine error: {r['err']}")
        return r

    def start(self, ctx):
        r = self.request({"op": "start", "ctx": self.enc(ctx)})
        self.last_seconds = r["t"]
        return RemoteSession(self, r["sid"])

    def close(self):
        try:
            self.request({"op": "quit"})
        except Exception:
            pass
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
        self.proc.stdin.close()
        self.proc.stdout.close()


# ------------------------------------------------------------------ child side

def _under(p, roots):
    return any(p == r or p.startswith(r.rstrip(os.sep) + os.sep) for r in roots)


def _real(p):
    return os.path.normcase(os.path.abspath(os.path.realpath(p)))


def make_hook(blocked, trusted):
    """The child's audit hook. `blocked`: folders no event may name.
    `trusted`: the only folders native modules may load from."""
    norm = lambda p: os.path.normcase(os.path.abspath(p))           # noqa: E731
    blocked = [_real(b) for b in blocked] + [norm(b) for b in blocked]
    trusted = [_real(t) for t in trusted]
    exact = {e for e in BLOCKED_EVENTS if not e.endswith(".")}
    prefixes = tuple(e for e in BLOCKED_EVENTS if e.endswith("."))

    def as_path(x):
        if isinstance(x, os.PathLike):
            x = os.fspath(x)
        if isinstance(x, bytes):                  # a bytes path; bytecode and other data do not decode
            try:
                x = x.decode("utf-8") if len(x) < 1024 else None
            except UnicodeDecodeError:
                return None
        # a path-like string: short, one line (source text passes through compile events)
        return x if isinstance(x, str) and 0 < len(x) < 1024 and "\n" not in x else None

    def hook(event, args):
        if event in PATHLESS_EVENTS:
            return
        if event in exact or event.startswith(prefixes):
            raise PermissionError(f"engine may not use {event}")
        if event == "open" and len(args) > 2:     # (path, mode, flags): reading only
            mode, flags = args[1], args[2]
            if (isinstance(mode, str) and any(c in mode for c in "wax+")) or \
                    (isinstance(flags, int) and flags & WRITE_FLAGS):
                raise PermissionError("engine may not write files")
        if event == "import":                     # (module, filename, ...): a native module loads here
            f = as_path(args[1]) if len(args) > 1 else None
            if f and f.lower().endswith(NATIVE) and not _under(_real(f), trusted):
                raise PermissionError(f"engine may not load native code {os.path.basename(f)}")
        for x in args:
            p = as_path(x)
            if p is None:
                continue
            # realpath for opens resolves 8.3 short names, symlinks and junctions
            q = _real(p) if event == "open" else norm(p)
            if _under(q, blocked):
                raise PermissionError(f"engine may not touch {os.path.basename(q)} ({event})")
    return hook


class Pristine:
    """The engine as built, plus the data in every module loaded from outside
    the Python install and this venv (the engine's own modules and the bench
    modules it imports): module globals, class attributes and function
    defaults. `fresh()` puts all of it back and returns a new engine, so no
    session sees what an earlier session or user left behind. Values that
    cannot be deep-copied stay shared, and state kept elsewhere (closures,
    the standard library's modules) is not reset: the order gate in run.py
    catches what this misses.

    `shared`: the other loaded modules (standard library, numpy). Their
    top-level objects are never copied, so a library sentinel the engine
    holds (dataclasses' MISSING in a generated __init__'s defaults, say)
    keeps its identity. The same goes for the attributes of their classes.
    The cost: a mutable library object the engine holds (a registry dict,
    say) is shared across sessions on purpose and never reset."""

    CODE = (type, types.ModuleType, types.FunctionType, types.BuiltinFunctionType, staticmethod, classmethod,
            property)

    def __init__(self, engine, modules, shared=()):
        top = [v for m in shared for v in vars(m).values()]
        self.keep = {id(v): v for v in top + [a for c in top if isinstance(c, type) for a in vars(c).values()]}
        def data(ns):
            out = {}
            for k, v in ns.items():
                if k.startswith("__") or isinstance(v, self.CODE):
                    continue
                try:
                    copy.deepcopy(v)
                except Exception:                 # stays shared; the order gate is the check
                    continue
                out[k] = v
            return out

        self.slots, values, self.keys = [], [], []
        for m in modules:
            ns = vars(m)
            self.keys.append((ns, set(ns)))
            for k, v in data(ns).items():
                self.slots.append((ns.__setitem__, k))
                values.append(v)
            # an Enum's members are fixed singletons and refuse reassignment
            for c in [v for v in ns.values() if isinstance(v, type) and v.__module__ == m.__name__
                      and not isinstance(v, enum.EnumType)]:
                self.keys.append((c, set(vars(c))))
                for k, v in data(vars(c)).items():
                    self.slots.append((lambda key, val, c=c: setattr(c, key, val), k))
                    values.append(v)
                self._defaults(vars(c).values(), m, values)
            self._defaults(ns.values(), m, values)
        self.data = (engine, values)

    def _defaults(self, objs, m, values):
        # only functions this module defines: a function imported by name (say
        # dataclasses.field) is shared with the rest of the process, and a
        # copied default would break its identity checks everywhere
        for f in objs:
            if not isinstance(f, types.FunctionType) or f.__module__ != m.__name__:
                continue
            for attr in ("__defaults__", "__kwdefaults__"):
                if getattr(f, attr) is not None:
                    self.slots.append((lambda key, val, f=f: setattr(f, key, val), attr))
                    values.append(getattr(f, attr))

    def fresh(self):
        engine, values = copy.deepcopy(self.data, dict(self.keep))   # one memo: shared objects stay shared
        for ns, keys in self.keys:                          # names added since the build go
            names = vars(ns) if isinstance(ns, type) else ns
            for k in [k for k in names if k not in keys and not k.startswith("__")]:
                delattr(ns, k) if isinstance(ns, type) else ns.pop(k)
        for (put, key), v in zip(self.slots, values):
            put(key, v)
        return engine


def _child():
    import time
    import traceback
    import tracemalloc
    sys.path.insert(0, ROOT)
    proto = sys.stdout
    sys.stdout = sys.stderr
    init = json.loads(sys.stdin.readline())       # paths come here, never on the command line
    import numpy  # noqa: F401  (before the hook: its import loads kernel32 through ctypes)
    from bench import wire
    from bench.catalogue import load_catalogue
    dishes = None
    if init["dishes"]:
        with open(init["dishes"], encoding="utf-8") as f:
            dishes = json.load(f)["dishes"]
    cat = load_catalogue(init["catalogue"], dishes=dishes)
    trusted = {sys.prefix, sys.base_prefix}
    hook = make_hook(init["blocked"], trusted)
    module_path = init["module"]
    del init

    load = engine_loader(module_path, [_real(r) for r in trusted])
    sys.addaudithook(hook)
    tracemalloc.start()
    t = time.perf_counter()
    mod = load()
    engine = mod.make_engine(cat)
    dt = time.perf_counter() - t
    mem = tracemalloc.get_traced_memory()[1]          # peak Python heap while building the engine
    tracemalloc.stop()
    roots = [_real(r) for r in trusted]
    own = [m for name, m in sorted(sys.modules.items()) if name != "__main__" and getattr(m, "__file__", None)
           and not _under(_real(m.__file__), roots)]
    own_ids = {id(m) for m in own} | {id(mod)}
    shared = [m for m in list(sys.modules.values()) if id(m) not in own_ids]
    pristine = Pristine(engine, [mod] + [m for m in own if m is not mod], shared)

    def send(obj):
        proto.write(json.dumps(obj) + "\n")
        proto.flush()

    send({"name": getattr(engine, "name", os.path.basename(module_path)), "t": dt, "mem": mem})
    sessions, next_sid = {}, 0
    for line in sys.stdin:
        msg = json.loads(line)
        try:
            if msg["op"] == "quit":
                send({"ok": None, "t": 0})
                return
            if msg["op"] == "start":
                ctx = wire.dec(msg["ctx"])
                # Every session starts from the engine as built (Pristine): nothing an
                # earlier session or user left in it survives (README, "State"). Not
                # timed; an engine that cannot be deep-copied fails here.
                fresh = pristine.fresh()
                t = time.perf_counter()
                s = fresh.start(ctx)
                dt = time.perf_counter() - t
                sid, next_sid = next_sid, next_sid + 1
                sessions[sid] = s
                send({"sid": sid, "t": dt})
                continue
            s = sessions[msg["sid"]]
            arg = wire.dec(msg["arg"])
            fn = getattr(s, msg["method"])
            t = time.perf_counter()
            out = fn() if arg is None and msg["method"] in ("step", "recommend_now", "close") else fn(arg)
            dt = time.perf_counter() - t
            if msg["method"] == "close":
                sessions.pop(msg["sid"], None)
            send({"ok": wire.enc(out), "t": dt})
        except Exception as e:  # report and keep serving; the parent decides
            traceback.print_exc()
            send({"err": f"{type(e).__name__}: {e}"})


if __name__ == "__main__":
    _child()

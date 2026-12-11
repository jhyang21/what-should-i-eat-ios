"""Run an engine in a child process that cannot read the truth.

    parent:  eng = RemoteEngine("engines/stub.py", catalogue_dir, blocked=[...])
             session = eng.start(context)   # same Session protocol as in-process

The child:
- sets WSIE_ENGINE_HOST, so bench.truth, bench.users and bench.population
  refuse to import;
- installs an audit hook (sys.addaudithook) that refuses to open any path
  under a blocked folder (truth/, heldout/, the private folder), and refuses
  sockets and subprocesses;
- loads its own copy of the catalogue (the engine view only);
- talks JSON lines on the original stdout; anything the engine prints goes to
  stderr.
Each reply carries the seconds spent inside the engine call, so latency
excludes the pipe.

`static_scan` reads the engine's source before a run and reports any
reference to the truth side; a hit on an import of it fails the run.
"""
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

FORBIDDEN_IMPORTS = re.compile(r"\b(bench\.(truth|users|population|safety_oracle)"
                               r"|from \.(truth|users|population|safety_oracle)"
                               r"|from\s+bench\s+import\s+[^\n]*\b(truth|users|population|safety_oracle))\b")
SUSPECT = re.compile(r"wsie-eval-private|heldout|labels[\\/]|truth[\\/]|\bsocket\b|\bsubprocess\b|urllib|http\.client")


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
        args = [sys.executable, "-I", "-B", os.path.abspath(__file__), os.path.abspath(module_path),
                os.path.abspath(catalogue_dir), dishes_file or "-"] + [os.path.abspath(b) for b in blocked]
        env = dict(os.environ, WSIE_ENGINE_HOST="1")
        self.proc = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env,
                                     text=True, encoding="utf-8", bufsize=1)
        hello = self.request(None)
        self.name = hello["name"]
        self.last_seconds = hello["t"]            # build time until the first start
        self.build_bytes = hello["mem"]

    def request(self, msg):
        if msg is not None:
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
        self.proc.wait(timeout=10)


# ------------------------------------------------------------------ child side

def _child(module_path, catalogue_dir, dishes_file, blocked):
    import importlib.util
    import time
    import traceback
    import tracemalloc
    sys.path.insert(0, ROOT)
    proto = sys.stdout
    sys.stdout = sys.stderr
    from bench import wire
    from bench.catalogue import load_catalogue
    dishes = None
    if dishes_file != "-":
        with open(dishes_file, encoding="utf-8") as f:
            dishes = json.load(f)["dishes"]
    cat = load_catalogue(catalogue_dir, dishes=dishes)
    blocked = [os.path.normcase(os.path.abspath(b)) for b in blocked]

    def hook(event, args):
        if event == "open" and args and isinstance(args[0], (str, bytes, os.PathLike)):
            p = os.path.normcase(os.path.abspath(os.fsdecode(args[0])))
            if any(p == b or p.startswith(b + os.sep) for b in blocked):
                raise PermissionError(f"engine may not read {os.path.basename(p)}")
        elif event in ("socket.connect", "socket.bind", "subprocess.Popen", "os.system", "os.exec",
                       "os.posix_spawn", "os.spawn", "os.startfile"):
            raise PermissionError(f"engine may not use {event}")

    spec = importlib.util.spec_from_file_location("engine_under_test", module_path)
    mod = importlib.util.module_from_spec(spec)
    sys.addaudithook(hook)
    tracemalloc.start()
    t = time.perf_counter()
    spec.loader.exec_module(mod)
    engine = mod.make_engine(cat)
    dt = time.perf_counter() - t
    mem = tracemalloc.get_traced_memory()[1]          # peak Python heap while building the engine
    tracemalloc.stop()

    def send(obj):
        proto.write(json.dumps(obj) + "\n")
        proto.flush()

    send({"name": getattr(engine, "name", os.path.basename(module_path)), "t": dt, "mem": mem})
    sessions = {}
    for line in sys.stdin:
        msg = json.loads(line)
        try:
            if msg["op"] == "quit":
                send({"ok": None, "t": 0})
                return
            if msg["op"] == "start":
                ctx = wire.dec(msg["ctx"])
                t = time.perf_counter()
                s = engine.start(ctx)
                dt = time.perf_counter() - t
                sid = len(sessions)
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
    _child(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:])

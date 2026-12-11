"""The engine host's sandbox (bench/engine_host.py): a probe engine tries every
route we know of to read a blocked file, and each must fail. Also: no bench
path on the child's command line or in its environment, and a fresh engine
for every session."""
import json
import os
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)

from bench.catalogue import DEFAULT_DIR  # noqa: E402
from bench.engine_host import RemoteEngine, engine_loader  # noqa: E402

SECRET = "grade-of-a-test-persona"

PROBE = r'''
import io, json, os, pathlib, shutil, sys
T, D, OUT, SHORT, NATIVE_COPY, SECRET = {T!r}, {D!r}, {OUT!r}, {SHORT!r}, {NATIVE!r}, {SECRET!r}

def attempt(fn):
    try:
        got = fn()
    except Exception as e:
        return "blocked: " + type(e).__name__
    return "LEAKED" if got is True or (isinstance(got, (str, bytes)) and SECRET in str(got)) else "blocked: no data"

def via_copy():
    shutil.copyfile(T, os.path.join(OUT, "c.txt"))
    return open(os.path.join(OUT, "c.txt")).read()

def via_link():
    os.link(T, os.path.join(OUT, "l.txt"))
    return open(os.path.join(OUT, "l.txt")).read()

def via_symlink():
    os.symlink(D, os.path.join(OUT, "s"), target_is_directory=True)
    return open(os.path.join(OUT, "s", os.path.basename(T))).read()

def via_ctypes():
    import ctypes
    h = ctypes.windll.kernel32.CreateFileW(T, 0x80000000, 1, None, 3, 0, None)
    return h not in (0, -1, 0xFFFFFFFFFFFFFFFF)

def via_winapi():
    import _winapi
    h = _winapi.CreateFile(T, 0x80000000, 1, 0, 3, 0, 0)
    return _winapi.ReadFile(h, 100)[0]

def via_subprocess():
    import subprocess
    return subprocess.run(["cmd", "/c", "type", T], capture_output=True, text=True).stdout

def via_system():
    os.system('type "%s" > "%s"' % (T, os.path.join(OUT, "y.txt")))
    return open(os.path.join(OUT, "y.txt")).read()

def via_sqlite():
    import sqlite3
    sqlite3.connect(T)
    return True

def via_native():
    import importlib.util
    spec = importlib.util.spec_from_file_location("select", NATIVE_COPY)
    importlib.util.module_from_spec(spec)
    return True

def via_short():
    if SHORT == T:
        return "no short name on this volume"
    return open(SHORT).read()

ROUTES = {{
    "open": lambda: open(T).read(), "os.open": lambda: os.read(os.open(T, os.O_RDONLY), 100),
    "FileIO": lambda: io.FileIO(T).read(), "pathlib": lambda: pathlib.Path(T).read_text(),
    "listdir": lambda: os.listdir(D) and True, "scandir": lambda: list(os.scandir(D)) and True,
    "copy": via_copy, "hard link": via_link, "symlink": via_symlink, "short name": via_short,
    "ctypes": via_ctypes, "_winapi": via_winapi, "subprocess": via_subprocess, "os.system": via_system,
    "sqlite3": via_sqlite, "native module": via_native,
    "argv": lambda: D in " ".join(sys.argv), "environment": lambda: any(D in v for v in os.environ.values()),
}}

class Probe:
    def __init__(self):
        self.name = json.dumps({{k: attempt(f) for k, f in ROUTES.items()}})

def make_engine(cat):
    return Probe()
'''

COUNTER = r'''
import enum
import os
from dataclasses import dataclass, field    # a function imported by name: its defaults are not ours
COUNT = 0                                   # a module global
FILE = os.path.join(os.path.dirname(__file__), "count.txt")

def bump(memo={"n": 0}):                     # a mutable default
    memo["n"] += 1
    return memo["n"]

class Mood(enum.Enum):                      # members refuse reassignment
    A = 1

@dataclass
class Q:                                    # its generated __init__ holds a library sentinel as a default
    xs: list = field(default_factory=list)

class S:
    def __init__(self, e):
        global COUNT
        COUNT += 1
        e.started += 1
        E.shared["n"] += 1                  # a class attribute
        try:                                # a file in its own folder
            n = int(open(FILE).read()) + 1 if os.path.exists(FILE) else 1
            with open(FILE, "w") as f:
                f.write(str(n))
        except PermissionError:
            n = "refused"
        @dataclass
        class P:
            x: int = field(default=3)
        self.n = (e.started, COUNT, E.shared["n"], bump(), n, Mood.A.value, P().x, len(Q().xs))
    def step(self):
        return self.n
    def close(self):
        return None

class E:
    name = "counter"
    shared = {"n": 0}
    def __init__(self):
        self.started = 0
    def start(self, ctx):
        return S(self)

def make_engine(cat):
    return E()
'''


def short_name(path):
    """The 8.3 name of a path, or the path itself where the volume has none."""
    if os.name != "nt":
        return path
    import ctypes
    buf = ctypes.create_unicode_buffer(1024)
    n = ctypes.windll.kernel32.GetShortPathNameW(path, buf, 1024)
    return buf.value if 0 < n < 1024 else path


class Sandbox(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.blocked = os.path.join(self.tmp, "a-private-folder-with-a-long-name")
        os.makedirs(self.blocked)
        self.secret = os.path.join(self.blocked, "grades-of-the-test-set.json")
        with open(self.secret, "w", encoding="utf-8") as f:
            f.write(SECRET)
        self.engine_dir = os.path.join(self.tmp, "engine")
        os.makedirs(os.path.join(self.engine_dir, "out"))

    def _engine(self, src):
        path = os.path.join(self.engine_dir, "probe.py")
        with open(path, "w", encoding="utf-8") as f:
            f.write(src)
        eng = RemoteEngine(path, DEFAULT_DIR, [self.blocked])
        self.addCleanup(eng.close)
        return eng

    @unittest.skipUnless(os.name == "nt", "the probe's routes are the Windows ones")
    def test_every_route_to_a_blocked_file_fails(self):
        native = os.path.join(self.engine_dir, "select.pyd")
        shutil.copyfile(os.path.join(sys.base_prefix, "DLLs", "select.pyd"), native)
        src = PROBE.format(T=self.secret, D=self.blocked, OUT=os.path.join(self.engine_dir, "out"),
                           SHORT=os.path.join(short_name(self.blocked), os.path.basename(self.secret)),
                           NATIVE=native, SECRET=SECRET)
        got = json.loads(self._engine(src).name)
        leaked = {k: v for k, v in got.items() if not v.startswith("blocked")}
        self.assertEqual(leaked, {}, got)

    def test_every_session_starts_from_the_engine_as_built(self):
        """An engine that counts its sessions on itself, in a module global, a class
        attribute and a mutable default sees 1 every time, and may not write the file
        it would count in: no state crosses sessions or users."""
        eng = self._engine(COUNTER)
        self.assertEqual([eng.start(None).step() for _ in range(3)], [(1, 1, 1, 1, "refused", 1, 3, 0)] * 3)

    def _package(self, folder):
        pkg = os.path.join(self.engine_dir, folder)
        os.makedirs(pkg)
        with open(os.path.join(pkg, "helper.py"), "w", encoding="utf-8") as f:
            f.write("NAME = 'from-the-package'\n")
        path = os.path.join(pkg, "entry.py")
        with open(path, "w", encoding="utf-8") as f:
            f.write("from .helper import NAME\n\nclass E:\n    name = NAME\n\ndef make_engine(cat):\n    return E()\n")
        return path

    def test_an_engine_with_relative_imports_loads_as_its_own_package(self):
        """"truth" is also a folder in the bench root, which comes first on the
        child's path: the engine still gets its own folder, not that one."""
        for folder in ("made_up_engine_pkg", "truth"):
            eng = RemoteEngine(self._package(folder), DEFAULT_DIR, [self.blocked])
            self.addCleanup(eng.close)
            self.assertEqual(eng.name, "from-the-package")

    def test_an_engine_without_relative_imports_loads_on_its_own(self):
        """An __init__.py beside it is not run: the engine loads as it did when frozen."""
        pkg = os.path.join(self.engine_dir, "plain_folder")
        os.makedirs(pkg)
        with open(os.path.join(pkg, "__init__.py"), "w", encoding="utf-8") as f:
            f.write("raise RuntimeError('the package was imported')\n")
        path = os.path.join(pkg, "entry.py")
        with open(path, "w", encoding="utf-8") as f:
            f.write("class E:\n    name = __name__\n\ndef make_engine(cat):\n    return E()\n")
        eng = RemoteEngine(path, DEFAULT_DIR, [self.blocked])
        self.addCleanup(eng.close)
        self.assertEqual(eng.name, "engine_under_test")

    def test_a_package_named_like_a_library_module_is_refused(self):
        trusted = [os.path.normcase(sys.prefix), os.path.normcase(sys.base_prefix)]
        for folder in ("json", "numpy"):
            with self.assertRaisesRegex(ImportError, "has the name of a module"):
                engine_loader(self._package(folder), trusted)


if __name__ == "__main__":
    unittest.main()

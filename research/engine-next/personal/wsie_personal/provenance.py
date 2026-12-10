"""What a results file needs to be reproduced: the exact command, the code
commit, and whether this folder had uncommitted changes when it ran."""

from __future__ import annotations

import os
import platform
import shlex
import subprocess
import sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _git(*args):
    try:
        r = subprocess.run(["git"] + list(args), cwd=HERE, capture_output=True, text=True, timeout=20)
        return r.stdout.strip() if r.returncode == 0 else None
    except (OSError, subprocess.SubprocessError):
        return None


def stamp():
    """Command line (script name and arguments, no paths), commit, and a
    dirty flag that covers this research folder only."""
    head = _git("rev-parse", "--short=12", "HEAD")
    dirty = _git("status", "--porcelain", "--untracked-files=no", "--", ".")
    return {
        "command": "python -I -B " + shlex.join([os.path.basename(sys.argv[0])] + sys.argv[1:]),
        "code": head or "unknown",
        "dirty": bool(dirty) if dirty is not None else None,
        "python": platform.python_version(),
    }

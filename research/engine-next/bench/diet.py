"""The diet hard filter: a fixed front stage shared by every engine.

It reuses the catalogue checker's pass logic (`statuses` and `passes` in
data/catalogue/tools/dish_check.py, the snapshot's own copy), so the harness
filter and the catalogue lint cannot drift apart. The harness computes
`context.allowed` here; engines receive the result and cannot change it.

Every dish an engine returns is then checked by `bench.safety_oracle`, which
shares no code with this file (see that module). Zero violations is a gate.

Drafts: the whole snapshot is `review.status == "draft"`, and the spec makes
every class of a draft "unknown", which fails every preset. The research
bench therefore filters as if each dish were approved (`as_approved=True`,
the checker's `eligible` and the Swift sim's `--as-approved`). Removal
condition: once dishes are approved, run with `as_approved=False`.
"""
from __future__ import annotations

import importlib.util
import os

from .catalogue import DEFAULT_DIR

_CHECKERS = {}


def checker(directory: str = DEFAULT_DIR):
    """The snapshot's dish_check module, loaded once per catalogue directory."""
    directory = os.path.abspath(directory)
    if directory not in _CHECKERS:
        path = os.path.join(directory, "tools", "dish_check.py")
        spec = importlib.util.spec_from_file_location(f"dish_check_{len(_CHECKERS)}", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        _CHECKERS[directory] = mod
    return _CHECKERS[directory]


def allowed_ids(catalogue, presets, as_approved: bool = True, opt_in: bool = False) -> frozenset:
    """Dish ids that pass every active preset."""
    dc = checker(catalogue.directory or DEFAULT_DIR)
    out = []
    for d in catalogue.dishes:
        approved = as_approved or d.get("review", {}).get("status") == "approved"
        st = dc.statuses(d, approved)
        if all(dc.passes(dc.PRESETS[p], st, opt_in) for p in presets):
            out.append(d["id"])
    return frozenset(out)


class AllowedCache:
    """allowed_ids per preset combination, computed once per catalogue."""

    def __init__(self, catalogue, as_approved=True):
        self.catalogue = catalogue
        self.as_approved = as_approved
        self._cache = {}

    def __call__(self, presets) -> frozenset:
        key = tuple(sorted(presets))
        if key not in self._cache:
            self._cache[key] = allowed_ids(self.catalogue, key, self.as_approved)
        return self._cache[key]

"""Engine sets for prototype runs (top-level so worker processes can pickle them).

The first engine in each set is the reference for paired differences.
"""
from dataclasses import replace

from .baseline import BaselineEngine
from .engine_next import NextConfig, NextEngine

GRIDS = NextConfig(name="grids", grid_cuisine=True, grid_format=True)


def _g(name, **kw):
    return replace(GRIDS, name=name, **kw)


def _set(sh, *cfgs, baseline=True):
    return ([BaselineEngine(sh)] if baseline else []) + [NextEngine(sh, c) for c in cfgs]


def baseline_only(sh):
    return [BaselineEngine(sh)]


def first_look(sh):
    """Which idea carries the gain: objective, then question kinds."""
    return _set(sh,
                NextConfig(name="bank_cap", stop="cap"),
                NextConfig(name="bank_voi"),
                NextConfig(name="cuisine_voi", grid_cuisine=True),
                GRIDS,
                _g("grids12", grid_sizes=(4, 6, 8, 12)),
                _g("grids_cards4", cards=4))


def selectors(sh):
    """Same questions; only the question score or the slate rule differs."""
    return _set(sh, GRIDS,
                _g("grids_eig_dish", selector="eig_dish"),
                _g("grids_eig_cell", selector="eig_cell"),
                _g("grids_mmr", slate="mmr"))


def stops(sh):
    """Value of one second of the user's time (success probability per second)."""
    return _set(sh, *[_g(f"grids_v{v}", value_per_second=v) for v in (0.002, 0.004, 0.006, 0.010, 0.015)],
                _g("grids_cap", stop="cap"))


def robustness(sh):
    """Answer model and kernel the engine assumes, against the same users."""
    return _set(sh, GRIDS,
                _g("grids_tau.5", tau=0.5),
                _g("grids_eps.25", eps=0.25),
                _g("grids_theta.75", theta=0.75),
                _g("grids_theta.85", theta=0.85),
                _g("grids_soft", theta=0.78, width=0.02))


def broad(sh):
    """Broad, uncertain acceptance (a craving fits many dishes, none for sure),
    noisy-or slate. Tests the hard sim >= 0.8 kernel against wider ones."""
    return _set(sh, GRIDS,
                _g("broad.7_max", theta=0.7, width=0.03, peak=0.6),
                _g("broad.7_nor", theta=0.7, width=0.03, peak=0.6, slate="noisy_or"),
                _g("broad.6_nor", theta=0.6, width=0.03, peak=0.5, slate="noisy_or"),
                _g("broad.6_nor_cards", theta=0.6, width=0.03, peak=0.5, slate="noisy_or", cards=4))


def diverse(sh):
    """Coverage slate with one pick per cuisine (or per cuisine+format family)."""
    return _set(sh,
                NextConfig(name="instant_mmr", cap=0, slate="mmr"),
                NextConfig(name="instant_cuisine", cap=0, distinct="cuisine"),
                GRIDS,
                _g("grids_dfamily", distinct="family"),
                _g("grids_dcuisine", distinct="cuisine"),
                _g("grids_dcuisine_cards", distinct="cuisine", cards=4))


def candidates(sh):
    """The designs left standing, run on every family and time model."""
    return _set(sh,
                NextConfig(name="instant_mmr", cap=0, slate="mmr"),
                GRIDS,
                _g("grids_mmr_cards", slate="mmr", cards=4),
                _g("grids_mmr_cards_v02", slate="mmr", cards=4, value_per_second=0.02),
                _g("grids_dcuisine_cards", distinct="cuisine", cards=4))


def final(sh):
    """The bet and its stop-rule neighbours, for the time-model and preset checks."""
    return _set(sh,
                NextConfig(name="instant_mmr", cap=0, slate="mmr"),
                _g("bet_v01", slate="mmr", cards=4, value_per_second=0.01),
                _g("bet_v02", slate="mmr", cards=4, value_per_second=0.02),
                _g("bet_v04", slate="mmr", cards=4, value_per_second=0.04))


def instant(sh):
    """No questions: the prior slate alone."""
    return _set(sh, NextConfig(name="instant_coverage", cap=0),
                NextConfig(name="instant_mmr", cap=0, slate="mmr"))

"""Baseline engine: a Python port of the shipping Swift DishEngine.

Source: engine branch commit ae06368 ("Learning by feature group, reasons
without repeats, sim --config"). Every Swift file and name cited in this
package refers to that commit. Moving the baseline to a newer engine means
porting the diff and rerunning the parity checks in
research/engine-next/parity/ (see its README).

The control arm of the engine-next comparison. It reproduces the Swift
engine bit for bit: same prior, planner, answer model, stop rule,
alternatives, wildcard, reasons, refinements, instant mode and learning.

Modules mirror the Swift files: dmath (DMath.swift), rng (SplitMix64.swift),
config (EngineConfig.swift), core (CatalogueIndex, Similarity, Planner),
prior (Prior.swift, Learning.swift), session (Session, Recommend, Instant).
"""
from engines.baseline.engine import BaselineEngine, BaselineSession, make_engine

__all__ = ["BaselineEngine", "BaselineSession", "make_engine"]

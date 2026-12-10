# heldout/ — OFF-LIMITS to prototype authors

This folder holds the held-out simulated-user parameters, persona split and
seeds for the final comparison table. If you write an engine: do not open,
read, import, copy or tune on anything here, and do not ask an agent to.
An engine tuned on it is disqualified.

Only the harness owner and the lead run `run_final.py`. Engine modules are
scanned before a run; any that names this folder or `bench.users` is refused.

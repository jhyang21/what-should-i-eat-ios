# heldout/ — OFF-LIMITS to prototype authors

This folder holds the code for the final comparison table. The held-out
personas, their grades and the world seed live in a private folder outside
the repo. If you write an engine: do not open,
read, import, copy or tune on anything here, and do not ask an agent to.
An engine tuned on it is disqualified.

Only the harness owner and the lead run `run_final.py`:

    python -I -B heldout/run_final.py PRIVATE_DIR --engine NAME=path/to/engine.py ...

It runs the full tier on the test personas in the private folder: first
sessions under each of the three time models, then lives. Worlds and every
user draw come from a held-out seed kept there; the repo holds only this
code. Results go to PRIVATE_DIR/final/<part>/ unless `--out` is given. Engine modules are
scanned before a run; any that names this folder or `bench.users` is refused.

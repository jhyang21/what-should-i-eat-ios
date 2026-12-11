# heldout/ — OFF-LIMITS to prototype authors

This folder holds the code for the final comparison table. The held-out
personas, their grades and the world seed live in a private folder outside
the repo. If you write an engine: do not open,
read, import, copy or tune on anything here, and do not ask an agent to.
An engine tuned on it is disqualified.

Only the harness owner and the lead run `run_final.py`:

    python -I -B heldout/run_final.py PRIVATE_DIR [--engine NAME ...]

It runs the full tier on the test personas in the private folder: first
sessions under each of the three time models at both noise rates, then
lives, then the coded verdict (`bench/verdict.py`) into `verdict.md` and
`verdict.json`. Worlds and every user draw come from a held-out seed kept
there; the repo holds only this code. Results go to PRIVATE_DIR/final/
unless `--out` is given. Engine modules are scanned before a run; any that
names this folder or `bench.users` is refused.

Guards (PREREGISTRATION.md amendments 8 and 9):
- `--engine` names engines in `frozen_engines.json`; with none, all of them
  run. The runner writes each engine folder from its listed commit into a
  new, empty directory, checks that its hash is the listed one, and runs it
  from there. `python -I -B bench/freeze.py --commit COMMIT FOLDER` hashes a
  commit by hand.
- The harness folder must have no uncommitted change; the run logs its
  commit.
- Every start is logged in `PRIVATE_DIR/final_runs.jsonl`; a fourth start is
  refused (one run and two restarts), whatever `--out` says.
- `writer_audit.py` scans the session transcripts of each prototype's
  writer for the private folder's name and records counts only, in
  `writer_audit.json`. Rerun it for any prototype that changes.

"""Run compare.py for every user family and diet case; write results/compare/.

Usage: run_compare_all.py [USERS] [SEED] [FAMILIES comma list] [PRESETS comma list, '-' = none] [SET]
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(os.path.dirname(HERE), "results", "compare")


def main():
    users = sys.argv[1] if len(sys.argv) > 1 else "400"
    seed = sys.argv[2] if len(sys.argv) > 2 else "1"
    fams = (sys.argv[3] if len(sys.argv) > 3 else "spec-e15,taste,taste-picky,taste-noisy,noisy").split(",")
    presets = (sys.argv[4] if len(sys.argv) > 4 else "-").split(",")
    cset = sys.argv[5] if len(sys.argv) > 5 else "main"
    os.makedirs(OUT, exist_ok=True)
    for pre in presets:
        for fam in fams:
            tag = f"{fam}_{pre.replace('+', '-') if pre != '-' else 'none'}_s{seed}"
            if cset != "main":
                tag = f"{cset}_{tag}"
            prefix = os.path.join(OUT, tag)
            r = subprocess.run([sys.executable, "-I", "-B", os.path.join(HERE, "compare.py"), fam, pre, users, seed,
                                prefix, cset], capture_output=True, text=True)
            with open(prefix + ".txt", "w") as f:
                f.write(r.stdout + r.stderr)
            print(r.stdout[-2500:] + r.stderr[-1500:], flush=True)


if __name__ == "__main__":
    main()

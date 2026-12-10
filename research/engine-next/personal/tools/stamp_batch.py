"""One-off: write the command and code commit into the result files of the
first run_all.sh batch, which ran before exp_life.py recorded them itself.

The batch ran at commit bc46d73 with a working tree whose engine behaviour
equals ea25d10 (the later edits closed file handles and changed a
docstring). Users 0-19 of fam_default (5 engines) and fam_population
(2 engines) were rerun at ea25d10 and matched byte for byte.

    python -I -B tools/stamp_batch.py      (from the personal folder)
"""

import json
import os
import shlex

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NOTE = ("batch run_all.sh ran at bc46d73 with a working tree whose engine behaviour equals ea25d10; "
        "users 0-19 of fam_default (5 engines) and fam_population (2 engines) reproduced byte-identical at ea25d10")
ENV = {"PY": "python -I -B", "U": "200", "D": "150", "E": "baseline personal oracle"}


def main():
    with open(os.path.join(ROOT, "run_all.sh"), encoding="utf-8") as f:
        src = f.read().replace("\\\n", " ")
    for line in src.splitlines():
        line = line.strip()
        if not line.startswith("$PY exp_life.py"):
            continue
        for k, v in ENV.items():
            line = line.replace("$" + k, v)
        args = shlex.split(line)[3:]
        out = args[1]
        path = os.path.join(ROOT, "results", out + ".json")
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        cmd = "python -I -B " + shlex.join(args)
        runs = {spec: {"command": cmd, "code": "ea25d10", "dirty": False, "python": "3.14.0", "note": NOTE}
                for spec in args[5:]}
        assert set(runs) == {k for k in data if k != "meta"}, out
        data["meta"]["runs"] = runs
        with open(path, "w", encoding="utf-8") as f:
            json.dump(data, f, separators=(",", ":"))
        print(out, len(runs))


if __name__ == "__main__":
    main()

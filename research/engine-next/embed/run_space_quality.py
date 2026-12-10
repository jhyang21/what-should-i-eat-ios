"""Dish-space quality check. Writes results/space_quality.txt.

python -I -B run_space_quality.py
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import catalogue  # noqa: E402
import quality  # noqa: E402
import space  # noqa: E402
import stats  # noqa: E402

STRUCTURED = ["cuisine", "family", "format", "course", "protein", "texture", "attr", "slot", "season"]


def acc(s, cat, rows):
    return quality.triplet_accuracy(s, cat, rows)[0]


def boot_ci(s, cat, rows, seed=7):
    vals = []
    for a, b, c in rows:
        i, j, k = cat.index[a], cat.index[b], cat.index[c]
        d = s.S[i][j] - s.S[i][k]
        vals.append(1.0 if d > 1e-12 else (0.5 if abs(d) <= 1e-12 else 0.0))
    return stats.mean_ci(vals, seed=seed)


def learn_weights(cat, blocks, rows, folds=5, rounds=3):
    """Coordinate search over block weights on triplet accuracy, with
    k-fold cross-validation. Returns held-out accuracy and the weights fit
    on all rows (for reading only; they are fit to one author's
    judgments)."""
    grid = [0.0, 0.25, 0.5, 1.0, 2.0]

    def fit(train):
        w = dict(space.DEFAULT_WEIGHTS)
        best = acc(space.hand_space(cat, w, blocks=blocks)[0], cat, train)
        for _ in range(rounds):
            for b in space.BLOCKS:
                for g in grid:
                    t = dict(w)
                    t[b] = g
                    if sum(t.values()) == 0:
                        continue
                    a = acc(space.hand_space(cat, t, blocks=blocks)[0], cat, train)
                    if a > best + 1e-9:
                        best, w = a, t
        return w
    held = []
    for f in range(folds):
        test = rows[f::folds]
        train = [r for k, r in enumerate(rows) if k % folds != f]
        w = fit(train)
        s = space.hand_space(cat, w, blocks=blocks)[0]
        for r in test:
            held.append(acc(s, cat, [r]))
    return sum(held) / len(held), fit(rows)


def main():
    cat = catalogue.load()
    cross, within = quality.load_triplets()
    blocks = space.block_features(cat)
    out = []

    def row(name, s):
        m, lo, hi = boot_ci(s, cat, cross)
        out.append(f"{name:34s} cross {m:.3f} [{lo:.3f}, {hi:.3f}]   within {acc(s, cat, within):.3f}")

    spec = space.spec_space(cat)
    hand, _ = space.hand_space(cat, blocks=blocks)
    row("spec (current engine similarity)", spec)
    row("hand (all blocks, default weights)", hand)
    row("structured only (no ingr, no text)",
        space.hand_space(cat, {"ingredient": 0, "text": 0}, blocks=blocks)[0])
    row("structured + ingredients", space.hand_space(cat, {"text": 0}, blocks=blocks)[0])
    row("structured + text", space.hand_space(cat, {"ingredient": 0}, blocks=blocks)[0])
    row("ingredients only", space.hand_space(cat, {b: 0 for b in space.BLOCKS if b != "ingredient"}, blocks=blocks)[0])
    row("text only", space.hand_space(cat, {b: 0 for b in space.BLOCKS if b != "text"}, blocks=blocks)[0])
    out.append("-- drop one block from hand --")
    for b in space.BLOCKS:
        row(f"hand minus {b}", space.hand_space(cat, {b: 0}, blocks=blocks)[0])
    out.append("-- factor models --")
    pb = space.ppmi_blocks(cat, blocks, k=24)
    row("hand, ingredients via PPMI-SVD 24", space.hand_space(cat, blocks=pb)[0])
    row("hand, PPMI-SVD ingr, no text", space.hand_space(cat, {"text": 0}, blocks=pb)[0])
    pcas = {}
    for k in (8, 16, 32):
        s, ex = space.kpca_space(hand.S, k, f"pca{k}")
        pcas[k] = s
        row(f"kernel PCA of hand, k={k} (var {ex:.2f})", s)
    sp, ex = space.kpca_space(space.hand_space(cat, {"ingredient": 0, "text": 0}, blocks=blocks)[0].S, 16, "pca16s")
    row(f"kernel PCA of structured, k=16 ({ex:.2f})", sp)
    out.append("-- learned block weights (5-fold CV on cross triplets) --")
    cv, w = learn_weights(cat, blocks, cross)
    out.append(f"held-out cross accuracy {cv:.3f}; weights fit on all: "
               + ", ".join(f"{k}={v}" for k, v in sorted(w.items())))
    out.append("")
    out.append("== failures, hand ==")
    for f in quality.triplet_accuracy(hand, cat, cross)[1]:
        out.append(f"  {f}")
    out.append("== failures, kernel PCA 16 ==")
    for f in quality.triplet_accuracy(pcas[16], cat, cross)[1]:
        out.append(f"  {f}")
    out.append("")
    for s in (spec, hand, pcas[16]):
        out.append(f"== nearest neighbours: {s.name} ==")
        out.extend("  " + x for x in quality.neighbours_text(s, cat))
    out.append("")
    out.append("== clusters, kernel PCA 16, k-medoids k=24 ==")
    groups = quality.kmedoids(pcas[16], 24)
    cuis = [d["cuisines"][0] for d in cat.dishes]
    fam = [cat.cuisine_family[d["cuisines"][0]] for d in cat.dishes]
    fmt = [d["format"] for d in cat.dishes]
    crs = [d["course"] for d in cat.dishes]
    out.append(f"purity cuisine {quality.cluster_purity(groups, cuis):.2f} family {quality.cluster_purity(groups, fam):.2f} "
               f"format {quality.cluster_purity(groups, fmt):.2f} course {quality.cluster_purity(groups, crs):.2f}")
    for m in sorted(groups, key=lambda m: cat.dishes[m]["id"]):
        g = groups[m]
        out.append(f"  [{cat.dishes[m]['id']}] n={len(g)}: " + ", ".join(cat.dishes[i]["id"] for i in g[:14])
                   + (" ..." if len(g) > 14 else ""))
    gs = quality.kmedoids(spec, 24)
    out.append(f"spec space k-medoids 24 purity: cuisine {quality.cluster_purity(gs, cuis):.2f} "
               f"family {quality.cluster_purity(gs, fam):.2f} format {quality.cluster_purity(gs, fmt):.2f} "
               f"course {quality.cluster_purity(gs, crs):.2f}")
    out.append("")
    out.append("== analogies a - b + c, kernel PCA 16 ==")
    for a, b, c, exp in quality.ANALOGIES:
        got = quality.analogy(pcas[16], cat, a, b, c)
        mark = "" if exp is None else ("  OK" if got[0] == exp else f"  MISS (wanted {exp})")
        out.append(f"  {a} - {b} + {c} -> {', '.join(got)}{mark}")
    os.makedirs(os.path.join(HERE, "results"), exist_ok=True)
    with open(os.path.join(HERE, "results", "space_quality.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")
    print("\n".join(out))


if __name__ == "__main__":
    main()

"""Views: several dish spaces, each built from one aspect of the catalogue.

A user who wants "something like this" may mean like it in every way, or
only in cuisine, in form (noodles, soup, handheld), in ingredients, in feel
(the hand-set attributes) or in what the words say. The engine keeps one
similarity matrix per view and lets the user's card picks show which view
they follow. A user whose taste ignores the hand-set attributes can then
still be served through the other views.

Each view's similarities are turned into within-row percentile ranks
(R[t][d] in [0, 1], R[t][t] = 1) so one choice model and one "acceptable"
rule fit every view; raw cosines have very different spreads per view.

The weights below were written down before any evaluation, from the block
meanings alone. Owner: this prototype. Removal condition: replace with
weights fitted on real card picks (REPORT.md, "What the catalogue needs").
"""
import space

VIEWS = {
    "whole": dict(space.DEFAULT_WEIGHTS),
    "cuisine": {"cuisine": 1.0, "family": 0.5},
    "form": {"format": 1.0, "course": 0.6, "texture": 0.4},
    "ingredients": {"ingredient": 1.0, "protein": 0.6},
    "feel": {"attr": 1.0, "texture": 0.3},
    "words": {"text": 1.0},
}
VIEW_NAMES = tuple(VIEWS)


def rank_rows(S):
    """Row-wise percentile rank, ties share their mean rank."""
    n = len(S)
    out = []
    for t in range(n):
        row = S[t]
        order = sorted(range(n), key=lambda j: row[j])
        r = [0.0] * n
        i = 0
        while i < n:
            j = i
            while j + 1 < n and row[order[j + 1]] == row[order[i]]:
                j += 1
            v = ((i + j) / 2) / (n - 1) if n > 1 else 1.0
            for k in range(i, j + 1):
                r[order[k]] = v
            i = j + 1
        r[t] = 1.0
        out.append(r)
    return out


# Extra spaces for ablations only: the current engine's similarity, and a
# 16-dimensional kernel PCA of the whole view.
ABLATION_VIEWS = ("spec", "pca16")


def build(cat, names=VIEW_NAMES, blocks=None):
    """{view name: (raw similarity S, rank matrix R)}."""
    blocks = blocks or space.block_features(cat)
    out = {}
    for name in names:
        if name == "spec":
            S = space.spec_space(cat).S
        elif name == "pca16":
            whole = out["whole"][0] if "whole" in out else space.hand_space(cat, blocks=blocks)[0].S
            S = space.kpca_space(whole, 16, "pca16")[0].S
        else:
            S = space.hand_space(cat, weights={b: 0.0 for b in space.BLOCKS} | VIEWS[name], name=name,
                                 blocks=blocks)[0].S
        out[name] = (S, rank_rows(S))
    return out

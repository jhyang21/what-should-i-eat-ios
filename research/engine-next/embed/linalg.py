"""Small dense and sparse linear algebra in the standard library.

numpy is not installed on the research machine, and the phone port wants
plain loops anyway, so everything here is explicit.
"""
import math
from operator import mul


def dot(a, b):
    return sum(map(mul, a, b))


def norm(a):
    return math.sqrt(dot(a, a))


def unit(a):
    n = norm(a)
    return [x / n for x in a] if n > 0 else list(a)


def sparse_dot(a, b):
    if len(a) > len(b):
        a, b = b, a
    return sum(v * b[k] for k, v in a.items() if k in b)


def sparse_norm(a):
    return math.sqrt(sum(v * v for v in a.values()))


def matvec(m, v):
    return [dot(row, v) for row in m]


def gram_schmidt(vs):
    out = []
    for v in vs:
        w = list(v)
        for u in out:
            c = dot(w, u)
            w = [x - c * y for x, y in zip(w, u)]
        n = norm(w)
        if n > 1e-12:
            out.append([x / n for x in w])
    return out


def jacobi_eigen(a, sweeps=60):
    """All eigenpairs of a small symmetric matrix (list of lists).
    Returns (values, vectors as columns-in-rows: vectors[k] is the k-th)."""
    n = len(a)
    a = [row[:] for row in a]
    v = [[1.0 if i == j else 0.0 for j in range(n)] for i in range(n)]
    for _ in range(sweeps):
        off = sum(a[i][j] ** 2 for i in range(n) for j in range(n) if i != j)
        if off < 1e-22:
            break
        for p in range(n):
            for q in range(p + 1, n):
                if abs(a[p][q]) < 1e-300:
                    continue
                theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
                t = (1 if theta >= 0 else -1) / (abs(theta) + math.sqrt(theta * theta + 1))
                c = 1 / math.sqrt(t * t + 1)
                s = t * c
                for k in range(n):
                    akp, akq = a[k][p], a[k][q]
                    a[k][p] = c * akp - s * akq
                    a[k][q] = s * akp + c * akq
                for k in range(n):
                    apk, aqk = a[p][k], a[q][k]
                    a[p][k] = c * apk - s * aqk
                    a[q][k] = s * apk + c * aqk
                for k in range(n):
                    vkp, vkq = v[k][p], v[k][q]
                    v[k][p] = c * vkp - s * vkq
                    v[k][q] = s * vkp + c * vkq
    vals = [a[i][i] for i in range(n)]
    vecs = [[v[k][i] for k in range(n)] for i in range(n)]
    order = sorted(range(n), key=lambda i: -vals[i])
    return [vals[i] for i in order], [vecs[i] for i in order]


def top_eigen(m, k, iters=60, seed=1, extra=8, by_magnitude=False):
    """Top-k eigenpairs of a symmetric n x n matrix by subspace iteration
    with Rayleigh-Ritz. Deterministic for a seed. When `by_magnitude`, the
    iteration runs on m and keeps the largest |eigenvalue|."""
    n = len(m)
    b = min(n, k + extra)
    state = seed * 2654435761 % 2**32 or 1
    q = []
    for _ in range(b):
        row = []
        for _ in range(n):
            state = (1103515245 * state + 12345) % 2**31
            row.append(state / 2**31 - 0.5)
        q.append(row)
    q = gram_schmidt(q)
    for _ in range(iters):
        z = [matvec(m, v) for v in q]
        q = gram_schmidt(z)
    z = [matvec(m, v) for v in q]
    small = [[dot(q[i], z[j]) for j in range(len(q))] for i in range(len(q))]
    vals, vecs = jacobi_eigen(small)
    order = sorted(range(len(vals)), key=lambda i: -(abs(vals[i]) if by_magnitude else vals[i]))[:k]
    outv, outx = [], []
    for i in order:
        x = [0.0] * n
        for j, c in enumerate(vecs[i]):
            if c:
                qj = q[j]
                x = [xx + c * y for xx, y in zip(x, qj)]
        outv.append(vals[i])
        outx.append(x)
    return outv, outx


def double_centre(k):
    n = len(k)
    rm = [sum(r) / n for r in k]
    tm = sum(rm) / n
    return [[k[i][j] - rm[i] - rm[j] + tm for j in range(n)] for i in range(n)]

"""Port of DishCatalogue/DMath.swift: platform-independent exp and log.

The Swift engine never calls the C library's exp/log; it uses these series,
built from + - * / and exact scaling by powers of two. Python floats are the
same IEEE 754 doubles, so the same operations in the same order give the
same bits. Do not "simplify" any expression here: the order of operations
is the contract.
"""
from __future__ import annotations

import math

# DMath.swift: ln2Hi, ln2Lo, ln2, sqrt2 (the same literals).
LN2_HI = 6.93147180369123816490e-01
LN2_LO = 1.90821492927058770002e-10
LN2 = 0.693147180559945309417232121458
SQRT2 = 1.41421356237309504880

INF = float("inf")
NAN = float("nan")


def _rounded(y: float) -> float:
    """Swift `Double.rounded()`: to nearest, halves away from zero."""
    t = float(math.trunc(y))
    f = y - t            # exact
    if f >= 0.5:
        t += 1.0
    elif f <= -0.5:
        t -= 1.0
    return t


def _scale(x: float, k: int) -> float:
    """DMath.scale: x * 2^k, stepping through the extremes in two multiplies."""
    if k > 1023:
        return x * math.ldexp(1.0, 1023) * math.ldexp(1.0, k - 1023)
    if k < -1022:
        return x * math.ldexp(1.0, -1022) * math.ldexp(1.0, k + 1022)
    return x * math.ldexp(1.0, k)


def exp(x: float) -> float:
    if x != x:
        return x
    if x > 709.78:        # DMath.exp overflow guard
        return INF
    if x < -745.2:        # DMath.exp underflow guard
        return 0.0
    k = _rounded(x / LN2)
    r = (x - k * LN2_HI) - k * LN2_LO
    # Taylor series to r^14 / 14! (DMath.exp).
    term = 1.0
    s = 1.0
    n = 1.0
    while n <= 14:
        term = term * r / n
        s += term
        n += 1
    return _scale(s, int(k))


def log(x: float) -> float:
    if x != x or x < 0:
        return NAN
    if x == 0:
        return -INF
    if x == INF:
        return x
    m, e = math.frexp(x)  # Swift significand in [1, 2) = 2m; exponent = e - 1
    m *= 2.0
    e -= 1
    if m > SQRT2:
        m /= 2
        e += 1
    s = (m - 1) / (m + 1)
    s2 = s * s
    power = s
    total = s
    k = 3.0
    while k <= 23:        # atanh series to s^23 (DMath.log)
        power *= s2
        total += power / k
        k += 2
    fe = float(e)
    return (fe * LN2_HI + 2 * total) + fe * LN2_LO


def log2(x: float) -> float:
    return log(x) / LN2


def sigmoid(x: float) -> float:
    return 1 / (1 + exp(-x))

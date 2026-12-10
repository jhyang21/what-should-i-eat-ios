"""SplitMix64, bit-for-bit the same as `DishEngine/SplitMix64.swift`.

Every random draw in this package goes through it, so a seed fixes a run.
"""

MASK = (1 << 64) - 1


class SplitMix64:
    __slots__ = ("state",)

    def __init__(self, seed: int):
        self.state = seed & MASK

    def next(self) -> int:
        self.state = (self.state + 0x9E3779B97F4A7C15) & MASK
        z = self.state
        z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK
        z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK
        return z ^ (z >> 31)

    def next_double(self) -> float:
        return (self.next() >> 11) * (1.0 / 9007199254740992.0)

    def next_int(self, bound: int) -> int:
        if bound <= 0:
            raise ValueError("bound must be positive")
        limit = MASK - MASK % bound
        while True:
            x = self.next()
            if x < limit:
                return x % bound

    def normal(self) -> float:
        """Standard normal by Box-Muller (one value per two uniforms)."""
        import math

        u1 = self.next_double()
        u2 = self.next_double()
        u1 = max(u1, 1e-300)
        return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2)

    def choice_weighted(self, weights) -> int:
        total = 0.0
        for w in weights:
            total += w
        r = self.next_double() * total
        acc = 0.0
        for k, w in enumerate(weights):
            acc += w
            if r < acc:
                return k
        return len(weights) - 1


def derive(seed: int, stream: int) -> int:
    """A child seed for a named sub-stream (same as `SplitMix64.derive`)."""
    m = SplitMix64((seed ^ ((stream * 0xD6E8FEB86659FD93) & MASK)) & MASK)
    return m.next()

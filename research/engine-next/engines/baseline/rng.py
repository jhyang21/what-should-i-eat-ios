"""Port of DishEngine/SplitMix64.swift, bit for bit.

The engine's only randomness. Every constant is the Swift file's.
"""
from __future__ import annotations

MASK = (1 << 64) - 1
GOLDEN = 0x9E3779B97F4A7C15      # SplitMix64.next increment
MIX1 = 0xBF58476D1CE4E5B9        # SplitMix64.next first multiplier
MIX2 = 0x94D049BB133111EB        # SplitMix64.next second multiplier
STREAM = 0xD6E8FEB86659FD93      # SplitMix64.derive stream multiplier
DAY = 0x100000001B3              # SplitMix64.seed day multiplier
TWO_53 = 9007199254740992.0      # SplitMix64.nextDouble divisor


class SplitMix64:
    __slots__ = ("state",)

    def __init__(self, seed: int):
        self.state = seed & MASK

    def next(self) -> int:
        self.state = (self.state + GOLDEN) & MASK
        z = self.state
        z = ((z ^ (z >> 30)) * MIX1) & MASK
        z = ((z ^ (z >> 27)) * MIX2) & MASK
        return z ^ (z >> 31)

    def next_double(self) -> float:
        """Uniform in [0, 1), 53 random bits."""
        return float(self.next() >> 11) * (1.0 / TWO_53)

    def next_int(self, bound: int) -> int:
        """Uniform in 0..<bound without modulo bias."""
        if bound <= 0:
            raise ValueError("bound must be positive")
        limit = MASK - MASK % bound
        while True:
            x = self.next()
            if x < limit:
                return x % bound

    @staticmethod
    def seed(day: int, counter: int) -> int:
        mixer = SplitMix64((day & MASK) * DAY)
        mixer.state ^= counter & MASK
        return mixer.next()

    @staticmethod
    def derive(seed: int, stream: int) -> int:
        """A child seed for a named sub-stream."""
        return SplitMix64((seed & MASK) ^ ((stream * STREAM) & MASK)).next()

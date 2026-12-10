"""The on-device event log (spec section 6): append-only, newest last."""

from __future__ import annotations

from collections import namedtuple

IMPRESSION = "impression"
ACCEPTED = "accepted"
SAVED = "saved"
DIRECTIONS = "directions"
EATEN = "confirmedEaten"
REJECTED = "rejected"
TYPES = (IMPRESSION, ACCEPTED, SAVED, DIRECTIONS, EATEN, REJECTED)
TAKEN = (EATEN, ACCEPTED, DIRECTIONS)

# dish: catalogue index; t: local minutes since day 0; slot: dominant slot id
# at the time; mode: "guided" | "instant"; session: a per-session counter so
# one session's events can be grouped (the spec's log has no such field; see
# REPORT.md, "What the event log must record").
Event = namedtuple("Event", "dish type t slot mode session")


def clean(history, now, max_events=1000, max_days=365):
    """Events in [now - max_days, now], at most `max_events`, oldest first."""
    kept = [e for e in history if 0 <= now - e.t <= max_days * 1440]
    kept.sort(key=lambda e: e.t)
    if len(kept) > max_events:
        kept = kept[-max_events:]
    return kept

"""JSON encoding of the interface types, for the engine host pipe."""
import base64

from . import interface as I

_TYPES = {c.__name__: c for c in (I.HistoryEvent, I.Context, I.Option, I.Question, I.Answer, I.Pick,
                                  I.Recommendation, I.NoDishes, I.Ask, I.NoImprovement, I.Refinement)}


def enc(x):
    if x is None or isinstance(x, (bool, int, float, str)):
        return x
    if isinstance(x, bytes):
        return {"$b": base64.b64encode(x).decode()}
    if isinstance(x, frozenset):
        return {"$fs": sorted(x)}
    if isinstance(x, (tuple, list)):
        return [enc(v) for v in x]
    if isinstance(x, dict):
        return {"$d": {k: enc(v) for k, v in x.items()}}
    name = type(x).__name__
    if name in _TYPES:
        return {"$t": name, **{k: enc(v) for k, v in vars(x).items()}}
    raise TypeError(f"cannot send {name}")


def dec(x):
    if isinstance(x, list):
        return tuple(dec(v) for v in x)
    if not isinstance(x, dict):
        return x
    if "$b" in x:
        return base64.b64decode(x["$b"])
    if "$fs" in x:
        return frozenset(x["$fs"])
    if "$d" in x:
        return {k: dec(v) for k, v in x["$d"].items()}
    cls = _TYPES[x["$t"]]
    return cls(**{k: dec(v) for k, v in x.items() if k != "$t"})

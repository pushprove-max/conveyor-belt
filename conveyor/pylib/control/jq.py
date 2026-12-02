# SPDX-License-Identifier: Apache-2.0
"""The few jq meanings the ported helpers of lib/control.sh, lib/paths.sh and lib/preset.sh read their values with
(seats.py, routes.py, presets.py), so each gives what the jq it stands for gives: .k (dot()), x // y (alt()), ==
(same()), index on a list (index()), getpath, setpath, and Fails where that jq fails. A value is one core.load()
reads; a function here never changes the value it is given."""
from .checks import isnum


class Fails(Exception):
    """The jq this port stands for fails on its input here (an error outside a try)."""


def dot(x, k):
    """jq's .k (or .[n] of a list): null of null, the value under k (null with none); Fails for any other."""
    if x is None:
        return None
    if isinstance(x, dict) and isinstance(k, str):
        return x.get(k)
    if isinstance(x, list) and isinstance(k, int):
        return x[k] if -len(x) <= k < len(x) else None
    raise Fails(f"cannot index {type(x).__name__} with {k!r}")


def alt(x, y):
    """jq's x // y: y when x is null or false."""
    return y if x is None or x is False else x


def canon(v):
    """v as jq's == sees it: a number by its value (1 and 1.0 the same), true and false not numbers."""
    if isinstance(v, bool) or v is None:
        return ("b", v)
    if isnum(v):
        return ("n", float(v))
    if isinstance(v, str):
        return ("s", v)
    if isinstance(v, list):
        return ("a", tuple(canon(x) for x in v))
    return ("o", tuple(sorted((k, canon(x)) for k, x in v.items())))


def same(a, b):
    """jq's a == b."""
    return canon(a) == canon(b)


def index(xs, v):
    """jq's index(v) on the list xs: the first place of an item == v; None with none."""
    c = canon(v)
    return next((i for i, x in enumerate(xs) if canon(x) == c), None)


def first(xs):
    """jq's first of a list: None for none."""
    return xs[0] if xs else None


def getpath(x, path):
    """jq's getpath(path): null past a null; Fails through a value that is not an object."""
    for k in path:
        x = dot(x, k)
    return x


def setpath(x, path, v):
    """jq's setpath(path; v): a copy of x with v at path, each object on the way copied (a null made one); Fails
    through a value that is not an object."""
    if not path:
        return v
    if x is not None and not isinstance(x, dict):
        raise Fails(f"cannot index {type(x).__name__} with {path[0]!r}")
    out = dict(x or {})
    out[path[0]] = setpath(out.get(path[0]), path[1:], v)
    return out


def text(v, dump):
    """jq's "\\(v)": a string as it is, any other value as dump() writes it."""
    return v if isinstance(v, str) else dump(v)

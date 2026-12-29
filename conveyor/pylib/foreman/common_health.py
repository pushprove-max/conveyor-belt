# SPDX-License-Identifier: Apache-2.0
"""Card rows shared by the Foreman's health and kept snapshot reads."""
from ..snapshot.jqv import gsub, tostring


def _cardrow(x, why):
    """A blocked card as blocked_now gives it: {ref, card, since, why}, its ref its name or "#<issue>"."""
    n = x.get("name")
    return {"ref": n if isinstance(n, str) else "#" + tostring(x.get("issue")), "card": x.get("card"),
            "since": x.get("since"), "why": why}


def _reason(x):
    return gsub(tostring(x.get("reason")), r"\s+", " ")[:240]


def _health(h):
    """blocked_now's lists of one record's health: (blocked and asks, or None; waiting, or None)."""
    b = w = None
    if isinstance(h.get("blocked"), list):
        asks = h.get("asks") if isinstance(h.get("asks"), list) else []
        b = [_cardrow(x, _reason(x)) for x in h["blocked"] if isinstance(x, dict)] + [
            _cardrow(x, "asks: " + gsub(x["question"], r"\s+", " ")[:200]) for x in asks
            if isinstance(x, dict) and isinstance(x.get("question"), str)]
    if isinstance(h.get("waiting"), list):
        w = [_cardrow(x, _reason(x)) for x in h["waiting"] if isinstance(x, dict)]
    return b, w

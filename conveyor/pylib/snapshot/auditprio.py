# SPDX-License-Identifier: Apache-2.0
"""Read canonical audit condition priorities from lib/codeaudit.sh and sort open findings."""
import json
import os
import re

CODEAUDIT_SH = os.path.join(
    os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "lib", "codeaudit.sh"
)
_CA_SUB_RE = re.compile(r"^\s*CA_SUB=([a-z]+)\s*(?:#.*)?$")
_CA_PRIO_RE = re.compile(r"^\s*CA_PRIORITY='(.+)'\s*(?:#.*)?$")
_CACHE = None


def parse_priorities(text, source, required=()):
    """Read CA_SUB / CA_PRIORITY pairs from lib/codeaudit.sh as the one priority map for all audits."""
    out = {}
    sub = None
    for lineno, line in enumerate(text.splitlines(), 1):
        m_sub = _CA_SUB_RE.match(line)
        if m_sub:
            if sub is not None:
                raise ValueError(f"{source}:{lineno}: CA_SUB={sub!r} missing CA_PRIORITY before next CA_SUB")
            sub = m_sub.group(1)
            continue
        if "CA_PRIORITY=" in line:
            m_prio = _CA_PRIO_RE.match(line)
            if not m_prio:
                raise ValueError(f"{source}:{lineno}: unsupported CA_PRIORITY syntax")
            if sub is None or sub in out:
                raise ValueError(f"{source}:{lineno}: unexpected CA_PRIORITY for {sub!r}")
            try:
                data = json.loads(m_prio.group(1))
            except ValueError as exc:
                raise ValueError(f"{source}:{lineno}: invalid CA_PRIORITY JSON for {sub!r}: {exc}") from exc
            if (not isinstance(data, dict) or not data
                    or not all(isinstance(k, str) and k and type(v) is int and v >= 0 for k, v in data.items())):
                raise ValueError(f"{source}:{lineno}: invalid CA_PRIORITY map for {sub!r}")
            out[sub] = data
            sub = None
    if sub is not None:
        raise ValueError(f"{source}: CA_SUB={sub!r} missing CA_PRIORITY")
    missing = sorted(set(required) - set(out))
    if missing:
        raise ValueError(f"{source}: missing CA_PRIORITY for {', '.join(missing)}")
    return out


def load_priorities(required=()):
    """Return {subdir: {condition: int}} parsed from lib/codeaudit.sh, cached by file signature."""
    global _CACHE
    path = CODEAUDIT_SH
    st = os.stat(path)
    sig = (path, st.st_mtime_ns, st.st_size)
    if _CACHE is not None and _CACHE[0] == sig:
        parsed = _CACHE[1]
    else:
        with open(path, encoding="utf-8") as stream:
            parsed = parse_priorities(stream.read(), path, required=required)
        _CACHE = (sig, parsed)
    missing = sorted(set(required) - set(parsed))
    if missing:
        raise ValueError(f"{path}: missing CA_PRIORITY for {', '.join(missing)}")
    return parsed


def effective_condition(subdir, item):
    if subdir == "perf" and item.get("profileState") == "fresh":
        measured = item.get("measured")
        if isinstance(measured, dict) and measured.get("state") == "hot":
            return "Measured hot"
    return item.get("condition")


def recent(item):
    return max((v for k, v in item.items() if k.endswith("At") and isinstance(v, str)), default="")


def sort_open(items, subdir, recent_fn=recent, required=()):
    """Sort open audit findings in place by effective priority asc, recency desc, then pairId asc."""
    prios = load_priorities(required=required)[subdir]

    def prio_key(item):
        cond = effective_condition(subdir, item)
        return (0, prios[cond]) if isinstance(cond, str) and cond in prios else (1, 0)

    items.sort(key=lambda x: x["pairId"])
    items.sort(key=recent_fn, reverse=True)
    items.sort(key=prio_key)
    return items

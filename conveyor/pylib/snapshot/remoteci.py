# SPDX-License-Identifier: Apache-2.0
"""Remote CI snapshot validation and CI repair Needs-you reader (moved from healthin.py to stay under 1000 lines)."""
import os

from .facts import PackError, readjson, readtext
from .jqv import loads

CI_STATES = frozenset({"green", "pending", "red", "missing", "unavailable", "none", "unknown"})
CI_REPAIR_STATUSES = frozenset({
    "filed", "open", "waiting-push", "filed-before", "superseded", "limit",
    "off", "unreadable", "missing", "unavailable", "pending", "green", "error",
})


def _ci_unknown(reason="remote CI status is unavailable"):
    return {"mode": "unknown", "state": "unknown", "reason": reason}


def _normalize_repair(raw):
    if not isinstance(raw, dict):
        return None
    enabled = raw.get("enabled")
    if enabled is not None and not isinstance(enabled, bool):
        return None
    checks_raw = raw.get("checks")
    if not isinstance(checks_raw, dict):
        return None
    checks = {}
    for name, item in checks_raw.items():
        if not isinstance(name, str) or not name or not isinstance(item, dict):
            continue
        status = item.get("status")
        if status not in CI_REPAIR_STATUSES:
            continue
        card = item.get("card")
        lr = item.get("landedInRow")
        ny = item.get("needsYou")
        url = item.get("url")
        reason = item.get("reason")
        checks[name] = {
            "status": status,
            "card": card if isinstance(card, str) and card else None,
            "landedInRow": lr if isinstance(lr, int) and not isinstance(lr, bool) and lr >= 0 else None,
            "needsYou": ny is True,
            "url": url if isinstance(url, str) else "",
            "reason": reason if isinstance(reason, str) else "",
        }
    return {"enabled": enabled, "checks": checks, **({"maxFixes": raw["maxFixes"]} if _count(raw.get("maxFixes")) else {})}


def _count(v):
    return isinstance(v, int) and not isinstance(v, bool) and v > 0


def withcards(ci, lines):
    """ci with cards, how many landed cards went out in its push (lines: the card lines, one pushed line a
    card); as it is when no line names that commit, as after a pull request merged on GitHub."""
    n = len({x.get("card") for x in lines if x.get("step") == "pushed" and x.get("head") == ci["sha"]}) if ci.get("sha") else 0
    return {**ci, "cards": n} if n else ci


def normalize_remote_ci(raw):
    """Validate and normalize a remoteCi payload from a snapshot or feed; missing or malformed data never yields green."""
    if not isinstance(raw, dict):
        return _ci_unknown()
    mode = raw.get("mode")
    if mode == "off":
        return {"mode": "off"}
    if mode == "unconfigured":
        return {"mode": "unconfigured"}
    if mode == "unknown":
        r = raw.get("reason")
        return _ci_unknown(r if isinstance(r, str) and r else "remote CI status is unavailable")
    if mode != "on":
        return _ci_unknown("remote CI feed has an unrecognized mode")
    state = raw.get("state")
    names = raw.get("names")
    checks = raw.get("checks")
    sha = raw.get("sha")
    reason = raw.get("reason")
    url = raw.get("url")
    unp = raw.get("unpushed")
    if (
        state not in CI_STATES
        or not isinstance(names, list)
        or not all(isinstance(x, str) for x in names)
        or not isinstance(checks, list)
        or not isinstance(sha, str)
        or not isinstance(reason, str)
        or not isinstance(url, str)
        or (unp is not None and (isinstance(unp, bool) or not isinstance(unp, int) or unp < 0))
        or (state == "green" and not sha)
    ):
        return {
            "mode": "on", "sha": sha if isinstance(sha, str) else "", "names": [],
            "state": "unavailable", "reason": "cached CI feed is malformed", "url": "",
            "checks": [], "unpushed": None,
        }
    out = {
        "mode": "on", "sha": sha, "names": list(names), "state": state,
        "reason": reason, "url": url, "checks": list(checks), "unpushed": unp,
    }
    lp = raw.get("landingParent")
    if (
        state == "missing" and isinstance(lp, dict) and lp.get("state") == "green"
        and lp.get("identicalTree") is True and isinstance(lp.get("sha"), str) and lp["sha"]
        and isinstance(lp.get("url"), str)
    ):
        out["landingParent"] = {"sha": lp["sha"], "state": "green", "url": lp["url"], "identicalTree": True}
    rep = _normalize_repair(raw.get("repair"))
    if rep is not None:
        out["repair"] = rep
    if _count(raw.get("cards")):
        out["cards"] = raw["cards"]
    return out


def remoteci(f, c=None):
    """Read cached remote CI state from <f.github>/ci without making network calls."""
    ctl_val = c.get("pushCi") if isinstance(c, dict) else None
    if ctl_val is False:
        return {"mode": "off"}
    if ctl_val is not None and not isinstance(ctl_val, bool):
        return _ci_unknown("cannot read control.pushCi")
    chosen = c.get("pushChecks") if isinstance(c, dict) else None
    if chosen is not None and (not isinstance(chosen, list) or not all(isinstance(x, str) and x for x in chosen)):
        return _ci_unknown("cannot read control.pushChecks")
    if not chosen:
        try:
            pack_ci = f.get("push.ci")
        except PackError:
            return _ci_unknown("cannot read push.ci from .conveyor/project.json")
        if pack_ci is not None and (not isinstance(pack_ci, list) or not all(isinstance(x, str) for x in pack_ci)):
            return _ci_unknown("cannot read push.ci from .conveyor/project.json")
        if not pack_ci:
            if ctl_val is True:
                return _ci_unknown("control push-ci is on, but neither control.pushChecks nor .conveyor/project.json push.ci is set")
            return {"mode": "unconfigured"}
    ci_path = os.path.join(f.github, "ci") if f.github else ""
    if ci_path and os.path.exists(ci_path):
        text = readtext(ci_path)
        if text is None:
            return {
                "mode": "on", "sha": "", "names": [], "state": "unavailable",
                "reason": "cached CI feed cannot be read", "url": "", "checks": [], "unpushed": None,
            }
        try:
            data = loads(text)
        except ValueError:
            return {
                "mode": "on", "sha": "", "names": [], "state": "unavailable",
                "reason": "cached CI feed is malformed", "url": "", "checks": [], "unpushed": None,
            }
        norm = normalize_remote_ci(data)
        if norm.get("mode") in ("off", "unconfigured"):
            return _ci_unknown("remote CI status has not been collected yet")
        return norm
    return _ci_unknown("remote CI status has not been collected yet")


def cirepair_needs(f, c=None):
    """Return Needs-you entries from <f.st>/ci-repair.json for checks still red after 2 landed fixes in a row."""
    if isinstance(c, dict) and c.get("pushCi") is False:
        return []
    st_dir = getattr(f, "st", "")
    if not st_dir:
        return []
    data = readjson(os.path.join(st_dir, "ci-repair.json"))
    checks = data.get("checks") if isinstance(data, dict) else None
    if not isinstance(checks, dict):
        return []
    chosen = None
    if isinstance(c, dict) and isinstance(c.get("pushChecks"), list) and c["pushChecks"]:
        chosen = {x for x in c["pushChecks"] if isinstance(x, str) and x}
    else:
        try:
            pack_ci = f.get("push.ci")
            if pack_ci is None or isinstance(pack_ci, list):  # no chosen check: no item of a check chosen before
                chosen = {x for x in pack_ci or [] if isinstance(x, str) and x}
        except PackError:
            pass  # remoteci() reports the pack; each stored item stays
    out = []
    for name in sorted(checks):
        if chosen is not None and name not in chosen:
            continue
        item = checks[name]
        if not isinstance(item, dict) or item.get("needsYou") is not True:
            continue
        sha = item.get("needsYouSha") if isinstance(item.get("needsYouSha"), str) else ""
        url = item.get("needsYouUrl") if isinstance(item.get("needsYouUrl"), str) else ""
        since = item.get("needsYouSince") if isinstance(item.get("needsYouSince"), str) else None
        lr = item.get("landedInRow")
        count = lr if isinstance(lr, int) and not isinstance(lr, bool) and lr >= 0 else None
        filed = item.get("filed")
        last_card = None
        if isinstance(filed, list):
            for fitem in reversed(filed):
                if isinstance(fitem, dict) and isinstance(fitem.get("card"), str) and fitem["card"]:
                    last_card = fitem["card"]
                    break
        sha_txt = f" on {sha[:12]}" if sha else ""
        if count is None:
            title = f"Remote check {name} is still red (landed fix count unavailable)"
            reason = f"Conveyor stopped filing automatic fix cards for {name}, and the check is still red{sha_txt}. The stored landed-fix count is missing or invalid."
        else:
            title = f"Remote check {name} is still red after {count} landed fixes"
            landed_word = "both landed" if count == 2 else "all landed"
            next_word = "No third" if count == 2 else "No further"
            reason = f"Conveyor filed {count} fix cards in a row for {name}, {landed_word}, and the check is still red{sha_txt}. {next_word} fix card was filed."
        if url:  # the Board draws the reason: it is where the owner reads the link
            reason += f" Failed run: {url}"
        out.append({
            "check": name,
            "name": name,
            "title": title,
            "reason": reason,
            "url": url,
            "sha": sha,
            "card": last_card,
            "since": since,
            "landedInRow": count,
        })
    return out

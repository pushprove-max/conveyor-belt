# SPDX-License-Identifier: Apache-2.0
"""Read-only cost estimator for Code Audits and Commit Patterns pre-dispatch previews.

Reuses auditcost.prices_for_main(), auditcost._read_doc(), auditcost._actual_model(),
auditcost._round_usd(), and the Board's dashboard_limit_pricing tables. Never fabricates
$0.00 when pricing or comparable measured usage is missing.
"""
import json
import os
import statistics
import sys
from types import SimpleNamespace

from .. import nofollow, summaries
from . import auditcost, healthin

MAX_SCANNED_RUNS = 200
MAX_SAMPLE_CALLS = 120


def _spec_label(item):
    cli = item.get("cli") or ""
    model = item.get("model") or ""
    effort = item.get("effort") or ""
    if effort:
        return f"{cli}:{model}:{effort}" if cli else f"{model}:{effort}"
    return f"{cli}:{model}" if cli else model


def _is_comparable_attempt(att, target_model, pricing, action):
    """True when a finalized attempt represents a main wave/window call on the same model."""
    if not isinstance(att, dict) or att.get("state") != "final":
        return False
    if att.get("hasUsage") is not True or att.get("ok") is False:
        return False
    if not isinstance(att.get("usage"), dict) or not auditcost._usage_has_activity(att["usage"]):
        return False
    aid = str(att.get("attemptId") or "")
    if ".split" in aid or aid.startswith("sk"):
        return False
    of = att.get("of")
    if isinstance(of, str) and of and of not in (action, "wave", "pattern-scan"):
        return False
    raw_model = att.get("model")
    if not isinstance(raw_model, str) or not raw_model:
        return False
    actual = auditcost._actual_model(raw_model, att.get("stats"))
    return pricing.known(actual) == target_model


def _unit_rates(pricing, canonical_model):
    row = pricing.rate_at(canonical_model, None)
    out = {"input": row[0], "output": row[1], "cacheRead": row[2]}
    out["cacheWrite"] = pricing.write_rate(row)
    return out


def _collect_samples(acts, action, canonical_model, effort, pricing, prices):
    """Return (same_effort_steps, any_effort_steps, run_ids_same, run_ids_any)."""
    if not acts or not os.path.isdir(acts):
        return [], [], set(), set()
    try:
        entries = []
        with os.scandir(acts) as it:
            for e in it:
                name = e.name
                if len(name) == 17 and name.endswith(".json") and auditcost.VALID_RUN_ID.fullmatch(name[:-5]):
                    try:
                        st = e.stat(follow_symlinks=False)
                        entries.append((st.st_mtime, name[:-5]))
                    except OSError:
                        continue
    except OSError:
        return [], [], set(), set()

    entries.sort(reverse=True)
    same_steps, any_steps = [], []
    same_runs, any_runs = set(), set()
    acts_abs = os.path.abspath(acts)
    parent, base = os.path.dirname(acts_abs), os.path.basename(acts_abs)

    for _, rid in entries[:MAX_SCANNED_RUNS]:
        if len(same_steps) >= MAX_SAMPLE_CALLS and len(any_steps) >= MAX_SAMPLE_CALLS:
            break
        try:
            with nofollow.directory(parent, base) as directory, \
                    os.fdopen(nofollow.open_regular(directory, f"{rid}.json", label="action record"), encoding="utf-8") as fh:
                rec = json.load(fh)
        except (OSError, ValueError):
            continue
        if not isinstance(rec, dict) or rec.get("action") != action or rec.get("id") != rid:
            continue
        if rec.get("state") in ("queued", "running"):
            continue
        doc, err = auditcost._read_doc(acts, rid)
        if err or not doc:
            continue
        for att in doc.get("attempts", {}).values():
            if not _is_comparable_attempt(att, canonical_model, pricing, action):
                continue
            step = {
                "step": "judge",
                "time": None,
                "model": att.get("model"),
                "cli": att.get("cli"),
                "usage": att["usage"],
            }
            if att.get("tokens") is not None:
                step["tokens"] = att["tokens"]
            if att.get("stats") is not None:
                step["stats"] = att["stats"]
            if att.get("alsoUsed") is not None:
                step["alsoUsed"] = att["alsoUsed"]
            att_effort = att.get("effort") or ""
            if att_effort == (effort or "") and len(same_steps) < MAX_SAMPLE_CALLS:
                same_steps.append(step)
                same_runs.add(rid)
            if len(any_steps) < MAX_SAMPLE_CALLS:
                any_steps.append(step)
                any_runs.add(rid)

    return same_steps, any_steps, same_runs, any_runs


def _price_steps(steps, pricing, prices):
    if not steps:
        return []
    with summaries.PRICE_LOCK:
        pricing.card_costs({"cards": [{"steps": steps}], "prices": prices or {}, "exact": True})
    costs = []
    for s in steps:
        d = s.get("usd")
        if isinstance(d, (int, float)) and not isinstance(d, bool) and d >= 0:
            costs.append(float(d))
    return costs


def _uncertainty_note(action, fallbacks, skeptic, missing_prices, basis):
    parts = []
    if action == "pattern-scan":
        parts.append("Window count is fixed before start; reading depth inside each window and retries vary.")
    else:
        parts.append("Retries and split rescue on refused batches can add extra calls.")
    if fallbacks:
        fb_names = ", ".join(_spec_label(f) for f in fallbacks)
        parts.append(f"Fallback models ({fb_names}) can change cost if a wave fails, hits limits, or is refused.")
    if isinstance(skeptic, dict) and skeptic.get("model"):
        parts.append(f"Skeptic cross-check ({_spec_label(skeptic)}) runs only on confirmed findings; its cost depends on finding count.")
    if missing_prices:
        parts.append(f"No price configured for: {', '.join(missing_prices)}.")
    if basis == "measured_different_effort":
        parts.append("Sample calls used a different effort setting than selected.")
    return " ".join(parts)


def estimate_cost(acts, action, cli, model, effort, fallbacks, skeptic, batch_count, prices=None):
    """Estimate expected USD for a planned audit run without fabricating $0 for unknown cost."""
    fallbacks = [f for f in (fallbacks or []) if isinstance(f, dict) and f.get("model")]
    skeptic = skeptic if isinstance(skeptic, dict) and skeptic.get("model") else None
    batches = batch_count if isinstance(batch_count, int) and not isinstance(batch_count, bool) and batch_count >= 0 else None
    prices = prices if isinstance(prices, dict) else {}

    if batches == 0:
        return {
            "state": "zero",
            "basis": "zero_batches",
            "currency": "USD",
            "usd": 0,
            "usdLow": 0,
            "usdHigh": 0,
            "perBatchUsd": 0,
            "priced": True,
            "sampleRuns": 0,
            "sampleCalls": 0,
            "missingPrices": [],
            "ratesPerMillion": None,
            "reason": None,
            "uncertainty": "No model calls are planned for this scope.",
        }

    pricing = healthin.dashboard(SimpleNamespace(code=auditcost._CODE))._pricing
    with summaries.PRICE_LOCK, pricing.using(pricing.tables_of(prices)):
        primary_key = pricing.known(model) if isinstance(model, str) and model else None
        missing = []
        if not primary_key:
            missing.append(model or "unknown model")
        for fb in fallbacks:
            if not pricing.known(fb["model"]):
                missing.append(fb["model"])
        if skeptic and not pricing.known(skeptic["model"]):
            missing.append(skeptic["model"])
        missing = list(dict.fromkeys(missing))
        rates = _unit_rates(pricing, primary_key) if primary_key else None

    if not primary_key:
        return {
            "state": "unknown",
            "basis": "missing_price",
            "currency": "USD",
            "usd": None,
            "usdLow": None,
            "usdHigh": None,
            "perBatchUsd": None,
            "priced": False,
            "sampleRuns": 0,
            "sampleCalls": 0,
            "missingPrices": missing,
            "ratesPerMillion": None,
            "reason": f"No price is configured for {model or 'this model'}. Cost is unknown.",
            "uncertainty": _uncertainty_note(action, fallbacks, skeptic, missing, "missing_price"),
        }

    if batches is None:
        return {
            "state": "unknown",
            "basis": "unknown_batches",
            "currency": "USD",
            "usd": None,
            "usdLow": None,
            "usdHigh": None,
            "perBatchUsd": None,
            "priced": True,
            "sampleRuns": 0,
            "sampleCalls": 0,
            "missingPrices": missing,
            "ratesPerMillion": rates,
            "reason": "Planned batch count is unavailable. Cost is unknown.",
            "uncertainty": _uncertainty_note(action, fallbacks, skeptic, missing, "unknown_batches"),
        }

    with summaries.PRICE_LOCK, pricing.using(pricing.tables_of(prices)):
        same_steps, any_steps, same_runs, any_runs = _collect_samples(acts, action, primary_key, effort, pricing, prices)

    if same_steps:
        basis, chosen, runs = "measured", same_steps, same_runs
    elif any_steps:
        basis, chosen, runs = "measured_different_effort", any_steps, any_runs
    else:
        return {
            "state": "unknown",
            "basis": "no_history",
            "currency": "USD",
            "usd": None,
            "usdLow": None,
            "usdHigh": None,
            "perBatchUsd": None,
            "priced": True,
            "sampleRuns": 0,
            "sampleCalls": 0,
            "missingPrices": missing,
            "ratesPerMillion": rates,
            "reason": f"No comparable measured runs for {model} on this audit yet. Model rates are known, but expected spend is unknown.",
            "uncertainty": _uncertainty_note(action, fallbacks, skeptic, missing, "no_history"),
        }

    costs = _price_steps(chosen, pricing, prices)
    if not costs:
        return {
            "state": "unknown",
            "basis": "no_history",
            "currency": "USD",
            "usd": None,
            "usdLow": None,
            "usdHigh": None,
            "perBatchUsd": None,
            "priced": True,
            "sampleRuns": 0,
            "sampleCalls": 0,
            "missingPrices": missing,
            "ratesPerMillion": rates,
            "reason": f"Comparable runs for {model} could not be priced. Cost is unknown.",
            "uncertainty": _uncertainty_note(action, fallbacks, skeptic, missing, "no_history"),
        }

    costs.sort()
    per_med = statistics.median(costs)
    per_low = costs[0]
    per_high = costs[-1]
    return {
        "state": "estimated",
        "basis": basis,
        "currency": "USD",
        "usd": auditcost._round_usd(per_med * batches),
        "usdLow": auditcost._round_usd(per_low * batches),
        "usdHigh": auditcost._round_usd(per_high * batches),
        "perBatchUsd": auditcost._round_usd(per_med),
        "priced": True,
        "sampleRuns": len(runs),
        "sampleCalls": len(costs),
        "missingPrices": missing,
        "ratesPerMillion": rates,
        "reason": None,
        "uncertainty": _uncertainty_note(action, fallbacks, skeptic, missing, basis),
    }


def main(argv):
    if len(argv) != 3 or argv[0] != "estimate":
        print("usage: python3 -S -m pylib.snapshot.auditpreview estimate <main> <acts dir>", file=sys.stderr)
        return 2
    main_dir, acts = argv[1], argv[2]
    spec = json.load(sys.stdin)
    if not isinstance(spec, dict):
        raise TypeError("preview estimate input must be a JSON object")
    prices = auditcost.prices_for_main(main_dir, os.environ)
    out = estimate_cost(
        acts=acts,
        action=spec.get("action") or "",
        cli=spec.get("cli") or "",
        model=spec.get("model") or "",
        effort=spec.get("effort") or "",
        fallbacks=spec.get("fallbacks") or [],
        skeptic=spec.get("skeptic"),
        batch_count=spec.get("batchCount"),
        prices=prices,
    )
    print(json.dumps(out, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, TypeError, KeyError) as exc:
        print(f"auditpreview: {exc}", file=sys.stderr)
        sys.exit(1)

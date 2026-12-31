# SPDX-License-Identifier: Apache-2.0
"""Whether a green run of the deployment workflow shows that its deployment ran (rd_judge(), lib/reldeploy.sh).

GitHub gives a run the conclusion success when a job or step in it was skipped, so a deployment behind a condition such
as `runner.os == 'Windows'` can be green with nothing deployed. Which step deploys is not known here. So each job and
step must have succeeded, and one that was skipped counts only when its `if:` can hold in no green run: it asks for
failure() or cancelled(). A job or step that this file cannot tell so is named, and the run is no pass.

Reads {"workflow": <the file's text>, "jobs": [<GitHub's jobs>]} on stdin; prints {"ok", "reason", "job", "step"}.
"""
from __future__ import annotations

import json
import re
import sys
from typing import Any

from .ghchecks_yaml import YamlError, parse_workflow

LITERAL_RE = re.compile(r"'(?:[^']|'')*'")
ON_FAILURE = ("failure()", "cancelled()")


def only_after_failure(cond: Any) -> bool:
    """True when each `||` part of the condition asks for failure() or cancelled(). One with other brackets is False."""
    if not isinstance(cond, str):
        return False
    whole = re.fullmatch(r"\$\{\{(.*)\}\}", cond.strip(), re.DOTALL)
    text = LITERAL_RE.sub("''", whole[1] if whole else cond)
    rest = text
    for call in ON_FAILURE:
        rest = rest.replace(call, "")
    if "(" in rest or "{" in rest:
        return False
    return all(any(term.strip() in ON_FAILURE for term in part.split("&&")) for part in text.split("||"))


def _step_name(step: dict[str, Any]) -> str:
    """The name GitHub gives the step in a run."""
    if step.get("name") is not None:
        return str(step["name"])
    if step.get("uses") is not None:
        return f"Run {step['uses']}"
    return "Run " + (str(step.get("run") or "").strip().splitlines() or [""])[0]


Conds = dict[str, list[Any]]


def conditions(text: str) -> tuple[Conds, dict[str, Conds]]:
    """The `if:` values of the workflow's jobs, and of the steps of each job, by the names GitHub shows (None for one
    without). Jobs of one name share an entry."""
    jobs: Conds = {}
    steps: dict[str, Conds] = {}
    doc_jobs = parse_workflow(text).get("jobs")
    if not isinstance(doc_jobs, dict):
        raise YamlError("the workflow has no jobs")
    for key, job in doc_jobs.items():
        if not isinstance(job, dict):
            raise YamlError(f"the job {key} is not a mapping")
        name = str(job.get("name") or key)
        jobs.setdefault(name, []).append(job.get("if"))
        mine = steps.setdefault(name, {})
        for step in job.get("steps") or []:
            if not isinstance(step, dict):
                raise YamlError(f"a step of the job {key} is not a mapping")
            mine.setdefault(_step_name(step), []).append(step.get("if"))
    return jobs, steps


def _steps_of(name: str, steps: dict[str, Conds]) -> Conds:
    """The step conditions of the job GitHub shows as name: its own, or those of the matrix job it is one of
    ("<job> (<values>)"). A name that tells neither (one made by an expression) gets those of every job together."""
    own = steps.get(name) or steps.get(name.split(" (", 1)[0])
    if own:
        return own
    every: Conds = {}
    for conds in steps.values():
        for step, found in conds.items():
            every.setdefault(step, []).extend(found)
    return every


def _why(kind: str, item: dict[str, Any], conds: Conds) -> str:
    """Why the job or step does not count, or '' when it does."""
    concl = item.get("conclusion")
    if concl == "success":
        return ""
    if concl != "skipped":
        return f"a {kind} ended as {concl or 'no result'}"
    found = conds.get(str(item.get("name")), [])
    if found and all(only_after_failure(c) for c in found):
        return ""
    cond = next((c for c in found if c is not None and not only_after_failure(c)), None)
    return f"a {kind} was skipped" + (f" by its condition, {cond}" if cond is not None else "")


def verdict(text: str, jobs: list[dict[str, Any]]) -> dict[str, Any]:
    """The answer for a green run with these jobs."""
    def no(reason: str, job: str = "", step: str = "") -> dict[str, Any]:
        return {"ok": False, "reason": reason, "job": job, "step": step}

    job_conds, step_conds = conditions(text)
    ran = False
    for job in jobs:
        name = str(job.get("name"))
        why = _why("job", job, job_conds)
        if why:
            return no(why, name)
        if job.get("conclusion") == "skipped":
            continue
        steps = job.get("steps") or []
        if not steps:
            return no("GitHub gives no steps of a job", name)
        conds = _steps_of(name, step_conds)
        for step in steps:
            why = _why("step", step, conds)
            if why:
                return no(why, name, str(step.get("name")))
        ran = True
    if not ran:
        return no("no job of it ran")
    return {"ok": True, "reason": "", "job": "", "step": ""}


def main() -> int:
    try:
        asked = json.load(sys.stdin)
        print(json.dumps(verdict(asked["workflow"], asked["jobs"])))
    except (YamlError, ValueError, KeyError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

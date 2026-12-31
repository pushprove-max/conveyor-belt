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
from dataclasses import dataclass, field
from typing import Any

from .ghchecks_yaml import YamlError, parse_workflow

LITERAL_RE = re.compile(r"'(?:[^']|'')*'")
# An expression in a name: only GitHub knows its text. A "}}" in one of its quoted strings does not end it.
EXPR_RE = re.compile(r"\$\{\{(?:" + LITERAL_RE.pattern + r"|[^'])*?\}\}")
ANY = "${{ }}"  # an expression that stands for any text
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


def _first_line(text: str) -> str:
    """What GitHub's runner (FormatStepName) shows of a step's text: it trims the start alone and cuts at the first CR or
    LF. The parser has folded a `>` text already."""
    return re.split(r"[\r\n]", EXPR_RE.sub(ANY, text).lstrip(" \t\r\n"))[0]


def _texts(value: Any) -> list[str]:
    """The texts GitHub can show for a name in the file, ANY where this file does not settle it: the parser keeps a tag
    or an anchor in the text, and a number or a true as its value."""
    if not isinstance(value, str) or value[:1] in ("!", "&", "*"):
        return [ANY]
    return [_first_line(value)]


def _step_names(step: dict[str, Any]) -> list[str]:
    """The names GitHub can give the step in a run."""
    if step.get("name") is not None:
        return _texts(step["name"])
    run = step.get("run") or ""
    shown = _texts(step["uses"]) if step.get("uses") is not None else [_first_line(run if isinstance(run, str) else str(run))]
    return [f"Run {text}" for text in shown]


def _job_names(name: Any) -> list[str]:
    """The names GitHub can show for the job. Whether it cuts one at a line break is not known: all its lines count too."""
    names = _texts(name)
    lines = EXPR_RE.sub(ANY, str(name)).strip("\r\n").splitlines()
    if len(lines) < 2:
        return names
    return [*names, ANY.join([*(line.strip() for line in lines[:-1]), lines[-1].lstrip()])]


@dataclass
class Part:
    """A job of the workflow, or a step of a job, with the names it can show as and its `if:` (None without one)."""
    names: list[str]
    cond: Any
    matrix: bool = False
    steps: list[Part] = field(default_factory=list)

    def shown_once(self) -> bool:
        """True when each run shows it one time, by just this name."""
        return not self.matrix and len(self.names) == 1 and not EXPR_RE.search(self.names[0])

    def can_show(self, shown: str) -> bool:
        """Whether GitHub can show it as shown: an expression gives any text, a matrix can add " (<values>)"."""
        texts = (".*".join(re.escape(part) for part in EXPR_RE.split(name)) for name in self.names)
        return any(re.fullmatch(text + (r"( \(.*)?" if self.matrix else ""), shown, re.DOTALL) for text in texts)


def workflow_jobs(text: str) -> list[Part]:
    """The jobs of the workflow, with their steps."""
    jobs: list[Part] = []
    doc_jobs = parse_workflow(text).get("jobs")
    if not isinstance(doc_jobs, dict):
        raise YamlError("the workflow has no jobs")
    for key, job in doc_jobs.items():
        if not isinstance(job, dict):
            raise YamlError(f"the job {key} is not a mapping")
        mine = Part(_job_names(job["name"]) if job.get("name") else [str(key)], job.get("if"), bool(job.get("strategy")))
        for step in job.get("steps") or []:
            if not isinstance(step, dict):
                raise YamlError(f"a step of the job {key} is not a mapping")
            mine.steps.append(Part(_step_names(step), step.get("if")))
        jobs.append(mine)
    return jobs


def _named(shown: list[str], name: str, parts: list[Part]) -> list[Part]:
    """The parts that the item GitHub shows as name can be, of all the names shown. A run lists each part, so when the
    name stands there just as often as the file has it, no expression made it."""
    own = [part for part in parts if part.shown_once() and part.names == [name]]
    if own and len(own) == shown.count(name):
        return own
    return [part for part in parts if part.can_show(name)]


def _all_fit(options: list[list[Part]]) -> bool:
    """Whether each item can be one of its parts, when a part with no matrix is one item at most."""
    holder: dict[int, int] = {}

    def place(item: int, tried: set[int]) -> bool:
        for part in options[item]:
            if part.matrix:
                return True
            if id(part) not in tried:
                tried.add(id(part))
                if id(part) not in holder or place(holder[id(part)], tried):
                    holder[id(part)] = item
                    return True
        return False
    return all(place(item, set()) for item in range(len(options)))


def _with_steps(job: dict[str, Any], parts: list[Part]) -> list[Part]:
    """Those of parts whose steps the job lists, in the file's order: GitHub lists each step of a job that ran, a
    skipped one too, among steps of its own. All of parts when the job lists no step (it was skipped) or fits none."""
    shown = [str(step.get("name")) for step in job.get("steps") or []]
    if not shown:
        return parts

    def listed(part: Part) -> bool:
        rest = iter(shown)
        return all(any(step.can_show(name) for name in rest) for step in part.steps)
    return [part for part in parts if listed(part)] or parts


def _jobs_shown(shown: list[str], jobs: list[dict[str, Any]], every: list[Part]) -> list[list[Part]]:
    """For each of the jobs, which GitHub shows by the names shown, the jobs of the file it can be, by its name and its
    steps. One that leaves no job of the file for another of the names is left out: a job that an expression names is
    that one item, never a matrix job beside it too. A name that no job of the file can show (a called workflow's) takes
    none."""
    named = [_with_steps(job, _named(shown, name, every)) for name, job in zip(shown, jobs)]
    found = []
    for at, parts in enumerate(named):
        others = [other for i, other in enumerate(named) if i != at and other]
        found.append([part for part in parts if _all_fit([[part], *others])] or parts)
    return found


def _why(kind: str, item: dict[str, Any], parts: list[Part]) -> str:
    """Why the job or step, which is one of parts, does not count, or '' when it does."""
    concl = item.get("conclusion")
    if concl == "success":
        return ""
    if concl != "skipped":
        return f"a {kind} ended as {concl or 'no result'}"
    found = [part.cond for part in parts]
    if found and all(only_after_failure(c) for c in found):
        return ""
    cond = next((c for c in found if c is not None and not only_after_failure(c)), None)
    return f"a {kind} was skipped" + (f" by its condition, {cond}" if cond is not None else "")


def verdict(text: str, jobs: list[dict[str, Any]]) -> dict[str, Any]:
    """The answer for a green run with these jobs."""
    def no(reason: str, job: str = "", step: str = "") -> dict[str, Any]:
        return {"ok": False, "reason": reason, "job": job, "step": step}

    every = workflow_jobs(text)
    shown = [str(job.get("name")) for job in jobs]
    # Whether the API keeps the spaces at a name's end is not known. A run that shows some keeps them; in any other run
    # the file's names count without them.
    if not any(name != name.rstrip() for name in [*shown, *(str(s.get("name")) for j in jobs for s in j.get("steps") or [])]):
        for part in [of for job in every for of in (job, *job.steps)]:
            part.names = [name.rstrip() for name in part.names]
    ran = False
    for name, job, mine in zip(shown, jobs, _jobs_shown(shown, jobs, every)):
        why = _why("job", job, mine)
        if why:
            return no(why, name)
        if job.get("conclusion") == "skipped":
            continue
        steps = job.get("steps") or []
        if not steps:
            return no("GitHub gives no steps of a job", name)
        steps_shown = [str(step.get("name")) for step in steps]
        for step_name, step in zip(steps_shown, steps):
            # A name that tells no job of the file (a called workflow's): the steps of every job count.
            why = _why("step", step, [part for of in mine or every for part in _named(steps_shown, step_name, of.steps)])
            if why:
                return no(why, name, step_name)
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

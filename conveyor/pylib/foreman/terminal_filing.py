# SPDX-License-Identifier: Apache-2.0
"""One foreground issue per terminal request, using the Bash hooks' filing record."""
import io
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
from contextlib import contextmanager, redirect_stdout
from pathlib import Path

from .. import fences
from . import common, common_filing, filing, filing_cause, filing_plan, run, step


def valid(item):
    if not isinstance(item, dict) or not {"kind", "title", "body"} <= item.keys() <= {
            "kind", "title", "body", "labels", "parent", "version"}:
        return False
    kind, title, body = item["kind"], item["title"], item["body"]
    labels, parent, version = item.get("labels", []), item.get("parent"), item.get("version")
    if not (isinstance(title, str) and title.strip() and title.isprintable()
            and isinstance(body, str) and body.strip() and "\0" not in body
            and isinstance(labels, list) and all(isinstance(s, str) and s.strip() and s.isprintable()
                                                 and "," not in s for s in labels)):
        return False
    if kind == "issue":
        return parent is None and version is None
    if labels:
        return False
    if kind == "testissue":
        return (version is None and isinstance(parent, str) and parent.isprintable()
                and all(p.strip() and p not in (".", "..") for p in parent.split("/")))
    if parent is not None or title.startswith("--"):
        return False
    if kind == "release-fix":
        return isinstance(version, str) and bool(re.fullmatch(r"[0-9A-Za-z][0-9A-Za-z._+-]*", version))
    return kind == "card" and version is None


def prepare(history, proposal, item):
    kind, title, body = item["kind"], item["title"], item["body"]
    main, repo = proposal["main"], proposal["act"]["project"]
    if kind in ("issue", "card"):
        filing_plan._ordinary(history, repo, main, "card", [title, body])
    if kind == "issue":
        target = common.repo_slug(main) or common.host_slug(main)
        if not target:
            raise step.Pause("Check the project's GitHub remote before filing.")
        proposal["target"] = target
        return []
    if kind == "card":
        return ["card", title, body]
    draft = filing_cause.Filing()
    draft.dw, draft.bug = body, True
    try:
        draft.text = common.unfenced(body)
    except fences.Unparsed as exc:
        raise step.Pause(str(exc)) from exc
    if why := filing_cause.verdict(draft):
        raise step.Pause(why)
    if kind == "testissue":
        return ["testissue", item["parent"], title, body]
    return ["card", "--release", item["version"], title, body]


def _body(call):
    return Path(tempfile.gettempdir(), f'conveyor-{call["mark"]}-{call["seq"]}.md')


@contextmanager
def _hook(call):
    data = call["data"]
    item = data["act"]["args"][0]
    argv = ["gh", "issue", "create", "-R", data["target"], "--title=" + item["title"], "--body-file", str(_body(call))]
    argv.extend("--label=" + label for label in item.get("labels", []))
    old = run.IN, run.VALS, run.SID, common_filing.SF, common_filing.TID
    try:
        common_filing.SF = os.path.dirname(common.HOSTF) + "/filing"
        common_filing.TID = str(call["seq"])
        event = {"session_id": call["mark"], "tool_use_id": common_filing.TID, "tool_name": "Bash",
                 "tool_input": {"command": shlex.join(argv)}}
        yield argv, event
    finally:
        run.IN, run.VALS, run.SID, common_filing.SF, common_filing.TID = old


def _finish(event, rc, out, err):
    event.update(hook_event_name="PostToolUseFailure" if rc else "PostToolUse",
                 tool_response={"stdout": out, "stderr": err}, error=f"exit {rc}" if rc else None)
    run.read_input(json.dumps(event))
    with redirect_stdout(io.StringIO()) as reply:
        filing.filed()
    return reply.getvalue()


def issue(history, data, proposal, check, complete):
    # claim.lock keeps the next ID stable while the guards inspect the body file.
    call = {"mark": history.mark, "seq": history.seq + 1, "data": data}
    path = _body(call)
    with _hook(call) as (argv, event):
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        child = None
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(data["act"]["args"][0]["body"])
            check(argv)
            call = history._put("request", data)
            run.read_input(json.dumps(dict(event, hook_event_name="PreToolUse")))
            with redirect_stdout(io.StringIO()) as reply:
                admitted = filing.admit((proposal["act"]["project"], proposal["main"]))
            if not admitted:
                return complete(call, 2, reply.getvalue())
            error = "Could not start gh"
            try:
                if not history.current():
                    raise step.Pause("This terminal no longer holds the role.")
                child = common._start(argv, None, False, subprocess.PIPE, None, common_filing.GHWAIT)
            except OSError as exc:
                error = str(exc)
            finally:
                if child is None:
                    _finish(event, 127, "", "Could not start gh")
            if child is None:
                return complete(call, 127, error)
        finally:
            if child is None:
                path.unlink(missing_ok=True)

    def wait():
        # The mark may move after spawn. Only this call's result can still be written.
        with _hook(call) as (_, event):
            rc, out, err = 1, b"", b""
            try:
                with child:
                    try:
                        out, err = child.communicate(timeout=common_filing.GHWAIT)
                        rc = child.returncode
                    except subprocess.TimeoutExpired:
                        child.kill()
                        out, err = child.communicate()
                        rc = 124
            finally:
                stdout, stderr = out.decode(errors="replace"), err.decode(errors="replace")
                report = _finish(event, rc, stdout, stderr)
                path.unlink(missing_ok=True)
        return common.locked(complete, call, rc, reply.getvalue() + stdout + "\n" + stderr + "\n" + report)

    return wait


def recover(call):
    """Only the owner's /settle can close a call whose output was lost."""
    with _hook(call) as (_, event):
        print(_finish(event, 1, "", "interrupted"), file=sys.stderr)
        _body(call).unlink(missing_ok=True)

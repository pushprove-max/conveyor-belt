# SPDX-License-Identifier: Apache-2.0
"""Inputs shared by both lane filers. Only the client opens user-supplied paths."""
import argparse
import base64
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from urllib.parse import quote

from .. import nofollow
from ..fences import Unparsed, unfenced
from ..snapshot.cards import DEPLINE, DEPREF, cardbaddeps
from ..snapshot.facts import research_reports
from . import common, filing_cause, plugin_issue

WAIT_RULE = """Write `Beside: #N <what each card changes>` when cards share a file, and start both.
Write `Depends on: #N` only when this card needs the result of #N, or both rewrite the same lines or function.
Put each line on its own."""

HELP = f"""Use research-file <title> < <body file> to file held, or research-file --edit <issue> < <body file>.
Include Benefit: or Guards: and verifiable bullets under ## Done when. Add ## Cause for fixes and ## Design for ## What to build.
For ## Controls include ## Data and name the writer.
{WAIT_RULE}
Include every fact. Attach existing local files (under ~ or $HOME, untracked files under reports/, or an absolute path outside the project) with --attach <file> (up to 10) or --mockup <file>.
For review.pageFiles give --mockup <file> or --no-mockup "<reason>". Name each --view-click "<click > click>" (initial for the first view) or --omit-view "<view>" and finish with --last.
`conveyor.sh shots` captures only 1280px, 660px, 390px; do not require uncaptured viewport widths unless the issue defines a custom check command.
Run research-file --mockup-update <issue> <file> after changes. Example: research-file "Update tabs" --mockup reports/research/tabs.html --last < body.md
To send a Markdown spec to Plan at no cost, run research-file --plan <spec.md> [--title <title>] [--mockup <file.html>] [--shot <file>]... It prints the plan's id and its Board address.
To replace the spec of that plan, run research-file --plan <spec.md> --update <planId> [--rev <rev>]. With --rev, a plan that changed since that revision is refused.
Each file must be an untracked file under reports/ or a file outside the project's checkouts, with no symbolic link in its path."""
MOCK = "mockup.html"
COMPARE = '- Compare with `node "$CONVEYOR_ENGINE/../.claude/scripts/mockup-diff.mjs" "$PWD.mockup.html" '
PICTURES = '- Take pictures with `bash "$CONVEYOR_ENGINE"/conveyor.sh shots "$PWD.mockup.html" '


def client(args):
    p = argparse.ArgumentParser(prog="research-file", allow_abbrev=False)
    p.add_argument("title", nargs="?")
    p.add_argument("--edit", type=int)
    p.add_argument("--title", dest="rename")
    group = p.add_mutually_exclusive_group()
    group.add_argument("--mockup")
    group.add_argument("--no-mockup")
    group.add_argument("--mockup-update", nargs=2)
    p.add_argument("--attach", action="append", default=[])
    p.add_argument("--view-click", action="append", default=[])
    p.add_argument("--omit-view", action="append", default=[])
    p.add_argument("--last", action="store_true")
    a = p.parse_args(args)
    req = {}
    if a.mockup_update:
        n, a.mockup = a.mockup_update
        if a.edit or a.title or a.rename or a.attach:
            p.error("--mockup-update takes only an issue and a file")
        req["update"] = int(n)
    else:
        if a.edit is not None:
            if a.title:
                p.error("use --title for an edit")
            req["edit"] = a.edit
            if a.rename:
                req["title"] = a.rename
        elif a.title and not a.rename:
            req["title"] = a.title
        else:
            p.error("give a title or --edit <issue>")
        req["body"] = sys.stdin.read()
        if a.rename and not req["body"] and not (a.mockup or a.attach or a.no_mockup):
            del req["body"]
    files = {}
    attached = []
    for path in a.attach:
        name = Path(path).name
        if name in files or name == MOCK:
            p.error("duplicate or reserved attachment name " + name)
        files[name] = base64.b64encode(Path(path).read_bytes()).decode()
        attached.append(os.path.abspath(path))
    if a.mockup:
        files[MOCK] = base64.b64encode(Path(a.mockup).read_bytes()).decode()
        req["source"] = os.path.abspath(a.mockup)
    if attached:
        req["attached"] = attached
    req.update(files=files, reason=a.no_mockup, clicks=a.view_click, omit=a.omit_view, last=a.last)
    print(json.dumps(req))


def unpack(files, folder):
    if not isinstance(files, dict) or len(files.keys() - {MOCK}) > 10:
        raise ValueError("give up to 10 attachments")
    for name, data in files.items():
        if not re.fullmatch(r"[\w-][\w .-]*", name) or not isinstance(data, str):
            raise ValueError(f"invalid attachment name or data for {name!r}")
        with (folder / name).open("xb") as f:
            f.write(base64.b64decode(data, validate=True))


def record(root, args):
    """Stage before gh. Link the stored files once GitHub assigns an issue number."""
    if args == ["stage"]:
        root.mkdir(parents=True, exist_ok=True)
        folder = Path(tempfile.mkdtemp(prefix="lane-", dir=root))
        unpack(json.load(sys.stdin), folder)
        print(folder.name)
    elif len(args) == 2 and args[0] in ("clear", "detach") and re.fullmatch(r"[1-9]\d{0,8}", args[1]):
        if args[0] == "clear":
            (root / (args[1] + ".html")).unlink(missing_ok=True)
        (root / (args[1] + ".bundle")).unlink(missing_ok=True)
    elif len(args) == 3 and args[0] in ("bind", "attachments", "update") and re.fullmatch(r"lane-[\w-]+", args[1]) and re.fullmatch(r"[1-9]\d{0,8}", args[2]):
        folder = root / args[1]
        if args[0] != "attachments":
            os.link(folder / MOCK, folder / ".approved")
        if args[0] != "update":
            (folder / ".bundle").write_text(folder.name)
            os.replace(folder / ".bundle", root / (args[2] + ".bundle"))
        if args[0] != "attachments":
            os.replace(folder / ".approved", root / (args[2] + ".html"))
    elif args == ["plan"]:
        sys.exit(plan_run(json.load(sys.stdin)))
    else:
        raise ValueError("invalid lane file request")


def send(target, *args, data=None, **options):
    """`conveyor.sh mockup --lane <args>` where the record is, with data as JSON on its stdin: (exit, output). An ssh
    target takes the options of common.ask()."""
    with tempfile.NamedTemporaryFile() as f:
        if data is not None:
            f.write(json.dumps(data).encode())
            f.flush()
        cmd = ("mockup", "--lane", *args)
        if target:
            host, repo, main = target.split("\t")
            common.HOSTF = common.host_file()
            common.CONVEYOR_MAIN = os.environ["CONVEYOR_MAIN"]
            return common.ask(repo, main, *cmd, infile=f.name, merge=True, host=host, **options)
        f.seek(0)
        proc = subprocess.run(["bash", common.ENGINE, *cmd],
                              stdin=f, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=False)
        return proc.returncode, proc.stdout


def store(target, *args, files=None):
    rc, out = send(target, *args, data=files)
    if rc:
        raise ValueError(("remote " if target else "") + "mockup store failed: " + out)
    if files and not re.fullmatch(r"lane-[\w-]+", out.strip()):
        raise ValueError("unexpected mockup store result: " + out)
    return out.strip()


def plan_file(path, limit, label, roots, tracked_cache):
    """{name, data} of a file for Plan, and its real path. The path rules are check()'s. A link in any part of the path is
    refused, less the first folder below /, which only the system can link (macOS links /tmp and /var). abspath() drops
    `link/..` as text, but the system goes to the parent of the link's target. So that first folder is resolved, and the
    links before a `..` are refused, ahead of it."""
    whole = os.path.join(os.getcwd(), path)
    top, _, below = whole.lstrip("/").partition("/")
    if below:
        parts = below.split("/")
        top = os.path.realpath("/" + top)
        whole = "/".join([top, *parts])
        for end in range(1, len(parts) - parts[::-1].index("..") if ".." in parts else 0):
            part = "/".join([top, *parts[:end]])
            if os.path.islink(part):
                raise ValueError(f"{label} {part!r}: symlink")
    folder, name = os.path.split(os.path.abspath(whole))
    top, _, below = folder.lstrip("/").partition("/")
    top = os.path.realpath("/" + top)
    real = os.path.join(top, below, name)
    if not _outside_project(real, roots, _report_roots(roots), tracked_cache):
        raise ValueError(f"{label} {path!r} is a project file. Give an untracked file under reports/ or a file outside the checkouts")
    with nofollow.directory(top, below) as fd:
        data = nofollow.read_regular_file(fd, name, limit, label=label)
    return {"name": name, "data": base64.b64encode(data).decode()}, real


def plan_client(limits, args):
    """Print the request of research-file --plan. limits: the engine's, in bytes, of a spec, a mockup and a screenshot,
    then its count of screenshots, which plan_check() holds."""
    spec_max, mockup_max, shot_max, _ = limits
    p = argparse.ArgumentParser(prog="research-file", allow_abbrev=False, add_help=False)
    p.add_argument("--plan", required=True, metavar="<spec.md>")
    p.add_argument("--title")
    p.add_argument("--mockup", metavar="<file.html>")
    p.add_argument("--shot", action="append", default=[], metavar="<file>")
    p.add_argument("--update", metavar="<planId>")
    p.add_argument("--rev", type=int)
    a = p.parse_args(args)
    if not a.plan.lower().endswith((".md", ".markdown")):
        p.error("--plan takes a Markdown file (.md or .markdown)")
    if a.update is None and a.rev is not None:
        p.error("--rev needs --update <planId>")
    if a.update is not None and (a.title is not None or a.mockup is not None or a.shot):
        p.error("--update replaces only the spec: leave out --title, --mockup and --shot")
    roots, cache = _checkout_roots(os.environ["CONVEYOR_MAIN"]), {}
    req = {}
    req["spec"], req["source"] = plan_file(a.plan, spec_max, "spec", roots, cache)
    if a.mockup is not None:
        req["mockup"] = plan_file(a.mockup, mockup_max, "mockup", roots, cache)[0]
    if a.shot:
        req["shots"] = [plan_file(x, shot_max, "screenshot", roots, cache)[0] for x in a.shot]
    req.update({k: v for k, v in (("title", a.title), ("update", a.update), ("rev", a.rev)) if v is not None})
    print(json.dumps({"plan": req}))


def plan_check(limits, req):
    """Refuse a request from the sandbox that is not of plan_client()'s form or is over its limits, before any file of it
    is sent or written. The engine checks what the values hold."""
    spec_max, mockup_max, shot_max, shot_count = limits
    keys = {"rev", "update"} if isinstance(req, dict) and "update" in req else {"title", "mockup", "shots"}
    if not isinstance(req, dict) or not {"spec", "source"} <= req.keys() <= {"spec", "source"} | keys \
            or not isinstance(req.get("shots", []), list) \
            or not all(isinstance(req.get(k, ""), str) for k in ("source", "title", "update")) \
            or type(req.get("rev", 0)) is not int:
        raise ValueError("invalid plan request")
    shots = req.get("shots", [])
    if len(shots) > shot_count:
        raise ValueError(f"a plan takes at most {shot_count} screenshots")
    for label, limit, f in (("spec", spec_max, req["spec"]), *([("mockup", mockup_max, req["mockup"])] if "mockup" in req else []),
                            *(("screenshot", shot_max, x) for x in shots)):
        if not isinstance(f, dict) or f.keys() != {"name", "data"} or not all(isinstance(x, str) for x in f.values()):
            raise ValueError("invalid file in the plan request")
        if len(base64.b64decode(f["data"], validate=True)) > limit:
            raise ValueError(f"the {label} in the plan request is over {limit} bytes")


def plan_run(req):
    """On the record's host: `conveyor.sh plan seed`, or `plan spec` for an update, with the request's files. Its exit."""
    with tempfile.TemporaryDirectory(prefix="conveyor-plan-") as tmp:
        def put(name, f):
            path = Path(tmp) / name
            path.write_bytes(base64.b64decode(f["data"], validate=True))
            return str(path)

        cmd = ["spec", req["update"]] if "update" in req else ["seed"]
        if "rev" in req:
            cmd += ["--rev", str(req["rev"])]
        cmd += ["--name", req["spec"]["name"], "--source-path", req["source"]]
        if "title" in req:
            cmd += ["--title", req["title"]]
        if "mockup" in req:
            cmd += ["--mockup", put("mockup", req["mockup"])]
        for i, shot in enumerate(req.get("shots", [])):
            cmd += ["--shot", shot["name"], put(f"shot{i}", shot)]
        return subprocess.run(["bash", common.ENGINE, "plan", *cmd, put("spec", req["spec"])], check=False).returncode


def plan(limits, target, req):
    """Send a plan request to the record's host. Exit 3 when the host can have done it but its answer does not say so."""
    plan_check(limits, req)
    if target:
        repo = target.split("\t")[1]
    else:
        common.HOSTF = common.host_file()
        common.CONVEYOR_MAIN = os.environ["CONVEYOR_MAIN"]
        main = os.path.realpath(common.CONVEYOR_MAIN)
        # The Board opens a plan by its record's name, so a plan made with no record has no address there.
        repo = next((r for r, m in common.records(quiet=True) or [] if os.path.realpath(m) == main), None)
        if repo is None:
            raise ValueError(f"no record in {common.HOSTF} names {main}; nothing was sent to Plan")
    rc, out = send(target, "plan", data=req, limit=90)
    out = out.strip()
    if rc in (124, 137, 255) or not out:
        print(f"the Conveyor host did not confirm the plan (exit {rc}). Check Plan before trying again" + (f": {out}" if out else ""))
        sys.exit(3)
    if rc:
        raise ValueError(out)
    last = out.splitlines()[-1]
    number = req.get("update", last)
    if not re.fullmatch("Spec .+" if "update" in req else "[0-9a-f]{12}", last):
        print(f"the Conveyor host's answer could not be read. Check Plan before trying again: {out}")
        sys.exit(3)
    print(f"Plan {number} in {repo}: " + (last if "update" in req else "created · rev 1"))
    print("Cost: $0.00. No model ran.")
    print(f"Open in Plan: /?repo={quote(repo, safe='')}&plan={number}#plan/decisions")


def activity(event, cmd, fast):
    """Remember opened HTML in this lane and warn when a filed source changes."""
    if fast:
        st = subprocess.check_output(["bash", common.ENGINE, "state-dir"],
                                     env=dict(os.environ, CONVEYOR_MAIN=fast[0]), text=True).strip()
        directory = Path(st) / "lanes/research-filer"
    else:
        directory = Path(common.FD).parent / "research-filer"
    tool = event.get("tool_input") or {}
    cwd = Path(event.get("cwd") or os.getcwd())
    paths = [tool.get("file_path", "")]
    if ".htm" in cmd.lower():
        paths.extend(re.findall(r"""[^\s'";|<>]+\.html?\b""", cmd, re.IGNORECASE))
    for name in paths:
        if isinstance(name, str) and name.lower().endswith((".html", ".htm")):
            path = cwd / name
            if path.is_file():
                directory.mkdir(parents=True, exist_ok=True)
                with (directory / "opened.jsonl").open("a") as f:
                    f.write(json.dumps([time.time(), str(path)]) + "\n")
    for index in directory.glob("issue-*.json"):
        row = json.loads(index.read_text())
        source = Path(row["source"])
        if source.is_file() and source.stat().st_mtime_ns > index.stat().st_mtime_ns:
            n = index.stem.split("-")[1]
            status = subprocess.run(["bash", Path(common.CODE) / "lanes/research-file", "--mockup-state", n],
                                    cwd=fast[0] if fast else common.CONVEYOR_MAIN, text=True,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
            if status.returncode:
                yield f"Could not check mockup issue #{n}: {status.stdout.strip()}"
                continue
            issue = json.loads(status.stdout)
            if issue.get("state") == "CLOSED":
                result = "already built" if issue.get("stateReason") == "COMPLETED" else "closed"
                index.unlink(missing_ok=True)
                yield f"#{n} is {result}. Changes to {source} will not reach it."
                continue
            if issue.get("state") != "OPEN":
                yield f"Could not check mockup issue #{n}: unexpected issue state {issue.get('state')!r}"
                continue
            yield f"Stored mockup for #{n} is older than {source}. Run research-file --mockup-update {n} {shlex.quote(str(source))}."


def recent(directory):
    root = Path(os.environ.get("CONVEYOR_RESEARCH_REPORTS") or research_reports())
    since = time.time() - 14 * 86400
    paths = []
    for f in root.rglob("*"):
        if f.suffix.lower() in (".html", ".htm") and f.is_file():
            st = f.stat()
            if st.st_mtime >= since:
                paths.append(str(f))
    opened = directory / "opened.jsonl"
    if opened.exists():
        for line in opened.read_text().splitlines():
            at, path = json.loads(line)
            if at >= since and Path(path).is_file():
                paths.append(path)
    return sorted(set(paths))


# Read emphasized names as plain text without changing the issue or underscores inside paths.
EMPHASIS = re.compile(r"(?<![\w/])(\*{1,3}|_{1,3})(?=\S)(.*?\S)\1(?![\w/]|\.\w)")
PATH = re.compile(r"""(?<![^\s"'<>()[\]{}|`=:,])"""
                  r"""(?:https?://|(?:localhost|127\.0\.0\.1):\d+|[A-Za-z]:[/\\]|(?:~|\$HOME|\$\{HOME\})?/|\.\.?/|(?P<root>[^\s"'<>()[\]{}|`=:/,]+)/)"""
                  r"""[^\s"'<>()[\]{}|`]+|(?<![\w.])[\w.-]+\.(?:html?|js|mjs|css|json|md|sh|py|txt|png|svg|pdf|csv)\b""")


def _is_under(path, root):
    try:
        return Path(path).is_relative_to(root)
    except ValueError:
        return False


def _report_prefixes():
    env = os.environ.get("CONVEYOR_RESEARCH_REPORTS")
    rel = research_reports().rstrip("/")
    prefixes = ["reports/"]
    if rel and not os.path.isabs(rel):
        prefixes.append(rel + "/")
    if env and not os.path.isabs(env):
        prefixes.append(env.rstrip("/") + "/")
    return tuple(dict.fromkeys(prefixes))


def _local_path(rel, report_prefixes):
    home = os.environ.get("HOME", "")
    if rel.startswith("~/"):
        return os.path.join(home, rel[2:]) if home else None
    if rel.startswith("$HOME/"):
        return os.path.join(home, rel[6:]) if home else None
    if rel.startswith("${HOME}/"):
        return os.path.join(home, rel[8:]) if home else None
    if os.path.isabs(rel):
        return rel
    if any(rel.startswith(p) for p in report_prefixes):
        return os.path.abspath(rel)
    return None


def _checkout_roots(main):
    roots = {os.path.realpath(main)}
    try:
        out = subprocess.check_output(["git", "-C", main, "worktree", "list", "--porcelain"],
                                      stderr=subprocess.DEVNULL).decode("utf-8", "surrogateescape")
    except (OSError, subprocess.CalledProcessError):
        return roots
    for line in out.splitlines():
        if line.startswith("worktree "):
            wt = line[9:]
            if os.path.isdir(wt):
                roots.add(os.path.realpath(wt))
    return roots


def _report_roots(roots):
    out = set()
    env = os.environ.get("CONVEYOR_RESEARCH_REPORTS")
    rel = research_reports().rstrip("/")
    if env and os.path.isabs(env):
        out.add(os.path.realpath(env))
    for root in roots:
        out.add(os.path.realpath(os.path.join(root, "reports")))
        if rel and not os.path.isabs(rel):
            out.add(os.path.realpath(os.path.join(root, rel)))
    return out


def _is_tracked(real, roots, tracked_cache):
    inside = [r for r in roots if _is_under(real, r)]
    if not inside:
        return False
    root = max(inside, key=len)
    if root not in tracked_cache:
        out = subprocess.check_output(["git", "-C", root, "ls-files", "-z"]).decode("utf-8", "surrogateescape").split("\0")[:-1]
        tracked_cache[root] = set(out)
    return Path(real).relative_to(root).as_posix() in tracked_cache[root]


def _outside_project(real, roots, report_roots, tracked_cache):
    """Whether real is in no checkout of the project, or is an untracked file of a reports folder."""
    return not any(_is_under(real, r) for r in roots) or (
        any(_is_under(real, r) for r in report_roots)
        and not _is_tracked(real, roots, tracked_cache)
    )


def check(body, req, names, directory):
    pack = Path(os.environ["CONVEYOR_MAIN"]) / ".conveyor/project.json"
    pages = json.loads(pack.read_text()).get("review", {}).get("pageFiles", [])
    if not isinstance(pages, list) or not all(isinstance(x, str) and x for x in pages):
        raise ValueError("review.pageFiles must list project paths")
    tracked = subprocess.check_output(["git", "-C", pack.parents[1], "ls-files", "-z"]).decode().split("\0")[:-1]
    plain = EMPHASIS.sub(r"\2", body)
    mentioned = {name.removeprefix("./").rstrip(".") for name in plugin_issue.PATH.findall(plain)}
    page = next((x for x in pages if x in plain or x.removesuffix("/") in mentioned), None)
    if pages and not page:
        page = next((p for f in tracked if os.path.basename(f) in mentioned
                     for p in pages if f == p or (p.endswith("/") and f.startswith(p))), None)
    reason = req.get("reason")
    if reason is not None and (not isinstance(reason, str) or not reason.strip() or "\n" in reason or "\r" in reason):
        raise ValueError("give --no-mockup a reason on one line")
    if page and not reason and MOCK not in names:
        raise ValueError(f"{page} needs --mockup <file> or --no-mockup \"<reason>\". Recent HTML: " + ", ".join(recent(directory)))
    try:
        lines = unfenced(body.replace("\r\n", "\n"), mark=True).split("\n")
    except Unparsed as e:
        raise ValueError(f"the fence reader cannot read this body: {e}") from e
    done = None
    for i, line in enumerate(lines, 1):
        prose = re.sub(r"(?<!`)(`+)(?!`).*?(?<!`)\1(?!`)", "", line)
        if cardbaddeps(line) or (not DEPLINE.match(line) and re.search(r"\bdepends\s+on\b.*#[0-9]", prose, re.IGNORECASE)):
            raise ValueError(f"line {i}: write Depends on: #12 on a line of its own")
        if re.match(r"^(Mockup|Attached|Stored files):", line, re.IGNORECASE):
            raise ValueError(f"line {i}: use --mockup, --no-mockup or --attach instead of typing {line}")
        if line.rstrip() == "## Done when":
            if done:
                raise ValueError(f"line {i}: duplicate ## Done when")
            done = i
    html_paths = {}
    for f in tracked:
        if f.endswith(".html"):
            html_paths[f] = f
            html_paths.setdefault(os.path.basename(f), f)
    given = {os.path.realpath(p) for p in (req.get("attached") or ())}
    if req.get("source"):
        given.add(os.path.realpath(req["source"]))
    report_prefixes = _report_prefixes()
    tracked_cache = {os.path.realpath(pack.parents[1]): set(tracked)}
    roots = None
    report_roots = None
    bad = []
    html = None
    if reason:
        plain += "\n" + EMPHASIS.sub(r"\2", reason)
    for i, line in enumerate(plain.splitlines(), 1):
        if DEPLINE.match(line):
            line = DEPREF.sub("", line)
        for hit in PATH.finditer(line.removeprefix(COMPARE).removeprefix(PICTURES)):
            path = hit.group().rstrip(".,;:!").split("#")[0]
            if path.startswith(("http://", "https://", "localhost:", "127.0.0.1:")):
                continue
            rel = re.sub(r":\d+(?::\d+)?$", "", path.removeprefix("./").split("?")[0])
            match = html_paths.get(rel.removesuffix("/"))
            if match and not html:
                html = match + path[path.index("?"):] if "?" in path else match
            expanded = _local_path(rel, report_prefixes)
            if not expanded or not os.path.isfile(expanded):
                continue
            real = os.path.realpath(expanded)
            if real in given:
                continue
            if roots is None or report_roots is None:
                roots = _checkout_roots(pack.parents[1])
                report_roots = _report_roots(roots)
            if _outside_project(real, roots, report_roots, tracked_cache):
                bad.append(f"line {i}: {path}")
    if bad:
        raise ValueError("add --attach <file> for: " + ", ".join(bad))
    if "edit" in req and body.strip():
        filing = filing_cause.Filing()
        filing.dw, filing.text = body, common.unfenced(body)
        why = filing_cause.verdict(filing)
        if why:
            raise ValueError(why)
    if MOCK in names:
        if not done:
            raise ValueError("add ## Done when with verifiable bullets")
        if not html and page:
            html = page + "index.html" if page.endswith("/") else page
        if (not html or not html.split("?")[0].endswith(".html")) and ("mockup-diff.mjs" not in body or "conveyor.sh shots" not in body):
            raise ValueError("name the HTML page to compare with --mockup")
        target = shlex.quote(html or "")
        steps = []
        if "mockup-diff.mjs" not in body:
            for view in req.get("clicks") or ["initial"]:
                flags = ""
                if view != "initial":
                    for label in view.split(" > "):
                        arg = shlex.quote(label)
                        flags += f" --mockup-click {arg} --page-click {arg}"
                steps.append(COMPARE + target + flags + "`.")
        if "conveyor.sh shots" not in body:
            steps.append(PICTURES + target + "`.")
        if steps:
            steps[-1] += ' For the Board, name the view in the page argument of both commands (for Performance, `\'index.html?tab=selfheals&view=audits&audit=perf\'`), and add `--data "$snapshot"` to both. Set `snapshot` to a Board snapshot with rows for the view.'
        raw = body.splitlines()
        raw[done:done] = steps
        body = "\n".join(raw) + "\n\nMockup: stored"
    if reason:
        body += f"\n\nMockup: none ({reason})"
    if names - {MOCK}:
        body += "\n\nAttached: " + ", ".join(sorted(names - {MOCK}))
    return body


DRAW = """
const {filingViews} = await import(process.argv[2]);
const [file, ...paths] = process.argv.slice(3);
try { console.log(JSON.stringify(filingViews(file, paths))); }
catch (e) { console.error(e.message); process.exit(1); }
"""


def views(req, directory):
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / MOCK
        unpack(req["files"], path.parent)
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        script = Path(__file__).parents[3] / ".claude/scripts/mockup-diff.mjs"
        clicks = req.get("clicks", [])
        omit = req.get("omit", [])
        draw = subprocess.run(["node", "--input-type=module", "-e", DRAW, "lane-views", script, path, *clicks],
                              text=True, capture_output=True, check=False)
        if draw.returncode:
            raise ValueError("mockup view check failed: " + draw.stderr.strip())
        found = json.loads(draw.stdout)
    covered = set(clicks + omit)
    for f in directory.glob("issue-*.json"):
        old = json.loads(f.read_text())
        if old["digest"] == digest and f.stem != "issue-" + str(req.get("edit")):
            covered.update(old["covered"])
    left = sorted(set(found) - covered)
    if not set(omit).issubset(found):
        raise ValueError("unknown --omit-view, choose from " + ", ".join(found))
    if left and (req.get("last") or not (clicks or omit)):
        raise ValueError("name --view-click or --omit-view for: " + ", ".join(left))
    req["index"] = {"source": req["source"], "digest": digest, "covered": clicks + omit}
    req["note"] = "Views left: " + (", ".join(left) or "none")


def prepare(req, directory, target):
    if not isinstance(req, dict) or req.keys() - {"title", "body", "edit", "update", "files", "attached", "reason", "clicks", "omit", "last", "source"}:
        raise ValueError("unknown filing request")
    if "edit" in req and req.get("title") and "body" not in req and not req.get("files") and req.get("reason") is None:
        print(json.dumps(req))
        return
    if "update" not in req and (not isinstance(req.get("body"), str) or len(req["body"]) > 65536):
        raise ValueError("give a body up to 65536 characters")
    files = req.get("files", {})
    if not isinstance(files, dict) or (MOCK in files and req.get("reason") is not None):
        raise ValueError("give --mockup or --no-mockup")
    attached = req.get("attached")
    extra = files.keys() - {MOCK}
    if attached is not None and (not isinstance(attached, list) or not all(isinstance(x, str) and os.path.isabs(x) for x in attached)):
        raise ValueError("give the source path of each attachment")
    if (attached or extra) and (not attached or len(attached) != len(extra) or {os.path.basename(x) for x in attached} != extra):
        raise ValueError("give the source path of each attachment")
    for key in ("clicks", "omit"):
        labels = req.get(key, [])
        if not isinstance(labels, list) or not all(isinstance(x, str) and x.strip() and "\n" not in x and "\r" not in x for x in labels):
            raise ValueError("give each view name on one line")
    if MOCK in files and (not isinstance(req.get("source"), str) or not os.path.isabs(req["source"])):
        raise ValueError("give the source path of the mockup")
    if "update" in req and (set(files) != {MOCK} or "edit" in req or "body" in req):
        raise ValueError("--mockup-update takes one file for an existing issue")
    if "update" not in req:
        req["body"] = check(req["body"], req, set(files), directory)
    if MOCK in files:
        if "update" not in req:
            views(req, directory)
            if req.get("clicks"):
                req["body"] += "\nViews: " + ", ".join(req["clicks"])
            if req.get("omit"):
                req["body"] += "\nLeft out: " + ", ".join(req["omit"])
        else:
            previous = directory / f"issue-{req['update']}.json"
            covered = json.loads(previous.read_text())["covered"] if previous.exists() else []
            req["index"] = {"source": req["source"], "digest": hashlib.sha256(base64.b64decode(files[MOCK])).hexdigest(), "covered": covered}
    elif req.get("clicks") or req.get("last") or req.get("omit") or "update" in req:
        raise ValueError("give --mockup with view options")
    if files:
        key = store(target, "stage", files=files)
        if "update" not in req:
            req["body"] += "\nStored files: " + key
        req.setdefault("index", {})["key"] = key
    req.pop("files", None)
    req.pop("attached", None)
    print(json.dumps(req))


def main(args):
    try:
        mode, *rest = args
        if mode == "client":
            client(rest)
        elif mode == "record":
            record(Path(rest[0]), rest[1:])
        elif mode == "help":
            print(HELP)
        elif mode == "prepare":
            prepare(json.load(sys.stdin), Path(rest[0]), rest[1])
        elif mode == "plan-client":
            plan_client([int(x) for x in rest[:4]], rest[4:])
        elif mode == "plan":
            plan([int(x) for x in rest[:4]], rest[4], json.load(sys.stdin)["plan"])
        elif mode == "bind":
            folder, target, number = rest
            request = json.load(sys.stdin)
            index = request.get("index")
            if index and "source" in index:
                store(target, "update" if "update" in request else "bind", index["key"], number)
                with tempfile.NamedTemporaryFile(mode="w", dir=folder, delete=False) as pending:
                    json.dump(index, pending)
                os.replace(pending.name, Path(folder) / f"issue-{number}.json")
            else:
                if "edit" in request and request.get("reason"):
                    store(target, "clear", number)
                    (Path(folder) / f"issue-{number}.json").unlink(missing_ok=True)
                elif "edit" in request and "body" in request and not index:
                    store(target, "detach", number)
                if index:
                    store(target, "attachments", index["key"], number)
            print(request.get("note", ""))
    except (OSError, ValueError, TypeError, KeyError, subprocess.CalledProcessError) as e:
        sys.exit(f"research-file: {e}")

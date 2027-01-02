# SPDX-License-Identifier: Apache-2.0
"""Read-only local collector for snapshot health.githubJobs (moved out of healthin.py to stay under 1000 lines).

Reads four local sources with zero network calls:
  - <state>/github-checks/*-job.json correlated with *-setup.json (excluding kind == "write")
  - Future drop-in *-job.json runners with standard optional fields (no closed kind/state allowlist)
  - <state>/suite-actions-probe.json when present
  - Recent (last 10 minutes) and unresolved github card outcomes from already-read card records
"""
import fcntl
import os
import re

from . import health
from .jqv import fromdate_or, isnum, loads

JOB_SUFFIX = "-job.json"
SETUP_SUFFIX = "-setup.json"
PROBE_FILE = "suite-actions-probe.json"
RECENT_WINDOW_SEC = 600
MAX_CARD_CHECKS = 50
UNREADABLE_REASON = "could not be read"

JOB_STR_FIELDS = (
    "id", "kind", "label", "workflow", "sha", "state", "url",
    "startedAt", "endedAt", "unit", "job", "jobStep", "reason",
)
JOB_NUM_FIELDS = ("done", "of")
JOB_FIELDS = (
    "id", "kind", "label", "workflow", "sha", "state", "url",
    "startedAt", "endedAt", "done", "of", "unit", "job", "jobStep", "reason",
)
PROBE_FIELDS = ("blob", "runId", "at", "state", "url", "checkedAt")
CARD_OUTCOMES = frozenset({"pass", "fail", "skipped"})
CARD_CLOSE_STEPS = frozenset({"landed", "closed"})
CARD_CHECK_FIELDS = (
    "runId", "url", "commit", "branch", "reason", "skippedBy",
    "workflow", "job", "jobStep", "fixRound", "fixRounds",
)
_RUN_URL_RE = re.compile(r"/actions/runs/([0-9]+)(?:[/?#]|$)")
_BLOCK_GH_URL = re.compile(r"\((https://[^)\s]+)\)\s*$")
_BLOCK_GH_WF = re.compile(r"\bthe run of ([^\s;:()]+)")
_BLOCK_GH_TIMEOUT = re.compile(
    r"(?:ended after|went past) the time limit of a test run, [0-9]+ s \(testTimeout\); nothing landed"
    r"(?: \(https://[^)\s]+(?:\)|$))?"
    r"(?: \[[^\n]*)?\s*$"
)


def _unreadable(job_id=None):
    out = {"state": "unreadable", "reason": UNREADABLE_REASON}
    return {"id": job_id, **out} if job_id is not None else out


def _read_raw_sig(path):
    """Return ('missing', None, None), ('ok', raw_bytes, sig), or ('bad', None, None).
    sig pairs (st_dev, st_ino, raw_bytes) so atomic replace or in-place overwrite is detected."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC)
    except FileNotFoundError:
        return "missing", None, None
    except OSError:
        return "bad", None, None
    try:
        st = os.fstat(fd)
        chunks = []
        while True:
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            chunks.append(chunk)
        raw = b"".join(chunks)
        return "ok", raw, (st.st_dev, st.st_ino, raw)
    except OSError:
        return "bad", None, None
    finally:
        os.close(fd)


def _read_dict_sig(path):
    """Return ('missing', None, None), ('ok', dict, sig), or ('bad', None, None) without conflating missing and corrupt files."""
    status, raw, sig = _read_raw_sig(path)
    if status != "ok":
        return status, None, None
    try:
        data = loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        return "bad", None, None
    if not isinstance(data, dict):
        return "bad", None, None
    return "ok", data, sig


def _read_dict(path):
    status, data, _sig = _read_dict_sig(path)
    return status, data


def _url_run_id(url):
    if not isinstance(url, str):
        return None
    m = _RUN_URL_RE.search(url)
    return m.group(1) if m else None


def _setup_matches(job, setup):
    """Verify a sibling *-setup.json belongs to job (preventing a direct CLI setup run from leaking its runId/fields)."""
    if isinstance(job.get("workflow"), str) and job["workflow"] and setup.get("wfPath") != job["workflow"]:
        return False
    if job.get("mode") == "use" and isinstance(job.get("arg"), str) and job["arg"]:
        arg = job["arg"]
        want_wf = arg if arg.startswith(".github/workflows/") else f".github/workflows/{arg}"
        if setup.get("wfPath") != want_wf:
            return False
    if (isinstance(job.get("mode"), str) and job["mode"]
            and isinstance(setup.get("mode"), str) and setup["mode"] and setup["mode"] != job["mode"]):
        return False
    url_run = _url_run_id(job.get("url"))
    setup_gh = setup.get("runGh")
    if url_run is not None and setup_gh is not None and str(setup_gh) != url_run:
        return False
    started = fromdate_or(job.get("startedAt")) if isinstance(job.get("startedAt"), str) else None
    ended = fromdate_or(job.get("endedAt")) if isinstance(job.get("endedAt"), str) else None
    if started is not None or ended is not None:
        setup_at = fromdate_or(setup.get("at")) if isinstance(setup.get("at"), str) else None
        setup_run_at = setup.get("runAt")
        # ghc_job_start() voids any step=="done" setup before writing a new job unless retrying the exact same failed
        # setup. _read_jobs() reads *-job.json before *-setup.json and verifies the job did not change across the setup
        # read, so an unvoided done setup predating job.startedAt belongs to that retry (E17, E19).
        resumed = setup.get("step") == "done" and setup.get("runVoid") is not True
        if started is not None and not resumed:
            if setup_at is not None and setup_at < started:
                return False
            if isnum(setup_run_at) and setup_run_at < started:
                return False
        if ended is not None:
            if setup_at is not None and setup_at > ended:
                return False
            if isnum(setup_run_at) and setup_run_at > ended:
                return False
    return True


def _load_setups(ghc_dir):
    by_purpose = {}
    by_run = {}
    try:
        names = sorted(os.listdir(ghc_dir))
    except OSError:
        return by_purpose, by_run
    for name in names:
        if not name.endswith(SETUP_SUFFIX):
            continue
        status, data = _read_dict(os.path.join(ghc_dir, name))
        if status != "ok":
            continue
        stem = name[:-len(SETUP_SUFFIX)]
        purpose = data.get("purpose") if isinstance(data.get("purpose"), str) and data["purpose"] else stem
        by_purpose.setdefault(purpose, data)
        run_id = data.get("runId")
        if isinstance(run_id, str) and run_id and data.get("runVoid") is not True:
            by_run[(purpose, run_id)] = data
    return by_purpose, by_run


def _resolve_running_job(job_path, data, sig):
    """If a job says running and its sibling lock file already exists, flock(LOCK_NB) without creating the lock
    file and reread the JSON under the lock to detect dead processes cleanly."""
    if data.get("state") != "running":
        return "ok", data, sig
    lock_path = job_path[:-5] + ".lock"
    try:
        fd = os.open(lock_path, os.O_RDONLY | os.O_CLOEXEC)
    except OSError:
        return "ok", data, sig
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except (BlockingIOError, OSError):
            return "ok", data, sig
        status, reread, new_sig = _read_dict_sig(job_path)
        if status == "missing":
            return "missing", None, None
        if status != "ok":
            return "bad", None, None
        if reread.get("state") == "running":
            return "ok", {**reread, "state": "failed", "reason": reread.get("reason") or "it stopped before it ended"}, new_sig
        return "ok", reread, new_sig
    finally:
        os.close(fd)


def _job_field_ok(k, v):
    if v is None:
        return True
    if k in JOB_NUM_FIELDS:
        return isnum(v)
    return isinstance(v, str)


def _project_job(stem, data, by_purpose, by_run):
    if data.get("kind") == "write":
        return None
    entry = {}
    for k in JOB_FIELDS:
        if k in data:
            v = data[k]
            if not _job_field_ok(k, v):
                return _unreadable(stem)
            entry[k] = v
    if data.get("kind") != "setup":
        return entry
    if not isinstance(entry.get("id"), str) or not entry["id"]:
        entry["id"] = stem
    purpose = data.get("purpose") if isinstance(data.get("purpose"), str) and data["purpose"] else stem
    job_run_id = data.get("runId") if isinstance(data.get("runId"), str) and data["runId"] else None
    setup = by_run.get((purpose, job_run_id)) if job_run_id else by_purpose.get(purpose)
    if setup is not None and not _setup_matches(data, setup):
        setup = None
    entry["purpose"] = purpose
    for k in ("step", "mode"):
        if isinstance(data.get(k), str):
            entry[k] = data[k]
    if isinstance(data.get("adds"), bool):
        entry["adds"] = data["adds"]
    if isinstance(setup, dict):
        if "workflow" not in entry and isinstance(setup.get("wfPath"), str):
            entry["workflow"] = setup["wfPath"]
        if "sha" not in entry and isinstance(setup.get("headSha"), str):
            entry["sha"] = setup["headSha"]
        if isinstance(setup.get("pr"), int) and not isinstance(setup.get("pr"), bool):
            entry["pr"] = setup["pr"]
        if isinstance(setup.get("prUrl"), str):
            entry["prUrl"] = setup["prUrl"]
        if isinstance(setup.get("step"), str):
            entry["setupStep"] = setup["step"]
        if setup.get("runVoid") is not True:
            if "runId" not in entry and isinstance(setup.get("runId"), str):
                entry["runId"] = setup["runId"]
            if isinstance(setup.get("runGh"), (str, int)) and not isinstance(setup.get("runGh"), bool):
                entry["runGh"] = setup["runGh"]
            if isnum(setup.get("runAt")):
                entry["runAt"] = setup["runAt"]
    return entry


def _read_job_entry(job_path):
    status, data, sig = _read_dict_sig(job_path)
    if status != "ok":
        return status, None, None
    if data.get("kind") == "write":
        return "skip", None, None
    status, data, sig = _resolve_running_job(job_path, data, sig)
    if status != "ok":
        return status, None, None
    if data.get("kind") == "write":
        return "skip", None, None
    return "ok", data, sig


def _read_jobs(st):
    ghc_dir = os.path.join(st, "github-checks")
    try:
        names = sorted(os.listdir(ghc_dir))
    except OSError:
        return []
    # Read *-job.json before *-setup.json and verify each setup job stayed unchanged across the setup read.
    # ghc_job_start() voids any non-resumed setup before writing its new job, so this prevents pairing a pre-void
    # setup with a newly published job (E19).
    pending = []
    need_setups = False
    for name in names:
        if not name.endswith(JOB_SUFFIX):
            continue
        stem = name[:-len(JOB_SUFFIX)]
        job_path = os.path.join(ghc_dir, name)
        status, data, sig = _read_job_entry(job_path)
        if status in ("missing", "skip"):
            continue
        if status != "ok":
            pending.append((stem, job_path, None, None))
            continue
        if data.get("kind") == "setup":
            need_setups = True
        pending.append((stem, job_path, sig, data))
    by_purpose, by_run = _load_setups(ghc_dir) if need_setups else ({}, {})
    jobs = []
    for stem, job_path, sig, data in pending:
        if data is None:
            jobs.append(_unreadable(stem))
            continue
        if data.get("kind") != "setup":
            item = _project_job(stem, data, {}, {})
            if item is not None:
                jobs.append(item)
            continue
        cur_status, _cur_raw, cur_sig = _read_raw_sig(job_path)
        if cur_status == "ok" and cur_sig == sig:
            item = _project_job(stem, data, by_purpose, by_run)
            if item is not None:
                jobs.append(item)
            continue
        # Job changed while reading setups; retry job -> setups -> verify job unchanged.
        resolved = False
        for _ in range(2):
            status, data, sig = _read_job_entry(job_path)
            if status in ("missing", "skip"):
                resolved = True
                break
            if status != "ok":
                jobs.append(_unreadable(stem))
                resolved = True
                break
            if data.get("kind") != "setup":
                item = _project_job(stem, data, {}, {})
                if item is not None:
                    jobs.append(item)
                resolved = True
                break
            retry_purpose, retry_run = _load_setups(ghc_dir)
            cur_status, _cur_raw, cur_sig = _read_raw_sig(job_path)
            if cur_status == "ok" and cur_sig == sig:
                item = _project_job(stem, data, retry_purpose, retry_run)
                if item is not None:
                    jobs.append(item)
                resolved = True
                break
        if not resolved:
            item = _project_job(stem, data, {}, {})
            if item is not None:
                jobs.append(item)
    return jobs


def _read_probe(st):
    status, data = _read_dict(os.path.join(st, PROBE_FILE))
    if status == "missing":
        return None
    if status != "ok":
        return _unreadable()
    out = {}
    for k in PROBE_FIELDS:
        v = data.get(k)
        if v is not None and not (isinstance(v, str) or isnum(v)):
            return _unreadable()
        out[k] = v
    return out


def _card_check_resolved(lines):
    """True when lines contain a closing step, a passing/skipped github outcome, or a retried blocked line."""
    return any(
        y.get("step") in CARD_CLOSE_STEPS
        or (y.get("step") == "blocked" and isinstance(y.get("retriedAt"), str) and bool(y["retriedAt"]))
        or (y.get("step") == "github" and y.get("result") in ("pass", "skipped"))
        for y in lines
    )


def _read_card_checks(records, now):
    found = []
    for ls in health.bycard(records or []):
        last_idx = None
        blk_idx = None
        for idx, line in enumerate(ls):
            if line.get("step") == "github" and line.get("result") in CARD_OUTCOMES:
                last_idx = idx
            elif (line.get("step") == "blocked"
                  and isinstance(line.get("reason"), str)
                  and line["reason"].startswith("github: ")):
                blk_idx = idx
        # cc_stop() after a timeout/start failure writes a blocked "github: ..." line with no github outcome line.
        # Keep a preceding github outcome from the same attempt, and skip blocked attempts once a retry started.
        retry_after_blk = blk_idx is not None and any(
            y.get("step") == "start" and y.get("of") == "github"
            for y in ls[blk_idx + 1:]
        )
        use_blk = blk_idx is not None and not retry_after_blk and (
            last_idx is None or any(
                y.get("step") == "start" and y.get("of") == "github"
                for y in ls[last_idx + 1:blk_idx]
            )
        )
        if use_blk:
            g = ls[blk_idx]
            reason = g["reason"]
            res = "timed out" if _BLOCK_GH_TIMEOUT.search(reason) else "fail"
            unresolved = not _card_check_resolved(ls[blk_idx:])
            ts = fromdate_or(g.get("time")) if isinstance(g.get("time"), str) else None
            recent = ts is not None and now - ts <= RECENT_WINDOW_SEC
            if not (unresolved or recent):
                continue
            entry = {
                "card": g.get("card"),
                "issue": g.get("issue"),
                "result": res,
                "time": g.get("time"),
                "unresolved": unresolved,
                "reason": reason,
            }
            um = _BLOCK_GH_URL.search(reason)
            if um:
                entry["url"] = um.group(1)
            wm = _BLOCK_GH_WF.search(reason)
            if wm:
                entry["workflow"] = wm.group(1)
            # Keep unresolved blocked failures (rank 1) behind open/repairing failures (rank 0) so MAX_CARD_CHECKS
            # cannot let retained blocked cards evict an active repair (E1); resolved/recent items sit at rank 2.
            found.append((1 if unresolved else 2, -(ts if ts is not None else 0), str(g.get("card") or ""), entry))
            continue
        if retry_after_blk and (last_idx is None or last_idx < blk_idx):
            continue
        if last_idx is None:
            continue
        g = ls[last_idx]
        res = g["result"]
        later = ls[last_idx + 1:]
        unresolved = res == "fail" and not _card_check_resolved(later)
        ts = fromdate_or(g.get("time")) if isinstance(g.get("time"), str) else None
        recent = ts is not None and now - ts <= RECENT_WINDOW_SEC
        if not (unresolved or recent):
            continue
        entry = {
            "card": g.get("card"),
            "issue": g.get("issue"),
            "result": res,
            "time": g.get("time"),
            "unresolved": unresolved,
        }
        for k in CARD_CHECK_FIELDS:
            v = g.get(k)
            if isinstance(v, str) or isnum(v):
                entry[k] = v
        rank = (1 if any(y.get("step") == "blocked" for y in later) else 0) if unresolved else 2
        found.append((rank, -(ts if ts is not None else 0), str(g.get("card") or ""), entry))
    found.sort(key=lambda item: item[:3])
    return [item[3] for item in found[:MAX_CARD_CHECKS]]


def githubjobs(f, records, now):
    """Collect read-only local GitHub Actions job state for health.githubJobs."""
    st = getattr(f, "st", None)
    if isinstance(st, str) and st:
        jobs = _read_jobs(st)
        probe = _read_probe(st)
    else:
        jobs, probe = [], None
    return {
        "jobs": jobs,
        "probe": probe,
        "cardChecks": _read_card_checks(records, now),
    }

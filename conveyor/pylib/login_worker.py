# SPDX-License-Identifier: Apache-2.0
"""Decoupled host sign-in broker CLI (`conveyor.sh login start|status|code|cancel`).

Enforces max 1 active worker per host via flock on login.lock, detaches workers outside any HTTP request
(systemd-run --user --scope on Linux when available, else setsid), delivers pasted codes once through a
0600 FIFO, enforces bounded monotonic deadlines, recovers dead workers safely by verifying pgid + started,
erases persisted prompts on exit from waiting, and refuses cancel once committing begins.
"""
from __future__ import annotations

import errno
import fcntl
import os
import secrets
import selectors
import shutil
import signal
import stat
import subprocess
import sys
import time

from .login_accounts import (
    find_live_cards_using,
    host_lock,
    identity_sig,
    read_host_doc_locked,
    resolve_target,
)
from .login_common import (
    ACTIVE_PHASES,
    DEADLINES,
    INTENTS,
    MAX_CODE_BYTES,
    OPENCODE_POLL_SILENCE,
    TERMINAL_PHASES,
    HostPaths,
    LoginError,
    acquire_flock,
    complete_stream_text,
    emit_json,
    ensure_private_dir,
    host_paths,
    kill_pgid,
    kill_pgid_checked,
    normalize_cli,
    now_utc,
    open_lock_file,
    parse_agy_output,
    parse_claude_auth_url,
    parse_codex_prompt,
    proc_alive,
    proc_started,
    public_state,
    read_private_json,
    safe_unlink,
    save_login_state,
    validate_job_id,
    validate_pasted_code,
    write_private_json,
)
from .login_providers import (
    agy_should_fallback,
    cleanup_provider_artifacts,
    commit_provider_login,
    find_cli_bin,
    is_credential_store_error,
    loop_service_env,
    prepare_provider_launch,
)

_WORKER_TERM = False


def _on_worker_term(_signum: int, _frame) -> None:
    global _WORKER_TERM
    _WORKER_TERM = True


def _recover_dead_worker_locked(paths: HostPaths, state: dict | None) -> dict | None:
    """Safely clean up a non-terminal login.json when caller holds login.lock."""
    if not isinstance(state, dict):
        return state
    phase = state.get("phase")
    if phase in TERMINAL_PHASES:
        return state
    job_id = state.get("jobId") or ""
    pgid = state.get("pgid")
    child_started = state.get("childStarted")
    worker_pid = state.get("workerPid")
    worker_started = state.get("workerStarted")
    kill_pgid_checked(pgid, child_started)
    if isinstance(worker_pid, int) and worker_pid != os.getpid() and worker_pid > 1 and proc_alive(worker_pid, worker_started):
        try:
            os.kill(worker_pid, signal.SIGTERM)
        except OSError:
            pass
    if isinstance(job_id, str) and job_id:
        safe_unlink(paths.code_fifo(job_id))
        safe_unlink(paths.code_used(job_id))
        safe_unlink(paths.cancel_flag(job_id))
        safe_unlink(paths.job_file(job_id))
        safe_unlink(paths.noop_browser(job_id))
        stage = paths.stage_dir(job_id)
        if os.path.isdir(stage) and not os.path.islink(stage):
            shutil.rmtree(stage, ignore_errors=True)
    exp = state.get("expiresAtEpoch")
    expired = isinstance(exp, (int, float)) and time.time() >= exp
    state["phase"] = "expired" if expired else "failed"
    state["prompt"] = None
    state["error"] = "login_expired" if expired else "login_failed"
    state["errorDetail"] = "worker stopped before completion"
    return save_login_state(paths, state)


def _systemd_user_ok() -> bool:
    if sys.platform == "darwin" or not shutil.which("systemd-run"):
        return False
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    svc = os.path.join(os.path.dirname(here), ".claude", "scripts", "dashboard_term_service.sh")
    if not os.path.isfile(svc):
        return False
    try:
        res = subprocess.run(
            ["bash", "-c", 'set --; . "$1" && term_systemd_ok', "_", svc],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=False,
        )
        return res.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def _launch_detached_worker(paths: HostPaths, job_id: str, lock_fd: int) -> None:
    """Spawn detached `_worker` inheriting lock_fd with zero gap."""
    conveyor_sh = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "conveyor.sh")
    cmd = ["bash", conveyor_sh, "login", "_worker", job_id]
    env = dict(os.environ, CONVEYOR_LOGIN_LOCK_FD=str(lock_fd))
    os.set_inheritable(lock_fd, True)
    use_sd = _systemd_user_ok()
    try:
        if use_sd:
            full_cmd = [
                "systemd-run", "--user", "--scope", "--quiet", "--collect",
                "--description=Conveyor login worker", "--",
                "setsid", "-w", *cmd,
            ]
            subprocess.Popen(
                full_cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                pass_fds=(lock_fd,),
                env=env,
                start_new_session=True,
            )
        else:
            subprocess.Popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                pass_fds=(lock_fd,),
                env=env,
                start_new_session=True,
            )
    finally:
        os.set_inheritable(lock_fd, False)


def _create_code_fifo(fifo_path: str) -> None:
    ensure_private_dir(os.path.dirname(fifo_path))
    safe_unlink(fifo_path)
    old_mask = os.umask(0o177)
    try:
        os.mkfifo(fifo_path, 0o600)
    finally:
        os.umask(old_mask)
    os.chmod(fifo_path, 0o600)


def _verify_fifo(fifo_path: str) -> int:
    if os.path.islink(fifo_path):
        raise LoginError("code_rejected", "code FIFO must not be a symlink")
    flags = os.O_WRONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(fifo_path, flags)
    except OSError as exc:
        if exc.errno == errno.ENXIO:
            raise LoginError("invalid_input", "login worker is not accepting codes right now", exit_code=4) from exc
        if exc.errno == errno.ENOENT:
            raise LoginError("code_already_used", "code input is no longer open", exit_code=4) from exc
        raise LoginError("invalid_input", "cannot open code FIFO", exit_code=4) from exc
    st = os.fstat(fd)
    if not stat.S_ISFIFO(st.st_mode) or st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) != 0o600:
        os.close(fd)
        raise LoginError("code_rejected", "code FIFO failed ownership or permission check")
    return fd


def start_login(paths: HostPaths, cli: str, intent: str | None = None, account: str | None = None) -> dict:
    """Validate request, enforce single active worker via login.lock, and spawn detached worker."""
    canon = normalize_cli(cli)
    if intent is None:
        if account and account != "default" and canon in ("claude", "codex"):
            intent = "reauth" if _is_account_listed(paths, canon, account) else "add"
        else:
            intent = "reauth"
    if intent not in INTENTS:
        raise LoginError("invalid_input", f"invalid intent '{intent}'", exit_code=2)
    acct = account or "default"

    ensure_private_dir(paths.mach)
    ensure_private_dir(paths.login_jobs)
    lfd = open_lock_file(paths.login_lock)
    close_lfd = True
    try:
        if not acquire_flock(lfd, blocking=False):
            cur = read_private_json(paths.login_state, label="login state")
            return {
                "ok": False,
                "error": "worker_busy",
                "message": "another sign-in job is already active on this host",
                "job": public_state(cur),
            }
        # Recover any stale non-terminal login.json now that we hold login.lock.
        prev = read_private_json(paths.login_state, label="login state")
        if prev and prev.get("phase") not in TERMINAL_PHASES:
            _recover_dead_worker_locked(paths, prev)

        # Verify CLI binary exists before creating a job (using loop service env for Antigravity).
        if canon == "antigravity":
            svc_env, _ = loop_service_env(paths)
            find_cli_bin(canon, svc_env)
        else:
            find_cli_bin(canon)

        # Validate account name, path safety, collisions under $HOST.lock (read-only).
        doc: dict = {}
        if os.path.lexists(paths.host):
            with host_lock(paths.host) as (dir_fd, fname):
                doc, _, _ = read_host_doc_locked(dir_fd, fname, paths.host)
        target_dir, display_dir, _ = resolve_target(canon, acct, intent, paths, doc)

        # Codex refuses re-auth while a live card uses that account.
        if canon == "codex" and intent == "reauth":
            busy = find_live_cards_using(paths, "codex", acct)
            if busy:
                return {
                    "ok": False,
                    "error": "account_busy",
                    "message": f"Codex account '{acct}' is in use by live card(s) in: {', '.join(busy)}",
                    "affectedProjects": busy,
                }

        old_sig = ""
        if intent == "reauth" and target_dir:
            old_sig = identity_sig(canon, target_dir, paths.home)

        deadline = DEADLINES[canon]
        now_epoch = time.time()
        exp_epoch = now_epoch + deadline
        expires_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(exp_epoch))
        job_id = f"lg-{int(now_epoch)}-{secrets.token_hex(6)}"

        state = {
            "jobId": job_id,
            "cli": canon,
            "intent": intent,
            "account": acct,
            "phase": "starting",
            "prompt": None,
            "error": None,
            "errorDetail": None,
            "verificationUrl": None,
            "expiresAt": expires_at,
            "expiresAtEpoch": exp_epoch,
            "startedAt": now_utc(),
            "updatedAt": now_utc(),
            "workerPid": None,
            "workerStarted": None,
            "pgid": None,
            "childStarted": None,
            "codeAccepted": False,
            "lastPollEpoch": now_epoch,
            "pollSilenceSeconds": OPENCODE_POLL_SILENCE if canon == "opencode" else None,
        }
        job_spec = {
            "jobId": job_id,
            "cli": canon,
            "intent": intent,
            "account": acct,
            "targetDir": target_dir,
            "displayDir": display_dir,
            "oldSig": old_sig,
            "deadlineSeconds": deadline,
            "expiresAtEpoch": exp_epoch,
        }
        write_private_json(paths.job_file(job_id), job_spec, prefix=".job.", label="login job")
        save_login_state(paths, state)
        _launch_detached_worker(paths, job_id, lfd)
        os.close(lfd)
        close_lfd = False
        pub = public_state(state) or {}
        return {"ok": True, **pub}
    finally:
        if close_lfd:
            os.close(lfd)


def _is_account_listed(paths: HostPaths, cli: str, name: str) -> bool:
    if not os.path.lexists(paths.host):
        return False
    try:
        with host_lock(paths.host) as (dir_fd, fname):
            doc, _, _ = read_host_doc_locked(dir_fd, fname, paths.host)
    except LoginError:
        return False
    key = "accounts" if cli == "claude" else "codexAccounts"
    raw = doc.get(key)
    if isinstance(raw, list):
        return any(isinstance(x, dict) and x.get("name") == name for x in raw)
    return False


def status_login(paths: HostPaths, job_id: str | None = None) -> dict:
    """Return current sanitized login job state, recovering a dead worker safely if needed."""
    state = read_private_json(paths.login_state, label="login state")
    if state is None:
        return {"ok": True, "job": None}
    if job_id and state.get("jobId") != job_id:
        raise LoginError("no_active_job", "no matching sign-in job found", exit_code=1)

    if state.get("phase") in ACTIVE_PHASES:
        # Check if lock is free -> worker died unexpectedly; recover under login.lock.
        lfd = open_lock_file(paths.login_lock)
        try:
            if acquire_flock(lfd, blocking=False):
                state = read_private_json(paths.login_state, label="login state")
                if state and state.get("phase") in ACTIVE_PHASES:
                    state = _recover_dead_worker_locked(paths, state)
        finally:
            os.close(lfd)

    # Update poll timestamp for active OpenCode job so browser-poll silence expiry resets.
    if state and state.get("cli") == "opencode" and state.get("phase") in ACTIVE_PHASES:
        exp = state.get("expiresAtEpoch")
        if isinstance(exp, (int, float)) and time.time() < exp:
            state["lastPollEpoch"] = time.time()
            try:
                save_login_state(paths, state)
            except LoginError:
                pass

    return {"ok": True, "job": public_state(state)}


def send_code(paths: HostPaths, job_id: str, raw_stdin: bytes) -> dict:
    """Validate and deliver a single pasted code via the job's 0600 FIFO."""
    validate_job_id(job_id)
    code = validate_pasted_code(raw_stdin)
    state = read_private_json(paths.login_state, label="login state")
    if not state or state.get("jobId") != job_id:
        raise LoginError("no_active_job", "no matching sign-in job found", exit_code=1)
    if state.get("phase") != "waiting":
        raise LoginError("invalid_input", "sign-in job is not waiting for a code", exit_code=4)
    if state.get("codeAccepted"):
        raise LoginError("code_already_used", "a code has already been accepted for this job", exit_code=4)

    used_path = paths.code_used(job_id)
    fifo_path = paths.code_fifo(job_id)
    flags = os.O_CREAT | os.O_EXCL | os.O_WRONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        ufd = os.open(used_path, flags, 0o600)
        os.close(ufd)
    except FileExistsError as exc:
        raise LoginError("code_already_used", "a code has already been accepted for this job", exit_code=4) from exc

    fd = None
    try:
        fd = _verify_fifo(fifo_path)
        payload = (code + "\n").encode("utf-8")
        written = os.write(fd, payload)
        if written != len(payload):
            raise LoginError("code_rejected", "failed to deliver full code to sign-in worker", exit_code=1)
    except Exception:
        # Release one-shot guard only if nothing was written.
        safe_unlink(used_path)
        raise
    finally:
        if fd is not None:
            os.close(fd)
    return {"ok": True, "jobId": job_id, "accepted": True}


def cancel_login(paths: HostPaths, job_id: str | None = None, wait_seconds: float = 6.0) -> dict:
    """Cancel an active login job unless it has already entered committing."""
    state = read_private_json(paths.login_state, label="login state")
    if state is None:
        raise LoginError("no_active_job", "no sign-in job found", exit_code=1)
    cur_id = state.get("jobId") or ""
    if job_id and cur_id != job_id:
        raise LoginError("no_active_job", "no matching sign-in job found", exit_code=1)
    phase = state.get("phase")
    if phase in TERMINAL_PHASES:
        return {"ok": True, "job": public_state(state), "alreadyTerminal": True}
    if phase == "committing":
        return {
            "ok": False,
            "error": "conflict_committing",
            "message": "sign-in job is already committing credentials and cannot be cancelled",
            "job": public_state(state),
        }

    # Write cancel flag atomically (O_NOFOLLOW).
    ensure_private_dir(paths.login_jobs)
    cflag = paths.cancel_flag(cur_id)
    try:
        fd = os.open(cflag, os.O_CREAT | os.O_WRONLY | getattr(os, "O_NOFOLLOW", 0), 0o600)
        os.close(fd)
    except OSError:
        pass

    # If worker already exited and lock is free, recover cleanly now.
    lfd = open_lock_file(paths.login_lock)
    try:
        if acquire_flock(lfd, blocking=False):
            latest = read_private_json(paths.login_state, label="login state")
            if latest and latest.get("jobId") == cur_id:
                if latest.get("phase") == "committing":
                    return {
                        "ok": False,
                        "error": "conflict_committing",
                        "message": "sign-in job is already committing credentials and cannot be cancelled",
                        "job": public_state(latest),
                    }
                if latest.get("phase") not in TERMINAL_PHASES:
                    kill_pgid_checked(latest.get("pgid"), latest.get("childStarted"))
                    latest["phase"] = "cancelled"
                    latest["prompt"] = None
                    latest["error"] = "cancelled"
                    latest["errorDetail"] = None
                    safe_unlink(paths.code_fifo(cur_id))
                    safe_unlink(paths.code_used(cur_id))
                    safe_unlink(cflag)
                    latest = save_login_state(paths, latest)
                return {"ok": True, "job": public_state(latest)}
    finally:
        os.close(lfd)

    # Signal live worker (verified by pid + lstart).
    wpid = state.get("workerPid")
    wstart = state.get("workerStarted")
    if isinstance(wpid, int) and wpid > 1 and proc_alive(wpid, wstart):
        try:
            os.kill(wpid, signal.SIGTERM)
        except OSError:
            pass

    # Wait briefly for worker to reach terminal phase or committing.
    deadline = time.monotonic() + wait_seconds
    while time.monotonic() < deadline:
        latest = read_private_json(paths.login_state, label="login state")
        if not latest or latest.get("jobId") != cur_id:
            break
        if latest.get("phase") in TERMINAL_PHASES:
            return {"ok": True, "job": public_state(latest)}
        if latest.get("phase") == "committing":
            return {
                "ok": False,
                "error": "conflict_committing",
                "message": "sign-in job is already committing credentials and cannot be cancelled",
                "job": public_state(latest),
            }
        time.sleep(0.05)

    latest = read_private_json(paths.login_state, label="login state")
    if latest and latest.get("phase") == "committing":
        return {
            "ok": False,
            "error": "conflict_committing",
            "message": "sign-in job is already committing credentials and cannot be cancelled",
            "job": public_state(latest),
        }
    return {"ok": True, "job": public_state(latest)}


def _run_opencode_watcher(paths: HostPaths, state: dict, spec: dict) -> None:
    """Hold login.lock while OpenCode runs in the host PTY helper; enforce deadline & poll silence."""
    job_id = spec["jobId"]
    cancel_path = paths.cancel_flag(job_id)
    deadline_mono = time.monotonic() + max(1.0, float(spec["expiresAtEpoch"] - time.time()))
    state["phase"] = "waiting"
    state["prompt"] = {"mode": "pty"}
    state["lastPollEpoch"] = time.time()
    save_login_state(paths, state)

    try:
        while not _WORKER_TERM:
            if os.path.lexists(cancel_path):
                cur = read_private_json(paths.login_state, label="login state") or state
                kill_pgid_checked(cur.get("pgid"), cur.get("childStarted"))
                cur["phase"] = "cancelled"
                cur["prompt"] = None
                cur["error"] = "cancelled"
                save_login_state(paths, cur)
                return
            cur = read_private_json(paths.login_state, label="login state") or state
            if cur.get("jobId") != job_id or cur.get("phase") in TERMINAL_PHASES:
                return
            if time.monotonic() >= deadline_mono:
                kill_pgid_checked(cur.get("pgid"), cur.get("childStarted"))
                cur["phase"] = "expired"
                cur["prompt"] = None
                cur["error"] = "login_expired"
                cur["errorDetail"] = "deadline exceeded"
                save_login_state(paths, cur)
                return
            lp = cur.get("lastPollEpoch")
            if isinstance(lp, (int, float)) and time.time() - lp > OPENCODE_POLL_SILENCE:
                kill_pgid_checked(cur.get("pgid"), cur.get("childStarted"))
                cur["phase"] = "expired"
                cur["prompt"] = None
                cur["error"] = "login_expired"
                cur["errorDetail"] = "browser poll silence expired"
                save_login_state(paths, cur)
                return
            time.sleep(0.1)
        # Worker received SIGTERM (cancel).
        cur = read_private_json(paths.login_state, label="login state") or state
        if cur.get("jobId") == job_id and cur.get("phase") not in TERMINAL_PHASES:
            kill_pgid_checked(cur.get("pgid"), cur.get("childStarted"))
            cur["phase"] = "cancelled"
            cur["prompt"] = None
            cur["error"] = "cancelled"
            save_login_state(paths, cur)
    finally:
        safe_unlink(cancel_path)


def _run_subprocess_worker(paths: HostPaths, state: dict, spec: dict, *, agy_fallback: bool = False) -> tuple[str, str | None, str | None, str | None, dict]:
    """Run Claude, Codex, or Antigravity login child.

    Returns (final_phase, error_code, error_detail, verification_url, meta).
    Special internal phase 'agy_fallback' requests a pre-link retry with `agy acp --login`.
    """
    job_id = spec["jobId"]
    cli = spec["cli"]
    intent = spec["intent"]
    target_dir = spec["targetDir"]
    cancel_path = paths.cancel_flag(job_id)
    fifo_path = paths.code_fifo(job_id)
    used_path = paths.code_used(job_id)

    meta: dict = {}
    proc = None
    fifo_fd = -1
    sel = selectors.DefaultSelector()
    stdout_buf = ""
    stderr_buf = ""
    stdout_eof = False
    stderr_eof = False
    prompt_emitted = False
    code_sent = False
    verify_seen_at: float | None = None
    deadline_mono = time.monotonic() + max(1.0, float(spec["expiresAtEpoch"] - time.time()))

    try:
        argv, env, meta = prepare_provider_launch(cli, intent, target_dir, job_id, paths, agy_fallback=agy_fallback)
        _create_code_fifo(fifo_path)
        fifo_fd = os.open(fifo_path, os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0))
        proc = subprocess.Popen(
            argv,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            close_fds=True,
            start_new_session=True,
        )
        state["pgid"] = proc.pid
        state["childStarted"] = proc_started(proc.pid)
        state["backendSource"] = meta.get("backendSource")
        save_login_state(paths, state)

        assert proc.stdout is not None and proc.stderr is not None and proc.stdin is not None
        os.set_blocking(proc.stdout.fileno(), False)
        os.set_blocking(proc.stderr.fileno(), False)
        sel.register(proc.stdout.fileno(), selectors.EVENT_READ, "stdout")
        sel.register(proc.stderr.fileno(), selectors.EVENT_READ, "stderr")
        sel.register(fifo_fd, selectors.EVENT_READ, "fifo")

        fifo_buf = b""
        while True:
            if _WORKER_TERM or os.path.lexists(cancel_path):
                kill_pgid(proc.pid)
                return "cancelled", "cancelled", None, None, meta
            if time.monotonic() >= deadline_mono:
                kill_pgid(proc.pid)
                return "expired", "login_expired", "deadline exceeded", None, meta
            if verify_seen_at is not None and time.monotonic() - verify_seen_at >= 0.5:
                kill_pgid(proc.pid)
                return "failed", "verification_required", "account verification required", None, meta

            events = sel.select(timeout=0.05)
            for key, _ in events:
                if key.data in ("stdout", "stderr"):
                    try:
                        chunk = os.read(key.fd, 16384)
                    except BlockingIOError:
                        continue
                    except OSError:
                        chunk = b""
                    if not chunk:
                        sel.unregister(key.fd)
                        if key.data == "stdout":
                            stdout_eof = True
                        else:
                            stderr_eof = True
                    else:
                        text = chunk.decode("utf-8", "replace")
                        if key.data == "stdout":
                            stdout_buf += text
                        else:
                            stderr_buf += text
                        # Bound in-memory output buffers to avoid unbounded growth.
                        if len(stdout_buf) > 131072:
                            stdout_buf = stdout_buf[-65536:]
                        if len(stderr_buf) > 131072:
                            stderr_buf = stderr_buf[-65536:]

                    if not prompt_emitted:
                        try:
                            if cli == "claude":
                                ready_out = complete_stream_text(stdout_buf, eof=stdout_eof)
                                url = parse_claude_auth_url(ready_out)
                                if url:
                                    prompt_emitted = True
                                    state["phase"] = "waiting"
                                    state["prompt"] = {"url": url}
                                    save_login_state(paths, state)
                            elif cli == "codex":
                                ready_all = (
                                    complete_stream_text(stdout_buf, eof=stdout_eof)
                                    + "\n"
                                    + complete_stream_text(stderr_buf, eof=stderr_eof)
                                )
                                prompt = parse_codex_prompt(ready_all)
                                if prompt:
                                    prompt_emitted = True
                                    state["phase"] = "waiting"
                                    state["prompt"] = prompt
                                    save_login_state(paths, state)
                            elif cli == "antigravity":
                                ready_all = (
                                    complete_stream_text(stdout_buf, eof=stdout_eof)
                                    + "\n"
                                    + complete_stream_text(stderr_buf, eof=stderr_eof)
                                )
                                kind, val = parse_agy_output(ready_all)
                                if kind == "verification_required":
                                    if val is not None:
                                        kill_pgid(proc.pid)
                                        return "failed", "verification_required", "account verification required", val, meta
                                    if verify_seen_at is None:
                                        verify_seen_at = time.monotonic()
                                elif kind == "url" and val:
                                    prompt_emitted = True
                                    state["phase"] = "waiting"
                                    state["prompt"] = {"url": val}
                                    save_login_state(paths, state)
                        except LoginError as exc:
                            kill_pgid(proc.pid)
                            return "failed", exc.code, exc.message, exc.verification_url, meta

                elif key.data == "fifo" and not code_sent:
                    try:
                        chunk = os.read(key.fd, MAX_CODE_BYTES + 16)
                    except BlockingIOError:
                        continue
                    except OSError:
                        chunk = b""
                    if chunk:
                        fifo_buf += chunk
                        if len(fifo_buf) > MAX_CODE_BYTES + 4:
                            sel.unregister(fifo_fd)
                            os.close(fifo_fd)
                            fifo_fd = -1
                            safe_unlink(fifo_path)
                            continue
                        if b"\n" in fifo_buf:
                            line = fifo_buf.split(b"\n", 1)[0] + b"\n"
                            try:
                                cleaned = validate_pasted_code(line)
                            except LoginError:
                                fifo_buf = b""
                                continue
                            code_sent = True
                            try:
                                proc.stdin.write((cleaned + "\n").encode("utf-8"))
                                proc.stdin.flush()
                            except OSError:
                                pass
                            sel.unregister(fifo_fd)
                            os.close(fifo_fd)
                            fifo_fd = -1
                            safe_unlink(fifo_path)
                            state["codeAccepted"] = True
                            state["phase"] = "verifying"
                            state["prompt"] = None
                            save_login_state(paths, state)

            rc = proc.poll()
            if rc is not None:
                # Drain any trailing stdout/stderr.
                for fd_obj, label in ((proc.stdout, "stdout"), (proc.stderr, "stderr")):
                    try:
                        rem = os.read(fd_obj.fileno(), 32768)
                    except OSError:
                        rem = b""
                    if rem:
                        if label == "stdout":
                            stdout_buf += rem.decode("utf-8", "replace")
                        else:
                            stderr_buf += rem.decode("utf-8", "replace")
                break

        # Final output check (e.g., VALIDATION_REQUIRED right before exit).
        combined = stdout_buf + "\n" + stderr_buf
        if cli == "antigravity" and "VALIDATION_REQUIRED" in combined:
            kind, val = parse_agy_output(combined)
            if kind == "verification_required":
                return "failed", "verification_required", "account verification required", val, meta

        if rc != 0:
            if cli == "antigravity" and not agy_fallback and not prompt_emitted and agy_should_fallback(combined):
                return "agy_fallback", None, None, None, meta
            if cli == "antigravity" and is_credential_store_error(combined):
                return "failed", "credential_store_unavailable", "credential store is unavailable", None, meta
            return "failed", "login_failed", f"cli exited {rc}", None, meta

        # Transition to verifying (immediately erases prompt!).
        state["phase"] = "verifying"
        state["prompt"] = None
        save_login_state(paths, state)

        # Final cancel check before entering committing.
        if _WORKER_TERM or os.path.lexists(cancel_path):
            return "cancelled", "cancelled", None, None, meta

        # Enter committing: from here on cancel returns conflict_committing.
        state["phase"] = "committing"
        state["prompt"] = None
        save_login_state(paths, state)

        commit_provider_login(
            cli, intent, spec["account"], target_dir, spec["displayDir"], spec.get("oldSig", ""), meta, paths
        )
        return "succeeded", None, None, None, meta
    except LoginError as exc:
        if proc is not None and proc.poll() is None:
            kill_pgid(proc.pid)
        return "failed", exc.code, exc.message, exc.verification_url, meta
    finally:
        sel.close()
        if fifo_fd >= 0:
            try:
                os.close(fifo_fd)
            except OSError:
                pass
        safe_unlink(fifo_path)
        safe_unlink(used_path)
        safe_unlink(cancel_path)
        if proc is not None:
            if proc.poll() is None:
                kill_pgid(proc.pid)
            for stream in (proc.stdin, proc.stdout, proc.stderr):
                if stream is not None:
                    try:
                        stream.close()
                    except OSError:
                        pass
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass


def run_worker(paths: HostPaths, job_id: str) -> int:
    global _WORKER_TERM
    _WORKER_TERM = False
    validate_job_id(job_id)
    signal.signal(signal.SIGTERM, _on_worker_term)
    signal.signal(signal.SIGINT, _on_worker_term)

    raw_fd = os.environ.pop("CONVEYOR_LOGIN_LOCK_FD", "")
    lfd = -1
    if raw_fd.isdigit() and int(raw_fd) >= 3:
        cand = int(raw_fd)
        try:
            fcntl.flock(cand, fcntl.LOCK_EX | fcntl.LOCK_NB)
            lfd = cand
        except OSError:
            lfd = -1
    if lfd < 0:
        lfd = open_lock_file(paths.login_lock)
        if not acquire_flock(lfd, blocking=False):
            os.close(lfd)
            return 4

    state: dict | None = None
    try:
        spec = read_private_json(paths.job_file(job_id), label="login job")
        safe_unlink(paths.job_file(job_id))
        if not isinstance(spec, dict) or spec.get("jobId") != job_id:
            return 1
        state = read_private_json(paths.login_state, label="login state")
        if not isinstance(state, dict) or state.get("jobId") != job_id:
            return 1
        state["workerPid"] = os.getpid()
        state["workerStarted"] = proc_started(os.getpid())
        save_login_state(paths, state)

        if spec["cli"] == "opencode":
            _run_opencode_watcher(paths, state, spec)
            return 0

        phase, err, detail, verify_url, meta = _run_subprocess_worker(paths, state, spec, agy_fallback=False)
        if phase == "agy_fallback":
            cleanup_provider_artifacts(meta)
            phase, err, detail, verify_url, meta = _run_subprocess_worker(paths, state, spec, agy_fallback=True)
        cleanup_provider_artifacts(
            meta,
            remove_created_target=(phase != "succeeded" and spec["intent"] == "add"),
            target_dir=spec.get("targetDir", ""),
        )
        state["phase"] = phase
        state["prompt"] = None
        state["error"] = err
        state["errorDetail"] = detail
        state["verificationUrl"] = verify_url
        save_login_state(paths, state)
        return 0 if phase == "succeeded" else 1
    except LoginError as exc:
        if isinstance(state, dict) and state.get("jobId") == job_id and state.get("phase") not in TERMINAL_PHASES:
            state["phase"] = "failed"
            state["prompt"] = None
            state["error"] = exc.code
            state["errorDetail"] = exc.message
            state["verificationUrl"] = exc.verification_url
            try:
                save_login_state(paths, state)
            except LoginError:
                pass
        return 1
    finally:
        os.close(lfd)


def _usage() -> None:
    print(
        "usage: conveyor.sh login start <claude|codex|opencode|antigravity> [--intent add|reauth] [--account <name>] [--json]\n"
        "       conveyor.sh login status [--job <id>] [--json]\n"
        "       conveyor.sh login code --job <id> [--json]\n"
        "       conveyor.sh login cancel [--job <id>] [--json]\n"
        "       conveyor.sh login pty --job <id> [--cols <n>] [--rows <n>]",
        file=sys.stderr,
    )


def _pop_flag(args: list[str], flag: str) -> tuple[bool, list[str]]:
    if flag in args:
        return True, [a for a in args if a != flag]
    return False, args


def _parse_opt(args: list[str], opt: str) -> tuple[str | None, list[str]]:
    out: list[str] = []
    val: str | None = None
    i = 0
    while i < len(args):
        if args[i] == opt:
            if i + 1 >= len(args):
                raise LoginError("invalid_input", f"{opt} requires a value", exit_code=2)
            if val is not None:
                raise LoginError("invalid_input", f"{opt} may be given only once", exit_code=2)
            val = args[i + 1]
            i += 2
        else:
            out.append(args[i])
            i += 1
    return val, out


def main(argv: list[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if not args:
        _usage()
        return 2
    sub = args[0]
    rest = args[1:]
    as_json, rest = _pop_flag(rest, "--json")
    try:
        paths = host_paths()
        if sub == "_worker":
            if len(rest) != 1:
                return 2
            return run_worker(paths, rest[0])
        if sub == "start":
            intent, rest = _parse_opt(rest, "--intent")
            acct, rest = _parse_opt(rest, "--account")
            if len(rest) != 1:
                _usage()
                return 2
            res = start_login(paths, rest[0], intent=intent, account=acct)
            if as_json:
                emit_json(res)
            elif res.get("ok"):
                print(f"started {res['cli']} login ({res['jobId']})")
            else:
                print(f"conveyor: {res.get('message')}", file=sys.stderr)
            if res.get("ok"):
                return 0
            return 4 if res.get("error") in ("worker_busy", "account_busy") else 1
        if sub == "status":
            job_id, rest = _parse_opt(rest, "--job")
            if rest:
                _usage()
                return 2
            res = status_login(paths, job_id=job_id)
            if as_json:
                emit_json(res)
            else:
                job = res.get("job")
                if not job:
                    print("no login job")
                else:
                    print(f"{job['jobId']}\t{job['cli']}\t{job['phase']}")
            return 0
        if sub == "code":
            job_id, rest = _parse_opt(rest, "--job")
            if rest or not job_id:
                _usage()
                return 2
            raw = sys.stdin.buffer.read(MAX_CODE_BYTES + 3)
            res = send_code(paths, job_id, raw)
            if as_json:
                emit_json(res)
            else:
                print(f"code accepted for {job_id}")
            return 0
        if sub == "cancel":
            job_id, rest = _parse_opt(rest, "--job")
            if rest:
                _usage()
                return 2
            res = cancel_login(paths, job_id=job_id)
            if as_json:
                emit_json(res)
            elif res.get("ok"):
                job = res.get("job") or {}
                print(f"cancelled {job.get('jobId', '')} ({job.get('phase', '')})")
            else:
                print(f"conveyor: {res.get('message')}", file=sys.stderr)
            return 0 if res.get("ok") else 4
        _usage()
        return 2
    except LoginError as exc:
        if as_json:
            payload = {"ok": False, "error": exc.code, "message": exc.message}
            if exc.verification_url:
                payload["verificationUrl"] = exc.verification_url
            emit_json(payload)
        else:
            print(f"conveyor: {exc.message}", file=sys.stderr)
        return exc.exit_code


if __name__ == "__main__":
    sys.exit(main())

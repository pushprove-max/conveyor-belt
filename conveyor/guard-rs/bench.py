#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Repeatable end-to-end benchmark for conveyor-guard vs warmed Bash + sh-accel.

Runs representative PreToolUse and Stop calls through the real wrapper scripts
(guard-dispatch.sh, guardrun.sh, opencode/guard.sh) and fresh Node startup via
opencode/screen.mjs, comparing:
  - sh+accel:    CONVEYOR_GUARD_BIN=sh with warmed sh-accel cache (Linux only)
  - sh-no-accel: CONVEYOR_GUARD_BIN=sh with empty cache and no BASH_ENV
  - rust:        CONVEYOR_GUARD_BIN=rust pointing at a temp XDG_DATA_HOME copy

Measures wall-clock latency (p50, p95, mean) via time.perf_counter_ns() and
process + waited descendant CPU time (user, sys, total) via os.wait4().
Never modifies installed() trees, $VERSIONS/<sha>, or user data/cache dirs.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import shlex
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
CONVEYOR_DIR = SCRIPT_DIR.parent
REPO_ROOT = CONVEYOR_DIR.parent

SCREEN_JS = (
    "const { screen } = await import(process.argv[1]);"
    "const [settings, dir, tool, inputJson] = process.argv.slice(2);"
    "const res = screen(settings, dir, dir, 'bench-s1', tool, JSON.parse(inputJson));"
    "if (res !== null) process.stdout.write(JSON.stringify(res));"
)


@dataclass(frozen=True)
class Scenario:
    name: str
    description: str
    argv: list[str]
    payload: dict[str, Any]
    expected_rc: int
    expect_stderr_contains: str = ""


def sh_quote(text: str) -> str:
    return "'" + text.replace("'", "'\\''") + "'"


def find_cargo() -> tuple[str | None, dict[str, str]]:
    env_extra: dict[str, str] = {}
    cargo = shutil.which("cargo")
    home = os.environ.get("HOME", "")
    if not cargo and home:
        cand = Path(home) / ".cargo" / "bin" / "cargo"
        if cand.is_file() and os.access(cand, os.X_OK):
            cargo = str(cand)
    if cargo and home:
        ch = os.environ.get("CARGO_HOME") or str(Path(home) / ".cargo")
        rh = os.environ.get("RUSTUP_HOME") or str(Path(home) / ".rustup")
        if Path(ch).is_dir():
            env_extra["CARGO_HOME"] = ch
        if Path(rh).is_dir():
            env_extra["RUSTUP_HOME"] = rh
    return cargo, env_extra


def resolve_binary(bin_arg: str | None, build: bool) -> Path:
    if bin_arg:
        p = Path(bin_arg).resolve()
        if not (p.is_file() and os.access(p, os.X_OK)):
            sys.exit(f"bench: --bin {p} is missing or not executable")
        return p
    default_bin = SCRIPT_DIR / "target" / "release" / "conveyor-guard"
    if default_bin.is_file() and os.access(default_bin, os.X_OK) and not build:
        return default_bin
    cargo, cargo_env = find_cargo()
    if not cargo:
        sys.exit(
            "bench: release binary not found and cargo is unavailable; "
            "pass --bin <path> to a built conveyor-guard binary"
        )
    env = os.environ.copy()
    env.update(cargo_env)
    cmd = [
        cargo,
        "build",
        "--release",
        "--manifest-path",
        str(SCRIPT_DIR / "Cargo.toml"),
        "--locked",
    ]
    print(f"bench: building release binary: {shlex.join(cmd)}", file=sys.stderr)
    proc = subprocess.run(cmd, env=env, check=False)
    if proc.returncode != 0:
        sys.exit(f"bench: cargo build failed with exit {proc.returncode}")
    if not (default_bin.is_file() and os.access(default_bin, os.X_OK)):
        sys.exit(f"bench: expected binary missing after build: {default_bin}")
    return default_bin


def install_temp_rust_bin(src_bin: Path, tmp_xdg_data: Path) -> Path:
    dest_dir = tmp_xdg_data / "conveyor" / "bin"
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest = dest_dir / "conveyor-guard"
    shutil.copy2(src_bin, dest)
    dest.chmod(0o755)
    return dest


def warm_sh_accel(cache_dir: Path | None, fallback_dir: Path) -> tuple[Path, dict[str, Any]]:
    info: dict[str, Any] = {
        "supported": sys.platform.startswith("linux"),
        "active": False,
        "jq_builtin": False,
        "so_file": "",
    }
    if not info["supported"]:
        return (cache_dir or fallback_dir), info
    load_sh = CONVEYOR_DIR / "tools" / "sh-accel" / "load.sh"
    if not load_sh.is_file():
        return (cache_dir or fallback_dir), info

    if cache_dir is None:
        user_cache = os.environ.get("XDG_CACHE_HOME") or ""
        if not user_cache:
            home = os.environ.get("HOME") or ""
            if home:
                user_cache = str(Path(home) / ".cache")
        if user_cache:
            target = Path(user_cache)
            # Prefer an already-warmed cache without writing to it; compile in fallback_dir if missing.
            probe_env = base_clean_env()
            probe_env["XDG_CACHE_HOME"] = str(target)
            probe_cmd = (
                f". {sh_quote(str(load_sh))} --cached-only; "
                'printf "%s\\n%s\\n" "${CONVEYOR_SH_ACCEL_SO:-}" "$(command -v jq || true)"'
            )
            res = subprocess.run(["bash", "-c", probe_cmd], env=probe_env, text=True, capture_output=True, check=False)
            lines = res.stdout.splitlines()
            so_path = lines[0] if lines else ""
            if so_path and Path(so_path).is_file():
                info["active"] = True
                info["so_file"] = Path(so_path).name
                info["jq_builtin"] = (lines[1] if len(lines) > 1 else "") == "jq"
                return target, info
        target = fallback_dir
        target.mkdir(parents=True, exist_ok=True)
    else:
        target = cache_dir

    # Warm once via load.sh (never compiles during timed calls).
    env = base_clean_env()
    env["XDG_CACHE_HOME"] = str(target)
    subprocess.run(["bash", str(load_sh)], env=env, check=False, stdout=subprocess.DEVNULL)

    probe = (
        f". {sh_quote(str(load_sh))} --cached-only; "
        'printf "%s\\n%s\\n" "${CONVEYOR_SH_ACCEL_SO:-}" "$(command -v jq || true)"'
    )
    res = subprocess.run(
        ["bash", "-c", probe],
        env=env,
        text=True,
        capture_output=True,
        check=False,
    )
    lines = res.stdout.splitlines()
    so_path = lines[0] if lines else ""
    jq_cmd = lines[1] if len(lines) > 1 else ""
    if so_path and Path(so_path).is_file():
        info["active"] = True
        info["so_file"] = Path(so_path).name
        info["jq_builtin"] = jq_cmd == "jq"
    return target, info


def base_clean_env() -> dict[str, str]:
    env = os.environ.copy()
    for key in (
        "BASH_ENV",
        "CONVEYOR_GUARD_BIN",
        "CONVEYOR_SH_ACCEL_SO",
        "CONVEYOR_SH_ACCEL_LOADER",
        "CONVEYOR_SH_ACCEL_NEXT",
        "CONVEYOR_SH_ACCEL_CACHED_ONLY",
        "CONVEYOR_PLAN_REQUIRED",
        "CONVEYOR_BRIEFS",
        "CONVEYOR_DEP_APPROVED",
        "CONVEYOR_PROJECT_DIR",
        "CLAUDE_PROJECT_DIR",
        "XDG_DATA_HOME",
        "XDG_CACHE_HOME",
    ):
        env.pop(key, None)
    return env


def generate_card_settings(tmp_dir: Path) -> tuple[Path, list[str], list[str]]:
    """Build settings.json with the real cardsettings() helper from lib/prompts.sh."""
    main_dir = tmp_dir / "main"
    (main_dir / ".conveyor").mkdir(parents=True, exist_ok=True)
    (main_dir / ".conveyor" / "hooks.json").write_text('{"hooks":{}}\n', encoding="utf-8")
    settings_path = tmp_dir / "settings.json"
    script = (
        f"MAIN={sh_quote(str(main_dir))} "
        f"HERE={sh_quote(str(CONVEYOR_DIR))} "
        f"CODE={sh_quote(str(CONVEYOR_DIR))} "
        f"CARD_SETTINGS={sh_quote(str(CONVEYOR_DIR / 'card-settings.json'))} && "
        f". {sh_quote(str(CONVEYOR_DIR / 'lib' / 'prompts.sh'))} && "
        "cardttl() { :; } && bashcap() { :; } && "
        f"cardsettings {sh_quote(str(settings_path))}"
    )
    res = subprocess.run(["bash", "-c", script], text=True, capture_output=True, check=False)
    if res.returncode != 0 or not settings_path.is_file():
        sys.exit(f"bench: failed to generate card settings via cardsettings(): {res.stderr}")

    data = json.loads(settings_path.read_text(encoding="utf-8"))
    pre = data["hooks"]["PreToolUse"]
    bash_cmd = pre[0]["hooks"][0]["command"]
    edit_cmd = pre[1]["hooks"][0]["command"]
    bash_argv = shlex.split(bash_cmd)
    edit_argv = shlex.split(edit_cmd)
    return settings_path, bash_argv, edit_argv


def make_worktree(tmp_dir: Path) -> tuple[Path, Path]:
    wt = tmp_dir / "wt"
    wt.mkdir(parents=True, exist_ok=True)
    (wt / "src").mkdir(exist_ok=True)
    (wt / "src" / "app.js").write_text("export const ok = 1;\n", encoding="utf-8")
    briefs = tmp_dir / "wt.briefs"
    briefs.mkdir(parents=True, exist_ok=True)
    plan_text = (
        "# Plan\n\n"
        "## Design\nBenchmark fixture plan for edit guard evaluation.\n\n"
        "## Invariants\nAll invariants hold during benchmark execution.\n\n"
        "## Reuse\nUses existing guard scripts without modification.\n\n"
        "## Tests\nVerified by benchmark sanity checks before timing.\n"
    )
    (briefs / "plan").write_text(plan_text, encoding="utf-8")
    return wt, briefs


def build_scenarios(
    settings_path: Path,
    bash_group_argv: list[str],
    edit_group_argv: list[str],
    wt: Path,
) -> list[Scenario]:
    dispatcher = str(CONVEYOR_DIR / "guard-dispatch.sh")
    guardrun = str(CONVEYOR_DIR / "guardrun.sh")
    oc_guard = str(CONVEYOR_DIR / "opencode" / "guard.sh")
    screen_mjs = str(CONVEYOR_DIR / "opencode" / "screen.mjs")
    lintstop = str(CONVEYOR_DIR / "lintstop.sh")
    stock_git = f"{sh_quote(str(REPO_ROOT))}/conveyor/guards/git-safety.sh"
    node_bin = shutil.which("node")

    bash_allow = {
        "session_id": "bench-s1",
        "cwd": str(wt),
        "hook_event_name": "PreToolUse",
        "tool_name": "Bash",
        "tool_input": {"command": "echo hello"},
    }
    bash_git = {
        "session_id": "bench-s1",
        "cwd": str(wt),
        "hook_event_name": "PreToolUse",
        "tool_name": "Bash",
        "tool_input": {"command": "git status"},
    }
    bash_refuse = {
        "session_id": "bench-s1",
        "cwd": str(wt),
        "hook_event_name": "PreToolUse",
        "tool_name": "Bash",
        "tool_input": {"command": "git push --force origin main"},
    }
    edit_input = {
        "file_path": str(wt / "src" / "app.js"),
        "old_string": "ok = 1",
        "new_string": "ok = 2",
    }
    edit_allow = {
        "session_id": "bench-s1",
        "cwd": str(wt),
        "hook_event_name": "PreToolUse",
        "tool_name": "Edit",
        "tool_input": edit_input,
    }
    deny_read = {
        "session_id": "bench-s1",
        "cwd": str(wt),
        "hook_event_name": "PreToolUse",
        "tool_name": "Read",
        "tool_input": {"file_path": str(wt / "package-lock.json")},
    }
    stop_payload = {
        "session_id": "bench-s1",
        "cwd": str(wt),
        "hook_event_name": "Stop",
        "stop_hook_active": False,
    }

    scenarios = [
        Scenario(
            name="dispatch_fast_only",
            description="guard-dispatch.sh + stock git-safety.sh on `echo hello` (fast-path skip, 0 hook spawns)",
            argv=["bash", dispatcher, "30", stock_git],
            payload=bash_allow,
            expected_rc=0,
        ),
        Scenario(
            name="dispatch_bash_fast",
            description="guard-dispatch.sh + all 5 real Bash hooks on `echo hello` (3 skipped, 2 executed)",
            argv=bash_group_argv,
            payload=bash_allow,
            expected_rc=0,
        ),
        Scenario(
            name="dispatch_bash_git",
            description="guard-dispatch.sh + all 5 real Bash hooks on `git status` (2 skipped, 3 executed)",
            argv=bash_group_argv,
            payload=bash_git,
            expected_rc=0,
        ),
        Scenario(
            name="dispatch_bash_refuse",
            description="guard-dispatch.sh + all 5 real Bash hooks on `git push --force origin main` (exit 2)",
            argv=bash_group_argv,
            payload=bash_refuse,
            expected_rc=2,
            expect_stderr_contains="Blocked:",
        ),
        Scenario(
            name="dispatch_edit_group",
            description="guard-dispatch.sh + all 5 real Edit hooks on benign src/app.js (2 skipped, 3 executed)",
            argv=edit_group_argv,
            payload=edit_allow,
            expected_rc=0,
        ),
        Scenario(
            name="guardrun_stop",
            description="guardrun.sh + real lintstop.sh (no lint.cmd)",
            argv=["bash", guardrun, "180", sh_quote(lintstop)],
            payload=stop_payload,
            expected_rc=0,
        ),
        Scenario(
            name="guard_eval_deny",
            description="opencode/guard.sh permissions.deny on Read(package-lock.json) (exit 2, 0 hook spawns)",
            argv=["bash", oc_guard, str(settings_path)],
            payload=deny_read,
            expected_rc=2,
            expect_stderr_contains="deny",
        ),
        Scenario(
            name="guard_eval_bash",
            description="opencode/guard.sh -> guard-dispatch.sh + 5 real Bash hooks on `echo hello`",
            argv=["bash", oc_guard, str(settings_path)],
            payload=bash_allow,
            expected_rc=0,
        ),
    ]
    if node_bin:
        scenarios.extend(
            [
                Scenario(
                    name="screen_mjs_bash",
                    description="fresh node + screen.mjs -> opencode/guard.sh -> guard-dispatch.sh (`echo hello`)",
                    argv=[
                        node_bin,
                        "--input-type=module",
                        "-e",
                        SCREEN_JS,
                        screen_mjs,
                        str(settings_path),
                        str(wt),
                        "Bash",
                        json.dumps({"command": "echo hello"}),
                    ],
                    payload={},
                    expected_rc=0,
                ),
                Scenario(
                    name="screen_mjs_edit",
                    description="fresh node + screen.mjs -> opencode/guard.sh -> guard-dispatch.sh (benign Edit)",
                    argv=[
                        node_bin,
                        "--input-type=module",
                        "-e",
                        SCREEN_JS,
                        screen_mjs,
                        str(settings_path),
                        str(wt),
                        "Edit",
                        json.dumps(edit_input),
                    ],
                    payload={},
                    expected_rc=0,
                ),
            ]
        )
    return scenarios


def percentile(sorted_vals: list[float], pct: float) -> float:
    """Linear interpolation percentile matching numpy's default method."""
    if not sorted_vals:
        return 0.0
    if len(sorted_vals) == 1:
        return sorted_vals[0]
    rank = (len(sorted_vals) - 1) * (pct / 100.0)
    lo = int(rank)
    hi = min(lo + 1, len(sorted_vals) - 1)
    frac = rank - lo
    return sorted_vals[lo] + (sorted_vals[hi] - sorted_vals[lo]) * frac


def run_once_timed(argv: list[str], payload_fd: int, env: dict[str, str], cwd: Path) -> tuple[int, float, float, float]:
    os.lseek(payload_fd, 0, os.SEEK_SET)
    t0 = time.perf_counter_ns()
    proc = subprocess.Popen(
        argv,
        stdin=payload_fd,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        env=env,
        cwd=str(cwd),
    )
    _, status, rusage = os.wait4(proc.pid, 0)
    t1 = time.perf_counter_ns()
    rc = os.waitstatus_to_exitcode(status)
    wall_ms = (t1 - t0) / 1_000_000.0
    user_ms = rusage.ru_utime * 1000.0
    sys_ms = rusage.ru_stime * 1000.0
    return rc, wall_ms, user_ms, sys_ms


def sanity_check(sc: Scenario, arm: str, env: dict[str, str], cwd: Path) -> None:
    data = json.dumps(sc.payload).encode("utf-8") if sc.payload else b""
    res = subprocess.run(
        sc.argv,
        input=data,
        env=env,
        cwd=str(cwd),
        capture_output=True,
        check=False,
    )
    if res.returncode != sc.expected_rc:
        err = res.stderr.decode("utf-8", errors="replace").strip()
        out = res.stdout.decode("utf-8", errors="replace").strip()
        sys.exit(
            f"bench: sanity check failed for {sc.name} [{arm}]: "
            f"expected rc={sc.expected_rc}, got rc={res.returncode}\n"
            f"stdout={out}\nstderr={err}"
        )
    if sc.expect_stderr_contains:
        err = res.stderr.decode("utf-8", errors="replace")
        if sc.expect_stderr_contains not in err:
            sys.exit(
                f"bench: sanity check failed for {sc.name} [{arm}]: "
                f"stderr missing {sc.expect_stderr_contains!r}\nstderr={err}"
            )


def cmd_version(argv: list[str]) -> str:
    try:
        res = subprocess.run(argv, text=True, capture_output=True, check=False, timeout=5)
        line = (res.stdout or res.stderr).splitlines()
        return line[0].strip() if line else "unknown"
    except (OSError, subprocess.TimeoutExpired):
        return "unavailable"


def cpu_model() -> str:
    if sys.platform.startswith("linux"):
        try:
            for line in Path("/proc/cpuinfo").read_text(encoding="utf-8").splitlines():
                if line.startswith("model name"):
                    return line.split(":", 1)[1].strip()
        except OSError:
            pass
    if sys.platform == "darwin":
        return cmd_version(["sysctl", "-n", "machdep.cpu.brand_string"])
    return platform.processor() or "unknown"


def collect_meta(rust_bin: Path, accel_info: dict[str, Any], warmup: int, iters: int) -> dict[str, Any]:
    cargo, cargo_env = find_cargo()
    rustc_ver = "unavailable"
    if cargo:
        rustc = shutil.which("rustc") or str(Path(cargo).parent / "rustc")
        env = os.environ.copy()
        env.update(cargo_env)
        try:
            res = subprocess.run([rustc, "--version"], env=env, text=True, capture_output=True, check=False, timeout=5)
            if res.stdout.strip():
                rustc_ver = res.stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            pass
    return {
        "os": platform.system(),
        "release": platform.release(),
        "arch": platform.machine(),
        "cpu": cpu_model(),
        "cpus": os.cpu_count(),
        "bash": cmd_version(["bash", "--version"]),
        "jq": cmd_version(["jq", "--version"]),
        "node": cmd_version(["node", "--version"]) if shutil.which("node") else "unavailable",
        "rustc": rustc_ver,
        "python": platform.python_version(),
        "sh_accel": accel_info,
        "binary_bytes": rust_bin.stat().st_size,
        "warmup": warmup,
        "iters": iters,
    }


def summarize_samples(samples: list[tuple[float, float, float]]) -> dict[str, float]:
    walls = sorted(s[0] for s in samples)
    users = [s[1] for s in samples]
    syss = [s[2] for s in samples]
    totals = sorted(s[1] + s[2] for s in samples)
    mean_user = statistics.fmean(users)
    mean_sys = statistics.fmean(syss)
    return {
        "p50_ms": percentile(walls, 50),
        "p95_ms": percentile(walls, 95),
        "mean_ms": statistics.fmean(walls),
        "cpu_user_ms": mean_user,
        "cpu_sys_ms": mean_sys,
        "cpu_total_ms": mean_user + mean_sys,
        "cpu_p50_ms": percentile(totals, 50),
    }


def format_markdown(report: dict[str, Any]) -> str:
    meta = report["meta"]
    arms = report["arms"]
    accel = meta["sh_accel"]
    accel_str = (
        f"active (`{accel['so_file']}`, jq builtin: {'yes' if accel['jq_builtin'] else 'no'})"
        if accel["active"]
        else ("unavailable (non-Linux)" if not accel["supported"] else "inactive (no cached build)")
    )
    lines = [
        f"OS: {meta['os']} {meta['release']} ({meta['arch']}), CPU: {meta['cpu']} ({meta['cpus']} logical CPUs)",
        f"Tools: {meta['bash']}, {meta['jq']}, Node {meta['node']}, {meta['rustc']}, Python {meta['python']}",
        f"sh-accel: {accel_str}",
        f"Binary size: {meta['binary_bytes'] / 1024:.1f} KiB ({meta['binary_bytes']} bytes)",
        f"Runs: {meta['warmup']} warmup + {meta['iters']} timed iterations (round-robin interleaved)",
        "",
    ]
    header = "| Scenario | Arm | p50 (ms) | p95 (ms) | mean (ms) | user CPU (ms) | sys CPU (ms) | total CPU (ms) |"
    sep = "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |"
    lines.extend([header, sep])
    for row in report["results"]:
        for arm in arms:
            st = row["stats"][arm]
            lines.append(
                f"| `{row['name']}` | `{arm}` | {st['p50_ms']:.2f} | {st['p95_ms']:.2f} | "
                f"{st['mean_ms']:.2f} | {st['cpu_user_ms']:.2f} | {st['cpu_sys_ms']:.2f} | {st['cpu_total_ms']:.2f} |"
            )

    if "rust" in arms and ("sh+accel" in arms or "sh-no-accel" in arms):
        lines.extend(["", "| Scenario | vs `sh+accel` p50 | vs `sh+accel` CPU | vs `sh-no-accel` p50 | vs `sh-no-accel` CPU |", "| --- | ---: | ---: | ---: | ---: |"])
        for row in report["results"]:
            r_st = row["stats"]["rust"]
            cells = [f"`{row['name']}`"]
            for base in ("sh+accel", "sh-no-accel"):
                if base in row["stats"]:
                    b_st = row["stats"][base]
                    p50_x = b_st["p50_ms"] / r_st["p50_ms"] if r_st["p50_ms"] > 0 else 0.0
                    cpu_x = b_st["cpu_total_ms"] / r_st["cpu_total_ms"] if r_st["cpu_total_ms"] > 0 else 0.0
                    cells.append(f"{p50_x:.2f}x ({b_st['p50_ms'] - r_st['p50_ms']:+.2f} ms)")
                    cells.append(f"{cpu_x:.2f}x ({b_st['cpu_total_ms'] - r_st['cpu_total_ms']:+.2f} ms)")
                else:
                    cells.extend(["n/a", "n/a"])
            lines.append("| " + " | ".join(cells) + " |")
    return "\n".join(lines) + "\n"


def build_arm_envs(
    common_env: dict[str, str],
    accel_info: dict[str, Any],
    accel_cache: Path,
    empty_cache: Path,
    skip_no_accel: bool,
) -> dict[str, dict[str, str]]:
    arm_envs: dict[str, dict[str, str]] = {}
    if accel_info["active"]:
        e = common_env.copy()
        e["CONVEYOR_GUARD_BIN"] = "sh"
        e["XDG_CACHE_HOME"] = str(accel_cache)
        arm_envs["sh+accel"] = e
    if not skip_no_accel or not accel_info["active"]:
        e = common_env.copy()
        e["CONVEYOR_GUARD_BIN"] = "sh"
        e["XDG_CACHE_HOME"] = str(empty_cache)
        arm_envs["sh-no-accel"] = e
    e_rs = common_env.copy()
    e_rs["CONVEYOR_GUARD_BIN"] = "rust"
    e_rs["XDG_CACHE_HOME"] = str(accel_cache) if accel_info["active"] else str(empty_cache)
    arm_envs["rust"] = e_rs
    return arm_envs


def run_scenario(
    sc: Scenario,
    arms: list[str],
    arm_envs: dict[str, dict[str, str]],
    tmp_dir: Path,
    wt: Path,
    warmup: int,
    iters: int,
) -> dict[str, Any]:
    for arm in arms:
        sanity_check(sc, arm, arm_envs[arm], wt)

    payload_file = tmp_dir / f"{sc.name}.json"
    payload_file.write_bytes(json.dumps(sc.payload).encode("utf-8") if sc.payload else b"")
    samples: dict[str, list[tuple[float, float, float]]] = {arm: [] for arm in arms}
    with payload_file.open("rb") as pf:
        fd = pf.fileno()
        for _ in range(warmup):
            for arm in arms:
                rc, _, _, _ = run_once_timed(sc.argv, fd, arm_envs[arm], wt)
                if rc != sc.expected_rc:
                    sys.exit(f"bench: warmup rc mismatch on {sc.name} [{arm}]: {rc} != {sc.expected_rc}")
        for _ in range(iters):
            for arm in arms:
                rc, wall_ms, user_ms, sys_ms = run_once_timed(sc.argv, fd, arm_envs[arm], wt)
                if rc != sc.expected_rc:
                    sys.exit(f"bench: timed rc mismatch on {sc.name} [{arm}]: {rc} != {sc.expected_rc}")
                samples[arm].append((wall_ms, user_ms, sys_ms))

    return {
        "name": sc.name,
        "description": sc.description,
        "stats": {arm: summarize_samples(samples[arm]) for arm in arms},
    }


def run_breakdown(
    rust_bin: Path,
    common_env: dict[str, str],
    accel_info: dict[str, Any],
    accel_cache: Path,
    empty_cache: Path,
    bash_group_argv: list[str],
    settings_path: Path,
    wt: Path,
    tmp_dir: Path,
    warmup: int,
    iters: int,
) -> list[dict[str, Any]]:
    """Isolate wrapper startup (guardbin_exec) and sh-accel BASH_ENV cost."""
    stock_git = f"{sh_quote(str(REPO_ROOT))}/conveyor/guards/git-safety.sh"
    lintstop = sh_quote(str(CONVEYOR_DIR / "lintstop.sh"))
    bash_allow = {
        "session_id": "bench-s1",
        "cwd": str(wt),
        "hook_event_name": "PreToolUse",
        "tool_name": "Bash",
        "tool_input": {"command": "echo hello"},
    }
    deny_read = {
        "session_id": "bench-s1",
        "cwd": str(wt),
        "hook_event_name": "PreToolUse",
        "tool_name": "Read",
        "tool_input": {"file_path": str(wt / "package-lock.json")},
    }
    stop_payload = {
        "session_id": "bench-s1",
        "cwd": str(wt),
        "hook_event_name": "Stop",
        "stop_hook_active": False,
    }
    e_no = {**common_env, "CONVEYOR_GUARD_BIN": "rust", "XDG_CACHE_HOME": str(empty_cache)}
    e_ac = {**common_env, "CONVEYOR_GUARD_BIN": "rust", "XDG_CACHE_HOME": str(accel_cache)}
    e_sh_no = {**common_env, "CONVEYOR_GUARD_BIN": "sh", "XDG_CACHE_HOME": str(empty_cache)}
    load_sh = str(CONVEYOR_DIR / "tools" / "sh-accel" / "load.sh")
    rbin = str(rust_bin)
    cdir = str(CONVEYOR_DIR)
    bargs = bash_group_argv[2:]
    probes: list[tuple[str, list[str], dict[str, str], dict[str, Any], int]] = [
        ("fast_only_direct_rust", [rbin, "dispatch", "--conveyor-dir", cdir, "30", stock_git], e_no, bash_allow, 0),
        ("bash_fast_direct_rust_no_accel", [rbin, "dispatch", "--conveyor-dir", cdir, *bargs], e_no, bash_allow, 0),
        ("bash_fast_wrapper_rust_no_accel", bash_group_argv, e_no, bash_allow, 0),
        ("eval_deny_direct_rust", [rbin, "eval", str(settings_path)], e_no, deny_read, 2),
        ("guardrun_stop_direct_rust", [rbin, "run", "180", lintstop], e_no, stop_payload, 0),
        ("bash_true_no_accel", ["bash", "-c", "true"], e_sh_no, {}, 0),
    ]
    if accel_info["active"]:
        so_path = accel_cache / "conveyor" / accel_info["so_file"]
        if not so_path.is_file():
            sys.exit(f"bench: expected sh-accel build missing: {so_path}")
        # Mirror shaccel_export (load.sh:74-76) so child hooks take the no-hash branch at load.sh:33.
        e_sh_ac_env = {
            **common_env,
            "CONVEYOR_GUARD_BIN": "sh",
            "XDG_CACHE_HOME": str(accel_cache),
            "BASH_ENV": load_sh,
            "CONVEYOR_SH_ACCEL_LOADER": load_sh,
            "CONVEYOR_SH_ACCEL_SO": str(so_path),
            "CONVEYOR_SH_ACCEL_CACHED_ONLY": "1",
        }
        # Measure the no-CONVEYOR_SH_ACCEL_SO branch at load.sh:42 (p_sha256), as shaccel.rs did before exporting CONVEYOR_SH_ACCEL_SO.
        e_sh_ac_no_so_env = {
            **common_env,
            "CONVEYOR_GUARD_BIN": "sh",
            "XDG_CACHE_HOME": str(accel_cache),
            "BASH_ENV": load_sh,
            "CONVEYOR_SH_ACCEL_LOADER": load_sh,
            "CONVEYOR_SH_ACCEL_CACHED_ONLY": "1",
        }
        probes.insert(
            2,
            ("bash_fast_direct_rust_with_accel", [rbin, "dispatch", "--conveyor-dir", cdir, *bargs], e_ac, bash_allow, 0),
        )
        probes.append(("bash_true_with_accel", ["bash", "-c", "true"], e_sh_ac_env, {}, 0))
        probes.append(("bash_true_with_accel_no_so", ["bash", "-c", "true"], e_sh_ac_no_so_env, {}, 0))

    rows: list[dict[str, Any]] = []
    for name, argv, env, payload, want_rc in probes:
        sc = Scenario(name=name, description=name, argv=argv, payload=payload, expected_rc=want_rc)
        sanity_check(sc, "probe", env, wt)
        pf = tmp_dir / f"bd-{name}.json"
        pf.write_bytes(json.dumps(payload).encode("utf-8") if payload else b"")
        samples: list[tuple[float, float, float]] = []
        with pf.open("rb") as fh:
            fd = fh.fileno()
            for _ in range(warmup):
                rc, _, _, _ = run_once_timed(argv, fd, env, wt)
                if rc != want_rc:
                    sys.exit(f"bench: breakdown warmup rc mismatch on {name}: {rc} != {want_rc}")
            for _ in range(iters):
                rc, wall_ms, user_ms, sys_ms = run_once_timed(argv, fd, env, wt)
                if rc != want_rc:
                    sys.exit(f"bench: breakdown timed rc mismatch on {name}: {rc} != {want_rc}")
                samples.append((wall_ms, user_ms, sys_ms))
        rows.append({"name": name, "stats": summarize_samples(samples)})
    return rows


def format_breakdown(rows: list[dict[str, Any]]) -> str:
    lines = [
        "",
        "### Overhead breakdown (direct binary & `sh-accel` tax)",
        "",
        "| Probe | p50 (ms) | p95 (ms) | mean (ms) | user CPU (ms) | sys CPU (ms) | total CPU (ms) |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for row in rows:
        st = row["stats"]
        lines.append(
            f"| `{row['name']}` | {st['p50_ms']:.2f} | {st['p95_ms']:.2f} | "
            f"{st['mean_ms']:.2f} | {st['cpu_user_ms']:.2f} | {st['cpu_sys_ms']:.2f} | {st['cpu_total_ms']:.2f} |"
        )
    return "\n".join(lines) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser(description="Benchmark conveyor-guard vs warmed Bash + sh-accel.")
    parser.add_argument("--iters", type=int, default=50, help="Timed iterations per (scenario, arm).")
    parser.add_argument("--warmup", type=int, default=5, help="Warmup iterations per (scenario, arm).")
    parser.add_argument("--bin", dest="bin_path", default=None, help="Path to prebuilt conveyor-guard binary.")
    parser.add_argument("--build", action="store_true", help="Rebuild target/release/conveyor-guard first.")
    parser.add_argument("--cache-dir", default=None, help="XDG_CACHE_HOME directory for sh-accel.")
    parser.add_argument("--skip-no-accel", action="store_true", help="Skip sh-no-accel arm on Linux.")
    parser.add_argument("--breakdown", action="store_true", help="Also run direct-binary and sh-accel tax probes.")
    parser.add_argument("--only", action="append", default=[], help="Run only named scenario (repeatable).")
    parser.add_argument("--json", dest="json_path", default=None, help="Write full JSON results to this path.")
    args = parser.parse_args()

    if args.iters < 1 or args.warmup < 0:
        sys.exit("bench: --iters must be >= 1 and --warmup must be >= 0")

    rust_bin_src = resolve_binary(args.bin_path, args.build)
    user_cache = Path(args.cache_dir).resolve() if args.cache_dir else None

    with tempfile.TemporaryDirectory(prefix="conveyor-guard-bench-") as tmp_str:
        tmp_dir = Path(tmp_str)
        accel_cache, accel_info = warm_sh_accel(user_cache, tmp_dir / "accel-cache")
        tmp_xdg_data = tmp_dir / "xdg-data"
        empty_cache = tmp_dir / "empty-cache"
        empty_cache.mkdir(parents=True, exist_ok=True)
        temp_rust_bin = install_temp_rust_bin(rust_bin_src, tmp_xdg_data)

        settings_path, bash_group_argv, edit_group_argv = generate_card_settings(tmp_dir)
        wt, briefs = make_worktree(tmp_dir)
        scenarios = build_scenarios(settings_path, bash_group_argv, edit_group_argv, wt)
        if args.only:
            wanted = set(args.only)
            scenarios = [s for s in scenarios if s.name in wanted]
            if not scenarios:
                sys.exit(f"bench: --only matched no scenarios: {sorted(wanted)}")

        common_env = base_clean_env()
        common_env.update(
            {
                "CONVEYOR_PROJECT_DIR": str(wt),
                "CLAUDE_PROJECT_DIR": str(wt),
                "CONVEYOR_BRIEFS": str(briefs),
                "CONVEYOR_PLAN_REQUIRED": "1",
                "XDG_DATA_HOME": str(tmp_xdg_data),
            }
        )
        arm_envs = build_arm_envs(common_env, accel_info, accel_cache, empty_cache, args.skip_no_accel)
        arms = list(arm_envs.keys())
        results = [run_scenario(sc, arms, arm_envs, tmp_dir, wt, args.warmup, args.iters) for sc in scenarios]
        breakdown = (
            run_breakdown(
                temp_rust_bin,
                common_env,
                accel_info,
                accel_cache,
                empty_cache,
                bash_group_argv,
                settings_path,
                wt,
                tmp_dir,
                args.warmup,
                args.iters,
            )
            if args.breakdown
            else None
        )

    report: dict[str, Any] = {
        "meta": collect_meta(rust_bin_src, accel_info, args.warmup, args.iters),
        "arms": arms,
        "results": results,
    }
    if breakdown is not None:
        report["breakdown"] = breakdown
    if args.json_path:
        out_path = Path(args.json_path)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    sys.stdout.write(format_markdown(report))
    if breakdown is not None:
        sys.stdout.write(format_breakdown(breakdown))


if __name__ == "__main__":
    main()

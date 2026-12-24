# SPDX-License-Identifier: Apache-2.0
"""Shared Auto/YOLO permission mode validation and CLI interactive flag mapping for Board terminals and lanes."""
from typing import Any

TERM_MODES: tuple[str, ...] = ("auto", "yolo")
TERM_DEFAULT_MODE: str = "auto"
_MODE_SET: frozenset[str] = frozenset(TERM_MODES)

# Interactive permission flags per (cli, mode). None of these disable hooks or add --dangerously-bypass-hook-trust
# or --bare; Conveyor's guard hooks stay active in both modes.
# - claude (2.1.353): --permission-mode auto | bypassPermissions (keeps --settings and hooks active).
# - codex (0.179.0): --approve-for-me (auto, fast lane) or --dangerously-bypass-approvals-and-sandbox (yolo).
#   --approve-for-me runs commands in the workspace-write sandbox, which has no network unless it is turned on: the
#   fast lane has the web (the owner, 2026-12-23), so auto turns it on.
#   In the research lane (--sandbox danger-full-access is already set for research-bash, and codex rejects
#   --approve-for-me together with --sandbox), auto uses -c approvals_reviewer="auto_review" (lib/control.sh).
# - opencode (v2.6.4): --auto is the only interactive permission flag; it preserves explicit denies and guard plugins.
# - antigravity / agy (1.6.1): --mode auto | --dangerously-skip-permissions (keeps .agents/hooks.json active).
_CLI_MODE_ARGS: dict[tuple[str, str], tuple[str, ...]] = {
    ("claude", "auto"): ("--permission-mode", "auto"),
    ("claude", "yolo"): ("--permission-mode", "bypassPermissions"),
    ("codex", "auto"): ("--approve-for-me", "-c", "sandbox_workspace_write.network_access=true"),
    ("codex", "yolo"): ("--dangerously-bypass-approvals-and-sandbox",),
    ("opencode", "auto"): ("--auto",),
    ("opencode", "yolo"): ("--auto",),
    ("antigravity", "auto"): ("--mode", "auto"),
    ("antigravity", "yolo"): ("--dangerously-skip-permissions",),
}
_CODEX_RESEARCH_AUTO_ARGS: tuple[str, ...] = ("-c", 'approvals_reviewer="auto_review"')


def valid_mode(value: Any) -> bool:
    """True when value is an allowlisted terminal permission mode string ('auto' or 'yolo')."""
    return isinstance(value, str) and value in _MODE_SET


def parse_mode(body: dict[str, Any]) -> tuple[bool, str]:
    """Validate optional body['mode'] (allowlisted to 'auto' or 'yolo', default 'auto')."""
    if "mode" not in body:
        return True, TERM_DEFAULT_MODE
    raw = body["mode"]
    if valid_mode(raw):
        return True, raw
    return False, ""


def cli_mode_args(cli: str, mode: str, *, research: bool = False) -> tuple[str, ...]:
    """Return the supported interactive permission flags for (cli, mode), raising ValueError on unknown inputs."""
    if not isinstance(cli, str) or not valid_mode(mode):
        raise ValueError(f"invalid cli/mode: {cli!r}, {mode!r}")
    if research and cli == "codex" and mode == "auto":
        return _CODEX_RESEARCH_AUTO_ARGS
    args = _CLI_MODE_ARGS.get((cli, mode))
    if args is None:
        raise ValueError(f"unsupported terminal cli: {cli!r}")
    return args

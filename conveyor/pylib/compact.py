# SPDX-License-Identifier: Apache-2.0
"""Per-CLI token limits for new Conveyor sessions."""

DEFAULTS = {"claude": 400_000, "codex": 240_000, "antigravity": "cli"}
CLAUDE = "CLAUDE_CODE_AUTO_COMPACT_WINDOW"
AGY = "AGY_CLI_AUTO_COMPACT_OVERRIDE"


def limit(host, cli):
    """Return the CLI setting as text, or empty text to leave it to the CLI."""
    if cli == "opencode":
        return ""
    settings = host.get("compact", {}) if isinstance(host, dict) else None
    value = settings.get(cli, DEFAULTS[cli]) if isinstance(settings, dict) else None
    if value == "cli":
        return ""
    if type(value) is not int or not 100_000 <= value <= 1_000_000:
        raise ValueError(f'Use a whole number from 100000 to 1000000 or "cli" for compact.{cli} in host.json.')
    return str(value)


def codex_args(tokens):
    return ["-c", f"model_auto_compact_token_limit={tokens}"] if tokens else []

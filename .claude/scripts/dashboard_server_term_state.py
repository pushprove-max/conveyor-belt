# SPDX-License-Identifier: Apache-2.0
"""Activity from tmux session options and, when supplied, a visible pane."""
import re
from collections import deque

import dashboard_server_auth as _auth

TERM_QUIET_PANE_SEC = 3
_SHELL_COMMAND = re.compile(r'-?(?:sh|bash|zsh|fish|dash|ksh|tcsh|csh)')
_PERMISSION = re.compile(r'\b(?:Allow once|Allow always|Yes, allow)\b|\bDo you want to proceed\?')
_PROMPT = re.compile(r'\[Y/n\]|\[y/N\]|\(y/n\)|\b(?:Esc to cancel|Enter to confirm|Press Enter to continue|Take over / Leave it)\b')


def _term_epoch(value):
    if re.fullmatch(r'[0-9]{1,12}', value):
        seconds = int(value)
        if seconds <= 253402300799:  # Last UTC second representable by datetime.
            return seconds
    return None


def term_agent_state(kind, state, detail, at, command, activity, *, screen=None, now=None):
    """List reads pass only tmux fields. A pane read also supplies the screen and observation time."""
    shell = kind in ('shell-local', 'shell-host')
    interactive = shell and _SHELL_COMMAND.fullmatch(command)
    updated = _term_epoch(at)
    active = _term_epoch(activity)
    stale = interactive and updated is not None and active is not None and active > updated
    if state in ('idle', 'working', 'waiting') and not stale:
        result = {'agentState': state, 'agentSource': 'hook'}
        if detail in ('permission', 'question', 'auth', 'prompt'):
            result['agentDetail'] = detail
        if updated is not None:
            result['agentUpdatedAt'] = _auth.stamp(updated)
    elif shell and command:
        result = {'agentState': 'idle' if interactive else 'working', 'agentSource': 'shell'}
    elif screen is not None and kind in ('foreman', 'lane-fast', 'lane-research'):
        result = {'agentState': 'working', 'agentSource': 'pane'}
    else:
        return {}

    if (result['agentState'] == 'working' and screen is not None and active is not None
            and now - active >= TERM_QUIET_PANE_SEC):
        lines = deque((line.strip() for line in screen.splitlines() if line.strip()), maxlen=12)
        for line in reversed(lines):
            permission = _PERMISSION.search(line)
            if permission or _PROMPT.search(line):
                return {'agentState': 'waiting', 'agentSource': 'pane',
                        'agentDetail': 'permission' if permission else 'prompt'}
    return result

# SPDX-License-Identifier: Apache-2.0
"""Read terminal pane metadata and select the Chat transcript source."""
import re

TERM_CHAT_CLIS = frozenset({'claude', 'codex', 'opencode', 'antigravity'})


def _parse_pane_meta(stdout):
    lines = (stdout or '').splitlines()
    if not lines:
        return None
    parts = lines[0].split('\t', 10)
    parts += [''] * (11 - len(parts))
    return {
        'paneId': parts[0] if re.fullmatch(r'%[0-9]+', parts[0]) else None,
        'kind': parts[1], 'repo': parts[2], 'cli': parts[3],
        'agentSessionId': parts[4] or parts[8] or None,
        'transcriptPath': parts[5] or None, 'foremanDir': parts[6] or None,
        'foremanCli': parts[7] or None, 'foremanSession': parts[8] or None,
        'cwd': parts[9] or None, 'dead': parts[10] == '1',
    }


def _resolve_chat_source(meta):
    fdir, fcli, kind, cli = meta.get('foremanDir'), meta.get('foremanCli'), meta.get('kind'), meta.get('cli')
    if (fdir and fcli in TERM_CHAT_CLIS and fcli != 'claude') or (kind == 'foreman' and cli in TERM_CHAT_CLIS and cli != 'claude'):
        return 'foreman'
    eff_cli = fcli if fcli in TERM_CHAT_CLIS else cli
    if eff_cli in TERM_CHAT_CLIS and (kind in ('foreman', 'lane-fast', 'lane-research') or fdir):
        return eff_cli
    return None

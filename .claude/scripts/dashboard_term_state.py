# SPDX-License-Identifier: Apache-2.0
"""Stdlib-only tmux session/pane agent-state parser, aggregator, and CLI for conveyor-term.

Shared by dashboard_server_term_state.py, dashboard_server_term.py, and conveyor/commands/term.sh
so Board activity (GET /api/terms?state=1) and `conveyor.sh term list|wait` compute identical state
without requiring the Board's third-party virtualenv packages.
"""
import datetime
import json
import os
import re
import selectors
import signal
import subprocess
import sys
import tempfile
import time
from collections import deque

TERM_QUIET_PANE_SEC = 3
TERM_STALE_WORKING_SEC = 60
TERM_DONE_SEC = 60  # A finished turn is idle after this, about when Claude's own idle_prompt event comes.
TERM_SESSION_ID = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')
# The end of the turn just finished. If a later turn began, the end of the last finished one, with a + after it.
_DONE_AT_FMT = ('#{?@conveyor_agent_done_at,#{@conveyor_agent_done_at},'
                '#{?@conveyor_agent_last_done_at,#{@conveyor_agent_last_done_at}+,}}')
TERM_TMUX_LIST_FMT = (
    '#{session_name}\t#{session_created}\t#{session_attached}\t'
    '#{@conveyor_kind}\t#{@conveyor_repo}\t#{@conveyor_owner}\t#{@conveyor_label}\t#{@conveyor_cli}\t'
    '#{socket_path}\t#{pane_dead}\t#{pane_dead_status}\t#{@conveyor_mode}\t'
    '#{@conveyor_agent_state}\t#{@conveyor_agent_detail}\t#{@conveyor_agent_at}\t'
    '#{pane_current_command}\t#{window_activity}\t#{window_width}\t#{window_height}\t'
    + _DONE_AT_FMT + '\t#{@conveyor_agent_note}\t'
    '#{@conveyor_model}\t#{@conveyor_effort}\t#{@conveyor_browser}'
)
TERM_TMUX_CLOCK_FMT = '#{T:#{l:%s}}'  # The time on the tmux server's host, in seconds. A list expands a bare %s to itself.
TERM_TMUX_PANES_STATE_FMT = (
    '#{session_name}\t#{pane_dead}\t#{pane_id}\t#{pane_index}\t#{window_active}\t#{pane_active}\t'
    '#{@conveyor_agent_state}\t#{@conveyor_agent_detail}\t#{@conveyor_agent_at}\t'
    + _DONE_AT_FMT + '\t#{pane_current_command}\t#{window_activity}\t#{@conveyor_agent_note}\t'
    + TERM_TMUX_CLOCK_FMT
)
_TERM_TMUX_ABSENT = (
    'tmux socket absent',
    'socket directory is missing',
    'no server running',
    'error connecting to',
    'tmux not found',
    'xdg_runtime_dir is unset',
)
_AGENTS = ('foreman', 'lane-fast', 'lane-research')
_SEVERITY = {'waiting': 4, 'working': 3, 'done': 2, 'idle': 1}
_DONE_KEYS = ('agentDoneAt', 'agentDonePane', 'agentDoneSince', 'agentJustDone', 'agentLaterTurn')
_AGENT_KEYS = ('agentState', 'agentDetail', 'agentUpdatedAt', *_DONE_KEYS, 'agentMoreDone', 'agentNote', 'agentPaneIndex', 'agentSource')
_ANSI_RE = re.compile(r'\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]')
_UNSAFE_TEXT_RE = re.compile(r'[\x00-\x1f\x7f-\x9f\u061c\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]')
_LOOPBACK_BROWSER_URL_RE = re.compile(r'^http://127\.0\.0\.1:([1-9][0-9]{0,4})$')
_SHELL_COMMAND = re.compile(r'-?(?:sh|bash|zsh|fish|dash|ksh|tcsh|csh)')


def valid_browser_url(url):
    """Return url when it is a loopback http://127.0.0.1:<1..65535> endpoint, else None."""
    if not isinstance(url, str):
        return None
    cleaned = url.strip()
    m = _LOOPBACK_BROWSER_URL_RE.fullmatch(cleaned)
    if not m:
        return None
    port = int(m.group(1))
    return cleaned if 1 <= port <= 65535 else None
TERM_CLI_BINARY = {
    'claude': 'claude',
    'codex': 'codex',
    'opencode': 'opencode',
    'antigravity': 'agy',
}
TERM_PANE_PS_ARGV = ('ps', '-A', '-ww', '-o', 'pid=', '-o', 'ppid=', '-o', 'pgid=', '-o', 'tpgid=', '-o', 'stat=', '-o', 'comm=')
_PERMISSION = re.compile(r'\b(?:Allow once|Allow always|Yes, allow|Yes, proceed|Press enter to confirm or esc to cancel)\b'
                         r'|\bDo you want to proceed\?')
_PROMPT = re.compile(r'\[Y/n\]|\[y/N\]|\(y/n\)|\b(?:Esc to cancel|[Ee]nter to confirm|Press Enter to continue|Take over / Leave it)\b')
_WAIT_TARGETS = frozenset({'idle', 'waiting', 'done', 'exit'})
_WAIT_INTERVAL_SEC = 1.0
_BATCH_TIMEOUT_SEC = 2.0


def pane_cli_matches(comm, cli):
    """Whether a ps comm value matches the executable name for a managed session CLI."""
    if not isinstance(comm, str) or not comm or cli not in TERM_CLI_BINARY:
        return False
    name = os.path.basename(comm.strip())
    if cli == 'codex':
        return name == 'codex' or name.startswith('codex-')
    return name == TERM_CLI_BINARY[cli]


def pane_has_foreground_cli(pane_pid, cli, ps_output):
    """Return True if a live process matching cli descends from pane_pid in its terminal foreground process group."""
    if type(pane_pid) is not int or pane_pid <= 0 or cli not in TERM_CLI_BINARY:
        return False
    if not isinstance(ps_output, str) or not ps_output.strip():
        raise ValueError('empty ps output')
    procs = {}
    children = {}
    for line in ps_output.splitlines():
        if not line.strip():
            continue
        parts = line.split(None, 5)
        if len(parts) != 6:
            raise ValueError(f'unparseable ps line: {line!r}')
        try:
            pid = int(parts[0])
            ppid = int(parts[1])
            pgid = int(parts[2])
            tpgid = int(parts[3])
        except ValueError:
            raise ValueError(f'unparseable ps line: {line!r}') from None
        if pid <= 0 or ppid < 0 or pgid < 0:
            raise ValueError(f'unparseable ps line: {line!r}')
        stat, comm = parts[4], parts[5]
        procs[pid] = (pgid, tpgid, stat, comm)
        children.setdefault(ppid, []).append(pid)
    root = procs.get(pane_pid)
    if root is None:
        return False
    fg_pgid = root[1]
    if fg_pgid <= 0:
        return False
    stack = [pane_pid]
    visited = set()
    while stack:
        pid = stack.pop()
        if pid in visited:
            continue
        visited.add(pid)
        row = procs.get(pid)
        if row is None:
            continue
        pgid, _, stat, comm = row
        if pgid == fg_pgid and not stat.startswith('Z') and pane_cli_matches(comm, cli):
            return True
        stack.extend(children.get(pid, ()))
    return False


def term_stamp(t=None):
    return datetime.datetime.fromtimestamp(
        time.time() if t is None else t,
        datetime.timezone(datetime.timedelta(0)),
    ).strftime('%Y-%m-%dT%H:%M:%SZ')


def term_stamp_time(text):
    try:
        return datetime.datetime.strptime(text, '%Y-%m-%dT%H:%M:%SZ').replace(
            tzinfo=datetime.timezone(datetime.timedelta(0)),
        ).timestamp()
    except (ValueError, TypeError):
        return None


def _sanitize_agent_text(raw, *, max_bytes=None, max_chars=None, keep_newlines=False):
    if not isinstance(raw, str) or not raw:
        return ''
    text = _ANSI_RE.sub('', raw)
    if keep_newlines:
        text = text.replace('\r\n', '\n').replace('\r', '\n')
        text = '\n'.join(
            # Match clean_multiline in hooks/term-state.sh when hashing a question.
            re.sub(r'  +', ' ', _UNSAFE_TEXT_RE.sub('', re.sub(r'\t+', ' ', line))).strip(' ')
            for line in text.split('\n')
        )
        text = re.sub(r'\n{3,}', '\n\n', text).strip('\n')
    else:
        text = re.sub(r'[\t\r\n]+', ' ', text)
        text = _UNSAFE_TEXT_RE.sub('', text)
        text = re.sub(r'  +', ' ', text).strip()
    if not text:
        return ''
    if max_chars is not None and len(text) > max_chars:
        text = text[:max_chars].rstrip()
    if max_bytes is not None:
        encoded = text.encode('utf-8')
        if len(encoded) > max_bytes:
            text = encoded[:max_bytes].decode('utf-8', errors='ignore').rstrip()
    return text


def _tmux_escape_arg(value):
    """Escape a trailing semicolon so tmux does not treat an argv token as a command separator."""
    return value[:-1] + r'\;' if value.endswith(';') else value


def _term_epoch(value):
    if re.fullmatch(r'[0-9]{1,12}', value):
        seconds = int(value)
        if seconds <= 253402300799:  # Last UTC second representable by datetime.
            return seconds
    return None


def _term_iso_epoch(value, stamp_time_fn=None):
    if not isinstance(value, str) or not value:
        return 0
    fn = term_stamp_time if stamp_time_fn is None else stamp_time_fn
    return int(fn(value) or 0)


def _term_permission_output(item, updated, active):
    return (item.get('agentState') == 'waiting' and item.get('agentDetail') == 'permission'
            and updated is not None and active is not None and active > updated)


def term_agent_state(kind, state, detail, at, command, activity, *, screen=None, now=None, done_at='', note='',
                     stamp_fn=None, clock=''):
    """List reads pass only tmux fields. A pane read also supplies the screen and observation time.
    clock: the time on the tmux server's host at the read, which stamped at and done_at (TERM_TMUX_CLOCK_FMT)."""
    stamp = term_stamp if stamp_fn is None else stamp_fn
    shell = kind in ('shell-local', 'shell-host')
    interactive = shell and _SHELL_COMMAND.fullmatch(command)
    updated = _term_epoch(at)
    active = _term_epoch(activity)
    if interactive and updated is not None and active is not None and active > updated:
        return {'agentState': 'idle', 'agentSource': 'shell'}
    if state in ('idle', 'working', 'done', 'waiting'):
        result = {'agentState': state, 'agentSource': 'hook'}
        if detail in ('permission', 'question', 'auth', 'prompt'):
            result['agentDetail'] = detail
        if updated is not None:
            result['agentUpdatedAt'] = stamp(updated)
        done_ts = _term_epoch(done_at.removesuffix('+')) if done_at or state != 'done' else updated
        if done_ts is not None:
            # It stays when the session is idle or starts a new turn: the Board's unread mark needs it until the owner opens
            # the session.
            result['agentDoneAt'] = stamp(done_ts)
            if done_at.endswith('+'):
                result['agentLaterTurn'] = True  # Idle does not mean that the newest turn finished: it can be interrupted.
            here = time.time() if now is None else now
            there = _term_epoch(clock)
            if there is not None:
                # The same end by this host's clock, for the time that Chat shows. It can differ by a second between
                # reads, so agentDoneAt names the turn, with agentDonePane.
                result['agentDoneSince'] = stamp(int(here) - there + done_ts)
            if (here if there is None else there) - done_ts > TERM_DONE_SEC:
                if state == 'done':
                    result['agentState'] = 'idle'
            elif state != 'idle':
                result['agentJustDone'] = True  # An alert can come now. A turn first seen as idle gives none.
        clean_note = _sanitize_agent_text(note, max_bytes=80)
        if clean_note:
            result['agentNote'] = clean_note
    elif shell and command:
        result = {'agentState': 'idle' if interactive else 'working', 'agentSource': 'shell'}
    elif now is not None and kind in _AGENTS:
        result = {'agentState': 'working', 'agentSource': 'pane'}
    else:
        return {}

    if screen is None or active is None or now is None:
        return result
    return _term_pane_state(result, screen, updated, active, now)


def _pane_rank(item, raw_at='', raw_done_at='', *, stamp_time_fn=None):
    """Of two idle panes, one with a finished turn comes first: else the session loses the turn's unread mark."""
    sev = _SEVERITY.get(item.get('agentState'), 0)
    finished = item.get('agentState') in ('done', 'idle') and 'agentDoneAt' in item
    ts = _term_epoch(raw_done_at) if finished and raw_done_at else _term_epoch(raw_at)
    if ts is None:
        ts = _term_iso_epoch(item.get('agentDoneAt') or item.get('agentUpdatedAt'), stamp_time_fn=stamp_time_fn)
    return (sev, finished, ts or 0)


def aggregate_session_panes(sessions, pane_rows, *, id_prefix='', active_overrides=None,
                            state_fn=None, stamp_time_fn=None):
    """Aggregate pane-scoped @conveyor_agent_* across all live panes of each session."""
    calc_state = term_agent_state if state_fn is None else state_fn
    by_session = {}
    for row in pane_rows:
        if len(row) < 2 or row[1] == '1':
            continue
        by_session.setdefault(row[0], []).append(row)
    overrides = active_overrides or {}
    for s in sessions:
        if s.get('dead'):
            continue
        raw_sid = s['id'][len(id_prefix):] if id_prefix and s['id'].startswith(id_prefix) else s['id']
        live = by_session.get(raw_sid, [])
        if len(live) > 1:
            s['paneCount'] = len(live)
        else:
            s.pop('paneCount', None)
        if not live:
            continue
        # Preserve single-pane session state when the pane has no extended hook fields or is overridden by capture.
        if len(live) == 1:
            row = live[0]
            s.pop('agentPaneIndex', None)
            if len(row) < 13:
                continue
            if 'agentDoneAt' in s:
                s['agentDonePane'] = row[2]
            if not row[6]:
                continue
            p_state, p_detail, p_at, p_done, p_cmd, p_act, p_note = row[6:13]
            if raw_sid in overrides or (active_overrides is None and s.get('agentSource') == 'pane'):
                continue
            parsed = calc_state(s.get('kind', ''), p_state, p_detail, p_at, p_cmd, p_act,
                                done_at=p_done, note=p_note, clock=''.join(row[13:]))
            if parsed:
                for key in _AGENT_KEYS:
                    s.pop(key, None)
                s.update(parsed)
                if 'agentDoneAt' in parsed:
                    s['agentDonePane'] = row[2]
            continue
        best_rank = (-1, -1)
        best_item = None
        best_pos = 0
        turns = []
        for pos, row in enumerate(live, 1):
            if len(row) >= 13:
                _, _, _, _, win_active, pane_active, p_state, p_detail, p_at, p_done, p_cmd, p_act, p_note = row[:13]
            else:
                continue
            is_active = win_active == '1' and pane_active == '1'
            cand = calc_state(s.get('kind', ''), p_state, p_detail, p_at, p_cmd, p_act,
                              done_at=p_done, note=p_note, clock=''.join(row[13:]))
            if 'agentDoneAt' in cand:
                # tmux gives a pane's id to no later pane, so with agentDoneAt it names the turn, also when other panes close.
                turns.append({**{key: cand[key] for key in _DONE_KEYS if key in cand}, 'agentDonePane': row[2]})
            if is_active and raw_sid in overrides:
                cand = dict(overrides[raw_sid])
                if p_state == cand.get('agentState') and p_note:
                    clean_note = _sanitize_agent_text(p_note, max_bytes=80)
                    if clean_note:
                        cand['agentNote'] = clean_note
            if not cand and is_active and s.get('agentState'):
                cand = {k: s[k] for k in _AGENT_KEYS if k in s and k != 'agentPaneIndex'}
            if not cand:
                continue
            rank = _pane_rank(cand, p_at, p_done, stamp_time_fn=stamp_time_fn)
            if rank > best_rank:
                best_rank = rank
                best_item = cand
                best_pos = pos
        if best_item is not None:
            for key in _AGENT_KEYS:
                s.pop(key, None)
            s.update({key: value for key, value in best_item.items() if key not in _DONE_KEYS})
            if turns:
                # Each pane's finished turn has its own alert and unread mark, also when the pane shown works or waits.
                # The newest is the session's own, and agentMoreDone has the others.
                newest, *others = sorted(turns, key=lambda turn: (turn['agentDoneAt'], 'agentJustDone' in turn), reverse=True)
                s.update(newest)
                if others:
                    s['agentMoreDone'] = others
            if best_pos:
                s['agentPaneIndex'] = best_pos


_MENU_FOOTER = re.compile(r'\benter\s+(?:to\s+)?(?:confirm|continue)\b', re.IGNORECASE)
_MENU_MARK = re.compile(r'^([ \t]*[❯›>][ \t]+)\S', re.MULTILINE)


def startup_menu(screen):
    """Read the bottom menu. Empty rows mean the mark is visible but navigation is unsafe."""
    lines = (screen or '').rstrip().splitlines()
    if not lines or not _MENU_FOOTER.search(lines[-1]):
        return None
    footer = lines.pop().strip()
    while lines and not lines[-1].strip():
        lines.pop()
    marks = [(i, m) for i, line in enumerate(lines)
             if (m := _MENU_MARK.match(line))]
    if not marks:
        return None
    index, mark = marks[-1]
    column = len(mark[1])
    lines[index] = ' ' * column + lines[index][column:]
    first = index
    while first and len(lines[first - 1]) > column and lines[first - 1].startswith(' ' * column):
        first -= 1
    rows = lines[first:]
    # A previous input or quote above prose is not a list, even if the prose ends with a key hint.
    if len(rows) < 2 or any(not row.strip() or not (row[0].isspace() or _MENU_MARK.match(row))
                            for row in rows):
        return None
    body = '\n'.join(lines[:first]).strip()
    if (len(marks) != 1 or not body
            or any(len(row) - len(row.lstrip()) != column for row in rows)):
        return screen.strip(), [], footer, 0
    return body, [row.strip() for row in rows], footer, index - first + 1


def _term_pane_state(result, screen, updated, active, now):
    # A permission redraw can be the prompt itself. Keep the hook timestamp until it disappears.
    permission_wait = _term_permission_output(result, updated, active)
    if not permission_wait and (result['agentState'] != 'working' or now - active < TERM_QUIET_PANE_SEC):
        return result
    if result['agentSource'] == 'pane' and startup_menu(screen):
        return {'agentState': 'waiting', 'agentSource': 'pane', 'agentDetail': 'prompt'}
    lines = deque((line.strip() for line in screen.splitlines() if line.strip()), maxlen=12)
    for line in reversed(lines):
        permission = _PERMISSION.search(line)
        if permission or _PROMPT.search(line):
            if permission_wait:
                return result
            return {'agentState': 'waiting', 'agentSource': 'pane',
                    'agentDetail': 'permission' if permission else 'prompt'}
    if (result['agentSource'] == 'hook' and updated is not None
            and now - max(updated, active) > TERM_STALE_WORKING_SEC):
        return {'agentState': 'idle', 'agentSource': 'pane'}
    if permission_wait:
        return {'agentState': 'working', 'agentSource': 'pane'}
    return result


def term_reuse_panes(panes, observations):
    for key, item in panes.items():
        if key in observations:
            item.pop('agentDetail', None)
            item.pop('agentNote', None)
            item.update(observations[key])


def _term_capture_targets(panes, now):
    targets = []
    for key, item in panes.items():
        active = _term_epoch(key[-1])
        working = item.get('agentState') == 'working' or ('agentState' not in item and item['kind'] in _AGENTS)
        if ((working and active is not None and now - active >= TERM_QUIET_PANE_SEC
             or _term_permission_output(item, _term_epoch(key[-3]), active))
                and TERM_SESSION_ID.fullmatch(item['id'])):
            targets.append(key)
    return targets


def _term_read_lists(proc, marker, deadline, *, monotonic_fn=None):
    monotonic = time.monotonic if monotonic_fn is None else monotonic_fn
    data = bytearray()
    with selectors.DefaultSelector() as selector:
        selector.register(proc.stdout, selectors.EVENT_READ)
        while not data.endswith(marker):
            remaining = deadline - monotonic()
            if remaining <= 0 or not selector.select(remaining):
                raise subprocess.TimeoutExpired(proc.args, 2)
            chunk = os.read(proc.stdout.fileno(), 65536)
            if not chunk:
                return data.decode(errors='replace'), False
            data.extend(chunk)
    return data[:-len(marker)].decode(errors='replace'), True


def term_parse_session_fields(line, *, panes=None, stamp_fn=None, state_fn=None):
    """Parse one tab-delimited TERM_TMUX_LIST_FMT line without Board auth or attach-command dependencies."""
    stamp = term_stamp if stamp_fn is None else stamp_fn
    calc_state = term_agent_state if state_fn is None else state_fn
    parts = line.split('\t', 23)
    parts += [''] * (24 - len(parts))
    sid, created_s, attached_s, kind, repo, owner, label, cli, sock_path, pane_dead_s, dead_status_s, mode = parts[:12]
    if not sid:
        return None, ''
    dead = pane_dead_s == '1'
    exit_status = int(dead_status_s) if dead and dead_status_s.isdigit() else None
    item = {
        'id': sid,
        'kind': kind or 'external',
        'repo': repo or None,
        'label': label or sid,
        'owner': owner or None,
        'createdAt': stamp(int(created_s)) if created_s.isdigit() else None,
        'attached': int(attached_s) if attached_s.isascii() and attached_s.isdigit() else 0,
        'dead': dead,
        'exitStatus': exit_status,
    }
    if cli:
        item['cli'] = cli
    clean_mode = _sanitize_agent_text(mode)
    if clean_mode:
        item['mode'] = clean_mode
    clean_model = _sanitize_agent_text(parts[21])
    if clean_model:
        item['model'] = clean_model
    clean_effort = _sanitize_agent_text(parts[22])
    if clean_effort:
        item['effort'] = clean_effort
    clean_browser = valid_browser_url(_sanitize_agent_text(parts[23]))
    if clean_browser:
        item['browserUrl'] = clean_browser
    if parts[17].isascii() and parts[17].isdigit() and int(parts[17]) > 0:
        item['cols'] = int(parts[17])
    if parts[18].isascii() and parts[18].isdigit() and int(parts[18]) > 0:
        item['rows'] = int(parts[18])
    fields = (kind, *parts[12:17])
    key = (sid, created_s, *fields)
    if panes is not None and not dead:
        panes[key] = item
    item.update(calc_state(*fields, done_at=parts[19], note=parts[20]))
    return item, sock_path


def term_apply_dead_sessions(sessions, stdout, id_prefix='', *, active_overrides=None, aggregate_fn=None):
    rows = [line.split('\t', 13) for line in stdout.splitlines()]
    live = {row[0] for row in rows if len(row) >= 2 and row[1] != '1'}
    for s in sessions:
        if not s.get('dead'):
            continue
        raw_sid = s['id'][len(id_prefix):] if id_prefix and s['id'].startswith(id_prefix) else s['id']
        if raw_sid in live:
            s['dead'] = False
            s['exitStatus'] = None
        else:
            for key in _AGENT_KEYS:
                s.pop(key, None)
    agg = aggregate_session_panes if aggregate_fn is None else aggregate_fn
    agg(sessions, rows, id_prefix=id_prefix, active_overrides=active_overrides)
    return sessions


def term_kill_pg(proc, sig=signal.SIGKILL):
    try:
        os.killpg(proc.pid, sig)
    except ProcessLookupError:
        return
    except OSError:
        try:
            proc.send_signal(sig)
        except OSError:
            pass


def _term_clock_ahead(text, sent, received):
    """The least and the most seconds that a host's clock is ahead of this one, or None if text is not its time.
    tmux expands %s to that time in whole seconds, at an unknown moment between sent and received."""
    clock = _term_epoch(text)
    return None if clock is None else (clock - received, clock + 1 - sent)


def _term_clock_closer(first, second):
    """What two readings of a clock allow together. Readings that do not meet: a clock changed, so the second holds."""
    if first is None or second is None:
        return first or second
    least, most = max(first[0], second[0]), min(first[1], second[1])
    return (least, most) if least <= most else second


def term_batch_state(deadline, argv, parse, on_error, *, prefix='', capture=True,
                     list_fmt=None, panes_fmt=None,
                     marker=None, apply_dead_fn=None, previous_fn=None, read_lists_fn=None,
                     reuse_panes_fn=None, state_fn=None, stamp_fn=None,
                     kill_pg_fn=None, on_cleanup=None, on_clock=None, on_trailer=None,
                     on_bg=None, on_bg_error=None, bg_timeout=2.0, reuse_previous=False,
                     time_fn=None, monotonic_fn=None):
    """Run a batched list-sessions/list-panes query and optional quiet-pane capture via source-file -.

    Returns (sessions, observations). Calls on_error(CompletedProcess) when output ends before the end marker.
    Calls on_clock with the least and the most seconds that the clock of the tmux server's host can be ahead of this one,
    or None if unread.
    """
    apply_dead = term_apply_dead_sessions if apply_dead_fn is None else apply_dead_fn
    read_lists = _term_read_lists if read_lists_fn is None else read_lists_fn
    reuse_panes = term_reuse_panes if reuse_panes_fn is None else reuse_panes_fn
    calc_state = term_agent_state if state_fn is None else state_fn
    stamp = term_stamp if stamp_fn is None else stamp_fn
    kill_pg = term_kill_pg if kill_pg_fn is None else kill_pg_fn
    now_fn = time.time if time_fn is None else time_fn
    mono = time.monotonic if monotonic_fn is None else monotonic_fn
    lfmt = TERM_TMUX_LIST_FMT if list_fmt is None else list_fmt
    pfmt = TERM_TMUX_PANES_STATE_FMT if panes_fmt is None else panes_fmt
    # source-file waits for stdin after flushing both lists. No client attaches to a session.
    if marker is None:
        marker = os.urandom(16).hex()
    separator = marker + '\n'
    args = argv(['list-sessions', '-F', lfmt,
                 ';', 'display-message', '-p', marker, ';', 'list-panes', '-a', '-F', pfmt,
                 ';', 'display-message', '-p', '%s', ';', 'display-message', '-p', marker + 'end', ';', 'source-file', '-'])
    sent = now_fn()
    with tempfile.TemporaryFile() as err, subprocess.Popen(
            args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err, start_new_session=True) as proc:
        timed_out = False
        try:
            data, complete = read_lists(proc, (marker + 'end\n').encode(), deadline)
            if not complete:
                try:
                    if proc.stdin is not None:
                        proc.stdin.close()
                except OSError:
                    pass
                proc.wait(timeout=max(0, deadline - mono()))
                err.seek(0)
                run = subprocess.CompletedProcess(args, proc.returncode, data, err.read().decode(errors='replace'))
                return on_error(run), {}
            if on_clock is not None:
                ahead = _term_clock_ahead(data.splitlines()[-1], sent, now_fn())
            rows, dead = data.split(separator)
            dead = dead[:dead.rstrip('\n').rfind('\n') + 1]  # Drop the clock's line.
            panes = {}
            sessions = parse(rows, panes)
            previous = previous_fn(panes) if previous_fn is not None else {}
            if reuse_previous and not capture:
                reuse_panes(panes, previous)
                apply_dead(sessions, dead, prefix, active_overrides={key[0]: obs for key, obs in previous.items()})
            else:
                apply_dead(sessions, dead, prefix)
            now = now_fn()
            targets = _term_capture_targets(panes, now) if capture else []
            commands = ''.join(f'capture-pane -p -J -t ={key[0]}:\ndisplay-message -p {marker}\n' for key in targets)
            if on_clock is not None:
                # One slow trip does not show which way was slow. A second one, on the open connection, does.
                commands = f"display-message -p '%s'\ndisplay-message -p {marker}\n{commands}"
            # One batch deadline bounds every capture, even if the first pane stalls.
            tmux_in = commands.encode()
            bg_step = on_bg(sessions) if on_bg is not None else None
            expect_bg = False
            active_deadline = max(deadline, mono() + bg_timeout) if bg_step is not None else deadline
            try:
                remaining = max(0.0, active_deadline - mono())
                sent = now_fn()
                if on_bg is None:
                    out, _ = proc.communicate(tmux_in, timeout=remaining if prefix else min(1.0, remaining))
                    if on_clock is not None:
                        clock, _, out = out.partition(separator.encode())
                        ahead = _term_clock_closer(
                            ahead, _term_clock_ahead(clock.decode(errors='replace').strip(), sent, now_fn()))
                else:
                    frame1 = f'{len(tmux_in)}\n'.encode('ascii') + tmux_in
                    if bg_step is None or bg_step[0] == 'run':
                        if bg_step is None:
                            send = frame1 + b'end 0\n'
                        else:
                            payload = bg_step[1]
                            expect_bg = True
                            send = frame1 + f'run {len(payload)}\n'.encode('ascii') + payload
                        out, _ = proc.communicate(send, timeout=remaining if prefix else min(1.0, remaining))
                        if on_clock is not None:
                            clock, _, out = out.partition(separator.encode())
                            ahead = _term_clock_closer(
                                ahead, _term_clock_ahead(clock.decode(errors='replace').strip(), sent, now_fn()))
                    else:
                        chk_bytes, on_chk = bg_step[1], bg_step[2]
                        proc.stdin.write(frame1 + f'chk {len(chk_bytes)}\n'.encode('ascii') + chk_bytes)
                        proc.stdin.flush()
                        chk_out, chk_ok = read_lists(proc, (marker + 'chkend\n').encode(), active_deadline)
                        if not chk_ok:
                            if on_bg_error is not None:
                                on_bg_error('remote background check exited early')
                            return sessions, previous
                        screens_raw, sep, chk_json = chk_out.partition(marker + 'chk\n')
                        if not sep:
                            if on_bg_error is not None:
                                on_bg_error('invalid remote background check output')
                            return sessions, previous
                        if on_clock is not None:
                            clock, _, screens_raw = screens_raw.partition(separator)
                            ahead = _term_clock_closer(
                                ahead, _term_clock_ahead(clock.strip(), sent, now_fn()))
                        next_payload = on_chk(chk_json)
                        if next_payload is None:
                            proc.communicate(b'end 0\n', timeout=max(0.0, active_deadline - mono()))
                            out = screens_raw.encode()
                        else:
                            expect_bg = True
                            run_out, _ = proc.communicate(
                                f'run {len(next_payload)}\n'.encode('ascii') + next_payload,
                                timeout=max(0.0, active_deadline - mono()))
                            out = screens_raw.encode() + run_out
            except subprocess.TimeoutExpired:
                timed_out = True
                if on_bg_error is not None:
                    on_bg_error('remote background tasks timed out')
                return sessions, previous
            except OSError as exc:
                if on_bg_error is not None:
                    on_bg_error(f'could not read remote background tasks: {exc}')
                return sessions, previous
            finally:
                if on_clock is not None:
                    on_clock(ahead)
            if proc.returncode or mono() >= active_deadline:
                if expect_bg and on_bg_error is not None:
                    on_bg_error('remote background tasks did not finish')
                return sessions, previous
        except subprocess.TimeoutExpired:
            timed_out = True
            raise
        finally:
            if proc.stdin is not None:
                try:
                    proc.stdin.close()
                except OSError:
                    pass
            if proc.poll() is None:
                kill_pg(proc, signal.SIGKILL)
                try:
                    proc.wait(timeout=1)
                except (OSError, subprocess.TimeoutExpired):
                    pass
            if on_cleanup is not None:
                on_cleanup(args, timed_out, proc.returncode)

    raw_out = out.decode(errors='replace')
    if on_trailer is not None and (on_bg is None or expect_bg):
        raw_out, sep, trailer = raw_out.partition(marker + 'bg\n')
        on_trailer(trailer if sep else None)
    screens = raw_out.split(separator)
    if len(screens) != len(targets) + 1 or screens[-1]:
        return sessions, previous
    if reuse_previous and not capture:
        return sessions, previous
    observations = {}
    captured = dict(zip(targets, screens))
    for key in panes:
        state = calc_state(*key[2:], screen=captured.get(key), now=now)
        if state.get('agentSource') == 'pane':
            prior = previous.get(key, {})
            state['agentUpdatedAt'] = (prior['agentUpdatedAt'] if prior.get('agentState') == state['agentState']
                                       else stamp(now))
            observations[key] = state
    reuse_panes(panes, observations)
    active_overrides = {key[0]: obs for key, obs in observations.items()}
    apply_dead(sessions, dead, prefix, active_overrides=active_overrides)
    if not capture:
        observations.update(previous)
    return sessions, observations


def _cli_batch_sessions(svc_script, deadline):
    """Run the same batched tmux query and quiet-pane capture override as api/terms?state=1."""
    marker = os.urandom(16).hex()
    separator = marker + '\n'

    def parse(rows, panes):
        sessions = []
        for line in rows.splitlines():
            item, _ = term_parse_session_fields(line, panes=panes)
            if item is not None:
                sessions.append(item)
        return sessions

    def on_error(run):
        stderr = (run.stderr or '').strip()
        low = stderr.lower()
        if run.returncode == 1 and ('no sessions' in low or (run.stdout in ('', separator) and 'no current target' in low)):
            return []
        raise RuntimeError(stderr or f'conveyor-term tmux exited {run.returncode}')

    sessions, _ = term_batch_state(
        deadline,
        lambda args: ['bash', svc_script, 'tmux', *args],
        parse,
        on_error,
        marker=marker,
    )
    return sessions


def _format_cli_row(s):
    dead = bool(s.get('dead'))
    return {
        'id': s['id'],
        'repo': s.get('repo'),
        'kind': s.get('kind') or 'external',
        'cli': s.get('cli') or None,
        'label': s.get('label') or s['id'],
        'state': s.get('agentState') or None,
        'detail': s.get('agentDetail') or None,
        'note': s.get('agentNote') or None,
        'paneCount': s.get('paneCount', 0 if dead else 1),
        'dead': dead,
        'attachedCount': int(s.get('attached') or 0),
    }


def _print_table(rows):
    if not rows:
        return
    headers = ('ID', 'REPO', 'KIND', 'CLI', 'STATE', 'DETAIL', 'PANES', 'ATTACHED', 'DEAD', 'LABEL', 'NOTE')
    lines = [headers]
    for r in rows:
        lines.append((
            r['id'],
            r['repo'] or '-',
            r['kind'],
            r['cli'] or '-',
            r['state'] or '-',
            r['detail'] or '-',
            str(r['paneCount']),
            str(r['attachedCount']),
            'yes' if r['dead'] else 'no',
            r['label'],
            r['note'] or '-',
        ))
    widths = [max(len(line[i]) for line in lines) for i in range(len(headers) - 1)]
    for line in lines:
        cols = [line[i].ljust(widths[i]) for i in range(len(widths))]
        cols.append(line[-1])
        print('  '.join(cols).rstrip())


def _cli_list(svc_script, want_json):
    sessions = _cli_batch_sessions(svc_script, time.monotonic() + _BATCH_TIMEOUT_SEC)
    rows = [_format_cli_row(s) for s in sessions]
    if want_json:
        print(json.dumps(rows))
    else:
        _print_table(rows)
    return 0


def _cli_wait(svc_script, session_id, target, timeout_sec):
    if not TERM_SESSION_ID.fullmatch(session_id) or target not in _WAIT_TARGETS or timeout_sec < 1:
        print('conveyor term: invalid wait arguments', file=sys.stderr)
        return 2
    deadline = time.monotonic() + timeout_sec
    while True:
        poll_deadline = min(deadline, time.monotonic() + _BATCH_TIMEOUT_SEC)
        try:
            sessions = _cli_batch_sessions(svc_script, max(poll_deadline, time.monotonic() + 0.1))
        except subprocess.TimeoutExpired:
            if poll_deadline < deadline:
                raise
            # The end of the wait cut this read short, so the wait timed out. tmux did not fail.
            print(f'conveyor term: timed out waiting for session {session_id} to reach state {target} after {timeout_sec}s; '
                  'the last read of tmux did not finish', file=sys.stderr)
            return 124
        match = next((s for s in sessions if s['id'] == session_id), None)
        if match is None:
            if target == 'exit':
                return 0
            print(f'conveyor term: session {session_id} disappeared before reaching state {target}', file=sys.stderr)
            return 1
        row = _format_cli_row(match)
        if target == 'exit':
            if row['dead']:
                return 0
        else:
            if row['dead']:
                print(f'conveyor term: session {session_id} exited before reaching state {target}', file=sys.stderr)
                return 1
            # agentDoneAt on an idle session: its turn is finished, and the minute of 'done' is over. With agentLaterTurn it is
            # the end of an earlier turn.
            if row['state'] == target or (target == 'done' and row['state'] == 'idle' and match.get('agentDoneAt')
                                          and not match.get('agentLaterTurn')):
                return 0
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            print(f'conveyor term: timed out waiting for session {session_id} to reach state {target} after {timeout_sec}s',
                  file=sys.stderr)
            return 124
        time.sleep(min(_WAIT_INTERVAL_SEC, remaining))


def main(argv):
    if len(argv) < 2:
        print('usage: dashboard_term_state.py <service-script> <list [--json] | wait <id> <state> <timeout>>',
              file=sys.stderr)
        return 2
    svc_script, cmd = argv[0], argv[1]
    try:
        if cmd == 'list':
            if argv[2:] == ['--json']:
                return _cli_list(svc_script, True)
            if argv[2:] == []:
                return _cli_list(svc_script, False)
        elif cmd == 'wait' and len(argv) == 5 and argv[4].isascii() and argv[4].isdigit():
            return _cli_wait(svc_script, argv[2], argv[3], int(argv[4]))
        print('usage: dashboard_term_state.py <service-script> <list [--json] | wait <id> <state> <timeout>>',
              file=sys.stderr)
        return 2
    except RuntimeError as exc:
        print(str(exc), file=sys.stderr)
        return 1
    except subprocess.TimeoutExpired:
        print('conveyor-term tmux did not finish in time', file=sys.stderr)
        return 1
    except OSError as exc:
        print(f'conveyor term: could not run conveyor-term tmux helper: {exc}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))

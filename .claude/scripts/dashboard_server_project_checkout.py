# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the project checkout a terminal session needs on the Board's machine when the build
# host is another one. Finds the checkout that conveyor/pylib/local_checkout.py verifies, and makes it with `git clone`
# beside the Board's own checkout when a start asks for it. Claude Code gets the user's trust for a copy made here.
import concurrent.futures
import contextlib
import ctypes
import errno
import hashlib
import json
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

import dashboard_limit_usage as _limit_usage
import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_term_grants as _term_grants

COPY_TIMEOUT = 900  # seconds for one git clone
ONLY_BUILD_MACHINE = 'This project is only on the build machine, so a Foreman cannot start here.'
NO_ADDRESS = "Could not read the project's git address on the build machine: "
NO_ACCOUNT = "Could not read the terminal service's Claude account: "
NO_LOGIN_ACCOUNT = "Could not read the login shell's Claude account: "
LOGIN_ENV_CODE = 'import json, os; print(json.dumps(dict(os.environ)))'
STATE_EXCLUDE = '/conveyor/state/'
IDENTITY_READS = 8  # ssh reads at once when New terminal opens: under sshd's default MaxStartups of 10
# What git, curl and ssh say (LC_ALL=C) when no connection to the remote's host was made.
UNREACHABLE = re.compile(
    r'Could not resolve|unable to look up|[Uu]nable to connect to|connect to host \S+ port|Failed to connect to|'
    r"Couldn't connect to server|Connection timed out|Connection refused|No route to host|Network is unreachable",
)
_COPY_LOCKS = {}  # project -> its lock: two starts at once make one checkout
CLAUDE_LOCK_WAIT = 5  # seconds to wait for a Claude Code that writes its settings
TRUST_KEY = 'hasTrustDialogAccepted'
# Two files in the .git folder of a copy made here until Claude Code trusts it. They go where the copy goes and stay over
# a restart. TRUST_FILE is {"reason": why Claude Code still asks, "mark": _copy_mark() of COPY_FILE}. COPY_FILE is empty
# and is written once: in a clone it is absent, and in a restored backup it is another file, so the mark differs.
TRUST_FILE = 'conveyor-trust.json'
COPY_FILE = 'conveyor-copy'
STAT_TIMEOUT = 10  # seconds for one `stat -f`
_LIBC = ctypes.CDLL(None)
# One line of `tmux show-environment -s`: NAME="value"; export NAME; or unset NAME; A value can have more lines.
TMUX_ENV = re.compile(r'unset [^;\n]+;\n|([^=\n]+)="((?:[^"\\]|\\.)*)"; export [^;\n]+;\n', re.DOTALL)


class BuildHostSilent(_auth.Refused):
    """ssh gave no answer about the project's git address. Whether its checkout here is the right one is not known."""
    reason = 'invalid-repo'  # the audit code, as _term_refuse() sets it

    def __init__(self, why):
        super().__init__(NO_ADDRESS + why)


class CheckoutUnconfirmed(_auth.Refused):
    """The build host gave no answer and the Board has no saved address. An older Board did not save each address that it
    verified, and nothing on this machine tells its copy from the user's clone of a fork. So the user says whether the
    checkout is the project's. New terminal sends the header's value back as the start's confirmedCheckout."""
    reason = 'invalid-repo'

    def __init__(self, silent, checkout, identity):
        super().__init__(f'{silent}. The Board has no saved address for this project. The checkout in {checkout} has the '
                         f"address {'/'.join(identity)}. If that is this project's repository, select Start in this "
                         'checkout in New terminal.')
        self.headers = {'X-Confirm-Checkout': _checkout_key(checkout, identity)}


def _checkout_key(checkout, identity):
    """The folder and the repository of a checkout as one header value: what the user confirms."""
    return urllib.parse.quote(os.fsencode(f'{"/".join(identity or ())} {checkout}'))


def require_confirmed(checkout, identity, confirmed):
    """Refuse a start that the user confirmed for another checkout than this one. confirmed is None for a start with no
    confirmation, and checkout is None when this machine has none."""
    if confirmed is None or (checkout and _checkout_key(checkout, identity) == confirmed):
        return
    now = f"The project's address is now {'/'.join(identity)}. " if identity else ''
    raise _term_grants._term_refuse(
        f"The checkout that you confirmed is not the project's checkout now, so no Foreman started. {now}To start in the "
        "project's own checkout, select Start terminal in New terminal. If this machine has none, the Board makes a copy.",
        409, 'invalid-repo')


def _run_git(args, url):
    # An empty GIT_ASKPASS also turns off core.askPass and SSH_ASKPASS. run_script() leaves ssh no terminal to ask on.
    env = {**os.environ, 'GIT_TERMINAL_PROMPT': '0', 'GIT_ASKPASS': '', 'SSH_ASKPASS_REQUIRE': 'never', 'LC_ALL': 'C'}
    try:
        run = _control.run_script(['git', *args], COPY_TIMEOUT, env=env, stdin='')
    except subprocess.TimeoutExpired:
        raise _copy_refused(f'git did not finish in {COPY_TIMEOUT // 60} minutes') from None
    except OSError as e:
        raise _copy_refused(f'git could not run: {e.strerror}') from None
    if run.returncode != 0:
        from pylib import foremanclone
        reason = foremanclone.git_reason(run.stderr, url)
        if UNREACHABLE.search(run.stderr or ''):
            raise _term_grants._term_refuse(f'{ONLY_BUILD_MACHINE} Git: {reason}', 502, 'copy-failed')
        raise _copy_refused(reason)


def _copy_refused(reason):
    return _term_grants._term_refuse(f'Could not copy the project to this machine: {reason}', 502, 'copy-failed')


def _occupied(dest, repo):
    return _term_grants._term_refuse(
        f'{dest} is there and is not a checkout of {repo}. Move or rename it, then try again.', 409, 'invalid-repo')


def _exclude_state(checkout):
    _term_foreman._term_local_checkout_mod().exclude(checkout, STATE_EXCLUDE)


def copy_path(repo, board):
    """Where repo's copy goes: beside the Board's own checkout, with the project's name."""
    return os.path.join(os.path.dirname(board.rstrip('/')), repo)


def _publish(clone, dest, repo):
    """Move the finished clone to dest. mkdir() takes the name, or fails when something has it: rename() alone would
    replace an empty folder that another program made during the clone."""
    try:
        os.mkdir(dest)
    except FileExistsError:
        raise _occupied(dest, repo) from None
    except OSError as e:
        raise _copy_refused(f'{dest}: {e.strerror}') from None
    try:
        os.rename(clone, dest)
    except OSError as e:
        try:
            os.rmdir(dest)
        except OSError:
            raise _occupied(dest, repo) from None  # another program wrote in it
        raise _copy_refused(f'{dest}: {e.strerror}') from None


def _copy_project(repo, url, expected, board):
    """Clone url to <the folder that holds board>/<repo> and return the new checkout's path."""
    lc = _term_foreman._term_local_checkout_mod()
    from pylib.forge import slug
    dest = copy_path(repo, board)
    parent = os.path.dirname(dest)
    if os.path.lexists(dest):
        raise _occupied(dest, repo)
    # local_checkout() looks at every folder in parent. The clone is made one level below that, so that a clone that
    # stopped half way is never taken for the project's checkout.
    try:
        temp = tempfile.mkdtemp(prefix=f'.{repo}.copy-', dir=parent)
    except OSError as e:
        raise _copy_refused(f'{parent}: {e.strerror}') from None
    try:
        clone = os.path.join(temp, repo)
        # The build host's sign-in stays there: this machine uses its own.
        _run_git(['clone', '--quiet', '--', slug.redact_remote_url(url), clone], url)
        pack = _term_foreman._term_read_json_nofollow(os.path.join(clone, '.conveyor', 'project.json'))
        if not isinstance(pack, dict):
            raise _copy_refused('its default branch has no .conveyor/project.json that reads. '
                                'Push that file from the build machine, then try again.')
        remote = pack.get('remote') or 'origin'
        if remote != 'origin':
            _run_git(['-C', clone, 'remote', 'rename', 'origin', str(remote)], url)
        if lc.owned_main_checkout(clone) is None or lc.checkout_remote(clone) != expected:
            raise _copy_refused(f'the copy does not have the git address {"/".join(expected)}')
        try:
            _exclude_state(clone)
        except OSError as e:
            raise _copy_refused(f'.git/info/exclude: {e.strerror}') from None
        try:
            with open(os.path.join(clone, '.git', COPY_FILE), 'x', encoding='utf-8'):
                pass
            _save_trust_fault(clone, 'Claude Code will ask whether to trust this folder until the Board saves its setting.',
                              _copy_mark(clone))
        except OSError as e:
            raise _copy_refused(f'.git/{TRUST_FILE}: {e.strerror}') from None
        _publish(clone, dest, repo)
    finally:
        shutil.rmtree(temp, ignore_errors=True)
    return os.path.realpath(dest)


def _tmux_matches(pattern, name):
    """Whether tmux takes the variable name for a pattern of update-environment. tmux calls fnmatch() of the C library,
    which knows classes such as [[:upper:]] and a backslash. Python's fnmatch does not."""
    return _LIBC.fnmatch(os.fsencode(pattern), os.fsencode(name), 0) == 0


def _terminal_env():
    """The environment that a terminal which the Board starts in the conveyor-term service gets: the service's unit can
    name another Claude account or login shell than the Board's own environment does. For the variables that the option
    update-environment names, and for PATH, tmux takes the Board's value in place of the service's. None when terminals
    are off and the service does not run. Refused or ValueError gives the reason when it cannot be read."""
    import dashboard_server_term as _term
    import dashboard_server_term_policy as _term_policy
    # Without -u tmux writes "_" for each character that is not ASCII when the Board has no UTF-8 locale.
    read = ('-u', 'show-environment', '-g', '-s', ';', 'display-message', '-p', '#{version}', ';',
            'show-options', '-gv', 'default-shell', ';', 'show-options', '-gv', 'update-environment')
    run = _term.term_tmux_run(*read)
    if run.returncode != 0 and _term._term_tmux_matches(run.stderr, _term._TERM_TMUX_ABSENT):
        if _term_policy.term_policy_state()['mode'] == 'off':
            return None
        _term.term_ensure_service()  # as the first terminal does
        run = _term.term_tmux_run(*read)
    if run.returncode != 0:
        raise ValueError(_last_error(run))
    env, at = {}, 0
    while found := TMUX_ENV.match(run.stdout, at):
        if found[1]:
            env[found[1]] = re.sub(r'\\(.)', r'\1', found[2], flags=re.DOTALL)
        at = found.end()
    # The server's version, its shell, then one line for each pattern of update-environment.
    version, shell, *patterns = [*run.stdout[at:].removesuffix('\n').split('\n'), '']
    if not version or not os.path.isabs(shell):
        raise ValueError('tmux gave an environment that the Board does not understand')
    for pattern in filter(None, patterns):
        names = sorted(k for k in os.environ if _tmux_matches(pattern, k))
        if re.match(r'3\.[0-3](?!\d)', version):
            names = names[:1]  # before 3.4, tmux takes only the first variable that a pattern matches
        env.pop(pattern, None)  # tmux removes a variable that the Board does not have
        env.update({k: os.environ[k] for k in names})
    if 'PATH' in os.environ:
        env['PATH'] = os.environ['PATH']
    env['SHELL'] = shell  # tmux sets SHELL to this option in each terminal, whatever the service's own SHELL is
    return env


def _login_env(service, checkout):
    """The environment of the login shell that a session's CLI runs in: a profile can name another Claude account or
    another PATH than the terminal service does. The shell starts in checkout, as the session's does: a profile can
    choose by the folder. service is _terminal_env(). Refused or ValueError gives the reason when it cannot be read."""
    import dashboard_server_term_command_menu as _menu
    run, line = _menu._login_run(shlex.join([sys.executable, '-IS', '-c', LOGIN_ENV_CODE]), service, checkout)
    if run.returncode == 0:
        with contextlib.suppress(ValueError):
            return json.loads(line)
    raise ValueError(_last_error(run))


def _last_error(run):
    return (run.stderr.strip().splitlines() or [f'exit {run.returncode}'])[-1]


def terminal_claude_env(checkout):
    """The environment in which New terminal starts Claude Code in checkout: that of the login shell in a terminal of the
    service. ValueError gives the reason when it cannot be read."""
    try:
        service = _terminal_env()
    except (_auth.Refused, ValueError) as e:
        raise ValueError(f'{NO_ACCOUNT}{e}') from None
    try:
        return _login_env(service, checkout)
    except (_auth.Refused, ValueError) as e:
        raise ValueError(f'{NO_LOGIN_ACCOUNT}{e}') from None


def _claude_settings_files(raw, inherited):
    """The .claude.json of each Claude account on this machine that a session can run on: the default login, the host
    file's accounts (raw), and each CLAUDE_CONFIG_DIR that a session gets (inherited). An account with no folder and no
    settings file here is one of another machine. The default login's file is not in its folder."""
    from pylib.control import routes
    home = os.path.expanduser('~')
    default = os.path.join(home, '.claude')
    listed = raw.get('accounts') or []
    entries = listed.values() if isinstance(listed, dict) else listed if isinstance(listed, list) else ()
    named = [routes.folder(_control.host_path(), a['name'], home)
             for a in entries if isinstance(a, dict) and isinstance(a.get('name'), str)]
    folders = {os.path.abspath(d) for d in (default, *named) if d}
    # The engine unsets CLAUDE_CONFIG_DIR for ~/.claude, and Claude Code then uses ~/.claude.json. With the variable set
    # it uses the file in that folder, also for ~/.claude.
    files = {(d, _limit_usage.metadata(d)) for d in folders}
    for env in filter(None, inherited):
        env = os.path.abspath(os.path.expanduser(env))
        files.add((env, os.path.join(env, '.claude.json')))
    return sorted({path for folder, path in files if os.path.isdir(folder) or os.path.lexists(path)})


@contextlib.contextmanager
def _claude_lock(path):
    """Claude Code's own lock on its settings file: the folder <path>.lock. It reads the file again under this lock
    before each write, so a change made under it is not lost, and does not undo one of Claude Code's."""
    lock = path + '.lock'
    deadline = time.monotonic() + CLAUDE_LOCK_WAIT
    while True:
        try:
            os.mkdir(lock)
            break
        except FileExistsError:
            if time.monotonic() >= deadline:
                raise ValueError(f'another program holds {lock}') from None
            time.sleep(0.05)
    try:
        yield
    finally:
        os.rmdir(lock)


def _claude_entry(path, checkout):
    """(the file that path leads to, its content, its mode, checkout's entry in that content, the content's SHA-256 or
    None when there is no file) of a Claude Code settings file. Call it under _claude_lock(path)."""
    real = os.path.realpath(path)  # Claude Code also writes through a link
    try:
        with open(real, 'rb') as f:
            raw, mode = f.read(), stat.S_IMODE(os.fstat(f.fileno()).st_mode)
        doc, digest = json.loads(raw.decode('utf-8')), hashlib.sha256(raw).hexdigest()
    except FileNotFoundError:
        doc, mode, digest = {}, 0o600, None
    projects = doc.setdefault('projects', {}) if isinstance(doc, dict) else None
    entry = projects.setdefault(checkout, {}) if isinstance(projects, dict) else None
    if not isinstance(entry, dict):
        raise TypeError('its content does not have the form that Claude Code writes')
    return real, doc, mode, entry, digest


def _trust_in(path, checkout, mark):
    """Set the user's trust for checkout in one Claude Code settings file. An entry that has an answer keeps it. mark is
    the copy's _copy_mark(). A folder that replaced the copy, also during the wait for the lock or the write of the new
    settings, is a ValueError. Nothing can hold the folder in place while the new settings take the file's place, so the
    copy is checked again after that, and the trust is taken back, under the same lock, if the folder is not the copy.
    The _open_trust() file is there from before the write until one of the two is done."""
    import dashboard_server_projects_pending as _pending

    def same_copy():
        if _copy_mark(checkout) != mark:
            raise ValueError(f'another folder replaced the copy at {checkout}')

    with _claude_lock(path):
        real, doc, mode, entry, _ = _claude_entry(path, checkout)
        if TRUST_KEY not in entry:
            entry[TRUST_KEY] = True
            written = hashlib.sha256(_pending._json_text(doc).encode('utf-8')).hexdigest()
            _pending._write_json_atomic(_open_trust(checkout), {'settings': path, 'written': written}, 0o600,
                                        '.dashboard-open-trust.tmp-')
            try:
                _pending._write_json_atomic(real, doc, mode, '.claude.json.tmp-', check=same_copy)
            except (OSError, ValueError):
                _close_trust(checkout)  # the settings are as they were
                raise
            try:
                same_copy()
            except (OSError, ValueError):
                _remove_trust(path, checkout, written)
                raise
            _close_trust(checkout)


def _open_trust(checkout):
    """The file that names the Claude Code settings file where the Board sets the trust of checkout and did not yet
    confirm that the folder is its copy. It is not in the checkout, as a folder that replaces the copy does not have it.
    It is {"settings": that file, "written": the SHA-256 of the content that the Board gives it}."""
    name = hashlib.sha256(os.fsencode(checkout)).hexdigest()
    return os.path.join(os.path.dirname(_base.AUTH), f'dashboard-open-trust-{name}.json')


def _close_trust(checkout):
    path = _open_trust(checkout)
    try:
        os.remove(path)
    except OSError as e:
        raise _term_grants._term_refuse(
            f'Could not remove {path}, which says that the trust of {checkout} is not confirmed: {e.strerror}. '
            'Correct the cause, then try again.', 502, 'copy-failed') from None


def _trust_stays(checkout, path, why):
    return _term_grants._term_refuse(
        f'The Board cannot confirm that {checkout} is still its copy, but Claude Code now trusts that '
        f'folder. Could not take the trust back: {getattr(why, "strerror", None) or why}. Remove {TRUST_KEY} '
        f'of that folder from {os.path.realpath(path)}, then try again.', 502, 'copy-failed')


def _trust_unclear(checkout, path, text):
    return _term_grants._term_refuse(
        f'The Board set the trust of {checkout} in {os.path.realpath(path)} and could not confirm that the folder is its '
        f'copy. {text}, then try again.', 502, 'copy-failed')


def _settings_missing(checkout, path):
    return _trust_unclear(checkout, path, 'That file is not there now, and can come back with the trust. Put it back or, '
                                          f'if it is gone for good, remove {_open_trust(checkout)}')


def _remove_trust(path, checkout, written):
    """Take back the trust that the Board set for checkout in path. written is the SHA-256 of the content that it gave the
    file. Call it under _claude_lock(path). The trust in any other content can be a person's own answer, so it stays, and
    the person says whose it is. A file with no trust closes the matter; a missing one does not, as it can come back."""
    import dashboard_server_projects_pending as _pending
    try:
        real, doc, mode, entry, digest = _claude_entry(path, checkout)
        if digest is None:
            raise _settings_missing(checkout, path)
        if entry.get(TRUST_KEY) is True:
            if digest != written:
                raise _trust_unclear(
                    checkout, path, f'That file changed since then, so the trust can be your own answer. If it is, remove '
                                    f'{_open_trust(checkout)}. If not, remove {TRUST_KEY} of that folder from {real}')
            del entry[TRUST_KEY]
            _pending._write_json_atomic(real, doc, mode, '.claude.json.tmp-')
    except (OSError, TypeError, ValueError) as e:
        raise _trust_stays(checkout, path, e) from None
    _close_trust(checkout)


def take_trust_back(checkout):
    """Before Claude Code starts in checkout: take back a trust that the Board set there and could not confirm, as after a
    failed write or a stop of the Board. Refused when it cannot: Claude Code must not start with that trust."""
    record = _open_trust(checkout)
    try:
        with open(record, encoding='utf-8') as f:
            doc = json.load(f)
        path, written = os.fspath(doc['settings']), doc['written']
    except FileNotFoundError:
        return
    except (OSError, ValueError, TypeError, KeyError) as e:
        raise _term_grants._term_refuse(
            f'Could not read in {record} which Claude Code settings file trusts {checkout}: '
            f'{getattr(e, "strerror", None) or e}. Remove {TRUST_KEY} of that folder from the .claude.json of each Claude '
            f'account, remove {record}, then try again.', 502, 'copy-failed') from None
    if not os.path.isdir(os.path.dirname(path)):
        raise _settings_missing(checkout, path)  # the lock is in that folder
    try:
        with _claude_lock(path):
            if os.path.lexists(record):  # else the start that held the lock confirmed the copy
                _remove_trust(path, checkout, written)
    except (OSError, ValueError) as e:
        raise _trust_stays(checkout, path, e) from None


def _filesystem_id(path):
    """The ID of the file system that holds path. It has two words of 32 bits. Where statvfs() gives only the first, as
    in 32-bit glibc, `stat` reads both: Btrfs puts the low half of the subvolume's ID in the second. An OSError gives the
    reason when `stat` cannot read it, never FileNotFoundError, which _trust_record() takes for a checkout with no
    record."""
    fsid = os.statvfs(path).f_fsid
    if sys.platform != 'linux' or fsid >= 1 << 32:
        return fsid
    try:
        run = _control.run_script(['stat', '-f', '-c', '%i', '--', path], STAT_TIMEOUT)
    except subprocess.TimeoutExpired:
        raise OSError(errno.ETIMEDOUT, f'stat did not finish in {STAT_TIMEOUT} seconds') from None
    except OSError as e:
        raise OSError(errno.EIO, f'stat could not run: {e.strerror}') from None
    value = run.stdout.strip()
    if run.returncode != 0 or not value:
        raise OSError(errno.EIO, _last_error(run))
    return value


def _copy_mark(checkout):
    """What tells the COPY_FILE that the Board wrote from a copy of it. A move of the checkout keeps the three numbers.
    The system sets the change time, so a restore cannot bring the old one back, also where it gets the same inode. A
    Btrfs snapshot keeps both, but it is another subvolume, and Btrfs puts the subvolume's ID in the filesystem ID. The
    device number is not used: Btrfs can give another one at each mount. A volume that is itself rolled back, as with
    `zfs rollback`, brings all three back."""
    path = os.path.join(checkout, '.git', COPY_FILE)
    st = os.stat(path)
    return [st.st_ino, st.st_ctime_ns, _filesystem_id(path)]


def _save_trust_fault(checkout, reason, mark):
    """mark is the _copy_mark() of the copy, read before any wait: a folder that replaced the copy since then does not
    match it, and so is not tried again."""
    import dashboard_server_projects_pending as _pending
    _pending._write_json_atomic(os.path.join(checkout, '.git', TRUST_FILE),
                                {'reason': reason, 'mark': mark}, 0o600, '.conveyor-trust.tmp-')


def _trust_record(checkout):
    """(why Claude Code asks to trust the copy made at checkout or None, the copy's _copy_mark() if the Board can try
    again to save its trust, else None). (None, None) for a checkout that the Board did not make. One whose files do not
    read is not tried again: the Board does not know that it made it. An older Board saved a mark with no filesystem ID,
    or with only the ID's first word. Such a mark is the same in a restored snapshot, and nothing else on the disk tells
    the two apart: a snapshot can hold the Board's checkout too. So it gives a reason and never a retry."""
    path = os.path.join(checkout, '.git', TRUST_FILE)
    try:
        with open(path, encoding='utf-8') as f:
            doc = json.load(f)
        reason, mark, now = doc['reason'], doc['mark'], _copy_mark(checkout)
        if mark == now:
            return reason, now
        copy_file = os.path.join(checkout, '.git', COPY_FILE)
        if mark in (now[:2], [*now[:2], os.statvfs(copy_file).f_fsid]):
            return (f'{reason} The Board does not try again: an older Board made the record of this copy, and that record '
                    'is the same in a restored snapshot. Answer the question in Claude Code. Then, to stop this message, '
                    f'delete {path}'), None
        return None, None
    except (FileNotFoundError, NotADirectoryError):
        return None, None
    except (OSError, ValueError, TypeError, KeyError) as e:
        why = getattr(e, 'strerror', None) or e
        return f'Could not read whether Claude Code trusts this folder in {path}: {why}', None


def trust_fault(checkout):
    """Why Claude Code asks to trust the copy made at checkout. None when it trusts the copy, and for a checkout that the
    Board did not make."""
    return _trust_record(checkout)[0]


def _trust_copy(checkout, raw, mark):
    """Claude Code does not ask to trust the copy made at checkout, whose _copy_mark() is mark. A failure does not stop
    the copy: TRUST_FILE keeps the reason for the wizard's step and for New terminal, and Claude Code asks."""
    faults = []
    service = login = None
    try:
        service = _terminal_env()
    except (_auth.Refused, ValueError) as e:
        faults.append(f'{NO_ACCOUNT}{e}')
    try:
        login = _login_env(service, checkout)
    except (_auth.Refused, ValueError) as e:
        faults.append(f'{NO_LOGIN_ACCOUNT}{e}')
    inherited = [env.get('CLAUDE_CONFIG_DIR') for env in (os.environ, service or {}, login or {})]
    for path in _claude_settings_files(raw, inherited):
        try:
            _trust_in(path, checkout, mark)
        except (OSError, TypeError, ValueError) as e:
            faults.append(f'Could not write its setting in {path}: {getattr(e, "strerror", None) or e}')
    try:
        if faults:
            reason = 'Claude Code will ask whether to trust this folder. ' + '; '.join(faults)
            print(f'dashboard: {checkout}: {reason}', file=sys.stderr, flush=True)
        if _trust_record(checkout)[1] != mark:
            return  # another folder replaced the copy: its files stay as they are
        if faults:
            _save_trust_fault(checkout, reason, mark)
        else:
            for name in (TRUST_FILE, COPY_FILE):
                os.remove(os.path.join(checkout, '.git', name))
    except OSError as e:
        raise _term_grants._term_refuse(
            f'Could not change .git/{TRUST_FILE} in {checkout}: {e.strerror}', 502, 'copy-failed') from None


def trust_fields(cli, checkout):
    """The field of a new terminal session that says why Claude Code asks to trust the copy it starts in, else {}."""
    fault = trust_fault(checkout) if cli == 'claude' else None
    return {'trustFault': fault} if fault else {}


def _save_identity(repo, meta, identity):
    """Save the repository that repo's checkout on the build host names, for the lookups that do not use ssh."""
    from pylib.foreman import common_local
    common_local._remember_identity(meta['target'], repo, meta['recordsMap'][repo], identity)


def save_project_identities(meta):
    """With a remote build host, ask it for the repository of each project. The lookups without ssh know a project with
    none saved by name alone, and count a fork's checkout as the project's. A saved one is read again too: the project's
    remote can change, and a start reads the current one."""
    if not _term_foreman._term_is_remote(meta):
        return

    def save(repo):
        try:
            identity, _, _ = _term_foreman._term_expected_remote(meta['recordsMap'][repo], meta['target'])
        except BuildHostSilent:
            return  # the start asks again, and gives the reason
        if identity is not None:  # else the same
            _save_identity(repo, meta, identity)

    with concurrent.futures.ThreadPoolExecutor(max_workers=IDENTITY_READS) as pool:
        list(pool.map(save, meta['recordsMap']))


def remote_project_checkout(repo, meta, *, copy=False, wizard=False, cli='claude', silent=None,
                            confirmed=None):
    """Return (checkout, remote identity) for repo when the build host is another machine.

    silent is the BuildHostSilent of a call before this one. The checkout is then the one that has the identity saved for
    repo, with no ssh and no new copy. With none saved it is the one found by the project's name, which the user must
    confirm (CheckoutUnconfirmed). With no such checkout the same fault is raised. The caller tells the user.

    confirmed is the _checkout_key() that the user confirmed. Such a start uses that checkout or none, and makes no copy,
    also when the build host answers again or its address was saved since the question.

    cli is the CLI that a copy is for. A fault with the trust that Claude Code has stops only a start of Claude Code.

    copy makes the checkout when this machine has none. Without it that is a refusal. A copy, and each check of the Add
    a project wizard, gives the reason that the address is not known. That reason can say that a Foreman cannot start
    here, which is wrong for a message to a Foreman, so the other callers get a text without it."""
    refuse = _term_grants._term_refuse
    lc = _term_foreman._term_local_checkout_mod()
    main = meta['recordsMap'][repo]
    board = _control.board_main()
    saved = lc.cached_identity(meta['target'], repo, main)

    def find(identity):
        return lc.local_checkout(repo, _term_foreman._term_host_records(meta), meta['raw'],
                                 fallback_main=board, expected=identity)

    if silent:
        named = None if saved else find(None)
        expected, url, why = saved or (named and lc.checkout_remote(named)), '', ''
        if not expected:
            raise silent
    else:
        expected, url, why = _term_foreman._term_expected_remote(main, meta['target'])
    if expected is None:
        text = why if copy or wizard else f'could not verify git remote identity for {repo}'
        raise refuse(text, 409, 'invalid-repo')
    if not copy:
        real = find(expected)
        if real is None:
            raise refuse(
                f'no verified local checkout for {repo} matches remote {expected[0]}/{expected[1]}/{expected[2]}',
                409, 'invalid-repo',
            )
        return real, expected
    # A copy is in its place before Claude Code trusts it, so each start waits here until both are done.
    with _COPY_LOCKS.setdefault(repo, threading.Lock()):
        real = find(expected)
        if silent and real is None:
            raise silent
        if silent and not saved and _checkout_key(real, expected) != confirmed:
            raise CheckoutUnconfirmed(silent, real, expected)
        require_confirmed(real, expected, confirmed)
        if real is None:
            real = _copy_project(repo, url, expected, board)
        try:
            take_trust_back(real)  # also for a folder that replaced the copy, which has no mark below
            # A new copy, or one whose trust was not saved. A failed write is tried again, so a start shows a current
            # reason.
            if mark := _trust_record(real)[1]:
                _trust_copy(real, meta['raw'], mark)
        except _auth.Refused as e:
            if cli == 'claude':
                raise
            print(f'dashboard: {real}: {e}', file=sys.stderr, flush=True)  # the next start of Claude Code gives it
    # GET /api/terms and the Foreman's own launcher look without ssh, by the repository's name. Where that misses this
    # checkout (the project has another name, or a fork is beside it), the saved identity finds it. So does a start while
    # the build host gives no answer. Only an address from the build host is saved, never one that the user confirmed.
    if not silent and saved != expected:
        _save_identity(repo, meta, expected)
    return real, expected


def term_remote_fields():
    """GET /api/terms fields only a remote build host has: the projects a start copies first, and why a CLI's models
    could not be read. {} with the Board on the build host."""
    import dashboard_server_term_lane as _term_lane
    meta, checkouts = _term_lane._term_local_repo_checkouts()
    if meta is None or not _term_foreman._term_is_remote(meta):
        return {}
    here = {repo for repo, _ in checkouts}
    return {
        'remoteBuildHost': True,
        'copyRepos': sorted(set(meta['recordsMap']) - here),
        'modelFaults': _term_foreman.term_catalog_faults(meta),
    }

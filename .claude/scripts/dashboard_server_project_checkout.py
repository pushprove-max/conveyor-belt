# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the project checkout a terminal session needs on the Board's machine when the build
# host is another one. Finds the checkout that conveyor/pylib/local_checkout.py verifies, and makes it with `git clone`
# beside the Board's own checkout when a start asks for it.
import concurrent.futures
import os
import re
import shutil
import subprocess
import tempfile
import threading

import dashboard_server_auth as _auth
import dashboard_server_control as _control
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_term_grants as _term_grants

COPY_TIMEOUT = 900  # seconds for one git clone
ONLY_BUILD_MACHINE = 'This project is only on the build machine, so a Foreman cannot start here.'
NO_ADDRESS = "Could not read the project's git address on the build machine: "
STATE_EXCLUDE = '/conveyor/state/'
IDENTITY_READS = 8  # ssh reads at once when New terminal opens: under sshd's default MaxStartups of 10
# What git, curl and ssh say (LC_ALL=C) when no connection to the remote's host was made.
UNREACHABLE = re.compile(
    r'Could not resolve|unable to look up|[Uu]nable to connect to|connect to host \S+ port|Failed to connect to|'
    r"Couldn't connect to server|Connection timed out|Connection refused|No route to host|Network is unreachable",
)
_COPY_LOCKS = {}  # project -> its lock: two starts at once make one checkout


class BuildHostSilent(_auth.Refused):
    """ssh gave no answer about the project's git address. Whether its checkout here is the right one is not known."""
    reason = 'invalid-repo'  # the audit code, as _term_refuse() sets it

    def __init__(self, why):
        super().__init__(NO_ADDRESS + why)


def _git_reason(stderr, url):
    """git's own reason from its error output, in one line with credentials redacted."""
    from pylib import project
    lines = [ln.strip() for ln in (stderr or '').splitlines() if ln.strip()]
    at = next((i for i, ln in enumerate(lines) if ln.startswith('fatal:')), len(lines) - 1)
    if at < 0:
        return 'git gave no reason'
    # On a failed connection git's line says only that it could not read. The line above it is ssh's reason.
    if at > 0 and 'Could not read from remote repository' in lines[at]:
        at -= 1
    return project._redact_text(lines[at].removeprefix('fatal: '), url)[:300]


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
        reason = _git_reason(run.stderr, url)
        if UNREACHABLE.search(run.stderr or ''):
            raise _term_grants._term_refuse(f'{ONLY_BUILD_MACHINE} Git: {reason}', 502, 'copy-failed')
        raise _copy_refused(reason)


def _copy_refused(reason):
    return _term_grants._term_refuse(f'Could not copy the project to this machine: {reason}', 502, 'copy-failed')


def _occupied(dest, repo):
    return _term_grants._term_refuse(
        f'{dest} is there and is not a checkout of {repo}. Move or rename it, then try again.', 409, 'invalid-repo')


def _exclude_state(checkout):
    path = os.path.join(checkout, '.git', 'info', 'exclude')
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'a+', encoding='utf-8') as f:
        f.seek(0)
        text = f.read()
        f.write(('\n' if text and not text.endswith('\n') else '') + STATE_EXCLUDE + '\n')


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
        _publish(clone, dest, repo)
    finally:
        shutil.rmtree(temp, ignore_errors=True)
    return os.path.realpath(dest)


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


def remote_project_checkout(repo, meta, *, copy=False, wizard=False):
    """Return (checkout, remote identity) for repo when the build host is another machine.

    copy makes the checkout when this machine has none. Without it that is a refusal. A copy, and each check of the Add
    a project wizard, gives the reason that the address is not known. That reason can say that a Foreman cannot start
    here, which is wrong for a message to a Foreman, so the other callers get a text without it."""
    refuse = _term_grants._term_refuse
    lc = _term_foreman._term_local_checkout_mod()
    main = meta['recordsMap'][repo]
    board = _control.board_main()
    expected, url, why = _term_foreman._term_expected_remote(main, meta['target'])
    if expected is None:
        text = why if copy or wizard else f'could not verify git remote identity for {repo}'
        raise refuse(text, 409, 'invalid-repo')

    def find(identity=expected):
        return lc.local_checkout(repo, _term_foreman._term_host_records(meta), meta['raw'],
                                 fallback_main=board, expected=identity)

    real = find()
    if not copy:
        if real is None:
            raise refuse(
                f'no verified local checkout for {repo} matches remote {expected[0]}/{expected[1]}/{expected[2]}',
                409, 'invalid-repo',
            )
        return real, expected
    if real is None:
        with _COPY_LOCKS.setdefault(repo, threading.Lock()):
            real = find()
            if real is None:
                real = _copy_project(repo, url, expected, board)
    # GET /api/terms and the Foreman's own launcher look without ssh, by the repository's name. Where that misses this
    # checkout (the project has another name, or a fork is beside it), the saved identity finds it.
    if find(None) != real:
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

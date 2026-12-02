#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# GET and POST /release-notes: the Release panel reads and saves a version's release notes, the one file `release`
# reads (relnotesfile(), release/<version>.md in the state folder), through the real host command (notes_script()) on
# this machine, for a project checkout with docs/releases/1.2.0.md committed on main. Bugs each case catches: a read
# that does not fall back to main's notes, or that gives text when there are none; a save that keeps \r line ends,
# leaves its temp file beside the notes, or is refused for the style check's findings; a write taken from another
# site's page, with empty text, a version of another shape, another key or a record the host file does not name, or
# one of these that still changed the notes; a check that did not run, reported as run.
# The server runs in this process, over plain HTTP, from this device (no login: dashboard-server-local.test.sh).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/out" "$T/auth" "$T/config/conveyor" "$T/proj/docs/releases" && echo page > "$T/out/index.html" || exit 1
# The project's checkout: main holds the notes of 1.2.0 only.
printf '## 1.2.0\n\nThe Board shows the notes.\n' > "$T/proj/docs/releases/1.2.0.md"
git -C "$T/proj" init -q -b main && git -C "$T/proj" add -A \
  && git -C "$T/proj" -c user.name=t -c user.email=t@example.com commit -qm notes || exit 1
# An edit not committed: a read of the working copy, not main, gives this text and fails get_falls_back_to_main.
printf 'Not on main.\n' > "$T/proj/docs/releases/1.2.0.md" || exit 1
jq -n --arg m "$T/proj" '{records: [{repo: "proj", main: $m}]}' > "$T/config/conveyor/host.json" || exit 1
CONVEYOR_DASHBOARD_AUTH=$T/auth/dashboard-auth.json CONVEYOR_RULING_LOG=$T/rulings.jsonl XDG_CONFIG_HOME=$T/config \
  HOME=$T CONVEYOR_MAIN=$T/proj "$PY" -I - "$HERE/.." "$T" <<'EOF'
import functools, http.client, json, os, sys, threading
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds

T = sys.argv[2]
REL = os.path.join(T, 'proj', 'conveyor', 'state', 'release')  # the state folder by default: conveyor/state of the checkout
srv = ds.Server(('127.0.0.1', 0), functools.partial(ds.Handler, directory=os.path.join(T, 'out')))
PORT = srv.server_address[1]
threading.Thread(target=srv.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True).start()
passed = [0]


def check(case, ok, why=''):
    if not ok:
        sys.exit('FAIL: %s: %s' % (case, why))
    passed[0] += 1


def call(method, path, body=None, origin=None):
    host = 'localhost:%d' % PORT
    c = http.client.HTTPConnection('127.0.0.1', PORT, timeout=60)
    c.request(method, path, body=None if body is None else json.dumps(body).encode(),
              headers={'Host': host, 'Origin': origin or 'https://' + host, 'Content-Type': 'application/json'})
    r = c.getresponse()
    out = (r.status, r.read().decode())
    c.close()
    return out


def read(version):
    status, said = call('GET', '/release-notes?repo=proj&version=' + version)
    return status, json.loads(said) if status == 200 else said


def state():
    """The notes folder as bytes, each file's name and text: what a refused write must leave as it was."""
    if not os.path.isdir(REL):
        return {}
    return {n: open(os.path.join(REL, n), 'rb').read() for n in sorted(os.listdir(REL))}


def tree():
    """Every file under the test's folder but git's own, as bytes: a refused write that lands outside the notes folder
    (a version such as ../1.2.0 writes conveyor/state/1.2.0.md) changes this."""
    out = {}
    for top, dirs, files in os.walk(T):
        dirs[:] = [d for d in dirs if d != '.git']
        for n in files:
            p = os.path.join(top, n)
            out[os.path.relpath(p, T)] = open(p, 'rb').read()
    return out


# No draft: 1.2.0 is read from docs/releases on main; 9.9.9 has no notes anywhere, so source none and no text.
got = read('1.2.0')
check('get_falls_back_to_main', got == (200, {'source': 'main', 'text': '## 1.2.0\n\nThe Board shows the notes.\n'}), got)
got = read('9.9.9')
check('get_none_without_notes', got == (200, {'source': 'none', 'text': ''}), got)

# A save with \r\n and \r line ends and no last line end, and a line the style check finds (an issue number): saved
# with \n line ends, one at its end, no temp file beside it, and the finding returned with the save, not a refusal.
status, said = call('POST', '/release-notes', {'repo': 'proj', 'version': '1.2.0', 'text': '## 1.2.0\r\n\r\nFixes #12.\rMore.'})
check('post_saves_with_findings', status == 200 and json.loads(said) == {
    'findings': ['release/1.2.0.md:3: an issue or pull request number: Fixes #12.'], 'checked': True}, (status, said))
check('post_line_ends_made_n', state() == {'1.2.0.md': b'## 1.2.0\n\nFixes #12.\nMore.\n'}, state())
got = read('1.2.0')
check('get_reads_the_draft', got == (200, {'source': 'draft', 'text': '## 1.2.0\n\nFixes #12.\nMore.\n'}), got)

# Refused, and the notes stay as they were: another site's page, text with no letter or digit, a version of another
# shape, another key, a key missing, a record the host file does not name.
before = tree()
good = {'repo': 'proj', 'version': '1.2.0', 'text': 'New notes.'}
for case, body, origin, want in (
        ('other_origin', good, 'https://evil.example.com', 403),
        ('empty_text', {**good, 'text': ' \r\n-\n'}, None, 400),
        ('bad_version', {**good, 'version': '1.2'}, None, 400),
        ('version_path', {**good, 'version': '../1.2.0'}, None, 400),
        ('extra_key', {**good, 'user': 'x'}, None, 400),
        ('missing_key', {'repo': 'proj', 'version': '1.2.0'}, None, 400),
        ('unknown_record', {**good, 'repo': 'other'}, None, 409)):
    status, said = call('POST', '/release-notes', body, origin)
    after = tree()
    changed = sorted(k for k in before.keys() | after.keys() if before.get(k) != after.get(k))
    check('refused_' + case, status == want and not changed, '%s %s: HTTP %d %s, files changed %s' % (body, origin, status, said, changed))

# The style check that did not run (its script gone): the save is kept, with checked false and no findings.
real = ds.notes_script
ENGINE = os.path.dirname(os.path.dirname(os.path.abspath(sys.argv[1])))  # the checkout above .claude/scripts
# A save script that does not name this path keeps checked true, and post_check_not_run fails.
CHECK = os.path.join(ENGINE, 'conveyor', 'tools', 'notes-check.sh')
ds.notes_script = lambda engine, main, version, save: real(engine, main, version, save).replace(CHECK, os.path.join(T, 'no-check.sh'))
try:
    status, said = call('POST', '/release-notes', {'repo': 'proj', 'version': '1.2.0', 'text': 'Unchecked notes.'})
finally:
    ds.notes_script = real
check('post_check_not_run', status == 200 and json.loads(said) == {'findings': [], 'checked': False}
      and state() == {'1.2.0.md': b'Unchecked notes.\n'}, (status, said, state()))
srv.shutdown()
print('PASS: dashboard-server-relnotes (%d checks)' % passed[0])
EOF

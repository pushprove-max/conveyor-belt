#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# POST /plugin-dismiss (issue 1042): the Plugin problems pane's Dismiss removes one note from a Foreman's
# plugin-bugs.md and files nothing. Bugs each case catches: a Dismiss that removed more than that one line, or none;
# one that ran gh; a write to a file the Board did not read its notes from (any path a page could name); a write taken
# without a login or from another site's page.
# POST /plugin-preview and /plugin-file (issue 1043): File on GitHub. Bugs each case catches: a preview whose title is
# not the note's first clause, or whose body lacks the note, version, commit or system, or names the card's project;
# an issue filed in another repository than plugin.json names, or with other text than the owner's edits; a title or
# body with a home path that reached gh, a private address refused or changed, or a refusal that did not name the hit; a failed gh call
# that removed the note; a filing that removed or filed the other note too; a note that names its issue filed again;
# a host file that does not read taken as no terms file.
# The server runs in this process, over plain HTTP: what is checked is the handler, not TLS. Its requests come from
# this device, which "No login on this device" (on with no value stored) lets in with no login.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/out" "$T/auth" "$T/bin" "$T/fm"
# A gh that keeps each call's arguments and the --body-file it was given (gh_write's copy of the body) and answers the
# issue's URL in the --repo it was given, or fails while gh-fail is there. While gh-hold is there, each call leaves a
# gh-started.<pid> mark and waits (to 30 s) until gh-hold is gone: a slow GitHub the test lets go of.
# stub: it leaves a mark when run, so the case can show Dismiss never runs it, which the shared stub cannot show.
printf '#!/usr/bin/env bash\nT=%q\ntouch "$T/gh-ran"\n[ ! -e "$T/gh-hold" ] || { touch "$T/gh-started.$$"; i=0; while [ -e "$T/gh-hold" ] && [ $i -lt 600 ]; do sleep 0.05; i=$((i + 1)); done; }\n[ ! -e "$T/gh-fail" ] || { echo "HTTP 401: Bad credentials" >&2; exit 1; }\nprintf "%%s\\n" "$@" > "$T/gh-args"; echo call >> "$T/gh-calls"\nwhile [ $# -gt 0 ]; do [ "$1" != --repo ] || r=$2; [ "$1" != --body-file ] || cat -- "$2" > "$T/gh-body"; shift; done\necho "https://github.com/$r/issues/77"\n' "$T" > "$T/bin/gh"; chmod +x "$T/bin/gh" # sleep: the stub's poll for gh-hold to go, a slow GitHub the test ends
# stub: an ssh that keeps the arguments of its last call, one a line, counts its calls, and runs the command it was
# given here, as the build machine's shell would; while ssh-down is there it fails as an unreachable host does (255).
printf '#!/usr/bin/env bash\nT=%q\n[ ! -e "$T/ssh-down" ] || { echo "ssh: connect to host buildhost: No route to host" >&2; exit 255; }\nprintf "%%s\\n" "$@" > "$T/ssh-args"; echo call >> "$T/ssh-calls"\nexec sh -c "${@: -1}"\n' "$T" > "$T/bin/ssh"; chmod +x "$T/bin/ssh"
# The build machine's conveyor.sh (the host file's main is $T/far): it keeps its CONVEYOR_MAIN and each argument it
# got, one a line and each call ended by a line "--end--", so a case sees the words bash handed it after the ssh
# command's quoting, not a parse of that text, and each call of one Dismiss.
mkdir -p "$T/far/conveyor" && printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$CONVEYOR_MAIN" "$@" --end-- >> %q\n' "$T/drop-args" > "$T/far/conveyor/conveyor.sh"
# The Board files through conveyor.sh gh-write on its checkout (CONVEYOR_MAIN, here $T), which reads that checkout's pack.
mkdir -p "$T/.conveyor" && cp "$HERE/../../../.conveyor/project.json" "$T/.conveyor/"
PATH=$T/bin:$PATH CONVEYOR_DASHBOARD_AUTH=$T/auth/dashboard-auth.json CONVEYOR_RULING_LOG=$T/rulings.jsonl XDG_CONFIG_HOME=$T/config \
  HOME=$T CONVEYOR_MAIN=$T "$PY" -I - "$HERE/.." "$T" <<'EOF'
import fcntl, functools, http.client, io, json, os, re, sys, threading
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds

T = sys.argv[2]
OUT, NOTES, OTHER = os.path.join(T, 'out'), os.path.join(T, 'fm', 'plugin-bugs.md'), os.path.join(T, 'fm', 'other.md')
HEAD = '# Plugin problems the Foreman noted (for the conveyor-belt repo)\n\n'
# As the Foreman notes one (foreman-session.test.sh): its finding and evidence path name the card, so its project.
A = ('- 2026-11-20T09:00:00Z · card c20261120T080000-sample-7 · setup never sets linkFromMain, so card c20261120T080000-sample-7'
     ' has no packages · evidence: ~/cards/c20261120T080000-sample-7/test.log')
B = '- 2026-11-20T09:10:00Z · card - · npm ci runs twice · evidence: -'
with open(NOTES, 'w') as f:
    f.write(HEAD + A + '\n' + B + '\n')
os.chmod(NOTES, 0o600)
with open(OTHER, 'w') as f:
    f.write(B + '\n')
# data.js as dashboard.sh writes it: the Health part names the one file the Board read notes from.
with open(os.path.join(OUT, 'data.js'), 'w') as f:
    f.write('window.DASH = %s;\n' % json.dumps({'panels': {'health': {'error': None, 'data': {'pluginBugs': [
        {'repo': 'sample', 'projects': ['sample'], 'count': 2, 'file': NOTES, 'url': 'plugin-bugs/sample.txt', 'notes': []}]}}}}))
srv = ds.Server(('127.0.0.1', 0), functools.partial(ds.Handler, directory=OUT))
PORT = srv.server_address[1]
threading.Thread(target=srv.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True).start()
passed = [0]


def check(case, ok, why=''):
    if not ok:
        sys.exit('FAIL: %s: %s' % (case, why))
    passed[0] += 1


def call(path, body, host='localhost:%d' % PORT, origin=None):
    c = http.client.HTTPConnection('127.0.0.1', PORT, timeout=30)
    c.request('POST', path, body=json.dumps(body).encode(),
              headers={'Host': host, 'Origin': origin or 'https://' + host, 'Content-Type': 'application/json'})
    r = c.getresponse()
    said = r.read().decode()
    c.close()
    return r.status, said


def post(body, host='localhost:%d' % PORT, origin=None):
    return call('/plugin-dismiss', body, host, origin)[0]


def text(p):
    with open(p) as f:
        return f.read()


# Refused, and the file stays: no login, another site's page, a file the Board did not read, another key, a line
# that is not a note, a note no longer in the file.
WHOLE = HEAD + A + '\n' + B + '\n'
check('not_logged_in', post({'file': NOTES, 'line': B}, host='192.0.2.1:%d' % PORT) == 401 and text(NOTES) == WHOLE, text(NOTES))
check('other_site', post({'file': NOTES, 'line': B}, origin='https://example.com') == 403 and text(NOTES) == WHOLE, text(NOTES))
check('unread_file', post({'file': OTHER, 'line': B}) == 409 and text(OTHER) == B + '\n', text(OTHER))
check('other_key', post({'file': NOTES, 'line': B, 'all': True}) == 400 and text(NOTES) == WHOLE, text(NOTES))
check('not_a_note', post({'file': NOTES, 'line': '# Plugin problems the Foreman noted (for the conveyor-belt repo)'}) == 400 and text(NOTES) == WHOLE, text(NOTES))
check('gone_note', post({'file': NOTES, 'line': B + ' and more'}) == 409 and text(NOTES) == WHOLE, text(NOTES))
err, sys.stderr = sys.stderr, io.StringIO()
got = post({'file': NOTES, 'line': B})
log, sys.stderr = sys.stderr.getvalue(), err
check('dismisses_that_note_alone', got == 200 and text(NOTES) == HEAD + A + '\n', (got, text(NOTES)))
check('names_its_user', 'dashboard: plugin problem dismissed by %s from 127.0.0.1' % ds.LOCAL in log, log)
check('keeps_the_mode', os.stat(NOTES).st_mode & 0o777 == 0o600, oct(os.stat(NOTES).st_mode))
check('no_temp_left', sorted(os.listdir(os.path.dirname(NOTES))) == ['noprice.lock', 'other.md', 'plugin-bugs.md'], os.listdir(os.path.dirname(NOTES)))
check('runs_no_gh', not os.path.exists(os.path.join(T, 'gh-ran')), 'gh was run')
# Bug (R83): the Dismiss rewrote the file from the copy it had read with no lock, so a price note serve appended
# between that read and the replace was lost for good (noprice-noted then stops any later note). Here serve's append,
# made as noprice() makes it (under noprice.lock beside the file), starts just before the Dismiss replaces the file.
# Without the lock the append is waited for to its end (no timing guess), so the replace always loses it; with the
# lock held the append cannot start, and it lands after the replace.
P = '- 2026-11-20T09:30:00Z · card - · No built-in price for gpt-new-9: the belt runs or offers this Codex model · evidence: -'


def noprice_append():
    with open(os.path.join(os.path.dirname(NOTES), 'noprice.lock'), 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        with open(NOTES, 'a') as f:
            f.write(P + '\n')


real_replace, appender = os.replace, threading.Thread(target=noprice_append)


def replace_late(src, dst):
    if dst == NOTES and appender.ident is None:  # the first replace only
        with open(os.path.join(os.path.dirname(NOTES), 'noprice.lock'), 'a') as probe:
            try:
                fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
                held = False
            except BlockingIOError:
                held = True
        threading.Thread.start(appender)
        if not held:  # the Dismiss takes no lock: the append finishes before the replace, however slow it is
            appender.join(30)
    return real_replace(src, dst)


with open(NOTES, 'w') as f:
    f.write(WHOLE)
os.replace = replace_late
err, sys.stderr = sys.stderr, io.StringIO()
got = post({'file': NOTES, 'line': B})
sys.stderr = err
os.replace = real_replace
appender.join(10)
check('keeps_a_note_appended_meanwhile', got == 200 and text(NOTES) == HEAD + A + '\n' + P + '\n',
      'dismiss of %r with a noprice append before its replace: %s %r' % (B, got, text(NOTES)))

# #1462 (R13). Bug: two Dismisses at once, of two notes, each read the file, took its own note out of its copy and
# replaced the file with it: the second replace put back the note the first had taken out. The replace is gated by a
# barrier for two: two Dismisses that both read before either replaced pass it together; one that waits on the lock
# for the other reaches it alone, and replaces once the barrier gives up.
gate = threading.Barrier(2, timeout=0.5)


def replace_gated(src, dst):
    if dst == NOTES:
        try:
            gate.wait()
        except threading.BrokenBarrierError:
            pass
    return real_replace(src, dst)


with open(NOTES, 'w') as f:
    f.write(WHOLE)
both = {}
dismissers = [threading.Thread(target=lambda n: both.__setitem__(n, post({'file': NOTES, 'line': n})), args=(n,)) for n in (A, B)]
os.replace = replace_gated
err, sys.stderr = sys.stderr, io.StringIO()
list(map(threading.Thread.start, dismissers))
for t in dismissers:
    t.join(30)
sys.stderr = err
os.replace = real_replace
check('two_dismisses_at_once', both == {A: 200, B: 200} and text(NOTES) == HEAD,
      'dismiss of %r and of %r at once: %r %r' % (A, B, both, text(NOTES)))

# File on GitHub, with both notes in the file again.
with open(NOTES, 'w') as f:
    f.write(WHOLE)
with open(os.path.join(sys.argv[1], '..', '..', '.claude-plugin', 'plugin.json')) as f:
    PLUGIN = json.load(f)
REPO = PLUGIN['repository'].split('github.com/', 1)[1]
got, said = call('/plugin-preview', {'file': NOTES, 'line': A})
prev = json.loads(said) if got == 200 else {}
check('preview_title', prev.get('title') == 'setup never sets linkFromMain' and prev.get('repo') == REPO, (got, said))
check('preview_body', prev['body'].startswith('setup never sets linkFromMain, so card <card> has no packages\nEvidence: ~/cards/<card>/test.log\n\n')
      and 'Plugin version: %s\n' % PLUGIN['version'] in prev['body'] and re.search(r'Engine commit: [0-9a-f]{40}\n', prev['body'])
      and re.search(r'System: \S', prev['body']) and 'sample' not in prev['body'], prev['body'])
# Bug caught: the proposed body had no "## Done when" section, so the engine's GitHub write refused every note filed
# as the Board proposed it. The body passes the engine's own check (issueform(), conveyor/lib/issueform.sh).
import subprocess
form = subprocess.run(['bash', '-c', '. "$1" && issueform "$2"', '_', os.path.join(sys.argv[1], '..', '..', 'conveyor', 'lib', 'issueform.sh'),
                       prev['body']], capture_output=True, text=True)
check('preview_done_when', form.returncode == 0, 'issueform of the preview body %r: %r' % (prev['body'], form.stdout + form.stderr))
DW = '\n## Done when\n- x\n'  # the section every issue filed needs: a body these cases file ends with it
# Bug (#1350): a note written with an issue number as its card field had that number hidden as <card> in the body; an
# issue number names no project, so it stays, and a card id in the field is still <card>.
_, issue_body = ds.note_issue('- 2026-11-22T09:00:00Z · card #12 · the fix covers #12 and #13 · evidence: -')
check('issue_card_kept', 'the fix covers #12 and #13' in issue_body and '<card>' not in issue_body, issue_body)
_, id_body = ds.note_issue('- 2026-11-22T09:00:00Z · card c20261122T090000-sample-7 · see c20261122T090000-sample-7 · evidence: -')
check('card_id_hidden', id_body.startswith('see <card>\n\n') and 'sample' not in id_body, id_body)
# Bug caught: only the card field's id was hidden, so a note whose field is '-', or whose text compares a second card,
# gave that card's id, and with it the project's name, in the report. Every card id the note says is <card>; a file
# named for a card keeps its extension.
_, dash_body = ds.note_issue('- 2026-11-22T09:00:00Z · card - · compare card c20261118T045400-alpha-6, status shows the wrong count · evidence: -')
check('other_card_hidden_no_field', 'alpha' not in dash_body and dash_body.startswith('compare card <card>, status'), dash_body)
_, two_body = ds.note_issue('- 2026-11-22T09:00:00Z · card c20261118T045400-alpha-7 · compare card c20261118T045400-alpha-6 with ~/cards/c20261118T045400-alpha-7.err · evidence: ~/cards/c20261118T045400-alpha-7.err')
check('other_card_hidden', 'alpha' not in two_body and two_body.startswith('compare card <card> with ~/cards/<card>.err\n'), two_body)
# Bug caught: a card id that ends a sentence ('see <id>.') was not hidden, as the stop after it is a character a card id
# may hold: the project's name was in the title and the body. A project name with a '-' in it is hidden whole.
stop_title, stop_body = ds.note_issue('- 2026-11-22T09:00:00Z · card c20261122T090000-sample-7 · see c20261122T090000-sample-7. Then c20261122T090000-big-sample-8. · evidence: -')
check('card_id_stop_hidden', 'sample' not in stop_title + stop_body and stop_body.startswith('see <card>. Then <card>.\n'), (stop_title, stop_body))
# Bug (#1351): the body gave the evidence path twice, once in the note's text and again as ' · evidence: <path>'. The body
# has the path once: in the text when the text names it, else as its own line 'Evidence: <path>'.
_, named = ds.note_issue('- 2026-11-22T09:00:00Z · card - · setup fails, evidence ~/logs/setup.log (line 4) · evidence: ~/logs/setup.log')
check('evidence_named_once', named.count('~/logs/setup.log') == 1 and 'Evidence:' not in named, named)
# Bug (review of #1351): the title was cut from the text after the Evidence line was added, so it read 'setup fails\nEvidence'.
unnamed_title, unnamed = ds.note_issue('- 2026-11-22T09:00:00Z · card - · setup fails · evidence: ~/logs/setup.log')
check('evidence_title_clean', unnamed_title == 'setup fails', unnamed_title)
# Bug (#2612 review): a repeated-block note (repeatnote(), lib/repeats.sh) was cut at the colon after "Repeated block",
# so every such note proposed one title; its title is the signature and count, the signature's own colons kept.
rep_title, _ = ds.note_issue('- 2026-12-02T09:00:00Z · card c20261202T090000-sample-3 · Repeated block: build: the process was gone (pid N) (3 cards in 30 days): build: the process was gone (pid 4242) · evidence: repeats.json in the state folder')
check('repeat_note_title', rep_title == 'Repeated block: build: the process was gone (pid N) (3 cards in 30 days)', rep_title)
check('evidence_line_once', unnamed.startswith('setup fails\nEvidence: ~/logs/setup.log\n\n') and unnamed.count('Evidence: ~/logs/setup.log') == 1, unnamed)
# Bug (#1357): a guessed cause was part of the finding's text, so the report stated it as fact. The note's
# 'cause not checked:' part is its own body line 'Cause (not checked): <text>', once; a note without one has no such line.
cause_title, cause_body = ds.note_issue('- 2026-11-22T09:00:00Z · card - · setup fails, cause not checked: the cache, maybe, is stale, card c20261122T090000-sample-7, evidence ~/logs/setup.log · evidence: ~/logs/setup.log')
check('cause_line_once', cause_body.count('Cause (not checked): the cache, maybe, is stale\n') == 1 and cause_body.count('Cause (not checked)') == 1
      and cause_body.startswith('setup fails, card <card>, evidence ~/logs/setup.log\n') and cause_title == 'setup fails', (cause_title, cause_body))
# Bug (review of #1357): the cause ended at any ', card ' or ', evidence ', so words of the guess ('card lookups use old
# data') were left in the report's text as fact. Only a card id or an evidence path ends it.
_, words_body = ds.note_issue('- 2026-11-22T09:00:00Z · card - · setup fails, cause not checked: the cache is stale, card lookups use old data, evidence the log, card c20261122T090000-sample-7, evidence ~/logs/setup.log · evidence: ~/logs/setup.log')
check('cause_keeps_card_words', words_body.startswith('setup fails, card <card>, evidence ~/logs/setup.log\n')
      and words_body.count('Cause (not checked): the cache is stale, card lookups use old data, evidence the log\n') == 1, words_body)
# Bug (review of #1357): empty fields ('card -, evidence -') after the cause were part of it: the report's cause line read
# 'the cache is stale, card -, evidence -'. A '-' is a field's empty value and ends the cause like an id or a path.
_, empty_body = ds.note_issue('- 2026-11-22T09:00:00Z · card - · setup fails, cause not checked: the cache is stale, card -, evidence - · evidence: -')
check('cause_ends_at_empty_fields', empty_body.startswith('setup fails, card -, evidence -\nCause (not checked): the cache is stale\n'), empty_body)
# Bug (review of #1357): when the hook put the whole claim in the cause part (a [likely] tag at the end), only the card
# and evidence fields stayed outside it, and the title was 'card <card>'. The title is the cause's first clause.
whole_title, whole_body = ds.note_issue('- 2026-11-22T09:00:00Z · card c20261122T090000-sample-7 · cause not checked: running cards keep the old engine code, card c20261122T090000-sample-7, evidence ~/cards/x.err · evidence: ~/cards/x.err')
check('cause_only_title', whole_title == 'running cards keep the old engine code', (whole_title, whole_body))
# Bug (#1436): the guide said the title is the note's first clause, but a note made only of an unchecked cause takes its
# title from the cause's first clause (above), and the body has the cause as its own line 'Cause (not checked): <cause>'.
with open(os.path.join(sys.argv[1], '..', '..', 'docs', 'board.md'), encoding='utf-8') as f:
    GUIDE = re.sub(r'\s+', ' ', f.read().replace('**', ''))
check('cause_only_guide', '\nCause (not checked): ' + whole_title + '\n' in whole_body + '\n'
      and 'takes its title from the first clause of the cause' in GUIDE and 'as "Cause (not checked):"' in GUIDE, (GUIDE.find('takes its title'), whole_body))
check('no_cause_no_line', 'Cause' not in named and 'Cause' not in unnamed, (named, unnamed))
check('preview_writes_nothing', text(NOTES) == WHOLE and not os.path.exists(os.path.join(T, 'gh-ran')), text(NOTES))
# Built in parts, so this file holds no home path or private address itself. Bug (#1648): the private address in the
# title was a hit too, so a filing that named one was refused; only the home path is named, and the filing below keeps it.
HOMEPATH, PRIVATE = '/ho' + 'me/someone/notes.txt', '10.' + '1.2.3'
got, said = call('/plugin-file', {'file': NOTES, 'line': B, 'title': 'npm ci on ' + PRIVATE, 'body': 'first\nsee ' + HOMEPATH + '\n'})
check('privacy_refused', got == 422 and 'the title' not in said and 'body line 2: home path' in said
      and HOMEPATH not in said and PRIVATE not in said, (got, said))
check('privacy_before_gh', not os.path.exists(os.path.join(T, 'gh-ran')) and text(NOTES) == WHOLE, text(NOTES))
open(os.path.join(T, 'gh-fail'), 'w').close()
got, said = call('/plugin-file', {'file': NOTES, 'line': B, 'title': 'npm ci runs twice', 'body': 'b\n' + DW})
check('gh_failed_keeps_note', got == 502 and 'HTTP 401: Bad credentials' in said and text(NOTES) == WHOLE, (got, said, text(NOTES)))
os.remove(os.path.join(T, 'gh-fail'))
os.remove(os.path.join(T, 'gh-ran'))
got, said = call('/plugin-file', {'file': NOTES, 'line': B, 'title': 'npm ci runs twice in setup on ' + PRIVATE, 'body': 'edited body\n' + DW})
URL = 'https://github.com/%s/issues/77' % REPO
check('files_the_edits', got == 200 and said == URL, (got, said))
with open(os.path.join(T, 'gh-args')) as f:
    args = f.read().splitlines()
# Bug (#1064): the Board ran gh itself, outside the engine's privacy gate. gh_write hands gh the body as a file it
# keeps under <state>/privacy, never the Board's standard input.
check('gh_issue_create', args[:-1] == ['issue', 'create', '--repo', REPO, '--title', 'npm ci runs twice in setup on ' + PRIVATE, '--body-file']
      and args[-1].startswith(os.path.join(T, 'conveyor', 'state', 'privacy') + os.sep), args)
check('gh_body', text(os.path.join(T, 'gh-body')) == 'edited body\n' + DW, text(os.path.join(T, 'gh-body')))
check('removes_that_note_alone', text(NOTES) == HEAD + A + '\n', text(NOTES))
check('other_note_unfiled', text(os.path.join(T, 'gh-calls')) == 'call\n', text(os.path.join(T, 'gh-calls')))
# Bug (E2): a note the Foreman marked "filed as #<n>" could be previewed and filed again.
C = '- 2026-11-20T09:20:00Z · card - · running cards keep the old engine code, filed as #449 · evidence: -'
with open(NOTES, 'a') as f:
    f.write(C + '\n')
got_p, said_p = call('/plugin-preview', {'file': NOTES, 'line': C})
got_f, said_f = call('/plugin-file', {'file': NOTES, 'line': C, 'title': 'running cards keep the old engine code', 'body': 'c\n'})
check('filed_note_not_filed_again', got_p == 409 and got_f == 409 and 'filed as' in said_f
      and text(os.path.join(T, 'gh-calls')) == 'call\n' and text(NOTES) == HEAD + A + '\n' + C + '\n', (got_p, said_p, got_f, said_f))
# Bug (R28): a reply line ending ",filed as #449" (no space after the comma, which stop.sh accepts) left a note that
# the Board did not know as filed, so it could be previewed and filed again.
C2 = '- 2026-11-20T09:30:00Z · card - · running cards keep the old engine code,filed as #449 · evidence: -'
with open(NOTES, 'a') as f:
    f.write(C2 + '\n')
got_p2, said_p2 = call('/plugin-preview', {'file': NOTES, 'line': C2})
check('filed_note_without_space_not_previewed', got_p2 == 409, (got_p2, said_p2))
with open(NOTES, 'w') as f:
    f.write(HEAD + A + '\n' + C + '\n')
# Bug (E1): a host file that did not read was taken as no terms file, so a private name only its terms file lists
# could reach gh. It refuses the filing, as gh_write does.
os.makedirs(os.path.join(T, 'config', 'conveyor'))
with open(os.path.join(T, 'config', 'conveyor', 'host.json'), 'w') as f:
    f.write('{"terms": ')
got, said = call('/plugin-file', {'file': NOTES, 'line': A, 'title': 'setup never sets linkFromMain', 'body': 'a\n'})
check('unread_host_file_refused', got == 500 and 'the host file does not read' in said
      and text(os.path.join(T, 'gh-calls')) == 'call\n' and text(NOTES) == HEAD + A + '\n' + C + '\n', (got, said))
os.remove(os.path.join(T, 'config', 'conveyor', 'host.json'))

# Bug: outside the plugin's own repository stop.sh adds a filed line and keeps the price note. A preview open from before
# the filing could still file the note (the check was on the submitted row alone), and Dismiss of the filed line left
# the note, which then showed again with File on GitHub. Filing or previewing the note is refused (409), no gh call is
# made; Dismiss of the filed line takes that model's note with it and leaves the note of another model.
PN = '- 2026-11-20T10:00:00Z · card - · No built-in price for claude-new-7: it is not priced · evidence: -'
PO = '- 2026-11-20T10:01:00Z · card - · No built-in price for claude-new-8: it is not priced · evidence: -'
PF = '- 2026-11-20T10:02:00Z · card - · No built-in price for claude-new-7: it is not priced, filed as #21 · evidence: -'
with open(NOTES, 'w') as f:
    f.write(HEAD + PN + '\n' + PO + '\n' + PF + '\n')
got_p, said_p = call('/plugin-preview', {'file': NOTES, 'line': PN})
got_f, said_f = call('/plugin-file', {'file': NOTES, 'line': PN, 'title': 'No price for claude-new-7', 'body': 'p\n'})
check('price_note_of_a_filed_model_not_filed', got_p == 409 and got_f == 409 and text(os.path.join(T, 'gh-calls')) == 'call\n'
      and text(NOTES) == HEAD + PN + '\n' + PO + '\n' + PF + '\n', 'preview and File of %r beside %r: %r, %r' % (PN, PF, (got_p, said_p), (got_f, said_f)))
got_o, said_o = call('/plugin-preview', {'file': NOTES, 'line': PO})
check('price_note_of_another_model_previewed', got_o == 200, 'preview of %r beside %r: %r' % (PO, PF, (got_o, said_o)))
got_d = post({'file': NOTES, 'line': PF})
check('dismissing_filed_line_takes_its_price_note', got_d == 200 and text(NOTES) == HEAD + PO + '\n',
      'Dismiss of %r left %r' % (PF, text(NOTES)))

# Bug (R114): two tabs that File one note at once both found it in the file and both filed it, as the check that the
# note is there, the gh call and the removal were held by no lock (the server answers each request on its own
# thread). The first File's gh is held until the second request has asked for the note's lock (note_hold()), or,
# with no lock, has started a gh call of its own: no timing guess either way. Then one gh call files it, and the
# other File finds the note gone (409).
D = '- 2026-11-20T09:40:00Z · card - · a note filed from two tabs · evidence: -'
E = '- 2026-11-20T09:50:00Z · card - · another note in the same file · evidence: -'
with open(NOTES, 'w') as f:
    f.write(HEAD + D + '\n' + E + '\n')
os.remove(os.path.join(T, 'gh-calls'))
open(os.path.join(T, 'gh-hold'), 'w').close()
real_hold, asked, holds = getattr(ds, 'note_hold', None), threading.Event(), [0]


def hold_seen(*k):
    holds[0] += 1
    if holds[0] == 2:
        asked.set()
    return real_hold(*k)


def started():
    return len([x for x in os.listdir(T) if x.startswith('gh-started.')])


def until(ok):
    for _ in range(600):
        if ok():
            return True
        asked.wait(0.05)
    return False


ds.note_hold, tabs = hold_seen, {}
two = [threading.Thread(target=lambda k: tabs.__setitem__(k, call('/plugin-file', {'file': NOTES, 'line': D, 'title': 'a note filed from two tabs', 'body': 'd\n' + DW})), args=(k,)) for k in (1, 2)]
err, sys.stderr = sys.stderr, io.StringIO()
two[0].start()
first = until(lambda: started() == 1)
two[1].start()
second = until(lambda: asked.is_set() or started() == 2)
# Bug (E2 of the review): the lock was the file's, so while D's gh call was held, a Preview or Dismiss of another note
# in the same file waited for it. Each runs on its own thread while D's gh is still held; a join that times out is a
# request still waiting on D's filing (it would wait until gh-hold is removed below).
other = {}
others = [threading.Thread(target=lambda a: other.__setitem__(a, call('/plugin-' + a, {'file': NOTES, 'line': E})), args=(a,))
          for a in ('preview', 'dismiss')]
for t in others:
    t.start()
    t.join(10)  # both within the 30 s the stub holds D's gh call: a request held by D's filing is still waiting
apart = (started() == 1 and [other.get(a, (None,))[0] for a in ('preview', 'dismiss')] == [200, 200]
         and E not in text(NOTES) and D in text(NOTES),
         'Preview then Dismiss of %r while File of %r waits on gh: replies %r, file %r' % (E, D, dict(other), text(NOTES)))
os.remove(os.path.join(T, 'gh-hold'))
for t in two + others:
    t.join(30)
sys.stderr = err
ds.note_hold = real_hold
check('other_note_not_held_by_filing', *apart)
check('two_tabs_file_once', first and second and text(os.path.join(T, 'gh-calls')) == 'call\n'
      and sorted(s for s, _ in tabs.values()) == [200, 409] and D not in text(NOTES),
      'File of %r from two tabs at once: replies %r, gh calls %r, file %r' % (D, tabs, text(os.path.join(T, 'gh-calls')), text(NOTES)))

# Bug (issue 2704): on a Board on another machine than the build machine, File and Dismiss took the note out of the
# Board's copy of plugin-bugs.md only, so the build machine's repeated-block cap (repeatnotesigs()) still counted it.
# With a host file that names an ssh target, the Board runs `conveyor.sh foreman note-drop <line>` there, the line one
# argument, after its own removal; a failed ssh is the reply and keeps that removal. With no target nothing runs: the
# cases above ran with no host file, and the next with a host file of one machine.
SSH_ARGS, HOSTS, DROPS = os.path.join(T, 'ssh-args'), os.path.join(T, 'config', 'conveyor', 'host.json'), os.path.join(T, 'drop-args')
check('no_host_file_runs_nothing', not os.path.exists(SSH_ARGS), 'ssh ran with no host file')


def drops():
    """The CONVEYOR_MAIN and arguments of each call of the build machine's conveyor.sh so far, oldest first."""
    if not os.path.exists(DROPS):
        return []
    return [c[1:].split('\n') for c in ('\n' + text(DROPS)).split('\n--end--')[:-1]]  # each part starts with its "\n"


def remote():
    """The ssh target, and the CONVEYOR_MAIN and arguments the build machine's conveyor.sh got when the stub ssh ran
    the command: a line quoted wrongly ($HOME or backticks expanded, or split in words) is not the note line here."""
    return text(SSH_ARGS).splitlines()[-2], drops()[-1]


F = '- 2026-11-20T11:00:00Z · card - · a note dismissed on one machine · evidence: -'
G = "- 2026-11-20T11:01:00Z · card - · a note with 'quotes', $HOME and `ticks` · evidence: -"
H = '- 2026-11-20T11:02:00Z · card - · a note the build machine is not told of · evidence: -'
J = '- 2026-11-20T11:03:00Z · card - · a note filed from another machine · evidence: -'
with open(NOTES, 'w') as f:
    f.write(HEAD + F + '\n' + G + '\n' + H + '\n' + J + '\n')
# One machine with a record of the note's project, whose conveyor.sh is the stub: a note-drop run here through local
# bash, not only one over ssh, is a call of it.
with open(HOSTS, 'w') as f:
    json.dump({'host': 'buildhost', 'main': os.path.join(T, 'far'), 'records': [{'repo': 'sample', 'main': os.path.join(T, 'far')}]}, f)  # no ssh
got = call('/plugin-dismiss', {'file': NOTES, 'line': F})
check('one_machine_runs_nothing', got == (200, 'dismissed') and F not in text(NOTES) and not os.path.exists(SSH_ARGS) and drops() == [],
      'Dismiss of %r with host file %r: reply %r, ssh ran %r, conveyor.sh got %r' % (F, text(HOSTS), got, os.path.exists(SSH_ARGS), drops()))
with open(HOSTS, 'w') as f:
    json.dump({'host': 'buildhost', 'ssh': 'user@buildhost', 'main': os.path.join(T, 'far'), 'records': [{'repo': 'sample', 'main': '/srv/sample'}]}, f)
got = call('/plugin-dismiss', {'file': NOTES, 'line': G})
check('dismiss_drops_the_line_on_the_build_machine', got == (200, 'dismissed') and G not in text(NOTES)
      and remote() == ('user@buildhost', ['/srv/sample', 'foreman', 'note-drop', G]),
      'Dismiss of %r with host file %r: reply %r, ssh args %r, conveyor.sh got %r' % (G, text(HOSTS), got, text(SSH_ARGS), remote()[1]))
got = call('/plugin-file', {'file': NOTES, 'line': J, 'title': 'a note filed from another machine', 'body': 'j\n' + DW})
check('file_drops_the_line_on_the_build_machine', got[0] == 200 and J not in text(NOTES) and remote()[1] == ['/srv/sample', 'foreman', 'note-drop', J],
      'File of %r with host file %r: reply %r, conveyor.sh got %r' % (J, text(HOSTS), got, remote()[1]))
open(os.path.join(T, 'ssh-down'), 'w').close()
got = call('/plugin-dismiss', {'file': NOTES, 'line': H})
os.remove(os.path.join(T, 'ssh-down'))
check('unreached_build_machine_is_the_reply', got == (502, 'dismissed here, but buildhost still has the note: it did not answer')
      and H not in text(NOTES), 'Dismiss of %r with ssh down, host file %r: reply %r, file %r' % (H, text(HOSTS), got, text(NOTES)))
# A host file with no record of the note's project: no record's Foreman to run note-drop for, said, and nothing run.
K = '- 2026-11-20T11:04:00Z · card - · a note of a project the host file does not name · evidence: -'
with open(NOTES, 'a') as f:
    f.write(K + '\n')
with open(HOSTS, 'w') as f:
    json.dump({'host': 'buildhost', 'ssh': 'user@buildhost', 'main': '/srv/main', 'records': [{'repo': 'other', 'main': '/srv/other'}]}, f)
calls = text(os.path.join(T, 'ssh-calls'))
got = call('/plugin-dismiss', {'file': NOTES, 'line': K})
check('no_record_is_the_reply', got == (502, 'dismissed here, but conveyor/host.json has no record sample, so buildhost still has the note')
      and K not in text(NOTES) and text(os.path.join(T, 'ssh-calls')) == calls,
      'Dismiss of %r with host file %r: reply %r, ssh calls %r' % (K, text(HOSTS), got, text(os.path.join(T, 'ssh-calls'))))
# Bug: a group on the Board (one file) whose projects run Foremen of their own on the build machine; the copied note may
# be widgetshop's, so a note-drop for the group's first project only (sample) left widgetshop counting it.
L = '- 2026-11-20T11:05:00Z · card c20261120T110500-widgetshop-3 · Repeated block: npm ci failed (3 cards in 2 days): - · evidence: -'
with open(NOTES, 'a') as f:
    f.write(L + '\n')
with open(os.path.join(OUT, 'data.js'), 'w') as f:
    f.write('window.DASH = %s;\n' % json.dumps({'panels': {'health': {'error': None, 'data': {'pluginBugs': [
        {'repo': p, 'projects': ['sample', 'widgetshop'], 'count': 1, 'file': NOTES, 'url': 'plugin-bugs/sample.txt', 'notes': []}
        for p in ('sample', 'widgetshop')]}}}}))
with open(HOSTS, 'w') as f:
    json.dump({'host': 'buildhost', 'ssh': 'user@buildhost', 'main': os.path.join(T, 'far'),
               'records': [{'repo': 'sample', 'main': '/srv/sample'}, {'repo': 'widgetshop', 'main': '/srv/widgetshop'}]}, f)
before = len(drops())
got = call('/plugin-dismiss', {'file': NOTES, 'line': L})
check('group_drops_the_line_for_each_foreman', got == (200, 'dismissed') and L not in text(NOTES)
      and drops()[before:] == [['/srv/sample', 'foreman', 'note-drop', L], ['/srv/widgetshop', 'foreman', 'note-drop', L]],
      'Dismiss of %r with host file %r: reply %r, conveyor.sh got %r' % (L, text(HOSTS), got, drops()[before:]))
os.remove(HOSTS)
srv.shutdown()
print('PASS: dashboard-server-plugin (%d checks)' % passed[0])
EOF

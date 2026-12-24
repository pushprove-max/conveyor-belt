# SPDX-License-Identifier: Apache-2.0
"""Run with python3 conveyor/tools/fallbackaudit.test.py."""
import hashlib
import unittest
from pathlib import Path

import fallbackaudit_scan as audit
from ssotaudit import ScannedFile, detect_lang, load_files


def source(path, text):
    return ScannedFile(path, detect_lang(path, text), text, tuple(text.splitlines()), True)


# Scan every supported production blob at HEAD, using the same exclusions as SSOT.
ROOT = Path(__file__).resolve().parents[2]

# Manual labels for the ranked 40. Match by path, enclosing symbol and evidence, never rank.
# Count uncertain cases and any new, unlabelled candidates against precision.
LABELS = [
    (True, '.claude/dashboard/panels/rules.js', 'lastAll', 'return {}'),  # next write loses other repos' undo records
    (False, '.claude/dashboard/parts/app-feed.js', 'drawTile', 'r = {}'),  # display
    (False, '.claude/dashboard/terminal-pulse.js', 'readStorageJson', 'return {}'),  # theme and width
    (True, '.claude/dashboard/units.js', 'stored', 'return {}'),  # theme write replaces other stored fields
    (True, '.claude/scripts/dashboard.sh', 'foremen', '|| bugs=0'),  # skips copying the notes
    (False, '.claude/scripts/dashboard_limit_pricing.py', 'lanes_kept', 'return {}'),  # cache rebuilt
    (False, '.claude/scripts/dashboard_limit_pricing.py', 'card_costs', 'was = {}'),  # costs recomputed
    (True, '.claude/scripts/dashboard_server_auth.py', 'load_store', 'return {}'),  # corrupt store replaced on mutation
    (False, '.claude/scripts/dashboard_server_auth.py', 'parse_store', 'return {}'),  # first use
    (True, '.claude/scripts/dashboard_server_auth.py', 'read_store', 'return {}'),  # stat failure denies existing tokens
    (True, 'conveyor/commands/auto.sh', '<module>', "|| s='[]'"),  # failed read can skip clearing host holds
    (True, 'conveyor/lib/card.sh', 'visplan', '|| nyes=0'),  # plan approval count
    (True, 'conveyor/lib/claudelast.sh', 'claudelast', "|| tl='{}'"),  # saved resume constraints
    (True, 'conveyor/lib/cliupdate.sh', '_cu_busy_scan', "|| recs='[]'"),  # busy check loses records
    (True, 'conveyor/lib/cliupdate.sh', '_cu_busy_scan', "|| host_clis='{}'"),  # busy check loses CLI paths
    (True, 'conveyor/lib/followups.sh', 'maintest', "|| was='{}'"),  # next main test
    (True, 'conveyor/lib/mainred.sh', 'verdicts', "|| um='[]'"),  # failure classification
    (True, 'conveyor/lib/mainred.sh', 'verdicts', "|| v='[]'"),  # machine hold
    (True, 'conveyor/lib/mainred.sh', 'mainprobe', "|| ur='[]'"),  # skips comparison
    (True, 'conveyor/lib/mainred.sh', 'mainprobe', "|| hits='[]'"),  # rerun controls
    (True, 'conveyor/lib/push.sh', 'blockcomment', "|| all='[]'"),  # findings omitted from posted comment
    (True, 'conveyor/lib/redfix.sh', 'pushred', "|| rec='[]'"),  # duplicate fix check
    (True, 'conveyor/lib/session.sh', 'stopuse', '|| s=0'),  # stopped record duration
    (True, 'conveyor/lib/snapshot.sh', 'queuedfarkeep', "|| open='[]'"),  # saved parent set
    (False, 'conveyor/lib/speedproof.sh', 'speedproof', "|| cpus='[]'"),  # names missing CPU seconds
    (True, 'conveyor/lib/ssotaudit.sh', 'ssotwaves', "|| pids='[]'"),  # wave prompt omits dispositions
    (True, 'conveyor/lib/ssotaudit.sh', 'ssotrun', "|| pids='[]'"),  # single prompt omits dispositions
    (False, 'conveyor/lib/ssotaudit.sh', 'ssotparse', "|| pids='[]'"),  # judge independently checks dossier
    (True, 'conveyor/lib/suiteplan.sh', 'spparse', "|| names='[]'"),  # test selection
    (True, 'conveyor/lib/testaction.sh', 'testpick', "|| rec='[]'"),  # parent and pick decisions
    (False, 'conveyor/lib/testaction.sh', 'testfacts', "|| fl='[]'"),  # history display
    (True, 'conveyor/pylib/foreman/run.py', 'size', 'return 0'),  # context_state omits unreadable state
    (False, 'conveyor/pylib/foreman/terminal.py', 'launch', 'return 0'),  # EOF
    (False, 'conveyor/pylib/snapshot/cards.py', 'accounts', 'return []'),  # display
    (False, 'conveyor/pylib/snapshot/facts.py', 'stages_done', 'return {}'),  # absent file
    (False, 'conveyor/pylib/snapshot/wakes.py', 'read', 'return {}'),  # absent file
    (False, 'conveyor/tools/suiteaudit.py', 'jsonfile', 'return {}'),  # absent file
    (False, 'hooks/opencode-foreman.js', 'emitState', '.catch'),  # empty callback body
    (False, 'hooks/units.tsx', '<module>', '.catch'),  # clock also read separately
    (False, '.claude/dashboard/parts/ct-shell-rules.js', 'needsCount', 'return null'),  # display
]


class FallbackAudit(unittest.TestCase):
    def test_cleanup_and_dynamic_cases_cannot_masquerade_as_policy_defaults(self):
        policy = '''function allow(action) {
  switch (action) {
    case "read": return canRead();
    case "edit": return canEdit();
    case extension: return extra();
    default: return true;
  }
}
function check() {
  try { run(); } finally {
    try { return fetch(url); } catch { return []; }
  }
}'''
        self.assertEqual(audit.scan([source('actions.js', policy)], 'demo')['candidates'], [])
        closed = policy.replace('    case extension: return extra();', '')
        items = audit.scan([source('actions.js', closed)], 'demo')['candidates']
        self.assertEqual([item['symbol'] for item in items], ['allow'])

    def test_real_top_40_cannot_pass_with_a_short_or_noisy_list(self):
        files, _ = load_files(ROOT, 'HEAD', None)
        report = audit.scan(files, 'real')
        top = report['candidates'][:40]
        self.assertEqual(len(top), 40)
        hits = set()
        for item in top:
            matches = [label for label in LABELS if label[1] == item['path'] and label[2] == item['symbol']
                       and label[3] in item['evidence']]
            self.assertLessEqual(len(matches), 1, item['id'])
            if matches and matches[0][0]:
                hits.add(matches[0])
        print(f"Real top-40 precision {len(hits)}/40 ({len(hits) / 40:.1%}) over {report['coverage']['scannedFiles']} files")
        self.assertGreaterEqual(len(hits), 20)
        self.assertFalse(report['coverage']['parseErrors'])

    def test_silent_sources_reach_real_sinks_or_callers(self):
        files = [
            source('load.py', '''def config():
    try:
        return json.loads(path.read_text())
    except ValueError:
        return stale_defaults

def save():
    write(config())
'''),
            source('jobs.ts', '''async function jobs(): Promise<Job[]> {
  try { return await fetch(url); } catch (err) { return []; }
}
function sync() {
  const rows = jobs();
  save(rows);
}'''),
            source('policy.js', '''function allowed(action) {
  switch (action) {
    case "read": return hasRead();
    case "write": return hasWrite();
    default: return true;
  }
}'''),
            source('check.sh', '''command -v linter || { echo "missing linter" >&2; exit 0; }'''),
        ]
        items = audit.scan(files, 'demo')['candidates']
        self.assertEqual([(c['symbol'], c['detector']) for c in items], [
            ('allowed', 'silent-degrade'), ('jobs', 'swallowed-error'),
            ('<module>', 'error-coerced'), ('config', 'swallowed-error')])
        self.assertEqual([c['callers'][0]['symbol'] for c in items if c['callers']], ['sync', 'save'])

    def test_negative_predicate_answers_are_not_swallowed_failures(self):
        code = '''grep -q fail rerun 2>/dev/null || return 0
jq -e '.count >= 3' cases >/dev/null || return 0
grep -Fq shared changes || exit 0
jq -er '.ready' state > /dev/null 2>&1 || exit 0
'''
        report = audit.scan([source('gate.sh', code)], 'demo')
        self.assertEqual(report['candidates'], [])
        self.assertEqual(report['coverage']['suppressed']['predicate'], 4)

    def test_echo_overwriting_state_is_a_write_but_stderr_is_a_signal(self):
        code = '''x=$(cat state) || x='[]'
echo "$x" > state
y=$(cat log) || y='[]'
echo "$y" >> log
z=$(cat other) || z='[]'
echo "$z" >&2
write "$z"
'''
        report = audit.scan([source('save.sh', code)], 'demo')
        self.assertEqual([item['line'] for item in report['candidates']], [1, 3])

    def test_cleanup_probes_display_and_handled_sentinels_do_not_spend_slots(self):
        files = [
            source('skip.py', '''def check_process():
    try:
        return subprocess.run(cmd)
    except ProcessLookupError:
        return False
    finally:
        try:
            read_state()
        except OSError:
            return True

def check_state():
    try:
        return json.loads(text)
    except ValueError:
        return None

def act():
    state = check_state()
    if state is None:
        raise ValueError()
    write(state)
'''),
            source('skip.sh', '''command -v extra || return 0
rm -f state || true
kill "$pid" || :
gone=$(read_store) || gone='{}'
if ! store "$gone"; then
  echo "store refused" >&2
  return 1
fi
status=$(git show HEAD) || status="Could not verify"
write "$status"
'''),
            source('display.js', '''function display() {
  try { data = JSON.parse(text); } catch { data = []; }
  render(data);
}
function check() {
  try { return fetch(url); } catch { console.error("failed"); return []; }
}
function openSet(action) {
  switch (action) {
    case name: return test();
    default: return true;
  }
}'''),
        ]
        report = audit.scan(files, 'demo')
        self.assertEqual(report['candidates'], [])
        self.assertGreater(report['coverage']['suppressed']['cleanup'], 0)

    def test_line_and_success_operator_edits_preserve_identity_but_change_evidence(self):
        def candidate(prefix, op, project='demo'):
            code = prefix + 'save_state() {\n  jq . state > output || ' + op + '\n}\n'
            return audit.scan([source('save.sh', code)], project)['candidates'][0]

        old = candidate('', 'true')
        moved = candidate('\n', 'true')
        edited = candidate('\n', ':')
        self.assertRegex(old['id'], r'^error-coerced:[0-9a-f]{16}$')
        self.assertEqual(old['id'], moved['id'])
        self.assertEqual(old['id'], edited['id'])
        self.assertNotEqual(old['id'], candidate('', 'true', 'other')['id'])
        self.assertEqual(old['evidenceFingerprint'], moved['evidenceFingerprint'])
        self.assertNotEqual(old['evidenceFingerprint'], edited['evidenceFingerprint'])
        self.assertEqual(edited['evidenceFingerprint'], hashlib.sha256(edited['evidence'].encode()).hexdigest())

    def test_repetition_and_quotas_cannot_crowd_out_other_files(self):
        body = '  x=$(cat state) || x=0\n  write "$x"\n'
        code = ''.join(f'fn{i}() {{\n{body}{body}}}\n' for i in range(6))
        files = [source(f'{i}.sh', code) for i in range(8)]
        report = audit.scan(files, 'demo')
        self.assertEqual(report, audit.scan(reversed(files), 'demo'))
        for reason in ('repeated', 'fileQuota', 'detectorQuota'):
            self.assertGreater(report['coverage']['suppressed'][reason], 0)
        items = report['candidates']
        self.assertEqual(len(items), audit.PER_DETECTOR)
        self.assertEqual(sum(item['path'] == '0.sh' for item in items), audit.PER_FILE)


if __name__ == '__main__':
    unittest.main()

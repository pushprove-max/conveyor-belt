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
# Count only lost state or changed decisions. Normal absence, display, recomputation and uncertainty count against precision.
LABELS = [
    (True, '.claude/dashboard/app.js', 'stored', 's = null'),  # app-layout.save replaces tabs when saving one preference
    (True, '.claude/dashboard/panels/rules.js', 'lastAll', 'return {}'),  # next write loses other repos' undo records
    (True, '.claude/dashboard/panels/rules.js', 'drafts', 'all = null'),  # saving a draft overwrites other projects' drafts
    (False, '.claude/dashboard/terminal-pulse.js', 'readStorageJson', 'return {}'),  # theme and width
    (True, '.claude/dashboard/units.js', 'stored', 'return {}'),  # theme write replaces other stored fields
    (False, '.claude/scripts/dashboard_limit_pricing.py', 'lanes_kept', 'return {}'),  # cache rebuilt
    (True, '.claude/scripts/dashboard_server_auth.py', 'load_store', 'return {}'),  # corrupt store replaced on mutation
    (False, '.claude/scripts/dashboard_server_auth.py', 'parse_store', 'return {}'),  # first use
    (False, '.claude/scripts/dashboard_server_auth.py', 'read_store', 'return {}'),  # no store yet
    (False, 'conveyor/conveyor.sh', '<module>', 'ol_h=$(jq'),  # checkout hint
    (True, 'conveyor/lib/accounts.sh', 'acctsidecar_write', "|| cur='{}'"),  # next write loses other slots and used accounts
    (False, 'conveyor/lib/card.sh', 'switchcode', 's=$(jq'),  # no pending switch
    (False, 'conveyor/lib/control.sh', 'noprice_', "|| st='{}'"),  # prices recomputed
    (True, 'conveyor/lib/flaky.sh', 'flaky', "|| rec='{}'"),  # flakyput overwrites previous entries
    (False, 'conveyor/lib/flaky.sh', 'flakyoff', 'rec=$(jq'),  # absent file keeps nothing off
    (False, 'conveyor/lib/flaky.sh', 'flakypush', '|| rec='),  # flaky already replaced corrupt state
    (True, 'conveyor/lib/followups.sh', 'mainrun', "|| was='{}'"),  # forgets last tested SHA and schedule
    (True, 'conveyor/lib/healsharmagain.sh', 'healsharmone', "|| par=''"),  # files under a guessed area when parent labels cannot be read
    (False, 'conveyor/lib/heals.sh', 'healssweepopen', 'c=$(jq'),  # unreadable counts as open
    (True, 'conveyor/lib/install.sh', 'followpolicy', "|| fp_chan=''"),  # failed second host read uses plugin.follow despite a channel override
    (True, 'conveyor/lib/mainred.sh', 'machineprobe', 'h=$(jq'),  # existing hold skips probe
    (True, 'conveyor/lib/mainred.sh', 'testlinks', "|| old='{}'"),  # linkput replaces previous links
    (True, 'conveyor/lib/mainred.sh', 'redpick', "|| rec='[]'"),  # existing red record produces no fix pick
    (True, 'conveyor/lib/projectreview.sh', '_pa_save_reviewed_state', "|| exp_commit=''"),  # skips commit comparison
    (True, 'conveyor/lib/push.sh', 'prstate', '|| x=null'),  # replacement drops merge state
    (True, 'conveyor/lib/reviewretry.sh', 'reviewed', '|| s='),  # overwrites second attempt usage in .spent
    (False, 'conveyor/lib/run.sh', 'refusetell', 'mk=$(jq'),  # restart notice
    (False, 'conveyor/lib/selfupdateapply.sh', '_su_carry_mr_warnings', 'tc=$(jq'),  # prior read already lost warnings
    (False, 'conveyor/lib/selfupdatecancel.sh', 'selfupdate_cancel', 'cur_st=$(jq'),  # idle rewrite needs the same JSON
    (False, 'conveyor/lib/splithelpers.sh', 'splitfence', "|| m='{}'"),  # missing notes leave slices held
    (True, 'conveyor/lib/testaction.sh', 'tcput', "|| rec='[]'"),  # new card replaces the queue
    (True, 'conveyor/lib/testaction.sh', 'testpick', "|| rec='[]'"),  # queued cards excluded from pick
    (False, 'conveyor/lib/testaction.sh', 'testfacts', "|| fl='[]'"),  # history display
    (True, 'conveyor/lib/testcardact.sh', 'testcardact', "|| rec='[]'"),  # existing cards rejected as unknown
    (True, 'conveyor/lib/testcardact.sh', 'umbrellaparts', "|| rec='[]'"),  # held parts missed on release
    (False, 'conveyor/lib/testfiles.sh', 'neverwhy', "|| ld='{}'"),  # parse cache rebuilt
    (True, 'conveyor/lib/testrules.sh', 'testrulesmatches', "|| fl='{}'"),  # flaky counts omitted from filing rules
    (False, 'conveyor/lib/testrules.sh', 'testrulespass', "|| log='[]'"),  # no prior issues before the first log
    (False, 'conveyor/lib/views.sh', 'health', '|| pl=null'),  # status display
    (False, 'conveyor/pylib/foreman/run.py', 'size', 'return 0'),  # absent file
    (False, 'conveyor/tools/suiteaudit.py', 'jsonfile', 'return {}'),  # absent file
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

    def test_captured_jq_state_read_is_not_a_predicate(self):
        code = 'h=$(jq -ce objects "$MACHINEHOLD" 2>/dev/null) || return 0'
        report = audit.scan([source('gate.sh', code)], 'demo')
        self.assertEqual([item['detector'] for item in report['candidates']], ['error-coerced'])

    def test_later_jq_success_cannot_hide_a_lost_queue_behind_generated_json(self):
        code = """ids=$(jq -cn '$ARGS.positional') || return 0
copy=$(jq -c '.' <<<"$ids") || return 0
rec=$(jq -ce '.cards | arrays' "$QUEUE" 2>/dev/null) || rec='[]'
rec=$(jq -c '. + [1]' <<<"$rec") || return 1
echo "$rec" > "$QUEUE"
"""
        items = audit.scan([source('queue.sh', code)], 'demo')['candidates']
        self.assertEqual(items[0]['line'], 3)

    def test_log_assignment_and_seed_object_are_silent_state_replacements(self):
        code = """log=$(jq -c objects "$LOG" 2>/dev/null) || log='[]'
jq length <<<"$log"
s=$(jq -ce objects "$1.spent" 2>/dev/null) || s='{"step":"review"}'
jq . <<<"$s" > "$1.spent"
"""
        items = audit.scan([source('retry.sh', code)], 'demo')['candidates']
        self.assertEqual([item['line'] for item in items], [1, 3])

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

    def test_deduplication_and_skips_keep_all_other_groups(self):
        body = '  x=$(cat state) || x=0\n  write "$x"\n'
        code = ''.join(f'fn{i}() {{\n{body}{body}}}\n' for i in range(6))
        files = [source(f'{i}.sh', code) for i in range(8)]
        report = audit.scan(files, 'demo')
        self.assertEqual(report, audit.scan(reversed(files), 'demo'))
        self.assertGreater(report['coverage']['suppressed']['repeated'], 0)
        items = report['candidates']
        self.assertEqual(len({c['id'] for c in items}), 48)
        self.assertCountEqual([(c['path'], c['symbol']) for c in items],
                              [(f'{i}.sh', f'fn{j}') for i in range(8) for j in range(6)])
        held, skipped, changed = items[:3]
        remaining = audit.scan(files, 'demo', exclude_ids={held['id']}, fingerprints={
            skipped['id']: skipped['evidenceFingerprint'], changed['id']: '0' * 64,
        })
        self.assertEqual(remaining['coverage']['handledGroups'], 2)
        self.assertEqual(remaining['candidates'], items[2:])


if __name__ == '__main__':
    unittest.main()

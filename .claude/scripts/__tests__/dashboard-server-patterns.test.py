# SPDX-License-Identifier: Apache-2.0
"""POST /control's Commit Pattern Scan actions (dashboard_server_patterns.py), through dashboard_server.py's handler in
this process (dashboard_handlers.py): pattern-scan starts `conveyor.sh testaction pattern-scan` or stops one,
pattern-scan-file runs `conveyor.sh pattern-scan file`, pattern-scan-dismiss runs `conveyor.sh pattern-scan dismiss`.
Each is an admin's alone, as the suite plan is. Each case checks the command the host would run (the conveyor.sh stub
records it), and that a refused request runs nothing."""
import importlib.util
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, PW, F, act, calls, fresh_control

ID = '0123456789ab'  # a pattern scan's id, as the host names a test action
WHY = 'A known limit; the "lock" is held by design.'


class PatternScan(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def ctl(self, body, jar=None):
        self.out = dh.ctl(body, self.ct if jar is None else jar)
        return self.out.status

    def ran(self):
        # conveyor-argv: the host's arguments, each ended by a NUL, so an argument that holds a newline is one here.
        return dh.read(os.path.join(F, 'conveyor-argv')).split('\0')[:-1]

    def test_optimize_preserves_one_batch_and_rejects_invalid_builds(self):
        files = [f'tests/{i}.sh' for i in range(5)]
        for argv in (['testaction', 'optimize', files[0]], ['testaction', 'optimize-bulk', *files],
                     ['optimize-plan', 'build', ID]):
            fresh_control()
            self.assertEqual(self.ctl(act(*argv)), 200, self.out)
            self.assertEqual(self.ran(), argv)
        fresh_control()
        for argv in (['testaction', 'optimize', '../x'], ['testaction', 'optimize', *files],
                     ['testaction', 'optimize-bulk', *files, 'extra'], ['optimize-plan', 'build', 'x'],
                     ['optimize-plan', 'keep', ID]):
            self.assertEqual((self.ctl(act(*argv)), calls()), (400, ''), argv)

    def test_debug_forwards_both_writable_clis_and_rejects_a_fourth(self):
        args = ['debug', 'tests/x.test.sh', 'one', 'antigravity:neon:high', 'opencode:vendor/model:medium', 'codex:m:low']
        self.assertEqual(self.ctl(act('testaction', *args)), 200, self.out)
        self.assertEqual(self.ran(), ['testaction', *args])
        fresh_control()
        self.assertEqual((self.ctl(act('testaction', *args, 'claude:m:low')), calls()), (400, ''))

    def test_accepted_payloads_reach_their_command(self):
        # Bug it catches: a pattern scan action refused as no action (400), sent as another command, or with its
        # arguments split or joined (an edited body of two lines must reach the host as one argument). The boundary
        # values pass: an --area of 200 characters, a --diff of 120, a --why of 300, --since 1d and 3650d, and codex's
        # effort minimal (claude's list has none: the refused cases).
        cases = (
            (act('pattern-scan', '--continue', ID), ['testaction', 'pattern-scan', '--continue', ID]),
            (act('pattern-scan-file', ID, '--cards', '1,2', '--queue'), ['pattern-scan', 'file', ID, '--cards', '1,2', '--queue']),
            (act('ssot-audit', '--continue', ID), ['testaction', 'ssot-audit', '--continue', ID]),
            (act('deadcode-audit', '--retry', ID, '--model', 'antigravity:gemini-helium-medium:medium',
                 'orphan-module:0123456789abcdef', 'test-only-symbol:0123456789abcdef'),
             ['testaction', 'deadcode-audit', '--retry', ID, '--model', 'antigravity:gemini-helium-medium:medium',
              'orphan-module:0123456789abcdef', 'test-only-symbol:0123456789abcdef']),
            (act('pattern-scan'), ['testaction', 'pattern-scan']),
            (act('pattern-scan', 'stop', ID), ['testaction', 'pattern-scan', 'stop', ID]),
            (act('pattern-scan', '--since', '30d', '--area', 'conveyor/lib', '--diffs', 'hotspots', '--model', 'claude:claude-opus-5-5:high'),
             ['testaction', 'pattern-scan', '--since', '30d', '--area', 'conveyor/lib', '--diffs', 'hotspots', '--model', 'claude:claude-opus-5-5:high']),
            (act('pattern-scan', '--diff', 'main~3..main^', '--model', 'opencode:openrouter/vendor/model-1:free:low'),
             ['testaction', 'pattern-scan', '--diff', 'main~3..main^', '--model', 'opencode:openrouter/vendor/model-1:free:low']),
            (act('pattern-scan', '--since', 'v1.2.0', '--area', 'a' * 200), ['testaction', 'pattern-scan', '--since', 'v1.2.0', '--area', 'a' * 200]),
            (act('pattern-scan', '--diff', 'f' * 120), ['testaction', 'pattern-scan', '--diff', 'f' * 120]),
            (act('pattern-scan', '--since', '1d', '--model', 'codex:gpt-6.1-sol:minimal'), ['testaction', 'pattern-scan', '--since', '1d', '--model', 'codex:gpt-6.1-sol:minimal']),
            (act('pattern-scan', '--since', '3650d', '--area', 'conveyor/lib/'), ['testaction', 'pattern-scan', '--since', '3650d', '--area', 'conveyor/lib/']),
            # --source: each value the host takes (patternscan()), and both with --diff, which the host allows.
            (act('pattern-scan', '--source', 'commits'), ['testaction', 'pattern-scan', '--source', 'commits']),
            (act('pattern-scan', '--source', 'selfheals', '--since', '30d'), ['testaction', 'pattern-scan', '--source', 'selfheals', '--since', '30d']),
            (act('pattern-scan', '--diff', 'main~3..main', '--source', 'both'), ['testaction', 'pattern-scan', '--diff', 'main~3..main', '--source', 'both']),
            (act('pattern-scan-file', ID), ['pattern-scan', 'file', ID]),
            (act('pattern-scan-file', ID, '--cards', '1,3', '--edit', '3', 'A title', 'Line one\nLine two'),
             ['pattern-scan', 'file', ID, '--cards', '1,3', '--edit', '3', 'A title', 'Line one\nLine two']),
            (act('pattern-scan-dismiss', ID, 'lock-order', '--why', WHY), ['pattern-scan', 'dismiss', ID, 'lock-order', '--why', WHY]),
            (act('pattern-scan-dismiss', ID, 'p1', '--why', 'w' * 300), ['pattern-scan', 'dismiss', ID, 'p1', '--why', 'w' * 300]))
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran(), calls().split(' ', 1)[0]), (200, want, f'CONVEYOR_MAIN={HM}'),
                                 f'pattern_scan_accepted: POST /control {body} answered {self.out!r}')

    def test_rejected_payloads_run_nothing(self):
        # Bug it catches: a value the host refuses sent to it (a 409 in place of the 400): a --diff read as a flag of
        # git (leading -, a side from -), holding a character of the shell, a ... range or a range with an empty side;
        # an --area that leaves the checkout (.., ., /, -) or has an empty part; a --model of no CLI, model or effort,
        # or an effort its CLI does not take (claude:...:minimal); a --since of 0 days or over 3650; a --why over 300
        # characters or of more than one line; a value one past each limit; a flag given twice or unknown; and each
        # other shape of the three actions.
        bad = [('--diff', d) for d in ('-oHEAD', '--output=/tmp/x', 'main..main;id', 'a b', '$(id)', '', 'f' * 121, 'HEAD...HEAD',
                                       'HEAD..', '..HEAD', 'a..b..c', 'HEAD..-x')]
        bad += [('--area', a) for a in ('..', '../etc', 'conveyor/../../etc', '/etc', '-x', 'a b', '', 'a' * 201, '.', 'a/./b', './a', 'a//b')]
        bad += [('--model', m) for m in ('claude:opus', 'gemini:m:high', 'claude:m:ultra', 'claude::high', 'claude:-x:high', 'claude:m:high;id',
                                         'claude:claude-opus-5-5:minimal', 'codex:gpt-6.1-sol:max', 'antigravity:gem-1:minimal')]
        bad += [('--since', s) for s in ('-1', 'a..b', '', 's' * 121, '0d', '00d', '3651d', '10000d')] + [('--diffs', 'some')]
        # --source: any value but commits, selfheals or both (the host's exit 2), its case or spacing changed included.
        bad += [('--source', s) for s in ('', 'all', 'Commits', 'selfheal', 'both ', 'commits,selfheals', '-x', 'both;id')]
        retry = ('deadcode-audit', '--retry', ID, '--model', 'claude:m:low')
        bodies = [act('pattern-scan', k, v) for k, v in bad] + [
            act(*retry), act(*retry, 'duplicate-helper:0123456789abcdef'),
            act(*retry, 'orphan-module:0123456789abcdef', 'orphan-module:0123456789abcdef'),
            act('pattern-scan', '--area'), act('pattern-scan', '--area', 'a', '--area', 'b'), act('pattern-scan', '--source', 'commits', '--source', 'both'),act('pattern-scan', '--output', 'x'),
            act('pattern-scan', '--source'),  # --source with its value missing, not only an empty one
            act('pattern-scan', '--since', 'all', '--diff', 'main'), act('pattern-scan', 'stop'), act('pattern-scan', 'stop', 'nope'),
            act('pattern-scan', 'stop', ID, 'x'), act('pattern-scan-file'), act('pattern-scan-file', 'nope'),
            act('pattern-scan-file', ID, '--cards', '0'), act('pattern-scan-file', ID, '--edit', '2', 'A title'),
            act('pattern-scan-dismiss', ID, 'p1', '--why', 'w' * 301), act('pattern-scan-dismiss', ID, 'p1', '--why', ''),
            act('pattern-scan-dismiss', ID, 'p1', '--why', ' lead'), act('pattern-scan-dismiss', ID, 'p1', '--why', 'two\nlines'),
            act('pattern-scan-dismiss', ID, 'p1', '--why', 'a\x1bb'), act('pattern-scan-dismiss', ID, 'Bad_ID', '--why', WHY),
            act('pattern-scan-dismiss', ID, '-p1', '--why', WHY), act('pattern-scan-dismiss', ID, 'p1', '--reason', WHY),
            act('pattern-scan-dismiss', ID, 'p1'), act('pattern-scan-dismiss', 'nope', 'p1', '--why', WHY), act('pattern-scanx')]
        for b in bodies:
            with self.subTest(body=b):
                fresh_control()
                self.assertEqual((self.ctl(b), calls()), (400, ''), f'pattern_scan_refused: POST /control {b} answered {self.out!r}')

    def test_refused_area_says_the_rule_it_breaks(self):
        # Bug it catches: the 400 of an --area said only "no empty, . or .. part", so src/foo..bar, a//b and a+b, which
        # meet that, got advice that did not say what to fix. Each refusal now names the rule the value breaks.
        for v, rule in (('src/foo..bar', '.. or // anywhere'), ('a//b', '.. or // anywhere'), ('a+b', 'letters, digits and _ . / -')):
            with self.subTest(area=v):
                fresh_control()
                self.ctl(act('pattern-scan', '--area', v))
                self.assertEqual((self.out.status, rule in self.out.text, calls()), (400, True, ''), f'POST /control pattern-scan --area {v!r} answered {self.out!r}')

    def test_file_of_long_edits_is_taken_whole(self):
        # Bug it catches: a request within the Board's limits (at most 15 cards, a title of 200 characters and a text
        # of 2,500 each) refused: as a 413 when held to MAX_CONTROL_BODY (four ASCII texts of 2,200) or to SUITE_FILE_BODY
        # (five texts of 2,180 three-byte characters and a Done-when item, over 32,768 bytes), or failed to start on the
        # host when its texts went in the bash -c command (15 texts of 2,500 quotes, over 128 KiB once quoted). Each
        # request must reach the host whole, every argument as sent, so that the host checks every edit before it files one.
        def edits(ns, title, text):
            return [x for n in ns for x in ('--edit', str(n), title(n), text(n))]
        all15 = range(1, 16)
        cases = (('four ASCII', range(1, 5), lambda n: f'Title {n}', lambda n: 'b' * 2200),
                 ('five three-byte', range(1, 6), lambda n: f'Card {n}', lambda n: '€' * 2180 + f'\n## Done when\n- card {n} ok'),
                 ('fifteen at the limits', all15, lambda n: '€' * 200, lambda n: '€' * 2500),
                 ('fifteen of quotes', all15, lambda n: f'Card {n}', lambda n: "'" * 2500))
        for what, ns, title, text in cases:
            with self.subTest(what=what):
                args = [ID, '--cards', ','.join(map(str, ns)), *edits(ns, title, text)]
                fresh_control()
                self.assertEqual((self.ctl(act('pattern-scan-file', *args)), self.ran()), (200, ['pattern-scan', 'file', *args]),
                                 f'pattern_scan_file_whole: POST /control pattern-scan-file, {what}, answered {self.out!r}')

    def test_file_over_its_limit_is_refused(self):
        # Bug it catches: no limit on a pattern scan's filing (any size read and sent to the host): one byte past
        # PS_FILE_BODY is a 413, and nothing runs.
        body = act('pattern-scan-file', ID, '--edit', '1', 'T', 'x')
        pad = dh.ds.PS_FILE_BODY + 1 - len(json.dumps(body, separators=(',', ':')).encode())
        body['args'][-1] = 'x' * (1 + pad)
        fresh_control()
        self.assertEqual((self.ctl(body), calls()), (413, ''), f'pattern_scan_file_over: POST /control of {dh.ds.PS_FILE_BODY + 1} bytes answered {self.out!r}')

    def test_file_limit_follows_its_sources(self):
        # Bug it catches: PS_FILE_BODY kept its own copies of the request limit and the editor's title limit, so a
        # change of PSFILEMAX (lib/patternscan.sh) or of TITLE_MAX (panels/tests.js) left the Board refusing a File
        # press within the new limits as a 413. Checks both readers (valid and refused shapes) and that ps_file_body()
        # actually computes PS_FILE_BODY from cards and TEST_ISSUE_TITLE rather than hardcoded literals.
        self.assertEqual(dh.ds.PS_MAX_CARDS, dh.ds.lib_max(dh.ROOT, 'patternscan.sh', 'PSFILEMAX'))
        self.assertEqual(dh.ds.TEST_ISSUE_TITLE, dh.ds.tests_title_max(dh.ROOT))
        self.assertEqual(dh.ds.PS_FILE_BODY,
                         dh.ds.PS_MAX_CARDS * (dh.ds.TEST_ISSUE_TITLE + dh.ds.TEST_ISSUE_BODY) * 3 + dh.ds.MAX_CONTROL_BODY)
        self.assertEqual(dh.ds.ps_file_body(None), dh.ds.MAX_TEST_LIST_BODY)
        with tempfile.TemporaryDirectory() as d:
            ps = os.path.join(d, 'conveyor', 'lib', 'patternscan.sh')
            dh.write(ps, 'PSFILEMAX=7\n')
            self.assertEqual(dh.ds.lib_max(d, 'patternscan.sh', 'PSFILEMAX'), 7)
            p = os.path.join(d, '.claude', 'dashboard', 'panels', 'tests.js')
            dh.write(p, 'const SAID_MAX = 300, TITLE_MAX = 350, BODY_MAX = 2500; // limit\n')
            self.assertEqual(dh.ds.tests_title_max(d), 350)
            for text, said in (('const X = 1;\n', p), ('const TITLE_MAX = 200;\nconst TITLE_MAX = 300;\n', 'lines [1, 2]'),
                               ('const TITLE_MAX = 0;\n', f'{p}:1'), ('// ok\nconst TITLE_MAX = 100 + 100;\n', f'{p}:2'),
                               ('const TITLE_MAX = 10000;\n', f'{p}:1')):
                with self.subTest(text=text):
                    dh.write(p, text)
                    with self.assertRaises(ValueError, msg=f'tests_title_max_refuses: tests.js {text!r} was read') as e:
                        dh.ds.tests_title_max(d)
                    self.assertIn(said, str(e.exception))
        old = dh.ds.TEST_ISSUE_TITLE
        try:
            dh.ds.TEST_ISSUE_TITLE = 350
            self.assertEqual(dh.ds.ps_file_body(7), 7 * (350 + dh.ds.TEST_ISSUE_BODY) * 3 + dh.ds.MAX_CONTROL_BODY,
                             'ps_file_body must read TEST_ISSUE_TITLE and cards, not hardcoded literals')
        finally:
            dh.ds.TEST_ISSUE_TITLE = old

    def test_member_refused(self):
        # Bug it catches: a member who starts a Tests seat session, files cards or dismisses a pattern; the suite plan's
        # admin check (403) holds for each pattern scan action, before the host is asked.
        self.assertIsNone(dh.cli_add('quinn', PW), 'pattern_scan_member: quinn could not be added')
        member = dh.login(trust=True, label='member', user='quinn')[1]
        for b in (act('pattern-scan'), act('pattern-scan', 'stop', ID), act('pattern-scan-file', ID),
                  act('pattern-scan-dismiss', ID, 'p1', '--why', WHY)):
            with self.subTest(body=b):
                fresh_control()
                self.assertEqual((self.ctl(b, member), calls()), (403, ''), f'pattern_scan_member_refused: POST /control {b} answered {self.out!r}')
                self.assertIn('only an admin', self.out.text, f'pattern_scan_member_refused: {b}')

    def test_diff_scan_dismiss_and_keep(self):
        # Bug it catches: the Diff Scan's Dismiss or Keep refused as no action (400), sent as another command or with
        # its arguments changed, or a member refused (they are any Board user's, as Release is); and a value the host
        # refuses sent to it: a reason empty, over 200 characters, of two lines or with spaces at an end, a line that
        # is not a whole number from 1, a file or pattern id read as a flag, or a shape of another action. Review of
        # #3054 (F2, F5; review E1): a Dismiss or Keep with no --sha and --base of the scan the Board drew, which the
        # host then applied to whatever line a newer scan (of another commit, or from another tag) has at that file and line.
        self.assertIsNone(dh.cli_add('quinn', PW), 'diff_scan_member: quinn could not be added')
        member = dh.login(trust=True, label='member', user='quinn')[1]
        sha = ('--sha', 'c' * 40, '--base', 'v1.0.0')
        for body, want, jar in ((act('release-scan-dismiss', 'test-sleep', 'conveyor/tests/a.test.sh', '12', '--why', 'w' * 200, *sha),
                                 ['release-scan', 'dismiss', 'test-sleep', 'conveyor/tests/a.test.sh', '12', '--why', 'w' * 200, *sha], None),
                                (act('release-scan-keep', 'raw-realpath', 'bin/x.sh', '3', *sha), ['release-scan', 'keep', 'raw-realpath', 'bin/x.sh', '3', *sha], None),
                                (act('release-scan-dismiss', 'test-sleep', 'a.sh', '1', '--why', WHY, *sha), ['release-scan', 'dismiss', 'test-sleep', 'a.sh', '1', '--why', WHY, *sha], member)):
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body, jar), self.ran(), calls().split(' ', 1)[0]), (200, want, f'CONVEYOR_MAIN={HM}'),
                                 f'diff_scan_accepted: POST /control {body} answered {self.out!r}')
        # Review E2: each refused body but those of a missing or bad --sha or --base carries a good scan (sha), so its
        # one bad value is what the server must refuse: none is refused for its argument count alone.
        f, c = 'a.test.sh', 'c' * 40
        for b in (act('release-scan-dismiss', 'test-sleep', f, '2', '--why', '', *sha), act('release-scan-dismiss', 'test-sleep', f, '2', '--why', 'w' * 201, *sha),
                  act('release-scan-dismiss', 'test-sleep', f, '2', '--why', 'two\nlines', *sha), act('release-scan-dismiss', 'test-sleep', f, '2', '--why', ' lead', *sha),
                  act('release-scan-dismiss', 'test-sleep', f, '2', *sha), act('release-scan-dismiss', 'test-sleep', f, '2', '--reason', WHY, *sha),
                  act('release-scan-dismiss', 'test-sleep', f, '0', '--why', WHY, *sha), act('release-scan-dismiss', 'test-sleep', f, '2x', '--why', WHY, *sha),
                  act('release-scan-dismiss', '-x', f, '2', '--why', WHY, *sha), act('release-scan-dismiss', 'test-sleep', '-f', '2', '--why', WHY, *sha),
                  act('release-scan-keep', 'test-sleep', f, *sha), act('release-scan-keep', 'test-sleep', f, '2', '--why', WHY, *sha),
                  act('release-scan-keep', '-x', f, '2', *sha), act('release-scan-keep', 'test-sleep', '-f', '2', *sha),
                  act('release-scan-keep', 'test-sleep', f, '0', *sha), act('release-scan-open'),
                  act('release-scan-dismiss', 'test-sleep', f, '2', '--why', WHY), act('release-scan-keep', 'test-sleep', f, '2'),
                  act('release-scan-dismiss', 'test-sleep', f, '2', '--why', WHY, '--sha', c), act('release-scan-keep', 'test-sleep', f, '2', '--sha', c),
                  act('release-scan-dismiss', 'test-sleep', f, '2', '--why', WHY, '--sha', 'c' * 12, '--base', 'v1.0.0'),
                  act('release-scan-keep', 'test-sleep', f, '2', '--sha', '-x', '--base', 'v1.0.0'),
                  act('release-scan-keep', 'test-sleep', f, '2', '--sha', c, '--base', '-x'), act('release-scan-keep', 'test-sleep', f, '2', '--sha', c, '--base', 'main'),
                  act('release-scan-keep', 'test-sleep', f, '2', '--at', c, '--base', 'v1.0.0'), act('release-scan-keep', 'test-sleep', f, '2', '--sha', c, '--tag', 'v1.0.0')):
            with self.subTest(body=b):
                fresh_control()
                self.assertEqual((self.ctl(b), calls()), (400, ''), f'diff_scan_refused: POST /control {b} answered {self.out!r}')

    def test_diff_scan_file(self):
        # Bug it catches: the Diff Scan's File a fix card refused as no action (400), so the Board's button files nothing,
        # sent as another command or with its warnings changed, or a member refused (any Board user's, as Dismiss is);
        # and a value the host refuses sent to it: no warning, over 20, one with no line, a line of 0, a file or pattern
        # id read as a flag, or one with a colon too many.
        self.assertIsNone(dh.cli_add('quinn', PW), 'diff_scan_file_member: quinn could not be added')
        member = dh.login(trust=True, label='member', user='quinn')[1]
        two = ['test-sleep:conveyor/tests/a.test.sh:12', 'raw-realpath:bin/x.sh:3']
        for body, want, jar in ((act('release-scan-file', *two), ['release-scan', 'file', *two], None),
                                (act('release-scan-file', *[f'p{i}:a.sh:{i + 1}' for i in range(20)]), ['release-scan', 'file', *[f'p{i}:a.sh:{i + 1}' for i in range(20)]], member)):
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body, jar), self.ran(), calls().split(' ', 1)[0]), (200, want, f'CONVEYOR_MAIN={HM}'),
                                 f'diff_scan_file_accepted: POST /control {body} answered {self.out!r}')
        for b in (act('release-scan-file'), act('release-scan-file', *[f'p{i}:a.sh:{i + 1}' for i in range(21)]),
                  act('release-scan-file', 'test-sleep:a.sh'), act('release-scan-file', 'test-sleep:a.sh:0'),
                  act('release-scan-file', '-x:a.sh:2'), act('release-scan-file', 'test-sleep:-f:2'),
                  act('release-scan-file', 'test-sleep:a:b.sh:2'), act('release-scan-file', 'test-sleep:a.sh:2x')):
            with self.subTest(body=b):
                fresh_control()
                self.assertEqual((self.ctl(b), calls()), (400, ''), f'diff_scan_file_refused: POST /control {b} answered {self.out!r}')

    def test_diff_scan_file_answer_is_whole(self):
        # Bug it catches: the Board answered a filing with the command's last line alone, so when the new card was held
        # (healsholdnow() prints its hold line last) the receipt lost the filed line and the warnings it left out.
        filed = 'conveyor: release-scan: filed 41 with 1 warning; already in a card, so left out: p1:a.sh:2'
        held = 'conveyor: #41 is held, as a warning names a pipeline file: release it (conveyor.sh control release 41) once the owner says yes'
        stub = os.path.join(HM, 'conveyor', 'conveyor.sh')
        self.addCleanup(dh.control_setup)  # puts back the shared conveyor.sh stub
        # stub: the host's release-scan file, printing its filed line, then the hold line, as rsfile() and healsholdnow() do.
        dh.write(stub, f"#!/usr/bin/env bash\nprintf '%s\\n' {shlex.quote(filed)} {shlex.quote(held)}\n", 0o755)
        fresh_control()
        self.assertEqual((self.ctl(act('release-scan-file', 'p1:a.sh:2', 'p2:b.sh:3')), self.out.text.strip()), (200, f'{filed}\n{held}'),
                         f'diff_scan_file_whole: POST /control release-scan-file answered {self.out!r}')

    def test_diff_scan_file_limit_is_relscans(self):
        # Bug it catches (review E4): the server kept its own copy of the diff scan's limit, so a change of RELSCANMAX in
        # lib/relscan.sh left the Board refusing (or passing) another count: the limit is read from relscan.sh, a shape
        # it cannot read is a ValueError naming the file, and a release folder with no relscan.sh has none here.
        self.assertEqual(dh.ds.RS_FILE_MAX, dh.ds.relscan_max(dh.ds.PLUGIN_ROOT), 'relscan_max: the server\'s limit is not relscan.sh\'s')
        with tempfile.TemporaryDirectory() as d:
            self.assertIsNone(dh.ds.relscan_max(d), 'relscan_max: a release folder with no relscan.sh has a limit')
            p = os.path.join(d, 'conveyor', 'lib', 'relscan.sh')
            dh.write(p, 'RELSCANSECS=15 RELSCANMAX=7 RELSCANKEEP=500\n')
            self.assertEqual(dh.ds.relscan_max(d), 7, 'relscan_max: RELSCANMAX of relscan.sh was not read')
            for text in ('X=1\n', 'RELSCANMAX=7\nRELSCANMAX=8\n', 'RELSCANMAX=$N\n'):
                with self.subTest(text=text):
                    dh.write(p, text)
                    with self.assertRaises(ValueError, msg=f'relscan_max_refuses: relscan.sh {text!r} was read') as e:
                        dh.ds.relscan_max(d)
                    self.assertIn(p, str(e.exception))

    def test_efforts_reader_takes_one_shape(self):
        # Bug it catches: the --model check built from a missing, malformed, or schema-invalid efforts.json (each CLI's
        # efforts lost, so every effort passes or none does) in silence: each bad input raises ValueError naming path.
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, 'efforts.json')
            with self.assertRaises(ValueError, msg='missing efforts.json must raise ValueError') as e:
                dh.ds.cli_efforts(p)
            self.assertIn(p, str(e.exception))
            dh.write(p, '{"claude":["low","high"],"codex":["minimal"]}\n')
            self.assertEqual(dh.ds.cli_efforts(p), {'claude': frozenset({'low', 'high'}), 'codex': frozenset({'minimal'})},
                             'efforts_reader: valid efforts.json maps each CLI to its efforts')
            for text in ('', '{nope}', '{"claude":"low"}', '{}', '{"claude":[]}', '{"claude":["low",3]}',
                         '["low"]', '{"":["low"]}', '{"claude":[""]}'):
                with self.subTest(text=text):
                    dh.write(p, text)
                    with self.assertRaises(ValueError, msg=f'efforts_reader_refuses: efforts.json {text!r} was read') as e:
                        dh.ds.cli_efforts(p)
                    self.assertIn(p, str(e.exception), f'efforts_reader_names_path: efforts.json {text!r}')

    def test_release_folder_loads_bundled_efforts_and_fails_closed(self):
        # Bug it catches: a standalone Board install (no paths.sh) silently falling back to guessed efforts when
        # conveyor/lib/efforts.json is missing, or failing to load when efforts.json is bundled without paths.sh.
        with tempfile.TemporaryDirectory() as d:
            scripts = os.path.join(d, '.claude', 'scripts')
            panels = os.path.join(d, '.claude', 'dashboard', 'panels')
            os.makedirs(scripts)
            os.makedirs(panels)
            for name in os.listdir(dh.SCRIPTS):
                if (name.startswith('dashboard_server') and name.endswith('.py')) or name in ('dashboard_hostcache.py', 'dashboard_clis.py'):
                    shutil.copy(os.path.join(dh.SCRIPTS, name), scripts)
            shutil.copy(os.path.join(dh.VIEW, 'panels', 'tests.js'), panels)
            with mock.patch.dict(sys.modules), mock.patch.object(sys, 'path', [scripts, *sys.path]):
                for mod_name in [n for n in list(sys.modules) if n.startswith('dashboard_server') or n in ('dashboard_hostcache', 'dashboard_clis')]:
                    del sys.modules[mod_name]
                spec = importlib.util.spec_from_file_location('dashboard_server_release_missing', os.path.join(scripts, 'dashboard_server.py'))
                rel_missing = importlib.util.module_from_spec(spec)
                sys.modules[spec.name] = rel_missing
                with self.assertRaises(ValueError, msg='standalone Board without efforts.json must fail closed') as e:
                    spec.loader.exec_module(rel_missing)
                self.assertIn(os.path.join(d, 'conveyor', 'lib', 'efforts.json'), str(e.exception))
                eff = os.path.join(d, 'conveyor', 'lib', 'efforts.json')
                dh.write(eff, '{"claude":["high"],"codex":["minimal"]}\n')
                for mod_name in [n for n in list(sys.modules) if n.startswith('dashboard_server') or n in ('dashboard_hostcache', 'dashboard_clis')]:
                    del sys.modules[mod_name]
                spec = importlib.util.spec_from_file_location('dashboard_server_release', os.path.join(scripts, 'dashboard_server.py'))
                rel = importlib.util.module_from_spec(spec)
                sys.modules[spec.name] = rel
                spec.loader.exec_module(rel)
            self.assertEqual(rel.PLUGIN_ROOT, d, 'standalone Board copy did not resolve PLUGIN_ROOT')
            for m in ('claude:claude-opus-5-5:high', 'codex:gpt-6.1-sol:minimal'):
                self.assertTrue(rel.pattern_scan_model_ok(m), f'standalone Board refused bundled effort for {m}')
            for m in ('claude:claude-opus-5-5:low', 'gemini:m:high', 'claude:m:ultra', 'claude::high'):
                self.assertFalse(rel.pattern_scan_model_ok(m), f'standalone Board passed disallowed effort/CLI for {m}')
            self.assertEqual(dh.ds.plugin_efforts(d), {'claude': frozenset({'high'}), 'codex': frozenset({'minimal'})})

    def test_filing_works_without_mapfile_and_with_separate_record(self):
        # Bug it catches (#3791): suite_plan_script ran `mapfile -d "" -t a` in the outer SSH bash before
        # conveyor.sh could call p_path && p_bash 5.1, failing with exit 127 on macOS /bin/bash 3.2, and must source
        # portable.sh from main (not home) when record != main. Also checks truncated stdin fails non-zero.
        with tempfile.TemporaryDirectory() as d:
            sysdir, brewbin, home = (os.path.join(d, x) for x in ('sys', 'bin', 'record'))
            os.makedirs(sysdir)
            os.makedirs(brewbin)
            os.makedirs(home)
            for tool in ('bash', 'dirname', 'env', 'printf', 'cat'):
                os.symlink(shutil.which(tool), os.path.join(sysdir, tool))
            dh.write(os.path.join(sysdir, 'uname'), '#!/bin/sh\necho Darwin\n', 0o755)
            dh.write(os.path.join(sysdir, 'gtimeout'), '#!/bin/sh\nexit 0\n', 0o755)
            dh.write(os.path.join(brewbin, 'jq'), '#!/bin/sh\necho brew-jq\n', 0o755)
            # stub: records cwd, Foreman marks, PATH lookup for jq, and NUL-delimited argv without touching GitHub.
            conv = os.path.join(HM, 'conveyor', 'conveyor.sh')
            orig_conv = dh.read(conv)
            self.addCleanup(dh.write, conv, orig_conv, 0o755)
            dh.write(conv, r'''#!/usr/bin/env bash
pwd > "$OUT/cwd"
printf '%s:%s\n' "${CONVEYOR_FOREMAN-unset}" "${CLAUDE_CODE_SESSION_ID-unset}" > "$OUT/marks"
command -v jq > "$OUT/jq" || exit 127
printf '%s\0' "$@" > "$OUT/argv"
''', 0o755)
            dh.host_file([{'repo': 'sample', 'main': home, 'ledger': dh.L}])
            self.addCleanup(dh.host_file, [{'repo': 'sample', 'main': HM, 'ledger': dh.L}])
            conv_cmd = f'CONVEYOR_MAIN={shlex.quote(home)} bash {shlex.quote(conv)}'
            args = [ID, '--cards', '1,2', '--edit', '1', "It's € title", 'Line one\nLine two\n\\keep']
            out = os.path.join(d, 'out')
            os.makedirs(out)
            env = {'PATH': sysdir, 'OUT': out}
            for action, want_cmd in (('suite-plan-file', 'suite-plan'), ('pattern-scan-file', 'pattern-scan'), ('ssot-file', 'ssot-audit')):
                with self.subTest(action=action):
                    script = dh.ds.suite_plan_script(action, args, conv_cmd, home, HM)
                    # Simulate macOS /bin/bash 3.2 (no mapfile/readarray builtins) and minimal SSH PATH.
                    run = subprocess.run([os.path.join(sysdir, 'bash'), '-c', 'enable -n mapfile readarray; ' + script],
                                         input=dh.ds.file_stdin(action, args), text=True, capture_output=True, env=env, check=False)
                    self.assertEqual(run.returncode, 0, f'{action} failed: {run.stderr}')
                    self.assertEqual(dh.read(os.path.join(out, 'cwd')).strip(), home)
                    self.assertEqual(dh.read(os.path.join(out, 'marks')).strip(), ':')
                    self.assertEqual(dh.read(os.path.join(out, 'jq')).strip(), os.path.join(brewbin, 'jq'))
                    self.assertEqual(dh.read(os.path.join(out, 'argv')).split('\0')[:-1], [want_cmd, 'file', *args])
            # Truncated stdin (missing trailing NUL) must fail rather than dropping the last argument.
            script = dh.ds.suite_plan_script('ssot-file', args, conv_cmd, home, HM)
            bad = subprocess.run([os.path.join(sysdir, 'bash'), '-c', 'enable -n mapfile readarray; ' + script],
                                 input=dh.ds.file_stdin('ssot-file', args)[:-1], text=True, capture_output=True, env=env, check=False)
            self.assertNotEqual(bad.returncode, 0, 'truncated stdin should fail')

    def test_deadcode_audit_actions(self):
        # Bug it catches: deadcode-audit missing from CODE_AUDITS or mapped to the wrong CLI command or pair-ID regex.
        pid = 'test-only-symbol:' + 'a' * 16
        cases = (
            (act('deadcode-audit'), ['testaction', 'deadcode-audit']),
            (act('deadcode-audit', '--area', 'src'), ['testaction', 'deadcode-audit', '--area', 'src']),
            (act('deadcode-audit-stop', ID), ['testaction', 'deadcode-audit', 'stop', ID]),
            (act('deadcode-file', ID, '--cards', '1', '--prio', 'P2', '--held'), ['deadcode-audit', 'file', ID, '--cards', '1', '--prio', 'P2', '--held']),
            (act('deadcode-file', ID, '--cards', '2', '--prio', 'P3', '--queue'), ['deadcode-audit', 'file', ID, '--cards', '2', '--prio', 'P3', '--queue']),
            (act('deadcode-dismiss', pid, '--why', WHY), ['deadcode-audit', 'dismiss', pid, '--why', WHY]),
            (act('deadcode-restore', pid), ['deadcode-audit', 'restore', pid]),
        )
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran()), (200, want), f'deadcode_accepted: {body} -> {self.out!r}')
        for bad in (
            act('deadcode-dismiss', 'swallowed-error:' + 'a' * 16, '--why', WHY),
            act('deadcode-restore', 'orphan-module:short'),
        ):
            with self.subTest(bad=bad):
                fresh_control()
                self.assertEqual((self.ctl(bad), calls()), (400, ''), f'deadcode_refused: {bad} -> {self.out!r}')

    def test_contract_audit_actions(self):
        # Bug it catches: contract-audit missing from CODE_AUDITS or mapped to the wrong CLI command or pair-ID regex.
        pid = 'route-drift:' + 'a' * 16
        cases = (
            (act('contract-audit'), ['testaction', 'contract-audit']),
            (act('contract-audit', '--area', 'src'), ['testaction', 'contract-audit', '--area', 'src']),
            (act('contract-audit-stop', ID), ['testaction', 'contract-audit', 'stop', ID]),
            (act('contract-file', ID, '--cards', '1', '--prio', 'P1', '--held'), ['contract-audit', 'file', ID, '--cards', '1', '--prio', 'P1', '--held']),
            (act('contract-file', ID, '--cards', '2', '--prio', 'P2', '--queue'), ['contract-audit', 'file', ID, '--cards', '2', '--prio', 'P2', '--queue']),
            (act('contract-dismiss', pid, '--why', WHY), ['contract-audit', 'dismiss', pid, '--why', WHY]),
            (act('contract-restore', pid), ['contract-audit', 'restore', pid]),
        )
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran()), (200, want), f'contract_accepted: {body} -> {self.out!r}')
        for bad in (
            act('contract-dismiss', 'swallowed-error:' + 'a' * 16, '--why', WHY),
            act('contract-restore', 'env-name-drift:short'),
        ):
            with self.subTest(bad=bad):
                fresh_control()
                self.assertEqual((self.ctl(bad), calls()), (400, ''), f'contract_refused: {bad} -> {self.out!r}')

    def test_security_audit_actions(self):
        # Bug it catches: security-audit missing from CODE_AUDITS or mapped to the wrong CLI command or pair-ID regex.
        pid = 'authz-parity:' + 'a' * 16
        sec_pid = 'exposed-secret:' + 'b' * 16
        cases = (
            (act('security-audit'), ['testaction', 'security-audit']),
            (act('security-audit', '--area', 'app'), ['testaction', 'security-audit', '--area', 'app']),
            (act('security-audit-stop', ID), ['testaction', 'security-audit', 'stop', ID]),
            (act('security-file', ID, '--cards', '1', '--prio', 'P1', '--held'), ['security-audit', 'file', ID, '--cards', '1', '--prio', 'P1', '--held']),
            (act('security-file', ID, '--cards', '2', '--prio', 'P1', '--queue'), ['security-audit', 'file', ID, '--cards', '2', '--prio', 'P1', '--queue']),
            (act('security-dismiss', pid, '--why', WHY), ['security-audit', 'dismiss', pid, '--why', WHY]),
            (act('security-restore', sec_pid), ['security-audit', 'restore', sec_pid]),
        )
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran()), (200, want), f'security_accepted: {body} -> {self.out!r}')
        for bad in (
            act('security-dismiss', 'swallowed-error:' + 'a' * 16, '--why', WHY),
            act('security-restore', 'exposed-secret:short'),
        ):
            with self.subTest(bad=bad):
                fresh_control()
                self.assertEqual((self.ctl(bad), calls()), (400, ''), f'security_refused: {bad} -> {self.out!r}')

    def test_leak_audit_actions(self):
        # Bug it catches: leak-audit missing from CODE_AUDITS or mapped to the wrong CLI command or pair-ID regex.
        prefixes = ('undisposed-listener', 'unreleased-handle', 'unreaped-child-temp', 'unbounded-growth')
        pid = f'{prefixes[0]}:' + 'a' * 16
        cases = [
            (act('leak-audit'), ['testaction', 'leak-audit']),
            (act('leak-audit', '--area', 'app'), ['testaction', 'leak-audit', '--area', 'app']),
            (act('leak-audit-stop', ID), ['testaction', 'leak-audit', 'stop', ID]),
            (act('leak-file', ID, '--cards', '1', '--prio', 'P1', '--held'), ['leak-audit', 'file', ID, '--cards', '1', '--prio', 'P1', '--held']),
            (act('leak-file', ID, '--cards', '2', '--prio', 'P2', '--queue'), ['leak-audit', 'file', ID, '--cards', '2', '--prio', 'P2', '--queue']),
        ]
        for idx, prefix in enumerate(prefixes):
            det_pid = f'{prefix}:' + f'{idx + 1:x}' * 16
            cases.append((act('leak-dismiss', det_pid, '--why', WHY), ['leak-audit', 'dismiss', det_pid, '--why', WHY]))
            cases.append((act('leak-restore', det_pid), ['leak-audit', 'restore', det_pid]))
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran()), (200, want), f'leak_accepted: {body} -> {self.out!r}')
        for bad in (
            act('leak-dismiss', 'swallowed-error:' + 'a' * 16, '--why', WHY),
            act('leak-restore', pid[:len('undisposed-listener:') + 5]),
        ):
            with self.subTest(bad=bad):
                fresh_control()
                self.assertEqual((self.ctl(bad), calls()), (400, ''), f'leak_refused: {bad} -> {self.out!r}')

    def test_concurrency_audit_actions(self):
        # Bug it catches: concurrency-audit missing from CODE_AUDITS or mapped to the wrong CLI command or pair-ID regex.
        prefixes = ('missing-timeout', 'unsafe-write', 'blocking-lock', 'stale-async')
        pid = f'{prefixes[0]}:' + 'a' * 16
        cases = [
            (act('concurrency-audit'), ['testaction', 'concurrency-audit']),
            (act('concurrency-audit', '--area', 'app'), ['testaction', 'concurrency-audit', '--area', 'app']),
            (act('concurrency-audit-stop', ID), ['testaction', 'concurrency-audit', 'stop', ID]),
            (act('concurrency-file', ID, '--cards', '1', '--prio', 'P1', '--held'), ['concurrency-audit', 'file', ID, '--cards', '1', '--prio', 'P1', '--held']),
            (act('concurrency-file', ID, '--cards', '2', '--prio', 'P2', '--queue'), ['concurrency-audit', 'file', ID, '--cards', '2', '--prio', 'P2', '--queue']),
        ]
        for idx, prefix in enumerate(prefixes):
            det_pid = f'{prefix}:' + f'{idx + 1:x}' * 16
            cases.append((act('concurrency-dismiss', det_pid, '--why', WHY), ['concurrency-audit', 'dismiss', det_pid, '--why', WHY]))
            cases.append((act('concurrency-restore', det_pid), ['concurrency-audit', 'restore', det_pid]))
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran()), (200, want), f'concurrency_accepted: {body} -> {self.out!r}')
        for bad in (
            act('concurrency-dismiss', 'swallowed-error:' + 'a' * 16, '--why', WHY),
            act('concurrency-restore', pid[:len('missing-timeout:') + 5]),
        ):
            with self.subTest(bad=bad):
                fresh_control()
                self.assertEqual((self.ctl(bad), calls()), (400, ''), f'concurrency_refused: {bad} -> {self.out!r}')

    def test_perf_audit_actions(self):
        # Bug it catches: a detector of perf-audit missing from CODE_AUDITS, or a profile name or path taken from the Board,
        # or an --auto that spfileargs() refuses (a card not in --cards, no --prio, another audit) sent to the host.
        pids = [f'{prefix}:{n:x}' + 'a' * 15 for n, prefix in enumerate((
            'quadratic-lookup', 'growing-copy', 'db-n-plus-one', 'repeated-full-read', 'late-limit', 'process-fanout', 'eager-startup'))]
        cases = [
            (act('perf-audit', '--area', 'app'), ['testaction', 'perf-audit', '--area', 'app']),
            (act('perf-audit-stop', ID), ['testaction', 'perf-audit', 'stop', ID]),
            (act('perf-file', ID, '--cards', '1,2', '--batch', '--prio', 'P1', '--auto', '1', '--held'),
             ['perf-audit', 'file', ID, '--cards', '1,2', '--batch', '--prio', 'P1', '--auto', '1', '--held']),
            *((act('perf-dismiss', pid, '--why', WHY), ['perf-audit', 'dismiss', pid, '--why', WHY]) for pid in pids),
            (act('perf-restore', pids[0]), ['perf-audit', 'restore', pids[0]]),
        ]
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran()), (200, want), f'perf_accepted: {body} -> {self.out!r}')
        for bad in (
            act('perf-audit', '--profile', 'run.json'),
            act('perf-audit', '--profile', '/private/run.json'),
            act('perf-file', ID, '--cards', '1,2', '--prio', 'P1', '--auto', '/private/run.json'),
            act('perf-file', ID, '--cards', '1', '--prio', 'P1', '--auto', '2'),
            act('perf-file', ID, '--prio', 'P1', '--auto', '1'),
            act('perf-file', ID, '--cards', '1', '--auto', '1'),
            act('security-file', ID, '--cards', '1', '--prio', 'P1', '--auto', '1'),
            act('perf-restore', 'missing-timeout:' + 'a' * 16),
        ):
            with self.subTest(bad=bad):
                fresh_control()
                self.assertEqual((self.ctl(bad), calls()), (400, ''), f'perf_refused: {bad} -> {self.out!r}')

    def test_code_audit_fallbacks_and_control_audits_validation(self):
        # Bug it catches (#4680): AUDIT_FLAGS rejected 1-2 --fallback flags or colon-containing OpenCode default specs,
        # accepted >2 --fallback flags, or control-audits allowed malformed flags/scanners or non-admin writes.
        import dashboard_server_patterns as pat
        for action in ('ssot-audit', 'fallback-audit', 'guard-audit'):
            self.assertTrue(pat.pattern_scan_ok(action, ['--model', 'claude:claude-opus-5-6:medium',
                                                         '--fallback', 'codex:gpt-6.1-sol:medium',
                                                         '--fallback', 'opencode:ollama/deepseek-r1:32b:default']))
            self.assertFalse(pat.pattern_scan_ok(action, ['--model', 'claude:claude-opus-5-6:medium',
                                                          '--fallback', 'codex:gpt-6.1-sol:low',
                                                          '--fallback', 'codex:gpt-6.1-sol:medium',
                                                          '--fallback', 'codex:gpt-6.1-sol:high']))
            self.assertIn('at most 2', pat.pattern_scan_why(action, ['--fallback', 'codex:gpt-6.1-sol:low',
                                                                     '--fallback', 'codex:gpt-6.1-sol:medium',
                                                                     '--fallback', 'codex:gpt-6.1-sol:high']))
            self.assertFalse(pat.pattern_scan_ok(action, ['--fallback', 'claude:noeffort']))
        # control-audits accepts save (0..2 fallbacks) and --reset, rejects malformed/excess flags.
        self.assertTrue(pat.pattern_scan_ok('control-audits', ['ssot', '--model', 'opencode:ollama/deepseek-r1:32b:default',
                                                               '--fallback', 'codex:gpt-6.1-sol:medium']))
        self.assertTrue(pat.pattern_scan_ok('control-audits', ['default', '--reset']))
        for bad in (
            ['BAD', '--reset'],
            ['ssot'],
            ['ssot', '--reset', '--model', 'claude:claude-opus-5-6:medium'],
            ['ssot', '--fallback', 'codex:gpt-6.1-sol:medium'],
            ['ssot', '--model', 'claude:claude-opus-5-6:medium', '--model', 'codex:gpt-6.1-sol:medium'],
            ['ssot', '--model', 'claude:claude-opus-5-6:medium',
             '--fallback', 'codex:gpt-6.1-sol:low', '--fallback', 'codex:gpt-6.1-sol:medium', '--fallback', 'codex:gpt-6.1-sol:high'],
        ):
            self.assertFalse(pat.pattern_scan_ok('control-audits', bad), f'expected refusal for {bad!r}')
        self.assertEqual(pat.pattern_scan_script('control-audits', ['ssot', '--reset'], 'conveyor.sh', '/h', '/m'),
                         'conveyor.sh control audits ssot --reset')
        # pattern-scan itself must still reject duplicate flags.
        self.assertFalse(pat.pattern_scan_ok('pattern-scan', ['--fallback', 'codex:gpt-6.1-sol:medium']))
        # Member role is refused by _admin_required().
        self.assertIsNone(dh.cli_add('auditmem', PW), 'auditmem could not be added')
        member = dh.login(trust=True, label='member', user='auditmem')[1]
        self.assertEqual(self.ctl(act('control-audits', 'ssot', '--reset'), member), 403)


if __name__ == '__main__':
    unittest.main()

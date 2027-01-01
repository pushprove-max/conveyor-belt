# SPDX-License-Identifier: Apache-2.0
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

import dashboard_handlers as h
from fixture_dir import fixture_dir


class ForemanControls(unittest.TestCase):
    def test_hold_ruling_identifies_the_project_for_same_numbered_parents(self):
        h.fresh()
        h.control_setup()
        _, jar = h.login()
        request = h.act('hold', '12')
        reply = h.ctl(request, jar)
        self.assertEqual(reply.status, 200, reply)
        with patch.object(sys, 'path', [os.path.join(h.ROOT, 'conveyor'), *sys.path]):
            from pylib.control.core import owner_holds
        self.assertEqual(list(owner_holds(h.RULINGS, request['repo'])), [12])
        self.assertEqual(list(owner_holds(h.RULINGS, 'other')), [])

    def test_unlogged_standing_save_still_dates_the_change_for_stale_snapshots(self):
        h.fresh()
        h.control_setup()
        _, jar = h.login()
        with patch.object(h.ds, 'log_ruling', side_effect=OSError):
            reply = h.ctl(h.act('standing', 'review-retry', 'off'), jar)
        self.assertEqual(reply.status, 500, reply)
        self.assertTrue(reply.body.strip().endswith(b'ruling NOT logged'))
        self.assertGreater(int(reply.headers['X-Answered-At']), 0)

    def test_pasted_spaces_cannot_send_a_different_case_or_reason_to_the_host(self):
        text = 'adds\u00a0one\t👩‍💻'
        run = '0123456789ab'
        edits = ['--edit', '1', text, 'body', '--edit', '2', text, 'body']
        for request in [
            h.act('flaky-off', 'a.py: adds\u00a0one', text),
            h.act('heals', 'batch', '-', '--held', '--prio', 'P2', '--title', text),
            h.act('approve', '42', text), h.act('decline', '42', text),
            h.act('testrules', 'set', text, 'on', 'true'),
            h.act('test-close', '42', text),
            h.act('test-settings', 'slow-mark', 'a.py', text),
            h.act('suite-plan-file', run, *edits),
            h.act('pattern-scan-file', run, *edits),
            h.act('ssot-file', run, '--batch', *edits),
            h.act('ssot-dismiss', 'duplicate-helper:0123456789abcdef', '--why', text),
            h.act('pattern-scan-dismiss', run, 'p1', '--why', text),
            h.act('release-scan-dismiss', 'p1', 'a.py', '1', '--why', text, '--sha', 'a' * 40, '--base', 'v1.0.0'),
        ]:
            with self.subTest(action=request['action']):
                expected = [arg.replace('\u00a0', ' ').replace('\t', ' ') for arg in request['args']]
                self.assertTrue(h.ds.control_ok(request))
                self.assertEqual(request['args'], expected)

    @patch.dict(os.environ)
    def test_recovery_reaches_the_host_with_intact_arguments_and_logs_each_action(self):
        h.fresh()
        h.control_setup()
        _, jar = h.login()
        folder = Path(h.F)
        card = 'c20250101T000000-sample-42'
        split = card[:-2] + '0'
        note = "Don't expand $(echo shell)".ljust(500, '!')
        # A pasted answer or comment used to reach the host and audit log with raw spaces.
        pasted, clean = 'go\u00a0now\t👩‍💻', 'go now 👩‍💻'
        multiline_note = (
            "the changed tests failed again after their 2 fix rounds (exit 1); nothing landed.\n"
            + ("FAIL: $(echo shell) line padding\n" * 20)
        )
        log = Path(h.RULINGS)
        # The Board's audit log cannot supply the rulings that triage reads on the host.
        os.environ.pop('CONVEYOR_RULING_LOG')
        os.environ.pop('CONVEYOR_FOREMAN_DIR', None)
        for name in ('conveyor/guards/lib/rulings.sh', 'conveyor/foreman/lib.sh', 'conveyor/foreman/marks.sh', 'conveyor/pylib/fences.py'):
            dest = Path(h.HM, name)
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(Path(h.ROOT, name), dest)
            self.addCleanup(dest.unlink)
        ids = [f'r-20250101-000000-1-{i:06x}' for i in range(3)]
        for rid, source, answer in zip(ids, ('standing', 'ask', 'standing'), ('release #42', 'hold 37', 'release 42 && stop')):
            path = folder / 'state' / ('foreman' if source == 'standing' else 'auto') / 'rulings.jsonl'
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open('a') as out:
                print(json.dumps({'id': rid, 'source': source, 'answer': answer}), file=out)
        rows = []
        for request, expected in [
            (['retry', '42', '--usd', '1'], None),
            (['retry', '42', '--usd', '10000'], None),
            (['retry', '42', '--fresh'], None),
            (['retry', split, '--fresh'], None),
            (['retry', card, '--fresh'], ['retry', '42', '--fresh']),
            (['retry', '42', '--land'], None),
            (['retry', split, '--land'], None),
            (['retry', card, '--land'], ['retry', '42', '--land']),
            (['retry', '42', '--no-decision'], None),
            (['decide', card, note], None),
            (['decide', card, pasted], ['decide', card, clean]),
            # An answer to the Foreman's question: the host that keeps the question compares the time the owner saw.
            (['answer-foreman', card, '2025-01-01T00:00:00Z', note], ['foreman', 'note', 'board', card, '--answer', note, '--asked', '2025-01-01T00:00:00Z']),
            (['answer-foreman', split, '2025-01-01T00:00:00Z', pasted], ['foreman', 'note', 'board', split, '--answer', clean, '--asked', '2025-01-01T00:00:00Z']),
            (['answer-foreman', card, '2025-01-01T00:00:00Z', 'Land it', '--typed'],
             ['foreman', 'note', 'board', card, '--answer', 'Land it', '--asked', '2025-01-01T00:00:00Z', '--typed']),
            (['comment-retry', '42', pasted], ['retry', '42', '--notes', '-']),
            (['comment-retry', '42', note], ['retry', '42', '--notes', '-']),
            # Bug it catches (#3790): multiline/long (>500 char) first-test-failure blocks returned HTTP 400.
            (['comment-retry', '42', multiline_note], ['retry', '42', '--notes', '-']),
            # Opt-in public comment posts to tracker and still delivers notes privately via retry --notes -.
            (['comment-retry', '42', note, '--public'], ['retry', '42', '--notes', '-']),
            (['shut', card], None),
            # Bug it catches (#3790): shut --done for already-on-main split parts returned HTTP 400.
            (['shut', split, '--done'], None),
            # Close as done must send the displayed commit to the host for both kinds of hold.
            (['close', '42', 'abc123'], ['shut', '42', '--covered', 'abc123']),
            (['close', split, 'abc123'], ['shut', split, '--covered', 'abc123']),
            (['skip-tests', card, 'land'], None),
            (['skip-tests', card, 'fix'], None),
            (['standing', 'first-test-retry', 'on'], ['auto', 'standing', 'first-test-retry', 'on']),
            (['standing', 'push-retry', 'on'], ['auto', 'standing', 'push-retry', 'on']),
            (['standing', 'shut-on-main', 'off'], ['auto', 'standing', 'shut-on-main', 'off']),
            # Each keyword must reach auto reserved as one argument, even for older pack entries.
            (['reserved', 'add', "owner's data"], ['auto', 'reserved', 'add', "owner's data"]),
            (['reserved', 'remove', 'a\u00a0b' * 27], ['auto', 'reserved', 'remove', 'a\u00a0b' * 27]),
            (['undo-auto', ids[0]], ['control', 'hold', '42']),
            (['undo-auto', ids[1]], ['control', 'release', '37']),
        ]:
            with self.subTest(request=request):
                h.fresh_control()
                reply = h.ctl(h.act(*request), jar)
                self.assertEqual(reply.status, 200, reply)
                if request[0] == 'undo-auto':
                    writes = [line for line in h.calls().splitlines() if ' control ' in line]
                    self.assertEqual(writes, [f'CONVEYOR_MAIN={h.HM} ' + ' '.join(expected)])
                else:
                    self.assertEqual(h.lines(folder / 'conveyor-args'), expected or request)
                logged = [clean if arg == pasted else arg for arg in request]
                if request[0] == 'comment-retry':
                    self.assertEqual(json.loads(h.read(folder / 'conveyor-stdin')), {'notes': [{'kind': 'text', 'text': logged[2]}]})
                    if len(request) == 4 and request[3] == '--public':
                        self.assertEqual(h.read(folder / 'gh-argv').split('\0'), ['issue', 'comment', '42', '--body', logged[2], ''])
                        self.assertTrue((folder / 'gh-writes').exists())
                    else:
                        self.assertFalse((folder / 'gh-writes').exists())
                rows.append(json.loads(h.lines(log)[-1]))
                self.assertEqual(rows[-1]['question'], 'Board control: ' + ' '.join(logged))
                self.assertEqual(len(h.lines(log)), len(rows))

        # Bug it catches (#4811): the Foreman's open picker got the typed words, which its wake brings too. The host says
        # what the picker gets.
        h.fresh_control()
        with patch.object(h.ds.Handler, '_answer_picker', return_value='') as picker:
            reply = h.ctl(h.act('answer-foreman', card, '2025-01-01T00:00:00Z', 'Land it', '--typed'), jar)
        self.assertEqual(reply.status, 200, reply)
        self.assertEqual(picker.call_args.args[1:], ({'id': f'blocked-{card}', 'repo': 'sample', 'answer': 'the text for the picker'}, 'the question'))
        rows.append(json.loads(h.lines(log)[-1]))

        # A rejected opt-in public comment must prevent the retry, even when the host would accept it.
        h.fresh_control()
        (folder / 'gh-fails').touch()
        self.assertEqual(h.ctl(h.act('comment-retry', '42', note, '--public'), jar).status, 409)
        self.assertFalse(h.calls())

        # A compound ruling can be read but must never trigger a write.
        h.fresh_control()
        self.assertEqual(h.ctl(h.act('undo-auto', ids[2]), jar).status, 400)
        self.assertNotIn(' control ', h.calls())

        # Bad targets, unguarded option numbers and unsafe text must never reach the host or the ruling log.
        h.fresh_control()
        for request in [
            *[('retry', '42', '--usd', cap) for cap in ('0', '10001', '1.5', '1\n', 1)],
            ('retry', '0', '--fresh'), ('retry', card, '--no-decision'), ('retry', '42', '--usd'),
            ('retry', '42', '--fresh', '--no-decision'), ('decide', '42', note),
            ('comment-retry', card, note), ('shut', '42'), ('shut', '42', '--done'),
            ('shut', card, '--moved'), ('shut', card, '--closed'), ('shut', card, '--done', 'extra'),
            ('close', split, '--done'), ('close', '42', 'abc123', 'extra'),
            ('skip-tests', card, 'stop'),
            ('skip-tests', 'bad', 'land'), ('standing', 'unknown', 'on'), ('standing', 'asked-fix', 'yes'),
            ('reserved', 'add', 'x' * 81), ('reserved', 'remove', 'a\0b'), ('reserved', 'replace', 'topic'),
            # Blank or multiline keywords must not reach auto reserved add.
            ('reserved', 'add', '   '), ('reserved', 'add', 'two\nlines'),
            ('undo-auto', 'bad'), ('decide', card, '2'),
            *[('decide', card, text) for text in ('', ' padded', 'two\nlines', note + '!')],
            *[('answer-foreman', card, '2025-01-01T00:00:00Z', text) for text in ('', 'two\nlines', note + '!')],
            ('answer-foreman', card, '2025-01-01T00:00:00Z', note, '--public'), ('answer-foreman', card, note), ('answer-foreman', card, 'now', note), ('answer-foreman', '42', '2025-01-01T00:00:00Z', note),
            ('comment-retry', '42', note, '--private'),
            *[('comment-retry', '42', text)
              for text in ('', '   ', '\n\n', 'a\x00b', '\t', 'a\rb', 'x' * (h.ds.TEST_ISSUE_BODY + 1))],
        ]:
            with self.subTest(request=request):
                self.assertEqual(h.ctl(h.act(*request), jar).status, 400)
        self.assertFalse(h.lines(folder / 'ssh-calls'))
        self.assertEqual(len(h.lines(log)), len(rows))


def _opt_pairs(argv):
    return [argv[i + 1] for i in range(1, len(argv) - 2) if argv[i] == '-o']


class HostSshMux(unittest.TestCase):
    def _short_dir(self, prefix):
        return fixture_dir(self.addCleanup, prefix, 24)

    def test_host_argv_enables_controlmaster_keepalives_and_0700_dir(self):
        # Bug it catches: host_argv() spawned cold ssh without ControlMaster/ControlPersist or ServerAlive keepalives,
        # created the socket folder world-accessible under umask 000, or altered local bash -c execution.
        base = self._short_dir('dm-')
        cache = os.path.join(base, 'c')
        old_umask = os.umask(0)
        try:
            with patch.dict(os.environ, {'XDG_CACHE_HOME': cache}):
                argv = h.ds.host_argv('user@buildhost', "echo 'hi'")
                local = h.ds.host_argv(None, "echo 'hi'")
        finally:
            os.umask(old_umask)
        sockd = os.path.join(cache, 'conveyor', 'board-ssh')
        opts = _opt_pairs(argv)
        self.assertEqual(argv[0], 'ssh')
        for want in ('BatchMode=yes', 'ConnectTimeout=5', 'ServerAliveInterval=15', 'ServerAliveCountMax=3',
                     'ControlMaster=auto', 'ControlPersist=60', f'ControlPath={sockd}/%C'):
            self.assertIn(want, opts)
        self.assertEqual(argv[-2:], ['user@buildhost', "bash -c 'echo '\"'\"'hi'\"'\"''"])
        self.assertEqual(local, ['bash', '-c', "echo 'hi'"])
        st = os.lstat(sockd)
        self.assertTrue(stat.S_ISDIR(st.st_mode))
        self.assertEqual(stat.S_IMODE(st.st_mode), 0o700)
        self.assertEqual(st.st_uid, os.getuid())

    def test_ssh_mux_dir_rejects_unsafe_paths_and_falls_back_cleanly(self):
        # Bug it catches: unsafe XDG_CACHE_HOME values (bad chars, '..', >45 bytes, symlinks, files, foreign owner)
        # broke ssh ControlPath parsing, overflowed the 104-byte Unix socket limit, or failed instead of falling back.
        base = self._short_dir('df-')
        fb_root = os.path.join(base, 'f')
        os.mkdir(fb_root)
        fb_sockd = os.path.join(fb_root, f'conveyor-board-ssh-{os.getuid()}')

        # Exact length boundary: 45-byte socket dir accepted, 46-byte rejected to fallback.
        suffix = '/conveyor/board-ssh'
        fit = os.path.join(base, 'a' * (45 - len(base) - 1 - len(suffix)))
        over = fit + 'x'
        self.assertEqual(len(fit + suffix), 45)
        self.assertEqual(len(over + suffix), 46)
        with patch.object(h.ds, 'SSH_MUX_FALLBACK', fb_root):
            with patch.dict(os.environ, {'XDG_CACHE_HOME': fit}):
                self.assertEqual(h.ds.ssh_mux_dir(), fit + suffix)
            # An existing 0755 dir owned by this user is tightened to 0700.
            os.chmod(fit + suffix, 0o755)
            with patch.dict(os.environ, {'XDG_CACHE_HOME': fit}):
                self.assertEqual(h.ds.ssh_mux_dir(), fit + suffix)
            self.assertEqual(stat.S_IMODE(os.lstat(fit + suffix).st_mode), 0o700)

            sym_cache = os.path.join(base, 's')
            os.makedirs(os.path.join(sym_cache, 'conveyor'))
            os.symlink(fb_root, os.path.join(sym_cache, 'conveyor', 'board-ssh'))

            file_cache = os.path.join(base, 'r')
            os.makedirs(os.path.join(file_cache, 'conveyor'))
            Path(file_cache, 'conveyor', 'board-ssh').write_text('not a dir')

            for bad in ('rel/cache', os.path.join(base, 'a b'), os.path.join(base, 'a%b'),
                        os.path.join(base, 'a$b'), os.path.join(base, 'a', '..', 'b'),
                        over, sym_cache, file_cache):
                with self.subTest(bad=bad), patch.dict(os.environ, {'XDG_CACHE_HOME': bad}):
                    self.assertEqual(h.ds.ssh_mux_dir(), fb_sockd)

            # A directory owned by another user must be rejected.
            other_cache = os.path.join(base, 'o')
            other_sockd = os.path.join(other_cache, 'conveyor', 'board-ssh')
            os.makedirs(other_sockd, mode=0o700)
            real_fstat = os.fstat

            def fake_fstat(fd):
                st = real_fstat(fd)
                if os.path.samestat(st, os.stat(other_sockd)):
                    return os.stat_result((st.st_mode, st.st_ino, st.st_dev, st.st_nlink, os.getuid() + 1,
                                           st.st_gid, st.st_size, st.st_atime, st.st_mtime, st.st_ctime))
                return st

            with patch.dict(os.environ, {'XDG_CACHE_HOME': other_cache}), patch.object(h.ds.os, 'fstat', fake_fstat):
                self.assertEqual(h.ds.ssh_mux_dir(), fb_sockd)

            # When fallback is also unavailable (a symlink), host_argv() falls back to plain ssh with keepalives.
            shutil.rmtree(fb_sockd)
            os.symlink(os.path.join(base, 'elsewhere'), fb_sockd)
            with patch.dict(os.environ, {'XDG_CACHE_HOME': sym_cache}):
                self.assertIsNone(h.ds.ssh_mux_dir())
                plain = h.ds.host_argv('user@buildhost', 'echo ok')
            opts = _opt_pairs(plain)
            self.assertIn('ServerAliveInterval=15', opts)
            self.assertIn('ServerAliveCountMax=3', opts)
            self.assertFalse(any(o.startswith(('ControlMaster=', 'ControlPersist=', 'ControlPath=')) for o in opts))

    def test_stale_master_teardown_on_255_and_timeout_without_replaying_mutations(self):
        # Bug it catches: a broken or wedged ControlMaster kept failing/hanging calls, replayed a mutating POST /control
        # on transport error, or tore down a healthy shared master on a slow-command timeout.
        h.fresh()
        h.control_setup()
        _, jar = h.login()
        base = self._short_dir('ds-')
        cache = os.path.join(base, 'c')
        sockd = os.path.join(cache, 'conveyor', 'board-ssh')
        mux_log = os.path.join(base, 'mux.log')
        # stub: simulates OpenSSH ControlPath socket states (none, stale, live, broken, hung, slow) for -O check/-O exit.
        ssh_mux_stub = f'''#!/usr/bin/env bash
cp=''; op=''; keep=0
while :; do
  case ${{1-}} in
    -o) case $2 in ControlPath=*) cp=${{2#*=}} ;; ControlMaster=auto|ControlPersist=60) keep=$((keep + 1)) ;; esac; shift 2 ;;
    -O) op=$2; shift 2 ;;
    *) break ;;
  esac
done
tgt=$1; cmd=${{2-}}
sk=${{cp//%C/sock}}
st=none; [ -z "$sk" ] || [ ! -e "$sk" ] || st=$(cat "$sk")
case $op in
  check) echo "check:$st" >> {mux_log!r}; [ "$st" = live ] || [ "$st" = hung ] || [ "$st" = slow ]; exit ;;
  exit) echo "exit:$st" >> {mux_log!r}; rm -f "$sk"; exit 0 ;;
esac
if [ "$cmd" = true ]; then
  echo "probe:$st" >> {mux_log!r}
  [ "$st" = live ] || [ "$st" = slow ]
  exit
fi
echo "call:$st" >> {mux_log!r}
case $st in
  broken) exit 255 ;;
  hung|slow) exec sleep 5 ;;  # watchdog: real timeout kill to test TimeoutExpired master probe
  *) [ -z "$sk" ] || [ "$keep" != 2 ] || echo live > "$sk" ;;
esac
sh -c "$cmd"
'''
        h.write(os.path.join(h.BIN, 'ssh'), ssh_mux_stub, 0o755)
        with patch.dict(os.environ, {'XDG_CACHE_HOME': cache}):
            os.makedirs(sockd, mode=0o700)
            sk = Path(sockd, 'sock')

            # 1. Broken master (exit 255): POST /control returns 502, NEVER replays mutation, evicts master via -O exit.
            sk.write_text('broken')
            Path(mux_log).write_text('')
            h.fresh_control()
            reply = h.ctl(h.act('pause'), jar)
            self.assertEqual(reply.status, 502, reply)
            self.assertEqual(h.lines(mux_log), ['call:broken', 'exit:broken'])
            self.assertFalse(sk.exists(), 'broken master socket must be evicted')
            self.assertEqual(h.calls(), '', 'mutating control must never be replayed after transport error')

            # Next call opens a fresh master cleanly and succeeds.
            Path(mux_log).write_text('')
            reply = h.ctl(h.act('pause'), jar)
            self.assertEqual(reply.status, 200, reply)
            self.assertEqual(h.lines(mux_log), ['call:none'])
            self.assertEqual(sk.read_text().strip(), 'live')

            # 2. Dead/stale socket (no ssh behind it): ControlMaster=auto connects anew.
            sk.write_text('stale')
            Path(mux_log).write_text('')
            reply = h.ctl(h.act('pause'), jar)
            self.assertEqual(reply.status, 200, reply)
            self.assertEqual(h.lines(mux_log), ['call:stale'])
            self.assertEqual(sk.read_text().strip(), 'live')

            # 3. Timeout with wedged master: -O check succeeds, true probe fails -> -O exit evicts master, no replay.
            # The 2 s here and in 4 is under the stub's sleep 5, and lets the stub log its call on a loaded machine.
            sk.write_text('hung')
            Path(mux_log).write_text('')
            with self.assertRaises(subprocess.TimeoutExpired):
                h.ds.run_script(h.ds.host_argv('user@buildhost', 'echo hi'), 2)
            self.assertEqual(h.lines(mux_log), ['call:hung', 'check:hung', 'probe:hung', 'exit:hung'])
            self.assertFalse(sk.exists(), 'wedged master must be evicted after timeout + failed probe')

            # 4. Timeout with healthy shared master: -O check and true probe succeed -> master stays intact (no -O exit).
            sk.write_text('slow')
            Path(mux_log).write_text('')
            with self.assertRaises(subprocess.TimeoutExpired):
                h.ds.run_script(h.ds.host_argv('user@buildhost', 'echo hi'), 2)
            self.assertEqual(h.lines(mux_log), ['call:slow', 'check:slow', 'probe:slow'])
            self.assertEqual(sk.read_text().strip(), 'slow', 'healthy shared master must not be evicted on slow command')


class DashSubprocessEnv(unittest.TestCase):
    def test_dashboard_sh_handlers_pass_conveyor_main_and_dashboard_dir(self):
        # Bug it catches (#3649): dashboard_server_handler.py invoked dashboard.sh for /history, /work (dash_read),
        # /older, /donewhen (card_read), and /shot without passing CONVEYOR_MAIN and CONVEYOR_DASHBOARD_DIR, causing
        # each request to re-run git rev-parse and conveyor.sh state-dir.
        h.fresh()
        _, jar = h.login()
        seen = []

        def fake_run(args, timeout, env=None, stdin=None):
            seen.append((args, env))
            flag = args[2]
            out = 'iVBORw0KGgo=' if flag == '--shot' else '{"ok":true}'
            return subprocess.CompletedProcess(args, 0, out, '')

        shot_file = 'a' * 40 + '.png'
        routes = [
            ('/history', '--history'),
            ('/work', '--work'),
            ('/older?repo=sample&file=a.test.sh', '--older'),
            ('/donewhen?repo=sample&card=c20250101T000000-sample-42', '--donewhen'),
            ('/landed?repo=sample&cards=c20250101T000000-sample-42,c20250101T000000-sample-43', '--landed'),
            (f'/shot?repo=sample&card=c20250101T000000-sample-42&file={shot_file}', '--shot'),
        ]
        # Inherited CONVEYOR_MAIN: propagated alongside served directory without calling board_main().
        with patch.object(h.ds, 'run_script', side_effect=fake_run), \
                patch.object(h.ds, 'board_main', side_effect=AssertionError('board_main called when CONVEYOR_MAIN set')):
            for url, _flag in routes:
                reply = h.get(url, jar)
                self.assertEqual(reply.status, 200, f'{url}: {reply}')
            # Bug it catches: GET /landed ran the host's history for a card list of another shape, or for more than 20 cards.
            card = 'c20250101T000000-sample-42'
            for cards in ('', '$(id)', card + ',', ','.join([card] * 21)):
                self.assertEqual(h.get('/landed?repo=sample&cards=' + cards, jar).status, 400, cards)

        self.assertEqual([args[2] for args, _ in seen], [flag for _, flag in routes])
        for (_, flag), (_args, env) in zip(routes, seen):
            self.assertIsInstance(env, dict, f'{flag} did not pass env')
            self.assertEqual(env.get('CONVEYOR_MAIN'), h.M, f'{flag} lost CONVEYOR_MAIN')
            self.assertEqual(env.get('CONVEYOR_DASHBOARD_DIR'), h.OUT, f'{flag} lost CONVEYOR_DASHBOARD_DIR')

        # Unset CONVEYOR_MAIN: dash_env() resolves via board_main() without mutating os.environ, and tolerates ValueError.
        with patch.dict(os.environ, {}, clear=False):
            os.environ.pop('CONVEYOR_MAIN', None)
            os.environ.pop('CONVEYOR_DASHBOARD_DIR', None)
            with patch.object(h.ds, 'board_main', return_value='/resolved/main'):
                env = h.ds.dash_env(h.OUT)
            self.assertEqual(env.get('CONVEYOR_MAIN'), '/resolved/main')
            self.assertEqual(env.get('CONVEYOR_DASHBOARD_DIR'), h.OUT)
            self.assertNotIn('CONVEYOR_MAIN', os.environ)
            with patch.object(h.ds, 'board_main', side_effect=ValueError('no git')):
                fallback = h.ds.dash_env(h.OUT)
            self.assertNotIn('CONVEYOR_MAIN', fallback)
            self.assertEqual(fallback.get('CONVEYOR_DASHBOARD_DIR'), h.OUT)


class HostStatCache(unittest.TestCase):
    def _tmp(self):
        d = os.path.realpath(tempfile.mkdtemp(prefix='hostcache-'))
        self.addCleanup(shutil.rmtree, d, True)
        return d

    @staticmethod
    def _write_json(path, data, atomic=False):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        text = json.dumps(data)
        if atomic:
            tmp = f'{path}.tmp'
            Path(tmp).write_text(text)
            os.replace(tmp, path)
        else:
            Path(path).write_text(text)

    @staticmethod
    def _cfg(host, main_path):
        return {'host': host, 'ssh': f'u@{host}', 'main': main_path, 'records': [{'repo': 'p1', 'main': main_path}]}

    def test_board_main_stat_cache_hits_invalidates_and_recovers_from_errors(self):
        # Bug it catches (#3649): board_main() spawned git rev-parse on every call when CONVEYOR_MAIN was unset,
        # cached stale results across .git deletion/recreation, or cached transient git errors.
        base = self._tmp()
        repo = os.path.join(base, 'repo')
        scripts = os.path.join(repo, '.claude', 'scripts')
        os.makedirs(scripts)
        real_run = subprocess.run
        real_run(['git', 'init', '-q', repo], check=True)
        git_calls = [0]

        def spy_run(argv, *args, **kwargs):
            if argv[:1] == ['git']:
                git_calls[0] += 1
            return real_run(argv, *args, **kwargs)

        h.ds._BOARD_MAIN_CACHE.clear()
        with patch.dict(os.environ, {}, clear=False), patch.object(h.ds, 'HERE', scripts):
            os.environ.pop('CONVEYOR_MAIN', None)
            with patch.object(h.ds.subprocess, 'run', side_effect=subprocess.TimeoutExpired(['git'], 10)), \
                    self.assertRaises(ValueError):
                h.ds.board_main()

            barrier = threading.Barrier(6)

            def worker():
                barrier.wait(5)
                return h.ds.board_main()

            with patch.object(h.ds.subprocess, 'run', side_effect=spy_run):
                with ThreadPoolExecutor(max_workers=6) as pool:
                    results = [f.result(timeout=5) for f in [pool.submit(worker) for _ in range(6)]]
                self.assertEqual(results, [repo] * 6)
                self.assertEqual(git_calls[0], 1, 'concurrent cold board_main() spawned git more than once')

                self.assertEqual(h.ds.board_main(), repo)
                self.assertEqual(git_calls[0], 1)
                with patch.dict(os.environ, {'CONVEYOR_MAIN': '/override/main'}):
                    self.assertEqual(h.ds.board_main(), '/override/main')
                self.assertEqual(h.ds.board_main(), repo)
                self.assertEqual(git_calls[0], 1)

                shutil.rmtree(os.path.join(repo, '.git'))
                with self.assertRaises(ValueError):
                    h.ds.board_main()
                self.assertEqual(git_calls[0], 2)
                real_run(['git', 'init', '-q', repo], check=True)
                self.assertEqual(h.ds.board_main(), repo)
                self.assertEqual(git_calls[0], 3)

    def test_read_host_file_stat_cache_hot_reload_and_copy_isolation(self):
        # Bug it catches (#3649): read_host_file() spawned hostfile.sh on unchanged files, shared mutable dicts
        # across callers, or served stale host configs after in-place edits, atomic replacement, or deletion.
        base = self._tmp()
        main = os.path.join(base, 'main')
        xdg = os.path.join(base, 'xdg')
        repo_cfg = os.path.join(main, 'conveyor', 'host.json')
        self._write_json(repo_cfg, self._cfg('box-a', '/srv/a'))

        real_run = subprocess.run
        spawns = [0]

        def spy_run(argv, *args, **kwargs):
            if len(argv) >= 2 and argv[1].endswith('/hostfile.sh'):
                spawns[0] += 1
            return real_run(argv, *args, **kwargs)

        h.ds._HOST_CACHE.clear()
        with patch.dict(os.environ, {'XDG_CONFIG_HOME': xdg, 'HOME': base}), \
                patch.object(h.ds.subprocess, 'run', side_effect=spy_run):
            first = h.ds.read_host_file(main)
            self.assertEqual(first['host'], 'box-a')
            self.assertEqual(spawns[0], 1)

            first['host'] = 'corrupted'
            first['records'][0]['repo'] = 'corrupted'
            first['records'].append({'repo': 'extra', 'main': '/x'})
            second = h.ds.read_host_file(main)
            self.assertEqual(spawns[0], 1, 'unchanged host file re-spawned hostfile.sh')
            self.assertEqual(second['host'], 'box-a')
            self.assertEqual(second['records'], [{'repo': 'p1', 'main': '/srv/a'}])

            self._write_json(repo_cfg, self._cfg('box-edited', '/srv/edited'))
            self.assertEqual(h.ds.read_host_file(main)['host'], 'box-edited')
            self.assertEqual(spawns[0], 2)

            self._write_json(repo_cfg, self._cfg('box-replaced', '/srv/rep'), atomic=True)
            self.assertEqual(h.ds.read_host_file(main)['host'], 'box-replaced')
            self.assertEqual(spawns[0], 3)

            os.unlink(repo_cfg)
            with self.assertRaises(ValueError):
                h.ds.read_host_file(main)
            with self.assertRaises(ValueError):
                h.ds.read_host_file(main)
            self.assertEqual(spawns[0], 5, 'missing-file error was cached')
            self._write_json(repo_cfg, self._cfg('box-back', '/srv/back'))
            self.assertEqual(h.ds.read_host_file(main)['host'], 'box-back')
            self.assertEqual(spawns[0], 6)

    def test_read_host_file_xdg_override_and_env_changes(self):
        # Bug it catches (#3649): cached repo host config hid newly created XDG overrides, retained removed overrides,
        # or ignored XDG_CONFIG_HOME and HOME environment changes.
        base = self._tmp()
        main = os.path.join(base, 'main')
        xdg1, xdg2 = os.path.join(base, 'xdg1'), os.path.join(base, 'xdg2')
        home1, home2 = os.path.join(base, 'home1'), os.path.join(base, 'home2')
        repo_cfg = os.path.join(main, 'conveyor', 'host.json')
        xdg1_cfg = os.path.join(xdg1, 'conveyor', 'host.json')
        xdg2_cfg = os.path.join(xdg2, 'conveyor', 'host.json')
        home2_cfg = os.path.join(home2, '.config', 'conveyor', 'host.json')
        self._write_json(repo_cfg, self._cfg('repo-host', '/srv/r'))

        real_run = subprocess.run
        spawns = [0]

        def spy_run(argv, *args, **kwargs):
            if len(argv) >= 2 and argv[1].endswith('/hostfile.sh'):
                spawns[0] += 1
            return real_run(argv, *args, **kwargs)

        h.ds._HOST_CACHE.clear()
        with patch.dict(os.environ, {'XDG_CONFIG_HOME': xdg1, 'HOME': home1}), \
                patch.object(h.ds.subprocess, 'run', side_effect=spy_run):
            self.assertEqual(h.ds.read_host_file(main)['host'], 'repo-host')
            self.assertEqual(spawns[0], 1)

            self._write_json(xdg1_cfg, self._cfg('xdg-one', '/srv/x1'))
            self.assertEqual(h.ds.read_host_file(main)['host'], 'xdg-one')
            self.assertEqual(h.ds.read_host_file(main)['host'], 'xdg-one')
            self.assertEqual(spawns[0], 2)

            os.unlink(xdg1_cfg)
            self.assertEqual(h.ds.read_host_file(main)['host'], 'repo-host')
            self.assertEqual(spawns[0], 3)

            self._write_json(xdg2_cfg, self._cfg('xdg-two', '/srv/x2'))
            with patch.dict(os.environ, {'XDG_CONFIG_HOME': xdg2}):
                self.assertEqual(h.ds.read_host_file(main)['host'], 'xdg-two')
                self.assertEqual(spawns[0], 4)

            self._write_json(home2_cfg, self._cfg('home-two', '/srv/h2'))
            with patch.dict(os.environ, {'HOME': home2}):
                os.environ.pop('XDG_CONFIG_HOME', None)
                self.assertEqual(h.ds.read_host_file(main)['host'], 'home-two')
                self.assertEqual(spawns[0], 5)

    def test_read_host_file_concurrent_lookups_and_toctou(self):
        # Bug it catches (#3649): concurrent cold read_host_file() lookups raced or stampeded hostfile.sh, or cached
        # a stale answer when the host file was replaced mid-read.
        base = self._tmp()
        main = os.path.join(base, 'main')
        xdg = os.path.join(base, 'xdg')
        repo_cfg = os.path.join(main, 'conveyor', 'host.json')
        self._write_json(repo_cfg, self._cfg('box-conc', '/srv/c'))

        real_run = subprocess.run
        spawns = [0]

        def spy_run(argv, *args, **kwargs):
            spawns[0] += 1
            return real_run(argv, *args, **kwargs)

        h.ds._HOST_CACHE.clear()
        with patch.dict(os.environ, {'XDG_CONFIG_HOME': xdg, 'HOME': base}):
            barrier = threading.Barrier(8)

            def worker(idx):
                barrier.wait(5)
                got = h.ds.read_host_file(main)
                snap = (got['host'], list(got['records']))
                got['host'] = f'mut-{idx}'
                got['records'].append({'repo': f'bad-{idx}', 'main': '/bad'})
                return snap

            with patch.object(h.ds.subprocess, 'run', side_effect=spy_run), \
                    ThreadPoolExecutor(max_workers=8) as pool:
                seen = [f.result(timeout=5) for f in [pool.submit(worker, i) for i in range(8)]]
            self.assertEqual(seen, [('box-conc', [{'repo': 'p1', 'main': '/srv/c'}])] * 8)
            self.assertEqual(spawns[0], 1, 'concurrent cold read_host_file() spawned hostfile.sh more than once')

            h.ds._HOST_CACHE.clear()
            mid_done = [False]

            def toctou_run(argv, *args, **kwargs):
                res = real_run(argv, *args, **kwargs)
                if not mid_done[0]:
                    mid_done[0] = True
                    self._write_json(repo_cfg, self._cfg('box-newer', '/srv/new'), atomic=True)
                return res

            with patch.object(h.ds.subprocess, 'run', side_effect=toctou_run):
                self.assertEqual(h.ds.read_host_file(main)['host'], 'box-conc')
                self.assertEqual(h.ds.read_host_file(main)['host'], 'box-newer')

    def test_read_host_file_failed_read_recovery(self):
        # Bug it catches (#3649): transient subprocess errors, invalid host.json content, or chmod-unreadable files
        # were cached or masked by a prior cached entry instead of failing immediately and recovering on fix.
        base = self._tmp()
        main = os.path.join(base, 'main')
        xdg = os.path.join(base, 'xdg')
        repo_cfg = os.path.join(main, 'conveyor', 'host.json')
        self._write_json(repo_cfg, self._cfg('box-ok', '/srv/ok'))

        real_run = subprocess.run
        spawns = [0]

        def spy_run(argv, *args, **kwargs):
            spawns[0] += 1
            return real_run(argv, *args, **kwargs)

        h.ds._HOST_CACHE.clear()
        with patch.dict(os.environ, {'XDG_CONFIG_HOME': xdg, 'HOME': base}):
            with patch.object(h.ds.subprocess, 'run', side_effect=subprocess.TimeoutExpired(['bash'], 30)), \
                    self.assertRaises(ValueError):
                h.ds.read_host_file(main)

            with patch.object(h.ds.subprocess, 'run', side_effect=spy_run):
                self.assertEqual(h.ds.read_host_file(main)['host'], 'box-ok')
                self.assertEqual(spawns[0], 1)

                Path(repo_cfg).write_text('{not-json')
                with self.assertRaises(ValueError):
                    h.ds.read_host_file(main)
                with self.assertRaises(ValueError):
                    h.ds.read_host_file(main)
                self.assertEqual(spawns[0], 3, 'invalid host.json error was cached')

                self._write_json(repo_cfg, self._cfg('box-ok', '/srv/ok'))
                self.assertEqual(h.ds.read_host_file(main)['host'], 'box-ok')
                self.assertEqual(spawns[0], 4)

                if os.geteuid() != 0:
                    os.chmod(repo_cfg, 0o000)
                    try:
                        with self.assertRaises(ValueError):
                            h.ds.read_host_file(main)
                        self.assertEqual(spawns[0], 5)
                    finally:
                        os.chmod(repo_cfg, 0o644)
                    self.assertEqual(h.ds.read_host_file(main)['host'], 'box-ok')
                    self.assertEqual(spawns[0], 6)


class FacadePatchPropagation(unittest.TestCase):
    def test_patch_on_facade_reaches_from_import_bindings_in_handler_control(self):
        # Bug it catches: _OWNERS recorded only the first module in _PARTS defining a symbol, so patching
        # ds.conveyor_host, ds.role_of, ds.read_store or ds.HERE left `from ... import` copies stale in Handler.
        h.fresh()
        h.control_setup()
        _, jar = h.login()
        seen = []

        def fake_host():
            seen.append('called')
            return ('devbox', 'user@devbox', h.HM, {'sample': h.HM})

        with patch.object(h.ds, 'conveyor_host', side_effect=fake_host):
            reply = h.ctl(h.act('dismiss', 'd0123456789ab'), jar)
        self.assertEqual(reply.status, 200, reply)
        # h.ctl() calls ds.conveyor_host() once, and Handler.control() calls its from-import binding once.
        self.assertEqual(len(seen), 2, 'Handler.control did not call patched ds.conveyor_host')
        for name in ('conveyor_host', 'role_of', 'read_store', 'HERE'):
            sentinel = object()
            with patch.object(h.ds, name, sentinel):
                self.assertIs(getattr(h.ds._handler, name), sentinel, f'_handler.{name} kept stale from-import copy')
        for name in ('HERE', 'MAX_ANSWER_BODY', 'answer_ok', 'drop_unsent', 'log_ruling', 'read_unsent', 'record_ledger'):
            sentinel = object()
            with patch.object(h.ds, name, sentinel):
                self.assertIs(getattr(h.ds._answer, name), sentinel, f'_answer.{name} kept stale from-import copy')


class WholeDismissControl(unittest.TestCase):
    # Issue 3858, D3. Bug it catches: control_ok or control_script did not wire whole-dismiss to
    # `conveyor.sh whole dismiss --by "Board user <user>" <issue>`, so Board Dismiss could not persist to whole.jsonl.
    def test_whole_dismiss_control_validation_and_script(self):
        self.assertTrue(h.ds.control_ok({'action': 'whole-dismiss', 'args': ['3801'], 'repo': 'sample'}))
        for bad in ([], ['0'], ['abc'], ['3801', '3802'], ['--by', 'x', '3801']):
            self.assertFalse(h.ds.control_ok({'action': 'whole-dismiss', 'args': bad, 'repo': 'sample'}), bad)
        script = h.ds.control_script('whole-dismiss', ['3801'], '/srv/main', '2026-12-20', record='/srv/rec', user='owner')
        self.assertIn("whole dismiss --by 'Board user owner' 3801", script)


class PushAnywayControl(unittest.TestCase):
    # Bugs it catches: the Board's Push anyway was refused or named nobody, the old one of a red suite still pushed, or a
    # press did not say which commit it showed, so a card that landed after it was pushed with no test.
    def test_push_anyway_control_validation_and_script(self):
        sha = 'ab' * 20
        self.assertTrue(h.ds.control_ok({'action': 'push-anyway', 'args': [sha], 'repo': 'sample'}))
        for action, args in (('push-anyway', []), ('push-anyway', ['--by']), ('push-anyway', [sha, sha]), ('push-anyway', [sha[:12]]),
                             ('full-test', ['anyway', '0123456789ab'])):
            self.assertFalse(h.ds.control_ok({'action': action, 'args': args, 'repo': 'sample'}), (action, args))
        script = h.ds.control_script('push-anyway', [sha], '/srv/main', '2026-12-20', record='/srv/rec', user='owner')
        self.assertRegex(script, rf"conveyor\.sh push-anyway --at {sha} --by 'Board user owner'$")


class DiffEndpoint(unittest.TestCase):
    CARD = 'c20261220T120000-sample-42'

    def test_diff_requires_auth(self):
        # Bug it catches: GET /diff bypassed authed() and exposed patches or spawned dashboard.sh without login.
        h.fresh()
        with patch.object(h.ds, 'run_script', side_effect=AssertionError('run_script called without auth')):
            reply = h.call('GET', f'/diff?repo=sample&card={self.CARD}', client='192.0.2.10')
        self.assertEqual(reply.status, 401, reply)

    def test_diff_rejects_invalid_repo_or_card(self):
        # Bug it catches: GET /diff accepted missing, malformed, or path-traversal repo/card values instead of 400.
        h.fresh()
        _, jar = h.login()
        bad_queries = [
            '/diff',
            f'/diff?card={self.CARD}',
            '/diff?repo=sample',
            f'/diff?repo=&card={self.CARD}',
            '/diff?repo=sample&card=',
            f'/diff?repo=bad%2Frepo&card={self.CARD}',
            f'/diff?repo=..%2Fsample&card={self.CARD}',
            f'/diff?repo=sample%0A&card={self.CARD}',
            '/diff?repo=sample&card=c1',
            '/diff?repo=sample&card=..%2Fx',
            f'/diff?repo=sample&card={self.CARD}%2Fx',
            f'/diff?repo=sample&card={self.CARD}%0A',
        ]
        with patch.object(h.ds, 'run_script', side_effect=AssertionError('run_script called for invalid query')):
            for url in bad_queries:
                reply = h.get(url, jar)
                self.assertEqual(reply.status, 400, f'{url}: {reply}')

    def test_diff_forwards_timeout_headers_and_errors(self):
        # Bug it catches: GET /diff dropped DONEWHEN_LIMIT, omitted Cache-Control: no-store, or masked subprocess errors.
        h.fresh()
        _, jar = h.login()
        seen = []
        payload = {'card': self.CARD, 'source': 'kept', 'files': [{'path': 'a.txt', 'added': 1, 'removed': 0}],
                   'diff': '--- a/a.txt\n+++ b/a.txt\n@@ -0,0 +1 @@\n+hi\n', 'truncated': False, 'totalBytes': 40}

        def fake_run(args, timeout, env=None, stdin=None):
            seen.append((args, timeout, env))
            return subprocess.CompletedProcess(args, 0, json.dumps(payload), '')

        with patch.object(h.ds, 'run_script', side_effect=fake_run):
            reply = h.get(f'/diff?repo=sample&card={self.CARD}', jar)
        self.assertEqual(reply.status, 200, reply)
        self.assertEqual(reply.headers.get('Cache-Control'), 'no-store')
        self.assertEqual(reply.json(), payload)
        self.assertEqual(len(seen), 1)
        args, timeout, env = seen[0]
        self.assertEqual(args, ['bash', os.path.join(h.SCRIPTS, 'dashboard.sh'), '--diff', 'sample', self.CARD])
        self.assertEqual(timeout, h.ds.DONEWHEN_LIMIT)
        self.assertEqual(env.get('CONVEYOR_DASHBOARD_DIR'), h.OUT)

        with patch.object(h.ds, 'run_script', side_effect=subprocess.TimeoutExpired('dashboard.sh', h.ds.DONEWHEN_LIMIT)):
            late = h.get(f'/diff?repo=sample&card={self.CARD}', jar)
        self.assertEqual(late.status, 502, late)
        self.assertIn(f'{h.ds.DONEWHEN_LIMIT} s', late.text)

        fail_run = subprocess.CompletedProcess(['bash'], 1, '', 'dashboard: devbox gave no diff: boom\n')
        with patch.object(h.ds, 'run_script', return_value=fail_run):
            bad = h.get(f'/diff?repo=sample&card={self.CARD}', jar)
        self.assertEqual(bad.status, 502, bad)
        self.assertIn('boom', bad.text)

    def _diff_fixture(self):
        tmp = os.path.realpath(tempfile.mkdtemp(prefix='dash-diff-'))
        self.addCleanup(shutil.rmtree, tmp, True)
        dash = os.path.join(h.SCRIPTS, 'dashboard.sh')
        repo = os.path.join(tmp, 'repo')
        out_dir = os.path.join(tmp, 'out')
        bin_dir = os.path.join(tmp, 'bin')
        cfg_dir = os.path.join(tmp, 'xdg', 'conveyor')
        home_dir = os.path.join(tmp, 'home')
        for d in (os.path.join(repo, '.conveyor'), out_dir, bin_dir, cfg_dir, home_dir):
            os.makedirs(d)
        env = dict(os.environ, HOME=home_dir, XDG_CONFIG_HOME=os.path.join(tmp, 'xdg'),
                   XDG_CACHE_HOME=os.path.join(tmp, 'cache'), XDG_DATA_HOME=os.path.join(tmp, 'data'),
                   XDG_STATE_HOME=os.path.join(tmp, 'state'), CONVEYOR_WORKSPACES=os.path.join(tmp, 'ws'),
                   CONVEYOR_SCRATCH=os.path.join(tmp, 'scratch'), CONVEYOR_MAIN=repo,
                   CONVEYOR_DASHBOARD_DIR=out_dir, CONVEYOR_HOST_OS='Linux')

        def run_diff(*args, path_prefix=None):
            call_env = dict(env)
            if path_prefix:
                call_env['PATH'] = path_prefix + os.pathsep + call_env.get('PATH', '')
            return subprocess.run(['bash', dash, '--diff', *args], env=call_env, capture_output=True, text=True, check=False)

        return tmp, repo, bin_dir, cfg_dir, env, run_diff

    def test_dashboard_sh_diff_forwards_locally(self):
        # Bug it catches: dashboard.sh --diff failed to forward locally to `conveyor.sh history diff`, or allowed
        # bad usage / unknown repo to succeed.
        _tmp, repo, _bin_dir, cfg_dir, env, run_diff = self._diff_fixture()

        def git(*args):
            subprocess.run(['git', '-C', repo, '-c', 'user.email=t@example.com', '-c', 'user.name=t', *args],
                           check=True, capture_output=True, text=True)

        git('init', '-q', '-b', 'main')
        Path(repo, 'a.txt').write_text('one\n', encoding='utf-8')
        git('add', 'a.txt')
        git('commit', '-q', '-m', 'base')
        conveyor_dir = os.path.join(h.ROOT, 'conveyor')
        if conveyor_dir not in sys.path:
            sys.path.insert(0, conveyor_dir)
            self.addCleanup(sys.path.remove, conveyor_dir)
        from pylib.tests import snapfix
        Path(repo, '.conveyor', 'project.json').write_text(json.dumps(snapfix.PACK), encoding='utf-8')
        st_dir = subprocess.run(['bash', os.path.join(h.ROOT, 'conveyor', 'conveyor.sh'), 'state-dir'],
                                env=env, check=True, capture_output=True, text=True).stdout.strip()
        kept_dir = os.path.join(st_dir, 'kept', self.CARD)
        os.makedirs(kept_dir)
        patch_text = 'diff --git a/a.txt b/a.txt\nindex 5626abf..f719efd 100644\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-one\n+two\n'
        Path(kept_dir, f'{self.CARD}.patch').write_text(patch_text, encoding='utf-8')
        Path(cfg_dir, 'host.json').write_text(json.dumps({'host': 'localbox', 'records': [{'repo': 'sample', 'main': repo}]}),
                                              encoding='utf-8')
        local_res = run_diff('sample', self.CARD)
        self.assertEqual(local_res.returncode, 0, local_res.stderr)
        local_data = json.loads(local_res.stdout)
        self.assertEqual(local_data['card'], self.CARD)
        self.assertEqual(local_data['source'], 'kept')
        self.assertEqual(local_data['files'], [{'path': 'a.txt', 'added': 1, 'removed': 1}])
        self.assertIn('+two', local_data['diff'])
        self.assertFalse(local_data['truncated'])
        self.assertEqual(run_diff('sample').returncode, 2)
        unknown = run_diff('nosuch', self.CARD)
        self.assertNotEqual(unknown.returncode, 0)
        self.assertEqual(unknown.stdout, '')

    def test_dashboard_sh_diff_forwards_over_ssh(self):
        # Bug it catches: dashboard.sh --diff left the card id unquoted over SSH, called ssh more than once, or
        # passed off empty/invalid host output as a diff.
        tmp, _repo, bin_dir, cfg_dir, env, run_diff = self._diff_fixture()
        ssh_log = os.path.join(tmp, 'ssh.log')
        ssh_out = os.path.join(tmp, 'ssh.out')
        ssh_stub = Path(bin_dir, 'ssh')
        ssh_stub.write_text('#!/usr/bin/env bash\nprintf \'%s\\n\' "$*" >> "$SSH_LOG"\ncat "$SSH_OUT"\n', encoding='utf-8')
        ssh_stub.chmod(0o755)
        env['SSH_LOG'] = ssh_log
        env['SSH_OUT'] = ssh_out
        Path(cfg_dir, 'host.json').write_text(
            json.dumps({'host': 'devbox', 'ssh': 'user@devbox', 'main': '/srv/cd',
                        'records': [{'repo': 'widgetshop', 'main': '/srv/cd'}]}),
            encoding='utf-8',
        )
        remote_payload = {'card': 'c1 x', 'source': 'landed', 'files': [{'path': 'b.sh', 'added': 2, 'removed': 0}],
                          'diff': '+a\n+b\n', 'truncated': False, 'totalBytes': 6}
        Path(ssh_out).write_text(json.dumps(remote_payload) + '\n', encoding='utf-8')
        ssh_res = run_diff('widgetshop', 'c1 x', path_prefix=bin_dir)
        self.assertEqual(ssh_res.returncode, 0, ssh_res.stderr)
        self.assertEqual(json.loads(ssh_res.stdout), remote_payload)
        calls = Path(ssh_log).read_text(encoding='utf-8').splitlines()
        self.assertEqual(len(calls), 1, calls)
        self.assertIn("CONVEYOR_MAIN='/srv/cd' bash '/srv/cd/conveyor/conveyor.sh' history diff 'c1 x'", calls[0])
        Path(ssh_out).write_text('', encoding='utf-8')
        empty_res = run_diff('widgetshop', self.CARD, path_prefix=bin_dir)
        self.assertNotEqual(empty_res.returncode, 0)
        self.assertEqual(empty_res.stdout, '')
        Path(ssh_out).write_text(json.dumps({'card': self.CARD, 'source': 'none'}) + '\n', encoding='utf-8')
        bad_res = run_diff('widgetshop', self.CARD, path_prefix=bin_dir)
        self.assertNotEqual(bad_res.returncode, 0)
        self.assertEqual(bad_res.stdout, '')

    def test_card_and_heals_accept_optional_cli_and_refuse_bad_shapes(self):
        # Bug it catches (#3917 E13): control_ok refused card Settings and Self-heals saves when the Board sent a CLI before the model.
        for args in (['20', 'builder', 'codex', 'gpt-6.1-sol', 'high'], ['20', 'builder', 'codex', 'gpt-6.1-sol'],
                     ['20', 'reviewer', 'gpt-6.1-sol', 'high'], ['20', 'judge', 'claude-opus-5-6'], ['20', 'builder', 'clear']):
            self.assertTrue(h.ds.control_ok({'action': 'card', 'args': args, 'repo': 'sample'}), args)
        for args in (['20', 'builder', 'badcli', 'gpt-6.1-sol', 'high'], ['20', 'builder', 'codex', 'clear'],
                     ['20', 'builder', 'codex', 'gpt-6.1-sol', 'loud'], ['20', 'builder', 'codex', 'gpt-6.1-sol', 'high', 'extra']):
            self.assertFalse(h.ds.control_ok({'action': 'card', 'args': args, 'repo': 'sample'}), args)
        for args in (['fix.fixer', 'codex', 'gpt-6.1-sol'], ['fix.fixer', 'codex', 'gpt-6.1-sol', 'high'],
                     ['check.first', 'gpt-5.5-mini', 'high'], ['fix.second', 'default']):
            self.assertTrue(h.ds.control_ok({'action': 'heals', 'args': args, 'repo': 'sample'}), args)
        for args in (['fix.judge', 'badcli', 'gpt-6.1-sol', 'high'], ['fix.judge', 'codex', 'default'],
                     ['fix.judge', 'codex', 'gpt-6.1-sol', 'loud'], ['fix.judge', 'codex', 'gpt-6.1-sol', 'high', 'extra']):
            self.assertFalse(h.ds.control_ok({'action': 'heals', 'args': args, 'repo': 'sample'}), args)


if __name__ == '__main__':
    unittest.main()

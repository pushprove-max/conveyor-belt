# SPDX-License-Identifier: Apache-2.0
"""Check that watch.Stream.run() watches every input read by snapinputs()."""
# unit: conveyor/pylib/watch.py
# unit: conveyor/commands/snapshot-inputs.sh
import json
import os
import queue
import shutil
import subprocess
import tempfile
import threading
import unittest
from unittest import mock

from pylib import watch
from pylib.tests.watchhelpers import Base


class Stop(BaseException):
    pass


class InputAsks(Base):
    # Bug caught (self-heals / live-feed-input-drift): snapinputs() and Stream.run() kept separate hand-written input
    # lists, and this test kept a third, so inputs added to snapinputs() (such as default-version, flaky.json,
    # release.hold, ghlimit, bench/swe/runs.jsonl, bench/swe/board.json) asked for no snapshot until IDLE_REFRESH.
    # The real run() loop runs here in a thread: a direct call cannot show which files its poll watches.
    def _engine_inputs(self, env):
        here = os.path.realpath(watch.HERE)
        with tempfile.NamedTemporaryFile(delete=False) as tf:
            out_path = tf.name
        self.addCleanup(lambda: os.path.exists(out_path) and os.unlink(out_path))
        script = (
            'out=$2; '
            'trap \'declare -F snapinputlist >/dev/null && snapinputlist && '
            'printf "%s\\0" "${SNAP_INPUTS[@]}" "__MATCHES__" "${SNAP_MATCHES[@]}" > "$out"\' EXIT; '
            '. "$1/conveyor.sh" snapshot --times >/dev/null 2>&1'
        )
        proc = subprocess.run(
            ['bash', '-c', script, 'snapinputlist', here, out_path],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            timeout=30,
            check=False,
        )
        with open(out_path, 'rb') as f:
            raw = f.read().decode('utf-8')
        parts = [p for p in raw.split('\0') if p]
        self.assertIn('__MATCHES__', parts, f'snapinputlist() failed (rc={proc.returncode}): {proc.stderr}')
        cut = parts.index('__MATCHES__')
        roots, matches = parts[:cut], parts[cut + 1:]
        self.assertTrue(roots, 'snapinputlist() returned no root paths')
        self.assertTrue(matches, 'snapinputlist() returned no match patterns')
        return roots, matches

    def test_each_snapshot_input_asks_for_a_snapshot(self):
        cfg = os.path.join(self.main, 'cfg')
        data = os.path.join(self.main, 'data')
        host = os.path.join(cfg, 'conveyor', 'host.json')
        own = os.path.join(self.main, 'own', 'map.json')
        os.makedirs(os.path.dirname(host), exist_ok=True)
        with open(host, 'w', encoding='utf-8') as f:
            json.dump({'stateDir': self.state}, f)
            f.write('\n')

        env = dict(
            os.environ,
            CONVEYOR_MAIN=self.main,
            CONVEYOR_CARDS=self.cards,
            XDG_CONFIG_HOME=cfg,
            XDG_DATA_HOME=data,
            XDG_CACHE_HOME=self.main,
        )
        roots, matches = self._engine_inputs(env)

        # Inputs skipped on purpose by Stream.run()'s Poll, each with its reason.
        skipped = {
            os.path.join(self.state, 'issuesread.json'): 'watched by github_files() in read_github(), not Poll',
            os.path.join(self.main, '.conveyor'): 'folder mtime only detects removals in snapinputs(); Poll detects file removals directly',
            os.path.join(self.state, 'bench', 'swe'): 'folder mtime is a fallback when KEPTRUNS is absent; putversions() writes versions.json there during builds',
        }
        # Directory roots that snapinputs() excludes as entries themselves and walks only for matched children.
        root_samples = {
            self.cards: [],
            os.path.join(self.state, 'testactions'): [os.path.join(self.state, 'testactions', 'plan.json')],
            os.path.join(self.state, 'github-checks'): [
                os.path.join(self.state, 'github-checks', 'card-job.json'),
                os.path.join(self.state, 'github-checks', 'card-setup.json'),
            ],
        }

        inputs = []
        seen = set()
        for path in roots:
            if path in skipped:
                continue
            targets = root_samples.get(path, [path])
            for target in targets:
                if target not in seen:
                    seen.add(target)
                    inputs.append(target)
        for pattern in matches:
            target = pattern.replace('*', 'c1')
            if target in skipped or target in seen:
                continue
            seen.add(target)
            inputs.append(target)
        if own not in seen:
            inputs.append(own)
        # Bug caught: the Foreman's picker that ended after the answer's step changed this file alone, so the Board said
        # "Question closed" until another change. snapinputs() does not list it: each print reads it (foremanstate()).
        inputs.append(os.path.join(self.state, 'auto', 'asked', 'blocked-c1.shut.json'))

        for path in inputs:
            os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(os.path.join(self.state, 'snapshot.live.json.map'), 'w', encoding='utf-8') as f:
            f.write(own + '\n')  # the map the kept build read (commands/snapshot.sh KEPTMAP)

        with mock.patch.dict(os.environ, {'XDG_DATA_HOME': data, 'XDG_CACHE_HOME': self.main}):
            s = watch.Stream(self.state, self.cards, self.main, host)
            self.addCleanup(shutil.rmtree, s.github, True)
            s.snapshots = lambda: None  # no snapshot is built
            s.githubs = s.first_github.set  # GitHub's first answer is in: the stream starts at once
            s.belt, s.models = {}, {}
            asked, done, check_loop = queue.Queue(), threading.Event(), s.check_loop

            def check(ask_ps):
                if done.is_set():
                    raise Stop
                return check_loop(ask_ps)

            def run():
                try:
                    s.run()
                except Stop:
                    pass

            s.ask, s.check_loop = lambda why: asked.put(why), check
            t = threading.Thread(target=run, daemon=True)
            missing = []
            with mock.patch.object(watch, 'REFRESH', 600), mock.patch.object(watch, 'IDLE_REFRESH', 600):
                t.start()
                try:
                    self.assertEqual(asked.get(timeout=10), 'start', 'run() did not start its stream')
                    for path in inputs:
                        if os.path.isdir(path):
                            missing.append(f'{path} (unexpected directory root, neither skipped nor mapped)')
                            continue
                        content = json.dumps({'stateDir': self.state, 'changed': True}) + '\n' if path == host else '{}\n'
                        with open(path, 'w', encoding='utf-8') as f:
                            f.write(content)
                        try:
                            got = asked.get(timeout=3)
                        except queue.Empty:
                            got = None
                        expected = {'control.json': 'control', 'loop.json': 'record'}
                        want = expected.get(os.path.basename(path), 'record') if os.path.dirname(path) == self.state else 'record'
                        if path == os.path.join(self.state, 'loop.json') and got == 'loop':
                            continue
                        if got != want:
                            missing.append(f'{path} (asked {got!r}, expected {want!r})')
                    # A mode patch must stream, but asking for a build here starts a publication loop.
                    with open(os.path.join(self.state, 'snapshot.live.json'), 'w', encoding='utf-8') as f:
                        f.write('{"control":{"mode":"pause"}}\n')
                    self.assertEqual(asked.get(timeout=10), 'kept', 'a publication should ask for a read only')
                finally:
                    done.set()
                    t.join(10)
            self.assertFalse(t.is_alive(), 'run() did not end in 10 s once the case was done')
            self.assertEqual(missing, [], 'snapinputs() inputs not watched by Stream.run() and not in skipped: ' + '; '.join(missing))


if __name__ == '__main__':
    unittest.main()

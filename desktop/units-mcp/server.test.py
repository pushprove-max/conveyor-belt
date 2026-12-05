# SPDX-License-Identifier: Apache-2.0
"""server.py, /units for Claude Desktop, over stdio as Desktop runs it: initialize, tools/list, tools/call units and
resources/read, with the project's installed fetch (hooks/units-fetch.sh) giving the fixture answer
fixtures/units-answer.txt and the Board's folder a weekly limit. The text must be the head /units prints for the same
answer and limit (hooks/sources.ts, run here by node), the tool must name the view,
and the structured content must carry each record's snapshot with its own fields."""
import base64
import datetime
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
FIXTURE = os.path.join(HERE, 'fixtures', 'units-answer.txt')
URI = 'ui://conveyor/units'
spec = importlib.util.spec_from_file_location('units_server', os.path.join(HERE, 'server.py'))
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)

# What /units prints for the answer: hooks/sources.ts tableText at 56 columns (/units' width where the session gives
# none), its head lines (as many as headerModel gives). Node loads sources.ts with its imports' .ts added.
HOOK = """export async function resolve(s, c, next) {
  try { return await next(s, c) } catch (e) { if (s.startsWith('.') && !/\\.[cm]?[jt]sx?$/.test(s)) return next(s + '.ts', c); throw e }
}"""
HEAD = """import { register } from 'node:module'
import { readFileSync } from 'node:fs'
register('./hook.mjs', import.meta.url)
const [root, fixture, limit] = process.argv.slice(2)
const s = await import(`${root}/hooks/sources.ts`)
const f = s.parseFetch(readFileSync(fixture, 'utf8'))
const st = { now: Date.now(), ...s.boardOf(f), limit: s.parseLimit(readFileSync(limit, 'utf8')), fast: f.fast, research: { state: 'none' }, foreman: s.foremanOf(f.foreman, '') }
process.stdout.write(s.tableText(st, 56).split('\\n').slice(0, s.headerModel(st, st.snap, 56).length).join('\\n'))
"""


def units_head(tmp, limit):
    for name, text in (('hook.mjs', HOOK), ('head.mjs', HEAD)):
        with open(os.path.join(tmp, name), 'w') as f:
            f.write(text)
    r = subprocess.run(['node', '--no-warnings', os.path.join(tmp, 'head.mjs'), ROOT, FIXTURE, limit],
                       capture_output=True, text=True, timeout=60, check=False)
    assert r.returncode == 0, f'sources.ts did not draw /units for {FIXTURE}: {r.stderr}'
    return r.stdout


class StdioSession(unittest.TestCase):
    """One server, one session: every case reads its answers."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        plugin, cls.checkout = os.path.join(cls.tmp, 'plugin'), os.path.join(cls.tmp, 'project')
        os.makedirs(os.path.join(plugin, 'desktop', 'units-mcp'))
        os.makedirs(os.path.join(plugin, 'hooks'))
        for f in ('server.py', 'view.html'):
            shutil.copy(os.path.join(HERE, f), os.path.join(plugin, 'desktop', 'units-mcp', f))
        # The Board's metrics read, which the server puts in the view (view_html).
        parts = os.path.join(plugin, '.claude', 'dashboard', 'parts')
        os.makedirs(parts)
        shutil.copy(os.path.join(ROOT, '.claude', 'dashboard', 'parts', 'metrics-read.js'), parts)
        # units.tsx, whose FEED_DIR script names the Board's folder for the server as for /units.
        shutil.copy(os.path.join(ROOT, 'hooks', 'units.tsx'), os.path.join(plugin, 'hooks', 'units.tsx'))
        home, data, board = (os.path.join(cls.tmp, d) for d in ('home', 'data', 'board'))
        # The project follows the plugin's main and this machine took COMMIT, installed under the data folder: /units
        # runs that install's fetch (units.tsx fetchPath). It gives the fixture answer, only when run as /units runs it
        # (in the checkout given, with no mode); the plugin's own fetch beside the server gives nothing.
        commit = '0123456789abcdef0123456789abcdef01234567'
        installed = os.path.join(data, 'conveyor', 'versions', commit, 'hooks')
        for d in (installed, os.path.join(cls.checkout, '.conveyor'), os.path.join(cls.checkout, '.git'), board,
                  os.path.join(home, '.config', 'systemd', 'user'), os.path.join(home, 'Library', 'LaunchAgents')):
            os.makedirs(d)
        for path, obj in (('.conveyor/project.json', {'plugin': {'follow': 'main'}}), ('.git/conveyor-engine.json', {'commit': commit})):
            with open(os.path.join(cls.checkout, path), 'w') as f:
                json.dump(obj, f)
        with open(os.path.join(installed, 'units-fetch.sh'), 'w') as f:
            f.write(f'[ "$PWD" = {json.dumps(cls.checkout)} ] && [ $# = 0 ] && cat {json.dumps(FIXTURE)}\n')
        with open(os.path.join(plugin, 'hooks', 'units-fetch.sh'), 'w') as f:
            f.write('exit 0\n')
        # The Board's job names its folder, which holds the weekly limit: 42.6% used, reset 3d 5h 30m from now (the
        # server reads the limit at the time it runs, so the reset is put well inside its hour).
        resets = datetime.datetime.now(datetime.UTC) + datetime.timedelta(days=3, hours=5, minutes=30)
        cls.limit = os.path.join(board, 'limit.json')
        with open(cls.limit, 'w') as f:
            json.dump({'limit': {'usedPct': 42.6, 'resetsAt': resets.strftime('%Y-%m-%dT%H:%M:%SZ')}}, f)
        with open(os.path.join(home, '.config', 'systemd', 'user', 'dashboard.service'), 'w') as f:
            f.write(f'Environment="CONVEYOR_DASHBOARD_DIR={board}"\n')
        with open(os.path.join(home, 'Library', 'LaunchAgents', 'com.conveyor.dashboard.plist'), 'w') as f:
            f.write('<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>ProgramArguments</key>'
                    '<array><string>/bin/bash</string><string>/x/scripts/dashboard.sh</string></array>'
                    f'<key>EnvironmentVariables</key><dict><key>CONVEYOR_DASHBOARD_DIR</key><string>{board}</string></dict></dict></plist>\n')
        env = {**os.environ, 'HOME': home, 'XDG_DATA_HOME': data}
        msgs = [{'id': 1, 'method': 'initialize', 'params': {'protocolVersion': '2025-06-18', 'capabilities': {}, 'clientInfo': {'name': 't', 'version': '0'}}},
                {'method': 'notifications/initialized'},
                {'id': 2, 'method': 'tools/list'},
                {'id': 3, 'method': 'tools/call', 'params': {'name': 'units', 'arguments': {}}},
                {'id': 4, 'method': 'resources/read', 'params': {'uri': URI}}]
        cls.sent = ''.join(json.dumps({'jsonrpc': '2.0', **m}) + '\n' for m in msgs)
        r = subprocess.run(['python3', os.path.join(plugin, 'desktop', 'units-mcp', 'server.py'), cls.checkout],
                           input=cls.sent, capture_output=True, text=True, timeout=60, check=False, env=env)
        cls.out = {m['id']: m for m in map(json.loads, r.stdout.splitlines())}
        cls.want_head = units_head(cls.tmp, cls.limit)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def result(self, i):
        self.assertIn('result', self.out.get(i, {}), f'no result for request {i} of {self.sent!r}: {self.out!r}')
        return self.out[i]['result']

    def test_initialize_answers_the_version(self):
        # Bug it catches: a server that does not answer initialize, or gives no tools or resources, is never asked for them.
        r = self.result(1)
        self.assertEqual((r['protocolVersion'], sorted(r['capabilities'])), ('2025-06-18', ['resources', 'tools']), f'initialize of {self.sent!r}')

    def test_tool_names_the_view(self):
        # Bug it catches: a tool that names no ui:// resource is shown as text, and Desktop draws no view.
        tools = self.result(2)['tools']
        self.assertEqual([(t['name'], t['_meta']['ui']['resourceUri']) for t in tools], [('units', URI)], f'tools/list of {self.sent!r}')

    def test_text_is_the_units_head(self):
        # Bug it catches: the Chat tab's text differs from what /units prints for the same fetch answer (the port of
        # sources.ts reads a field, adds the dollars or fits the line differently), says "weekly limit not read" where
        # the Board keeps a limit, or comes from the plugin's own fetch where the project has its engine installed.
        text = self.result(3)['content'][0]['text']
        self.assertEqual(text, self.want_head, f'tools/call units on {FIXTURE}, limit {self.limit}')
        self.assertIn('weekly limit 43% · resets 3d 5h', text, f'tools/call units on {FIXTURE}, limit {self.limit}')
        self.assertEqual(self.result(3)['structuredContent']['limitLine'], 'weekly limit 43% · resets 3d 5h', f'tools/call units, limit {self.limit}')

    def test_structured_content_carries_each_snapshot(self):
        # Bug it catches: the view gets fields renamed or dropped by the port, not the snapshot's own.
        c = self.result(3)['structuredContent']
        with open(FIXTURE) as f:
            lines = [ln.split('\t', 1) for ln in f.read().splitlines()]
        want = [{'repo': repo, 'snapshot': json.loads(j)} for repo, j in lines[lines.index(['host', 'buildbox\tlocal\t0']) + 1:]]
        self.assertEqual(c['records'], want, f'tools/call units on {FIXTURE}')
        self.assertEqual((c['host']['name'], c['own'], c['foreman'][-1], c['note']), ('buildbox', 'bakery', 'listening', ''), f'tools/call units on {FIXTURE}')

    def test_structured_content_gives_each_belt_cards_step_bar(self):
        # Bug it catches: the Chat view gets no step, steps done or steps in all for a belt card, so it draws no bar,
        # or gets them in another order or for another project's card than the snapshots give. #436's step "test" is
        # no step key of the engine's ("tests"): /units draws no bar for it, and the view none either.
        def bar(repo, card, step, done, review, at):
            return {'repo': repo, 'card': card, 'step': step, 'done': done, 'steps': 6, 'review': review, 'stepAt': at}
        self.assertEqual(self.result(3)['structuredContent']['belt'], [
            bar('bakery', 'c20261126T132410-bakery-431', 'Fix', 2, 2, '2026-11-26T19:10:00Z'),
            bar('bakery', 'c20261126T135100-bakery-436', None, 0, 1, '2026-11-26T19:09:00Z'),
            bar('bakery', 'c20261126T125800-bakery-429', 'Push', 5, 2, '2026-11-26T19:11:09Z'),
            bar('gadgetlab', 'c20261126T140500-gadgetlab-88', 'Build', 0, None, '2026-11-26T19:05:00Z'),
        ], f'tools/call units on {FIXTURE}')

    def test_resource_is_the_view(self):
        # Bug it catches: the ui:// resource is not view.html, or not marked as an MCP App, so Desktop draws nothing; or
        # it lacks the Board's metrics read in place of its marker, so the view's Metrics has no read to draw from.
        c = self.result(4)['contents']
        with open(os.path.join(HERE, 'view.html')) as f:
            view = f.read()
        with open(os.path.join(ROOT, '.claude', 'dashboard', 'parts', 'metrics-read.js')) as f:
            part = f.read()
        want = view.replace('<script data-part="metrics-read"></script>', f'<script>\n{part}</script>')
        self.assertNotEqual(want, view, 'view.html has the metrics-read marker')
        self.assertEqual([(x['uri'], x['mimeType'], x['text']) for x in c], [(URI, 'text/html;profile=mcp-app', want)], f'resources/read of {self.sent!r}')
        # Bug it catches: the view does not ask for the clipboard, so a host that grants it only when asked leaves
        # every Copy button saying Not copied.
        self.assertEqual([x.get('_meta', {}).get('ui', {}).get('permissions') for x in c], [{'clipboardWrite': {}}], f'resources/read of {self.sent!r}')


def track(states, at):
    return {'steps': [{'name': n, 'state': st} for n, st in zip(server.STEP_NAMES, states)], 'at': at}


class StepBar(unittest.TestCase):
    """A belt card's step and bar figures, as /units draws them (sources.ts stepBars)."""

    def check(self, card, test_skip, want):
        got = server.step_bar(card, test_skip)
        self.assertEqual((got['step'], got['done'], got['steps']), want, f'step_bar of {card!r}, testSkip {test_skip}')
        return got

    def test_a_card_at_review_in_round_1_is_step_2_of_6(self):
        # Bug it catches: the round or the time is lost, or the steps done count the current step.
        got = self.check({'card': 'c1', 'step': 'review', 'review': 1, 'stepAt': '2026-11-26T19:01:00Z'}, False, ('Review', 1, 6))
        self.assertEqual((got['card'], got['review'], got['stepAt']), ('c1', 1, '2026-11-26T19:01:00Z'), 'step_bar of a card at review')

    def test_a_project_that_skips_test_has_5_steps(self):
        # Bug it catches: a project with the rule Skip the Test step shows its cards out of 6, or counts the skipped
        # Test as a step done.
        t = track(['done', 'done', 'done', 'skipped', 'now', 'todo'], 4)
        self.check({'step': 'landing', 'track': t}, True, ('Land', 3, 5))
        self.check({'step': 'landing', 'track': t}, False, ('Land', 4, 6))

    def test_the_track_counts_the_steps_done_not_the_steps_before(self):
        # Bug it catches: a Test before the first Review counts Review and Fix as done (every step before the one that
        # runs), so the bar says step 4 of 6 for a card with two steps done.
        self.check({'step': 'tests', 'track': track(['done', 'todo', 'todo', 'now', 'todo', 'todo'], 3)}, False, ('Test', 1, 6))

    def test_the_tracks_current_step_wins_over_a_step_name_that_is_no_step(self):
        # Bug it catches: the step taken from the card's step name alone (STEP_AT) and not from the track's at. A live
        # proof run names its step `proof` (snapbelt.py), which is no step key, and its track puts it on Build
        # (track.py), so that card lost its bar.
        self.check({'step': 'proof', 'track': track(['now', 'todo', 'todo', 'todo', 'todo', 'todo'], 0)}, False, ('Build', 0, 6))

    def test_odd_cards_give_no_step_or_fall_back_to_the_cards_step(self):
        # Bug it catches: an unknown step, a track of another shape or a track with no step in progress gives a bar
        # for a step the card does not name, or raises.
        self.check({}, False, (None, 0, 6))
        self.check({'step': 'waiting', 'review': True, 'stepAt': 5}, False, (None, 0, 6))
        self.assertEqual([server.step_bar({'review': True, 'stepAt': 5}, False)[k] for k in ('card', 'review', 'stepAt')], ['', None, None])
        five = {'steps': track(['done'] * 6, 0)['steps'][:5], 'at': 0}
        self.check({'step': 'fix', 'track': five}, False, ('Fix', 2, 6))
        for at in (None, 1.5, -1, 6, True):
            self.check({'step': 'fix', 'track': track(['done', 'done', 'now', 'todo', 'todo', 'todo'], at)}, False, ('Fix', 2, 6))

    def test_belt_bars_keeps_the_records_order_with_each_repo(self):
        # Bug it catches: a second project's cards take the first project's testSkip, or an empty belt gives a row.
        a = {'belt': [{'card': 'a1', 'step': 'build'}], 'testSkip': True}
        b = {'belt': [{'card': 'b1', 'step': 'fix'}, {'card': 'b2', 'step': 'push'}]}
        got = [(x['repo'], x['card'], x['steps']) for x in server.belt_bars([('a', a), ('e', {'belt': []}), ('b', b)])]
        self.assertEqual(got, [('a', 'a1', 5), ('b', 'b1', 6), ('b', 'b2', 6)], 'belt_bars of records a (testSkip), e (no belt) and b')


class NeedPaths(unittest.TestCase):
    """Each needs-you card's paths in the structured content, as the snapshot gives them."""

    def test_each_card_keeps_its_own_paths_with_its_repo(self):
        # Bug it catches: a second project's card takes the first one's paths, a waiting card's paths are lost, or a
        # card with none (missing, an empty list or not a list) gives an entry.
        t = {'label': 'test', 'path': 't.sh', 'line': 3}
        a = {'needsYou': {'waiting': [{'card': 'a1', 'paths': [{'label': 'changed', 'path': 'x.js', 'line': None}]}],
                          'blocked': [{'card': 'a2', 'paths': [t]}, {'card': 'a3', 'paths': []}, {'card': 'a4'}, {'card': 'a5', 'paths': 'x'}]}}
        b = {'needsYou': {'waiting': [], 'blocked': [{'card': 'b1', 'paths': [t, t]}]}}
        got = [(x['repo'], x['card'], [p['path'] for p in x['paths']]) for x in server.need_paths([('a', a), ('b', b)])]
        self.assertEqual(got, [('a', 'a1', ['x.js']), ('a', 'a2', ['t.sh']), ('b', 'b1', ['t.sh', 't.sh'])], 'need_paths of records a and b')

    def test_a_card_waiting_for_your_decision_keeps_its_paths(self):
        # Bug it catches: a card that waits for the owner's decision (needsYou.asks) loses its .out log path, so Chat
        # shows no path and no Copy button for it; an ask with no paths gives an entry.
        log = {'label': 'log', 'path': 'c1-3.out', 'line': None}
        a = {'needsYou': {'asks': [{'card': 'a0', 'paths': [log]}, {'card': 'a9', 'paths': []}, {'card': 'a8'}],
                          'waiting': [{'card': 'a1', 'paths': [{'label': 'changed', 'path': 'x.js', 'line': None}]}], 'blocked': []}}
        got = [(x['repo'], x['card'], [p['path'] for p in x['paths']]) for x in server.need_paths([('a', a)])]
        self.assertEqual(got, [('a', 'a0', ['c1-3.out']), ('a', 'a1', ['x.js'])], 'need_paths of a record with two asks and a waiting card')

    def test_a_snapshot_with_asks_that_are_not_a_list_of_cards_cannot_be_read(self):
        # Bug it catches: asks of a shape the view does not understand (a string, a list of strings) crash the tool or
        # draw a card from it; a snapshot of an engine with no asks is refused.
        base = {'needsYou': {'waiting': [], 'blocked': []}, 'belt': [], 'landed': [], 'queue': {}, 'cost': {}}
        snap = lambda asks: json.dumps({**base, 'needsYou': {**base['needsYou'], **asks}})
        self.assertIsNotNone(server.read_snapshot(snap({})), 'a snapshot with no asks')
        self.assertIsNotNone(server.read_snapshot(snap({'asks': [{'card': 'a0'}, {'card': 'a1'}]})), 'a snapshot with two asks')
        self.assertIsNone(server.read_snapshot(snap({'asks': 'x'})), 'a snapshot whose asks is a string')
        self.assertIsNone(server.read_snapshot(snap({'asks': ['a0']})), 'a snapshot whose asks is a list of strings')


def png(size, side=8):
    """A PNG's head (signature, IHDR of side px a side) padded to size bytes: what png_b64 checks."""
    head = server.PNG_HEAD + side.to_bytes(4, 'big') * 2
    return head + b'\0' * (size - len(head))


BEFORE, AFTER, OLD = ('a' * 40 + '.png'), ('b' * 40 + '.png'), ('c' * 40 + '.png')
BASE = '4958fb6' + '0' * 33


def waiting(card, patch='p1', kept='p1', shots=None, base=BASE):
    """A card waiting for a yes, with the shots kept for patch kept (snapshot yesshots)."""
    s = {'patch': kept, 'shots': [{'file': AFTER, 'beforeFile': BEFORE}] if shots is None else shots}
    return {'card': card, 'patch': patch, 'shots': {**s, **({'baseCommit': base} if base else {})}}


class Pictures(unittest.TestCase):
    """Each visible-change card's Before and After pictures in the structured content (pictures)."""

    def test_a_card_has_its_two_pictures_and_the_alt_of_one_over_400_kb(self):
        # Bug it catches (#2868 D5): the Chat view shows no picture of a visible change, so the owner approves it
        # unseen; or a picture over 400 KB goes in the structured content and its alt does not show.
        # The sizes are the issue's 400 KB, not server.PIC_BYTES: a wrong limit grows its own inputs with it.
        files = {BEFORE: png(1000), AFTER: png(400 * 1024 + 1)}
        j = {'needsYou': {'waiting': [waiting('a1')], 'blocked': []}}
        got = server.pictures([('a', j)], lambda repo, card, f: files[f] if (repo, card) == ('a', 'a1') else None)
        self.assertEqual(got, [{'repo': 'a', 'card': 'a1',
                                'before': {'alt': 'Before: 4958fb6', 'png': base64.b64encode(files[BEFORE]).decode()},
                                'after': {'alt': "After: the card's change", 'png': None}}], 'pictures of a1')
        # The size limit is the raw file's: 400 KB is in, one byte more is out.
        self.assertIsNotNone(server.png_b64(png(400 * 1024)), 'a PNG of 400 KB')

    def test_a_picture_that_cannot_show_gives_its_alt(self):
        # Bug it catches: a file that is not a PNG, a picture not found, shots of an older patch, a Before with no
        # base commit (it could show any earlier main), or a card with no shots draws a picture or no alt.
        files = {BEFORE: b'GIF89a' + b'\0' * 100, AFTER: png(100)}
        read = lambda repo, card, f: files.get(f)
        j = {'needsYou': {'waiting': [waiting('t1'), waiting('t2', patch='p2'), waiting('t3', base=None), {'card': 't4'},
                                      waiting('t5', shots=[{'file': 'x.png'}, {'file': OLD}, {'file': AFTER, 'beforeFile': BEFORE}])],
                          'blocked': [waiting('t6')]}}
        got = [(x['card'], x['before'], x['after']['png'] is not None) for x in server.pictures([('a', j)], read)]
        none = {'alt': 'Before: none taken', 'png': None}
        self.assertEqual(got, [
            ('t1', {'alt': 'Before: 4958fb6', 'png': None}, True),  # its Before is a GIF
            ('t2', none, False),  # shots kept for patch p1, the patch is p2 now
            ('t3', none, True),  # no base commit: no Before
            ('t4', none, False),  # no shots kept
            ('t5', {'alt': 'Before: 4958fb6', 'png': None}, True),  # the pair with a Before, not the first file (OLD)
        ], 'pictures of t1 to t5; t6 is blocked, not waiting for a yes')

    def test_two_projects_keep_their_own_cards_pictures(self):
        # Bug it catches: a second project's card takes the first one's picture, or is read under the wrong repo.
        asked = []
        read = lambda repo, card, f: asked.append((repo, card, f)) or (png(50) if repo == 'b' else None)
        recs = [('a', {'needsYou': {'waiting': [waiting('a1')], 'blocked': []}}), ('b', {'needsYou': {'waiting': [waiting('b1')], 'blocked': []}})]
        got = [(x['repo'], x['card'], x['after']['png'] is not None) for x in server.pictures(recs, read)]
        self.assertEqual(got, [('a', 'a1', False), ('b', 'b1', True)])
        self.assertEqual(asked, [('a', 'a1', BEFORE), ('a', 'a1', AFTER), ('b', 'b1', BEFORE), ('b', 'b1', AFTER)])

    def test_kept_pictures_are_read_once_and_a_missing_one_a_minute_later(self):
        # Bug it catches: each 30 s read of the view runs the fetch again for every picture (over ssh for a build
        # machine); a picture that did not come is never asked for again; a card that needs you no more keeps its
        # pictures in the server for its life.
        asked, have = [], {AFTER: png(50)}
        pics = server.Pics(lambda repo, card, f: asked.append(f) or have.get(f))
        for now in (0, 30, 59):
            get = pics.reader(now)
            self.assertEqual((get('a', 'a1', AFTER), get('a', 'a1', BEFORE)), (png(50), None), f'the read at {now} s')
            pics.done()
        self.assertEqual(asked, [AFTER, BEFORE], 'the reads up to 59 s: each file once')
        have[BEFORE] = png(60)
        get = pics.reader(60)
        self.assertEqual(get('a', 'a1', BEFORE), png(60), 'the Before at 60 s, asked for again')
        pics.done()
        self.assertEqual(asked, [AFTER, BEFORE, BEFORE])
        pics.reader(61)
        pics.done()
        self.assertEqual(pics.kept, {}, 'a call that asks for no picture keeps none')

    def test_read_shot_asks_the_fetchs_file_mode_and_only_a_fetch_that_has_one(self):
        # Bug it catches: the picture is not found where /units finds it (the fetch's file mode, which copies it from
        # a build machine), or an older fetch with no file mode runs a whole fetch for each picture.
        with tempfile.TemporaryDirectory() as tmp:
            fetch, shot, args = (os.path.join(tmp, f) for f in ('units-fetch.sh', 'shot.png', 'args'))
            with open(shot, 'wb') as f:
                f.write(png(server.PIC_BYTES + 10))
            with open(fetch, 'w') as f:
                f.write(f'mode=$1; shift\nif [ "$mode" = file ]; then printf "%s|" "$PWD" "$@" > {args}; echo {shot}; fi\n')
            got = server.read_shot(fetch, tmp, 'bakery', 'c1-412', BEFORE)
            self.assertEqual(len(got), server.PIC_BYTES + 1, 'the bytes read: one more than a picture may have, no more')
            with open(args) as f:
                self.assertEqual(f.read(), f'{tmp}|bakery|c1-412|shot|{BEFORE}|', 'the fetch run, in the checkout')
            os.remove(args)
            with open(fetch, 'w') as f:
                f.write(f'touch {args}; echo {shot}\n')
            self.assertIsNone(server.read_shot(fetch, tmp, 'bakery', 'c1-412', BEFORE), 'a fetch with no file mode')
            self.assertFalse(os.path.exists(args), 'a fetch with no file mode is not run')


class FetchPath(unittest.TestCase):
    def test_a_commit_that_is_no_full_id_runs_the_plugins_own_fetch(self):
        # Bug it catches: a pinned commit that is not a full id ('../..') names a path outside versions/, and the
        # server runs a script from there.
        with tempfile.TemporaryDirectory() as tmp:
            for d in ('.conveyor', 'hooks', 'conveyor/versions'):
                os.makedirs(os.path.join(tmp, d))
            # The script the commit '../..' names: tmp/conveyor/versions/../../hooks/units-fetch.sh.
            open(os.path.join(tmp, 'hooks', 'units-fetch.sh'), 'w').close()
            with open(os.path.join(tmp, '.conveyor', 'project.json'), 'w') as f:
                json.dump({'plugin': {'commit': '../..'}}, f)
            got = server.fetch_path(tmp, {'XDG_DATA_HOME': tmp})
        self.assertEqual(got, server.HERE.parents[1] / 'hooks' / 'units-fetch.sh', 'fetch_path with plugin.commit "../.."')


def fu(card, **over):
    return {'card': card, 'title': card, 'cardKind': 'followup', 'priority': 'P2', 'held': False, 'waitsFor': [], 'rule': None, **over}


# The snapshot of /units' follow-ups case (hooks/units-followups.test.tsx): 2 follow-ups on the belt (c9-l landed, c4-5
# is none), c9-y pinned first, c9-z held, c9-a again (counted on the belt once), c9-r and c9-e that a rule skips (an
# empty rule object is a rule, as in JavaScript), c9-w that waits on #20, c9-h held and skipped, c9-t of another kind,
# and #20 a queued follow-up issue beside a plain one: follow-ups 6 (2 on the belt · 2 queued · 1 held).
FU = {
    'needsYou': {'waiting': [], 'blocked': []}, 'landed': [], 'cost': {'today': 84.1}, 'control': {'order': ['c9-y']},
    'belt': [{'card': 'c9-a', 'issue': 0, 'followup': True, 'landed': False}, {'card': 'c9-l', 'issue': 0, 'followup': True, 'landed': True},
             {'card': 'c4-5', 'issue': 5, 'followup': False}, {'card': 'c9-41', 'issue': 41, 'followup': True}],
    'queue': {'next': [{'issue': 20, 'followup': True}, {'issue': 51, 'followup': False}],
              'cards': [fu('c9-x'), fu('c9-z', held=True), fu('c9-y'), fu('c9-a'), fu('c9-r', rule='follow-ups'), fu('c9-e', rule={}),
                        fu('c9-w', waitsFor=[20]), fu('c9-h', held=True, rule='follow-ups'), fu('c9-t', cardKind='test')]},
}
NONE = {'needsYou': {'waiting': [], 'blocked': []}, 'landed': [], 'cost': {}, 'belt': [], 'queue': {}}
LIMIT = 'weekly limit 62% · resets 1d 4h'


class FollowupsHead(unittest.TestCase):
    """The head's follow-ups figures, as /units gives them (sources.ts followParts and headerModel)."""

    def test_counts_each_follow_up_once_as_units_does(self):
        # Bug it catches: the port counts a landed, rule-skipped, waiting or other-kind card, counts a card on the belt
        # and in the queue twice, or reads an empty rule object as no rule, so its figures differ from /units'.
        self.assertEqual(server.followups_of(FU), (2, 2, 1, 1), f'followups_of on {FU!r}')

    def test_counts_the_whole_pick_order_once_and_skips_a_card_that_waits_for_a_release(self):
        # Bug it catches: the port reads only queue.next (the first ten issues) and drops queue.order, counts an issue
        # that is in both lists twice, or counts a follow-up card that waits for a release (pick passes it over).
        first = [{'issue': n, 'followup': n == 3} for n in range(1, 11)]
        rec = {**NONE, 'queue': {'next': first, 'order': [*first, {'issue': 30, 'followup': True}, {'issue': 31, 'followup': False}],
                                 'cards': [fu('c9-x'), fu('c9-v', release='1.4.0')]}}
        self.assertEqual(server.followups_of(rec), (0, 1, 0, 2), f'followups_of on {rec!r}')

    def test_two_records_add_up_and_none_gives_no_line(self):
        # Bug it catches: a second record's follow-ups are dropped, or a board with none (no cards, no control record)
        # still shows a follow-ups line or fails to read.
        self.assertEqual(server.follow_parts([('a', FU), ('b', FU)]), ['follow-ups 12 (4 on the belt', '4 queued', '2 held)'], 'two records of FU')
        self.assertEqual(server.follow_parts([('a', NONE)]), [], f'follow_parts on {NONE!r}')
        self.assertEqual(server.follow_parts([]), [], 'follow_parts with no record')

    def test_figures_go_beside_the_counts_or_on_a_line_of_their_own(self):
        # Bug it catches: the figures are dropped, or cut the weekly limit where they do not fit beside the counts.
        wide = server.head_lines('buildbox', [('a', FU)], False, LIMIT, 120)[-1]
        self.assertTrue(wide.startswith(LIMIT) and wide.endswith('4 on belt · 2 queued · follow-ups 6 (2 on the belt · 2 queued · 1 held)'),
                        f'head_lines of FU at 120: {wide!r}')
        narrow = server.head_lines('buildbox', [('a', FU)], False, LIMIT, 56)[-2:]
        self.assertEqual([narrow[0].split()[:4], narrow[1]], [['weekly', 'limit', '62%', '·'], 'follow-ups 6 (2 on the belt · 2 queued · 1 held)'],
                         f'head_lines of FU at 56: {narrow!r}')
        self.assertEqual(server.wrap_parts(['follow-ups 6 (2 on the belt', '2 queued', '1 held)'], 30),
                         ['follow-ups 6 (2 on the belt', '  2 queued · 1 held)'], 'wrap_parts at 30')


class NoAnswer(unittest.TestCase):
    def test_a_fetch_that_did_not_run_gives_the_reason_and_no_record(self):
        # Bug it catches: a failed fetch reads as an empty board, so the view would drop its last good data for it.
        r = server.units(None, datetime.datetime(2026, 11, 26, 19, 12, tzinfo=datetime.UTC))
        self.assertEqual((r['content'][0]['text'], r['structuredContent']['records']),
                         ('units: the Conveyor snapshot cannot be read (the fetch did not run)', []), 'units(None)')


class ViewHtml(unittest.TestCase):
    def test_a_view_it_cannot_fill_is_an_error_not_a_view_with_no_read(self):
        # Bug it catches: a view with no marker, two markers or no metrics read beside it is given as it is, and its
        # Metrics then draws from no read (the view's script stops) instead of the read failing with why.
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        here = os.path.join(tmp, 'desktop', 'units-mcp')
        os.makedirs(here)
        old = server.HERE
        self.addCleanup(setattr, server, 'HERE', old)
        server.HERE = server.Path(here)
        marker = '<script data-part="metrics-read"></script>'
        for view, has_part, want in [(f'<p>{marker}</p>', False, OSError), ('<p></p>', True, ValueError), (marker * 2, True, ValueError)]:
            with open(os.path.join(here, 'view.html'), 'w') as f:
                f.write(view)
            if has_part:
                os.makedirs(os.path.join(tmp, '.claude', 'dashboard', 'parts'), exist_ok=True)
                with open(os.path.join(tmp, '.claude', 'dashboard', 'parts', 'metrics-read.js'), 'w') as f:
                    f.write('globalThis.X = 1\n')
            with self.assertRaises(want, msg=f'view_html of view.html {view!r} with the part {has_part}'):
                server.view_html()
        with open(os.path.join(here, 'view.html'), 'w') as f:
            f.write(f'<p>{marker}</p>')
        self.assertEqual(server.view_html(), '<p><script>\nglobalThis.X = 1\n</script></p>', 'view_html of one marker')


if __name__ == '__main__':
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""Scoping tests for dashboard_server_feed.py Events: project-scoped snapshot and incremental panel events,
cross-project Rules model names, open-issue splits, and compact Self-heals summaries."""
import json
import unittest

import dashboard_handlers as dh


class SnapshotModelNames(unittest.TestCase):
    def test_snapshot_keeps_each_projects_model_names(self):
        # Bug it catches: the snapshot event left out other projects' Rules part (others empty), so the Belt named a
        # card of project b by the shown project a's pack; it keeps each project's names (modelNames) for modelName.
        rules = {'repo': 'a', 'repos': ['a', 'b'], 'prices': {'overrides': {'m1': {'name': 'Alpha'}}, 'names': {}, 'rates': {}},
                 'others': {'b': {'repo': 'b', 'prices': {'overrides': {'m1': {'name': 'Beta'}}, 'names': None}}}}
        data = {'updatedAt': '2026-12-08T00:00:00Z', 'panels': {'rules': {'error': None, 'data': rules}}}
        body = dh.ds.Events(data, {'rules': 1}).event('snapshot', 'a').decode()
        got = json.loads(body.split('data: ', 1)[1])['panels']['rules']['data']
        want = {'a': {'overrides': {'m1': {'name': 'Alpha'}}, 'names': {}}, 'b': {'overrides': {'m1': {'name': 'Beta'}}, 'names': None}}
        self.assertEqual((got['others'], got.get('modelNames')), ({}, want), f'snapshot of project a: rules data {got!r}')

    def test_snapshot_sends_heals_summary_and_omits_heals_list(self):
        # Bug it catches (#3549): shown_only() stripped heals without attaching a compact active-entry summary, forcing
        # non-Self-heals tabs to eagerly fetch GET /part?tab=heals on startup just to paint the badge.
        heals = [
            {'repo': 'sample', 'entries': [{'id': 'a1'}, {'id': 'a2'}],
             'docs': {'entries': [{'id': 'd1'}]}, 'dropped': [{'id': 'x1'}]},
            {'repo': 'widgetshop', 'entries': [{'id': 'b1'}, None]},
            {'repo': 'emptyrepo', 'entries': []},
        ]
        data = {'updatedAt': '2026-12-16T00:00:00Z', 'panels': {
            'board': {'error': None, 'data': {'repo': 'sample', 'repos': ['sample', 'widgetshop', 'emptyrepo'], 'others': {}}},
            'declined': {'error': None, 'data': {'lines': [{'id': 'l1'}], 'rest': [], 'heals': heals}},
        }}
        for repo in ('sample', 'widgetshop'):
            body = dh.ds.Events(data, {'board': 1, 'declined': 1}).event('snapshot', repo).decode()
            got = json.loads(body.split('data: ', 1)[1])['panels']['declined']['data']
            self.assertNotIn('heals', got, f'snapshot of {repo} must omit full heals list')
            self.assertEqual(got['lines'], [{'id': 'l1'}])
            self.assertEqual(got.get('healsSummary'), {'active': 3, 'byRepo': {'sample': 2, 'widgetshop': 1, 'emptyrepo': 0}},
                             f'snapshot of {repo}: healsSummary {got!r}')
        # Full heals list stays intact for GET /part?tab=heals.
        part = dh.ds.part_of(data['panels'], 'sample', 'heals')
        self.assertEqual(part['declined']['data']['heals'], heals)
        # Empty heals list still carries a zero summary; missing heals list carries no fabricated summary.
        empty_data = {'updatedAt': '2026-12-16T00:00:00Z', 'panels': {'declined': {'error': None, 'data': {'lines': [], 'heals': []}}}}
        empty_got = json.loads(dh.ds.Events(empty_data, {'declined': 1}).event('snapshot', None).decode().split('data: ', 1)[1])['panels']['declined']['data']
        self.assertEqual(empty_got, {'lines': [], 'healsSummary': {'active': 0, 'byRepo': {}}})
        no_heals = {'updatedAt': '2026-12-16T00:00:00Z', 'panels': {'declined': {'error': None, 'data': {'lines': []}}}}
        no_heals_got = json.loads(dh.ds.Events(no_heals, {'declined': 1}).event('snapshot', None).decode().split('data: ', 1)[1])['panels']['declined']['data']
        self.assertNotIn('healsSummary', no_heals_got)

    def test_panel_event_scopes_project_parts_model_names_and_heals_summary(self):
        # Bug it catches (#3550): Events.event('panel', ...) sent untrimmed others on PROJECT_PARTS and full heals
        # (including dropped/docs) on declined instead of applying the same scoping as snapshot events.
        heals = [
            {'repo': 'sample', 'entries': [{'id': 'a1'}], 'docs': {'entries': [{'id': 'd1'}]}, 'dropped': [{'id': 'x1'}]},
            {'repo': 'widgetshop', 'entries': [{'id': 'b1'}], 'dropped': []},
        ]
        board = {'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'queue': [{'issue': 1}],
                 'open': {'split': {'queued': 3, 'you': 1, 'labelOrRule': 2}},
                 'others': {'widgetshop': {'repo': 'widgetshop', 'queue': [{'issue': 2}],
                                           'open': {'split': {'queued': 4, 'you': 0, 'labelOrRule': 1}}}}}
        rules = {'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'cores': {'slots': 2},
                 'prices': {'overrides': {'m1': {'name': 'Alpha'}}, 'names': {}},
                 'others': {'widgetshop': {'repo': 'widgetshop', 'prices': {'overrides': {'m1': {'name': 'Beta'}}, 'names': {}}}}}
        data = {'updatedAt': '2026-12-16T00:00:00Z', 'panels': {
            'board': {'error': None, 'data': board},
            'rules': {'error': None, 'data': rules},
            'declined': {'error': None, 'data': {'lines': [{'id': 'l1'}], 'heals': heals}},
            'tests': {'error': 'boom', 'data': None},
        }}
        ev = dh.ds.Events(data, {'board': 2, 'rules': 3, 'declined': 4, 'tests': 5})

        def parse(b):
            return json.loads(b.decode().split('data: ', 1)[1])

        b_w = parse(ev.event('panel', 'board', 'widgetshop'))
        b_s = parse(ev.event('panel', 'board', 'sample'))
        b_g = parse(ev.event('panel', 'board', 'ghost'))
        want_splits = {'sample': {'queued': 3, 'you': 1, 'labelOrRule': 2},
                       'widgetshop': {'queued': 4, 'you': 0, 'labelOrRule': 1}}
        self.assertEqual((b_w['id'], b_w['rev'], b_w['part']['data']),
                         ('board', 2, {'repo': 'widgetshop', 'repos': ['sample', 'widgetshop'], 'queue': [{'issue': 2}],
                                       'open': {'split': {'queued': 4, 'you': 0, 'labelOrRule': 1}},
                                       'others': {}, 'openSplits': want_splits}))
        self.assertEqual((b_s['part']['data']['repo'], b_s['part']['data']['others'], b_s['part']['data']['openSplits']),
                         ('sample', {}, want_splits))
        self.assertEqual((b_g['part']['data']['repo'], b_g['part']['data']['others'], b_g['part']['data']['openSplits']),
                         ('sample', {}, want_splits))
        # Missing open.split for a project still records an empty split entry so head.js shows a dash instead of a partial sum.
        missing_split = {'updatedAt': 't', 'panels': {'board': {'error': None, 'data': {
            'repo': 'sample', 'repos': ['sample', 'widgetshop'], 'open': {'split': {'queued': 2, 'you': 1, 'labelOrRule': 0}},
            'others': {'widgetshop': {'repo': 'widgetshop'}},
        }}}}
        ms_got = parse(dh.ds.Events(missing_split, {'board': 1}).event('panel', 'board', 'sample'))['part']['data']
        self.assertEqual(ms_got['openSplits'], {'sample': {'queued': 2, 'you': 1, 'labelOrRule': 0}, 'widgetshop': {}})
        r_w = parse(ev.event('panel', 'rules', 'widgetshop'))['part']['data']
        self.assertEqual((r_w['repo'], r_w['others'], r_w['cores']), ('widgetshop', {}, {'slots': 2}))
        self.assertEqual(r_w['modelNames'], {
            'sample': {'overrides': {'m1': {'name': 'Alpha'}}, 'names': {}},
            'widgetshop': {'overrides': {'m1': {'name': 'Beta'}}, 'names': {}},
        })
        dec = parse(ev.event('panel', 'declined', 'widgetshop'))['part']['data']
        self.assertNotIn('heals', dec)
        self.assertEqual(dec, {'lines': [{'id': 'l1'}], 'healsSummary': {'active': 2, 'byRepo': {'sample': 1, 'widgetshop': 1}}})
        self.assertEqual(parse(ev.event('panel', 'tests', 'widgetshop'))['part'], {'error': 'boom', 'data': None})
        # Odd data: empty heals yields zero summary, missing heals omits healsSummary.
        empty_dec = parse(dh.ds.Events({'updatedAt': 't', 'panels': {'declined': {'error': None, 'data': {'lines': [], 'heals': []}}}},
                                       {'declined': 1}).event('panel', 'declined', 'sample'))['part']['data']
        self.assertEqual(empty_dec, {'lines': [], 'healsSummary': {'active': 0, 'byRepo': {}}})
        no_heals = parse(dh.ds.Events({'updatedAt': 't', 'panels': {'declined': {'error': None, 'data': {'lines': []}}}},
                                      {'declined': 1}).event('panel', 'declined', 'sample'))['part']['data']
        self.assertNotIn('healsSummary', no_heals)


if __name__ == '__main__':
    unittest.main()

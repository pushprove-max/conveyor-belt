// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Rules -> Landing & push Remote checks (parts/rules-landing.js): check pills, lint.policy
// protection chips, admin push-ci and push-check toggles, unconfigured project hiding, older-engine disable,
// and non-admin disabled controls.
import assert from 'node:assert/strict';
import { clone, deliver, full, settle, act, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const rulesPage = (o = {}) => v2({ list: ['rules'], query: '?tab=rules&group=landing', ...o });

function snap(opts = {}) {
  const d = full();
  const r = d.panels.rules.data;
  r.pushCheck = opts.pushCheck !== undefined ? opts.pushCheck : true;
  r.packPushCi = opts.packPushCi !== undefined ? opts.packPushCi : ['ci-gate', 'deploy-e2e'];
  r.ciWorkflowProtected = opts.ciWorkflowProtected !== undefined ? opts.ciWorkflowProtected : true;
  if (opts.hasPushCi === false) delete r.control.pushCi;
  else r.control.pushCi = opts.pushCi !== undefined ? opts.pushCi : null;
  return d;
}

const ciRow = (w) => shown(w, 'rules').querySelector('.rules-row[data-rule="push-ci"]');

// Bug caught: Remote checks row omitted configured check pills, misreported lint.policy protection,
// or failed to send push-ci / push-check actions for an admin.
test('Rules Landing & push: admin sees check pills, protection state, and toggles push-ci and push-check', async () => {
  const w = rulesPage();
  deliver(w, snap({ packPushCi: ['ci-gate', 'deploy-e2e'], ciWorkflowProtected: true, pushCi: null, pushCheck: true }));
  await settle();
  w.DASH_APP.update.setMe({ user: 'local', role: 'admin' });
  await settle();
  const row = ciRow(w);
  assert.ok(row, 'expected push-ci row when packPushCi is set');
  const pills = Array.from(row.querySelectorAll('.rules-ci-pill'), (el) => el.textContent);
  assert.deepEqual(pills, ['ci-gate', 'deploy-e2e']);
  assert.match(row.textContent, /Workflow protected/);
  assert.equal(act(row, 'push-ci-on').disabled, false);
  assert.equal(act(row, 'push-ci-off').disabled, false);
  assert.equal(act(row, 'push-ci-on').textContent, 'Remote checks On');
  assert.equal(act(row, 'push-ci-off').textContent, 'Remote checks Off');

  act(row, 'push-ci-off').click();
  await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.args]), [['push-ci', ['off']]]);

  w.posts.length = 0;
  const checkRow = shown(w, 'rules').querySelector('.rules-row[data-rule="push-check"]');
  assert.equal(act(checkRow, 'push-check-on').textContent, 'Test before push On');
  assert.equal(act(checkRow, 'push-check-off').textContent, 'Test before push Off');
  act(checkRow, 'push-check-off').click();
  await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.args]), [['push-check', ['off']]]);

  const w2 = rulesPage();
  w2.DASH_APP.update.setMe({ user: 'local', role: 'admin' });
  deliver(w2, snap({ ciWorkflowProtected: false, pushCi: false }));
  await settle();
  const row2 = ciRow(w2);
  assert.match(row2.textContent, /Workflow not in lint\.policy/);
  assert.equal(act(row2, 'push-ci-off').getAttribute('aria-pressed'), 'true');
  act(row2, 'push-ci-on').click();
  await settle();
  assert.deepEqual(w2.posts.map((p) => [p.body.action, p.body.args]), [['push-ci', ['on']]]);
});

// Bug caught: projects without push.ci still showed remote check controls on Rules -> Landing & push.
test('Rules Landing & push: unconfigured projects render no Remote checks row', async () => {
  for (const val of [null, []]) {
    const w = rulesPage();
    deliver(w, snap({ packPushCi: val }));
    await settle();
    assert.equal(ciRow(w), null, `expected no push-ci row for packPushCi=${JSON.stringify(val)}`);
  }
});

// Bug caught: older engines omitting control.pushCi left Remote checks buttons enabled.
test('Rules Landing & push: older engine lacking pushCi disables Remote checks toggles', async () => {
  const w = rulesPage();
  deliver(w, snap({ hasPushCi: false }));
  await settle();
  const row = ciRow(w);
  assert.ok(row);
  assert.equal(act(row, 'push-ci-on').disabled, true);
  assert.equal(act(row, 'push-ci-off').disabled, true);
  assert.match(row.textContent, /needs a newer Conveyor/);
  act(row, 'push-ci-off').click();
  await settle();
  assert.equal(w.posts.length, 0);
});

// Bug caught: non-admin viewers saw enabled Remote checks toggles that could send push-ci writes.
test('Rules Landing & push: non-admin sees disabled Remote checks controls and sends nothing', async () => {
  const w = rulesPage({ before: 'window.meReply = { ok: true, status: 200, json: () => Promise.resolve({ user: "viewer", role: "member", local: false }) };' });
  deliver(w, snap({ pushCi: null, ciWorkflowProtected: true }));
  await settle();
  const row = ciRow(w);
  assert.ok(row);
  for (const id of ['push-ci-on', 'push-ci-off']) {
    const btn = act(row, id);
    assert.equal(btn.disabled, true, `${id} must be disabled for non-admins`);
    assert.equal(btn.title, 'Only an admin can do this');
    btn.click();
  }
  await settle();
  assert.equal(w.posts.length, 0, 'non-admin clicks must send zero POSTs');
});

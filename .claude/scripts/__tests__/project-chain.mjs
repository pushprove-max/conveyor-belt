// SPDX-License-Identifier: Apache-2.0
// Catch wizard requests the real Board rejects, including retry after losing all page state.
import assert from 'node:assert/strict';
import { basename } from 'node:path';
import { createInterface } from 'node:readline';
import { act, deliver, full, settle } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const [, , origin, flow, target, remote, issues] = process.argv;
const input = createInterface({ input: process.stdin });
const replies = input[Symbol.asyncIterator]();
const pending = [];
let w;

async function request(path, opts) {
  const headers = { ...opts.headers, Cookie: process.env.COOKIE, Origin: origin };
  const res = await fetch(origin + path, { ...opts, headers, redirect: 'error' });
  const text = await res.clone().text();
  assert.ok(!text.includes(process.env.TEST_TOKEN), 'token leaked in ' + path);
  assert.ok(res.ok, path + ' HTTP ' + res.status + ': ' + text);
  if (path === '/api/projects/start' || path === '/api/projects/retry') {
    assert.equal(res.status, 202);
    console.log(JSON.parse(text).id);
    assert.equal((await replies.next()).value, 'ready');
  }
  return res;
}

async function flush() {
  await settle();
  while (pending.length) {
    await Promise.all(pending.splice(0));
    await settle();
  }
}

async function open(query) {
  w = v2({ query });
  const shellFetch = w.fetch;
  w.fetch = (path, opts) => {
    if (!path.startsWith('/api/projects/')) return shellFetch(path, opts);
    const response = request(path, opts);
    pending.push(response);
    return response;
  };
  deliver(w, full());
  await flush();
}

function control(name) {
  const wizard = w.document.querySelector('#project-wizard');
  const el = act(wizard, name);
  assert.ok(el && !el.disabled, name + ' unavailable on ' + wizard.textContent);
  return el;
}

async function click(name) {
  control(name).click();
  await flush();
}

function type(name, value) {
  const el = control(name);
  el.value = value;
  el.dispatchEvent(new w.Event('input'));
}

try {
  await open('?tab=rules&view=add-project');
  if (flow === 'add') {
    await click('pw-flow-add');
    await click('pw-next');
    await click('pw-mode-url');
    type('pw-target', remote);
    await click('pw-target-dir-browse');
    act(w.document.querySelector('.pw-folders'), 'pw-use').click();
    assert.equal(control('pw-target-dir').textContent, target);
    await click('pw-next');
    await click('tracker-pick-github');
    type('tracker-repo', issues);
    await click('tracker-auth-new');
    type('tracker-auth-ref', 'issues-e2e');
    type('tracker-token-input', process.env.TEST_TOKEN);
    await click('pw-next');
    type('pw-name', basename(target));
    type('pw-q-product', 'src/');
    type('pw-q-test', 'go test ./...');
    assert.equal(act(w.document.querySelector('#project-wizard'), 'pw-q-spine-files'), null);
    const spine = control('pw-q-spine');
    spine.closest('details').querySelector('summary').click();
    spine.value = 'yes';
    spine.dispatchEvent(new w.Event('change'));
    type('pw-q-spine-files', 'a_test.go');
  } else {
    await click('pw-flow-create');
    await click('pw-next');
    type('pw-create-name', basename(target));
    assert.equal(control('pw-create-folder').textContent, target);
    await click('pw-starter-empty');
    await click(remote ? 'pw-home-url' : 'pw-home-github');
    if (remote) type('pw-home-url-input', remote);
    await click('pw-next');
    if (flow === 'retry') {
      await click('tracker-auth-new');
      type('tracker-auth-ref', 'gh-new-login');
      type('tracker-token-input', process.env.TEST_TOKEN);
    }
    await click('pw-next');
  }
  type('pw-q-owner', 'team');
  await click('pw-next');
  await click('pw-start');
  if (flow === 'retry') {
    control('pw-retry');
    const query = w.location.search;
    w.close();
    await open(query);
    type('pw-retry-token', process.env.TEST_TOKEN);
    await click('pw-retry');
  }
  control('pw-finish-rules');
} finally {
  w?.close();
  input.close();
}

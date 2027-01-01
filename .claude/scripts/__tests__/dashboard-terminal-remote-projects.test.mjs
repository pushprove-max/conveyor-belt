// SPDX-License-Identifier: Apache-2.0
// New terminal for a project of a remote build host: the Board's model list, why a CLI has none, and the copy a
// start makes first.
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { bootTerminalPage, jsonResp } from './dashboard-view.terminal-helpers.mjs';

const settle = async () => { for (let i = 0; i < 4; i += 1) await new Promise((r) => setImmediate(r)); };
const change = (w, el, value) => { el.value = value; el.dispatchEvent(new w.Event('change')); };
const optionsOf = (select) => [...select.options].map((o) => o.textContent);

function deferred() {
  const out = {};
  out.promise = new Promise((resolve) => { out.resolve = resolve; });
  return out;
}

const NO_MODELS = { claude: [], codex: [], opencode: [], antigravity: [] };
const READ = {
  models: { shop: { ...NO_MODELS, claude: ['claude-fable-5-2'] }, site: { ...NO_MODELS, claude: ['claude-fable-5-2'] } },
  efforts: { claude: { 'claude-fable-5-2': ['low'] } },
  researchSetup: {},
  remoteBuildHost: true,
  copyRepos: ['shop'],
  modelFaults: { codex: 'codex did not give its models: timed out' },
};

// answers: { models, start } give each POST its reply. terms holds what GET /api/terms gives and can change.
async function boot(answers, terms = {}) {
  const capability = {
    mode: 'local', enrolled: true, unlocked: true, sessions: [],
    targets: [{ kind: 'shell-host', repo: 'shop' }, { kind: 'shell-host', repo: 'site' }],
    foremen: [{ repo: 'shop', projects: ['shop'] }, { repo: 'site', projects: ['site'] }],
    researchClis: {}, researchModels: {}, researchSetup: {},
    models: { shop: NO_MODELS, site: NO_MODELS }, efforts: {},
    remoteBuildHost: true, copyRepos: ['shop'], modelFaults: {}, ...terms,
  };
  const page = await bootTerminalPage({
    fetchHandler: async (url, opts) => {
      const method = opts.method || 'GET';
      if (url === '/api/terms' && method === 'GET') return jsonResp(capability);
      if (url === '/api/terms/models') return answers.models();
      if (url === '/api/terms/lock') return jsonResp({ unlocked: false });
      if (url === '/api/terms/unlock') return jsonResp({ unlocked: true });
      if (url === '/api/terms' && method === 'POST') return answers.start(JSON.parse(opts.body));
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tok' });
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  const el = (id) => page.doc.getElementById(id);
  const open = () => { el('btn-new').click(); change(page.w, el('new-session'), 'foreman'); };
  const posts = (url) => page.calls.filter((c) => c.url === url && c.opts.method === 'POST').length;
  return { ...page, el, open, posts, capability };
}

// Bug it catches: the Model menu of a project with no local clone had only "CLI default" and no reason.
test('New terminal fills the Model menu before the project has a clone and says why a CLI has no models', async () => {
  const read = deferred();
  const page = await boot({ models: () => read.promise });
  try {
    const { w, el } = page;
    page.open();
    assert.deepEqual(optionsOf(el('new-model')), ['CLI default']);
    assert.equal(el('new-model-note').textContent, 'Reading the models of the CLIs on this machine…');
    read.resolve(jsonResp(READ));
    await settle();
    assert.deepEqual(optionsOf(el('new-model')), ['CLI default', 'claude-fable-5-2']);
    assert.equal(el('new-model-note').hidden, true);
    change(w, el('new-cli'), 'codex');
    assert.equal(el('new-model-row').contains(el('new-model-note')), true);
    assert.equal(el('new-model-note').hidden, false);
    assert.equal(el('new-model-note').textContent, 'codex did not give its models: timed out');
    assert.equal(el('new-model').value, '');
    assert.equal(el('new-submit').disabled, false);
  } finally {
    page.close();
  }
});

// Bug it catches: a failed POST /api/terms/models left the menu empty with no reason.
test('A model read the server refuses shows its reason, and a model the user picked stays picked', async () => {
  let reply = jsonResp(READ);
  const page = await boot({ models: async () => reply });
  try {
    const { w, el } = page;
    page.open();
    await settle();
    change(w, el('new-model'), 'claude-fable-5-2');
    reply = jsonResp('conveyor/host.json could not be read', 503);
    el('new-cancel').click();
    page.open();
    change(w, el('new-model'), 'claude-fable-5-2');
    await settle();
    assert.equal(el('new-model').value, 'claude-fable-5-2');
    assert.equal(el('new-model-note').textContent,
      'conveyor/host.json could not be read. The menu has the models of the last good read.');
  } finally {
    page.close();
  }
});

// Bug it catches: a new list without the chosen model put the menu on CLI default, and Start sent no model.
test('A model that the new list drops stays chosen and Start sends it', async () => {
  const read = deferred();
  const sent = [];
  const page = await boot({
    models: () => read.promise,
    start: (body) => { sent.push(body); return jsonResp('Model claude-old is not offered by claude in shop.', 400); },
  }, {
    models: { shop: { ...NO_MODELS, claude: ['claude-old'] }, site: NO_MODELS }, efforts: { claude: { 'claude-old': ['low'] } },
  });
  try {
    const { w, el } = page;
    page.open();
    change(w, el('new-model'), 'claude-old');
    change(w, el('new-effort'), 'low');
    // The page reads GET /api/terms again after a refused start, and the server then has the new list there too.
    Object.assign(page.capability, READ);
    read.resolve(jsonResp(READ));
    await settle();
    assert.equal(el('new-model').value, 'claude-old');
    assert.equal(el('new-model-note').textContent, 'claude-old is not in the new model list. Select another model.');
    el('new-submit').click();
    await settle();
    assert.deepEqual(sent, [{ kind: 'foreman', repo: 'shop', cli: 'claude', model: 'claude-old', effort: 'low' }]);
    assert.equal(el('new-error').textContent, 'Model claude-old is not offered by claude in shop.');
    change(w, el('new-model'), 'claude-fable-5-2');
    change(w, el('new-cli'), 'codex');
    change(w, el('new-cli'), 'claude');
    assert.deepEqual(optionsOf(el('new-model')), ['CLI default', 'claude-fable-5-2']);
  } finally {
    page.close();
  }
});

// Bug it catches: with no model list, Research lane had no option in Model and its button stayed off.
test('Research lane offers CLI default when the models of the CLI could not be read', async () => {
  const sent = [];
  const page = await boot({
    models: async () => jsonResp({ ...READ, researchSetup: {} }),
    start: (body) => { sent.push(body); return jsonResp('stop here', 409); },
  }, { researchClis: { shop: 'codex' } });
  try {
    const { w, el } = page;
    page.open();
    change(w, el('new-session'), 'lane-research');
    await settle();
    assert.deepEqual(optionsOf(el('new-model')), ['CLI default']);
    assert.equal(el('new-model').disabled, false);
    assert.equal(el('new-model-note').textContent, 'codex did not give its models: timed out');
    assert.equal(el('new-submit').disabled, false);
    el('new-submit').click();
    await settle();
    assert.deepEqual(sent, [{ kind: 'lane-research', repo: 'shop', cli: 'codex' }]);
  } finally {
    page.close();
  }
});

// Bug it catches: when a read failed and the menu had the models of an earlier read, Research lane had no CLI default,
// and a redraw put a picked CLI default back on a model.
test('Research lane offers CLI default beside the models of an earlier read, and keeps it when picked', async () => {
  const read = deferred();
  const sent = [];
  const failed = { ...READ, modelFaults: { claude: 'The CLIs did not answer in time' } };
  const page = await boot({
    models: () => read.promise,
    start: (body) => { sent.push(body); return jsonResp('stop here', 409); },
  }, { ...failed, researchClis: { shop: 'claude' } });
  try {
    const { w, el } = page;
    page.open();
    change(w, el('new-session'), 'lane-research');
    assert.deepEqual(optionsOf(el('new-model')), ['CLI default', 'claude-fable-5-2']);
    assert.equal(el('new-model').value, 'claude-fable-5-2');
    change(w, el('new-model'), '');
    read.resolve(jsonResp(failed));
    await settle();
    assert.deepEqual(optionsOf(el('new-model')), ['CLI default', 'claude-fable-5-2']);
    assert.equal(el('new-model').value, '');
    assert.equal(el('new-model-note').textContent,
      'The CLIs did not answer in time. The menu has the models of the last good read.');
    el('new-submit').click();
    await settle();
    assert.deepEqual(sent, [{ kind: 'lane-research', repo: 'shop', cli: 'claude' }]);
  } finally {
    page.close();
  }
});

// Bug it catches: the note about a dropped model stayed after the user picked a model of the new list.
test('The note about a dropped model goes when the user picks an offered one', async () => {
  const read = deferred();
  const page = await boot({ models: () => read.promise }, {
    models: { shop: { ...NO_MODELS, claude: ['claude-old'] }, site: NO_MODELS },
  });
  try {
    const { w, el } = page;
    page.open();
    change(w, el('new-model'), 'claude-old');
    read.resolve(jsonResp(READ));
    await settle();
    assert.equal(el('new-model-note').hidden, false);
    change(w, el('new-model'), 'claude-fable-5-2');
    assert.equal(el('new-model-note').hidden, true);
    assert.equal(el('new-model-note').textContent, '');
  } finally {
    page.close();
  }
});

// Bug it catches: the page learned that a project has no copy here after Start was clicked, and gave no notice.
test('The copy notice shows when the answer that names the project comes after the start', async () => {
  const read = deferred();
  const start = deferred();
  const page = await boot({ models: () => read.promise, start: () => start.promise }, { copyRepos: [] });
  try {
    page.open();
    page.el('new-submit').click();
    await settle();
    assert.equal(page.el('new-cli-note').hidden, true);
    read.resolve(jsonResp(READ));
    await settle();
    assert.equal(page.el('new-cli-note').textContent, 'Copying the project to this machine…');
    start.resolve(jsonResp('stop here', 502));
    await settle();
  } finally {
    page.close();
  }
});

// Bug it catches: a copy takes minutes, and changing a field or opening the dialog again turned Start on, so a second
// start went out beside the first.
test('A start that copies the project says so and stays the only one until it ends', async () => {
  const start = deferred();
  const page = await boot({ models: async () => jsonResp(READ), start: () => start.promise });
  try {
    const { w, el } = page;
    page.open();
    await settle();
    el('new-submit').click();
    await settle();
    assert.equal(el('new-cli-note').hidden, false);
    assert.equal(el('new-cli-note').textContent, 'Copying the project to this machine…');
    assert.equal(el('new-submit').disabled, true);
    change(w, el('new-cli'), 'codex');
    change(w, el('new-project'), 'site');
    assert.equal(el('new-submit').disabled, true);
    el('new-cancel').click();
    page.open();
    await settle();
    assert.equal(el('new-submit').disabled, true);
    assert.equal(el('new-cli-note').textContent, 'Copying the project to this machine…');
    start.resolve(jsonResp('Could not copy the project to this machine: Permission denied (publickey).', 502));
    await settle();
    assert.equal(el('new-error').textContent, 'Could not copy the project to this machine: Permission denied (publickey).');
    assert.equal(el('new-cli-note').hidden, true);
    assert.equal(el('new-submit').disabled, false);
    assert.equal(page.posts('/api/terms'), 1);
  } finally {
    page.close();
  }
});

// Bug it catches: the reason of a copy that failed after Cancel was written in the closed dialog, where nobody saw it.
test('A copy that fails with the dialog closed shows its reason on the page', async () => {
  const start = deferred();
  const page = await boot({ models: async () => jsonResp(READ), start: () => start.promise });
  try {
    page.open();
    await settle();
    page.el('new-submit').click();
    await settle();
    page.el('new-cancel').click();
    start.resolve(jsonResp('git did not finish in 15 minutes', 502));
    await settle();
    assert.equal(page.el('term-notice-text').textContent, 'git did not finish in 15 minutes');
  } finally {
    page.close();
  }
});

// Bug it catches: Claude Code asked to trust the copy, or the build machine gave no answer, and only the server's log
// had the reason.
test('A start whose copy could not be trusted opens its terminal and shows the reason', async () => {
  const trustFault = 'Claude Code will ask whether to trust this folder. Could not write its setting in /x: Is a directory';
  const hostFault = "Could not read the project's git address on the build machine: No route to host.";
  const page = await boot({
    models: () => jsonResp(READ),
    start: () => jsonResp({ id: 's-1', kind: 'foreman', repo: 'shop', cli: 'claude', label: 'shop foreman', trustFault, hostFault }, 201),
  });
  try {
    page.open();
    await settle();
    page.el('new-submit').click();
    await settle();
    assert.equal(page.el('modal-new').hidden, true);
    assert.ok(page.el('term-notice').textContent.includes(`${hostFault} ${trustFault}`));
  } finally {
    page.close();
  }
});

// Bugs it catches: the dialog had no way to confirm the checkout that the silent build machine could not verify, or a
// start for another project sent the address that the user confirmed for this one.
test('A refused start names its checkout, and only the next start of that project confirms it', async () => {
  const address = 'git.example.com/acme/shop';
  const checkout = `${address}%20/checkouts/shop`;
  const sent = [];
  const page = await boot({
    models: () => jsonResp(READ),
    start: (body) => {
      sent.push([body.repo, body.confirmedCheckout]);
      if (body.confirmedCheckout) return jsonResp({ id: 's-1', kind: 'foreman', repo: 'shop', cli: 'claude', label: 'shop foreman' }, 201);
      const headers = new Map([['X-Confirm-Checkout', body.repo === 'shop' ? checkout : '']]);
      return { ...jsonResp(`The checkout has the address ${address}.`, 409), headers };
    },
  }, { copyRepos: [] });
  const submit = async () => { page.el('new-submit').click(); await settle(); };
  try {
    page.open();
    await settle();
    await submit();
    assert.equal(page.el('new-error').textContent, `The checkout has the address ${address}.`);
    assert.equal(page.el('new-submit').textContent, 'Start in this checkout');
    change(page.w, page.el('new-project'), 'site');
    assert.equal(page.el('new-submit').textContent, 'Start terminal');
    await submit();
    change(page.w, page.el('new-project'), 'shop');
    await submit();
    await submit();
    assert.deepEqual(sent, [['shop', undefined], ['site', undefined], ['shop', undefined], ['shop', checkout]]);
    assert.equal(page.el('modal-new').hidden, true);
  } finally {
    page.close();
  }
});

// Bugs it catches: an answer after a lock put the model list and the new session back on the locked page, or showed the
// path of Claude Code's settings there.
test('Answers that come after a lock change nothing', async () => {
  const start = deferred();
  const read = deferred();
  const page = await boot({ models: () => read.promise, start: () => start.promise }, { mode: 'admin-mfa' });
  try {
    const { el } = page;
    page.open();
    el('new-submit').click();
    await settle();
    el('new-cancel').click();
    Object.assign(page.capability, { unlocked: false });
    el('btn-lock-toggle').click();
    await settle();
    read.resolve(jsonResp(READ));
    const trustFault = 'Could not write its setting in /x/.claude.json';
    start.resolve(jsonResp({ id: 'ct-0123456789ab', kind: 'foreman', repo: 'shop', label: 'shop foreman', trustFault }, 201));
    await settle();
    assert.ok(!page.doc.body.textContent.includes(trustFault));
    assert.equal(page.doc.querySelectorAll('#srail-list .sitem').length, 0);
    assert.equal(page.sockets.length, 0);
  } finally {
    page.close();
  }
});

// Bug it catches: an answer to a start from before a lock showed the path of Claude Code's settings after a new unlock.
const LOCKS = {
  'the Lock button': (page) => page.el('btn-lock-toggle').click(),
  'the server': (page) => page.w.dispatchEvent(new page.w.Event('focus')), // the page reads the terminals again
};
for (const [who, lockPage] of Object.entries(LOCKS)) {
  test(`A trust warning from before a lock by ${who} does not show after a new unlock`, async () => {
    const start = deferred();
    const page = await boot({ models: () => jsonResp(READ), start: () => start.promise }, { mode: 'admin-mfa' });
    try {
      const { el } = page;
      page.open();
      el('new-submit').click();
      await settle();
      el('new-cancel').click();
      page.capability.unlocked = false;
      lockPage(page);
      await settle();
      assert.equal(el('btn-lock-toggle').textContent, 'Unlock');
      page.capability.unlocked = true;
      el('btn-lock-toggle').click();
      el('unlock-submit').click();
      await settle();
      assert.equal(el('btn-lock-toggle').textContent, 'Lock');
      const trustFault = 'Could not write its setting in /x/.claude.json';
      start.resolve(jsonResp({ id: 'ct-0123456789ab', kind: 'foreman', repo: 'shop', label: 'shop foreman', trustFault }, 201));
      await settle();
      assert.ok(!page.doc.body.textContent.includes(trustFault));
    } finally {
      page.close();
    }
  });
}

// Bug it catches: on one machine, opening the dialog sent a request that nothing there needs.
test('With the Board on the build host the dialog reads nothing and says nothing new', async () => {
  const page = await boot({}, {
    remoteBuildHost: undefined, copyRepos: undefined, modelFaults: undefined, models: { shop: { claude: ['cl-1'] } },
  });
  try {
    page.open();
    await settle();
    assert.deepEqual(optionsOf(page.el('new-model')), ['CLI default', 'cl-1']);
    assert.equal(page.el('new-model-note').hidden, true);
    assert.equal(page.posts('/api/terms/models'), 0);
    // The rules: a group's Foreman runs in its first project's checkout, a lane in its own project's.
    const { needsCopy, isResearchSetupEligible } = page.w.DASH_TERM_RESEARCH_SETUP;
    const state = { copyRepos: ['shop'], researchSetup: { shop: { status: 'no-checkout', copy: true }, old: { status: 'no-checkout' } } };
    assert.equal(needsCopy(state, 'foreman', 'site', { repo: 'shop' }), true);
    assert.equal(needsCopy(state, 'lane-fast', 'site', { repo: 'shop' }), false);
    assert.equal(needsCopy(state, 'lane-fast', 'shop', null), true);
    assert.equal(needsCopy(state, 'shell', 'shop', null), false);
    assert.equal(isResearchSetupEligible(state, 'shop', null), true);
    assert.equal(isResearchSetupEligible(state, 'old', null), false);
  } finally {
    page.close();
  }
});

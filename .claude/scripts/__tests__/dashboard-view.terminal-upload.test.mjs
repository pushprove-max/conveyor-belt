// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, settle } from './dashboard-view.helpers.mjs';
import { bootTerminalPage, installFakeTimers, jsonResp, makeFakeTermAdapter } from './dashboard-view.terminal-helpers.mjs';

const test = cases(import.meta.url);

async function boot({ width = 1100, mode = 'local', kind = 'shell-local', cli, upload, termAdapter } = {}) {
  const sessions = [{ id: 's1', kind, cli, repo: 'api' }, { id: 's2', kind: 'shell-local', repo: 'web' }];
  const page = await bootTerminalPage({
    width, termAdapter,
    fetchHandler(url, opts) {
      if (url === '/api/terms') return jsonResp({ mode, enrolled: true, unlocked: true, sessions, targets: [] });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tok', sessionId: JSON.parse(opts.body).sessionId });
      if (url === '/api/terms/lock' || url === '/api/terms/kill') return jsonResp({});
      if (url === '/api/terms/s1/upload') return upload(opts);
      throw new Error('Unexpected request ' + url);
    },
  });
  const { doc, w, sockets } = page;
  const select = id => doc.querySelector('#srail-list [data-session-id="' + id + '"] .sitem-sel').click();
  select('s1');
  await settle();
  sockets[0].open();
  const input = doc.querySelector('#term-upload-input');
  const desktop = doc.querySelector('#btn-upload');
  const touch = doc.querySelector('#touch-bar [data-touch-key="Upload"]');
  const bar = doc.querySelector('#term-upload-bar');
  const action = doc.querySelector('#btn-upload-action');
  function pick(button, files = [new w.File(['data'], 'a.csv')], whileOpen) {
    let opened = false;
    input.click = () => { opened = true; };
    button.click();
    assert.ok(opened, 'picker must open within the user gesture');
    whileOpen?.();
    Object.defineProperties(input, {
      files: { configurable: true, get: () => files },
      value: { configurable: true, set(value) { assert.equal(value, ''); files.length = 0; } },
    });
    input.dispatchEvent(new w.Event('change'));
    assert.equal(files.length, 0, 'same file can be picked again');
  }
  const insert = doc.querySelector('#btn-upload-insert');
  return { ...page, select, input, desktop, touch, bar, action, insert, pick };
}

test('desktop Upload sends raw files in order and pastes only valid paths after partial failures', async () => {
  const requests = [];
  let finish;
  const page = await boot({ upload(opts) {
    requests.push(opts);
    if (requests.length === 1) return new Promise(resolve => { finish = resolve; });
    if (requests.length === 2) return jsonResp('No space', 507);
    if (requests.length === 3) return jsonResp({ path: 'relative' });
    return jsonResp({ path: '/tmp/end' });
  } });
  try {
    const { w, pick, desktop, input, adapters, bar, action } = page;
    assert.ok(input.multiple && !input.hasAttribute('accept'));
    const first = new w.File(['x'], 'a é.csv');
    pick(desktop, [first, new w.File([], 'empty'), { name: 'huge', size: 25 * 1024 * 1024 + 1 },
      ...['full', 'invalid', 'end'].map(name => new w.File(['x'], name))]);
    assert.equal(requests.length, 1);
    assert.equal(requests[0].body, first);
    assert.equal(requests[0].method, 'POST');
    assert.equal(requests[0].headers['Content-Type'], 'application/octet-stream');
    assert.equal(requests[0].headers['X-File-Name'], 'a%20%C3%A9.csv');
    assert.match(bar.textContent, /Uploading 1 of 6/);
    finish(jsonResp({ path: '/tmp/a b' }));
    await settle();
    assert.deepEqual(requests.map(r => r.body.name), ['a é.csv', 'full', 'invalid', 'end']);
    assert.deepEqual(adapters[0].pasteCalls, ["'/tmp/a b' /tmp/end "]);
    assert.match(bar.textContent, /empty is empty.*huge exceeds.*full: No space.*invalid: .*invalid file path/);
    assert.ok(bar.classList.contains('warn'));
    action.click();
    assert.ok(bar.hidden);
    pick(desktop, Array(21).fill(first));
    assert.equal(requests.length, 4);
    assert.match(bar.textContent, /up to 20/);
  } finally { page.close(); }
});

test('phone Upload stays busy through touch refresh and Cancel cannot let a late answer overwrite the next upload', async () => {
  const pending = [];
  const page = await boot({ width: 390, upload: opts => new Promise(resolve => pending.push({ opts, resolve })) });
  try {
    const { doc, touch, desktop, pick, adapters, bar, action } = page;
    assert.equal(touch.previousElementSibling.dataset.touchKey, 'Keyboard');
    pick(touch);
    assert.equal(adapters[0].inputMode, 'none');
    assert.equal(touch.previousElementSibling.getAttribute('aria-pressed'), 'false');
    doc.querySelector('[data-touch-key="Ctrl"]').click();
    assert.ok(touch.disabled && desktop.disabled);
    assert.equal(action.textContent, 'Cancel');
    action.click();
    assert.ok(pending[0].opts.signal.aborted);
    pick(touch);
    pending[0].resolve(jsonResp({ path: '/old' }));
    await settle();
    assert.ok(touch.disabled && !bar.hidden);
    pending[1].resolve(jsonResp({ path: '/new' }));
    await settle();
    assert.deepEqual(adapters[0].pasteCalls, ['/new ']);
    assert.ok(!touch.disabled && bar.classList.contains('ok'));
  } finally { page.close(); }
});

test('touch refresh cannot enable either Upload button for a managed non-Claude Foreman', async () => {
  const page = await boot({ kind: 'foreman', cli: 'codex' });
  try {
    page.doc.querySelector('[data-touch-key="Ctrl"]').click();
    for (const button of [page.desktop, page.touch]) {
      assert.ok(button.disabled);
      assert.match(button.title, /Foreman/);
    }
  } finally { page.close(); }
});

test('socket loss during phone file selection warns instead of silently dropping the selection', async () => {
  const page = await boot({ width: 390 });
  try {
    page.pick(page.touch, undefined, () => page.sockets[0].close(1006));
    assert.ok(!page.calls.some(call => call.url.endsWith('/upload')));
    assert.ok(!page.bar.hidden);
    assert.match(page.bar.textContent, /Select Upload again/);
  } finally { page.close(); }
});

test('grant loss reports earlier saved paths, stops the batch and clears filenames on lock', async () => {
  const page = await boot({ mode: 'admin-mfa', upload: opts => opts.body.name === 'a.csv'
    ? jsonResp({ path: '/saved/a.csv' }) : jsonResp('Grant expired', 403) });
  try {
    const file = new page.w.File(['data'], 'report.csv');
    page.pick(page.desktop, [new page.w.File(['data'], 'a.csv'), file, file]);
    await settle();
    assert.equal(page.calls.filter(call => call.url.endsWith('/upload')).length, 2);
    assert.deepEqual(page.adapters[0].pasteCalls, []);
    assert.ok(page.bar.textContent.includes('/saved/a.csv'));
    assert.match(page.bar.textContent, /report.csv: Grant expired/);
    page.sockets[0].close(1008, 'terminal grant invalid');
    assert.ok(page.bar.hidden);
    assert.doesNotMatch(page.bar.textContent, /report.csv|a.csv/);
  } finally { page.close(); }
});

test('a refused paste cannot report a successful insertion', async () => {
  const fake = makeFakeTermAdapter([]);
  const termAdapter = {
    ...fake,
    createTermAdapter: deps => ({ ...fake.createTermAdapter(deps), paste: () => false }),
  };
  const page = await boot({ termAdapter, upload: () => jsonResp({ path: '/ok' }) });
  try {
    page.pick(page.desktop);
    await settle();
    assert.match(page.bar.textContent, /Could not paste/);
    assert.ok(page.bar.classList.contains('warn'));
  } finally { page.close(); }
});

test('a reconnect keeps the completed path for manual insertion only in the original tab', async () => {
  const pending = Promise.withResolvers();
  const page = await boot({ upload: () => pending.promise });
  try {
    const { w, sockets, pick, desktop, adapters, select, bar, insert } = page;
    const timers = installFakeTimers(w);
    const file = new w.File(['data'], 'a.csv');
    pick(desktop, [file, file]);
    sockets[0].close(1006);
    pending.resolve(jsonResp({ path: '/saved/a b' }));
    await settle();
    const uploads = page.calls.filter(call => call.url.endsWith('/upload'));
    assert.equal(uploads.length, 1);
    assert.equal(uploads[0].opts.signal.aborted, false);
    assert.ok(bar.hidden);
    timers.flush(w.DASH_TERM_UI.reconnectDelayMs(1));
    await settle();
    sockets[1].open();
    assert.ok(!bar.hidden && !insert.hidden);
    select('s2');
    await settle();
    sockets[2].open();
    assert.ok(bar.hidden);
    insert.click();
    assert.deepEqual(adapters.flatMap(a => a.pasteCalls), []);
    select('s1');
    await settle();
    assert.ok(!bar.hidden && !insert.hidden);
    insert.click();
    assert.deepEqual(adapters[0].pasteCalls, ["'/saved/a b' "]);
    assert.ok(insert.hidden && !desktop.disabled);
  } finally { page.close(); }
});

test('Find, a hidden page and a modal stop automatic paste and never restore dismissed paths', async () => {
  const page = await boot({ upload: () => jsonResp({ path: '/saved' }) });
  try {
    const { doc, w, pick, desktop, insert, action, adapters, bar } = page;
    function hidden(value) {
      Object.defineProperty(doc, 'hidden', { configurable: true, value });
      doc.dispatchEvent(new w.Event('visibilitychange'));
    }
    for (const [block, restore] of [
      [() => doc.querySelector('#btn-find').click(), () => doc.querySelector('#btn-find-close').click()],
      [() => hidden(true), () => hidden(false)],
      [() => doc.querySelector('#btn-sbar-end').click(), () => doc.querySelector('#end-cancel').click()],
    ]) {
      pick(desktop);
      block();
      await settle();
      assert.ok(bar.hidden);
      restore();
      await settle();
      assert.ok(!bar.hidden && !insert.hidden);
      // A recovered terminal must not tell the user to wait when Insert path is available.
      assert.doesNotMatch(bar.textContent, /not ready for input/i);
      assert.match(bar.textContent, /Uploaded but not pasted: \/saved/);
      action.click();
      hidden(true);
      hidden(false);
      assert.ok(bar.hidden && !desktop.disabled);
    }
    assert.deepEqual(adapters[0].pasteCalls, []);
  } finally { page.close(); }
});

test('grant revocation on another tab discards pending paths even if the original socket survives', async () => {
  const page = await boot({ mode: 'admin-mfa', upload: () => jsonResp({ path: '/private' }) });
  try {
    const { pick, desktop, doc, w, select, sockets, insert, bar } = page;
    pick(desktop);
    doc.querySelector('#btn-find').click();
    await settle();
    doc.querySelector('#btn-find-close').click();
    assert.ok(!insert.hidden);
    select('s2');
    await settle();
    sockets[1].open();
    sockets[1].close(1008, 'terminal grant invalid');
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    select('s1');
    await settle();
    assert.ok(!desktop.disabled && bar.hidden && insert.hidden);
    assert.doesNotMatch(bar.textContent, /private/);
  } finally { page.close(); }
});

for (const event of ['switch', 'lock', 'close', 'unload']) {
  test('late upload cannot paste or restore progress after tab ' + event, async () => {
    let finish;
    const page = await boot({ mode: 'admin-mfa', upload: () => new Promise(resolve => { finish = resolve; }) });
    try {
      const { pick, desktop, doc, select, adapters, bar } = page;
      pick(desktop);
      if (event === 'switch') select('s2');
      if (event === 'unload') page.w.dispatchEvent(new page.w.Event('pagehide'));
      if (event === 'lock') doc.querySelector('#btn-lock-toggle').click();
      if (event === 'close') {
        doc.querySelector('#btn-sbar-end').click();
        doc.querySelector('#end-confirm').click();
      }
      await settle();
      assert.ok(page.calls.find(call => call.url.endsWith('/upload')).opts.signal.aborted);
      finish(jsonResp({ path: '/old' }));
      await settle();
      assert.ok(bar.hidden);
      assert.deepEqual(adapters.flatMap(a => a.pasteCalls), []);
    } finally { page.close(); }
  });
}

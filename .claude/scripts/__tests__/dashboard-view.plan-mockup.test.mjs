// SPDX-License-Identifier: Apache-2.0
// Plan's stage 3, Mockup lab (parts/plan-mockup.js, drawn by parts/plan-page.js): each frame of a mockup, in the lab
// and in Compare, is an <iframe sandbox=""> of its own; pins and boxes show only on the (version digest, width, theme)
// they were put on, with inline composers and no prompt dialog; Compare works out its Control diff for the pair
// picked, and moves the focus with the page left where it is. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { isDeepStrictEqual } from 'node:util';
import { deliver, next, settle, full, cases, cssAt, advance, newCopy, tick, T0 } from './dashboard-view.helpers.mjs';
import { v2, key, $, frameSeen } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const sha = (c) => c.repeat(64);
// The mockups of the plan record: three versions, then one with no sha256 (not read: left out).
const MOCKUPS = [{ name: 'v1', sha256: sha('a') }, { name: 'v2', sha256: sha('b') }, { name: 'v3', sha256: sha('c') }, { name: 'v4' }];
// Each version's page as GET plan/mockup serves it: by name, and only for the sha256 MOCKUPS gives that name (the
// server refuses any other with 409, as a version saved again under the name has another).
const DOCS = {
  v1: '<main><button>Save</button><button>Cancel</button><a href="#h">Help</a></main>',
  v2: '<main><button>Save</button><button>Delete</button><button>Clear filter</button></main>',
  v3: '<main><button>Save</button><input placeholder="Search"></main>',
};
const SAVED = { decision: true, filed: false, mockup: true, review: false };
// A plan record as `conveyor.sh plan list` gives it, with its decision saved (stage 3 is open) and its mockups.
const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12, saved: SAVED, mockups: MOCKUPS };
// The page on Plan's stage 3. A GET of plan/mockup is answered with DOCS (kept in w.mockAsks); a prompt, alert or
// confirm dialog is kept in w.blocking. The pin layer is 1000 by 500 at (100, 50), as jsdom lays nothing out. talk:
// the plan's saved talk, {messages}, when it has one. plan: the record the plan list gives. session: the
// sessionStorage of an earlier page of the same tab (the page reloaded), when given. open: the panels opened too.
async function page(talk, plan = PLAN, session = null, open = [], annotate = true) {
  const d = full();
  const w = v2({ query: '?tab=plan', session, open }), fetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([plan]) });
  if (talk) w.talkReply = () => talk;
  w.mockAsks = [];
  // The sha256 of each version's file on the server now: a test changes it to save a version again before the plan
  // list is read again.
  w.served = Object.fromEntries(MOCKUPS.map((m) => [m.name, m.sha256]));
  w.planPosts = [];  // each POST to api/plans/<id>/…, answered 202 except a refused preflight or retry
  // What the server gave each lab frame by its token, as the frame reads it once drawn (jsdom loads no frame): the
  // status of its version by w.served then (w.frameGot). GET plan/mockup-seen answers from it, 404 for a token not
  // served (frameSeen()).
  const seen = frameSeen(w, (q) => (w.served[q.get('name')] === q.get('sha256') ? 200 : 409));
  w.fetch = (url, opt) => {
    const got = seen(url, opt);
    if (got) return got;
    if (opt && /^api\/plans\/[0-9a-f]{12}\//.test(url)) {
      w.planPosts.push({ url, body: JSON.parse(opt.body) });
      if (url.endsWith('/resume')) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('Its CLI still runs') });
      if (url.endsWith('/preflight')) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('Batch refused') });
      return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(`{"plan":"${PLAN.id}","run":2,"runId":"${PLAN.id}.2"}`) });
    }
    if (opt || !/^plan\/mockup\?/.test(url)) return fetch(url, opt);
    w.mockAsks.push(url);
    const q = new URLSearchParams(url.split('?')[1]), name = q.get('name');
    if (!w.served[name] || w.served[name] !== q.get('sha256')) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('saved again') });
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve(DOCS[name]) });
  };
  w.blocking = [];
  ['prompt', 'alert', 'confirm'].forEach((k) => { w[k] = (...a) => { w.blocking.push([k, ...a]); return null; }; });
  const box = w.HTMLElement.prototype.getBoundingClientRect;
  w.HTMLElement.prototype.getBoundingClientRect = function () {
    return this.id === 'plan-mock-layer' ? { left: 100, top: 50, width: 1000, height: 500, right: 1100, bottom: 550 } : box.call(this);
  };
  deliver(w, d);
  await settle(); await settle();
  $(w, '.plan-resume-row .btn').click();
  $(w, '#plan-stage-3').click();
  await settle(); await settle();
  if (annotate && $(w, '#plan-mock-layer')) {
    $(w, '#plan-mock-vp-desktop').click();
    $(w, '#plan-mock-tool-pin').click();
    await settle();
  }
  return w;
}
const frames = (el) => Array.from(el.querySelectorAll('iframe'));
const pins = (w) => Array.from(w.document.querySelectorAll('#plan-mock-layer [data-pin]'), (p) => p.textContent);
const cards = (w) => Array.from(w.document.querySelectorAll('.mock-pin-card'), (c) => c.textContent);
const typeIn = (w, sel, v) => { const f = $(w, sel); f.value = v; f.dispatchEvent(new w.Event('input', { bubbles: true })); };
const clickAt = (w, x, y) => $(w, '#plan-mock-layer').dispatchEvent(new w.MouseEvent('click', { bubbles: true, clientX: x, clientY: y }));
function select(w, selector, value) {
  const field = $(w, selector);
  field.value = value;
  assert.equal(field.value, value);
  field.dispatchEvent(new w.Event('change'));
}

test('a refused update must leave the saved sources visible and explain how to retry', async () => {
  const reason = 'the mockup turn read no file of the project';
  const w = await page(null, { ...PLAN, state: 'refused', reason, run: 3, mockupRun: 3,
    mockups: [MOCKUPS[0], { ...MOCKUPS[1], from: ['page.html', 'style.css'] }] });
  assert.match($(w, '.plan-mockup').textContent, /Started from: page\.html, style\.css/);
  assert.ok($(w, '#plan-bar').textContent.includes(reason));
  assert.equal($(w, '#plan-rerun-' + PLAN.id).textContent, 'Retry last turn');
});

test('Ctrl+Enter and Cmd+Enter must not bypass disabled pin and reply saves during a mockup run', async () => {
  const w = await page();
  await pin(w, 200, 150, 'Original note');
  const running = { ...PLAN, state: 'running', run: 2, live: { run: 2, kind: 'mockup', alive: true } };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([running]) });
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-pin-edit-pin-1').click();
  typeIn(w, '#plan-pin-text', 'Changed note');
  assert.ok($(w, '#plan-pin-save').disabled);
  key(w, 'Enter', $(w, '#plan-pin-text'), { ctrlKey: true });
  assert.match(cards(w)[0], /Original note/);
  $(w, '#plan-pin-cancel').click();
  $(w, '#plan-pin-reply-pin-1').click();
  typeIn(w, '#plan-reply-text', 'New reply');
  assert.ok($(w, '#plan-reply-save').disabled);
  key(w, 'Enter', $(w, '#plan-reply-text'), { metaKey: true });
  assert.doesNotMatch(cards(w)[0], /New reply/);
});

test('a stale or failed preview must not replace the last good frame or reset its scroll', async () => {
  const w = await page(null, { ...PLAN, mockups: MOCKUPS.slice(0, 2) });
  select(w, '#plan-mock-ver', 'v1');
  const fetch = w.fetch, asks = [];
  w.fetch = (url, opt) => url.endsWith('&preview=1')
    ? new Promise((resolve) => asks.push({ url, resolve })) : fetch(url, opt);
  const update = async (plan) => {
    w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([plan]) });
    advance(w, 30000); await settle(); await settle();
  };
  const show = (seq) => update({ ...PLAN, run: 2, state: 'running', mockups: MOCKUPS.slice(0, 2),
    live: { kind: 'mockup', run: 2, alive: true, preview: { seq, bytes: 10 } } });
  const answer = async (status, seq) => {
    asks.at(-1).resolve({ status, headers: { get: (k) => k === 'X-Preview-Seq' ? String(seq) : null } });
    await settle();
  };
  await show(1);
  // jsdom does not enforce CSP. Only a URL navigation gives the frame the mockup's inline styles and data images.
  const loaded = async (run, seq) => {
    const back = frames($(w, '.plan-mockup')).find((f) => f.style.display === 'none');
    assert.equal(back.hasAttribute('srcdoc'), false);
    const token = new URL(back.src).searchParams.get('frame');
    assert.match(token, /^[0-9a-f]{32}$/);
    assert.equal(back.getAttribute('src'), `plan/mockup-live?repo=sample&id=${PLAN.id}&run=${run}&seq=${seq}&frame=${token}`);
    back.dispatchEvent(new w.Event('load'));
    await settle();
    assert.equal(asks.at(-1).url, `plan/mockup-seen?frame=${token}&preview=1`);
    return back;
  };
  assert.match($(w, '.plan-mockup').textContent, /Live preview · not saved/);
  assert.equal($(w, '#plan-mock-ver, #plan-mock-layer, #plan-compare, #plan-mock-tool-box, #plan-mock-tool-pin'), null);
  const box = $(w, '.plan-mockup .mock-scroll'), pair = frames(box);
  assert.deepEqual(pair.map((f) => f.getAttribute('sandbox')), ['', '']);
  const visible = () => frames($(w, '.plan-mockup')).find((f) => f.style.display !== 'none');
  const first = await loaded(2, 1);
  assert.notEqual(visible(), first);
  await answer(200, 1);
  assert.equal(visible(), first);
  box.scrollTop = 91;
  await show(2);
  await loaded(2, 2);
  await show(3); await show(4);
  assert.equal(asks.length, 2);
  assert.equal(visible(), first);
  await answer(200, 3);
  await loaded(2, 4);
  assert.equal(visible(), first);
  await answer(409, 4);
  assert.equal(visible(), first);
  await show(5);
  const next = await loaded(2, 5);
  await answer(200, 5);
  assert.notEqual(visible(), first);
  assert.equal(visible(), next);
  assert.equal($(w, '.plan-mockup .mock-scroll').scrollTop, 91);
  await update({ ...PLAN, run: 2, state: 'running', mockups: MOCKUPS.slice(0, 2),
    live: { kind: 'mockup', run: 2, alive: true, preview: { seq: 6, bytes: 0 } } });
  assert.equal(box.isConnected, false);
  await update({ ...PLAN, run: 2, mockupRun: 2 });
  assert.equal($(w, '#plan-mock-ver').value, 'v3');
  assert.match(visible().src, /name=v3/);
  await update({ ...PLAN, cli: 'antigravity', state: 'running', run: 3,
    live: { kind: 'mockup', run: 3, alive: true, preview: { seq: 1, bytes: 10 } } });
  await loaded(3, 1);
  await update({ ...PLAN, cli: 'antigravity', run: 3, mockupRun: 3, state: 'failed', reason: 'No HTML document' });
  await answer(200, 1);
  assert.match($(w, '#plan-bar').textContent, /No HTML document/);
  assert.equal($(w, '.plan-mockup iframe[src*="mockup-live"]'), null);
});

test('OpenCode must replace the saved frame with read activity and the no-preview notice', async () => {
  const w = await page(null, { ...PLAN, cli: 'opencode', mockups: MOCKUPS.slice(0, 1), state: 'running',
    live: { run: 1, kind: 'mockup', alive: true, streams: false, activity: { reads: 3, files: ['a.txt', 'ui/b.js', 'c.css'] } } });
  const stage = $(w, '.plan-mockup');
  assert.ok(stage.textContent.includes('The planner has read 3 files. Last: a.txt, ui/b.js, c.css'));
  assert.ok(stage.textContent.includes('OpenCode gives its page when it is complete. No live preview.'));
  assert.equal(stage.querySelector('iframe'), null);
});

test('Codex must show the no-preview notice instead of the creation message before the first read', async () => {
  const w = await page(null, { ...PLAN, cli: 'codex', mockups: [], saved: { ...SAVED, mockup: false },
    state: 'running', live: { run: 1, kind: 'mockup', alive: true, streams: false, activity: { reads: 0, files: [] } } });
  const stage = $(w, '.plan-mockup');
  assert.ok(stage.textContent.includes('Codex gives its page when it is complete. No live preview.'));
  assert.doesNotMatch(stage.textContent, /The mockup is being created|The planner has read/);
  assert.equal($(w, '.plan-mockup iframe'), null);
});

test('a live mockup must count up without a refresh and block conflicting actions only until it ends', async () => {
  const idle = { ...PLAN, mockups: [], saved: { ...SAVED, mockup: false }, batchFresh: true, seatsMax: 6 };
  const live = { run: 2, kind: 'mockup', startedAt: new Date(T0 - 62000).toISOString(),
    alive: true, lastOutputAt: new Date(T0 - 3000).toISOString(), usd: 0.61 };
  const w = await page(null, { ...idle, state: 'running', run: live.run, live });
  const bar = () => $(w, '.plan-bar-run').textContent;
  assert.ok(bar().includes('The mockup is being created · started ' + w.DASH_APP.stamp(T0 - 62000, { seconds: true })));
  assert.match(bar(), /1m 2s · process alive, last output 3 s ago · \$0\.61 so far/);
  tick(w, 1000);
  assert.match(bar(), /1m 3s · process alive, last output 4 s ago/);
  assert.equal($(w, '#plan-stage-3 .plan-step-count').textContent, 'running');
  assert.equal($(w, '#plan-mock-create, #plan-mock-back'), null);
  assert.ok($(w, '.plan-mockup').textContent.includes('The mockup is being created. It shows here when the run ends.'));
  const check = (selector, locked) => {
    const b = $(w, selector);
    assert.equal(b.disabled, locked, selector);
    assert.equal(b.title, locked ? 'A run of this plan is in flight' : '', selector);
  };
  const controls = (locked) => {
    for (const act of ['rename', 'copy', 'delete']) check(`#plan-${act}-${PLAN.id}`, locked);
    check('#plan-chat-form button', locked);
    $(w, '#plan-stage-4').click();
    check('#plan-rv-run', locked);
    check('#plan-rv-draft', locked);
    $(w, '#plan-back').click();
    $(w, '#plan-new').click();
    check('#plan-start', locked);
  };
  controls(true);
  // When the planner and review share a number, only the review owns this output and cost.
  const both = { ...idle, state: 'running', run: 2, round: { state: 'running', round: 2 },
    live: { ...live, kind: 'review', usd: null, lastOutputAt: null } };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([both]) });
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-back').click();
  $(w, '#plan-resume-' + PLAN.id).click();
  const stop = $(w, '#plan-stop-review-' + PLAN.id);
  assert.equal(stop.disabled, false);
  assert.match(stop.parentElement.textContent, /Review round 2 is running/);
  assert.doesNotMatch(stop.parentElement.textContent, /last output|so far/);
  assert.doesNotMatch($(w, '#plan-stop-' + PLAN.id).parentElement.textContent, /Review round/);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([idle]) });
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-stage-3').click();
  assert.equal($(w, '.plan-bar-run'), null);
  check('#plan-mock-create', false);
  check('#plan-mock-back', false);
  controls(false);
  // A dead mockup runner used to leave only Stop run and block the retry at confirmation.
  const dead = { ...idle, state: 'running', run: live.run, live: { ...live, alive: false } };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([dead]) });
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-back').click();
  $(w, '#plan-resume-' + PLAN.id).click();
  assert.equal($(w, '.plan-bar-run .chip-warn').textContent, "the run's process is gone");
  assert.doesNotMatch(bar(), /Stop run|process alive/);
  const retry = $(w, '.plan-bar-run button');
  assert.equal(retry.textContent, 'Retry last turn');
  retry.click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts[0].url, `api/plans/${PLAN.id}/resume`);
  assert.equal(w.planPosts[0].body.rev, PLAN.planRev);
  // A surviving CLI blocks resume. The refusal used to leave no way to stop it.
  const stopRun = $(w, '.plan-bar-run button');
  assert.equal(stopRun.textContent, 'Stop run');
  stopRun.click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts[1].url, `api/plans/${PLAN.id}/stop`);
  assert.equal(w.planPosts[1].body.run, live.run);
  assert.equal(w.planPosts[1].body.rev, PLAN.planRev);
});

test('Create mockup asks for cost confirmation before sending the first version', async () => {
  const w = await page(null, { ...PLAN, mockups: [], saved: { ...SAVED, mockup: false } });
  $(w, '#plan-mock-create').click();
  assert.match($(w, 'dialog.plan-confirm').textContent, /Final cost unknown/);
  assert.deepEqual(w.planPosts, []);
  $(w, '#plan-confirm').click();
  await settle();
  assert.equal(w.planPosts[0].url, `api/plans/${PLAN.id}/mockup`);
});

// Bug it catches: Save accepts over 1000 characters or loses the selected control, 768 allows marks,
// or Update stays visible with no open pins in view.
test('Show recovers the exact pin view and Fit and Exact px store the same point', async () => {
  const w = await page(null, PLAN, null, [], false);
  const click = (id) => $(w, '#plan-' + id).click();
  const version = (v) => select(w, '#plan-mock-ver', v);
  version('v2');
  click('mock-vp-mobile');
  click('mock-theme-dark');
  click('mock-tool-pin');
  await settle();
  const layer = $(w, '#plan-mock-layer');
  layer.getBoundingClientRect = () => ({ left: 100, top: 50, width: 195, height: 450 });
  clickAt(w, 139, 275);
  typeIn(w, '#plan-pin-text', 'x'.repeat(1001));
  click('pin-save');
  assert.match($(w, '.mock-why').textContent, /1000/);
  typeIn(w, '#plan-pin-text', 'Check spacing');
  select(w, '#plan-pin-anchor', 'Clear filter');
  click('pin-save');
  await settle();
  assert.match(cards(w)[0], /Clear filter/);
  click('mock-fit');
  $(w, '#plan-mock-layer').getBoundingClientRect = () => ({ left: 100, top: 50, width: 390, height: 900 });
  clickAt(w, 178, 500);
  assert.equal($(w, '.mock-pin.draft').style.left, '20%');
  assert.equal($(w, '.mock-pin.draft').style.top, '50%');
  click('pin-close');
  assert.deepEqual(pins(w), ['1']);
  clickAt(w, 250, 250);
  click('pin-cancel');
  assert.equal($(w, '#plan-pin-composer'), null);
  click('mock-tool-browse');
  version('v1');
  click('mock-vp-tablet');
  assert.equal($(w, '.mock-stage').dataset.px, '768');
  assert.ok($(w, '#plan-mock-tool-box').disabled);
  click('mock-vp-desktop');
  click('mock-theme-light');
  assert.equal($(w, '.mock-stage').dataset.px, '1280');
  assert.equal($(w, '.mock-frame').dataset.theme, 'light');
  version('v3');
  assert.ok(!$(w, '#plan-pins-send'));
  assert.equal($(w, '#plan-show-pin-1').textContent, 'Show #1 · v2 / 390 Dark');
  click('show-pin-1');
  assert.equal($(w, '#plan-mock-ver').value, 'v2');
  assert.equal($(w, '.mock-stage').dataset.px, '390');
  assert.equal($(w, '.mock-frame').dataset.theme, 'dark');
  const mark = $(w, '.mock-pin.active');
  assert.deepEqual([mark.style.left, mark.style.top], ['20%', '50%']);
  click('pins-send');
  assert.match($(w, 'dialog.plan-confirm').textContent, /Check spacing[\s\S]*Final cost unknown/);
  click('cancel');
  assert.deepEqual(w.planPosts, []);
});
// A pin put at (x, y) of the page with note, saved.
async function pin(w, x, y, note) {
  clickAt(w, x, y);
  typeIn(w, '#plan-pin-text', note);
  $(w, '#plan-pin-save').click();
  await settle();
}
// Every frame's sandbox: there, empty, so it holds no allow-scripts nor allow-same-origin; and its page asked for by
// the version's name and its own sha256 (by name alone, a version saved again would show under the old pins), and a
// lab frame's by its own frame token.
const sandboxed = (list, where) => {
  assert.ok(list.length, `${where} has frames`);
  list.forEach((f) => {
    assert.equal(f.getAttribute('sandbox'), '', `${where}: ${f.title} is sandboxed with no allowance`);
    const m = /^plan\/mockup\?repo=[^&]+&id=0123456789ab&name=(v\d)&sha256=([0-9a-f]{64})(&frame=[0-9a-f]{32})?$/.exec(f.getAttribute('src'));
    assert.ok(m, `${where}: ${f.title} shows the plan's mockup route, not ${f.getAttribute('src')}`);
    assert.equal(m[2], MOCKUPS.find((v) => v.name === m[1]).sha256, `${where}: ${f.title} asks for its own version's sha256`);
  });
};

// Bug it catches: the stages drawn as a list down the left with each stage's fixed line, so no row of 5 stage buttons,
// no tick on a done stage out of view and no decided count from the plan list; Mockup lab not opening the lab; and a
// head with the plan's id in place of its title (the plan list's title) and its id and planner chips.
test('the stages are one row of 5 buttons, and Decisions done shows a tick and 2/2 decided with Mockup lab in view', async () => {
  const opts = [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }];
  const w = await page(undefined, { ...PLAN, title: 'Fix retries. Keep the queue.', decisions: [{ id: 'D-01', title: 'Store', options: opts, chosen: 'A' }, { id: 'D-02', title: 'Pager', options: opts, chosen: 'B' }] });
  assert.deepEqual(Array.from($(w, '.plan-stepper .plan-head').children, (x) => x.textContent),
    ['Fix retries. Keep the queue.', PLAN.id, 'claude · claude-opus-5-5 · high', 'Rename', 'Duplicate', 'Delete'],
    'the title, id and planner chips, then the plan actions');
  const rows = w.document.querySelectorAll('.plan-stepper .plan-steps');
  // ct-shell.css at width (cssAt) in a style element while got(): jsdom lays nothing out, but it applies the rules.
  const styled = (width, got) => {
    const s = w.document.createElement('style');
    s.textContent = cssAt(width); w.document.head.append(s);
    try { return got(); } finally { s.remove(); }
  };
  const spans = $(w, '.plan-title').querySelectorAll('span');
  assert.equal(spans.length, 2, 'the title has 2 sentences');
  assert.deepEqual(styled(1440, () => Array.from(spans, (s) => w.getComputedStyle(s).display)), ['inline', 'inline'],
    'a title of 2 sentences stays on one line, not a block per sentence');
  assert.equal(rows.length, 1, 'one row holds the stage buttons');
  assert.deepEqual(Array.from(rows[0].children, (b) => `${b.tagName} ${b.id}`), [1, 2, 3, 4, 5].map((n) => `BUTTON plan-stage-${n}`));
  assert.ok($(w, '.plan-mockup'), 'the click on Mockup lab with stage 3 open shows the Mockup lab');
  assert.equal($(w, '#plan-stage-3').getAttribute('aria-current'), 'step');
  assert.equal($(w, '#plan-stage-2 .plan-step-num').textContent, '✓', 'Decisions is done and not in view');
  assert.match($(w, '#plan-stage-2').textContent, /Decisions 2\/2/);
  assert.equal($(w, '#plan-stage-3 .plan-step-num').textContent, '3', 'the stage in view shows its number, done or not');
  assert.match($(w, '.plan-stepper').textContent, /3\/5 stages met/, 'the plan, its decisions and its mockup are saved');
  const cols = (width) => styled(width, () => w.getComputedStyle(rows[0]).gridTemplateColumns);
  assert.equal(cols(1440), 'repeat(5, minmax(0px, 1fr))', 'one row of 5 on a wide window');
  assert.equal(cols(551), 'repeat(5, minmax(0px, 1fr))', 'one row of 5 above the phone breakpoint');
  assert.equal(cols(550), 'repeat(3, minmax(0px, 1fr))', 'three then two keeps the last section off a third row');
});

// At 660px the stage bar and rail used extra rows even with room across the page.
// The option's letter was plain text, not a badge in the
// accent's colours when chosen. Then a re-read of the plan list with a new pick that did not reach the stage bar's
// count or the rail row's letter, and "D1" or Start plan clicks that did not open their card or stage.
test('at 660px the stages fit one row, questions and cards wrap, and a new pick reaches the bar and the rail', async () => {
  const opts = [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }];
  const dec = (b) => [{ id: 'D-01', title: 'Store', category: 'UX', options: opts, chosen: 'A' }, { id: 'D-02', title: 'Pager', options: opts, chosen: b }];
  const plan = { ...PLAN, saved: { ...SAVED, decision: false }, decisions: dec(undefined) };
  const w = await page(undefined, plan);
  $(w, '#plan-stage-2').click(); await settle();
  // D-02 first, so the card in view is not D-01 before the click on D-01's row (else a dead row would pass).
  $(w, '#plan-dec-2').click(); await settle();
  assert.doesNotMatch($(w, '.plan-dec-main').textContent, /Store/, 'D-02 is in view before the click on D-01');
  $(w, '#plan-dec-1').click(); await settle();
  assert.match($(w, '.plan-dec-main').textContent, /Store/, 'the click on "D-01 · A" shows the card of D-01');
  assert.equal($(w, '#plan-dec-1').getAttribute('aria-current'), 'step', 'the D-01 row is the one in view');
  assert.equal($(w, '#plan-opt-A').getAttribute('aria-pressed'), 'true');
  const s = w.document.createElement('style');
  s.textContent = cssAt(660); w.document.head.append(s);
  try {
    const cs = (sel) => w.getComputedStyle($(w, sel));
    assert.equal(cs('.plan-stepper .plan-steps').gridTemplateColumns, 'repeat(5, minmax(0px, 1fr))');
    const rail = cs('.plan-dec-rail .onboard-steps');
    assert.deepEqual([rail.flexDirection, rail.flexWrap], ['row', 'wrap']);
    assert.equal(cs('.plan-dec-main .options-grid').gridTemplateColumns, 'repeat(auto-fit, minmax(min(100%, 260px), 1fr))');
    const on = cs('#plan-opt-A .opt-letter'), off = cs('#plan-opt-B .opt-letter');
    assert.deepEqual([on.width, on.height, on.borderStyle, off.width, off.borderStyle], ['22px', '22px', 'solid', '22px', 'solid'], 'each letter is a framed badge');
    // The stage in view's number badge has the accent's background and text colours: the chosen letter has the same.
    const num = cs('#plan-stage-2 .plan-step-num');
    assert.deepEqual([on.backgroundColor, on.color, on.borderColor], [num.backgroundColor, num.color, num.backgroundColor], 'the chosen letter takes the accent');
    assert.notEqual(off.backgroundColor, num.backgroundColor, 'a letter not chosen keeps the plain badge');
  } finally { s.remove(); }
  const row = $(w, '#plan-dec-2');
  assert.equal(row.lastChild.textContent, 'Open');
  assert.match($(w, '#plan-stage-2').textContent, /Decisions 1\/2/);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...plan, decisions: dec('B') }]) });
  w.clock += 60000;
  next(w, full());
  await settle(); await settle();
  assert.equal($(w, '#plan-dec-2').lastChild.textContent, 'B', 'the rail row shows the new chosen letter at its right');
  assert.match($(w, '#plan-stage-2').textContent, /Decisions 2\/2/, 'the stage bar shows the new count');
  $(w, '#plan-stage-1').click(); await settle();
  assert.equal($(w, '.plan-stepper [aria-current="step"]').id, 'plan-stage-1');
  assert.ok($(w, '#plan-original'), 'the click on Brief opens stage 1');
});

// Issue 3266. Bug it catches: a fresh lab drew the mockup at its own 1280px (Fit off by default), wider than a 660px
// page; Fit is on by default, and its scale keeps the stage's right edge inside the box.
test('a fresh Mockup lab is on Fit, and Fit scales a 1280px stage inside a 660px box', async () => {
  const w = await page(null, PLAN, null, [], false);
  assert.equal($(w, '.mock-stage').dataset.px, '390');
  assert.equal($(w, '#plan-mock-layer').dataset.tool, 'browse');
  clickAt(w, 350, 300);
  assert.equal($(w, '#plan-pin-composer'), null);
  $(w, '#plan-mock-vp-desktop').click();
  assert.ok($(w, '.plan-mockup .mock-stage').classList.contains('fit'), 'the stage of a fresh draft has the class fit');
  assert.ok($(w, '.plan-mockup .mock-scroll').classList.contains('fit'));
  const scale = Number(/^scale\((.+)\)$/.exec(w.PLAN_MOCKUP.fitStyle(660, 1280, 900).transform)[1]);
  assert.ok(scale < 1, `the scale ${scale} is below 1`);
  assert.ok(1280 * scale <= 660, `the right edge ${1280 * scale} is inside 660px`);
});

// Issue 3267. Bug it catches: a Fit button whose label or stage class does not follow its clicks (M1944), and a lab
// with no Back to decisions (M2428), so the owner had to find stage 2 in the stepper.
test('Fit ✓ toggles to Exact px and back with the stage class, and Back to decisions opens stage 2', async () => {
  const w = await page();
  const fitBtn = () => $(w, '#plan-mock-fit'), fitOn = () => $(w, '.plan-mockup .mock-stage').classList.contains('fit');
  assert.equal(fitBtn().textContent, 'Fit ✓');
  fitBtn().click(); await settle();
  assert.deepEqual([fitBtn().textContent, fitOn()], ['Exact px', false], 'one click: Exact px, no fit class');
  fitBtn().click(); await settle();
  assert.deepEqual([fitBtn().textContent, fitOn()], ['Fit ✓', true], 'a second click switches it back');
  const back = $(w, '#plan-mock-back');
  assert.equal(back.textContent, 'Back to decisions');
  back.click(); await settle();
  assert.equal($(w, '.plan-stepper [aria-current="step"]').id, 'plan-stage-2');
  assert.ok($(w, '.plan-decisions'), 'Decisions is drawn');
});

test('inspecting Mockup without saved choices explains what is missing and keeps the lab shut', async () => {
  const w = await page(undefined, { ...PLAN, saved: { ...SAVED, decision: false, mockup: false } });
  $(w, '#plan-stage-1').click();
  $(w, '#plan-stage-3').click();
  await settle();
  assert.equal($(w, '.plan-stepper [aria-current="step"]').id, 'plan-stage-3');
  assert.match($(w, '.plan-stage[data-stage="3"]').textContent, /Choose an option/);
  assert.ok(!$(w, '.plan-mockup'), 'the lab stays shut');
  assert.ok($(w, '#plan-mock-create').disabled);
  $(w, '#plan-mock-back').click();
  assert.ok($(w, '.plan-decisions'));
});

// Bug it catches: the Mockup lab button counting the open pins of every width and theme of the version, so a pin put
// at 1280px still shows as open at 390px, where the lab has none.
test('the Mockup lab button counts the open pins of the width and theme in view', async () => {
  const w = await page();
  await pin(w, 350, 300, 'Make the header shorter');
  assert.match($(w, '#plan-stage-3').title, /v3 · 1 open pins/);
  $(w, '#plan-mock-vp-mobile').click();
  assert.match($(w, '#plan-stage-3').title, /v3 · 0 open pins/);
});

// Bug it catches: a mockup frame let run its scripts or read the Board's origin (allow-scripts, allow-same-origin, or
// no sandbox), and a CSP change beyond the frame-src the lab needs (the Board's own page let load more).
test('every mockup frame is sandbox="" in the lab and in Compare, and the CSP only gains frame-src self', async () => {
  const w = await page();
  assert.equal($(w, 'meta[http-equiv="Content-Security-Policy"]').content,
    "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; font-src 'none'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-src 'self'");
  for (const vp of ['desktop', 'mobile', 'tablet']) {
    $(w, `#plan-mock-vp-${vp}`).click();
    sandboxed(frames($(w, '.plan-mockup')), `the lab at ${vp}`);
  }
  $(w, '#plan-compare').click();
  for (const mode of ['side', 'curtain']) {
    $(w, `#plan-cmp-mode-${mode}`).click();
    const list = frames($(w, '#plan-compare-modal'));
    assert.equal(list.length, 2, `${mode} shows Before and After`);
    sandboxed(list, `Compare's ${mode}`);
  }
  assert.match($(w, '.plan-mockup').textContent, /1 mockup of the plan could not be read/, 'a version with no sha256 is left out, and said');
});

// Bug it catches: a pin or a box keyed by the version's name, or not by width or theme, so it shows on a mockup it was
// not put on (the 390px layout, the light theme, another version, or new text saved under the same name); or a drag
// with the Box tool that puts no box.
test('a pin and a box show only on the version digest, width and theme they were put on', async () => {
  const w = await page();
  await pin(w, 350, 300, 'Make the header shorter');
  assert.deepEqual(pins(w), ['1']);
  assert.equal($(w, '#plan-mock-layer [data-pin]').style.left, '25%', 'placed at the point clicked, by the layer\'s box');
  $(w, '#plan-mock-tool-box').click();
  const drag = (type, x, y) => $(w, '#plan-mock-layer').dispatchEvent(new w.MouseEvent(type, { bubbles: true, clientX: x, clientY: y }));
  drag('mousedown', 600, 100); drag('mouseup', 800, 200);
  typeIn(w, '#plan-pin-text', 'Group these two buttons');
  $(w, '#plan-pin-save').click();
  await settle();
  assert.deepEqual(pins(w), ['1', '2']);
  const b = w.document.querySelectorAll('#plan-mock-layer [data-pin]')[1].style;
  assert.deepEqual([b.left, b.top, b.width, b.height], ['50%', '10%', '20%', '20%'], 'the box spans the drag, by the layer\'s box');
  $(w, '#plan-mock-vp-mobile').click();
  assert.deepEqual([pins(w), cards(w)], [[], []], 'not at 390px');
  $(w, '#plan-mock-vp-desktop').click();
  $(w, '#plan-mock-theme-light').click();
  assert.deepEqual(pins(w), [], 'not on the light theme');
  $(w, '#plan-mock-theme-dark').click();
  const ver = $(w, '#plan-mock-ver');
  ver.value = 'v2'; ver.dispatchEvent(new w.Event('change'));
  assert.deepEqual(pins(w), [], 'not on another version');
  assert.ok(!$(w, '#plan-pins-send'), 'no open pin to send on v2');
  ver.value = 'v3'; ver.dispatchEvent(new w.Event('change'));
  assert.deepEqual(pins(w), ['1', '2'], 'back on its own version, width and theme');
  $(w, '#plan-mock-vp-tablet').click();
  assert.ok($(w, '#plan-mock-tool-pin').disabled, '768px is a preview: no pin tool');
  assert.deepEqual(pins(w), []);
  $(w, '#plan-mock-vp-desktop').click();
  // v3 saved again with new text: the same name, another sha256, read once the plan list is read again.
  const again = MOCKUPS.map((m) => (m.name === 'v3' ? { ...m, sha256: sha('d') } : m));
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, mockups: again }]) });
  w.clock += 60000;
  next(w, full());
  await settle(); await settle();
  assert.equal($(w, '#plan-mock-ver').value, 'v3');
  assert.deepEqual(pins(w), [], 'not on the new text of v3');
  assert.match(frames($(w, '.plan-mockup'))[0].getAttribute('src'), new RegExp(`&name=v3&sha256=${sha('d')}&frame=[0-9a-f]{32}$`), 'the frame asks for the new text by its own sha256');
});

test('without pins the owner can reject a whole version or request a change without losing the text mid-run', async () => {
  const plan = { ...PLAN, runUsd: 0.24, mockups: MOCKUPS.slice(0, 2) };
  const w = await page(null, plan);
  assert.ok(!$(w, '#plan-pins-send'));
  assert.match($(w, '.mock-pins').textContent, /No pins on this version.*Use Pin or Box to mark a control, or Ask for a change\./);
  const again = $(w, '#plan-mock-again');
  assert.equal(again.textContent, 'Make it again');
  assert.equal(again.nextElementSibling.textContent, '~$0.24');
  again.click();
  assert.equal(w.planPosts.length, 0);
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts[0].url, `api/plans/${PLAN.id}/mockup`);
  assert.equal(w.planPosts[0].body.message, 'Version v2 was refused as a whole. Do not start from it.');
  const change = $(w, '#plan-mock-change');
  assert.equal(change.textContent, 'Ask for a change');
  assert.equal(change.nextElementSibling.textContent, '~$0.24');
  change.click();
  assert.ok($(w, '#plan-change-send').disabled);
  typeIn(w, '#plan-change-text', 'Move Save');
  $(w, '#plan-change-send').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts[1].url, `api/plans/${PLAN.id}/mockup`);
  assert.match(w.planPosts[1].body.message, /v2 .*1280px.*dark theme.*\nMove Save/);
  const running = { ...plan, run: 2, state: 'running', live: { run: 2, kind: 'mockup', alive: true } };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([running]) });
  advance(w, 30000); await settle(); await settle();
  assert.equal($(w, '#plan-change-text').value, 'Move Save');
  assert.ok($(w, '#plan-change-send').disabled);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, run: 2 }]) });
  advance(w, 30000); await settle(); await settle();
  assert.ok(!$(w, '#plan-change-text'));
  const versions = (id) => Array.from($(w, id).options, (o) => o.value);
  assert.deepEqual(versions('#plan-mock-ver'), ['v1', 'v2', 'v3']);
  $(w, '#plan-compare').click();
  assert.deepEqual(versions('#plan-cmp-a'), ['v1', 'v2', 'v3']);
});

test('asking for a change must include both open pins in the selected view', async () => {
  const w = await page();
  await pin(w, 350, 300, 'Shorter header');
  await pin(w, 700, 400, 'Higher footer');
  assert.equal($(w, '#plan-pins-send').textContent, 'Update from 2 open pins');
  $(w, '#plan-mock-change').click();
  typeIn(w, '#plan-change-text', 'Move Save');
  $(w, '#plan-change-send').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  const post = w.planPosts.find((p) => p.url.endsWith('/mockup'));
  assert.match(post.body.message, /v3 .*1280px.*dark theme[\s\S]*Shorter header[\s\S]*Higher footer[\s\S]*Move Save/);
});

// Bug it catches: Update mockup from open pins armed as a plain planner turn (POST …/step), so the planner's revised
// page was never saved as the plan's mockup; it goes to …/mockup, whose answer the host saves (`plan mockup`).
test('Update mockup from open pins, confirmed, asks for a mockup turn with the pins', async () => {
  const w = await page();
  await pin(w, 350, 300, 'Make the header shorter');
  $(w, '#plan-pins-send').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${PLAN.id}/mockup`]);
  assert.match(w.planPosts[0].body.message, /from these open pins:\n#1 [\s\S]*Make the header shorter/);
});

// Bug it catches: Update mockup armed a paid planner run with no cost on it, and a cost read once and kept when the
// plan list later gave the plan a new mean run cost (runUsd).
test('Update mockup shows the plan\'s mean run cost, arms a mockup turn, and takes a new runUsd from the plan list', async () => {
  const w = await page(null, { ...PLAN, runUsd: 0.24 });
  await pin(w, 350, 300, 'Make the header shorter');
  await pin(w, 700, 400, 'Move the footer up');
  assert.equal($(w, '#plan-pins-send').textContent, 'Update from 2 open pins');
  assert.equal($(w, '#plan-pins-estimate').textContent, '~$0.24');
  // Bug it catches: the button below the pin list, out of the mockup's order (M2421: beside the stage heading).
  assert.equal($(w, '#plan-pins-send').previousElementSibling.textContent, 'Mockup');
  assert.equal($(w, '#plan-pins-send').className, 'btn btn-primary');
  $(w, '#plan-pins-send').click();
  assert.match($(w, '#plan-bar .plan-bar-what').textContent, /update its mockup from 2 open pins/);
  assert.ok($(w, '#plan-confirm'), 'the bar asks for a confirm');
  $(w, '#plan-cancel').click();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, runUsd: 0.5 }]) });
  w.clock += 60000;
  next(w, full());
  await settle(); await settle();
  assert.equal($(w, '#plan-pins-estimate').textContent, '~$0.50');
});

// Bug it catches: placing, editing, replying or deleting through a blocking prompt, an edit or a delete with no way
// back, a pin put on a control the version does not have, and a pin that cannot be placed with no mouse.
test('pins are placed from the keyboard and edited, replied to, deleted and undone inline, with no prompt', async () => {
  const w = await page();
  const layer = $(w, '#plan-mock-layer');
  for (let i = 0; i < 5; i += 1) key(w, 'ArrowRight', layer);
  key(w, 'ArrowDown', $(w, '#plan-mock-layer'), { shiftKey: true });
  key(w, 'Enter', $(w, '#plan-mock-layer'));
  assert.match($(w, '#plan-pin-composer').textContent, /New pin at \(60%, 60%\)/);
  $(w, '#plan-pin-save').click();
  assert.match($(w, '#plan-pin-composer').textContent, /an empty pin is not saved/, 'a blank pin is refused in place');
  typeIn(w, '#plan-pin-text', 'Bigger Save');
  select(w, '#plan-pin-anchor', 'Save');
  $(w, '#plan-pin-save').click();
  await settle(); await settle();  // a new pin is kept once its version is read again
  assert.match(cards(w)[0], /button "Save"/, 'put on the control the version has');
  $(w, '#plan-pin-edit-pin-1').click();
  typeIn(w, '#plan-pin-text', 'Bigger Save, in green');
  select(w, '#plan-pin-anchor', '');
  $(w, '#plan-pin-save').click();
  assert.match(cards(w)[0], /Bigger Save, in green/);
  assert.doesNotMatch(cards(w)[0], /button "/, 'No control clears the saved anchor');
  $(w, '#plan-pin-stat-pin-1').click();
  assert.ok(!$(w, '#plan-pins-send'));
  $(w, '#plan-pin-stat-pin-1').click();
  assert.equal($(w, '#plan-pins-send').disabled, false);
  $(w, '#plan-pin-reply-pin-1').click();
  typeIn(w, '#plan-reply-text', 'Use the brand green');
  $(w, '#plan-reply-save').click();
  assert.match(cards(w)[0], /Use the brand green/);
  $(w, '#plan-pin-del-pin-1').click();
  assert.deepEqual([pins(w), cards(w)], [[], []]);
  assert.equal(w.document.activeElement.id, 'plan-pin-undo', 'the focus goes to Undo');
  $(w, '#plan-pin-undo').click();
  assert.deepEqual(pins(w), ['1']);
  assert.match(cards(w)[0], /Use the brand green/, 'Undo gives the pin back with its reply');
  assert.deepEqual(w.blocking, [], 'no prompt, alert or confirm opened');
});

// Bug it catches: a Control diff worked out once (or for another pair) and kept when the pair changes, and a
// Compare that scrolls the page as it moves the focus.
test('Compare works out its Control diff for the pair picked, and moves the focus without a scroll', async () => {
  const w = await page();
  const calls = [], focus = w.HTMLElement.prototype.focus;
  w.HTMLElement.prototype.focus = function (o) { calls.push([this.id, o]); return focus.call(this, o); };
  $(w, '#plan-compare').click();
  assert.deepEqual([$(w, '#plan-cmp-a').value, $(w, '#plan-cmp-b').value], ['v2', 'v3'], 'the version before the one in view, then it');
  $(w, '#plan-cmp-mode-diff').click();
  await settle(); await settle();
  const rows = () => Array.from(w.document.querySelectorAll('.mock-diff-row'), (r) => r.textContent);
  assert.deepEqual(rows(), ['Removedbutton "Delete"', 'Removedbutton "Clear filter"', 'Addedinput "Search"']);
  const a = $(w, '#plan-cmp-a');
  a.value = 'v1'; a.dispatchEvent(new w.Event('change'));
  await settle(); await settle();
  assert.deepEqual(rows(), ['Removedbutton "Cancel"', 'Removeda "Help"', 'Addedinput "Search"'], 'worked out again for v1 → v3');
  assert.equal(w.document.activeElement.id, 'plan-cmp-a', 'the focus stays on the field changed');
  // Bug it catches: reopening Compare reset After to the version in view.
  select(w, '#plan-cmp-a', 'v2');
  select(w, '#plan-cmp-b', 'v1');
  $(w, '#plan-cmp-done').click();
  assert.equal(w.document.activeElement.id, 'plan-compare', 'Done gives the focus back to Compare');
  $(w, '#plan-compare').click();
  assert.deepEqual([$(w, '#plan-cmp-a').value, $(w, '#plan-cmp-b').value], ['v2', 'v1']);
  assert.ok(calls.length >= 3, 'the focus moved as the modal opened, was drawn again and closed');
  calls.forEach(([id, o]) => assert.equal(o && o.preventScroll, true, `the focus on #${id} left the page where it was`));
});

// Bug it catches: a pin or a box saved on the server's 409 page (the version saved again before the plan list is read
// again), under the old sha256, with the error page's coordinates; and a layer that still opens a composer on it.
test('no pin or box is saved, or placed, on a version the server no longer serves by its sha256', async () => {
  const w = await page();
  w.served.v3 = sha('d');  // v3 saved again; the plan list still names the old sha256
  $(w, '#plan-mock-vp-mobile').click();
  $(w, '#plan-mock-vp-desktop').click();
  await pin(w, 350, 300, 'Make the header shorter');
  await settle();
  assert.deepEqual([pins(w), cards(w)], [[], []], 'no pin kept under the old sha256');
  assert.match($(w, '#plan-pin-composer').textContent, /not saved.*409/, 'the composer says why');
  assert.equal($(w, '#plan-mock-layer').dataset.tool, 'browse', 'the layer takes no more pins');
  assert.ok($(w, '#plan-mock-tool-pin').disabled && $(w, '#plan-mock-tool-box').disabled, 'Pin and Box are off');
  // Bug it catches: the footer still told keyboard users to press Enter to put a pin while the layer ignored Enter.
  assert.doesNotMatch($(w, '.mock-foot').textContent, /Enter to put it there/, 'the footer offers no Enter that does nothing');
  $(w, '#plan-pin-cancel').click();
  key(w, 'Enter', $(w, '#plan-mock-layer'));
  clickAt(w, 350, 300);
  assert.equal($(w, '#plan-pin-composer'), null, 'neither Enter nor a click opens a composer');
});

// Bug it catches: the frame and its check are two requests, so the check could read v3 while the frame got the 409 of
// v3 saved again; Save then read v3 once more, apart from the frame, so v3 restored to its sha256 (`plan artifact`)
// passed both reads and the pin's points of the error page were kept. Save now asks what that frame was served.
test('a pin put on the 409 page is not saved when its version is restored before Save', async () => {
  const w = await page();
  $(w, '#plan-mock-vp-mobile').click();  // a new frame: its check reads v3 now, at the draw
  w.served.v3 = sha('e');  // v3 saved again before the frame's own read
  await settle();
  w.served.v3 = sha('c');  // v3 restored under the same name
  const bad = $(w, '.plan-mockup iframe');
  clickAt(w, 350, 300);
  await settle();
  typeIn(w, '#plan-pin-text', 'Make the header shorter');
  $(w, '#plan-pin-save').click();
  await settle(); await settle();
  assert.deepEqual([pins(w), cards(w)], [[], []], 'no pin kept on the page the frame showed');
  assert.match($(w, '#plan-pin-composer').textContent, /not saved.*the frame was not served v3/, 'the composer says why');
  // A rejected frame used to block every later pin even after the next list read.
  $(w, '#plan-pin-cancel').click();
  // The list read again, as the server's JSON gives it: new records of the same plan.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(JSON.parse(JSON.stringify([PLAN]))) });
  w.clock += 60000;
  next(w, full());
  await settle(); await settle();
  assert.notEqual($(w, '.plan-mockup iframe'), bad, 'a new frame, served v3, in place of the 409 page');
  await pin(w, 350, 300, 'Make the header shorter');
  await settle();
  assert.equal(cards(w).length, 1, 'the pin on the new frame is saved');
});

// Bug it catches: Save asked only what the frame was served, so a pin put on a good frame of v3, with v3 saved again
// while the form was open (before the plan list is read again), was kept on the old text. Save reads v3 again too. And
// the refusal said the pin was put on the page the server gave in place of v3, when it was put on v3 itself.
test('a pin put on a good frame is not saved when its version is replaced while the form is open', async () => {
  const w = await page();
  $(w, '#plan-mock-vp-mobile').click();  // a new frame, served v3 at its sha256
  await settle();
  clickAt(w, 350, 300);
  await settle();
  w.served.v3 = sha('e');  // v3 saved again while the form is open
  typeIn(w, '#plan-pin-text', 'Make the header shorter');
  $(w, '#plan-pin-save').click();
  await settle(); await settle();
  assert.deepEqual([pins(w), cards(w)], [[], []], 'no pin kept on the replaced version');
  const said = $(w, '#plan-pin-composer').textContent;
  assert.match(said, /not saved: v3 was saved again since you put it.*409/, 'the composer says why');
  assert.doesNotMatch(said, /in place of/, 'the pin was put on v3 itself, not on a page in its place');
});

// Bug it catches: a Control diff (and a pin's control) that keeps a version's failed read after the plan list is read
// again with that version restored to its sha256, until the page is loaded again.
test('a version restored to its sha256 is read again once the plan list is read again', async () => {
  const w = await page();
  const ver = $(w, '#plan-mock-ver');
  ver.value = 'v2'; ver.dispatchEvent(new w.Event('change'));
  w.served.v1 = sha('e');  // v1 saved again
  $(w, '#plan-compare').click();
  assert.deepEqual([$(w, '#plan-cmp-a').value, $(w, '#plan-cmp-b').value], ['v1', 'v2']);
  $(w, '#plan-cmp-mode-diff').click();
  await settle(); await settle();
  assert.match($(w, '#plan-compare-modal').textContent, /could not read a version: the server answered 409/);
  $(w, '#plan-cmp-done').click();
  w.served.v1 = sha('a');  // v1 restored from its original file
  // The list read again, as the server's JSON gives it: new records, with v1 at its first sha256.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(JSON.parse(JSON.stringify([PLAN]))) });
  w.clock += 60000;
  next(w, full());
  await settle(); await settle();
  $(w, '#plan-compare').click();
  await settle(); await settle();
  const rows = Array.from(w.document.querySelectorAll('.mock-diff-row'), (r) => r.textContent);
  assert.deepEqual(rows, ['Removedbutton "Cancel"', 'Removeda "Help"', 'Addedbutton "Delete"', 'Addedbutton "Clear filter"'], 'worked out from the restored v1');
});

// Review F3 of issue 3221. Bug it catches: the chat's link to a mockup version changed the version in view but kept
// the edit of a saved pin open, so Save over v2's lab changed the v3 pin. The link closes the composer, as the
// version picker does.
test('the chat\'s Mockup v2 link closes the edit of a v3 pin, which keeps its saved text', async () => {
  const w = await page({ messages: [{ run: 1, role: 'user', text: 'Mock it up.' },
    { run: 1, role: 'assistant', text: 'Here it is.\n\n[mockup v2 saved]', mockup: 'v2' }] });
  assert.equal($(w, '#plan-mock-ver').value, 'v3', 'the lab opens on the newest version');
  await pin(w, 350, 300, 'Make the header shorter');
  $(w, '#plan-pin-edit-pin-1').click();
  typeIn(w, '#plan-pin-text', 'Edited on v3');
  Array.from(w.document.querySelectorAll('#plan-chat-log button')).find((b) => b.textContent === 'Mockup v2').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-mock-ver').value, 'v2');
  assert.equal($(w, '#plan-pin-composer'), null, 'the edit opened on v3 is closed, so it cannot be saved over v2');
  const ver = $(w, '#plan-mock-ver');
  ver.value = 'v3'; ver.dispatchEvent(new w.Event('change'));
  await settle();
  assert.deepEqual(pins(w), ['1']);
  assert.match(cards(w)[0], /Make the header shorter/, 'the v3 pin keeps its saved text');
  assert.doesNotMatch(cards(w)[0], /Edited on v3/);
});

// Issue 3223, review E1 to E6. Bugs it catches: See mockup was off on a plan with a saved mockup while D-02 had
// no pick, so the mockup could not be opened; + More options took the talk's mean (0.50 here) in place of the ledger's runUsd; the rail's head and the stage
// button counted D-01, in revisit, as decided; the category showed its backticks; a rail row had a second mark from the
// CSS ring, or its status beside the label, not at the right edge.
test('Decisions with an open decision: See mockup is live on a saved mockup, the cost is runUsd, a revisit row is not decided', async () => {
  const opts = [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }];
  const plan = { ...PLAN, saved: { ...SAVED, decision: false }, runUsd: 0.08,
    decisions: [{ id: 'D-01', title: 'Store', category: 'Data `store`', options: opts, chosen: 'A' }, { id: 'D-02', title: 'Pager', options: opts }],
    decisionNames: ['d1', 'd2'], decisionShas: [sha('d'), sha('e')],
    round: { round: 1, state: 'done', key: { planRev: 1 }, seats: [], decisionIds: { d1: 'D-01', d2: 'D-02' },
      manifest: [{ artifact: 'decision/d1', sha256: sha('d') }],
      findings: [{ id: 'F1', seat: 1, severity: 'P1', title: 'D-01 keeps no backup', disposition: { state: 'accept' } }] } };
  const w = await page({ messages: [{ run: 1, role: 'assistant', text: 'Two decisions.', usd: 0.5 }] }, plan);
  $(w, '#plan-stage-2').click(); await settle();
  const sec = $(w, '.plan-decisions'), lab = $(w, '#plan-dec-lab'), row = $(w, '#plan-dec-1'), chip = sec.querySelector('.onboard-line .chip');
  assert.deepEqual([lab.disabled, lab.title], [false, ''], 'stage 3 is open on the saved mockup while D-02 has no pick');
  assert.equal($(w, '#plan-more').textContent, 'More options (~$0.08)', 'the ledger\'s mean, not the talk\'s');
  assert.equal(sec.querySelector('.plan-dec-rail strong').textContent, '0 of 2 saved');
  assert.match($(w, '#plan-stage-2').textContent, /Decisions 0\/2/);
  assert.deepEqual([chip.textContent, chip.querySelector('code').textContent], ['Data store', 'store'], 'the chip draws the code span');
  assert.deepEqual([row.firstChild.textContent, row.firstChild.querySelector('code').textContent, row.lastChild.textContent], ['! D-01 · Data store', 'store', 'revisit']);
  // ct-shell.css in a style element: jsdom lays nothing out, but it applies the rules.
  const s = w.document.createElement('style');
  s.textContent = cssAt(1440); w.document.head.append(s);
  try {
    assert.equal(w.getComputedStyle(row).justifyContent, 'space-between', 'the status at the right edge of the row');
    assert.equal(w.getComputedStyle(row.parentElement, '::before').content, 'none', 'no CSS ring beside the row\'s own mark');
  } finally { s.remove(); }
});

// Bug it catches: pins kept in the page's memory alone (a reload lost them), a PUT per change or none, and a change
// made while the PUT before it is in flight never sent.
test('a new pin is PUT once 1 s later, and a pin put while that PUT is in flight is sent after it', async () => {
  const w = await page(), fetch = w.fetch, puts = [];
  w.fetch = (url, opt) => {
    if (!opt || opt.method !== 'PUT') return fetch(url, opt);
    return new Promise((done) => puts.push({ url, body: JSON.parse(opt.body), end: () => done({ ok: true, status: 200, text: () => Promise.resolve('stored') }) }));
  };
  await pin(w, 400, 300, 'Bigger Save'); await settle();
  advance(w, 999); await settle();
  assert.equal(puts.length, 0, 'no PUT before 1 s');
  advance(w, 1); await settle();
  const repo = new URLSearchParams(w.mockAsks[0].split('?')[1]).get('repo');  // the project the lab reads its mockup of
  assert.deepEqual(puts.map((p) => [p.url, p.body.repo, p.body.pins.map((x) => x.note)]), [[`api/plans/${PLAN.id}/pins`, repo, ['Bigger Save']]]);
  await pin(w, 600, 300, 'Smaller Cancel'); await settle();
  advance(w, 1000); await settle();
  assert.equal(puts.length, 1, 'no second PUT while the first is in flight');
  puts[0].end(); await settle(); await settle();
  assert.deepEqual(puts.map((p) => p.body.pins.map((x) => x.note)), [['Bigger Save'], ['Bigger Save', 'Smaller Cancel']], 'the second change is sent once the first PUT ends');
  advance(w, 5000); await settle();
  assert.equal(puts.length, 2, 'one PUT for each change, none more');
});

// Bug it catches: a plan opened in a new page showing none of the pins the host keeps for it.
test('a plan whose list has 2 pins draws 2 pins, and an entry of another shape is not drawn', async () => {
  const one = { id: 'pin-1', num: 1, digest: sha('c'), viewport: 'desktop', theme: 'dark', kind: 'pin', x: 30, y: 40, w: 0, h: 0,
    note: 'Bigger Save', anchor: '', control: '', status: 'open', replies: [] };
  const w = await page(undefined, { ...PLAN, pins: [one, { ...one, id: 'pin-2', num: 2, kind: 'box', w: 20, h: 10, note: 'Move this' }, { id: 'pin-3', num: 3 }] });
  assert.deepEqual(pins(w), ['1', '2']);
  assert.match(cards(w)[1], /Move this/);
});

// Bug it catches: a late poll restores a pin deleted in another tab after Preflight read the newer list.
test('a plan list read that ends after a newer read does not bring back a pin deleted on the host', async () => {
  const one = { id: 'pin-1', num: 1, digest: sha('c'), viewport: 'desktop', theme: 'dark', kind: 'pin', x: 30, y: 40, w: 0, h: 0,
    note: 'Bigger Save', anchor: '', control: '', status: 'open', replies: [] };
  const plan = { ...PLAN, saved: { ...SAVED, review: true }, batch: 'refused', pins: [one] };
  const w = await page(undefined, plan);
  assert.deepEqual(pins(w), ['1']);
  const reply = (got) => ({ ok: true, status: 200, json: () => got });
  let poll = null;
  w.plansReply = () => reply(new Promise((done) => { poll = () => done([{ ...plan }]); }));
  w.clock += 60000;
  next(w, full());
  await settle(); await settle();
  assert.ok(poll, 'the poll reads the plan list, and its answer waits');
  w.plansReply = () => reply(Promise.resolve([{ ...plan, pins: [] }]));  // tab B deleted pin 1
  // Confirm queues behind a poll. Preflight still reads the list immediately.
  $(w, '#plan-stage-5').click();
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  $(w, '#plan-stage-3').click();
  assert.ok($(w, '#plan-mock-layer'));
  assert.deepEqual(pins(w), [], 'Preflight read the list with pin 1 deleted');
  w.plansReply = () => reply(new Promise(() => {}));  // a read after the poll gives nothing: only the poll's answer is drawn
  poll();
  await settle(); await settle();
  assert.deepEqual(pins(w), [], 'the poll began before that read: its list is passed over');
});

// Pin num of the host's list, open, with note; host, the 199 pins both tabs start with (one below the limit of 200).
const at = (num, note) => ({ id: `pin-${num}`, num, digest: sha('c'), viewport: 'desktop', theme: 'dark', kind: 'pin', x: 30, y: 40,
  w: 0, h: 0, note, anchor: '', control: '', status: 'open', replies: [] });
const host = Array.from({ length: 199 }, (_, i) => at(i + 1, `Host ${i + 1}`));

// Review F1 of the third follow-up of #3223. Bug it catches: with a reply open the lab passed over each newer plan list
// and kept Undo, so its Undo button went back past the pin #200 another tab saved, and its PUT put tab A's own pin #200
// in its place on the host.
test('Undo clicked with a reply open keeps the pin another tab saved', async () => {
  const w = await page(undefined, { ...PLAN, pins: host }), fetch = w.fetch, puts = [];
  w.fetch = (url, opt) => {
    if (!opt || opt.method !== 'PUT') return fetch(url, opt);
    puts.push(JSON.parse(opt.body).pins);
    return Promise.resolve({ ok: false, status: 400, text: () => Promise.resolve('over 200 pins') });
  };
  await pin(w, 400, 300, 'Tab A 200'); await pin(w, 600, 300, 'Tab A 201');
  advance(w, 1000); await settle(); await settle();
  assert.deepEqual(puts.map((p) => p.length), [201], 'the host refused tab A\'s 201 pins');
  $(w, '#plan-pin-reply-pin-1').click();                                    // tab A opens a reply
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, pins: host.concat(at(200, 'Tab B 200')) }]) });
  w.clock += 60000;
  next(w, full());                                                          // tab A's poll reads tab B's pin 200
  await settle(); await settle();
  $(w, '#plan-pin-undo').click();
  advance(w, 1000); await settle(); await settle();
  assert.deepEqual(puts.slice(1).filter((p) => !p.some((x) => x.note === 'Tab B 200')), [], 'no PUT after Undo drops tab B\'s pin 200');
  assert.ok(cards(w).some((c) => /Tab B 200/.test(c)), 'tab A shows tab B\'s pin 200');
});

// Bug it catches: each open or save of a pin drew the lab anew, with a new scroll box and frame, so the mockup was
// loaded again and its 640px box went back to the top. A new version or width must still start at the top. The frame
// must not leave the page either, not even for a move with insertBefore: a browser loads such a frame again (jsdom
// loads no frame, so a MutationObserver sees the removal). A failed read must not drop the kept frame either: a Save
// whose read of v3 times out, and the same Save again once it is read, each drew a new frame at the top.
test('a pin\'s open and save keep the mockup box\'s scroll and frame; a new version or width starts at the top', async () => {
  const w = await page(), fetch = w.fetch;
  w.fetch = (url, opt) => (w.down && /^plan\/mockup\?/.test(url) ? Promise.resolve({ ok: false, status: 504, text: () => Promise.resolve('') }) : fetch(url, opt));
  const box = () => $(w, '.plan-mockup .mock-scroll'), frame = () => $(w, '.plan-mockup iframe');
  let was = frame();
  box().scrollTop = 400;
  // The frame and the elements that hold it before an action: none of them may be taken out of the page by it. The
  // records are kept as the observer is called, as a Save's draw after an await hands them to the callback first.
  let recs = [];
  const seen = new w.MutationObserver((r) => { recs.push(...r); });
  seen.observe(w.document, { childList: true, subtree: true });
  let held;
  const arm = () => { seen.takeRecords(); recs = []; held = new Set(); for (let n = was; n; n = n.parentNode) held.add(n); };
  arm();
  const same = (when) => {
    assert.equal(box().scrollTop, 400, `${when}: the box keeps its scroll`);
    assert.equal(frame(), was, `${when}: the frame is the same node, not loaded again`);
    const out = recs.concat(seen.takeRecords()).flatMap((r) => Array.from(r.removedNodes)).filter((n) => held.has(n));
    assert.deepEqual(out.map((n) => n.className), [], `${when}: the frame never left the page`);
    arm();
  };
  clickAt(w, 350, 300);
  assert.ok($(w, '#plan-pin-composer'), 'the click opened a composer');
  same('a new pin opened');
  typeIn(w, '#plan-pin-text', 'Make the footer shorter');
  $(w, '#plan-pin-save').click();
  await settle(); await settle();
  assert.equal(cards(w).length, 1, 'the note is saved');
  same('the note saved');
  $(w, '#plan-mock-layer [data-pin="pin-1"]').click();
  assert.match($(w, '.mock-pin-card.active').textContent, /Make the footer shorter/, 'the pin opened');
  same('the saved pin opened');
  clickAt(w, 350, 400);
  typeIn(w, '#plan-pin-text', 'Make the logo smaller');
  // A retry used to lose the selected control when the first read timed out.
  select(w, '#plan-pin-anchor', 'Save');
  w.down = true;  // Save's own read of v3 times out
  $(w, '#plan-pin-save').click();
  await settle(); await settle();
  assert.match($(w, '#plan-pin-composer').textContent, /could not be read again to check it \(the server answered 504\)/, 'Save timed out');
  same('a Save that timed out');
  w.down = false;
  $(w, '#plan-pin-save').click();
  await settle(); await settle();
  assert.equal(cards(w).length, 2, 'the second note is saved');
  assert.match(cards(w).find((card) => card.includes('Make the logo smaller')), /button "Save"/, 'the retry kept the control');
  same('the Save made again');
  w.down = true;  // the read of v3 for a new frame times out: v3 takes no pin until the plan list is read again
  $(w, '#plan-mock-fit').click(); await settle();
  $(w, '#plan-mock-fit').click(); await settle();
  w.down = false;
  assert.match($(w, '.plan-mockup').textContent, /could not read v3/, 'the read of v3 failed');
  was = frame(); box().scrollTop = 400; arm();
  $(w, '#plan-mock-layer [data-pin="pin-1"]').click();
  same('a saved pin opened after a failed read');
  seen.disconnect();
  const ver = $(w, '#plan-mock-ver');
  ver.value = 'v2'; ver.dispatchEvent(new w.Event('change'));
  assert.match(frame().getAttribute('src'), /&name=v2&/, 'v2 is drawn');
  assert.equal(box().scrollTop, 0, 'a new version starts at the top');
  const v2 = frame();
  box().scrollTop = 400;
  $(w, '#plan-mock-vp-mobile').click();
  assert.notEqual(frame(), v2, 'a new width draws a new frame');
  assert.equal(box().scrollTop, 0, 'a new width starts at the top');
});

// Bug it catches: a plan list read while the frame still loaded asked plan/mockup-seen before the server noted the
// frame (it notes a token once it has written the page), got 404 and drew the frame new, back at the top; and a Save
// whose plan/mockup-seen failed on the network marked a good frame bad, so the next plan list read drew it new. A
// frame the server answers 404 for once it has loaded is still drawn new.
test('a frame still loading at a plan list read, or after a Save that could not ask the server, is kept', async () => {
  const w = await page(), fetch = w.fetch;
  w.fetch = (url, opt) => (w.down && /^plan\/mockup-seen\?/.test(url) ? Promise.reject(new Error('network down')) : fetch(url, opt));
  const frame = () => $(w, '.plan-mockup iframe'), box = () => $(w, '.plan-mockup .mock-scroll');
  const reread = async () => {
    w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(JSON.parse(JSON.stringify([PLAN]))) });
    w.clock += 60000;
    next(w, full());
    await settle(); await settle();
  };
  const was = frame(), token = new URLSearchParams(was.getAttribute('src').split('?')[1]).get('frame'), got = w.frameGot[token];
  box().scrollTop = 400;
  delete w.frameGot[token];  // the server has not yet written the page: plan/mockup-seen answers 404
  await reread();
  w.frameGot[token] = got;  // the page written and its token noted, then the frame loads
  was.dispatchEvent(new w.Event('load'));
  await settle(); await settle();
  assert.equal(frame(), was, 'a plan list read while the frame loads keeps the frame');
  assert.equal(box().scrollTop, 400, 'and its scroll');
  w.down = true;
  await pin(w, 350, 300, 'Make the header shorter');
  await settle();
  assert.match($(w, '#plan-pin-composer').textContent, /not saved: v3 could not be read again to check it \(network down\)/, 'Save cannot ask');
  w.down = false;
  $(w, '#plan-pin-cancel').click();
  await reread();
  assert.equal(frame(), was, 'a Save that could not ask the server keeps the frame at the next plan list read');
  assert.equal(box().scrollTop, 400, 'and its scroll');
  delete w.frameGot[token];  // as a frame that got the 409 page of v3: never noted
  await reread();
  was.dispatchEvent(new w.Event('load'));
  await settle(); await settle();
  assert.notEqual(frame(), was, 'a frame not served v3 once loaded is drawn new');
});

// Bug it catches: Undo clicked while a change still waited for its PUT (the 1 s delay) passed over the newer plan list
// the poll read with tab B's pin #200, as put.waiting held it, and sent the 199 pins from before: pin #200 was erased.
// Review E1: Undo of the last of two changes that waited for one PUT then took tab B's list in place of the pins put
// back, so the earlier change (pin 2 addressed) was lost and never sent.
test('Undo clicked before a change is sent keeps the pin another tab saved in the meantime', async () => {
  const w = await page(undefined, { ...PLAN, pins: host }), fetch = w.fetch, puts = [];
  w.fetch = (url, opt) => {
    if (!opt || opt.method !== 'PUT') return fetch(url, opt);
    puts.push(JSON.parse(opt.body).pins);
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('stored') });
  };
  $(w, '#plan-pin-reply-pin-1').click();                                    // tab A opens a reply
  $(w, '#plan-pin-stat-pin-2').click();                                     // and marks pin 2 addressed: its PUT waits 1 s
  $(w, '#plan-pin-stat-pin-3').click();                                     // then pin 3, in the same wait
  await settle();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, pins: host.concat(at(200, 'Tab B 200')) }]) });
  w.clock += 60000;
  next(w, full());                                                          // tab A's poll reads tab B's pin 200
  await settle(); await settle();
  $(w, '#plan-pin-undo').click();                                           // before the 1 s ends: pin 3 open again
  advance(w, 1000); await settle(); await settle();
  assert.deepEqual(puts.filter((p) => !p.some((x) => x.note === 'Tab B 200')), [], 'no PUT drops tab B\'s pin 200');
  assert.ok(cards(w).some((c) => /Tab B 200/.test(c)), 'tab A shows tab B\'s pin 200');
  const status = (p, num) => p.find((x) => x.num === num).status;
  assert.deepEqual([$(w, '#plan-pin-stat-pin-2').textContent, $(w, '#plan-pin-stat-pin-3').textContent], ['Reopen', 'Mark addressed'],
    'tab A shows pin 2 still addressed and only pin 3 open again');
  assert.deepEqual(puts.map((p) => [p.length, status(p, 2), status(p, 3)]), [[200, 'addressed', 'open']],
    'one PUT keeps tab B\'s pin 200 and pin 2 addressed, with pin 3 open');
});

// Bug it catches: a change made with a reply open was put on the list from before the newer plan record held then,
// and its Undo, clicked within 1 s while that change's PUT waited, PUT those old 199 pins and erased tab B's pin #200.
test('a change made with a reply open keeps the pin another tab saved, and leaves no Undo back past it', async () => {
  const at = (num, note) => ({ id: `pin-${num}`, num, digest: sha('c'), viewport: 'desktop', theme: 'dark', kind: 'pin', x: 30, y: 40,
    w: 0, h: 0, note, anchor: '', control: '', status: 'open', replies: [] });
  const host = Array.from({ length: 199 }, (_, i) => at(i + 1, `Host ${i + 1}`));
  const w = await page(undefined, { ...PLAN, pins: host }), fetch = w.fetch, puts = [];
  w.fetch = (url, opt) => {
    if (!opt || opt.method !== 'PUT') return fetch(url, opt);
    puts.push(JSON.parse(opt.body).pins);
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('') });
  };
  $(w, '#plan-pin-reply-pin-1').click();                                    // tab A opens a reply
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, pins: host.concat(at(200, 'Tab B 200')) }]) });
  w.clock += 60000;
  next(w, full());                                                          // tab A's poll reads tab B's pin 200
  await settle(); await settle();
  $(w, '#plan-pin-stat-pin-2').click();                                     // tab A marks pin 2 addressed
  const undo = $(w, '#plan-pin-undo');
  if (undo) undo.click();                                                   // and clicks Undo within 1 s
  advance(w, 1000); await settle(); await settle();
  assert.equal(puts.length, 1, 'tab A sends one list');
  assert.ok(puts[0].some((x) => x.note === 'Tab B 200'), 'the PUT keeps tab B\'s pin 200');
  assert.equal(undo, null, 'no Undo goes back past tab B\'s pin 200');
  assert.equal(puts[0].find((x) => x.id === 'pin-2').status, 'addressed', 'the PUT keeps tab A\'s change');
});

// Review F1, F2, E1 and E3 of the fifth follow-up. Bug it catches: a poll begun while tab A's first PUT was in flight
// read tab B's pin #200 and tab B's reply to pin 2, both saved after that PUT was stored. Undo, clicked while that PUT
// was still in flight, queued a send; once the PUT's answer came, the lab could not tell the poll from one read
// before the PUT, passed over it, and the queued send PUT the 199 pins from before, which erased pin #200 and the reply.
test('Undo clicked while a PUT is in flight keeps the pin and reply another tab saved meanwhile', async () => {
  const w = await page(undefined, { ...PLAN, pins: host }), fetch = w.fetch, puts = [];
  let answer = null, poll = null;
  const ok = { ok: true, status: 200, text: () => Promise.resolve('') };
  w.fetch = (url, opt) => {
    if (!opt || opt.method !== 'PUT') return fetch(url, opt);
    puts.push(JSON.parse(opt.body).pins);
    return puts.length > 1 ? Promise.resolve(ok) : new Promise((done) => { answer = () => done(ok); });
  };
  $(w, '#plan-pin-stat-pin-2').click();                                     // tab A marks pin 2 addressed
  advance(w, 1000); await settle();                                         // its PUT is sent; the host stores it
  const stored = host.map((p) => (p.num === 2 ? { ...p, status: 'addressed', replies: ['Tab B reply'] } : p)).concat(at(200, 'Tab B 200'));
  const reply = (got) => ({ ok: true, status: 200, json: () => got });
  w.plansReply = () => reply(new Promise((done) => { poll = () => done([{ ...PLAN, pins: stored }]); }));
  w.clock += 60000;
  next(w, full());                                                          // tab A's poll begins: tab B's saves are in
  await settle(); await settle();
  assert.ok(poll, 'the poll reads the plan list, and its answer waits');
  w.plansReply = () => reply(Promise.resolve([{ ...PLAN, pins: stored }]));
  $(w, '#plan-pin-stat-pin-3').click();                                     // pin 3 addressed: its PUT waits
  $(w, '#plan-pin-undo').click();                                           // Undo while the first PUT is in flight
  poll(); await settle(); await settle();                                   // the poll's answer comes
  answer(); await settle(); await settle();                                 // then the first PUT's, before the queued send
  advance(w, 1000); await settle(); await settle(); await settle();
  assert.equal(puts.length, 2, 'tab A sends the first list, then one more');
  assert.ok(puts[1].some((x) => x.note === 'Tab B 200'), 'the PUT after Undo keeps tab B\'s pin 200');
  assert.deepEqual(puts[1].find((x) => x.id === 'pin-2').replies, ['Tab B reply'], 'the PUT keeps tab B\'s reply to pin 2');
  assert.equal(puts[1].find((x) => x.id === 'pin-2').status, 'addressed', 'the PUT keeps pin 2 addressed');
  assert.equal(puts[1].find((x) => x.id === 'pin-3').status, 'open', 'the PUT has pin 3 open again');
  assert.equal(puts[1].length, 200, 'no pin is put twice');
});

// A lab whose first PUT (pin 2 addressed) is in flight when its poll answers with tab B's pin #200 and reply to pin 2,
// both saved after that PUT was stored; act(w) is what tab A does then. The PUT stub refuses a base that is not the
// host's list, as planpinsw() does. Returns the PUTs the host stored and the lab's text once the queued send ends.
async function inFlightPoll(act) {
  const w = await page(undefined, { ...PLAN, pins: host }), fetch = w.fetch, puts = [];
  const stored = host.map((p) => (p.num === 2 ? { ...p, status: 'addressed', replies: ['Tab B reply'] } : p)).concat(at(200, 'Tab B 200'));
  let answer = null, kept = host;
  w.fetch = (url, opt) => {
    if (!opt || opt.method !== 'PUT') return fetch(url, opt);
    const { pins, base } = JSON.parse(opt.body), first = !answer;
    if (!isDeepStrictEqual(base, first ? host : kept)) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('the pins on the host changed') });
    puts.push(pins); kept = pins;
    const ok = { ok: true, status: 200, text: () => Promise.resolve('') };
    if (!first) return Promise.resolve(ok);
    kept = stored;                                                          // tab B saves after the host stores it
    return new Promise((done) => { answer = () => done(ok); });
  };
  $(w, '#plan-pin-stat-pin-2').click();                                     // tab A marks pin 2 addressed
  advance(w, 1000); await settle();                                         // its PUT is sent; its answer waits
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, pins: stored }]) });
  w.clock += 60000;
  await act(w, async () => { next(w, full()); await settle(); await settle(); });  // the poll's answer comes
  answer(); await settle(); await settle();                                 // then the first PUT's, before the queued send
  advance(w, 1000); await settle(); await settle(); await settle();
  return { puts, text: $(w, '.plan-mockup').textContent };
}
const keptBoth = ({ puts, text }, pin3) => {
  assert.doesNotMatch(text, /not kept on the host/, 'the host takes the queued PUT');
  assert.equal(puts.length, 2, 'the host stores the first list, then the queued one');
  assert.ok(puts[1].some((x) => x.note === 'Tab B 200'), 'the queued PUT keeps tab B\'s pin 200');
  assert.deepEqual(puts[1].find((x) => x.id === 'pin-2').replies, ['Tab B reply'], 'and tab B\'s reply to pin 2');
  assert.equal(puts[1].find((x) => x.id === 'pin-3').status, pin3, 'and tab A\'s pin 3 as it left it');
};

// Review F1 of the sixth follow-up. Bug it catches: a change made after the poll answered while the first PUT was in
// flight took the poll's 200 pins as base; the first PUT's answer set the base back to its 199 pins, so the host
// refused the queued PUT and tab A's change was not stored.
test('a change made after a poll that answered while a PUT was in flight is stored', async () => {
  keptBoth(await inFlightPoll(async (w, poll) => { await poll(); $(w, '#plan-pin-stat-pin-3').click(); }), 'addressed');
});

// Review F2 of the sixth follow-up. Bug it catches: Undo clicked after the poll answered while the first PUT was in
// flight took the poll's 200 pins as base; the first PUT's answer set the base back to its 199 pins, so the host
// refused the queued PUT of Undo.
test('Undo clicked after a poll that answered while a PUT was in flight is stored', async () => {
  keptBoth(await inFlightPoll(async (w, poll) => { $(w, '#plan-pin-stat-pin-3').click(); await poll(); $(w, '#plan-pin-undo').click(); }), 'open');
});

// Review E2 of the fifth follow-up. Bug it catches: a PUT that changed no pin made a poll begun while it was in flight
// count as read after it, so a pin #200 that poll read and tab B then deleted was sent back by tab A's next change.
test('a pin another tab deleted after a PUT with no change stays deleted at the next change', async () => {
  const w = await page(undefined, { ...PLAN, pins: host }), fetch = w.fetch, puts = [];
  let answer = null;
  const ok = { ok: true, status: 200, text: () => Promise.resolve('') };
  w.fetch = (url, opt) => {
    if (!opt || opt.method !== 'PUT') return fetch(url, opt);
    puts.push(JSON.parse(opt.body).pins);
    return puts.length > 1 ? Promise.resolve(ok) : new Promise((done) => { answer = () => done(ok); });
  };
  $(w, '#plan-pin-stat-pin-2').click();                                     // tab A marks pin 2 addressed
  $(w, '#plan-pin-undo').click();                                           // and clicks Undo before it is sent
  advance(w, 1000); await settle();                                         // a PUT with no change is in flight
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, pins: host.concat(at(200, 'Tab B 200')) }]) });
  w.clock += 60000;
  next(w, full());                                                          // tab A's poll reads tab B's pin 200
  await settle(); await settle();
  answer(); await settle(); await settle();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, pins: host }]) });  // tab B deletes it
  $(w, '#plan-pin-stat-pin-4').click();                                     // tab A's next change
  advance(w, 1000); await settle(); await settle(); await settle();
  assert.equal(puts.length, 2, 'tab A sends the empty change, then its next one');
  assert.ok(!puts[1].some((x) => x.num === 200), 'the next PUT does not put back pin 200');
  assert.equal(puts[1].find((x) => x.id === 'pin-4').status, 'addressed', 'the next PUT keeps tab A\'s change');
});

test('Delete with a reply open does not blame another tab that added a pin', async () => {
  const pinsA = [at(1, 'Host 1')];
  const w = await page(undefined, { ...PLAN, pins: pinsA });
  $(w, '#plan-pin-reply-pin-1').click();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, pins: pinsA.concat(at(2, 'Tab B')) }]) });
  w.clock += 60000;
  next(w, full());
  await settle(); await settle();
  $(w, '#plan-pin-del-pin-1').click();
  assert.deepEqual(pins(w), ['2']);
  assert.doesNotMatch(w.document.body.textContent, /deleted in another tab/);
});

// Tab A's replies to pin 2 and pin 2 addressed go in one PUT that never reaches the host (a dropped VPN route while
// the browser says it is online). Tab B deletes pin 2, tab A clicks Undo, its poll comes, and tab A saves an edit to
// pin 1: the page then, with w.hostPins() the pins the host holds. session and open: as page()'s.
async function lostPage(replies, session = null, open = []) {
  let list = [at(1, 'Host 1'), at(2, 'Host 2')], first = true;
  const w = await page(undefined, { ...PLAN, pins: list }, session, open), fetch = w.fetch;
  w.fetch = (url, opt) => {
    if (!opt || opt.method !== 'PUT') return fetch(url, opt);
    const b = JSON.parse(opt.body);
    if (first) { first = false; return Promise.reject(new TypeError('Failed to fetch')); }  // never reaches the host
    if (JSON.stringify(b.base) !== JSON.stringify(list)) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('changed') });
    list = b.pins;
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('') });
  };
  replies.forEach((r) => {
    $(w, '#plan-pin-reply-pin-2').click();
    typeIn(w, '#plan-reply-text', r);
    $(w, '#plan-reply-save').click();
  });
  $(w, '#plan-pin-stat-pin-2').click();                                     // one PUT sends all the changes; it is lost
  advance(w, 1000); await settle(); await settle();
  list = [at(1, 'Host 1')];                                                 // tab B deletes pin 2
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, pins: list }]) });
  $(w, '#plan-pin-undo').click();                                           // tab A clicks Undo before its poll
  advance(w, 1000); await settle(); await settle(); await settle();
  w.clock += 60000;
  next(w, full());                                                          // tab A's poll
  await settle(); await settle();
  assert.deepEqual(pins(w), ['1'], 'pin 2 stays deleted');
  $(w, '#plan-pin-edit-pin-1').click();                                     // tab A saves an edit to pin 1
  typeIn(w, '#plan-pin-text', 'Bigger');
  $(w, '#plan-pin-save').click();
  await settle(); await settle();
  assert.match(cards(w)[0], /Bigger/, 'the edit is saved');
  w.hostPins = () => list;
  return w;
}
// The boxes of the texts no Undo kept on page w (.mock-dropped), each as {head, copied: what its Copy buttons copy}.
function droppedOn(w) {
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: (s) => { copied.push(s); return Promise.resolve(); } } });
  return Array.from(w.document.querySelectorAll('.mock-dropped')).map((box) => {
    box.querySelectorAll('.output-copy').forEach((b) => b.click());
    return { head: box.querySelector('p').textContent, copied: copied.splice(0) };
  });
}
const lostReplies = async (replies) => droppedOn(await lostPage(replies));

// Review E1 of the follow-up of a lost PUT. Bug it catches: tab A's reply "On it" and pin 2 addressed went in one PUT
// that never reached the host. Tab B deleted pin 2, tab A clicked Undo, and its poll left the reply only in the
// stage's message, which tab A's next Save of an edit replaced: no copy of "On it" was left in the lab or on the host.
test('a reply a lost PUT held, dropped at Undo, stays on the stage after the next save', async () => {
  const got = await lostReplies(['On it']);
  assert.deepEqual(got.map((d) => d.copied), [['On it']], 'the reply no page saved is still on the stage');
  assert.match(got[0].head, /Pin #2 was deleted in another tab .* its text was:$/);
});

// Reviews E2 and E3 of that follow-up. Bugs it catches: two replies the same lost PUT held showed joined by a space as
// one text (E2), then each quoted with JSON, so a reply typed on two lines showed and copied as `On it\nChecking logs`
// (E3). Each reply now has its own box and Copy, which gives the text exactly as typed.
test('two replies a lost PUT held, dropped at Undo, each copy exactly as typed', async () => {
  const got = await lostReplies(['On it\nChecking logs', 'Will check']);
  assert.deepEqual(got.map((d) => d.copied), [['On it\nChecking logs', 'Will check']]);
  assert.match(got[0].head, /its 2 texts were:$/);
});

// Bug it catches: after that, the idle Board reloaded on a new version (app-feed.js newView), its new lab started with
// an empty list of dropped texts, and the host never had "On it": the reply was gone before the user copied it.
test('a reply a lost PUT held, dropped at Undo, stays on the stage after the Board reloads', async () => {
  const w = await lostPage(['On it']);
  const again = await page(undefined, { ...PLAN, pins: w.hostPins() }, w.sessionStorage);  // the same tab, reloaded
  assert.deepEqual(droppedOn(again).map((d) => d.copied), [['On it']], 'the reply no page saved is still on the stage');
});

// A tab's sessionStorage that refuses a write that puts it over room characters, as a full browser storage does.
function fullSession(room) {
  const items = new Map();
  return {
    getItem: (k) => (items.has(k) ? items.get(k) : null),
    removeItem: (k) => { items.delete(k); },
    setItem: (k, v) => {
      const other = Array.from(items).reduce((n, [x, s]) => n + (x === k ? 0 : s.length), 0);
      if (other + String(v).length > room) throw new Error('QuotaExceededError');
      items.set(k, String(v));
    },
  };
}

// Bugs it catches: a tab whose storage could not hold the dropped reply still reloaded on a new version and lost it;
// the reply that did not fit stayed in each later write, so a Needs you draft typed after it was not stored; and
// Reload never loaded the new version, even after the owner copied the reply.
test('a dropped reply the tab cannot store holds a new version until two Reload clicks, and later drafts still store', async () => {
  const big = 'x'.repeat(1000), session = fullSession(1000);
  const w = await lostPage([big], session, ['needs']);
  assert.match($(w, '.mock-unkept').textContent, /Copy each text now/, 'the stage says the reply was not stored');
  newCopy(w);
  assert.equal(w.navigations, 0, 'a new version does not reload the page away from the reply');
  $(w, '[data-nav="live"]').click();  // to Overview, where Needs you asks
  await settle();
  const answer = $(w, '#panel-needs input[aria-label^="Answer to"]');
  answer.value = 'Ship it';
  answer.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.match(session.getItem('conveyor-board-kept'), /Ship it/, 'a Needs you draft typed after it is stored');
  answer.value = '';
  answer.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#reload').click();
  assert.equal(w.navigations, 0, 'the first Reload click does not load the new version');
  assert.match($(w, '#new-view').textContent, /loses the texts/, 'it says a reload loses the reply');
  $(w, '#reload').click();
  assert.equal(w.navigations, 1, 'the second click loads it');
});

// Bugs it catches: (F1) after "On it" was stored, a second dropped reply too large to store grew the very array the
// tab took as stored, so each later write (a Needs you draft) sent it again and failed; (F2) a Reload click while a
// Needs you answer was typed replaced the warning, but the first warning still counted, so a later click reloaded.
test('a second dropped reply the tab cannot store leaves later drafts stored, and Reload warns again after a busy click', async () => {
  const session = fullSession(1000);
  const w = await lostPage(['On it'], session, ['needs']);
  assert.match(session.getItem('conveyor-board-kept'), /On it/, 'the first dropped reply is stored');
  const fetch = w.fetch;
  w.fetch = (url, opt) => (opt && opt.method === 'PUT' ? Promise.reject(new TypeError('Failed to fetch')) : fetch(url, opt));
  $(w, '#plan-pin-reply-pin-1').click();                                    // a large reply to pin 1, lost the same way
  typeIn(w, '#plan-reply-text', 'x'.repeat(1000));
  $(w, '#plan-reply-save').click();
  $(w, '#plan-pin-stat-pin-1').click();
  advance(w, 1000); await settle(); await settle();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, pins: [] }]) });  // tab B deletes pin 1
  $(w, '#plan-pin-undo').click();
  advance(w, 1000); await settle(); await settle(); await settle();
  w.clock += 60000;
  next(w, full());
  await settle(); await settle();
  assert.match($(w, '.mock-unkept').textContent, /Copy each text now/, 'the stage says the second reply was not stored');
  newCopy(w);
  $(w, '[data-nav="live"]').click();
  await settle();
  $(w, '#reload').click();
  assert.match($(w, '#new-view').textContent, /loses the texts/, 'the first Reload click warns');
  const answer = $(w, '#panel-needs input[aria-label^="Answer to"]'), type = (v) => { answer.value = v; answer.dispatchEvent(new w.Event('input', { bubbles: true })); };
  type('Ship it');
  assert.match(session.getItem('conveyor-board-kept'), /Ship it/, 'F1: the Needs you draft is stored');
  $(w, '#reload').click();
  assert.match($(w, '#new-view').textContent, /loads once you finish/, 'a busy click waits');
  type('');
  $(w, '#reload').click();
  assert.equal(w.navigations, 0, 'F2: the click after the busy one does not reload');
  assert.match($(w, '#new-view').textContent, /loses the texts/, 'F2: it warns again');
  $(w, '#reload').click();
  assert.equal(w.navigations, 1, 'the next click loads it');
});

// Issue 3237 (C10). Bug it catches: a second click on the mockup while a note was typed and not saved put an empty
// composer in its place, and the note was lost with no Undo.
test('a click on the mockup while a note is typed keeps the note and asks for a Save or a Cancel', async () => {
  const w = await page();
  clickAt(w, 350, 300);
  typeIn(w, '#plan-pin-text', 'Make the header shorter');
  clickAt(w, 600, 100);
  assert.equal($(w, '#plan-pin-text').value, 'Make the header shorter');
  assert.match($(w, '#plan-pin-composer').textContent, /New pin at \(25%, 50%\).*Save or cancel this note before you put another/);
});

// Follow-up of 3237 (F3). Bug it catches: Edit on a saved pin put that pin's note in place of a note typed and not
// saved, and a switch to the Box tool dropped the note, each with no Undo.
test('Edit of a saved pin, or the Box tool, while a note is typed keeps the note', async () => {
  const w = await page();
  await pin(w, 350, 300, 'Make the header shorter');
  await settle();
  clickAt(w, 600, 100);
  typeIn(w, '#plan-pin-text', 'Typed, not saved');
  $(w, '#plan-pin-edit-pin-1').click();
  assert.equal($(w, '#plan-pin-text').value, 'Typed, not saved', 'Edit keeps the note typed');
  assert.match($(w, '#plan-pin-composer').textContent, /Save or cancel this note before you put another/);
  $(w, '#plan-mock-tool-box').click();
  assert.equal($(w, '#plan-pin-text') && $(w, '#plan-pin-text').value, 'Typed, not saved', 'the Box tool keeps the note typed');
});

// Issue 3237 (C11). Bug it catches: a box drag released outside the layer kept its start, so a press outside and a
// release on the layer opened a box from that old start.
test('a box drag released outside the layer opens no box at a later release on it', async () => {
  const w = await page();
  $(w, '#plan-mock-tool-box').click();
  const ev = (el, type, x, y) => el.dispatchEvent(new w.MouseEvent(type, { bubbles: true, clientX: x, clientY: y }));
  ev($(w, '#plan-mock-layer'), 'mousedown', 600, 100);
  ev(w.document.body, 'mouseup', 50, 20);
  ev(w.document.body, 'mousedown', 50, 20);
  ev($(w, '#plan-mock-layer'), 'mouseup', 800, 200);
  assert.equal($(w, '#plan-pin-composer'), null, 'no box was opened from the old start');
});

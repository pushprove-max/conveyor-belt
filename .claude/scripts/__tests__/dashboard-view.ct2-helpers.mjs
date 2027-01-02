// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page in jsdom, shared by the dashboard-view.ct2-*.test.mjs files: index.html's body, its scripts
// left out (boot() runs app.js, head.js and the panel files as the page loads them), then the files index.html loads
// after panels/index.js and before boot.js starts the page, in its order: ct-shell-heals.js, ct-shell-figures.js, ct-shell-rules.js, ct-notify-rules.js,
// ct-overlays.js, ct-account.js, ct-top.js, terminal-viewport.js, ct-shell-term.js, ct-push.js, ct-notify.js and ct-shell.js. jsdom here runs no canvas.
import assert from 'node:assert/strict';
import { read, html, boot, mediaMatches, full, panel, TAB, LIST, SAYS, EMPTY, family, clone, deliver, next, pending, refresh, iso, T0 } from './dashboard-view.helpers.mjs';

// The Board's page, index.html, as dashboard-view.helpers.mjs reads it.
export const V2 = html;
export const RULES = read('parts/ct-shell-heals.js') + '\n' + read('parts/ct-shell-figures.js') + '\n' + read('parts/ct-shell-rules.js');
const NOTIFY_RULES = read('parts/ct-notify-rules.js');
const UPDATE_RULES = read('parts/update-rules.js');
const UPDATE_VERSIONS = read('parts/update-versions.js');
const UPDATE_SCOPE = read('parts/update-scope.js');
const UPDATE_MODAL = read('parts/update-modal.js');
const OVERLAYS = read('parts/ct-overlays.js');
const ACT_FEEDBACK_RULES = read('parts/act-feedback-rules.js');
const ACT_FEEDBACK_DOM = read('parts/act-feedback-dom.js');
const ACT_FEEDBACK = read('parts/act-feedback.js');
const VOICE_MIC_RULES = read('parts/voice-mic-rules.js');
const VOICE_MIC = read('parts/voice-mic.js');
const ACCOUNT_VOICE = read('parts/ct-voice.js');
const ACCOUNT_REMOTE = read('parts/ct-account-remote.js');
const ACCOUNT_CONNECTORS = read('parts/ct-connectors.js');
const ACCOUNT = read('parts/ct-account.js');
const TOP = read('parts/ct-top.js');
const TERM_VIEWPORT = read('terminal-viewport.js');
const SHELL_TERM = read('parts/ct-shell-term.js');
const SHELL_UPDATE = read('parts/ct-shell-update.js');
const SHELL_ALERTS = read('parts/ct-shell-alerts.js');
const PUSH = read('parts/ct-push.js');
const NOTIFY = read('parts/ct-notify.js');
const SHELL = read('parts/ct-shell-heals-keys.js') + '\n' + read('parts/ct-shell-drawn.js') + '\n' + read('parts/ct-needs.js') + '\n' + read('parts/ct-shell.js');
// window.CT_SHELL, for the destinations' list, views and palette.
// panels/index.js first, as the page loads it: the Benchmarks views are its list.
export const CT = (() => { const win = {}; new Function('window', read('panels/index.js'))(win); new Function('window', RULES)(win); return win.CT_SHELL; })();
const BODY = /<body>([\s\S]*)<\/body>/.exec(V2)[1].replace(/<script\b[\s\S]*?<\/script>/g, '');
const PAGE = `HTMLCanvasElement.prototype.getContext = () => null;
document.documentElement.className = 'ct'; document.body.innerHTML = ${JSON.stringify(BODY)};
${RULES}
${NOTIFY_RULES}
${UPDATE_RULES}
${UPDATE_VERSIONS}
${UPDATE_SCOPE}
${UPDATE_MODAL}
${OVERLAYS}
${ACT_FEEDBACK_RULES}
${ACT_FEEDBACK_DOM}
${ACT_FEEDBACK}
${VOICE_MIC_RULES}
${VOICE_MIC}
${ACCOUNT_VOICE}
${ACCOUNT_REMOTE}
${ACCOUNT_CONNECTORS}
${ACCOUNT}
${TOP}
${TERM_VIEWPORT}
${SHELL_TERM}
${SHELL_UPDATE}
${SHELL_ALERTS}
${PUSH}
${NOTIFY}
${SHELL}`;
// o: boot()'s options; o.before runs before the page's files, o.extra after them. The document is index.html's.
// Fold tests put the named modules together on a shared view. A lone module never offers a fold.
export function v2(o = {}) {
  const pair = o.pair ? `{
    const pair = ${JSON.stringify(o.pair)};
    for (const [, , ids] of Object.values(CT_SHELL.SUBS).flat()) {
      if (ids?.length === 1 && pair.includes(ids[0])) ids.push(pair.find(id => id !== ids[0]));
    }
  }` : '';
  return boot({ ...o, doc: V2, extra: `${o.before || ''}\n${PAGE}\n${pair}\n${o.extra || ''}` });
}
// The window's size now (jsdom's own innerWidth and innerHeight replaced), and its resize event. A max-width media
// query follows the new width, as in a browser (boot() fixes it at the width the page opened at).
export const resizeTo = (w, width, height) => {
  Object.defineProperty(w, 'innerWidth', { configurable: true, value: width });
  Object.defineProperty(w, 'innerHeight', { configurable: true, value: height });
  w.matchMedia = (q) => ({ matches: mediaMatches(q, width), addEventListener() {} });
  w.dispatchEvent(new w.Event('resize'));
};
// v2's page at the app.js tab with each of its panels opened: a panel that starts collapsed is drawn only when it opens,
// and a panel no view of the address shows is drawn all the same.
export const v2Open = (tab) => v2({ tab, open: LIST.flatMap(family).filter((x) => TAB(x) === tab) });
// v2's page at the System view id that shows the panel of the same id (Health Status: health, Metrics & Projections:
// metrics), with only that panel: every other panel's script is evaluated on each boot, CPU paid for panels the case
// never reads. o: more of boot()'s options.
export const telemetryPage = (id, o = {}) => v2({ list: [id], query: `?tab=overview&view=${id}`, ...o });
// Health Status (panels/health.js): the labels of its failing rows, in order, and the line (dd) of the row labelled label.
export const failingRows = (w) => Array.from(panel(w, 'health').querySelectorAll('[data-key="checks"] > dl.checks > dt'), (dt) => dt.dataset.check);
export const dd = (w, label) => panel(w, 'health').querySelector(`dt[data-check="${label}"]`).nextElementSibling;
// Health Status (panels/health.js) with d's data drawn; o: more of boot()'s options.
export function healthPage(d, o = {}) {
  const w = telemetryPage('health', o);
  deliver(w, d);
  return w;
}
// alive.js read again (the page's 15 s refresh) with the stream heard from at heardAt (null: the heartbeat file has none).
export function aliveBeat(w, heardAt) {
  if (!pending(w, 'alive.js')) refresh(w);
  w.DASH_ALIVE = { at: iso(w.clock), view: 'v1', stream: heardAt === null ? null : { heardAt } };
  pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
}
// v2's page on Queue, at Held & Queued; q: more of the address.
export const queue = (q = '') => v2({ query: `?tab=overview&view=board${q}` });
// The page with its live feed open and data from it, so the feed's mark is Live (with none, it is Polling, which the
// strip says); snap() sends the feed's next snapshot.
export const snap = (w, data) => w.sources[0].emit('snapshot', data);
export function live(o, data) {
  const w = v2({ ...o, feed: true });
  w.sources[0].readyState = 1; w.sources[0].emit('open');
  snap(w, data);
  return w;
}
export const $ = (w, sel) => w.document.querySelector(sel);
export const choose = (w, sel, v) => { const f = $(w, sel); f.value = v; f.dispatchEvent(new w.Event('change', { bubbles: true })); };
// A belt card's every recorded step on v2: its row has no "Show the time of every step", so its Inspect button opens
// its Card Inspector, whose Steps & Timeline tab holds the timeline, open (parts/belt-inspect.js, steps()). Throws when
// the row has no Inspect button or the Inspector draws no timeline, so a check never reads a missing one.
export function inspectSteps(w, row) {
  const b = row.querySelector('[data-act="inspect"]');
  if (!b) throw new Error(`no Inspect button on the row ${row.dataset.key}`);
  b.click();
  const det = $(w, '#card-inspect .insp-body > details.track-detail[open]');
  if (!det) throw new Error(`the Card Inspector of ${row.dataset.key} draws no open timeline`);
  return det;
}
// Machine Pulse (index.html's #pulse-pop) opened as a user opens it, by its pill on the strip when closed; its machine
// head, shown or not. Throws when the popover stays closed, so a check never reads a closed popover.
export function pulse(w) {
  if ($(w, '#pulse-pop').hidden) $(w, '#pill-pulse').click();
  if ($(w, '#pulse-pop').hidden) throw new Error('Machine Pulse does not open on its pill');
  return $(w, '#machine-head');
}
// The machine head in an open Machine Pulse (pulse()). Throws too when the head stays hidden, so a check never reads
// or clicks the Pause, Resume or Undo of a hidden head.
export function pulseHead(w) {
  const h = pulse(w);
  if (h.hidden) throw new Error('the machine head stays hidden in an open Machine Pulse');
  return h;
}
// The drawer in the overlay slot (parts/ct-overlays.js), such as Self-heals' Batch Composer.
export const drawer = (w) => $(w, '#overlay-bg > .sh-drawer');
// The page's core, as app.js hands it to its parts (DASH_APP.core).
export const coreOf = (w) => { let app = null; w.DASH_APP.core((a) => { app = a; return {}; }); return app; };
// An element's text on one line: each run of white space one space, none at either end.
export const flat = (el) => el.textContent.replace(/\s+/g, ' ').trim();
// A key pressed on target (the page's body when none), with Ctrl, Shift or Meta when mods name them.
export const key = (w, k, target = w.document.body, mods = {}) => target.dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true, ...mods }));
// Two projects on the host, so Scope shows and the one-project views steer; widgetshop is paused.
export function two() {
  const d = full();
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  d.panels.machine.data.projects.push(Object.assign({}, d.panels.machine.data.projects[0], { repo: 'widgetshop', state: 'paused', mode: 'pause', used: 0 }));
  return d;
}
// The all-projects daily dollar limit on: the machine part with the limit at $800 and $412.30 spent today by two
// projects, sample with its own limit of $900, widgetshop with none (its rules name no dayusd). state: the machine's;
// sample's own state follows it.
export function dayLimited(state) {
  const d = full(), m = d.panels.machine.data, p = m.projects[0];
  Object.assign(p, { state, todayUsd: 351.8, todayEstimate: 0, rules: { ...p.rules, dayusd: 900 } });
  Object.assign(m, { state, dayUsd: 800, used: 3, todayUsd: 412.3, todayEstimate: 0, repos: ['sample', 'widgetshop'],
    projects: [p, { ...p, repo: 'widgetshop', state: 'running', todayUsd: 60.5, rules: { P0: true } }] });
  return d;
}
// Show (the strip's Scope popover) at repo; '' is All projects.
export const showAt = (w, repo) => { $(w, '#pill-scope').click(); $(w, `#scope-pop [data-act="scope"][data-project="${repo}"]`).click(); };
// The panel id (#panel-<id>), shown as a user shows it: when the view in view hides it, the button of the destination
// that ct-shell-rules.js's landing() sends a jump to it to (asked with the panel's tab and all that tab's panels, from
// the page's core; parts/ct-shell.js leaves Needs you, CT.DOCKED, out of the list, as its jump opens the dock, but
// here Needs you is a panel to find like any other), then that view on the ribbon: the first view of the tab that shows it, or a
// destination with no view (3D View, Self-heals). The loop bar (board-loop) is Live Floor's On the Belt, Push and tests
// (board-push) its Push & Checks, the Board Queue's Held & Queued. Throws when the page has no such panel, no
// destination shows it or the clicks leave it hidden, so a check never reads or clicks a hidden panel. The panel is
// found again after the clicks: a tab that is not in view (Rules) has none of another tab's panels in the page.
export function shown(w, id) {
  const get = () => panel(w, id), off = () => !get() || get().hasAttribute('data-ct-off');
  if (!off()) return get();
  const app = coreOf(w);
  if (!app.modules.has(id)) throw new Error(`the page has no panel ${id}`);
  const tab = app.tabOf(id), land = CT.landing(id, tab, app.idsOf(tab));
  const at = land && [land.dest, ...(land.sub ? [land.sub] : [])];
  if (!at) throw new Error(`no view of v2 shows the panel ${id}`);
  $(w, `#nav-${at[0]}`).click();
  if (at[1]) $(w, `#subribbon [data-sub="${at[1]}"]`).click();
  if (off()) throw new Error(`the view ${at.join('/')} leaves the panel ${id} hidden`);
  return get();
}

// Each panel's four cases on v2's page: data, empty, failed to load, and drawn from its own part alone. Registered by
// two files, the panels in two halves (dashboard-view.ct2-page-panels and dashboard-view.ct2-page-states), so the
// runner runs the halves side by side: one file of 56 cases took about 2 s alone (conveyor/tests/speed/board-view.md).
// Each file names every case on its own line,
// `test('<id>: <case>', () => assert.equal(panelState.<key>('<id>'), '<state>'))`, for .conveyor/test-changed.sh
// counts a file's cases by its `test(` lines (filecases()); ct2-page-panels checks the two files name all four for
// every panel of the list. Each case returns the state the panel is left in (PANEL_DRAWN), which the line asserts, so
// the line says what the case proves and is not hollow. Each panel is read as a user sees it, in its view (shown()).
export const PANEL_STATES = { data: 'with data', empty: 'empty', failed: 'failed to load', own: 'draws from its own part alone' };
export const PANEL_DRAWN = { data: 'ready', empty: 'empty', failed: 'error', own: 'ready' };
// A panel's text, with a long ' · ' line that is drawn as one pill a part (.text-pills, parts/app-parts.js) read as
// its parts joined by ' · ' again, so SAYS names the line and still checks each part, in its order.
const panelText = (el) => {
  const c = el.cloneNode(true);
  for (const box of c.querySelectorAll('.text-pills')) box.textContent = Array.from(box.querySelectorAll('.text-pill'), (p) => p.textContent).join(' · ');
  return c.textContent;
};
// What the panels drawn from one part show, together (a part drawn as more than one panel: SPLIT), each in its view,
// from data; the page of the part's own panel too. v2 opens a panel its view shows (Projects & Foremen: ct-shell.js),
// so shown() draws it with no panel opened first.
function partText(id, data, each) {
  let text = '', own = null;
  for (const t of new Set(family(id).map(TAB))) {
    const w = v2({ tab: t });
    // Health shows the account email only after the Board knows the viewer is an admin.
    if (id === 'health') w.DASH_APP.update.setMe({ user: 'owner', role: 'admin' });
    deliver(w, data);
    for (const x of family(id).filter((y) => TAB(y) === t)) {
      const p = shown(w, x);
      assert.equal(p.dataset.state, 'ready', `${x} is drawn`);
      if (each) each(p);
      text += `${panelText(p)}\n`;
    }
    if (t === TAB(id)) own = w;
  }
  return [text, own];
}
export const panelState = {
  data(id) {
    const [text, own] = partText(id, full(), (p) => assert.equal(p.querySelector('.skeleton'), null, 'the loading skeleton is gone'));
    for (const s of SAYS[id].data) assert.ok(text.includes(s), `${id} shows "${s}": ${text}`);
    const p = shown(own, id);
    assert.equal(own.document.getElementById(`panel-${id}-count`).textContent, SAYS[id].count);
    return p.dataset.state;
  },
  empty(id) {
    const w = v2({ tab: TAB(id) });
    const data = full();
    data.panels[id] = { error: null, data: clone(EMPTY[id]) };
    deliver(w, data);
    const p = shown(w, id);
    // On v2 the belt alone stays drawn (its view tools and stage columns) and shows its empty state inside
    // (panels/belt.js); every other panel enters its empty state.
    if (id !== 'belt') assert.equal(p.dataset.state, 'empty', `${id} enters its empty state`);
    const empty = p.querySelector(id === 'belt' ? '.state-empty:not([hidden])' : '.state-empty');
    assert.ok(empty, `${id} shows its empty state: ${p.dataset.state}`);
    assert.ok(empty.textContent.includes(SAYS[id].empty), p.textContent);
    assert.equal(empty.querySelector('svg').getAttribute('aria-hidden'), 'true', 'the empty state pairs its words with an icon');
    return 'empty';
  },
  failed(id) {
    const w = v2({ tab: TAB(id) });
    const data = full();
    data.panels[id] = { error: 'buildhost did not answer: timed out', data: null };
    deliver(w, data);
    for (const other of LIST) if (other !== id && TAB(other) === TAB(id)) assert.equal(shown(w, other).dataset.state, 'ready', `${other} still shows its own data`);
    let p = shown(w, id);
    assert.equal(p.dataset.state, 'error');
    const text = p.textContent;
    // Issue 415 (UX5): what is not seen and the one thing to try; the build machine's raw reply on tap only.
    // The page names the build machine only when Health says one is set up (#112): with Health's own part failed it
    // does not know, so it names Conveyor.
    const said = id === 'health' ? 'The Board could not get this panel from Conveyor, so it cannot show it. Press Restart the Board\'s feed in this panel. If this continues, the details say what to correct.'
      : 'The Board could not get this panel from the build machine, so it cannot show it. Make sure that the build machine is on. Then press Restart the Board\'s feed in this panel.';
    assert.ok(text.includes(SAYS[id].failed) && text.includes(said), text);
    assert.ok(!text.includes('did not answer'), `the raw reply is not in the text: ${text}`);
    assert.equal(p.querySelector('.state-detail').dataset.tip, 'Details: buildhost did not answer: timed out');
    delete data.panels[id];
    next(w, data);
    p = shown(w, id);
    assert.equal(p.dataset.state, 'error');
    assert.match(p.textContent, new RegExp(`${id === 'health' ? 'Conveyor' : 'The build machine'} sent nothing for this panel, so the Board cannot show it\\. If this continues, press Restart the Board's feed, below\\.`));
    return p.dataset.state;
  },
  own(id) {
    const [text, own] = partText(id, { updatedAt: iso(T0), panels: { [id]: full().panels[id] } });
    for (const s of SAYS[id].data) assert.ok(text.includes(s), `${id} needs no other panel's part to show "${s}"`);
    return shown(own, id).dataset.state;
  },
};

// Stubs GET api/audit-findings?...&status=progress requests and forwards all other fetches; returns a restore function.
export function stubAuditProgress(w, reply) {
  const origFetch = w.fetch;
  w.fetch = (url, opts) => {
    if (String(url).startsWith('api/audit-findings?') && String(url).includes('status=progress')) {
      return reply(url, opts);
    }
    return origFetch(url, opts);
  };
  return () => { w.fetch = origFetch; };
}

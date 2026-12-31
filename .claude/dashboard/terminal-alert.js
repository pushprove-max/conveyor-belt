// SPDX-License-Identifier: Apache-2.0
// The Board's alerts on /terminal (window.DASH_TERM_ALERT). Inside the Board, the Board posts them (parts/ct-notify.js)
// and one line shows them over the status line for 8 seconds, at its size, so nothing is covered and nothing moves.
// On /terminal alone, a badge in the top bar has the Needs you count.
(() => {
  'use strict';

  const SHOW_MS = 8000;
  const NEEDS_MS = 15000;
  const { TONE_ICONS, byProject, projectIn } = window.DASH_SHARED;
  const byId = (id) => document.getElementById(id);
  // What a pane shows below its bars, the one on top first.
  const CONTENT = ['#history-body', '.pane-page-host', '.browser-stage', '.chat-stream-wrap', '.gcanvas', '#term-empty'];
  // What lies in that content and stays clear of the line: Latest, the pill of a selection, and the row at the top of the
  // messages (the start of the session, or older messages with their Try again).
  const KEEP_CLEAR = { '.chat-stream-wrap': '.chat-latest-btn, .chat-page-status', '.gcanvas': '.touch-latest-btn, .touch-sel-pill' };

  function startLine() {
    const shell = byId('term-shell');
    const slot = byId('sbar-slot'), sbar = byId('sbar'), line = byId('sbar-alert');
    const icon = byId('sbar-alert-icon'), text = byId('sbar-alert-text');
    const openBtn = byId('btn-alert-open'), closeBtn = byId('btn-alert-close');
    let alerts = [];      // those the line stands for, the oldest first
    let drawn = false;
    let timer = null;
    let frame = 0;        // the next watch()
    let due = false;      // the 8 seconds ended while the line was held
    let pressed = false, focused = false;  // each holds the line
    let from = null;      // where the keyboard focus came from

    // The status line, and the alert with it, is off the page while a phone's keyboard is open. An alert waits for it.
    // A phone on its side has no status line at all: the line is then over the pane's content (place()), and an
    // alert waits while that content has no room for it.
    const canShow = () => !sbar.hidden && (window.getComputedStyle(sbar).display !== 'none' || place());

    // Says where the line goes, for terminal.css: the highest place in that content that is clear of KEEP_CLEAR. False when
    // the line would reach past the content, over the message box.
    function place() {
      const { el, sel, box } = CONTENT.flatMap((sel) => [...shell.querySelectorAll(sel)].map((el) => ({ el, sel, box: el.getBoundingClientRect() })))
        .find(({ box: r }) => r.width > 0 && r.height > 0) || {};
      if (!box) return false;
      const height = parseFloat(window.getComputedStyle(line).height);
      const keep = KEEP_CLEAR[sel] ? [...(el.closest('.pane') || el).querySelectorAll(KEEP_CLEAR[sel])] : [];
      let top = box.top;
      for (const r of keep.map((k) => k.getBoundingClientRect()).sort((a, b) => a.top - b.top)) {
        if (r.height > 0 && r.top < top + height && r.bottom > top) top = r.bottom;
      }
      if (box.bottom - top < height) return false;
      const at = shell.getBoundingClientRect();
      line.style.setProperty('--alert-top', `${top - at.top}px`);
      line.style.setProperty('--alert-left', `${box.left - at.left}px`);
      line.style.setProperty('--alert-width', `${box.width}px`);
      return true;
    }

    // Each frame while there is an alert: a bar, a panel, a long draft, another tab or a turn of the phone moves the content.
    function watch() {
      if (!alerts.length) return;
      sync();
      frame = window.requestAnimationFrame(watch);
    }

    function draw() {
      const { text: said, tone } = window.CT_NOTIFY_RULES.alertLine(alerts);
      line.dataset.tone = tone;
      icon.firstElementChild.setAttribute('d', TONE_ICONS[tone]);
      text.textContent = said;
      setDrawn(true);
      window.clearTimeout(timer);
      due = false;
      timer = window.setTimeout(() => {
        if (pressed || focused) due = true;
        else close();
      }, SHOW_MS);
    }

    function setDrawn(on) {
      drawn = on;
      slot.classList.toggle('alerting', on);
      for (const el of [icon, openBtn, closeBtn]) el.toggleAttribute('hidden', !on);
    }

    function clear() {
      window.clearTimeout(timer);
      due = pressed = focused = false;
      text.textContent = '';
      setDrawn(false);
    }

    function close() {
      const back = line.contains(document.activeElement) ? from : null;
      alerts = [];
      from = null;
      clear();
      if (back?.isConnected) window.DASH_FOCUS.focusQuiet(back);
    }

    function sync() {
      if (!alerts.length || canShow() === drawn) return;
      if (drawn) clear();
      else draw();
    }

    function left() {
      if (due && !pressed && !focused) close();
    }

    window.addEventListener('message', (ev) => {
      if (ev.origin !== window.location.origin || ev.source !== window.parent) return;
      const data = ev.data;
      if (!data || typeof data !== 'object' || data.type !== 'conveyor-term-alert' || !Array.isArray(data.alerts)
          || !data.alerts.length || !data.alerts.every((a) => typeof a?.key === 'string' && typeof a.line === 'string' && a.tone in TONE_ICONS)) return;
      const keys = new Set(data.alerts.map((a) => a.key));
      alerts = alerts.filter((a) => !keys.has(a.key)).concat(data.alerts);
      if (canShow()) draw();
      window.cancelAnimationFrame(frame);
      frame = window.requestAnimationFrame(watch);
    });
    new window.MutationObserver(sync).observe(sbar, { attributes: true, attributeFilter: ['hidden'] });

    // A click leaves the focus where it is, so the message box keeps it.
    line.addEventListener('mousedown', (ev) => ev.preventDefault());
    line.addEventListener('pointerdown', () => { pressed = true; });
    for (const type of ['pointerleave', 'pointercancel']) line.addEventListener(type, () => { pressed = false; left(); });
    line.addEventListener('focusin', (ev) => {
      if (!line.contains(ev.relatedTarget)) from = ev.relatedTarget;
      focused = true;
    });
    line.addEventListener('focusout', (ev) => {
      if (line.contains(ev.relatedTarget)) return;
      focused = false;
      left();
    });
    closeBtn.addEventListener('click', close);
    openBtn.addEventListener('click', () => {
      const opened = alerts.map(({ target, repo }) => ({ target, repo }));
      close();
      window.parent.postMessage({ type: 'conveyor-term-alert-open', alerts: opened }, window.location.origin);
    });
  }

  // The count the Board's header shows for an address with this ?project= (asked, or null), and why it can miss items
  // ('' when it cannot). With a project the host does not have, or a project list it could not read, it counts every one.
  async function readNeeds(asked) {
    const res = await window.fetch('/part?tab=needs');
    if (!res.ok) throw new Error((await res.text()).trim() || `the Board answered ${res.status}`);
    const { needs: part, machine } = (await res.json())?.panels ?? {};
    if (!part?.data) throw new Error(part?.error || 'the Board sent no Needs you list');
    const { needsTotal, unreadOf } = window.DASH_APP.needActions;
    const project = projectIn(machine?.data, asked);
    const noList = asked && !machine?.data && `the count is for every project: ${machine?.error || 'the Board sent no project list'}`;
    return { count: needsTotal(project ? byProject(part.data, project) : part.data), why: [part.error, noList, ...unreadOf(part.data)].filter(Boolean).join('; ') };
  }

  function startBadge() {
    const badge = byId('needs-badge'), figure = byId('needs-badge-count');
    const notice = byId('needs-notice'), noticeText = byId('needs-notice-text');
    // The project the Board was cut to when it opened this page (Pop out). The badge opens the Board cut to it too.
    const project = new URLSearchParams(window.location.search).get('project');
    let reading = false;
    let dismissed = '';   // the failure whose notice the user closed

    badge.querySelector('path').setAttribute('d', TONE_ICONS.bad);
    if (project) badge.href = `${badge.getAttribute('href')}&project=${encodeURIComponent(project)}`;

    async function read() {
      if (reading || document.hidden) return;
      reading = true;
      let count = null, why;
      try { ({ count, why } = await readNeeds(project)); } catch (err) { why = err.message; }
      reading = false;
      badge.hidden = !count;
      figure.textContent = count ? String(count) : '';
      badge.setAttribute('aria-label', `Needs you: ${count}`);
      badge.title = 'Open Needs you on the Board';
      if (!why) dismissed = '';
      const said = why ? `The Board could not read all of Needs you: ${why}` : '';
      if (noticeText.textContent !== said) noticeText.textContent = said;
      notice.hidden = !why || why === dismissed;
      notice.dataset.why = why;
    }

    byId('btn-needs-notice-dismiss').addEventListener('click', () => {
      dismissed = notice.dataset.why;
      notice.hidden = true;
    });
    read();
    window.setInterval(read, NEEDS_MS);
    document.addEventListener('visibilitychange', read);
  }

  if (window.DASH_TERM_CHROME.isEmbedded()) startLine();
  else startBadge();
  // The Board reads it to know that the frame can show alerts.
  window.DASH_TERM_ALERT = true;
})();

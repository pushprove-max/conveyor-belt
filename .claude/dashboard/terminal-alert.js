// SPDX-License-Identifier: Apache-2.0
// The Board's alerts on /terminal (window.DASH_TERM_ALERT). Inside the Board, the Board posts them (parts/ct-notify.js)
// and one line shows them over the status line for 8 seconds, at its size, so nothing is covered and nothing moves.
// On /terminal alone, a badge in the top bar has the Needs you count.
(() => {
  'use strict';

  const SHOW_MS = 8000;
  const NEEDS_MS = 15000;
  const { TONE_ICONS, byProject } = window.DASH_SHARED;
  const byId = (id) => document.getElementById(id);

  function startLine() {
    const slot = byId('sbar-slot'), sbar = byId('sbar'), line = byId('sbar-alert');
    const icon = byId('sbar-alert-icon'), text = byId('sbar-alert-text');
    const openBtn = byId('btn-alert-open'), closeBtn = byId('btn-alert-close');
    let alerts = [];      // those the line stands for, the oldest first
    let drawn = false;
    let timer = null;
    let due = false;      // the 8 seconds ended while the line was held
    let pressed = false, focused = false;  // each holds the line
    let from = null;      // where the keyboard focus came from

    // The status line, and the alert with it, is off the page while a phone's keyboard is open. An alert waits for it.
    // A phone on its side has no status line at all: the line is then at the top bar (terminal.css).
    const canShow = () => !sbar.hidden;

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

  // The count the Board's header shows for a project (every one with none), and why it can miss items ('' when it cannot).
  async function readNeeds(project) {
    const res = await window.fetch('/part?tab=needs');
    if (!res.ok) throw new Error((await res.text()).trim() || `the Board answered ${res.status}`);
    const part = (await res.json())?.panels?.needs;
    if (!part?.data) throw new Error(part?.error || 'the Board sent no Needs you list');
    const { needsTotal, unreadOf } = window.DASH_APP.needActions;
    return { count: needsTotal(project ? byProject(part.data, project) : part.data), why: [part.error, ...unreadOf(part.data)].filter(Boolean).join('; ') };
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

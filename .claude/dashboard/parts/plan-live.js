// SPDX-License-Identifier: Apache-2.0
// Live run log and saved-talk polling for the Plan page.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which passes its page callbacks when polling runs.
(() => {
  'use strict';
  const LOG_MS = 2000;  // a planner turn's log is read again this often while it has no end
  const { draftOf, readOf } = window.PLAN_STATE;

  function obsolete(p, live) {
    const r = readOf(live.repo);
    return p ? p.run > live.run
      : !draftOf(live.repo).wait && Array.isArray(r.list) && !r.failed;
  }

  function finished(p, live) {
    return obsolete(p, live) || (p?.run === live.run && p.state !== 'running');
  }

  // A POST can identify a new run before the list catches up.
  function followLive(api, repo, posted) {
    const dr = draftOf(repo), p = api.planOf(repo);
    if (api.view()?.repo !== repo || api.missingHost(repo) || !api.watching() || !dr.open || p?.deletedAt)
      return window.PLAN_ACTIONS.dropLive(dr);
    // The list can show failure before the log delivers the same run's end reason.
    if (dr.live && (dr.live.id !== dr.open || obsolete(p, dr.live))) window.PLAN_ACTIONS.dropLive(dr);
    const run = posted?.plan === dr.open ? posted.run : p?.state === 'running' ? p.run : null;
    follow(api, repo, dr, run);
  }

  function follow(api, repo, dr, run) {
    const id = dr.open;
    if (!Number.isInteger(run) || run < 1 || dr.live?.run >= run || dr.ran?.[id] >= run) return;
    window.PLAN_ACTIONS.dropLive(dr);
    dr.cursor ||= {};
    if (dr.liveEvents?.[id]?.run !== run) (dr.liveEvents ||= {})[id] = { run, items: [] };
    dr.live = { repo, id, run, ac: new window.AbortController(), cursor: dr.cursor[id] || 0 };
    readLog(api, repo, dr.live);
  }

  function logPage(dr, live, j) {
    if (!j || !Array.isArray(j.events) || !Number.isInteger(j.cursor) || j.cursor < live.cursor) throw new Error('the server gave no log of the shape the Board reads');
    const mine = j.events.filter((e) => e && typeof e === 'object' && e.run === live.run);
    // The cursor counts even unreadable lines. Let the next run reread a mixed page.
    const newer = j.events.some((e) => e?.run > live.run);
    if (!newer) {
      live.cursor = j.cursor;
      dr.cursor[live.id] = j.cursor;
    }
    const cleared = dr.note?.forLog === live;
    if (cleared) dr.note = null;
    return { mine, newer, cleared };
  }

  function readLog(api, repo, live) {
    const dr = draftOf(repo), missing = () => api.missingHost(repo);
    const clear = () => { if (window.PLAN_ACTIONS.dropLive(dr, live)) api.redraw(repo); };
    const reading = () => dr.live === live && !missing();
    const stop = (text) => {
      window.PLAN_ACTIONS.dropLive(dr, live);
      if (text) api.say(repo, 'error', text, live.id);
      else if (dr.note?.forRun?.id === live.id && dr.note.forRun.run === live.run) dr.note = null;
      api.redraw(repo);
      // The last answer can reach the log before the list shows a new revision.
      if (dr.talk[live.id]) dr.talk[live.id].at = null;
      api.reread(repo);
    };
    if (missing()) return clear();
    if (!reading() || typeof window.fetch !== 'function') return;
    window.fetch(`api/plans/${encodeURIComponent(live.id)}/log?repo=${encodeURIComponent(repo)}&cursor=${live.cursor}`, { signal: live.ac.signal })
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error(`the server answered ${res.status}`))))
      .then((j) => {
        if (missing()) return clear();
        if (!reading()) return;
        const { mine, newer, cleared } = logPage(dr, live, j);
        const was = window.PLAN_ACTIONS.started(dr, live, mine);
        const evChanged = window.PLAN_ACTIONS.keepEvents(dr, live, mine);
        const end = mine.find((e) => e.kind === 'end');
        if (end || newer) {
          (dr.ran = dr.ran || {})[live.id] = live.run;
          if (!end) return stop();
          return stop(end.state === 'done' ? null : `The run ended ${typeof end.state === 'string' ? end.state : 'with no answer'}${typeof end.reason === 'string' && end.reason ? `: ${end.reason}` : ''}.`);
        }
        if (!j.more && !mine.length && finished(api.planOf(repo), live)) return stop();
        live.timer = window.setTimeout(() => readLog(api, repo, live), j.more ? 0 : LOG_MS);
        if (cleared || evChanged || was !== ((dr.shared[live.id] || {}).on === true)) api.redraw(repo);
      })
      .catch((e) => {
        if (missing()) return clear();
        if (!reading()) return;
        const text = `The Board could not read the planner's answer: ${(e && e.message) || e}`;
        if (finished(api.planOf(repo), live)) return stop(text);
        if (!dr.note || dr.note.forLog === live) {
          api.say(repo, 'error', text, live.id);
          if (dr.note && dr.note.text === text) dr.note.forLog = live;
          api.redraw(repo);
        }
        live.timer = window.setTimeout(() => readLog(api, repo, live), LOG_MS);
      });
  }

  // Saved turns supply the estimate for More options on older plans.
  function readTalk(api, repo, plan) {
    const dr = draftOf(repo), at = plan ? `${plan.planRev}|${plan.state}` : '';
    if (!plan || api.missingHost(repo) || (dr.talk[plan.id] && dr.talk[plan.id].at === at) || typeof window.fetch !== 'function') return;
    const { id } = plan, was = dr.talk[id] || { messages: null, failed: false }, token = { at, messages: was.messages, failed: was.failed };
    dr.talk[id] = token;
    window.fetch(`api/plans/${encodeURIComponent(id)}/talk?repo=${encodeURIComponent(repo)}`)
      .then((res) => (res.ok ? res.json() : Promise.reject(new Error(`the server answered ${res.status}`))))
      .then((j) => {
        if (dr.talk[id] !== token) return;
        if (!j || !Array.isArray(j.messages)) throw new Error('the server gave no talk of the shape the Board reads');
        dr.talk[id] = { at, messages: j.messages, failed: false };
        const view = api.view();
        const p = view && view.repo === repo ? api.planOf(repo) : null, more = p && p.id === id ? document.getElementById('plan-more') : null;
        if (more) more.title = window.PLAN_DEC.moreText(view.ctx, j.messages, p, dr.reseat[p.id] || p);
      })
      .catch((e) => {
        if (dr.talk[id] !== token) return;
        dr.talk[id] = { at: null, messages: token.messages, failed: true };
        if (!token.failed) api.say(repo, 'error', `The Board could not read the saved talk of plan ${id}: ${(e && e.message) || e}`, id);
      });
  }

  window.PLAN_LIVE = { followLive, finished, readLog, readTalk };
})();

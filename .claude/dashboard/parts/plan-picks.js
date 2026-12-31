// SPDX-License-Identifier: Apache-2.0
// Decision picking for the Plan page: single-option optimistic picks and sequential bulk pick of recommended options.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_PICKS when picking options.
(() => {
  'use strict';
  // Option o of decision id picked (its card's click, Alt+n or Option X): sent to the engine at once as `plan pick` on
  // the planRev shown (POST api/plans/<id>/pick, PLAN_DEC.pickOf()), then the plan list read again. While the request
  // runs, st.pendingPick highlights the choice optimistically; it clears when the plan list read after it completes,
  // or rolls back immediately with an error line in the bar on a refusal (the host's rev check, a decision with no
  // saved name) or network error. A pick the engine stored marks the review or draft stale, and an action armed on the
  // plan as it was goes. The page stays busy (Send choices off) until a list read started after the pick ends, so a
  // turn never sends the choice from before it; when that read fails, the list may lack the pick and the workspace
  // stays read-only until a read succeeds. When the list shows o chosen already, it is read again first (fresh is then
  // the plan's id): the engine may hold a newer pick, and o is sent to that same plan if it does, never to another
  // plan the read puts in view; a failed read sends nothing.
  function decide(api, id, o, fresh, { repo, ctx }, meta) {
    const { readOf } = window.PLAN_STATE;
    const x = api.decOf(id, fresh, repo);
    if ((!x || !x.d) && fresh) { api.say(repo, 'error', `${id}: Option ${o} was not stored: plan ${fresh} is not in the plan list now.`, fresh); api.redraw(repo); }
    if (!x || !x.d) return;
    const { dr, p, st } = x, got = x.D.pickOf(p, id, o);
    const act = o === 'none' ? 'pick-clear' : 'pick';
    const focus = `plan:${p.id}:pick:${id}:${o}`;
    const btn = meta?.btn || (typeof document !== 'undefined' ? document.getElementById(o === 'none' ? 'plan-clear' : `quick-${o}`) : null);
    let fb = null;
    const fail = (why) => { api.say(repo, 'error', `${id}: Option ${o} was not stored: ${why}`, p.id); fb?.fail({ reason: why }); };
    const pending = !got.none ? { id, option: o } : null;
    const clearPending = () => { if (pending && st.pendingPick === pending) st.pendingPick = null; };
    let outcome = null;
    const done = () => api.reread(repo).then(() => {
      const bad = readOf(repo).failed;
      clearPending();
      dr.busy = false;
      api.redraw(repo);
      if (outcome?.kind === 'ok') fb?.ok({ doneText: outcome.doneText, detail: outcome.detail });
      else if (outcome?.kind === 'fail') fb?.fail({ reason: outcome.reason });
      else if (outcome?.kind === 'lost') fb?.lost({ msg: outcome.msg });
      return bad;
    });
    st.active = id;
    if (api.inFlight(p)) return;
    if (got.cannot) fail(got.cannot);
    else if (dr.busy) fail('the Board is still sending an action: wait for its answer, then pick again.');
    if (got.cannot || dr.busy || (got.none && fresh)) return api.redraw(repo);
    dr.busy = true; dr.note = null;
    fb = window.PLAN_ACTIONS?.startFb?.(repo, p.id, act, btn, {
      key: `plan:${repo}:${p.id}:pick`, focus, keepFocus: true, allowNoBtn: true,
      kind: o === 'none' ? 'button' : 'toggle', onDraw: () => (api.redrawFb || api.redraw)(repo),
    }) || null;
    if (pending) st.pendingPick = pending;
    api.redraw(repo);
    if (got.none) {
      return void done().then((bad) => {
        if (!bad) { fb?.ok({ doneText: o === 'none' ? 'Cleared' : 'Picked' }); return decide(api, id, o, p.id, { repo, ctx }, meta); }
        fail(`the Board could not read the plan list again to check it: ${bad}`);
        api.redraw(repo);
      });
    }
    ctx.post(`api/plans/${encodeURIComponent(p.id)}/pick`, Object.assign({ repo }, got.body))
      .then((res) => res.text().then((t) => {
        if (!res.ok) {
          clearPending();
          const why = String(t || '').trim() || `the server answered ${res.status}`;
          api.say(repo, 'error', `${id}: Option ${o} was not stored: ${why}`, p.id);
          outcome = { kind: 'fail', reason: why };
          return api.redraw(repo);
        }
        if (x.D.staleKind(p)) st.stale = true;
        dr.armed = null;
        outcome = { kind: 'ok', doneText: o === 'none' ? 'Cleared' : 'Picked', detail: `${id}: ${o === 'none' ? 'cleared' : `Option ${o} saved`}.` };
      }), (e) => {
        clearPending();
        const msg = `the Board could not reach the server: ${(e && e.message) || e}`;
        api.say(repo, 'error', `${id}: Option ${o} was not stored: ${msg}`, p.id);
        outcome = { kind: 'lost', msg };
        api.redraw(repo);
      })
      .finally(done);
  }
  // Store one recommended option on plan pid, showing it optimistically in st.pendingPick while POST /pick runs and
  // re-reading the plan list after so the next target uses the updated planRev. Stops the batch on refusal or read failure.
  async function storeRecommendedOne(api, repo, ctx, pid, st, id, option) {
    const D = window.PLAN_DEC, { draftOf, readOf } = window.PLAN_STATE;
    const dr = draftOf(repo), cur = api.plansIn(readOf(repo)).find((x) => x.id === pid);
    const fail = (why) => { api.say(repo, 'error', `${id}: Option ${option} was not stored: ${why}`, pid); return false; };
    if (!cur || api.inFlight(cur)) return fail(`plan ${pid} is not available now.`);
    const got = D.pickOf(cur, id, option);
    if (got.none) return true;
    if (got.cannot) return fail(got.cannot);
    st.pendingPick = { id, option };
    api.redraw(repo);
    const sent = await ctx.post(`api/plans/${encodeURIComponent(pid)}/pick`, Object.assign({ repo }, got.body))
      .then((res) => res.text().then((t) => ({ ok: res.ok, why: String(t || '').trim() || `the server answered ${res.status}` })),
        (e) => ({ ok: false, why: `the Board could not reach the server: ${(e && e.message) || e}` }));
    if (!sent.ok) { st.pendingPick = null; fail(sent.why); api.redraw(repo); await api.reread(repo); return false; }
    if (D.staleKind(cur)) st.stale = true;
    dr.armed = null;
    await api.reread(repo);
    st.pendingPick = null;
    if (readOf(repo).failed) {
      api.say(repo, 'error', `${id}: Option ${option} was stored, but the Board could not read the plan list again: ${readOf(repo).failed}`, pid);
      return false;
    }
    api.redraw(repo);
    return true;
  }
  // Pick the recommended option on every undecided decision of the plan in view, one POST /pick at a time.
  async function pickRecommended(api, { repo, ctx }, meta) {
    const D = window.PLAN_DEC, { draftOf, readOf } = window.PLAN_STATE;
    const dr = draftOf(repo), r = readOf(repo), p = api.planOf(repo);
    if (!p || dr.busy || api.inFlight(p) || r.failed || r.readOnly) return;
    const pid = p.id, st = D.stateOf(dr, pid), targets = D.recommendedPicks(D.decisionsOf(p).list, st);
    if (!targets.length) return;
    const btn = meta?.btn || (typeof document !== 'undefined' ? document.getElementById('plan-pick-recommended') : null);
    const fb = window.PLAN_ACTIONS?.startFb?.(repo, pid, 'pick-recommended', btn, {
      key: `plan:${repo}:${pid}:pick-recommended`, focus: `plan:${pid}:pick-recommended`, keepFocus: true, allowNoBtn: true,
      items: targets.map((t) => t.id), itemNoun: ['decision', 'decisions'], itemWords: ['picked', 'not picked', 'not sent'],
      onDraw: () => (api.redrawFb || api.redraw)(repo),
    }) || null;
    dr.busy = true; dr.note = null;
    let doneCount = 0, failed = false;
    try {
      for (const { id, option } of targets) {
        if (!await storeRecommendedOne(api, repo, ctx, pid, st, id, option)) { failed = true; break; }
        doneCount += 1;
        fb?.progress({ completed: doneCount, refs: { [id]: { ref: option } } });
      }
    } finally {
      st.pendingPick = null;
      dr.busy = false;
      api.redraw(repo);
      if (failed) fb?.fail({ reason: dr.note?.text || 'A pick could not be stored.' });
      else fb?.ok({ count: doneCount, doneText: `Picked ${doneCount}` });
    }
  }
  window.PLAN_PICKS = { decide, pickRecommended };
})();

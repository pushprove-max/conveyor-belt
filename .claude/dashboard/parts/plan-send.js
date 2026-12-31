// SPDX-License-Identifier: Apache-2.0
// Request dispatch and reply handling for Plan actions (start, resume, draft, review, step, stop, file, etc.).
// It loads before plan-page.js (panels/index.js DASH_PARTS), which delegates send() to window.PLAN_SEND.
(() => {
  'use strict';
  const SAID = {
    start: 'Started',
    resume: 'Resumed',
    repair: 'Started repairs for',
    resend: 'Asked for the answer again for',
    step: 'Sent a turn to',
    draft: 'Started the draft of the issues of',
  };
  const WORD = { stop: 'stopped', file: 'filed', step: 'sent', 'update-issue': 'updated' };
  // Whether a makes a plan: a start, or a seed, which saves a plan from a spec with no run. A start with a spec is a seed
  // that the host then runs.
  const makes = (a) => a.act === 'start' || a.act === 'seed';
  const pathOf = (a) => (!makes(a) ? `api/plans/${encodeURIComponent(a.id)}/${a.act}` : a.body.spec ? 'api/plans/seed' : 'api/plans');
  function tagReview(note, a) {
    if (a.act !== 'review') return;
    const started = /^conveyor: plan (\S+): review round ([1-9]\d*) started$/.exec(note.text);
    if (!started || started[1] !== a.id) return;
    const round = Number(started[2]);
    if (Number.isSafeInteger(round)) note.forRound = { id: a.id, round };
  }
  function clearSentCustom(custom, sentCustom) {
    if (!custom || !sentCustom) return;
    for (const [did, val] of Object.entries(sentCustom)) {
      if (Object.hasOwn(custom, did) && custom[did] === val) delete custom[did];
    }
  }
  function clearTakenDraft(dr, a, status) {
    const dec = dr.dec?.[a.id];
    if (a.act === 'review' && dec) dec.stale = false;
    if (status !== 202) return;
    if (a.act === 'draft') {
      if (a.body.message) delete dr.reviseText?.[a.id];  // a seeded plan's first draft has notes and no Revise box yet
      if (dec && !a.hadReview) dec.stale = false;
    } else if (a.act === 'step') {
      if (dec && a.staleKind && a.sentCustom && Object.keys(a.sentCustom).length) dec.stale = true;
      clearSentCustom(dec?.custom, a.sentCustom);
      if (a.reply && dec?.reply === a.body.message) delete dec.reply;
    }
  }
  // The plan the workspace opens after the server took act, from its answer j (null when not JSON).
  function openTaken(dr, a, j, status) {
    clearTakenDraft(dr, a, status);
    const id = j && typeof j.plan === 'string' ? j.plan : null;
    // The workspace goes to the plan the start made, by the id the server returned: the list's newest can be another
    // plan, as two plans started in one second tie on created.
    // Until a list read holds it (dr.wait), the workspace shows a starting state instead of the list's newest, an
    // older plan. The page then opens Decisions.
    if (makes(a) && id) {
      dr.screen = 'work';
      dr.open = id;
      dr.last = id;
      dr.wait = dr.open;
      dr.composing = false;
      dr.waitBrief = typeof a.body?.message === 'string' ? a.body.message : '';
      dr.waitSaved = a.act === 'seed';
      if (a.notes) window.PLAN_SPEC.stateOf(dr, id).steer = a.notes;  // no run read them yet: the plan's next step offers them
      dr.sections[id] = 2;
    } else if (a.act === 'resume' && id) {
      dr.open = id;
    }
  }
  function applyTaken(api, repo, postRepo, dr, a, { j, run, status, t, sent, tell }) {
    const { ctx, draftOf, redraw, followLive } = api;
    const sameRepo = postRepo === repo;
    const targetDr = sameRepo ? dr : draftOf(postRepo);
    if (makes(a) && dr.targetRepo === postRepo) {
      Object.assign(dr, window.CT_SHELL.planStartLeft(dr, sent));
      if (a.body.spec) dr.imported = null;
      dr.shots = [];
      dr.shotError = '';
      // Keep the workspace selection for Back and for notices after Delete.
      if (!sameRepo && !dr.record) dr.startRepo = '';
    }
    openTaken(targetDr, a, j, status);
    if (makes(a)) {
      if (sameRepo) redraw(repo);
      else ctx.steer?.(postRepo);
    }
    if (run) {
      if (a.reseat && targetDr.reseat[a.id] === a.reseat) delete targetDr.reseat[a.id];
      followLive(postRepo, j);
      targetDr.note = {
        word: WORD[a.act] || 'started',
        tone: 'ok',
        text: `${SAID[a.act]} plan ${j.plan}, run ${j.run}.`,
        forRun: { id: j.plan, run: j.run },
      };
    } else if (a.act === 'seed') {
      targetDr.note = { word: 'saved', tone: 'ok', text: `Saved ${a.body.spec.name} as plan ${j.plan}. No run started.` };
    } else if (a.act !== 'choice' && a.act !== 'recover') {
      tell(WORD[a.act] || 'started', 'ok', t || 'Done.');
      tagReview(dr.note, a);
    }
  }
  function send(api, repo, a, sent, fb, btn) {
    const { ctx, draftOf, readOf, plansIn, redraw, redrawFb, reread, tick, currentRepo } = api;
    const dr = draftOf(repo);
    const postRepo = (makes(a) && a.repo) || repo;
    const tell = (word, tone, text) => { dr.note = { word, tone, text }; };
    fb ||= window.PLAN_ACTIONS.startSendFb(
      a,
      postRepo,
      plansIn(readOf(postRepo)).find((x) => x.id === a.id),
      btn,
      () => (redrawFb || redraw)(repo),
    );
    let sendOk = false;
    let sendLost = false;
    Object.assign(dr, { sending: a, armed: null, busy: true, note: null });
    if (a.act === 'file') {
      dr.filingPending = a.id;
      tick();
    }
    redraw(repo);
    ctx.post(pathOf(a),Object.assign({ repo: postRepo }, a.body))
      .then((res) => res.text().then((t) => ({ ok: res.ok, status: res.status, t: String(t || '').trim() })))
      .then(({ ok, status, t }) => {
        if (!ok) {
          if (a.retryRun) (dr.refusedRetry ||= {})[a.id] = a.retryRun;
          const why = t || `The server answered ${status}.`;
          sendLost = (a.act === 'stop' || a.act === 'seed') && window.PLAN_LIST.isLostReply({ status });
          if (sendLost) return tell('unknown', 'bad', `Check ${a.act === 'seed' ? 'Saved plans' : 'the plan'} before you retry. ${why}`);
          return tell('refused', 'bad', why);
        }
        let j;
        try {
          j = JSON.parse(t);
        } catch {
          j = null;
        }
        const run = j && typeof j.plan === 'string' && Number.isInteger(j.run) && SAID[a.act];
        if ((a.act === 'start' || a.act === 'step' || a.act === 'resend' || a.act === 'repair') && (!run || !j.plan || (a.id && j.plan !== a.id))) {
          sendLost = true;
          tell('unknown', 'bad', 'Check Saved plans before you retry. The reply did not identify the run.');
          return;
        }
        if (a.act === 'seed' && !(typeof j?.plan === 'string' && Number.isInteger(j.rev))) {
          sendLost = true;
          tell('unknown', 'bad', 'Check Saved plans before you retry. The reply did not identify the plan.');
          return;
        }
        sendOk = true;
        applyTaken(api, repo, postRepo, dr, a, { j, run, status, t, sent, tell });
      }, (e) => {
        sendLost = true;
        tell('unknown', 'bad', `Check the plan before you retry. The Board lost the reply: ${e.message || e}`);
      })
      .finally(async () => {
        dr.filingPending = null;
        dr.sending = null;
        if (a.act === 'stop') redraw(repo);
        await reread(postRepo);
        dr.busy = false;
        const targetDr = postRepo === repo ? dr : draftOf(postRepo);
        window.PLAN_ACTIONS.finishSendFb(
          fb,
          a,
          postRepo,
          plansIn(readOf(postRepo)).find((x) => x.id === a.id),
          dr,
          targetDr.note || dr.note,
          sendOk,
          sendLost,
          () => (redrawFb || redraw)(postRepo),
        );
        redraw(currentRepo());
      });
  }
  window.PLAN_SEND = { send };
})();

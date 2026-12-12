// SPDX-License-Identifier: Apache-2.0
// Project state shared by New plan, Saved plans and the open sections.
(() => {
  'use strict';
  // repo -> the project's own draft: {sections (last section by plan id), open,
  // wait (the id a start returned, until a list read holds it), source, record, brief, cap (the
  // budget cap typed), planner, judge (the Judge's seat), seats (Review's reviewer rows and Judge switch), armed, note, busy,
  // chat (the chat log, each line with the id of its plan), lines (by plan id, '' with no plan: the chat text typed and
  // not sent), live (the turn whose answer is read now), then (by plan id, {run, a}: the action a sent when that run
  // ends done: send(), readLog()), dec (stage 2's, by plan: parts/plan-decisions.js stateOf), rev
  // (stage 4's, by plan: parts/plan-review.js stateOf)}
  const drafts = new Map();
  const reads = new Map();  // repo -> {list, failed, busy, again, at}: its plan list as last read
  // talk (by plan id, its saved talk as last read: readTalk()) is the draft's too, as are cursor (by plan id, where its
  // log was last read), shared and ran (by plan id, the run last followed: follow()), and the chat's chatOpen, sent
  // and hist (chatEl()).
  const fresh = { source: 'prompt', record: '', brief: '', cap: '5', planner: null };
  const draftOf = (repo) => {
    if (!drafts.has(repo)) drafts.set(repo, { screen: 'list', sections: {}, open: null, wait: null, ...fresh, judge: null, armed: null, note: null, busy: false, chat: [], lines: {}, live: null, dec: {}, talk: {}, reseat: {} });
    return drafts.get(repo);
  };
  const readOf = (repo) => { if (!reads.has(repo)) reads.set(repo, { list: null, failed: null, busy: false, again: false, at: 0 }); return reads.get(repo); };
  window.PLAN_STATE = { draftOf, readOf, fresh };
})();

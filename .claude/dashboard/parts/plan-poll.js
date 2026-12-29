// SPDX-License-Identifier: Apache-2.0
// One timer for the workspace and the saved plans in the brief.
(() => {
  'use strict';
  const { nextPoll, readOf } = window.PLAN_STATE;
  let timer = null;
  function halt() {
    if (timer !== null) window.clearTimeout(timer);
    timer = null;
  }
  // Schedule the first list due. Each read in flight reschedules on completion.
  function tick(currentView, watching, load) {
    halt();
    if (!watching() || currentView().missingHost || typeof window.fetch !== 'function') return;
    const next = nextPoll(currentView());
    if (!next) return;
    timer = window.setTimeout(() => {
      timer = null;
      if (!watching()) return;
      const pending = nextPoll(currentView());
      if (pending && pending.due <= Date.now()) {
        readOf(pending.repo).at = 0;
        load(pending.repo);
      }
      tick(currentView, watching, load);
    }, Math.max(0, next.due - Date.now()));
  }
  window.PLAN_POLL = { tick, halt, active: () => timer !== null };
})();

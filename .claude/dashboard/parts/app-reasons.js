// SPDX-License-Identifier: Apache-2.0
// Held-issue reason helpers shared by the Board (panels/board.js, parts/board-cards.js, parts/board-filters.js,
// parts/board-inspector.js) and All open issues (parts/rules-produce.js): the Board loads this file before the panels
// (app.js, PARTS). Sets DASH_REASONS on the global object, as it uses nothing of the page.
(() => {
  'use strict';
  const UNKNOWN_REASON = 'Held: reason not known';
  const LANDED_OPEN_GROUP = 'Landed, open for unmet items';
  const holdTitles = { parents: 'Parents of parts', new: 'New, not released', you: 'Held by you', changed: 'Held again after an edit', held: 'Held' };
  function holdOrigin(r, manual) {
    if (manual) return 'you';
    if (typeof r?.changed === 'string' && r.changed) return 'changed';
    return r?.new === true || r?.outside === true ? 'new' : 'held';
  }
  // A positive integer count, else null.
  const posInt = (v) => (Number.isInteger(v) && v > 0 ? v : null);
  // How many unmet Done-when items keep a landed issue open (a landed card reason's open, or the snapshot's landedOpen).
  function landedOpenCount(x, r) {
    if (r) return r.kind === 'card' && r.step === 'landed' ? (posInt(r.open) || (x ? posInt(x.landedOpen) : null)) : null;
    return x ? posInt(x.landedOpen) : null;
  }
  const landedOpenText = (n) => `Landed, open for ${n} item(s)`;
  // The name of the rule a rule or standing reason carries, formatted by ruleName when given; '' when none is named.
  function namedRule(r, ruleName) {
    if (!r || typeof r.rule !== 'string' || !r.rule.trim()) return '';
    const name = typeof ruleName === 'function' ? ruleName(r.rule) : r.rule;
    return typeof name === 'string' && name.trim() ? name : '';
  }
  // Whether reason r is a rule or standing skip that names a rule.
  const isNamedRule = (r, ruleName) => Boolean(r && (r.kind === 'rule' || r.kind === 'standing') && namedRule(r, ruleName));
  // Whether reason r is a standing rule skip (no live benefit) that names a rule.
  const isStanding = (r, ruleName) => Boolean(r && r.kind === 'standing' && isNamedRule(r, ruleName));
  globalThis.DASH_REASONS = { UNKNOWN_REASON, LANDED_OPEN_GROUP, holdTitles, holdOrigin, landedOpenCount, landedOpenText, namedRule, isNamedRule, isStanding };
})();

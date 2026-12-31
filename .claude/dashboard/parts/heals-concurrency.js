// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const cfg = {
    key: 'concurrency', prefix: 'concurrency', title: 'Concurrency', name: 'concurrency', subject: 'concurrency finding',
    lede: 'Find torn writes, lost updates, blocking calls inside locks or event loops, stale async writes and missing timeouts.',
    first: 'Scan the full pinned commit so cross-file contenders and outer timeout callers stay visible.',
    judge: 'A read-only model reviews possible concurrency defects and drafts fix cards.',
    finding: 'concurrency finding', left: 'Risky site', right: 'Contender', leftKey: 'site', rightKey: 'contender',
    callouts: true,
    pairId: /^(?:missing-timeout|unsafe-write|blocking-lock|stale-async):[0-9a-f]{16}$/,
    conditions: [
      { label: 'Corrupts state', chip: 'corrupts-state', tone: 'bad', priority: 'P1' },
      { label: 'Hangs forever', chip: 'hangs-forever', tone: 'bad', priority: 'P1' },
      { label: 'Stale response', chip: 'stale-response', tone: 'warn', priority: 'P2' },
      { label: 'Stalls work', chip: 'stalls-work', tone: 'quiet', priority: 'P3' },
    ],
  };

  window.DASH_APP.part('heals-concurrency', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg, deps }));
})();

// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const cfg = {
    key: 'leaks', prefix: 'leak', title: 'Resource Leaks', name: 'resource leak', subject: 'resource leak',
    lede: 'Find undisposed listeners, unreleased handles, unreaped subprocesses, orphaned temp files and unbounded collections.',
    first: 'Scan the full pinned commit so residency and cross-file eviction stay visible. Temp files are checked even in CLI scripts.',
    judge: 'A read-only model reviews possible resource leaks and drafts fix cards.',
    finding: 'resource leak', left: 'Acquire / growth site', right: 'Lifecycle / teardown', leftKey: 'acquire', rightKey: 'lifecycle',
    callouts: true,
    pairId: /^(?:undisposed-listener|unreleased-handle|unreaped-child-temp|unbounded-growth):[0-9a-f]{16}$/,
    conditions: [
      { label: 'Never released', chip: 'never-released', tone: 'bad', priority: 'P1' },
      { label: 'Error path leaks', chip: 'error-path', tone: 'warn', priority: 'P2' },
      { label: 'Grows forever', chip: 'grows-forever', tone: 'warn', priority: 'P2' },
    ],
  };

  window.DASH_APP.part('heals-leaks', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg, deps }));
})();

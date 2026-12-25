// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const cfg = {
    key: 'fallbacks', prefix: 'fallback', title: 'Silent Fallbacks', name: 'fallback', subject: 'silent fallback',
    lede: 'Find code that hides a failure, masks a missing value or silently reduces what a feature does.',
    first: 'Run a bounded scan of tracked files at one commit. Review each verified fallback site and its caller when available.',
    pick: 'Pick a fallback to inspect its trigger and hidden effect and edit the card.',
    judge: 'A read-only model reviews possible fallbacks and drafts cards.',
    finding: 'fallback', left: 'Fallback site', right: 'Caller / impact', leftKey: 'site', rightKey: 'caller',
    callouts: true,
    pairId: /^(?:swallowed-error|default-fallback|error-coerced|silent-degrade):[0-9a-f]{16}$/,
    conditions: [
      { label: 'Hides failure', chip: 'hides', tone: 'bad', priority: 'P1' },
      { label: 'Masks missing', chip: 'masks', tone: 'warn', priority: 'P2' },
      { label: 'Silent degrade', chip: 'degrade', tone: 'quiet', priority: 'P3' },
    ],
  };

  window.DASH_APP.part('heals-fallbacks', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg, deps }));
})();

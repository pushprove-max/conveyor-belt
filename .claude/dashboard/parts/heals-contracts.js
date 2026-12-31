// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const cfg = {
    key: 'contracts', prefix: 'contract', title: 'Contract Drift', name: 'contract drift', subject: 'contract drift',
    lede: 'Find route, JSON payload, CLI flag and environment-name mismatches across boundaries.',
    first: 'Scan the full pinned commit so cross-area producer and consumer pairs stay matched.',
    judge: 'A read-only model reviews possible contract mismatches and drafts cards with cross-boundary tests.',
    finding: 'contract mismatch', left: 'Producer', right: 'Consumer', leftKey: 'producer', rightKey: 'consumer',
    callouts: true,
    pairId: /^(?:route-drift|payload-key-drift|cli-flag-drift|env-name-drift):[0-9a-f]{16}$/,
    conditions: [
      { label: 'Breaks call', chip: 'breaks-call', tone: 'bad', priority: 'P1' },
      { label: 'Missing requirement', chip: 'missing-req', tone: 'bad', priority: 'P1' },
      { label: 'Incompatible response', chip: 'incompat-resp', tone: 'warn', priority: 'P2' },
    ],
  };

  window.DASH_APP.part('heals-contracts', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg, deps }));
})();

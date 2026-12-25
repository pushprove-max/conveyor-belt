// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const cfg = {
    key: 'guards', prefix: 'guard', title: 'Guard Conflicts', name: 'guard', subject: 'guard conflict',
    lede: 'Find guards that block a feature or contradict another guard.',
    first: 'Scan tracked files at one commit and compare each guard with the code it blocks.',
    pick: 'Pick a conflict to review the trigger, compare the code and edit the card.',
    judge: 'A read-only model reviews possible conflicts and drafts cards.',
    finding: 'conflict', left: 'Guard', right: 'Conflicting feature / guard', leftKey: 'guard', rightKey: 'conflict',
    callouts: true,
    pairId: /^(?:guard-blocks-feature|guard-contradiction|guard-false-positive|guard-breaks-recovery):[0-9a-f]{16}$/,
    conditions: [
      { label: 'Breaks feature', chip: 'breaks', tone: 'bad', priority: 'P1' },
      { label: 'Contradicts guard', chip: 'contradicts', tone: 'warn', priority: 'P1' },
      { label: 'False positive', chip: 'false-positive', tone: 'warn', priority: 'P2' },
    ],
  };

  window.DASH_APP.part('heals-guards', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg, deps }));
})();

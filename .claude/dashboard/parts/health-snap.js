// SPDX-License-Identifier: Apache-2.0
// The age past which the Health panel (panels/health.js, which asks for it by name: DASH_APP.use) shows a project's
// kept snapshot as Old, as data: oldMs(every, p95) in ms. every: the record's snapshotEvery, the seconds after
// snapshotAt that the live feed reads it again; p95: its snapshotBuildP95, the p95 of a snapshot build's total seconds on
// that host (times_p95(), conveyor/pylib/snapshot/facts.py; null with fewer than 5 builds). The next read is late after
// every plus two builds and the rest between them, at least 30 s; never under a minute. An every or a p95 that is not a
// number of seconds over 0 counts as none: 0 s (the Board's poll with no live feed gives no every, but the build time
// still counts), or 30 s for the build (#2950: builds of 102 s at the median showed Old on a healthy host while the
// limit counted 30 s for each).
// installedCode(update): the Dashboard code row of a Board the plugin installed, as data ({chip, tone, text}), from
// update.json's install (its version, or "install" when the folder names none); null for any other record, which the
// panel draws as a checkout's. The row has no Next step: no push of the project updates an installed Board (#3227).
(() => {
  'use strict';
  const secs = (x) => typeof x === 'number' && Number.isFinite(x) && x > 0;
  const oldMs = (every, p95) => {
    const builds = secs(p95) ? 2 * p95 + Math.min(300, 3 * p95) : 0;
    return Math.max(60, (secs(every) ? every : 0) + Math.max(30, builds)) * 1000;
  };
  const installedCode = (u) => (u && typeof u === 'object' && typeof u.install === 'string' && u.install
    ? { chip: 'Installed', tone: 'ok', text: u.install === 'install' ? "The Board runs from the plugin's install." : `The Board runs from the plugin's install ${u.install}.` }
    : null);
  const guardRow = (g) => {
    const chip = ({
      'no-subscription': 'No subscription', 'never-read': 'Never read', fresh: 'Fresh',
      'stale-held': 'Held until reset', 'reset-pending': 'Awaiting reading after reset', backoff: 'Waiting after 429',
    })[g?.state];
    if (typeof chip !== 'string') return null;
    return { chip, text: g.fiveHourAvailable ? 'Five-hour usage available' : 'Five-hour usage unavailable' };
  };
  window.DASH_APP.part('health-snap', () => ({ oldMs, installedCode, guardRow }));
})();

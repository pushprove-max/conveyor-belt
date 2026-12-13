// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const rows = (list) => Array.isArray(list) ? list : [];
  const figure = (value, prefix = '') => Number.isFinite(value) ? prefix + value.toFixed(2) : '—';
  function read(panels, project) {
    const primary = panels.board?.data;
    const board = project && project !== primary?.repo ? primary?.others?.[project] : primary;
    if (!board?.repo || (project && board.repo !== project)) return null;
    const here = (item) => item?.repo === board.repo;
    const record = rows(panels.machine?.data?.projects).find(here);
    const rates = rows(panels.metrics?.data?.records).find(here)?.rates?.h24;
    return { repo: board.repo, ...header(panels, rates, board.todayUsd), ...dock(board), ...tabs(board, record) };
  }
  function tabs(board, record) {
    const { queue, waits, landed, unpushed } = board;
    const belt = record?.belt ?? [...rows(board.building).filter((c) => !c.landed), ...rows(board.review)];
    const needs = record?.needs ?? [...rows(board.waiting), ...rows(board.blocked)];
    return {
      counts: [belt.length, queue?.length, waits?.length, needs.length, board.today?.landed ?? landed?.length],
      views: {
        board: [['On the belt', belt], ['Pick order', queue], ['Waiting', waits]],
        actions: [['Held', board.held], ['Waiting for a push', unpushed]],
        belt: [['On the belt', belt]], needs: [['Needs', needs]], landed: [['Landed today', landed]],
      },
    };
  }
  function header(panels, rates, todayUsd) {
    const machine = panels.machine?.data;
    const host = machine?.host ?? panels.health?.data?.host?.name ?? '—';
    return {
      host,
      details: `${host} · ${machine?.state ?? '—'} · ${machine?.used ?? '—'}/${machine?.cap ?? '—'} slots`,
      metric: `${figure(rates?.cardsPerHour)}/h · ${figure(rates?.usdPerHour, '$')}/h`,
      spend: figure(todayUsd, '$'),
    };
  }
  function dock({ control, unpushed, pushing, fullTest }) {
    const mode = control?.mode;
    const pending = unpushed?.length;
    const running = fullTest?.running;
    return {
      mode, pending,
      canPush: !!pending && (!pushing || pushing.stale === true) && !(running && typeof running === 'object'),
      action: mode === 'run' ? 'pause' : ['pause', 'stop'].includes(mode) ? 'resume' : null,
    };
  }
  window.UNITS = { read };
})();

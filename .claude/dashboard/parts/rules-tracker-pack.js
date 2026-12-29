// SPDX-License-Identifier: Apache-2.0
window.DASH_APP.part('rules-tracker-pack', () => {
  'use strict';

  function applyStateMap(t, src, keys) {
    const sm = { ...t.stateMap };
    if (src) keys.forEach((k) => { const v = src[k] && String(src[k]).trim(); if (v) sm[k] = v; else delete sm[k]; });
    if (Object.keys(sm).length) t.stateMap = sm;
    else delete t.stateMap;
  }

  const copyIf = (t, src, keys) => keys.forEach((k) => { if (src[k]) t[k] = src[k]; else delete t[k]; });
  const copyVis = (t, src) => { if (src.visibility === 'public' || src.visibility === 'private') t.visibility = src.visibility; else delete t.visibility; };

  const PACK_BUILDERS = {
    github(t, d) {
      if (d.host && d.host !== 'github.com') t.host = d.host;
      else delete t.host;
      copyIf(t, d, ['repo', 'authRef']); copyVis(t, d);
      if (typeof d.closeOnPush === 'boolean') t.closeOnPush = d.closeOnPush;
      else delete t.closeOnPush;
    },
    gitlab(t, d) {
      if (d.host && d.host !== 'gitlab.com') t.host = d.host;
      else delete t.host;
      copyIf(t, d, ['repo', 'authRef']); copyVis(t, d);
      if (typeof d.useWorkItems === 'boolean') t.useWorkItems = d.useWorkItems;
    },
    'azure-devops'(t, d) {
      copyIf(t, d, ['org', 'project', 'repo', 'workItemType', 'areaPath', 'authRef']);
      if (Array.isArray(d.markdownFields)) t.markdownFields = d.markdownFields.slice();
      applyStateMap(t, d.stateMap, ['open', 'closed', 'notPlanned']);
    },
    linear(t, d) {
      copyIf(t, d, ['team', 'project', 'authRef']);
      if (typeof d.syncPriority === 'boolean') t.syncPriority = d.syncPriority;
      applyStateMap(t, d.stateMap, ['done', 'canceled']);
      t.forge = d.forge || 'auto';
    },
    local(t, d) {
      t.storage = d.storage || 'state';
      if (t.storage === 'repo') { t.path = d.path || '.conveyor/issues'; t.autoCommit = !!d.autoCommit; }
      else {
        delete t.path;
        delete t.autoCommit;
      }
      t.forge = d.forge || 'none';
    },
  };

  // Build schema-valid .conveyor/project.json tracker block (never includes secrets or UI-only keys).
  function toPackTracker(d, saved) {
    const t = saved && saved.type === d.type ? { ...saved } : { type: d.type };
    if (PACK_BUILDERS[d.type]) PACK_BUILDERS[d.type](t, d);
    return t;
  }

  return { toPackTracker };
});

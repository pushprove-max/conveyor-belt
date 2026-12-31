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

  function renderCapabilities(h, st, deps) {
    const { provOf, chip, button, clearArm, redrawTracker } = deps;
    const prov = provOf(st.draft.type);
    const sec = h('section', 'rules-group rules-card tracker-card');
    const head = h('div', 'tracker-card-head');
    const hleft = h('div');
    hleft.append(h('h5', 'rules-group-name', `3. How Conveyor behaves with ${prov.name}`), h('p', 'tracker-desc', 'Conveyor adapts close-on-push, approvals, and sub-issues to this tracker.'));
    head.append(hleft, chip(`Issue format: ${prov.keySample}`, 'info'));
    const grid = h('div', 'tracker-cap-grid');
    prov.caps.forEach(([k, v, tone, note]) => {
      const item = h('div', 'tracker-cap-item');
      item.append(h('div', 'tracker-cap-k', k));
      const val = h('div', 'tracker-cap-v');
      const dot = h('span', `tracker-dot tracker-dot-${tone}`);
      dot.setAttribute('aria-hidden', 'true');
      val.append(dot, v);
      item.append(val, h('div', 'tracker-cap-note', note));
      grid.append(item);
    });
    sec.append(head, grid);
    if (prov.standalone) {
      const fp = h('div', 'tracker-forge-pair');
      const top = h('div', 'tracker-card-head');
      const fl = h('div');
      fl.append(h('strong', null, 'Git Forge pairing'), h('p', 'tracker-desc', 'Choose whether Conveyor also opens Pull Requests on your git remote.'));
      const seg = h('div', 'tracker-seg');
      [['auto', 'Auto from git remote'], ['none', 'Plain Git push only (Main)']].forEach(([v, label]) => {
        const b = button(label, 'btn-quiet tracker-seg-btn', `tracker-forge-${v}`, label, () => { if (!st.isAdmin) return; st.draft.forge = v; clearArm(st); redrawTracker(); });
        b.disabled = !st.isAdmin;
        b.setAttribute('aria-pressed', String((st.draft.forge || (st.draft.type === 'linear' ? 'auto' : 'none')) === v));
        seg.append(b);
      });
      top.append(fl, seg);
      fp.append(top, h('span', 'tracker-hint mono', st.draft.forge === 'none' ? 'Landing pushes commits directly to main. No Pull Requests or forge statuses are created.' : `Uses ${st.remoteUrl || 'origin'} for Pull Requests and repository visibility checks.`));
      sec.append(fp);
    }
    return sec;
  }

  function renderPreview(h, st, deps) {
    const { fillText, button, buildAuthPreview, redrawTracker } = deps;
    const sec = h('section', 'rules-group rules-card tracker-card');
    const head = h('div', 'tracker-card-head');
    const hl = h('div');
    hl.append(h('h5', 'rules-group-name', 'Files written on save'), fillText(h('p', 'tracker-desc'), 'Team-shared coordinates go in `.conveyor/project.json`. Credentials stay local.'));
    const seg = h('div', 'tracker-seg');
    [['pack', '.conveyor/project.json'], ['auth', '~/.config/conveyor/tracker-auth.json (0600)']].forEach(([v, label]) => {
      const b = button(label, 'btn-quiet tracker-seg-btn', `tracker-code-${v}`, `Preview ${label}`, () => { st.codeTab = v; redrawTracker(); });
      b.setAttribute('aria-pressed', String(st.codeTab === v));
      seg.append(b);
    });
    head.append(hl, seg);
    const pre = h('pre', 'tracker-code-block');
    pre.textContent = st.codeTab === 'pack' ? JSON.stringify({ tracker: toPackTracker(st.draft, st.saved) }, null, 2) : buildAuthPreview(st);
    sec.append(head, pre);
    return sec;
  }

  return { toPackTracker, renderCapabilities, renderPreview };
});

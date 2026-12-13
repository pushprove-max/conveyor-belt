// SPDX-License-Identifier: Apache-2.0
// The disposable frames of a running mockup. The lab keeps their scroll box in place on redraw.
(() => {
  'use strict';
  async function load(p) {
    p.busy = true;
    const seq = p.latest;
    try {
      // Navigate under the mockup's policy. srcdoc inherits the Board's ban on inline styles and data images.
      const token = p.frameToken();
      const loaded = new Promise((resolve) => p.back.addEventListener('load', resolve, { once: true }));
      p.back.src = `${p.url}&seq=${seq}&frame=${token}`;
      await loaded;
      if (p.cancelled) return;
      const res = await window.fetch(`plan/mockup-seen?frame=${token}&preview=1`);
      if (p.cancelled || res.status !== 200 || res.headers.get('X-Preview-Seq') !== String(seq)) return;
      p.back.style.display = '';
      p.front.style.display = 'none';
      [p.front, p.back] = [p.back, p.front];
      p.shown = seq;
      p.activity?.remove();
    } catch {
      // Keep the last page. The next list read can try again.
    } finally {
      p.busy = false;
      if (!p.cancelled && p.latest > seq) load(p);
    }
  }

  window.PLAN_PREVIEW = (h, api, st, frame, frameToken) => {
    const { plan, repo } = api, live = plan.live;
    const preview = live?.kind === 'mockup' && live.alive && live.streams !== false && live.preview;
    // The host removes the descriptor before it finishes saving the version.
    if (st.previewRun && !api.creating) {
      if (plan.run === st.previewRun && plan.state === 'done') st.version = '';
      st.previewRun = null;
    }
    let p = st.preview;
    if (p && (!preview || !preview.bytes || live.run !== p.run)) {
      p.cancelled = true;
      st.preview = p = null;
    }
    if (!preview?.bytes) return null;
    let box;
    if (!p) {
      box = h('div', 'mock-scroll');
      const stage = h('div', 'mock-stage'), make = () => frame(h, 'about:blank', 'Live preview', st.theme);
      const url = `plan/mockup-live?repo=${encodeURIComponent(repo)}&id=${plan.id}&run=${live.run}`;
      p = { run: live.run, url, box, frameToken, front: make(), back: make(), latest: 0 };
      st.preview = p;
      st.previewRun = live.run;
      p.back.style.display = 'none';
      stage.append(p.front, p.back);
      box.append(stage);
    } else {
      box = h('div', 'mock-scroll-hold');
      box.keep = p.box;
    }
    p.latest = Math.max(p.latest, preview.seq);
    if (!p.busy && p.latest !== p.shown) load(p);
    return box;
  };

  window.PLAN_PREVIEW.lines = ({ cli, live }, shown) => {
    if (live?.kind !== 'mockup' || !live.alive || shown) return [];
    const lines = [], { reads, files } = live.activity || {};
    if (reads) {
      const last = files.length ? ` Last: ${files.join(', ')}` : '';
      lines.push(`The planner has read ${reads} file${reads === 1 ? '' : 's'}.${last}`);
    }
    if (live.streams === false) {
      const name = cli === 'opencode' ? 'OpenCode' : 'Codex';
      lines.push(`${name} gives its page when it is complete. No live preview.`);
    }
    return lines;
  };
})();

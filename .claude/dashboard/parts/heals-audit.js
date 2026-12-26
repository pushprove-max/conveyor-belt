// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Audit self-heal patterns, in the Checks & Auto-Fix pane (parts/heals-page.js asks for it by
// name, DASH_APP.use, with what it shares). On a second click (twice(), app.js: a scan costs a model's time) it starts
// a pattern scan of the self-heals list alone of the one project the page shows: POST control {action: pattern-scan,
// args: [--source, selfheals]} (`conveyor.sh testaction pattern-scan --source selfheals`), then opens the Tests tab at
// that project (on index.html at its Commit Patterns view), whose Commit patterns box (parts/tests-patterns.js) shows the scan as it runs and its triage once done.
// With more than one project shown it is disabled and says to show one; a refusal shows in the page's note.
(() => {
  // The most entry ids one heals harm (a card each: HEALS_HARM_MAX, dashboard_server_base.py) or heals drop or heals
  // fixed request takes (the control's 400), read by both senders: the Self-heals page's (parts/heals-page.js send) and the Tests
  // tab's self-heal triage (parts/tests-patterns.js healsSend); batch: the most a heals batch or docs filing, or a heals
  // batch --count, of the batch sheet takes (the control's 400 too), read by parts/heals-cards.js.
  window.DASH_APP.healsMax = { harm: 10, drop: 400, fixed: 400, batch: 400 };
  let S, h;
  // The project the page shows, or null with none or more than one.
  const repoOf = () => { const rs = S.m ? Array.from(new Set(S.m.lists.map((x) => x.repo))) : []; return rs.length === 1 ? rs[0] : null; };
  const ONE = 'Show one project (Show, above the tabs) to audit its self-heals.';
  function button() {
    const b = S.ctx.text.fill(h('button', 'btn btn-quiet sh-audit'), 'Audit self-heal patterns', null, new Set(), 'notes');
    b.type = 'button'; b.dataset.act = 'heals-audit'; b.dataset.focus = 'heals-audit';
    const ask = S.ctx.text.fill(document.createDocumentFragment(), 'Click again to start a scan of the self-heals', null, new Set(), 'notes');
    return S.ctx.twice(b, 'spend', ask, () => {
      const ctx = S.ctx, repo = repoOf();
      if (!repo) return;
      ctx.post('control', { action: 'pattern-scan', args: ['--source', 'selfheals'], repo })
        .then((res) => window.DASH_APP.textOrStatus(res).then((t) => ({ ok: res.ok, said: String(t).trim() || `the build machine answered ${res.status}` })),
          (e) => ({ ok: false, localError: e?.localError, said: window.DASH_APP.NO_ANSWER }))
        .then((a) => {
          if (!a.ok) { S.note = a.localError || `Not started: ${ctx.refusal(a.said)}`; ctx.redraw(); return; }
          ctx.params({ repo });
          ctx.goTo('tests');
          // On index.html the jump lands on the Tests tab's first view (File Explorer): the scan shows in Commit Patterns.
          ctx.params({ view: 'patterns' });
        });
    });
  }
  // At each draw: disabled, with why, unless the page shows one project.
  function draw(b) {
    const one = repoOf() !== null;
    b.disabled = !one;
    S.ctx.setAttr(b, 'title', one ? 'Starts a pattern scan of the self-heals list on the Tests tab' : ONE);
  }
  // repoOf and ONE are also Check which are fixed's (parts/heals-check.js): it acts on the same one project.
  window.DASH_APP.part('heals-audit', (shared) => { ({ S, h } = shared); return { button, draw, repoOf, ONE }; });
})();

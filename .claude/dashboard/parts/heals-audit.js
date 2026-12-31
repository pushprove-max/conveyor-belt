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
  const projects = () => Array.from(new Set(S.m?.lists.map((x) => x.repo)));
  const repoOf = () => { const rs = projects(); return rs.length === 1 ? rs[0] : null; };
  function choose(b) {
    const names = new Intl.ListFormat('en', { type: 'disjunction' }).format(projects());
    const label = `Choose ${names || 'a project'} first`;
    if (b.textContent !== label) {
      b.replaceChildren();
      S.ctx.text.fill(b, label, null, new Set(), 'notes');
    }
    S.ctx.setAttr(b, 'title', label);
  }
  const ONE = 'Show one project (Show, above the tabs) to audit its self-heals.';
  function startAudit(btn) {
    const ctx = S.ctx, repo = repoOf(), af = window.ACT_FEEDBACK;
    if (!repo) return;
    const fbKey = `heals-audit:${repo}`;
    const ctrl = af ? af.start({
      key: fbKey, focus: 'heals-audit', btn, repo, multiRepo: true, page: 'Self-heals', dest: 'selfheals', sub: 'tools',
      running: 'Starting', done: 'Scan started',
      onDraw: () => ctx.redraw(),
      onRetry: () => startAudit(null),
    }) : null;
    if (af && !ctrl) return;
    S.note = '';
    ctx.post('control', { action: 'pattern-scan', args: ['--source', 'selfheals'], repo })
      .then((res) => window.DASH_APP.textOrStatus(res).then((t) => ({ ok: res.ok, said: String(t).trim() || `the build machine answered ${res.status}` })),
        (e) => ({ ok: false, localError: e?.localError, said: window.DASH_APP.NO_ANSWER }))
      .then((a) => {
        if (!a.ok) {
          const reason = a.localError || `Not started: ${ctx.refusal(a.said)}`;
          if (ctrl) ctrl.fail({ reason });
          else { S.note = reason; ctx.redraw(); }
          return;
        }
        ctx.params({ repo });
        ctx.goTo('tests');
        // On index.html the jump lands on the Tests tab's first view (File Explorer): the scan shows in Commit Patterns.
        ctx.params({ view: 'patterns' });
        ctrl?.ok({ note: a.said });
      });
  }
  function button() {
    const b = S.ctx.text.fill(h('button', 'btn btn-primary sh-audit'), 'Audit patterns', null, new Set(), 'notes');
    b.type = 'button'; b.dataset.act = 'heals-audit'; b.dataset.focus = 'heals-audit';
    const ask = S.ctx.text.fill(document.createDocumentFragment(), 'Click again to start a scan of the self-heals', null, new Set(), 'notes');
    return S.ctx.twice(b, 'spend', ask, () => startAudit(b));
  }
  // At each draw: disabled, with why, unless the page shows one project.
  function draw(b) {
    const repo = repoOf();
    if (b.dataset.repo !== (repo || '')) {
      const next = button();
      next.dataset.repo = repo || '';
      b.replaceWith(next);
      b = next;
    }
    b.disabled = !repo;
    if (repo) { b.dataset.focus = 'heals-audit'; S.ctx.setAttr(b, 'title', 'Starts a pattern scan of the self-heals list on the Tests tab'); }
    else { delete b.dataset.focus; choose(b); }
    if (repo) window.ACT_FEEDBACK?.apply?.(b, `heals-audit:${repo}`);
  }
  // The other tools also act on the one project shown.
  window.DASH_APP.part('heals-audit', (shared) => { ({ S, h } = shared); return { button, draw, repoOf, choose, ONE }; });
})();

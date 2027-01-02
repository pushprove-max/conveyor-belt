// SPDX-License-Identifier: Apache-2.0
// The one list of panels, in their default order. Adding a panel is one file here, panels/<id>.js, and one entry.
window.DASH_PANELS = ['machine', 'board','rules', 'needs', 'belt', 'belt3d', 'tests', 'bench', 'landed', 'release', 'declined', 'health', 'lanes', 'cost', 'metrics'];
// The one list of the Benchmarks tab's pages ([key, label], its ?view=), in their order: panels/bench.js's own row of
// pages and, on index.html, the Benchmarks views of the view ribbon (parts/ct-shell-rules.js).
window.DASH_BENCH_PAGES = [['score', 'Scoreboard'], ['versions', 'Versions & Drift'], ['compare', 'Compare'], ['run', 'Live Run'], ['task', 'Task'], ['map', 'Task Map'], ['plan', 'Plan a Run']];
// The one ordered list of Self-heals code audit scanners ({key, label, part}). Adding a scanner is one config part
// (parts/heals-<key>.js), one entry in DASH_PARTS, and one entry here; DASH_APP.codeAudits aliases this list.
window.DASH_CODE_AUDITS = [
  { key: 'security', label: 'Security', part: 'heals-security', openTone: 'bad' },
  { key: 'deadcode', label: 'Dead Code', part: 'heals-deadcode' },
  { key: 'ssot', label: 'SSOT Drift', part: 'heals-ssot' },
  { key: 'contracts', label: 'Contract Drift', part: 'heals-contracts' },
  { key: 'concurrency', label: 'Concurrency', part: 'heals-concurrency' },
  { key: 'fallbacks', label: 'Silent Fallbacks', part: 'heals-fallbacks' },
  { key: 'leaks', label: 'Resource Leaks', part: 'heals-leaks' },
  { key: 'guards', label: 'Guard Conflicts', part: 'heals-guards' },
  { key: 'perf', label: 'Performance', part: 'heals-perf' },
  { key: 'patterns', label: 'Commit Patterns', part: 'heals-patterns' },
];
if (window.DASH_APP) window.DASH_APP.codeAudits = window.DASH_CODE_AUDITS;
// The files split from the panel files (parts/), loaded after app.js's own parts (app.js, DASH_APP.parts) and before
// the panels: each panel file's, in the order that file asks for them; and parts/plan-page.js, the Plan tab's page,
// which registers its panel itself, after its parts plan-state.js, plan-poll.js, plan-md.js, plan-decisions.js, plan-review.js, plan-start.js, plan-file-edit.js, plan-file.js, plan-actions.js, plan-list.js, plan-patch.js, plan-picks.js, plan-live.js, plan-send.js and plan-spec.js.
window.DASH_PARTS = ['parts/units-data.js', 'parts/local-issues.js', 'parts/belt-rules.js', 'parts/board-replies.js', 'parts/board-rows.js', 'parts/board-select.js', 'parts/board-filters.js', 'parts/board-drawers.js', 'parts/board-runs.js', 'parts/remote-ci.js', 'parts/github-runs.js', 'parts/push-anyway.js', 'parts/board-push-view.js','parts/board-umbrellas.js', 'parts/board-push.js', 'parts/board-seats.js', 'parts/board-cards.js', 'parts/board-inspector.js', 'parts/board-followups.js', 'parts/belt-reviews.js', 'parts/diff-notes.js', 'parts/belt-inspect.js',
  'parts/rules-prices.js', 'parts/rules-moves.js', 'parts/rules-suite.js', 'parts/rules-reviews.js', 'parts/rules-spine.js', 'parts/rules-lanes.js', 'parts/rules-modelfind.js', 'parts/rules-presets.js', 'parts/rules-tracker-pack.js', 'parts/rules-tracker.js', 'parts/rules-landing.js', 'parts/rules-github-rules.js', 'parts/rules-github.js', 'parts/rules-accounts-rules.js', 'parts/rules-accounts.js', 'parts/rules-rows.js', 'parts/rules-produce.js', 'parts/rules-setup.js', 'parts/rules-place.js', 'parts/rules-studio.js', 'parts/rules-automations.js', 'parts/project-wizard-state.js', 'parts/project-wizard-login.js', 'parts/project-wizard-create.js', 'parts/project-wizard-finish.js', 'parts/project-wizard-review.js', 'parts/project-wizard-folders.js', 'parts/project-wizard-project.js', 'parts/project-wizard.js', 'parts/plan-state.js', 'parts/plan-poll.js', 'parts/plan-md.js', 'parts/plan-decisions.js', 'parts/plan-review.js', 'parts/plan-start.js', 'parts/plan-file-edit.js', 'parts/plan-picker.js', 'parts/plan-file-receipt.js', 'parts/plan-file.js', 'parts/plan-actions.js', 'parts/plan-list.js', 'parts/plan-patch.js', 'parts/plan-picks.js', 'parts/plan-live.js', 'parts/plan-send.js', 'parts/plan-spec.js', 'parts/plan-page.js',
  'parts/belt3d-actions.js',
  'parts/verify-ui.js', 'parts/failed-tests.js',
  'parts/tests-runs.js', 'parts/tests-mutation.js', 'parts/tests-actions.js', 'parts/model-picker.js', 'parts/tests-debug.js', 'parts/tests-suite.js', 'parts/tests-patterns-radar.js', 'parts/tests-patterns-form.js', 'parts/tests-patterns.js', 'parts/tests-reset.js', 'parts/tests-trim.js', 'parts/tests-sort.js', 'parts/tests-rows.js',
  'parts/bench-score.js', 'parts/bench-versions.js', 'parts/bench-run.js', 'parts/bench-plan.js',
  'parts/heals-cards.js', 'parts/heals-sheet.js', 'parts/heals-audit.js', 'parts/heals-check.js', 'parts/heals-fix.js', 'parts/heals-help.js', 'parts/heals-head.js', 'parts/heals-docs.js', 'parts/heals-quotes.js', 'parts/heals-audit-tabs.js', 'parts/heals-audit-preview.js', 'parts/heals-audit-watch.js', 'parts/heals-audit-batch.js', 'parts/heals-audit-actions.js', 'parts/heals-audit-models.js', 'parts/heals-audit-rows.js', 'parts/heals-audit-editor.js', 'parts/heals-audit-card.js', 'parts/heals-unjudged.js', 'parts/heals-coverage.js', 'parts/heals-codeaudit.js', 'parts/heals-patterns.js', 'parts/heals-ssot.js', 'parts/heals-fallbacks.js', 'parts/heals-guards.js', 'parts/heals-deadcode.js', 'parts/heals-contracts.js', 'parts/heals-security.js', 'parts/heals-leaks.js', 'parts/heals-concurrency.js', 'parts/heals-perf.js','parts/heals-audits-hub.js', 'parts/heals-dropped.js', 'parts/heals-detail.js', 'parts/heals-page.js', 'parts/metrics-read.js', 'parts/metrics-spark.js', 'parts/metrics-rates.js', 'parts/needs-actions.js', 'parts/needs-amend.js', 'parts/needs-ask.js', 'parts/needs-autopilot.js', 'parts/needs-decisions.js', 'parts/needs-foreman.js', 'parts/needs-shots.js','parts/health-work.js', 'parts/health-steps.js', 'parts/health-snap.js','parts/health-clis-rules.js', 'parts/health-clis.js', 'parts/health-perf.js', 'parts/health-tuning.js', 'parts/health-plugin.js', 'parts/health-stream.js','parts/release-actions.js', 'parts/release-skip.js', 'parts/release-notes.js', 'parts/release-scan.js'];

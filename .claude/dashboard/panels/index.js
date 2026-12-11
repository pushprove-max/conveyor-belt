// SPDX-License-Identifier: Apache-2.0
// The one list of panels, in their default order. Adding a panel is one file here, panels/<id>.js, and one entry.
window.DASH_PANELS = ['machine', 'board','rules', 'needs', 'belt', 'belt3d', 'tests', 'bench', 'landed', 'release', 'declined', 'health', 'lanes', 'cost', 'metrics'];
// The one list of the Benchmarks tab's pages ([key, label], its ?view=), in their order: panels/bench.js's own row of
// pages and, on index.html, the Benchmarks views of the view ribbon (parts/ct-shell-rules.js).
window.DASH_BENCH_PAGES = [['score', 'Scoreboard'], ['versions', 'Versions & Drift'], ['compare', 'Compare'], ['run', 'Live Run'], ['task', 'Task'], ['map', 'Task Map'], ['plan', 'Plan a Run']];
// The files split from the panel files (parts/), loaded after app.js's own parts (app.js, DASH_APP.parts) and before
// the panels: each panel file's, in the order that file asks for them; and parts/plan-page.js, the Plan tab's page,
// which registers its panel itself, after its parts plan-md.js, plan-chat.js, plan-decisions.js, plan-mockup.js, plan-review.js, plan-start.js, plan-file.js and plan-stepper.js.
window.DASH_PARTS = ['parts/belt-rules.js', 'parts/board-rows.js', 'parts/board-select.js', 'parts/board-filters.js', 'parts/board-drawers.js', 'parts/board-push.js', 'parts/board-seats.js', 'parts/board-cards.js', 'parts/board-followups.js', 'parts/belt-reviews.js', 'parts/belt-inspect.js',
  'parts/rules-prices.js', 'parts/rules-moves.js', 'parts/rules-suite.js', 'parts/rules-spine.js', 'parts/rules-lanes.js', 'parts/rules-modelfind.js', 'parts/rules-presets.js', 'parts/rules-rows.js', 'parts/rules-produce.js', 'parts/rules-setup.js', 'parts/rules-place.js', 'parts/rules-studio.js', 'parts/plan-md.js', 'parts/plan-chat.js', 'parts/plan-decisions.js', 'parts/plan-mockup.js', 'parts/plan-review.js', 'parts/plan-start.js', 'parts/plan-file.js', 'parts/plan-stepper.js', 'parts/plan-page.js',
  'parts/tests-runs.js', 'parts/tests-mutation.js', 'parts/tests-actions.js', 'parts/tests-debug.js', 'parts/tests-suite.js', 'parts/tests-patterns.js', 'parts/tests-reset.js', 'parts/tests-sort.js', 'parts/tests-rows.js',
  'parts/bench-score.js', 'parts/bench-versions.js', 'parts/bench-run.js', 'parts/bench-plan.js',
  'parts/heals-cards.js', 'parts/heals-sheet.js', 'parts/heals-audit.js', 'parts/heals-check.js', 'parts/heals-fix.js', 'parts/heals-help.js', 'parts/heals-docs.js', 'parts/heals-page.js', 'parts/metrics-read.js', 'parts/metrics-spark.js', 'parts/metrics-rates.js', 'parts/needs-amend.js', 'parts/needs-ask.js', 'parts/needs-shots.js','parts/health-steps.js', 'parts/health-snap.js','parts/health-perf.js', 'parts/health-tuning.js','parts/release-skip.js', 'parts/release-notes.js', 'parts/release-scan.js'];

// SPDX-License-Identifier: Apache-2.0
// The mode, with its path or range typed, and the model of this run.
window.DASH_APP.part('tests-patterns-form', ({ S, num, ps, MODES, plural, seatSelect, draw, field, filled,
  SOURCES, sourceOf, obj, tmodel, modelsOf, effortsOf }) => {
  const h = S.ctx.h, f = S.psForm, mode = h('div', 'tests-act-row tests-patterns-mode');
  const n = num(ps().commitsSinceWatermark);
  const modes = n === null ? MODES : [['incremental', `Incremental (${plural(n, 'commit', 'commits')})`], ...MODES.slice(1)];
  mode.append(h('span', 'board-label', 'Scan'), seatSelect('pattern-mode', 'Scan mode', modes, f.mode, (x) => { f.mode = x; draw(); }));
  if (f.mode === 'area') mode.append(field('pattern-area', 'Area or file: a path of the project', f.area, (v) => { f.area = v; }, { placeholder: 'src/', max: 200 }));
  if (f.mode === 'diff') mode.append(field('pattern-diff', 'Diff scan: base..head or a commit SHA', f.diff, (v) => { f.diff = v; }, { placeholder: 'base..head', max: 120 }));
  const src = h('div', 'tests-act-row tests-patterns-source');
  src.append(filled('span', 'board-label', 'Source', null), seatSelect('pattern-source', 'Source of this scan', SOURCES, sourceOf(f), (x) => { f.source = x; }));
  const mp = window.DASH_APP.use('model-picker');
  const clisMap = obj(S.d.clis) || {}, clis = mp.installedClis(clisMap), seat = tmodel();
  const cli = f.cli || seat?.cli, model = f.cli ? f.model : seat?.model, effort = f.cli ? f.effort : seat?.effort;
  const group = (label, input) => {
    const el = h('label', 'tests-scan-field');
    el.append(h('span', 'board-label', label), input);
    return el;
  };
  const choose = (values) => {
    // A scan override requires a concrete effort even when the Tests seat leaves it to the CLI.
    if (!f.cli) Object.assign(f, { cli, model, effort: effort ?? mp.effortFor(cli, '', clisMap) });
    Object.assign(f, values);
  };
  const pick = seatSelect('pattern-cli', 'CLI of this scan', [['', seat ? `Tests model (${seat.cli})` : 'Choose CLI']].concat(clis.map((c) => [c, c])), f.cli,
    (x) => { Object.assign(f, { cli: x, model: x ? mp.modelsOf(obj(S.d.testActions), x, clisMap)[0] || '' : '', effort: x ? mp.effortFor(x, effort, clisMap) : '' }); draw(); });
  const models = cli ? modelsOf(cli) : [], efforts = cli ? effortsOf(cli) : [];
  const options = (xs, v) => (v && !xs.includes(v) ? [v, ...xs] : xs).map((x) => [x, x]);
  const modelInput = mp.renderModelField({ h, act: 'pattern-model', label: models.length ? 'Model of this scan' : 'Model of this scan, not listed',
    cli, model: model || '', catalog: obj(S.d.testActions), clis: clisMap, keepSelect: true,
    onSelect: (x) => { choose({ model: x }); draw(); },
    onInput: (v) => { const inherited = !f.cli; choose({ model: v }); if (inherited) draw(); } });
  const effortOptions = options(efforts, effort);
  if (seat && !f.cli && effort === null) effortOptions.unshift(['', 'Default effort']);
  const effortInput = seatSelect('pattern-effort', 'Effort of this scan', effortOptions, effort ?? '', (x) => { choose({ effort: x }); draw(); });
  modelInput.disabled = effortInput.disabled = !cli;
  return [mode, src, group('CLI', pick), group('Model', modelInput), group('Effort', effortInput)];
});

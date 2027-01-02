// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  let h, clock, money, ago, took, STEP_NAMES;
  window.DASH_APP.core(app => {
    ({ h, clock, money, ago, took, STEP_NAMES } = app);
    return {};
  });
  const { text } = window.DASH_APP;
  const { id, join, formatAge, stepWarn, githubBandSummary, githubFixSummary, isGithubFixing } = window.UNITS;
  const open = new Set();
  let selected, bugs = false;
  const EMPTY_PATHS = new Set();
  function isRich(s) {
    return (s.includes('`') && s.search(text.CODE) >= 0) || s.includes('[') || s.search(text.BARE) >= 0;
  }
  function part(cls, value) {
    const s = String(value ?? '');
    if (!s) return h('span', cls);
    if (!isRich(s)) return h('span', cls, s);
    return text.fill(h('span', cls), s, null, EMPTY_PATHS, 'title');
  }
  function line(cls, ...children) {
    const el = h('div', cls);
    el.append(...children);
    return el;
  }
  const row = (...children) => line('row', ...children);
  const dim = s => part('muted', s);
  const band = (name, right) => line('band', part('band-title', name), dim(right));
  const cost = c => part('mono cost', Number.isFinite(c.usd) ? money(c.usd, c.estimate) : '–');
  const label = c => part('mono ident', (c.followup ? 'fu ' : '') + id(c));
  const title = c => part('grow', c.title || c.name);
  function ageSpan(cls, iso, { offset = 0, suffix = '', mode = 'took' } = {}) {
    const el = h('span', cls);
    if (!Number.isFinite(Date.parse(iso))) {
      el.textContent = '—';
      return el;
    }
    el.dataset.ageIso = iso;
    if (offset) el.dataset.ageOffset = String(offset);
    if (suffix) el.dataset.ageSuffix = suffix;
    if (mode !== 'took') el.dataset.ageMode = mode;
    el.textContent = formatAge(iso, { offset, mode, suffix });
    return el;
  }
  function tickAction(el) {
    const age = window.DASH_WORKER.clock(Date.parse(el.dataset.actionAt), Date.parse(el.dataset.outputAt), Date.now());
    if (el.textContent !== age.text) el.textContent = age.text;
    el.className = age.warn ? 'warn' : 'muted';
  }
  function tickTimes(root) {
    for (const el of root.querySelectorAll('[data-action-at]')) tickAction(el);
    for (const el of root.querySelectorAll('[data-age-iso]')) {
      const next = formatAge(el.dataset.ageIso, {
        offset: Number(el.dataset.ageOffset) || 0,
        mode: el.dataset.ageMode || 'took',
        suffix: el.dataset.ageSuffix || '',
      });
      if (el.textContent !== next) el.textContent = next;
    }
    for (const el of root.querySelectorAll('[data-warn-since]')) {
      if (!Number.isFinite(Date.parse(el.dataset.warnSince))) continue;
      el.classList.toggle(el.dataset.warnClass || 'accent-warn', stepWarn(el.dataset.warnSince));
    }
  }
  function meter(done, of, caption, ariaLabel = caption, el = h('progress')) {
    el.max = of;
    el.value = done;
    el.setAttribute('aria-label', ariaLabel);
    if (caption === null) return el;
    return line('inline grow', el, typeof caption === 'string' ? part('mono', caption) : caption);
  }
  function weeklyMeter(l) {
    if (!Number.isFinite(l?.usedPct)) return dim('Not read');
    const reset = l.resetsAt ? formatAge(l.resetsAt, { mode: 'left' })
      : Number.isFinite(l.timeLeftSec) ? ago(l.timeLeftSec * 1000) : '—';
    const labelText = join(l.usedPct + '%', reset);
    if (l.resetsAt && Number.isFinite(Date.parse(l.resetsAt))) {
      const cap = h('span', 'mono');
      cap.append(l.usedPct + '% · ', ageSpan('', l.resetsAt, { mode: 'left' }));
      return meter(l.usedPct, 100, cap, labelText);
    }
    return meter(l.usedPct, 100, labelText);
  }
  function weeklyMetersEl(v) {
    const ms = Array.isArray(v.weeklyMeters) && v.weeklyMeters.length ? v.weeklyMeters : null;
    if (!ms) return weeklyMeter(v.limit);
    const box = line('weekly-meters');
    for (const m of ms) {
      const hasWeek = m.pct !== null, hasFive = !hasWeek && Number.isFinite(m.fiveHourPct);
      if (!hasWeek && !hasFive) {
        box.append(dim(join(`${m.shortLabel} · Not read`, m.error)));
        continue;
      }
      const shownPct = hasWeek ? m.pct : m.fiveHourPct;
      const pctText = hasWeek ? `${m.pct}%` : `${m.fiveHourPct}% (5h)`;
      const resetAt = hasWeek ? m.resetsAt : m.fiveHourEnd;
      const hasReset = resetAt && Number.isFinite(Date.parse(resetAt));
      const isOld = Boolean(m.error || (m.readAt && text.oldReading(m.readAt)));
      const hasReadAt = m.readAt && Number.isFinite(Date.parse(m.readAt));
      const textEl = h('span', 'mono');
      textEl.append(
        `${m.shortLabel} ${pctText}`,
        ...(isOld ? [' · Old reading', ...(hasReadAt ? [' ', ageSpan('', m.readAt, { suffix: ' ago' })] : [])]
          : hasReset ? [' · ', ageSpan('', resetAt, { mode: 'left' })] : []),
        ...(m.error ? [' · ', m.error] : []),
      );
      box.append(meter(shownPct, 100, textEl, `${m.shortLabel} ${pctText}`));
    }
    return box;
  }
  function machineDetails(machine, v) {
    machine.replaceChildren();
    const field = (name, content) => machine.append(dim(name), content);
    for (const f of v.foremen) {
      const w = f.waiter;
      field('Foreman', part('mono', join('Foreman of ' + f.projects.join(', '), f.session)));
      field('Waiter', dim(join(w?.state || 'State not read', w?.pid && 'pid ' + w.pid, w?.commit)));
      field('Watchers', dim(f.watchers?.map(x => x.name + ' watcher · ' + x.state).join(' · ') || 'Not read'));
    }
    for (const g of v.groups) {
      field('Test map', g.testsFault
        ? part('bad', join(v.groups.length > 1 && g.repo, 'Fault: ' + g.testsFault))
        : part('', join(v.groups.length > 1 && g.repo, g.map || 'Not read')));
    }
    field('Weekly', weeklyMetersEl(v));
    machine.title = v.details;
  }
  function status(out, v) {
    const strip = line('row strip');
    const info = line('inline grow');
    const paused = new Set(v.groups.filter(g => g.paused).map(g => g.repo));
    if (!v.foremen.length) info.append(dim('No Foreman data'));
    for (const f of v.foremen) {
      let group = info;
      if (v.foremen.length > 1) {
        group = line('inline foreman', dim(f.projects.join(', ')));
        info.append(group);
      }
      const delivery = text.deliveryStatus(f.delivery);
      if (delivery) group.append(part(delivery.warn ? 'tag warn' : 'tag ok', delivery.label));
      else group.append(f.why ? part('tag warn', 'Foreman not listening') : part('tag ok', 'Foreman listening'));
      if (f.why) group.append(dim(f.why));
      for (const repo of f.projects) {
        if (!paused.delete(repo)) continue;
        group.append(part('tag warn', f.projects.length > 1 ? repo + ' paused' : 'Paused'));
      }
    }
    for (const repo of paused) info.append(line('inline foreman', dim(repo), part('tag warn', 'Paused')));
    for (const g of v.groups) {
      const f = g.follow;
      if (f.total) info.append(dim('follow-ups ' + f.total + ' (' + join(f.belt + ' belt', f.next + ' q', f.held + ' held') + ')'));
    }
    strip.append(info);
    out.append(strip);
    bugNotes(out, strip, v.foremen);
  }
  function bugNotes(out, strip, foremen) {
    const n = foremen.reduce((sum, f) => sum + (f.pluginBugs || 0), 0);
    if (!n) return;
    const button = h('button', 'tag warn', '! ' + n + (n === 1 ? ' bug' : ' bugs'));
    const drawer = line('bugs');
    for (const f of foremen) for (const note of f.pluginNotes || []) drawer.append(row(part('', note.text || note.line)));
    if (!drawer.childElementCount) drawer.append(row(dim('Notes not read')));
    drawer.hidden = !bugs;
    button.setAttribute('aria-expanded', String(bugs));
    button.onclick = () => {
      bugs = !bugs;
      drawer.hidden = !bugs;
      button.setAttribute('aria-expanded', String(bugs));
    };
    strip.append(button);
    out.append(drawer);
  }

  Object.assign(window.UNITS, { h, part, line, band, label, title, dim, ageSpan, machine: machineDetails, tickTimes });
  const collapsed = new Set();
  function needs(out, v, select, summary) {
    out.append(summary ? band('Needs you', v.needs.length + ' open') :
      band('Needs you · ' + v.needs.length, 'keys: a d r f h c'));
    for (const c of v.needs) {
      const box = line('stack accent-' + c.tone);
      const head = summary ? box : h('div', 'need-head');
      head.setAttribute('role', 'link');
      head.tabIndex = 0;
      head.onkeydown = event => {
        if (event.key === 'Enter') head.click();
      };
      const tag = part('tag ' + c.tone, summary ? c.label : c.kind);
      const note = join(v.groups.length > 1 && c.repo, c.note);
      const ageEl = c.since ? ageSpan('muted', c.since) : dim(c.age);
      if (summary) head.append(line('inline', tag, label(c), title(c), ageEl), dim(note));
      else head.append(line('inline', tag, label(c), ageEl), title(c), part(c.tone === 'bad' ? 'bad' : 'muted', note));
      if (!summary) {
        box.dataset.needCard = c.key;
        box.tabIndex = 0;
        box.append(head);
        if (selected === c.key) box.id = 'selected-need';
        head.setAttribute('aria-expanded', String(!collapsed.has(c.key)));
        if (!collapsed.has(c.key)) window.UNITS.cardBody(box, c);
      }
      head.onclick = () => {
        selected = c.key;
        if (summary || collapsed.has(c.key)) collapsed.delete(c.key);
        else collapsed.add(c.key);
        select('needs');
        const match = document.getElementById('selected-need');
        window.DASH_FOCUS.focusInto(match);
        match?.scrollIntoView?.({ block: 'nearest' });
      };
      out.append(box);
    }
    const has = v.groups.flatMap(g => g.has);
    if (has.length) out.append(band('Foreman has it', has.length));
    for (const c of has) {
      const row = line('row owned', label(c), part('grow', c.note), c.since ? ageSpan('muted', c.since) : dim(c.age));
      if (c.push) {
        row.dataset.needCard = c.key;
        row.tabIndex = 0;
        if (c.foreman?.note) row.append(text.fill(h('span'), c.foreman.note, text.repoOf(c)));
        row.append(window.UNITS.cardButtons(c, true));
      }
      out.append(row);
    }
  }

  function bars(card) {
    const el = h('span', 'stepper');
    for (const b of card.bars) {
      const bar = h('span', 'st-bar ' + b.state);
      bar.title = b.name + ': ' + b.state;
      el.append(bar);
    }
    el.setAttribute('role', 'img');
    el.setAttribute('aria-label', card.bars.map(b => b.name + ': ' + b.state).join(', '));
    return el;
  }
  function activity(c) {
    const p = c.progress;
    if (p) {
      const count = p.file ? `file ${p.number} of ${p.of}` : p.files ? `${p.done} of ${p.of} files` : p.done + '/' + p.of;
      const bar = meter(p.done, p.of, count + (p.failed ? ' (' + p.failed + ' failed)' : ''));
      if (p.file) bar.title = p.file;
      if (p.failed) bar.classList.add('warn');
      return bar;
    }
    return part('grow muted', c.command);
  }
  function httpsLink(url, labelText = 'GitHub ↗', cls = 'gha-link') {
    const safe = window.DASH_REMOTE_CI.httpsUrl(url);
    return safe ? text.linkTo(labelText, safe, cls) : null;
  }
  function ghaProgEl(done, of, countText, grow = false) {
    const el = meter(Math.min(Math.max(0, done), of), of, null, countText);
    return line(grow ? 'gha-prog grow' : 'gha-prog', el, part('mono muted', countText));
  }
  function ghaTagOf(item) {
    const st = String(item.state || 'unknown');
    if (isGithubFixing(item)) return { label: 'Fixing', tone: 'warn', accent: 'accent-warn' };
    if (st === 'running') return { label: 'Running', tone: 'info', accent: 'accent-info' };
    if (st === 'pending') return { label: 'Pending', tone: 'info', accent: 'accent-info' };
    if (st === 'waiting') return { label: 'Waiting', tone: 'warn', accent: 'accent-warn' };
    if (st === 'failed' || st === 'red') return { label: 'Failed', tone: 'bad', accent: 'accent-bad' };
    if (st === 'cancelled') return { label: 'Cancelled', tone: 'bad', accent: 'accent-bad' };
    if (st === 'timed out') return { label: 'Timed out', tone: 'bad', accent: 'accent-bad' };
    if (st === 'unverified') return { label: 'Not verified', tone: 'bad', accent: 'accent-bad' };
    if (st === 'unreadable') return { label: 'Unreadable', tone: 'bad', accent: 'accent-bad' };
    if (st === 'missing') return { label: 'Missing', tone: 'warn', accent: 'accent-warn' };
    if (st === 'unavailable') return { label: 'Unavailable', tone: 'warn', accent: 'accent-warn' };
    if (st === 'unknown') return { label: 'Unknown', tone: 'warn', accent: 'accent-warn' };
    if (st === 'passed' || st === 'green') return { label: 'Passed', tone: 'ok', accent: 'accent-ok' };
    if (st === 'done') return { label: 'Done', tone: 'ok', accent: 'accent-ok' };
    if (st === 'skipped') return { label: 'Skipped', tone: 'ok', accent: 'accent-ok' };
    return { label: st.charAt(0).toUpperCase() + st.slice(1), tone: 'subdued', accent: 'accent-info' };
  }
  function ghaTitleOf(item) {
    if (item.kind === 'deploy') {
      return `Release ${item.version ? item.version + ' ' : ''}deploy${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    if (item.kind === 'suite') {
      return `${item.prep === true ? 'Release-prep' : 'Release suite'}${item.version ? ' ' + item.version : ''}${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    if (item.kind === 'card-check') {
      const head = item.issue ? 'Card #' + item.issue : item.card ? 'Card ' + item.card : 'Card check';
      return `${head}${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    if (item.kind === 'remote-ci') {
      const names = item.inline?.names?.length ? item.inline.names.join(', ') : '';
      return `Push checks${names ? ' · ' + names : ''}`;
    }
    if (item.kind === 'setup') {
      return `${item.purpose ? item.purpose + ' setup' : 'Setup'}${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    if (item.kind === 'probe') {
      return `Suite probe${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    return item.label || join(item.rawKind || item.kind, item.purpose, item.workflow);
  }
  function ghaProgressNodes(item) {
    const out = [];
    if (item.kind === 'deploy' && Number.isFinite(item.of) && item.of > 0) {
      const done = Number.isFinite(item.done) ? item.done : 0;
      out.push(ghaProgEl(done, item.of, `${done} of ${item.of} ${item.of === 1 ? 'job' : 'jobs'}`));
    } else if (item.kind === 'card-check' && Number.isFinite(item.jobs?.of) && item.jobs.of > 0) {
      const done = Number.isFinite(item.jobs.done) ? item.jobs.done : 0;
      out.push(ghaProgEl(done, item.jobs.of, `${done} of ${item.jobs.of} ${item.jobs.of === 1 ? 'job' : 'jobs'}`));
    } else if (item.kind === 'suite' && item.machines) {
      const m = item.machines;
      if (Number.isFinite(m.configured) && m.configured > 0) {
        const done = Number.isFinite(m.done) ? m.done : 0;
        out.push(ghaProgEl(done, m.configured, `${done} of ${m.configured} ${m.configured === 1 ? 'machine' : 'machines'}`));
      }
      const chips = [];
      if (Number.isFinite(m.done) || (Number.isFinite(m.failed) && m.failed > 0)) {
        const failText = Number.isFinite(m.failed) && m.failed > 0 ? ` (${m.failed} failed)` : '';
        chips.push(part(m.failed > 0 ? 'tag bad' : 'tag ok', `${m.done ?? 0} done${failText}`));
      }
      if (Number.isFinite(m.running) && m.running > 0) chips.push(part('tag info', `${m.running} running`));
      if (Number.isFinite(m.configured) && Number.isFinite(m.done) && Number.isFinite(m.running)) {
        const queued = Math.max(0, m.configured - m.done - m.running);
        if (queued > 0) chips.push(part('tag subdued', `${queued} queued`));
      }
      if (chips.length) out.push(line('inline', ...chips));
    } else if (item.kind === 'remote-ci' && Array.isArray(item.checks) && item.checks.length > 0) {
      const total = item.checks.length;
      const passed = item.checks.filter(c => c && c.state === 'green').length;
      const failed = item.checks.filter(c => c && c.state === 'red').length;
      const textCount = `${passed}/${total} passed${failed ? ` · ${failed} failed` : ''}`;
      out.push(ghaProgEl(passed + failed, total, textCount));
    } else if (Number.isFinite(item.of) && item.of > 0) {
      const done = Number.isFinite(item.done) ? item.done : 0;
      const unit = item.unit || (item.of === 1 ? 'job' : 'jobs');
      out.push(ghaProgEl(done, item.of, `${done} of ${item.of} ${unit}`));
    }
    return out;
  }
  function ghaDetailText(item) {
    if (item.kind === 'deploy') {
      if (!item.job && !item.step) return '';
      const lead = item.job ? `Now: \`${item.job}\`` : 'Now';
      return `${lead}${item.step ? ` · step \`${item.step}\`` : ''}`;
    }
    if (item.kind === 'suite') {
      const bits = [];
      const f = item.files;
      if (f) {
        const fFail = Array.isArray(f.failed) ? f.failed.length : (Number.isFinite(f.failed) ? f.failed : 0);
        const failSaid = fFail > 0 ? ` (${fFail} failed)` : '';
        if (Number.isFinite(f.done) && Number.isFinite(f.of)) bits.push(`${f.done} of ${f.of} files${failSaid}`);
        else if (Number.isFinite(f.done)) bits.push(`${f.done} ${f.done === 1 ? 'file' : 'files'}${failSaid}`);
        else if (fFail > 0) bits.push(`${fFail} ${fFail === 1 ? 'file' : 'files'} failed`);
      }
      const r = item.rerun;
      if (r && typeof r === 'object') {
        const rDone = Number.isFinite(r.judged) ? r.judged : (Number.isFinite(r.done) ? r.done : null);
        const rOf = Number.isFinite(r.total) ? r.total : (Number.isFinite(r.of) ? r.of : null);
        const rRound = Number.isFinite(r.round) ? ` ${r.round}` : '';
        if (rDone !== null && rOf !== null) bits.push(`rerun${rRound}: ${rDone} of ${rOf}`);
        else if (rRound || r.active === true || Object.keys(r).length > 0) bits.push(`rerun${rRound}`);
      }
      if (item.coverage) bits.push(`coverage ${item.coverage}`);
      if (item.prep && typeof item.prep === 'object' && item.prep.ended == null) bits.push('prep concurrent');
      return bits.join(' · ');
    }
    if (item.kind === 'card-check') {
      if (isGithubFixing(item) || item.job || item.step) {
        const who = item.job ? `\`${item.job}\`` : 'GitHub check';
        const what = item.step ? `stopped at \`"${item.step}"\`` : 'failed';
        const round = Number.isFinite(item.fixRound)
          ? ` · Fix ${item.fixRound}${Number.isFinite(item.fixRounds) ? ` of ${item.fixRounds}` : ''}`
          : '';
        return `${who} ${what}${round}`;
      }
      if (item.state === 'running') return 'uses no place on the belt · waiting on GitHub before landing';
      if (item.state === 'waiting') return `${item.workflow || 'GitHub check'} waits for its turn on GitHub · uses no place on the belt`;
      return item.inline?.before || item.reason || '';
    }
    if (item.kind === 'remote-ci') {
      const red = item.inline?.redNames || [];
      const rep = item.inline?.repair || [];
      if (rep.length) {
        const prefix = red.length ? red.map(n => `\`${n}\``).join(', ') + ' failed · ' : '';
        return prefix + rep.map(r => r.card && r.text.includes(r.card) ? r.text.replace(r.card, `\`${r.card}\``) : r.text).join(' · ');
      }
      return item.inline?.warning?.text || '';
    }
    const loc = item.job && item.jobStep ? `Now: \`${item.job}\` · step \`${item.jobStep}\``
      : item.job ? `Now: \`${item.job}\``
        : item.jobStep ? `step \`${item.jobStep}\``
          : (item.step ? `step \`${item.step}\`` : '');
    return join(loc, item.asOf && `as of ${item.asOf}`, item.reason);
  }
  function githubActionsBand(out, v) {
    const items = Array.isArray(v.githubActions) ? v.githubActions : [];
    if (!items.length) return;
    const ghBand = band('GitHub Actions', githubBandSummary(items));
    ghBand.dataset.ghBand = '1';
    out.append(ghBand);
    const expFn = globalThis.DASH_GITHUB_RUNS?.expiresAtMs;
    for (const item of items) {
      const { label: tagText, tone, accent } = ghaTagOf(item);
      const box = line(`stack ${accent}`);
      box.dataset.ghRow = '1';
      const exp = typeof expFn === 'function' ? expFn(item) : null;
      if (Number.isFinite(exp)) box.dataset.ghExpiresAt = String(exp);
      const meta = h('span', 'gha-meta');
      if (item.sha) meta.append(h('code', null, item.sha));
      if (item.startedAt && !item.endedAt && Number.isFinite(Date.parse(item.startedAt))) {
        meta.append(ageSpan('', item.startedAt));
      } else if (item.startedAt && item.endedAt && Number.isFinite(Date.parse(item.startedAt)) && Number.isFinite(Date.parse(item.endedAt))) {
        meta.append(h('span', null, took(Math.max(0, Math.round((Date.parse(item.endedAt) - Date.parse(item.startedAt)) / 1000)))));
      } else if (item.endedAt && Number.isFinite(Date.parse(item.endedAt))) {
        meta.append(ageSpan('', item.endedAt, { suffix: ' ago' }));
      }
      const link = httpsLink(item.url);
      if (link) meta.append(link);
      const head = line('gha-head', part(`tag ${tone}`, tagText));
      if (v.multi && item.repo) head.append(part('tag subdued', item.repo));
      head.append(part('gha-title', ghaTitleOf(item)));
      if (meta.childElementCount) head.append(meta);
      box.append(head, ...ghaProgressNodes(item));
      const detailStr = ghaDetailText(item);
      if (detailStr) {
        const dEl = h('div', 'gha-detail');
        text.fill(dEl, detailStr, null, EMPTY_PATHS, 'title');
        box.append(dEl);
      }
      out.append(box);
    }
  }
  function cardGithubProg(c) {
    const jobs = c.githubLive?.jobs;
    if (c.step !== 'github' || !Number.isFinite(jobs?.of) || jobs.of <= 0) return null;
    const done = Number.isFinite(jobs.done) ? jobs.done : 0;
    return { done, of: jobs.of, count: `${done}/${jobs.of} ${jobs.of === 1 ? 'job' : 'jobs'}`, longCount: `${done} of ${jobs.of} ${jobs.of === 1 ? 'job' : 'jobs'}` };
  }
  function appendCardGithub(box, c) {
    const inline = c.githubInline;
    if (!inline && !c.githubLive && !c.githubFix) return;
    const prog = cardGithubProg(c);
    if (prog) box.append(ghaProgEl(prog.done, prog.of, prog.longCount));
    const detailRow = h('div', 'inline gha-detail');
    const summary = h('span', 'grow');
    const said = inline?.before || '';
    if (said) text.fill(summary, said, null, EMPTY_PATHS, 'title');
    if (inline?.after) summary.append(said ? ` · ${inline.after}` : inline.after);
    if (summary.childNodes.length) detailRow.append(summary);
    const link = httpsLink(inline?.url || c.githubLive?.url || c.githubFix?.url);
    if (link) detailRow.append(link);
    if (detailRow.childNodes.length) box.append(detailRow);
  }
  function workerRow(c, expanded) {
    const age = h('time');
    const ghStart = c.step === 'github' && c.githubLive?.startedAt;
    const hasGhStart = ghStart && Number.isFinite(Date.parse(ghStart));
    if (hasGhStart) {
      age.dataset.ageIso = ghStart;
      age.className = 'muted';
      age.textContent = formatAge(ghStart);
    } else {
      age.dataset.actionAt = c.live?.actionAt || '';
      age.dataset.outputAt = c.live?.lastOutputAt || '';
      tickAction(age);
    }
    const step = c.activityStep;
    const raw = c.live?.action;
    const prog = cardGithubProg(c);
    const fixText = c.githubFix ? githubFixSummary(c.githubFix) : '';
    const link = (c.step === 'github' || c.githubFix) ? httpsLink(c.githubInline?.url || c.githubLive?.url || c.githubFix?.url) : null;
    const content = h(raw ? 'summary' : 'div', (c.step === 'github' || c.githubFix) ? 'row gha-worker' : 'row');
    content.append(label(c));
    if (step && (c.step === 'github' || (!c.command.startsWith(step) && !c.command.startsWith('Waiting for its turn')))) {
      content.append(part('', step + ' · '));
    }
    if (prog) {
      if (c.githubLive?.workflow) content.append(part('muted', c.githubLive.workflow));
      content.append(ghaProgEl(prog.done, prog.of, prog.count, true));
    } else if (fixText) {
      const cmd = c.command && c.command !== 'Starting' ? `${fixText} · ${c.command}` : fixText;
      content.append(part('grow muted', cmd));
    } else content.append(activity(c));
    if (link) content.append(link);
    content.append(age);
    if (!raw) return content;
    content.title = raw;
    const details = h('details');
    details.dataset.workerKey = c.key;
    details.open = expanded.has(c.key);
    details.append(content, h('code', 'mono', raw));
    return details;
  }
  function detail(c, belt) {
    const box = line(belt ? 'stack' : 'mx-detail');
    const hasSince = Number.isFinite(Date.parse(c.since));
    const warn = hasSince ? stepWarn(c.since) : c.warning;
    if (warn) box.classList.add('accent-warn');
    if (hasSince) box.dataset.warnSince = c.since;
    if (belt) box.append(line('inline', label(c), title(c), cost(c)));
    const ageIso = c.pickedAt || c.start;
    let start;
    if (belt && c.start && Number.isFinite(Date.parse(ageIso))) {
      start = h('span', 'muted');
      start.append('started ' + clock(c.start) + ' (', ageSpan('', ageIso, { offset: c.priorSec || 0 }), ')');
    } else start = dim(c.start && 'started ' + clock(c.start) + (belt ? ' (' + c.age + ')' : ''));
    let stepEl;
    if (hasSince) {
      stepEl = h('span', warn ? 'warn grow' : 'grow');
      stepEl.dataset.warnSince = c.since;
      stepEl.dataset.warnClass = 'warn';
      if (c.stepPrefix) stepEl.append(part('', c.stepPrefix), ' · ');
      stepEl.append(ageSpan('', c.since));
    } else stepEl = part(warn ? 'warn grow' : 'grow', c.stepText);
    box.append(line('inline', stepEl, belt ? bars(c) : start));
    if (c.step === 'github' || c.githubFix) {
      appendCardGithub(box, c);
      if (c.githubFix) box.append(belt ? line('inline', activity(c), start) : activity(c));
      else if (belt && start.textContent) box.append(line('inline', start));
    } else {
      box.append(belt ? line('inline', activity(c), start) : activity(c));
    }
    if (c.live?.action) box.append(h('code', 'mono', c.live.action));
    return box;
  }
  function matrix(out, g) {
    const header = line('stepper mono', ...STEP_NAMES.map(n => dim(n[0])));
    out.append(line('mx-row head', dim('ID'), header, part('col-age', 'Age'), dim('Cost'), dim('Title')));
    for (const c of g.belt) {
      const entry = h('label', 'mx-row' + (c.warning ? ' accent-warn' : ''));
      if (Number.isFinite(Date.parse(c.since))) entry.dataset.warnSince = c.since;
      const toggle = h('input');
      toggle.type = 'checkbox';
      toggle.checked = open.has(c.key);
      toggle.setAttribute('aria-label', 'Show live step detail for ' + id(c));
      const ageEl = ageSpan('mono muted col-age', c.pickedAt || c.start, { offset: c.priorSec || 0 });
      entry.append(label(c), bars(c), ageEl, cost(c), title(c), toggle);
      toggle.onchange = () => {
        if (toggle.checked) {
          open.add(c.key);
          entry.after(detail(c, false));
        } else {
          open.delete(c.key);
          entry.nextElementSibling.remove();
        }
      };
      out.append(entry);
      if (toggle.checked) entry.after(detail(c, false));
    }
    out.append(row(dim('Click any row for live step detail')));
  }
  function builds(out, v, belt, body) {
    for (const g of v.groups) {
      const slots = g.slots + (belt ? ' slots' : '') + (g.paused ? ' (paused)' : '');
      if (!g.belt.length) {
        out.append(row(dim(g.repo), dim(slots)));
        continue;
      }
      if (belt) {
        out.append(band(g.repo, join(slots, g.follow.belt && g.follow.belt + ' follow-up')));
        for (const c of g.belt) out.append(detail(c, true));
      } else {
        out.append(band('Build matrix', join(g.repo, slots, g.waits?.length && g.waits.length + ' wait')));
        matrix(out, g);
      }
    }
    if (belt) return;
    out.append(band('Worker activity', v.belt.length + ' active'));
    const expanded = new Set(Array.from(body.querySelectorAll('details[open][data-worker-key]'), el => el.dataset.workerKey));
    for (const c of v.belt) out.append(workerRow(c, expanded));
  }

  function appendRemoteCi(out, ci, repoUrl) {
    if (!ci || ci.mode !== 'on' || ci.state === 'none') return;
    const isBad = ci.state === 'red';
    const box = line(isBad ? 'ci-inline is-bad' : 'ci-inline');
    let chipTone = 'warn', chipLabel = 'Unknown';
    if (ci.state === 'red') {
      const red = ci.redNames || [];
      chipTone = 'bad';
      chipLabel = red.length === 1 ? `${red[0]} failed` : red.length > 1 ? `${red.length} checks failed` : 'Failed';
    } else if (ci.state === 'green') {
      chipTone = 'ok';
      chipLabel = 'Passed';
    } else if (ci.state === 'pending') {
      chipTone = 'info';
      chipLabel = 'Running';
    } else if (ci.state === 'missing') {
      chipTone = 'warn';
      chipLabel = 'Missing';
    } else if (ci.state === 'unavailable') {
      chipTone = 'warn';
      chipLabel = 'Unavailable';
    }
    const detailEl = h('span', 'grow muted');
    if (ci.state === 'red' && ci.sha) {
      const cardsSaid = Number.isFinite(ci.cards) && ci.cards > 0
        ? ` (${ci.cards} landed ${ci.cards === 1 ? 'card' : 'cards'})`
        : '';
      const red = ci.redNames || [];
      const extra = red.length > 1 ? ` Failed: ${red.map(n => `\`${n}\``).join(', ')}.` : '';
      text.fill(detailEl, `On last push \`${ci.sha}\`${cardsSaid}.${extra} Idle merge and Release wait for a green commit.`, null, EMPTY_PATHS, 'title');
    } else if (ci.state === 'green') {
      const names = ci.names?.length ? ` (${ci.names.map(n => `\`${n}\``).join(', ')})` : '';
      text.fill(detailEl, `Passed on last push${ci.sha ? ` \`${ci.sha}\`` : ''}${names}.`, null, EMPTY_PATHS, 'title');
    } else if (ci.warning) {
      window.DASH_REMOTE_CI.fillCiWarningDetail(detailEl, h, ci.warning, (el, s) => text.fill(el, s, repoUrl || null, EMPTY_PATHS, 'title'));
    } else {
      text.fill(detailEl, ci.warningText || 'Remote check status is unavailable.', repoUrl || null, EMPTY_PATHS, 'title');
    }
    box.append(part('muted ci-inline-title', 'Remote checks'), part(`tag ${chipTone}`, chipLabel), detailEl);
    const linkLabel = ci.warning?.linkLabel ? `${ci.warning.linkLabel} ↗` : 'View run ↗';
    const link = httpsLink(ci.warning?.url || ci.url, linkLabel);
    if (link) box.append(link);
    out.append(box);
    for (const r of ci.repair || []) {
      const rTone = r.tone === 'quiet' ? 'subdued' : (r.tone || 'warn');
      const rText = r.card && r.text.includes(r.card) ? r.text.replace(r.card, `\`${r.card}\``) : r.text;
      const rDetail = h('span', 'grow muted');
      text.fill(rDetail, rText, null, EMPTY_PATHS, 'title');
      out.append(line('ci-inline', part('muted ci-inline-title', 'Repair'), part(`tag ${rTone}`, r.chip), rDetail));
    }
  }
  function pushes(out, v, body) {
    const previous = new Map(Array.from(body.querySelectorAll('[data-push-key]'), el => [el.dataset.pushKey, el]));
    for (const { repo, push: p, dock, remoteCi, repoUrl } of v.groups) {
      const head = band('Push', join(repo, p.head));
      if (p === v.groups[0].push) head.id = 'push';
      const status = previous.get(repo) || line('row pb-head', part(''), part(''));
      status.dataset.pushKey = repo;
      const [tag, count] = status.children;
      tag.className = 'tag ' + p.tone;
      tag.textContent = p.tag;
      count.className = p.tag === 'Pushed' ? 'mono grow' : 'grow';
      if (p.url) count.replaceChildren(text.linkTo(part('', p.text), p.url));
      else count.textContent = p.text;
      while (status.children.length > 2) status.lastElementChild.remove();
      if (p.at) status.append(ageSpan('muted', p.at, { suffix: p.running ? '' : ' ago' }));
      else if (!p.pr && p.tag !== 'Waiting' && p.tag !== 'not known') status.append(dim('not known'));
      status.append(...window.UNITS.pushWarning(h, p));
      out.append(head, status);
      appendRemoteCi(out, remoteCi, repoUrl);
      if (p.file) out.append(window.UNITS.pushFile(h, p));
      if (p.bar) {
        const bar = meter(p.bar.done, p.bar.chosen, null, p.bar.progress, previous.get(repo + '/bar'));
        bar.dataset.pushKey = repo + '/bar';
        out.append(line('row pb-bar', bar));
      }
      for (const [key, value] of p.facts) out.append(line('row pb-fact', dim(key), part(window.UNITS.pushFileLabel(key) ? 'mono' : 'grow', value)));
      if (p.merge) out.append(line('row pb-fact', dim('To merge'), line('grow', window.UNITS.pushMerge(h, p.merge))));
      if (v.multi) window.UNITS.pushButtons(out, repo, dock);
      for (const [name, cards] of [['In this push', p.current], ['Waiting for the next push', p.waiting]]) {
        if (!cards.length) continue;
        const fold = h('details', 'pb-fold'), key = repo + '/' + name;
        const summary = h('summary', '', name + ' ');
        summary.append(dim(cards.length));
        fold.append(summary);
        fold.dataset.pushKey = key;
        fold.open = previous.get(key)?.open ?? open.has(key);
        fold.ontoggle = () => fold.open ? open.add(key) : open.delete(key);
        for (const c of cards) fold.append(line('row pb-item', dim(c.time ? clock(c.time) : 'not known'), label(c),
          part('grow', c.title || 'not known')));
        out.append(previous.get(key)?.isEqualNode(fold) ? previous.get(key) : fold);
      }
    }
  }
  function picks(out, v) {
    for (const g of v.groups) {
      const head = band('Pick order', join(v.groups.length > 1 && g.repo, g.queueCount));
      if (g === v.groups[0]) head.id = 'pick';
      out.append(head);
      const repoTag = v.groups.length > 1 && g.repo;
      const pickRow = (lead, ...rest) => line(repoTag ? 'row pick-row' : 'row', ...lead, ...(repoTag ? [part('tag subdued pick-repo', g.repo)] : []), ...rest);
      if (!g.queue) out.append(pickRow([], dim('Queue not read')));
      g.ready.forEach((c, i) => out.append(pickRow([dim((i + 1) + '.'), label(c)], title(c),
        part('tag subdued', c.retried ? 'retried' : ''), part(c.priority === 'P1' ? 'tag warn' : 'tag subdued', c.priority))));
      for (const c of g.follow.cards) out.append(pickRow([dim('Follow-up'), label(c)], title(c)));
      for (const c of g.parents) out.append(pickRow([part('tag info', 'Parent'), label(c)],
        part('grow', join(c.done + '/' + c.all + ' done', c.inFlight?.map(n => '#' + n).join(', ')))));
      for (const c of g.waits || []) out.append(pickRow([dim('Wait'), label(c)],
        part('grow', '← ' + (c.waitsFor?.map(n => '#' + n).join(', ') || c.title || '—'))));
      const info = join(g.follow.total && 'follow-ups: ' + g.follow.next + ' next · ' + g.follow.held + ' held', g.held && 'held back: ' + g.held);
      if (info) out.append(pickRow([], dim(info)));
      else if (g.emptyPick) out.append(pickRow([], dim('nothing to pick')));
    }
  }
  function landings(out, v, full) {
    const list = full ? v.landed : v.landed.slice(0, 5);
    out.append(band('Landed today · ' + v.total, full ? v.spend : list.length + ' of ' + v.total));
    for (const c of list) out.append(line('row landed-row', dim(c.time && clock(c.time)), part('ok', '✓'), label(c), title(c),
      line('pb-tags', part('tag ' + c.pushTone, c.push),
        part(c.verdict.startsWith('NO-GO') ? 'tag warn' : 'tag ok', c.verdict)), cost(c)));
    if (full && v.total > list.length) out.append(row(dim('+' + (v.total - list.length) + ' more landed earlier today')));
  }
  function partFaults(out, v) {
    for (const f of v.faults || []) {
      const box = line('stack accent-bad part-fault',
        line('inline', part('tag bad', 'Fault'), part('grow', join(f.repo, f.label))),
        part('bad', f.why));
      box.setAttribute('role', 'alert');
      out.append(box);
    }
  }
  window.UNITS.draw = (body, machine, v, tab, select) => {
    const out = document.createDocumentFragment();
    machineDetails(machine, v);
    if (tab === 'board') status(out, v);
    partFaults(out, v);
    out.append(machine);
    if (tab === 'needs' || tab === 'board') needs(out, v, select, tab === 'board');
    if (tab === 'board') githubActionsBand(out, v);
    if (tab === 'belt' || tab === 'board') builds(out, v, tab === 'belt', body);
    if (tab === 'board') {
      pushes(out, v, body);
      picks(out, v);
    }
    if (tab === 'landed' || tab === 'board') landings(out, v, tab === 'landed');
    if (tab === 'board') lanes(out, v);
    if (tab === 'actions') window.UNITS.actions(out, v);
    body.replaceChildren(out);
  };
  function lanes(out, v) {
    for (const g of v.groups) {
      out.append(band('Lanes', v.groups.length > 1 ? g.repo : ''));
      for (const [name, value, at, head] of g.lanes) {
        let content;
        if (at) {
          content = h('span', 'grow');
          if (head) content.append(part('', head), ' · ');
          content.append(ageSpan('', at, { suffix: ' ago' }));
        } else content = part('grow', value);
        out.append(row(part(name === 'Fast' ? 'tag info' : 'tag ok', name), content));
      }
    }
  }
})();

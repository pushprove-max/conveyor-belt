// SPDX-License-Identifier: Apache-2.0
// The Health panel's Data row and stream age (panels/health.js, which asks for it by name: DASH_APP.use).
(() => {
  'use strict';
  // data.js is built only on a change, so the stream's age comes from alive.js (ctx.feed().heardAt: when the Board's live
  // feed last heard from the host, which beats every 10 s; alive.js is written and read every 15 s): a stream not heard
  // from for STREAM_EXPIRE_MS is one whose feed or host has stopped, whatever its last word said.
  const STREAM_EXPIRE_MS = 90000;
  // The last heard time alive.js gave this page: when alive.js drops an expired heartbeat, the age still counts from it,
  // not from data.js's heardAt, the time of the last content line, while that is older; a later one data.js publishes wins.
  // seen: when this page first read it, by this page's clock.
  const STREAM_HEARD = { at: null, seen: 0 };
  // The later of two ISO times; one that is not a time gives way to the other.
  const laterOf = (a, b) => (Date.parse(a) >= Date.parse(b) || Number.isNaN(Date.parse(b)) ? a || b : b);
  // Each rebuilding snapshot ("<repo> <keptAt>"): the host's time its lag was written (at: keptAt + lag, in ms), and when
  // this page first read that write (seen, by this page's clock).
  const REBUILD_SEEN = new Map();
  // How far behind a rebuilding snapshot x of stream.rebuilding is, in seconds: the host's time now less keptAt, so it ages
  // between two writes of stream.json; with no keptAt, it is the lag as written.
  function lagOf(x) {
    const kept = typeof x.keptAt === 'string' ? Date.parse(x.keptAt) : NaN;
    if (Number.isNaN(kept)) return x.lag;
    // The host's time now: the latest host time this page read (the lag's write, keptAt + lag, or the last heartbeat
    // alive.js gave), plus this page's time since it read it. Host times are taken only from the host, so a page clock
    // that is off from the host's adds nothing, and a heartbeat after the write counts the time before the page read it.
    const k = `${x.repo} ${x.keptAt}`, written = kept + x.lag * 1000, was = REBUILD_SEEN.get(k);
    const seen = was && was.at >= written ? was : { at: written, seen: Date.now() };
    for (const o of REBUILD_SEEN.keys()) if (o.startsWith(`${x.repo} `) && o !== k) REBUILD_SEEN.delete(o);
    REBUILD_SEEN.set(k, seen);
    const beat = Date.parse(STREAM_HEARD.at), ref = beat > seen.at ? { at: beat, seen: STREAM_HEARD.seen } : seen;
    return (ref.at + Math.max(0, Date.now() - ref.seen) - kept) / 1000;
  }
  // The Data row's chip and detail, drawn into dd: Live while Conveyor's stream is live, alive.js says the host was heard
  // from in time, and this page's own feed is open; otherwise its age, counting each second: from when the host was last
  // heard from (alive.js, or the last time it gave, else data.js's stream with no live feed running), or, with the stream
  // up and this page reading data.js every 15 s, from when data.js was published. Its age carries its next step.
  function dataRow(dd, s, ctx, fmt) {
    const h = ctx.h;
    const f = typeof ctx.feed === 'function' ? ctx.feed() : { open: false, updatedAt: null, heardAt: null };
    const heardAt = typeof f.heardAt === 'string' ? f.heardAt : null, heard = heardAt === null ? NaN : Date.parse(heardAt);
    const lastAt = typeof f.lastHeardAt === 'string' ? f.lastHeardAt : null, lastMs = lastAt === null ? NaN : Date.parse(lastAt);
    if (!Number.isNaN(lastMs) && !(Date.parse(STREAM_HEARD.at) >= lastMs)) Object.assign(STREAM_HEARD, { at: lastAt, seen: typeof f.lastHeardSeen === 'number' ? f.lastHeardSeen : Date.now() });
    if (!Number.isNaN(heard) && !(Date.parse(STREAM_HEARD.at) >= heard)) Object.assign(STREAM_HEARD, { at: heardAt, seen: Date.now() });
    const until = Number.isNaN(heard) ? 0 : heard + STREAM_EXPIRE_MS, live = !!s.live && Date.now() <= until;
    dd.stream = s;
    dd.dataset.heardAt = `${heardAt || ''}|${lastAt || ''}`;  // tick() draws the row again when alive.js brings another time
    delete dd.dataset.liveUntil;
    // A record whose host's snapshot is rebuilding past its time limit (dashboard_stream.py stream.rebuilding): its
    // counts come live, the rest is as old as the kept snapshot. Said when it is more than a minute behind. The list
    // holds only records whose own stream is up, so another record's feed that is down does not hide it; a stream.json
    // past its time is not read for it. How far behind it is: lagOf.
    const behind = Date.now() > until ? [] : (Array.isArray(s.rebuilding) ? s.rebuilding : [])
      .filter((x) => x && typeof x.repo === 'string' && typeof x.lag === 'number' && lagOf(x) > 60)
      .map((x) => { const el = h('span', 'detail fact-row'); el.append( // as parts (ctx.text): its state a warning chip, how far behind a measure
        h('span', null, `the ${x.repo} snapshot`), ctx.chip('rebuilding', 'warn'), ctx.text.measure('Behind', `${Math.floor(lagOf(x) / 60)}m`), h('span', null, 'counts are live')); return el; });
    if (live && f.open) {
      dd.dataset.liveUntil = String(until);
      dd.replaceChildren(ctx.chip('Live', 'ok'), h('span', 'detail', 'each change as it happens'), ...behind, ...(dd.restart ? [dd.restart] : []));
      return;
    }
    if (live || behind.length) dd.dataset.liveUntil = String(until); // a rebuilding note, live or not, goes when Live would
    const from = live ? (typeof f.updatedAt === 'number' ? new Date(f.updatedAt).toISOString() : null) : heardAt || laterOf(STREAM_HEARD.at, s.heardAt);
    const c = ctx.chip(healthAge(from, ctx), 'warn');
    if (typeof from === 'string') c.lastChild.dataset.ageFrom = from;
    // The stream's own error is one line from the host: its sentence, and the raw line under "Raw error" (healthError).
    const e = live || s.live ? null : fmt.error(s.error, ctx);
    // The build machine is named only when one is set up (ctx.machine, #112).
    const remote = ctx.machine === 'the build machine';
    const why = live ? `this page asks ${remote ? 'the build machine' : 'the Board'} for news every 15 s`
      : s.live ? 'the live feed stopped' : e ? e.line : 'the live stream is down';
    const next = live ? 'Reload the page to open its live feed again.'
      : `Reload the page. If the data stays old, ${remote ? 'make sure that the build machine is on. Then press' : 'press'} Restart the Board's feed.`;
    ctx.tip(c, next);
    const raw = e ? ctx.output(e.raw, null, 'Raw error', dd.querySelector(':scope > details.output')) : null;
    dd.replaceChildren(c, h('span', 'detail', fmt.waits(why, ctx)), ...behind, ...(dd.restart ? [dd.restart] : []), ...(raw ? [raw] : []));
  }
  // "N s old" (minutes and hours past two minutes); "Age unknown" with no time to count from.
  function healthAge(iso, ctx) {
    const t = typeof iso === 'string' ? Date.parse(iso) : NaN;
    if (Number.isNaN(t)) return 'Age unknown';
    const sec = Math.max(0, Math.floor((Date.now() - t) / 1000));
    return sec < 120 ? `${sec} s old` : `${ctx.dur(sec)} old`;
  }
  window.DASH_APP.part('health-stream', () => ({ dataRow, healthAge }));
})();

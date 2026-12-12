// SPDX-License-Identifier: Apache-2.0
export const pin = (num) => ({ id: `pin-${num}`, num, digest: 'a'.repeat(64), viewport: 'desktop', theme: 'dark', kind: 'pin', x: 10, y: 10,
  w: 0, h: 0, note: `Note ${num}`, anchor: '', control: '', status: 'open', replies: [] });

export async function fire(timers) {
  timers.splice(0).forEach((fn) => fn());
  await new Promise((done) => setImmediate(done));
}

// Hold tab A's first PUT answer until its poll sees tab B's save and A clicks Undo.
// Return each later accepted list as [number, status, reply count] per pin.
export async function undoInFlight(mkWin, edit, tabB, then) {
  const MK = mkWin.PLAN_MOCKUP;
  const dr = {}, mkRead = (list) => MK.listRead([{ id: 'p1', pins: list }], MK.mark())[0];
  const st = MK.stateOf(dr, mkRead([pin(1), pin(2)])), host = { list: [pin(1), pin(2)], timers: [], took: [] };
  let answer;
  const api = { plan: { id: 'p1' }, repo: 'r', paint() {}, read: () => Promise.resolve({ list: [mkRead(host.list)] }) };
  Object.assign(mkWin, { setTimeout: (fn) => host.timers.push(fn), fetch: (url, o) => {
    const b = JSON.parse(o.body);
    if (JSON.stringify(b.base) !== JSON.stringify(host.list)) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('changed') });
    host.list = b.pins;
    if (answer === undefined) return new Promise((done) => { answer = () => done({ ok: true, status: 200 }); });
    host.took.push(b.pins);
    return Promise.resolve({ ok: true, status: 200 });
  } });
  try {
    edit(st, api);
    await fire(host.timers);  // the PUT is sent and stored; no answer yet
    host.list = tabB(host.list);
    MK.stateOf(dr, mkRead(host.list));              // tab A's poll sees tab B's save
    MK.undo(st, api);
    then?.(st, api);
    await fire(host.timers);
    answer();
    await new Promise((done) => setImmediate(done));
    await fire(host.timers);
    return host.took.map((l) => l.map((p) => [p.num, p.status, p.replies.length]));
  } finally { delete mkWin.setTimeout; delete mkWin.fetch; }
}

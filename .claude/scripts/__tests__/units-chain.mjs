// SPDX-License-Identifier: Apache-2.0
// The page half of dashboard-handlers-units.test.py. Each line goes to the in-process Board handler.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { JSDOM } from 'jsdom';
import { read, settle } from './dashboard-view.helpers.mjs';

const input = createInterface({ input: process.stdin });
const replies = input[Symbol.asyncIterator]();
async function request(url, body = null) {
  console.log(JSON.stringify([url, body]));
  return JSON.parse((await replies.next()).value);
}
const w = new JSDOM(await request('/units'), { url: 'https://example.com/units', runScripts: 'outside-only' }).window;
try {
  const doc = w.document, $ = s => doc.querySelector(s);
  let feed, pending;
  const posts = [];
  w.EventSource = class extends w.EventTarget {
    constructor(url) { super(); this.url = url; feed = this; }
  };
  w.fetch = (url, options) => {
    const body = options && JSON.parse(options.body);
    if (body) posts.push([url, body.action, body.args]);
    pending = request(url, body).then(text => ({ ok: true, json: () => JSON.parse(text) }));
    return pending;
  };
  for (const script of doc.scripts) {
    const file = script.getAttribute('src').slice(1);
    if (file !== 'data.js') w.eval(read(file));
  }
  await pending;
  await settle();
  const frames = (await request(feed.url)).trim().split('\n\n');
  function deliver(frame) {
    const [event, data] = frame.split('\n');
    feed.dispatchEvent(new w.MessageEvent(event.slice(7), { data: data.slice(6) }));
  }
  deliver(frames.shift());
  $('#dock-details').click();
  assert.match($('#machine').textContent, /fm-side.*listening.*conveyor watcher · up.*limit watcher · down/);
  const counts = () => [$('#kpi-ribbon .v').textContent, $('[data-tab=belt] .cnt').textContent];
  assert.deepEqual(counts(), ['0', '0']);
  assert.match($('#pause').textContent, /Resume/);
  frames.forEach(deliver);
  assert.deepEqual(counts(), ['2', '2']);
  assert.match($('.top-metric').textContent, /6\.00\/h/);
  assert.match($('#pause').textContent, /Pause/);
  assert.match($('main').textContent, /Next input.*Fast.*7 ahead/);
  assert.equal($('label.mx-row').querySelectorAll('.st-bar').length, 6);
  $('label.mx-row').click();
  assert.match($('.mx-detail').textContent, /inputs.js/);
  const tab = name => $('[data-tab=' + name + ']').click();
  tab('belt');
  assert.match($('main').textContent, /inputs.js/);
  assert.deepEqual([$('main progress').value, $('main progress').max], [3, 8]);
  tab('landed');
  assert.match($('main').textContent, /Saved input/);

  async function click(label) {
    const el = [...doc.querySelectorAll('main button, main a, dialog button')].find(b => b.textContent === label);
    assert.ok(el, label);
    el.click();
    await pending;
    await settle();
  }
  tab('actions');
  await click('Pause all projects a');
  doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'u' }));
  await pending;
  await settle();
  assert.deepEqual(posts.splice(0), [['/machine', 'pause', undefined], ['/machine', 'resume', undefined]]);
  tab('needs');
  const shots = [...doc.querySelectorAll('.shots img')];
  assert.equal(shots.length, 2);
  for (const [i, img] of shots.entries()) {
    // jsdom does not load images. Send the actual src to /shot and check which file came back.
    assert.ok(img.closest('button').textContent.startsWith(['Before', 'After'][i]));
    assert.equal(await request(img.getAttribute('src')), 'ba'[i].repeat(40) + '.png');
  }
  await click('changed: ct-shell.css:184');
  assert.match($('.drawer-body').textContent, /saved source/);
  await click('Close');
  await click('log: c20261209T120000-sample-3354.test');
  assert.match($('.drawer-body').textContent, /debug output/);
  await click('Close');
  await click('Approve a');
  assert.equal(posts.length, 0);
  await click('Approve a');
  assert.deepEqual(posts, [['/control', 'approve', ['3359']]]);
} finally {
  input.close();
  w.close();
}

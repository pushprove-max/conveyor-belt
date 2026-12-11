// SPDX-License-Identifier: Apache-2.0
// mockup-run.mjs [<label>...]: the child process of mockup-diff.mjs's ran(). It reads a mockup's HTML on stdin, runs its scripts in
// jsdom with no resource loaded (no <script src>, style, frame or image is asked of disk or network), clicks each
// label in order (click(), the --mockup-click labels), and prints the mockup's items() as JSON once it loaded and drew
// its next frame. A click click() refuses exits CLICK_EXIT with its message on stderr. A stored mockup is untrusted HTML: ran() starts
// this file under node's permission model (no file write, no child process, no worker, reads of this file, the
// code it imports and the folders of jsdom and its dependencies alone, and a SIGKILL at the timeout) with an empty environment, so its code reaches no other file.
import { items, jsdom, frame, click, CLICK_EXIT } from './mockup-diff.mjs';

const chunks = [];
for await (const c of process.stdin) chunks.push(c);
const { JSDOM, VirtualConsole } = jsdom();
// An address of the .invalid name, never asked of the network: with none (about:blank) the page has an opaque origin,
// and a mockup that reads localStorage would throw there and draw nothing.
const dom = new JSDOM(Buffer.concat(chunks).toString('utf8'), {
  url: 'http://mockup.invalid/', runScripts: 'dangerously', pretendToBeVisual: true, virtualConsole: new VirtualConsole(),
});
const w = dom.window;
if (w.document.readyState !== 'complete') await new Promise((res) => w.addEventListener('load', res));
// The draw's own promises and the next frame run before the mockup is read, as load() waits for a page.
await frame(w);
try { await click(w, process.argv.slice(2), '--mockup-click', 'the mockup'); } catch (e) {
  process.stderr.write(`${e.message}\n`, () => process.exit(CLICK_EXIT));
  await new Promise(() => {});
}
const out = JSON.stringify(items(w.document));
// The exit waits for the write: a mockup's timers would keep the process up.
process.stdout.write(`${out}\n`, () => process.exit(0));

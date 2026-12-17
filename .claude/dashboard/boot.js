// SPDX-License-Identifier: Apache-2.0
// Loads the parts of app.js (DASH_APP.parts), then those of the panel files (DASH_PARTS), then one file per panel
// (DASH_PANELS), the last two listed in panels/index.js, in their order; then starts the page. Over HTTP/HTTPS the
// server serves ordered bundles (bundle/styles.css, bundle/core.js, bundle/panels.js) that mark each executed file in
// window.__DASH_LOADED; boot.js skips already-loaded files and starts at once, or falls back to loading only the
// missing individual files on bundle error without double-execution. On file:// and in jsdom tests it loads individual
// files directly. A panel file or a part of one that fails to load does not hold the others: its panel says so in its
// own place. A part of app.js (or an initial script) that fails to load leaves the page without code it needs, so the
// page does not start: it says to reload, with a Reload button.
(function () {
  'use strict';
  const list = (x) => (Array.isArray(x) ? x : []);
  const loaded = (window.__DASH_LOADED && typeof window.__DASH_LOADED === 'object') ? window.__DASH_LOADED : Object.create(null);
  window.__DASH_LOADED = loaded;
  const isHttp = window.location.protocol === 'http:' || window.location.protocol === 'https:';
  // The page's own alert (#banner, index.html), shown and moved where the panels go.
  const reload = () => {
    const box = document.getElementById('banner') || Object.assign(document.createElement('p'), { className: 'banner' }), btn = document.createElement('button');
    box.setAttribute('role', 'alert');
    box.hidden = false;
    btn.type = 'button';
    btn.className = 'btn';
    btn.textContent = 'Reload';
    btn.addEventListener('click', () => window.location.reload());
    box.replaceChildren('The page could not load all of its files. ', btn);
    const grid = document.getElementById('grid');
    if (grid) { grid.replaceChildren(box); grid.setAttribute('aria-busy', 'false'); } else document.body.prepend(box);
  };
  if (isHttp) {
    const cssBundle = document.querySelector('link[rel="stylesheet"][data-fallback]');
    if (cssBundle && !cssBundle.sheet) {
      cssBundle.getAttribute('data-fallback').split(',').filter(Boolean).forEach((href) => {
        const l = document.createElement('link');
        l.rel = 'stylesheet';
        l.href = href;
        cssBundle.parentNode.insertBefore(l, cssBundle);
      });
      cssBundle.remove();
    }
  }
  const loadScripts = (files, required, onDone) => {
    let left = files.length, lost = false;
    const done = () => { left -= 1; if (left <= 0) onDone(lost); };
    files.forEach((src) => {
      const s = document.createElement('script');
      s.src = src;
      s.async = false;
      s.addEventListener('load', () => { loaded[src] = true; done(); });
      s.addEventListener('error', () => { if (required(src)) lost = true; done(); });
      document.head.append(s);
    });
  };
  const startRest = () => {
    if (!window.DASH_APP) { reload(); return; }
    const ids = list(window.DASH_PANELS);
    const appParts = list(window.DASH_APP.parts);
    const appSet = new Set(appParts);
    const files = appParts.concat(list(window.DASH_PARTS), ids.map((id) => `panels/${id}.js`)).filter((src) => !loaded[src]);
    if (!files.length) { window.DASH_APP.start(); return; }
    loadScripts(files, (src) => appSet.has(src), (lost) => { if (lost) reload(); else window.DASH_APP.start(); });
  };
  const cur = (document.currentScript && document.currentScript.hasAttribute('data-init') ? document.currentScript : null)
    || document.querySelector('script[data-bundles][data-init]');
  const initFiles = cur ? cur.getAttribute('data-init').split(',').filter((src) => src && !loaded[src]) : [];
  if (initFiles.length) {
    loadScripts(initFiles, () => true, (lost) => { if (lost) reload(); else startRest(); });
  } else {
    startRest();
  }
}());

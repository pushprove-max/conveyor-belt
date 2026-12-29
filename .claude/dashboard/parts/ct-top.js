// SPDX-License-Identifier: Apache-2.0
// Header height, tab scrolling and project picker placement for ct-shell.js.
(() => {
  'use strict';
  const byId = (id) => document.getElementById(id);
  const CT = window.CT_SHELL;
  let setAttr, navAt = null, navSet = null;
  function fade(nav) {
    const { left, right } = CT.navOverflow(nav.scrollLeft, nav.clientWidth, nav.scrollWidth);
    setAttr(nav, 'data-fade', left && right ? 'both' : left ? 'left' : right ? 'right' : null);
  }
  function center(nav, on) {
    nav.scrollLeft = CT.navLeft(nav.getBoundingClientRect(), on.getBoundingClientRect(), nav.scrollLeft);
  }
  // A new destination recenters the strip. Otherwise keep a scroll the reader made.
  function navFit(dest, isNarrow) {
    const nav = byId('top-nav'), on = byId(`nav-${dest}`);
    if (on && (isNarrow || nav.scrollWidth > nav.clientWidth + 1) && (navAt !== dest || nav.scrollLeft === navSet)) {
      navAt = dest;
      center(nav, on);
      navSet = nav.scrollLeft;
    }
    fade(nav);
  }
  let tabAt, tabSet;
  function fitTabs(previousLeft) {
    const tabs = document.querySelector('#subribbon .sub-tabs');
    if (!tabs) return;
    const on = tabs.querySelector('.active');
    const page = document.documentElement.dataset.ctDest + '/' + on?.dataset.sub;
    // A count update replaces the row. Keep a swipe even when it went all the way back to zero.
    if (previousLeft !== undefined && page === tabAt && previousLeft !== tabSet) {
      tabs.scrollLeft = previousLeft;
    } else {
      if (on && tabs.scrollWidth > tabs.clientWidth) center(tabs, on);
      tabSet = tabs.scrollLeft;
    }
    tabAt = page;
    fade(tabs);
  }
  function place(narrow) {
    const b = byId('pill-scope'), pulse = byId('pill-pulse'), strip = byId('kpi-strip');
    if (narrow(380)) {
      if (b.parentNode !== strip) strip.append(b);
    } else if (b.nextElementSibling !== pulse) pulse.before(b);
  }
  function start(attr) {
    setAttr = attr;
    const bar = document.querySelector('.topbar');
    const measure = () => {
      document.documentElement.style.setProperty('--ct-top-h', `${bar.getBoundingClientRect().height}px`);
    };
    measure();
    if (typeof window.ResizeObserver === 'function') new window.ResizeObserver(measure).observe(bar);
    else window.addEventListener('resize', measure);
    const nav = byId('top-nav');
    nav.addEventListener('scroll', () => fade(nav), { passive: true });
    byId('subribbon').addEventListener('scroll', (e) => fade(e.target), { capture: true, passive: true });
  }
  window.CT_TOP = { place, start, navFit, fitTabs };
})();

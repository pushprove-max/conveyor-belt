// SPDX-License-Identifier: Apache-2.0
// actions.py runs this function in the page. It returns false only when no scroll can bring one of `inputs` under
// the point (x, y): neither the input's own box nor a scroll container that moves it holds the point.
function nativeReach(x, y, ...inputs) {
  // True when `position: fixed` descendants move with this element and not with the window.
  const holdsFixed = (el, style) => {
    const announced = style.willChange.split(',').map((name) => name.trim().replace(/^-webkit-/, ''));
    const has = (name) => !['', 'none', 'flat'].includes(style.getPropertyValue(name)) || announced.includes(name);
    if (style.display === 'contents') return false;
    if (el !== document.documentElement && ['filter', 'backdrop-filter'].some(has)) return true;
    if (style.display === 'inline') return false;
    return ['transform', 'translate', 'rotate', 'scale', 'perspective', 'offset-path', 'transform-style'].some(has)
      || announced.includes('contain') || /layout|paint|strict|content/.test(style.contain)
      || /auto|hidden/.test(style.contentVisibility);
  };
  const overflows = (el) => el.scrollHeight > el.clientHeight || el.scrollWidth > el.clientWidth;
  const clips = (value) => value !== 'visible' && value !== 'clip';
  // Chromium's hit test takes whole pixels: the point is the pixel from (x, y) to (x + 1, y + 1), and a box that
  // covers a part of it can be hit. A box that ends where the pixel starts covers none of it.
  const holdsPoint = (el) => {
    const box = el.getBoundingClientRect();
    return box.left < x + 1 && box.right > x && box.top < y + 1 && box.bottom > y;
  };
  const parentOf = (el) => {
    const up = el.assignedSlot || el.parentNode;
    if (!up || up.nodeType === Node.DOCUMENT_NODE) return null;
    return up.nodeType === Node.DOCUMENT_FRAGMENT_NODE ? up.host : up;
  };
  const canReach = (input) => {
    if (holdsPoint(input)) return true;
    let fixed = getComputedStyle(input).position === 'fixed';
    for (let el = parentOf(input); el; el = parentOf(el)) {
      const style = getComputedStyle(el);
      if (fixed && holdsFixed(el, style)) fixed = false;
      const scrolls = (clips(style.overflowX) || clips(style.overflowY)) && overflows(el);
      if (!fixed && scrolls && holdsPoint(el)) return true;
      if (style.position === 'fixed') fixed = true;
    }
    return !fixed && overflows(document.scrollingElement || document.documentElement);
  };
  return inputs.some(canReach);
}

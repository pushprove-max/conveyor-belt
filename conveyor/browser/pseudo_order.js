// SPDX-License-Identifier: Apache-2.0
// actions.py runs this function in the page on a pseudo-element's owner element. It returns true when
// that pseudo-element paints after (above) target in CSS painting order, or false when target paints above it.
function pseudoAbove(pseudo, target, pseudoStyle) {
  const owner = this;
  const doc = owner && owner.ownerDocument;
  const win = doc && doc.defaultView;
  if (!win || !target) return null;

  const wrapStyle = (raw) => {
    const get = (name) => raw[name] || '';
    return {
      getPropertyValue: get,
      position: get('position'),
      zIndex: get('z-index'),
      opacity: get('opacity'),
      isolation: get('isolation'),
      mixBlendMode: get('mix-blend-mode'),
      transformStyle: get('transform-style'),
      contain: get('contain'),
      willChange: get('will-change'),
      float: get('float'),
      display: get('display'),
    };
  };
  const styleOf = (el, p) => (el === owner && p === pseudo && pseudoStyle
    ? wrapStyle(pseudoStyle)
    : win.getComputedStyle(el, p || null));
  const isTopLayer = (el) => {
    if (el === doc.fullscreenElement) return true;
    if (typeof el.matches !== 'function') return false;
    if (el.tagName === 'DIALOG' && el.open && el.matches(':modal')) return true;
    if (el.hasAttribute && el.hasAttribute('popover') && el.matches(':popover-open')) return true;
    return false;
  };
  const topLayerHost = (el) => {
    let top = null;
    for (let cur = el; cur; cur = parentOf(cur)) {
      if (isTopLayer(cur)) top = cur;
    }
    return top;
  };

  const isScrollButton = (p) => Boolean(p) && (p === '::scroll-button' || p.startsWith('::scroll-button('));
  const isSiblingPseudo = (p) => isScrollButton(p) || p === '::scroll-marker-group';
  const isBeforeOwner = (p) => (
    p === '::before'
    || isScrollButton(p)
    || (p === '::scroll-marker-group' && styleOf(owner, null).getPropertyValue('scroll-marker-group') === 'before')
  );

  if (pseudo === '::backdrop') {
    if (owner === target || owner.contains(target)) return false;
    return true;
  }
  const ownerTop = topLayerHost(isSiblingPseudo(pseudo) ? parentOf(owner) : owner);
  const targetTop = topLayerHost(target);
  if (ownerTop !== targetTop) {
    if (ownerTop && !targetTop) return true;
    if (!ownerTop && targetTop) return false;
  }

  const hasProp = (st, name) => !['', 'none', 'flat'].includes(st.getPropertyValue(name));
  const isPositioned = (st) => Boolean(st.position && st.position !== 'static');
  const zNum = (st) => {
    const z = st.zIndex;
    if (!z || z === 'auto') return null;
    const n = Number(z);
    return Number.isFinite(n) ? n : null;
  };
  const isFlexOrGrid = (st) => Boolean(st && /flex|grid/.test(st.display || ''));
  const participatesZ = (st, parentSt) => zNum(st) !== null && (isPositioned(st) || isFlexOrGrid(parentSt));
  const hasScProps = (st) => {
    const op = parseFloat(st.opacity);
    if (Number.isFinite(op) && op < 1) return true;
    if (st.isolation === 'isolate') return true;
    if (st.mixBlendMode && st.mixBlendMode !== 'normal') return true;
    if (st.transformStyle === 'preserve-3d') return true;
    if (/layout|paint|strict|content/.test(st.contain || '')) return true;
    const wc = (st.willChange || '').split(',').map((s) => s.trim().replace(/^-webkit-/, ''));
    const props = [
      'transform', 'translate', 'rotate', 'scale', 'perspective',
      'filter', 'backdrop-filter', 'clip-path', 'mask', 'offset-path',
    ];
    if (props.some((p) => hasProp(st, p) || wc.includes(p))) return true;
    return ['opacity', 'isolation', 'mix-blend-mode', 'transform-style', 'contain', 'position', 'z-index']
      .some((p) => wc.includes(p));
  };
  const isStackingContext = (el, st, parentSt) => (
    el === doc.documentElement
    || st.position === 'fixed'
    || st.position === 'sticky'
    || participatesZ(st, parentSt)
    || hasScProps(st)
  );
  // CSS 2.2 Appendix E layers: 0 negative z, 1 block, 2 float, 3 inline, 4 positioned auto/0 or sc, 5 positive z.
  const tierOf = (st, createsSc, pz) => {
    const z = zNum(st);
    if (pz && z < 0) return [0, z];
    if (pz && z > 0) return [5, z];
    if (isPositioned(st) || createsSc) return [4, 0];
    if (st.float && st.float !== 'none') return [2, 0];
    if (st.display && st.display.startsWith('inline')) return [3, 0];
    return [1, 0];
  };
  const layoutParent = (el, p) => {
    let up = (p && !isSiblingPseudo(p)) ? el : parentOf(el);
    // display: contents generates no box, so its children attach to the nearest ancestor box.
    while (up && styleOf(up, null).display === 'contents') up = parentOf(up);
    return up;
  };
  const buildChain = (el, p) => {
    const chain = [];
    let cur = el;
    let curPseudo = p;
    let needZOnly = false;
    while (cur) {
      const st = styleOf(cur, curPseudo);
      const parent = layoutParent(cur, curPseudo);
      const parentSt = parent ? styleOf(parent, null) : null;
      const pz = participatesZ(st, parentSt);
      const sc = curPseudo
        ? (pz || hasScProps(st) || st.position === 'fixed' || st.position === 'sticky')
        : isStackingContext(cur, st, parentSt);
      const tier = tierOf(st, sc, pz);
      if (curPseudo || (cur === el && !p)) {
        chain.push({ el: cur, pseudo: curPseudo, tier });
        needZOnly = pz;
      } else if (sc || (!needZOnly && isPositioned(st))) {
        chain.push({ el: cur, pseudo: null, tier });
        if (pz || (sc && cur !== doc.documentElement)) needZOnly = pz;
      }
      cur = parent;
      curPseudo = null;
    }
    chain.reverse();
    return chain;
  };
  const layoutPath = (el, p) => {
    const path = [];
    let cur = el;
    let curPseudo = p;
    while (cur) {
      path.push({ el: cur, pseudo: curPseudo });
      cur = layoutParent(cur, curPseudo);
      curPseudo = null;
    }
    path.reverse();
    return path;
  };
  const orderOf = (node) => {
    const st = styleOf(node.el, node.pseudo);
    // Out-of-flow children ignore CSS order and paint at ordinal 0.
    if (st.position === 'absolute' || st.position === 'fixed') return 0;
    const n = Number(st.getPropertyValue('order'));
    return Number.isFinite(n) ? n : 0;
  };
  const compareOrder = (elA, pA, elB, pB) => {
    const pathA = layoutPath(elA, pA);
    const pathB = layoutPath(elB, pB);
    const limit = Math.min(pathA.length, pathB.length);
    let i = 0;
    while (i < limit && pathA[i].el === pathB[i].el && pathA[i].pseudo === pathB[i].pseudo) i++;
    if (i === 0 || i >= limit) return 0;
    if (!isFlexOrGrid(styleOf(pathA[i - 1].el, pathA[i - 1].pseudo))) return 0;
    return orderOf(pathA[i]) - orderOf(pathB[i]);
  };
  const pseudoRank = (p) => {
    if (isScrollButton(p)) return 0;
    if (p === '::before') return 1;
    if (!p) return 2;
    if (p === '::after') return 3;
    if (p === '::scroll-marker-group') return isBeforeOwner(p) ? 0 : 4;
    return 4;
  };
  const compareTree = (elA, pA, elB, pB) => {
    const ord = compareOrder(elA, pA, elB, pB);
    if (ord !== 0) return ord;
    if (elA === elB) return pseudoRank(pA) - pseudoRank(pB);
    const pos = elA.compareDocumentPosition(elB);
    if (pos & Node.DOCUMENT_POSITION_CONTAINED_BY) return (pA && !isBeforeOwner(pA)) ? 1 : -1;
    if (pos & Node.DOCUMENT_POSITION_CONTAINS) return (pB && !isBeforeOwner(pB)) ? -1 : 1;
    if (pos & Node.DOCUMENT_POSITION_FOLLOWING) return -1;
    if (pos & Node.DOCUMENT_POSITION_PRECEDING) return 1;
    return 0;
  };

  const chainA = buildChain(owner, pseudo);
  const chainB = buildChain(target, null);
  const limit = Math.min(chainA.length, chainB.length);
  for (let i = 0; i < limit; i++) {
    const a = chainA[i];
    const b = chainB[i];
    if (a.el === b.el && a.pseudo === b.pseudo) continue;
    if (a.tier[0] !== b.tier[0]) return a.tier[0] > b.tier[0];
    if (a.tier[1] !== b.tier[1]) return a.tier[1] > b.tier[1];
    const cmp = compareTree(a.el, a.pseudo, b.el, b.pseudo);
    if (cmp !== 0) return cmp > 0;
  }
  if (chainA.length > chainB.length) return chainA[chainB.length].tier[0] > 0;
  if (chainB.length > chainA.length) return chainB[chainA.length].tier[0] === 0;
  return false;
}

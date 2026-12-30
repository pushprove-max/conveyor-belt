// SPDX-License-Identifier: Apache-2.0
// Image gallery zoom/pan and diagram lightbox controller for the /terminal Chat overlay.
(() => {
  'use strict';

  function createChatLightbox({ els, actions }) {
    let lightboxOpener = null;
    let unmountLightboxDiagram = null;
    let lbItems = [];
    let lbIndex = 0;
    let lbZoomed = false;
    let lbScale = 1;
    let pinchStartDist = 0;
    let pinchStartScale = 1;
    let panDrag = null;
    let suppressLbClick = false;
    let endPan = null;
    let onPointerCancel = null;

    function resetLightboxZoom() {
      lbZoomed = false;
      lbScale = 1;
      pinchStartDist = 0;
      panDrag = null;
      suppressLbClick = false;
      if (els.chatLightboxImg) {
        els.chatLightboxImg.classList.remove('is-actual');
        els.chatLightboxImg.style.transform = '';
      }
      if (els.chatLightboxBody) {
        els.chatLightboxBody.classList.remove('is-zoomed');
      }
    }

    function renderLightboxItem() {
      if (!els.chatLightboxImg || !lbItems.length) return;
      const item = lbItems[lbIndex] || lbItems[0];
      resetLightboxZoom();
      els.chatLightboxImg.src = item.src;
      els.chatLightboxImg.alt = item.alt || '';
      if (els.chatLightboxCaption) els.chatLightboxCaption.textContent = item.alt || '';
      const multi = lbItems.length > 1;
      if (els.chatLightboxPrev) els.chatLightboxPrev.hidden = !multi;
      if (els.chatLightboxNext) els.chatLightboxNext.hidden = !multi;
      if (els.chatLightboxCount) {
        els.chatLightboxCount.hidden = !multi;
        els.chatLightboxCount.textContent = multi ? `${lbIndex + 1} / ${lbItems.length}` : '';
      }
    }

    function stepLightbox(delta) {
      if (lbItems.length <= 1) return false;
      lbIndex = (lbIndex + delta + lbItems.length) % lbItems.length;
      renderLightboxItem();
      return true;
    }

    function openLightbox({ kind, source, src, alt, opener, items, index }) {
      if (!els.chatLightbox || !els.chatLightboxImg) return;
      if (unmountLightboxDiagram) {
        unmountLightboxDiagram();
        unmountLightboxDiagram = null;
      }
      lightboxOpener = opener || document.activeElement;
      if (kind === 'diagram' && els.chatLightboxDiagram && window.DASH_TERM_CHAT_DRAW) {
        resetLightboxZoom();
        lbItems = [];
        lbIndex = 0;
        els.chatLightboxImg.hidden = true;
        els.chatLightboxImg.removeAttribute('src');
        els.chatLightboxImg.alt = '';
        if (els.chatLightboxCaption) els.chatLightboxCaption.textContent = alt || 'Diagram';
        if (els.chatLightboxPrev) els.chatLightboxPrev.hidden = true;
        if (els.chatLightboxNext) els.chatLightboxNext.hidden = true;
        if (els.chatLightboxCount) els.chatLightboxCount.hidden = true;
        unmountLightboxDiagram = window.DASH_TERM_CHAT_DRAW.mountLightboxDiagram(els.chatLightboxDiagram, source);
        els.chatLightbox.hidden = false;
        if (els.chatLightboxClose && typeof actions.focusQuiet === 'function') {
          actions.focusQuiet(els.chatLightboxClose);
        }
        return;
      }
      if (els.chatLightboxDiagram) els.chatLightboxDiagram.hidden = true;
      els.chatLightboxImg.hidden = false;
      lbItems = Array.isArray(items) && items.length
        ? items.filter((it) => it && typeof it.src === 'string' && it.src)
        : [{ src, alt: alt || '' }];
      lbIndex = Number.isInteger(index) && index >= 0 && index < lbItems.length ? index : 0;
      renderLightboxItem();
      els.chatLightbox.hidden = false;
      if (els.chatLightboxClose && typeof actions.focusQuiet === 'function') {
        actions.focusQuiet(els.chatLightboxClose);
      }
    }

    function closeLightbox(restoreFocus) {
      if (!els.chatLightbox || els.chatLightbox.hidden) return false;
      if (unmountLightboxDiagram) {
        unmountLightboxDiagram();
        unmountLightboxDiagram = null;
      }
      els.chatLightbox.hidden = true;
      resetLightboxZoom();
      lbItems = [];
      lbIndex = 0;
      if (els.chatLightboxImg) {
        els.chatLightboxImg.hidden = false;
        els.chatLightboxImg.removeAttribute('src');
        els.chatLightboxImg.alt = '';
      }
      if (els.chatLightboxPrev) els.chatLightboxPrev.hidden = true;
      if (els.chatLightboxNext) els.chatLightboxNext.hidden = true;
      if (els.chatLightboxCount) els.chatLightboxCount.hidden = true;
      const opener = lightboxOpener;
      lightboxOpener = null;
      if (restoreFocus && opener && opener.isConnected && typeof actions.focusQuiet === 'function') {
        actions.focusQuiet(opener);
      }
      return true;
    }

    if (els.chatLightboxClose) {
      els.chatLightboxClose.addEventListener('click', () => closeLightbox(true));
    }
    if (els.chatLightboxPrev) {
      els.chatLightboxPrev.addEventListener('click', () => stepLightbox(-1));
    }
    if (els.chatLightboxNext) {
      els.chatLightboxNext.addEventListener('click', () => stepLightbox(1));
    }
    if (els.chatLightboxImg) {
      els.chatLightboxImg.draggable = false;
      els.chatLightboxImg.addEventListener('click', (ev) => {
        ev.stopPropagation();
        if (suppressLbClick) { suppressLbClick = false; return; }
        lbZoomed = !lbZoomed;
        lbScale = 1;
        els.chatLightboxImg.style.transform = '';
        els.chatLightboxImg.classList.toggle('is-actual', lbZoomed);
        if (els.chatLightboxBody) els.chatLightboxBody.classList.toggle('is-zoomed', lbZoomed);
      });
    }
    if (els.chatLightboxBody) {
      const touchDist = (t) => Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY);
      els.chatLightboxBody.addEventListener('touchstart', (ev) => {
        if (ev.touches && ev.touches.length === 2) {
          pinchStartDist = touchDist(ev.touches);
          pinchStartScale = lbScale;
        }
      }, { passive: true });
      els.chatLightboxBody.addEventListener('touchmove', (ev) => {
        if (ev.touches && ev.touches.length === 2 && pinchStartDist > 0 && els.chatLightboxImg) {
          ev.preventDefault();
          const next = Math.max(1, Math.min(5, pinchStartScale * (touchDist(ev.touches) / pinchStartDist)));
          lbScale = next;
          els.chatLightboxImg.style.transform = next > 1 ? `scale(${next.toFixed(3)})` : '';
          els.chatLightboxBody.classList.toggle('is-zoomed', next > 1 || lbZoomed);
        }
      }, { passive: false });
      els.chatLightboxBody.addEventListener('touchend', (ev) => {
        if (!ev.touches || ev.touches.length < 2) pinchStartDist = 0;
      }, { passive: true });
      els.chatLightboxBody.addEventListener('pointerdown', (ev) => {
        suppressLbClick = false;
        if (!lbZoomed || ev.button !== 0) return;
        panDrag = { x: ev.clientX, y: ev.clientY, sl: els.chatLightboxBody.scrollLeft, st: els.chatLightboxBody.scrollTop, moved: false };
      });
      els.chatLightboxBody.addEventListener('pointermove', (ev) => {
        if (!panDrag) return;
        const dx = ev.clientX - panDrag.x;
        const dy = ev.clientY - panDrag.y;
        if (Math.abs(dx) > 3 || Math.abs(dy) > 3) panDrag.moved = true;
        els.chatLightboxBody.scrollLeft = panDrag.sl - dx;
        els.chatLightboxBody.scrollTop = panDrag.st - dy;
      });
      endPan = () => {
        if (!panDrag) return;
        suppressLbClick = panDrag.moved;
        panDrag = null;
      };
      onPointerCancel = () => { panDrag = null; suppressLbClick = false; };
      document.addEventListener('pointerup', endPan);
      document.addEventListener('pointercancel', onPointerCancel);
    }
    if (els.chatLightbox) {
      els.chatLightbox.addEventListener('click', (ev) => {
        if (ev.target === els.chatLightbox) closeLightbox(true);
      });
    }
    const onLightboxKeydown = (ev) => {
      if (!els.chatLightbox || els.chatLightbox.hidden) return;
      if (ev.key === 'ArrowLeft') {
        if (stepLightbox(-1)) { ev.preventDefault(); ev.stopPropagation(); }
      } else if (ev.key === 'ArrowRight') {
        if (stepLightbox(1)) { ev.preventDefault(); ev.stopPropagation(); }
      }
    };
    document.addEventListener('keydown', onLightboxKeydown);

    return {
      openLightbox,
      closeLightbox,
      cleanup: () => {
        document.removeEventListener('keydown', onLightboxKeydown);
        if (endPan) document.removeEventListener('pointerup', endPan);
        if (onPointerCancel) document.removeEventListener('pointercancel', onPointerCancel);
      },
    };
  }

  window.DASH_TERM_CHAT_LIGHTBOX = Object.freeze({
    createChatLightbox,
  });
})();

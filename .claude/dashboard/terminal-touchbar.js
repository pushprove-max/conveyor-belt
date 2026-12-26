// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';

  function renderTouchBar(ctx, enabled) {
    const { els, ui } = ctx;
    for (const btn of els.touchBar.querySelectorAll('.touch-key')) {
      btn.disabled = !enabled;
      if (btn.dataset.touchKey === 'Ctrl') {
        btn.classList.toggle('on', ui.ctrlArmed);
        btn.setAttribute('aria-pressed', String(ui.ctrlArmed));
      } else if (btn.dataset.touchKey === 'Keyboard') {
        btn.classList.toggle('on', ui.keyboardOpen);
        btn.setAttribute('aria-pressed', String(ui.keyboardOpen));
      }
    }
    window.DASH_TERM_UPLOAD.syncUpload(ctx);
  }

  window.DASH_TERM_TOUCHBAR = Object.freeze({ renderTouchBar });
})();

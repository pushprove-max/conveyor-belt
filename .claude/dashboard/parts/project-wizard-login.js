// SPDX-License-Identifier: Apache-2.0
// Saved and new logins for the Add project and empty repository flows.
(function () {
  'use strict';

  function savedField(tf, hEl, st, saved) {
    const opts = saved.map((ref) => [ref, ref]);
    if (!saved.includes(st.authRef)) opts.unshift(['', 'Choose a saved login']);
    const select = tf.selectInput(hEl, '', st, 'tracker-saved-login', opts, st.authRef, false, (v) => {
      st.authRef = v;
      st.draft.authRef = v;
    });
    return tf.makeField(hEl, 'Saved login', select);
  }

  function create({ W, ps, apiCall, render, fillText, hEl, mkBtn, currentName }) {
    async function load(st) {
      if (st.loading || st.logins || st.loginFailure) return;
      st.loading = true;
      try {
        const r = await apiCall('/api/projects/logins', { headers: { Accept: 'application/json' } });
        if (!r.ok || !Array.isArray(r.data?.logins)) throw new Error(r.data?.error || `Invalid login list (HTTP ${r.status})`);
        st.logins = r.data.logins;
      } catch (e) {
        st.loginFailure = `Could not load saved logins. ${e.message}`;
      }
      st.loading = false;
      if (W.tracker === st && (W.step === 2 || W.step === 4)) render();
    }

    function update(rootEl) {
      const line = rootEl.querySelector('[data-act="pw-login-message"]');
      if (!line) return;
      const msg = W.tracker.loginFailure || ps.loginError(W.tracker);
      line.hidden = !msg;
      line.replaceChildren();
      if (msg) fillText(line, msg);
    }

    function controls(tf, st) {
      const logins = ps.loginOptions(st, currentName());
      if (st.authMethod === 'env' && st.draft.authRef === undefined && logins.proposal) {
        st.authRef = logins.proposal;
        st.draft.authRef = st.authRef;
      }
      const box = tf.authControls(hEl, '', st, logins);
      if (st.draft.type === 'local') return box;
      if (st.authMethod === 'saved') box.append(savedField(tf, hEl, st, logins.saved));
      const line = hEl('p', 'tracker-banner tracker-banner-bad tracker-field-full');
      line.dataset.act = 'pw-login-message';
      line.setAttribute('role', 'alert');
      box.append(line);
      if (st.loginFailure) {
        box.append(mkBtn('Try again', 'btn-quiet', 'pw-login-retry', 'Reload saved logins', () => {
          st.loginFailure = '';
          render();
        }));
      }
      return box;
    }

    return { load, controls, update };
  }

  window.DASH_APP.part('project-wizard-login', () => ({ create }));
})();

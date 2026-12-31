// SPDX-License-Identifier: Apache-2.0
// Voice dictation tab for Account & Security (parts/ct-account.js): configures the 3 explicit engines
// (browser, local, endpoint) via GET/POST /api/voice/config with masked secret handling and admin-only editing,
// and mounts the shared live Test microphone box from parts/voice-mic.js.
// index.html loads parts/voice-mic.js and this file immediately before parts/ct-account.js.
(() => {
  'use strict';

  const MODE_BANNER = {
    browser: {
      tone: 'ok',
      head: 'Browser mode:',
      body: 'Uses browser SpeechRecognition directly with zero host install. No silent fallback to another engine.',
    },
    local: {
      tone: 'ok',
      head: 'Local mode:',
      body: 'Browser encodes 16 kHz mono WAV in memory (no ffmpeg needed) and posts to this Board host only. No silent cloud fallback.',
    },
    endpoint: {
      tone: 'info',
      head: 'Endpoint mode:',
      body: 'Browser encodes 16 kHz mono WAV in memory and posts to this Board host, which calls the configured HTTPS endpoint. No silent fallback to another engine.',
    },
  };

  function create(ctx) {
    const { st, app, OV, h, btn, card, labelled, field, draw, fbStart, fbApi } = ctx;
    const VM = () => window.VOICE_MIC;

    const vs = {
      loaded: false,
      busy: false,
      saving: false,
      err: '',
      actionErr: '',
      savedNote: '',
      cfg: null,
      draft: null,
      clearKey: false,
      seq: 0,
      testHandle: null,
    };

    function isAdmin() {
      return Boolean(st.me && st.me.role === 'admin');
    }

    function draftFromCfg(cfg) {
      return {
        engine: cfg.engine || 'browser',
        language: cfg.language || '',
        localCmd: cfg.localCmd || '',
        localModel: cfg.localModel || '',
        endpointUrl: cfg.endpointUrl || '',
        model: cfg.model || 'whisper-1',
        apiKeyRef: cfg.apiKeyRef || '',
        apiKey: '',
      };
    }

    function destroyTest() {
      if (vs.testHandle) {
        vs.testHandle.destroy();
        vs.testHandle = null;
      }
    }

    function reset() {
      destroyTest();
      vs.loaded = false;
      vs.busy = false;
      vs.saving = false;
      vs.err = '';
      vs.actionErr = '';
      vs.savedNote = '';
      vs.cfg = null;
      vs.draft = null;
      vs.clearKey = false;
      vs.seq += 1;
    }

    function load() {
      const api = VM();
      if (!api) {
        vs.loaded = true;
        vs.err = 'Voice module (parts/voice-mic.js) is not loaded.';
        draw();
        return Promise.resolve();
      }
      const opened = st.opened;
      const seq = ++vs.seq;
      vs.loaded = true;
      vs.busy = true;
      vs.err = '';
      vs.actionErr = '';
      draw();
      return api.getConfig(true).then((res) => {
        if (opened !== st.opened || seq !== vs.seq) return;
        vs.busy = false;
        if (!res.ok || !res.data || typeof res.data !== 'object') {
          vs.cfg = null;
          vs.draft = null;
          vs.err = res.error || `the server answered ${res.status}`;
        } else {
          vs.cfg = res.data;
          vs.draft = draftFromCfg(res.data);
          vs.clearKey = false;
        }
        draw();
      });
    }

    function hasUnsavedChanges() {
      if (!vs.cfg || !vs.draft) return false;
      const c = vs.cfg;
      const d = vs.draft;
      if (d.engine !== (c.engine || 'browser') || d.language !== (c.language || '')) return true;
      if (d.engine === 'local') {
        return d.localCmd !== (c.localCmd || '') || d.localModel !== (c.localModel || '');
      }
      if (d.engine === 'endpoint') {
        return d.endpointUrl !== (c.endpointUrl || '')
          || d.model !== (c.model || 'whisper-1')
          || d.apiKeyRef !== (c.apiKeyRef || '')
          || Boolean(d.apiKey)
          || vs.clearKey;
      }
      return false;
    }

    function buildPayload() {
      const d = vs.draft;
      const body = {
        engine: d.engine,
        language: d.language.trim(),
      };
      if (d.engine === 'local') {
        body.localCmd = d.localCmd.trim();
        body.localModel = d.localModel.trim();
      } else if (d.engine === 'endpoint') {
        body.endpointUrl = d.endpointUrl.trim();
        body.model = d.model.trim() || 'whisper-1';
        if (vs.clearKey) {
          body.apiKey = '';
          body.apiKeyRef = '';
        } else {
          body.apiKeyRef = d.apiKeyRef.trim();
          if (d.apiKey) body.apiKey = d.apiKey;
        }
      }
      return body;
    }

    function save(saveBtn) {
      if (!isAdmin() || !vs.draft) return Promise.resolve();
      const api = VM();
      if (!api) return Promise.resolve();
      const key = 'account:voice:save';
      const ctrl = fbStart(key, saveBtn, { running: 'Saving', done: 'Saved', keepDom: true, onRetry: () => save(null) });
      vs.saving = true;
      vs.actionErr = '';
      vs.savedNote = '';
      draw();
      const opened = st.opened;
      return api.saveConfig(buildPayload()).then((res) => {
        if (opened !== st.opened) { fbApi()?.clear(key); return; }
        vs.saving = false;
        if (!res.ok || !res.data) {
          const msg = res.error || `Could not save voice settings (${res.status}).`;
          vs.actionErr = msg;
          if (ctrl) ctrl.fail({ reason: msg });
          else OV.toast(msg, 'bad');
          draw();
          return;
        }
        vs.cfg = res.data;
        vs.draft = draftFromCfg(res.data);
        vs.clearKey = false;
        vs.savedNote = 'Voice settings saved.';
        if (ctrl) ctrl.ok({ detail: 'Voice settings saved.' });
        else OV.toast('Voice settings saved.');
        draw();
      });
    }

    function markDirty() {
      vs.savedNote = '';
      vs.actionErr = '';
      fbApi()?.clear('account:voice:save');
    }

    function languageSelect(admin) {
      const sel = h('select', 'field');
      sel.id = 'voice-language';
      sel.disabled = !admin;
      const api = VM();
      const langs = api ? api.rules.LANGUAGES : [['', 'Auto-detect']];
      const cur = vs.draft.language || '';
      const seen = new Set();
      langs.forEach(([val, text]) => {
        const o = h('option', null, text);
        o.value = val;
        o.selected = val === cur;
        seen.add(val);
        sel.append(o);
      });
      if (cur && !seen.has(cur)) {
        const custom = h('option', null, cur);
        custom.value = cur;
        custom.selected = true;
        sel.append(custom);
      }
      sel.addEventListener('change', () => {
        vs.draft.language = sel.value;
        markDirty();
      });
      return sel;
    }

    function engineButtons(admin) {
      const row = h('div', 'vm-engine-row');
      row.setAttribute('role', 'group');
      row.setAttribute('aria-label', 'Voice dictation engine');
      const api = VM();
      const engines = api ? api.rules.ENGINES : [];
      engines.forEach((eng) => {
        const active = vs.draft.engine === eng.id;
        const b = btn(eng.label, active ? 'btn-primary' : '', () => {
          if (!admin || vs.draft.engine === eng.id) return;
          vs.draft.engine = eng.id;
          markDirty();
          draw();
        });
        b.id = `voice-engine-${eng.id}`;
        b.dataset.voiceEngine = eng.id;
        b.setAttribute('aria-pressed', String(active));
        b.disabled = !admin;
        row.append(b);
      });
      return row;
    }

    function localFields(admin) {
      const box = h('div', 'vm-fields');
      const cmd = field('voice-local-cmd', 'text', 'off', 'whisper-cli, mlx_whisper, or faster-whisper');
      cmd.classList.add('ct-mono');
      cmd.value = vs.draft.localCmd;
      cmd.disabled = !admin;
      cmd.addEventListener('input', () => { vs.draft.localCmd = cmd.value; markDirty(); });

      const model = field('voice-local-model', 'text', 'off', 'ggml-base.en.bin (optional model path or name)');
      model.classList.add('ct-mono');
      model.value = vs.draft.localModel;
      model.disabled = !admin;
      model.addEventListener('input', () => { vs.draft.localModel = model.value; markDirty(); });

      if (vs.cfg && vs.cfg.localCmd && vs.cfg.localCmd === vs.draft.localCmd) {
        const chip = vs.cfg.localAvailable ? app.chip('CLI found', 'ok') : app.chip('CLI not found', 'bad');
        const status = h('div', 'ct-row-wrap');
        status.append(chip, h('span', 'ct-muted', vs.cfg.localAvailable ? 'Executable is ready on this host.' : 'Install or fix the path before saving.'));
        box.append(status);
      }
      box.append(labelled('Local CLI command', cmd), labelled('Local model (optional)', model));
      return box;
    }

    function endpointFields(admin) {
      const box = h('div', 'vm-fields');
      const url = field('voice-endpoint-url', 'url', 'off', 'https://api.openai.com/v1/audio/transcriptions');
      url.classList.add('ct-mono');
      url.value = vs.draft.endpointUrl;
      url.disabled = !admin;
      url.addEventListener('input', () => { vs.draft.endpointUrl = url.value; markDirty(); });

      const model = field('voice-endpoint-model', 'text', 'off', 'whisper-1');
      model.classList.add('ct-mono');
      model.value = vs.draft.model;
      model.disabled = !admin;
      model.addEventListener('input', () => { vs.draft.model = model.value; markDirty(); });

      const ref = field('voice-api-key-ref', 'text', 'off', 'OPENAI_API_KEY (optional env var name)');
      ref.classList.add('ct-mono');
      ref.value = vs.draft.apiKeyRef;
      ref.disabled = !admin || vs.clearKey;
      ref.addEventListener('input', () => {
        vs.draft.apiKeyRef = ref.value;
        if (ref.value.trim()) vs.clearKey = false;
        markDirty();
      });

      const hasKey = Boolean(vs.cfg && vs.cfg.hasApiKey);
      const masked = (vs.cfg && vs.cfg.apiKeyMasked) || '****';
      const keyInput = field(
        'voice-api-key',
        'password',
        'new-password',
        hasKey && !vs.clearKey ? `${masked} (saved — leave blank to keep)` : 'Paste API key (stored encrypted)',
      );
      keyInput.value = vs.draft.apiKey;
      keyInput.disabled = !admin || vs.clearKey;
      keyInput.setAttribute('aria-label', 'API key');
      keyInput.addEventListener('input', () => {
        vs.draft.apiKey = keyInput.value;
        if (keyInput.value) vs.clearKey = false;
        markDirty();
      });

      const keyRow = h('div', 'vm-key-row');
      keyRow.append(keyInput);
      if (admin && hasKey) {
        const clearBtn = btn(vs.clearKey ? 'Keep saved key' : 'Clear saved key', 'btn-sm btn-quiet', () => {
          vs.clearKey = !vs.clearKey;
          if (vs.clearKey) vs.draft.apiKey = '';
          markDirty();
          draw();
        });
        clearBtn.id = 'voice-key-clear';
        keyRow.append(clearBtn);
      }
      if (hasKey) {
        const keyNote = h('div', 'ct-row-wrap');
        keyNote.append(
          app.chip(vs.clearKey ? 'Will clear on save' : `Key saved (${masked})`, vs.clearKey ? 'warn' : 'ok'),
          vs.cfg.apiKeyRef ? h('span', 'ct-muted', `Reading from env var ${vs.cfg.apiKeyRef}.`) : null,
        );
        box.append(keyNote);
      }
      box.append(
        labelled('Endpoint URL', url),
        labelled('Model', model),
        labelled('API key env var (optional)', ref),
        labelled('API key (masked once saved)', keyRow),
      );
      return box;
    }

    function testBox() {
      const box = h('div', 'acc-pane');
      const head = h('div', 'ct-between');
      head.append(h('h3', 'acc-card-title', 'Test microphone'), app.chip(VM()?.rules.modeLabel(vs.cfg?.engine || 'browser') || 'Browser', 'info'));
      box.append(head);
      if (hasUnsavedChanges()) {
        box.append(h('p', 'acc-verdict warn', 'Unsaved changes: Test microphone runs the host’s saved engine. Click Save settings first to test your new selection.'));
      }
      const host = h('div', 'acc-pane');
      host.id = 'voice-test-box';
      destroyTest();
      const api = VM();
      if (api) {
        vs.testHandle = api.mountInline(host, {
          key: 'voice-settings-test',
          inputId: 'voice-test-output',
          targetName: 'voice-test',
          placeholder: 'Dictation test succeeded — text inserted cleanly at cursor.',
          getConfig: () => Promise.resolve({ ok: true, status: 200, data: vs.cfg, error: '' }),
        });
        const trigger = btn('Test microphone', 'btn-sm', () => {
          if (!vs.testHandle) return;
          if (vs.testHandle.session.state.phase === 'recording') vs.testHandle.session.stop();
          else vs.testHandle.session.start();
        });
        trigger.id = 'voice-test-btn';
        const row = h('div', 'ct-row-wrap');
        row.append(trigger, h('span', 'ct-muted', 'Uses the active engine directly with no silent fallback.'));
        box.append(row);
      }
      box.append(host);
      return card(null, box);
    }

    function pane() {
      if (vs.busy) return h('p', 'ct-muted', 'Reading voice settings…');
      if (vs.err) {
        const retry = btn('Retry', 'btn-sm', () => load());
        return card('Voice dictation', h('p', 'acc-verdict bad', `Voice settings could not be read: ${vs.err}`), retry);
      }
      if (!vs.cfg || !vs.draft) return h('p', 'ct-muted', 'Voice settings are not loaded yet.');

      const admin = isAdmin();
      const head = h('div', 'ct-between');
      head.append(h('h3', 'acc-card-title', 'Voice dictation'), app.chip('3 explicit engines', 'ok'));

      const bannerSpec = MODE_BANNER[vs.draft.engine] || MODE_BANNER.browser;
      const banner = h('div', `acc-verdict ${bannerSpec.tone}`);
      banner.append(h('strong', null, `${bannerSpec.head} `), bannerSpec.body);

      const fields = h('div', 'vm-fields');
      fields.append(labelled('Language', languageSelect(admin)));
      if (vs.draft.engine === 'local') fields.append(localFields(admin));
      if (vs.draft.engine === 'endpoint') fields.append(endpointFields(admin));

      const acts = h('div', 'ct-row-wrap');
      if (admin) {
        const saveBtn = btn('Save settings', 'btn-sm btn-primary', () => save(saveBtn));
        saveBtn.id = 'voice-save';
        saveBtn.dataset.focus = 'account:voice:save';
        saveBtn.disabled = vs.saving;
        acts.append(saveBtn);
      } else {
        acts.append(h('span', 'ct-muted', 'Only an admin can change host voice settings.'));
      }
      const reloadBtn = btn('Reload', 'btn-sm btn-quiet', () => load());
      reloadBtn.id = 'voice-reload';
      acts.append(reloadBtn);

      const settingsCard = card(
        null,
        head,
        engineButtons(admin),
        banner,
        fields,
        vs.actionErr ? h('p', 'acc-verdict bad', vs.actionErr) : null,
        vs.savedNote ? h('p', 'acc-verdict ok', vs.savedNote) : null,
        acts,
      );

      const wrap = h('div', 'acc-pane');
      const grid = h('div', 'vm-voice-grid');
      grid.append(settingsCard, testBox());
      wrap.append(grid);
      return wrap;
    }

    return { load, reset, pane, destroy: destroyTest };
  }

  window.CT_ACCOUNT_VOICE = { create };
})();

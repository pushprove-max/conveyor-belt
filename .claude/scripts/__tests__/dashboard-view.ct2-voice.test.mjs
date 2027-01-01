// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Account & Security → Voice (parts/ct-voice.js) and the shared mic control (parts/voice-mic.js).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { JSDOM } from 'jsdom';
import { v2 } from './dashboard-view.ct2-helpers.mjs';
import { cssAt, settle } from './dashboard-view.helpers.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const DASH = path.join(HERE, '..', '..', 'dashboard');
const readDash = (rel) => fs.readFileSync(path.join(DASH, rel), 'utf8');
const $ = (w, s) => w.document.querySelector(s);

function jsonReply(data, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: { get: (k) => (String(k).toLowerCase() === 'content-type' ? 'application/json' : '') },
    json: async () => data,
    text: async () => JSON.stringify(data),
  };
}

function makeAccountVoicePage({ me, cfg, onSave, onTranscribe }) {
  const calls = [];
  const w = v2({
    query: '?tab=overview',
    before: `window.__voiceCalls = [];`,
  });
  let stateCfg = { ...cfg };
  w.fetch = async (url, opts = {}) => {
    const method = (opts.method || 'GET').toUpperCase();
    const body = opts.body ? JSON.parse(opts.body) : null;
    calls.push({ method, url: String(url), body });
    if (url === 'me') return jsonReply(me);
    if (url === 'users') return jsonReply({ me: me.user, users: [me], noLoginHere: true });
    if (url === '/api/voice/config' && method === 'GET') return jsonReply(stateCfg);
    if (url === '/api/voice/config' && method === 'POST') {
      if (onSave) {
        const res = onSave(body, stateCfg);
        if (res.status && res.status >= 400) return jsonReply(res.data || { error: 'bad' }, res.status);
        stateCfg = res.data || res;
      } else {
        stateCfg = { ...stateCfg, ...body, hasApiKey: body.apiKey === '' ? false : (Boolean(body.apiKey) || stateCfg.hasApiKey), apiKeyMasked: body.apiKey === '' ? '' : ((body.apiKey || stateCfg.hasApiKey) ? '****' : '') };
      }
      return jsonReply(stateCfg);
    }
    if (url === '/api/voice/transcribe' && method === 'POST') {
      if (onTranscribe) return onTranscribe(body);
      return jsonReply({ text: 'hello from mic' });
    }
    return jsonReply({}, 404);
  };
  return { w, calls };
}

function installFakeMedia(w, { samples = new Float32Array([0, 0.25, -0.25, 0.5]), rate = 16000, channels = 1 } = {}) {
  let tracksStopped = 0;
  let ctxClosed = 0;
  const fakeStream = {
    getTracks: () => [{ stop: () => { tracksStopped += 1; } }],
  };
  Object.defineProperty(w.navigator, 'mediaDevices', {
    configurable: true,
    value: {
      getUserMedia: async () => fakeStream,
    },
  });
  w.MediaRecorder = class {
    constructor() { this.state = 'inactive'; this.mimeType = 'audio/webm'; }
    start() { this.state = 'recording'; }
    stop() {
      this.state = 'inactive';
      if (this.ondataavailable) this.ondataavailable({ data: new w.Blob([new Uint8Array([1, 2, 3, 4])], { type: 'audio/webm' }) });
      if (this.onstop) this.onstop();
    }
  };
  w.AudioContext = class {
    createMediaStreamSource() { return { connect() {} }; }
    createAnalyser() { return { fftSize: 64, frequencyBinCount: 32, getByteFrequencyData(arr) { arr.fill(120); } }; }
    async decodeAudioData() {
      return { numberOfChannels: channels, sampleRate: rate, length: samples.length, getChannelData: () => samples };
    }
    async close() { ctxClosed += 1; }
  };
  return { getStats: () => ({ tracksStopped, ctxClosed }) };
}

// Bug it catches: Account & Security → Voice missing one of the 3 engine buttons, leaking raw API keys,
// sending sentFor().as to POST /api/voice/config (rejected with 400), or letting non-admins edit host settings.
test('Voice settings: renders 3 engines, masks saved API key, preserves/clears key explicitly, and blocks member edits', async () => {
  const admin = { user: 'alice', role: 'admin', local: false, created: '2026-01-01T00:00:00Z', devices: [] };
  const baseCfg = {
    engine: 'endpoint',
    language: 'en',
    localCmd: 'whisper-cli',
    localModel: 'ggml-base.en.bin',
    localAvailable: true,
    endpointUrl: 'https://api.example.com/v1/audio/transcriptions',
    model: 'whisper-1',
    apiKeyRef: '',
    hasApiKey: true,
    apiKeyMasked: '****',
    configured: true,
  };
  const { w, calls } = makeAccountVoicePage({ me: admin, cfg: baseCfg });
  try {
    await w.CT_ACCOUNT.open(null, 'voice');
    await settle();
    for (const id of ['browser', 'local', 'endpoint']) {
      assert.ok($(w, `#voice-engine-${id}`), `missing engine button ${id}`);
    }
    assert.equal($(w, '#voice-engine-endpoint').getAttribute('aria-pressed'), 'true');
    const keyInput = $(w, '#voice-api-key');
    assert.equal(keyInput.type, 'password');
    assert.equal(keyInput.value, '', 'saved secret must never populate the input value');
    assert.match(keyInput.placeholder, /\*\*\*\*/, 'masked indicator must show when key is saved');

    // Saving with blank key omits apiKey and never includes sentFor().as.
    $(w, '#voice-save').click();
    await settle();
    const save1 = calls.find((c) => c.method === 'POST' && c.url === '/api/voice/config');
    assert.ok(save1, 'expected POST /api/voice/config');
    assert.equal('as' in save1.body, false, 'must not send sentFor().as to /api/voice/config');
    assert.equal('apiKey' in save1.body, false, 'blank key input must omit apiKey to preserve saved key');

    // Explicit Clear saved key sends apiKey: "".
    $(w, '#voice-key-clear').click();
    $(w, '#voice-save').click();
    await settle();
    const save2 = calls.filter((c) => c.method === 'POST' && c.url === '/api/voice/config')[1];
    assert.equal(save2.body.apiKey, '', 'explicit Clear saved key must send empty apiKey');

    // Switch to local and browser engine tabs cleanly.
    $(w, '#voice-engine-local').click();
    assert.ok($(w, '#voice-local-cmd'), 'local mode must show localCmd field');
    $(w, '#voice-engine-browser').click();
    assert.equal($(w, '#voice-local-cmd'), null, 'browser mode hides local fields');
  } finally {
    w.close();
  }

  // Non-admin member sees Voice tab read-only with no Save button.
  const member = { user: 'bob', role: 'member', local: false, created: '2026-01-01T00:00:00Z', devices: [] };
  const mp = makeAccountVoicePage({ me: member, cfg: { ...baseCfg, engine: 'browser' } });
  try {
    await mp.w.CT_ACCOUNT.open(null, 'voice');
    await settle();
    assert.ok($(mp.w, '#acc-tab-voice'), 'member must see Voice tab');
    assert.equal($(mp.w, '#voice-save'), null, 'member must not see Save settings button');
    assert.equal($(mp.w, '#voice-engine-local').disabled, true, 'member cannot toggle host engine');
  } finally {
    mp.w.close();
  }
});

// Bug it catches: Browser mode silently falling back to host transcription when SpeechRecognition is missing.
test('Voice dictation: browser mode fails explicitly without fallback when SpeechRecognition is unavailable', async () => {
  const admin = { user: 'alice', role: 'admin', local: false, created: '2026-01-01T00:00:00Z', devices: [] };
  const { w, calls } = makeAccountVoicePage({
    me: admin,
    cfg: { engine: 'browser', language: 'en', localCmd: '', localModel: '', localAvailable: false, endpointUrl: '', model: 'whisper-1', apiKeyRef: '', hasApiKey: false, apiKeyMasked: '', configured: true },
  });
  try {
    delete w.SpeechRecognition;
    delete w.webkitSpeechRecognition;
    await w.CT_ACCOUNT.open(null, 'voice');
    await settle();
    $(w, '#voice-test-btn').click();
    await settle();
    const err = $(w, '#voice-test-box .vm-err-text');
    assert.equal(err.hidden, false);
    assert.match(err.textContent, /Browser Speech failed/i);
    assert.equal(calls.some((c) => c.url === '/api/voice/transcribe'), false, 'must never silently call host transcribe in browser mode');
  } finally {
    w.close();
  }
});

// Bug it catches: transient transcription failure discarding the in-memory WAV clip, or Retry re-encoding different bytes.
test('Voice dictation: error retry preserves the exact in-memory WAV clip and inserts at cursor via setRangeText without auto-send', async () => {
  const postedAudio = [];
  let attempt = 0;
  const admin = { user: 'alice', role: 'admin', local: false, created: '2026-01-01T00:00:00Z', devices: [] };
  const { w } = makeAccountVoicePage({
    me: admin,
    cfg: { engine: 'local', language: 'en', localCmd: 'whisper-cli', localModel: '', localAvailable: true, endpointUrl: '', model: 'whisper-1', apiKeyRef: '', hasApiKey: false, apiKeyMasked: '', configured: true },
    onTranscribe: (body) => {
      postedAudio.push(body.audio);
      attempt += 1;
      if (attempt === 1) return jsonReply({ error: 'local transcription is busy' }, 429);
      return jsonReply({ text: 'ship it' });
    },
  });
  const media = installFakeMedia(w, { samples: new Float32Array([0, 0.25, -0.25, 0.5, -0.5, 0.1]), rate: 16000, channels: 1 });
  try {
    await w.CT_ACCOUNT.open(null, 'voice');
    await settle();
    const out = $(w, '#voice-test-output');
    out.value = 'Please now.';
    out.setSelectionRange(6, 6);
    let inputEvents = 0;
    let submitEvents = 0;
    out.addEventListener('input', () => { inputEvents += 1; });
    out.addEventListener('submit', () => { submitEvents += 1; });

    // Tap to start, then Stop to transcribe.
    $(w, '#voice-test-btn').click();
    await settle();
    assert.equal($(w, '#voice-test-box .vm-bar').hidden, false);
    assert.match($(w, '#voice-test-box .vm-timer').textContent, /\/ 2:00$/);

    $(w, '#voice-test-btn').click();
    await settle();
    await settle();
    assert.equal(postedAudio.length, 1);
    assert.equal($(w, '#voice-test-box .vm-err-text').hidden, false);
    assert.match($(w, '#voice-test-box .vm-err-text').textContent, /Local Whisper failed/i);
    assert.ok(media.getStats().tracksStopped >= 1, 'mic track must stop after recording');
    assert.ok(media.getStats().ctxClosed >= 1, 'AudioContext must close after recording/decode');

    // Retry reuses the exact in-memory WAV bytes.
    const retryBtn = Array.from(w.document.querySelectorAll('#voice-test-box .vm-act-btn')).find((b) => b.textContent === 'Retry');
    assert.equal(retryBtn.hidden, false, 'Retry must appear when lastClip is preserved');
    retryBtn.click();
    await settle();
    await settle();
    assert.equal(postedAudio.length, 2);
    assert.equal(postedAudio[1], postedAudio[0], 'Retry must send the exact same WAV bytes');

    // Insert text uses setRangeText() + bubbling input event without auto-sending.
    const insertBtn = Array.from(w.document.querySelectorAll('#voice-test-box .vm-act-btn')).find((b) => b.textContent === 'Insert text');
    assert.equal(insertBtn.hidden, false);
    insertBtn.click();
    assert.equal(out.value, 'Please ship it now.');
    assert.equal(inputEvents, 1, 'Insert text must dispatch a bubbling input event');
    assert.equal(submitEvents, 0, 'Insert text must never auto-send');
  } finally {
    w.close();
  }
});

// Bug it catches: encodeWav16kMono emitting wrong sample rate, channel count, or PCM bit depth rejected by POST /api/voice/transcribe.
test('encodeWav16kMono: produces valid 16 kHz mono 16-bit PCM RIFF/WAVE header and payload', () => {
  const dom = new JSDOM('<!doctype html><html><body></body></html>', { runScripts: 'dangerously' });
  try {
    dom.window.eval(readDash('parts/voice-mic-rules.js'));
    dom.window.eval(readDash('parts/voice-mic.js'));
    const R = dom.window.VOICE_MIC.rules;
    const mono = R.downsampleLinear(new Float32Array([0, 1, 0, -1]), 32000, 16000);
    const wav = R.encodeWav16kMono(mono);
    const view = new DataView(wav.buffer, wav.byteOffset, wav.byteLength);
    assert.equal(String.fromCharCode(...wav.slice(0, 4)), 'RIFF');
    assert.equal(String.fromCharCode(...wav.slice(8, 12)), 'WAVE');
    assert.equal(view.getUint16(20, true), 1, 'PCM format');
    assert.equal(view.getUint16(22, true), 1, 'mono channel');
    assert.equal(view.getUint32(24, true), 16000, '16 kHz sample rate');
    assert.equal(view.getUint16(34, true), 16, '16-bit depth');
    assert.equal(view.getUint32(40, true), mono.length * 2, 'data byte length');
    assert.equal(wav.byteLength, 44 + mono.length * 2);

    const plan = R.insertPlan('abc def', 3, 3, 'XYZ', 9);
    assert.equal(plan.insert, ' X', 'must respect maxLength');
    assert.equal(plan.truncated, true);
  } finally {
    dom.window.close();
  }
});

// Bug it catches: missing mic button attachment on Plan, /terminal Chat, Needs You, or diff/shot note editors.
test('Voice mic auto-attach: mounts mic buttons across Plan, /terminal Chat, Needs You, and note editors', async () => {
  const dom = new JSDOM(`<!doctype html><html><body>
    <section class="panel"><div class="composer-card"><textarea id="plan-brief"></textarea></div></section>
    <textarea id="gh-refine-note"></textarea>
    <textarea id="plan-revise-input"></textarea>
    <textarea id="plan-picker-note-input"></textarea>
    <div class="chat-comp"><div class="chat-cbox"><div class="chat-input"></div><div class="chat-cbar"><div class="chat-cacts"><button class="tbtn chat-submit-btn">Queue</button></div></div></div></div>
    <div class="custom-wrap"><input class="field" /></div>
    <textarea class="dn-editor-text"></textarea>
    <textarea class="dn-custom-text"></textarea>
  </body></html>`, { runScripts: 'dangerously' });
  try {
    const { window: w } = dom;
    const style = w.document.createElement('style');
    style.textContent = readDash('terminal.css') + readDash('voice-mic.css');
    w.document.head.append(style);
    dom.window.eval(readDash('parts/voice-mic-rules.js'));
    dom.window.eval(readDash('parts/voice-mic.js'));
    for (const target of [
      'plan-brief',
      'gh-refine-note',
      'plan-revise-input',
      'plan-picker-note-input',
      'terminal-chat',
      'needs-custom',
      'diff-note',
      'diff-custom-note',
    ]) {
      const btn = dom.window.document.querySelector(`[data-voice-target="${target}"]`);
      assert.ok(btn, `expected mic button for ${target}`);
    }
    const chatMic = dom.window.document.querySelector('.chat-cacts [data-voice-target="terminal-chat"]');
    assert.ok(chatMic, '/terminal Chat mic button must mount inside .chat-cacts');
    // A touch minimum on desktop made the mic raise the entire Chat action row.
    const queue = w.getComputedStyle($(w, '.chat-submit-btn'));
    const mic = w.getComputedStyle(chatMic);
    assert.equal(mic.height, queue.height);
    assert.equal(mic.minHeight, queue.minHeight);
    assert.equal(mic.minWidth, queue.minWidth);
    // jsdom does not evaluate pointer media queries. Inspect the parsed touch rule.
    const target = [...style.sheet.cssRules]
      .filter(rule => rule.conditionText === '(pointer: coarse)')
      .flatMap(rule => [...rule.cssRules])
      .find(rule => rule.selectorText === '.vm-mic-btn')?.style;
    assert.ok(target, 'touch screens must keep the larger mic target');
    assert.equal(target.minWidth, '44px');
    assert.equal(target.minHeight, '44px');
    // cssAt only evaluates widths. Activate the mouse rules to check the narrow panel minimum.
    const mouse = readDash('voice-mic.css').replace('(pointer: fine)', '(max-width: 700px)');
    style.textContent = cssAt(700, readDash('ct-floor.css') + mouse);
    const brief = w.getComputedStyle($(w, '[data-voice-target="plan-brief"]'));
    assert.equal(brief.minHeight, '0px', 'the panel touch minimum must not enlarge the standalone Plan mic with a mouse');
  } finally {
    dom.window.close();
  }
});

// Bug it catches: ct-account.js or terminal-chat-composer.js exceeding the 1000-line limit.
test('line limits: ct-account.js and terminal-chat-composer.js stay <= 1000 lines', () => {
  for (const rel of ['parts/ct-account.js', 'terminal-chat-composer.js', 'parts/ct-voice.js', 'parts/voice-mic-rules.js', 'parts/voice-mic.js']) {
    const lines = readDash(rel).trimEnd().split('\n').length;
    assert.ok(lines <= 1000, `${rel} is ${lines} lines (limit 1000)`);
  }
});

// Bug it catches: E1 - insertText() leaving Browser SpeechRecognition and timer active while hiding the bar.
test('Voice dictation: insertText stops active Browser SpeechRecognition and ignores late results', async () => {
  const dom = new JSDOM('<!doctype html><html><body><textarea id="manual" data-voice-no-auto="1"></textarea></body></html>', { runScripts: 'dangerously' });
  try {
    const w = dom.window;
    let recStops = 0;
    let activeRec = null;
    w.SpeechRecognition = class {
      constructor() { activeRec = this; }
      start() {}
      stop() { recStops += 1; }
    };
    w.eval(readDash('parts/voice-mic-rules.js'));
    w.eval(readDash('parts/voice-mic.js'));
    const input = w.document.querySelector('#manual');
    const handle = w.VOICE_MIC.attach(input, {
      key: 'e1-test',
      targetName: 'e1-test',
      getConfig: async () => ({ ok: true, status: 200, data: { engine: 'browser', language: 'en' }, error: '' }),
    });
    await handle.session.start();
    assert.equal(handle.session.state.phase, 'recording');
    activeRec.onresult({ results: [{ isFinal: true, 0: { transcript: 'hello' } }] });
    assert.equal(handle.session.state.transcript, 'hello');
    assert.equal(handle.session.insertText(), true);
    assert.equal(input.value, 'hello');
    assert.equal(recStops, 1, 'insertText must stop the active SpeechRecognition instance');
    assert.equal(handle.session.state.phase, 'idle');
    activeRec.onresult({ results: [{ isFinal: true, 0: { transcript: 'leaked' } }] });
    assert.equal(handle.session.state.transcript, '', 'late onresult after insertText must be ignored');
    handle.destroy();
  } finally {
    dom.window.close();
  }
});

// Bug it catches: E2 - detached auto-attached editors and closing #account via Escape keeping the mic recording.
test('Voice lifecycle: detaching an auto-attached editor and closing Account modal stop active recording', async () => {
  // Part 1: detached auto-attached editor is pruned and destroyed.
  const dom = new JSDOM('<!doctype html><html><body><textarea id="plan-brief"></textarea></body></html>', { runScripts: 'dangerously' });
  try {
    const w = dom.window;
    const media = installFakeMedia(w);
    w.fetch = async () => jsonReply({ engine: 'local', language: 'en', localCmd: 'whisper-cli', localAvailable: true });
    w.eval(readDash('parts/voice-mic-rules.js'));
    w.eval(readDash('parts/voice-mic.js'));
    const micBtn = w.document.querySelector('[data-voice-target="plan-brief"]');
    assert.ok(micBtn);
    micBtn.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, bubbles: true }));
    await settle();
    assert.equal(media.getStats().tracksStopped, 0, 'track must still be live before detach');
    w.document.querySelector('#plan-brief').remove();
    await settle();
    assert.equal(media.getStats().tracksStopped, 1, 'detaching editor must stop active mic tracks');
    assert.equal(w.document.querySelector('[data-voice-target="plan-brief"]'), null, 'detached editor mic button must be removed');
  } finally {
    dom.window.close();
  }

  // Part 2: closing #account via Escape destroys the Voice test mic session.
  const admin = { user: 'alice', role: 'admin', local: false, created: '2026-01-01T00:00:00Z', devices: [] };
  const { w } = makeAccountVoicePage({
    me: admin,
    cfg: { engine: 'local', language: 'en', localCmd: 'whisper-cli', localModel: '', localAvailable: true, endpointUrl: '', model: 'whisper-1', apiKeyRef: '', hasApiKey: false, apiKeyMasked: '', configured: true },
  });
  const media = installFakeMedia(w);
  try {
    await w.CT_ACCOUNT.open(null, 'voice');
    await settle();
    $(w, '#voice-test-btn').click();
    await settle();
    assert.equal(media.getStats().tracksStopped, 0, 'test mic track must be live while modal is open');
    w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    await settle();
    assert.equal($(w, '#account').hidden, true);
    assert.equal(media.getStats().tracksStopped, 1, 'closing #account must destroy active Voice test mic');
  } finally {
    w.close();
  }
});

// Bug it catches: E3 - voice-mic.css referencing Board-only CSS variables with no /terminal --chrome-* fallbacks.
test('voice-mic.css: provides /terminal --chrome-* fallbacks for variables absent from terminal.css', () => {
  const css = readDash('voice-mic.css');
  const term = readDash('terminal.css');
  for (const [boardVar, chromeVar] of [
    ['--border', '--chrome-border'],
    ['--surface-2', '--chrome-3'],
    ['--surface', '--chrome-2'],
    ['--bg', '--chrome-bg'],
    ['--text', '--chrome-text'],
    ['--muted', '--chrome-muted'],
  ]) {
    assert.ok(!new RegExp(`${boardVar}\\s*:`).test(term), `assumption: ${boardVar} absent from terminal.css`);
    assert.ok(new RegExp(`${chromeVar}\\s*:`).test(term), `assumption: ${chromeVar} present in terminal.css`);
    const bare = new RegExp(`var\\(${boardVar}\\)`, 'g');
    assert.equal(css.match(bare), null, `${boardVar} must not be used without a fallback in voice-mic.css`);
    assert.ok(css.includes(`var(${boardVar}, var(${chromeVar}))`), `${boardVar} must fall back to ${chromeVar}`);
  }
});

// Bug it catches: E4 - auto-stopped 2-minute recordings exceeding 120 * 16000 frames and triggering HTTP 413.
test('Voice dictation: clamps decoded WAV audio to MAX_SECONDS * TARGET_RATE samples', async () => {
  let postedB64 = '';
  const dom = new JSDOM('<!doctype html><html><body><textarea id="manual" data-voice-no-auto="1"></textarea></body></html>', { runScripts: 'dangerously' });
  try {
    const w = dom.window;
    const overSamples = new Float32Array(120 * 16000 + 4000);
    installFakeMedia(w, { samples: overSamples, rate: 16000, channels: 1 });
    w.fetch = async (url, opts = {}) => {
      if (url === '/api/voice/config') return jsonReply({ engine: 'local', language: 'en', localCmd: 'whisper-cli', localAvailable: true });
      if (url === '/api/voice/transcribe') {
        postedB64 = JSON.parse(opts.body).audio;
        return jsonReply({ text: 'ok' });
      }
      return jsonReply({}, 404);
    };
    w.eval(readDash('parts/voice-mic-rules.js'));
    w.eval(readDash('parts/voice-mic.js'));
    const input = w.document.querySelector('#manual');
    const handle = w.VOICE_MIC.attach(input, { key: 'e4-test', targetName: 'e4-test' });
    await handle.session.start();
    handle.session.stop();
    await settle();
    await settle();
    assert.ok(postedB64, 'expected POST /api/voice/transcribe');
    const wav = Buffer.from(postedB64, 'base64');
    const dataBytes = wav.readUInt32LE(40);
    assert.equal(dataBytes, 120 * 16000 * 2, 'WAV payload must be clamped to exactly 120s at 16 kHz mono 16-bit PCM');
    handle.destroy();
  } finally {
    dom.window.close();
  }
});

// Bug it catches: E5/E6 - Clear saved key leaving apiKeyRef intact, and inactive-mode fields causing HTTP 400 on save.
test('Voice settings: clears apiKeyRef on Clear saved key and omits inactive-mode fields when switching engines', async () => {
  const admin = { user: 'alice', role: 'admin', local: false, created: '2026-01-01T00:00:00Z', devices: [] };
  const startCfg = {
    engine: 'endpoint',
    language: 'en',
    localCmd: '',
    localModel: '',
    localAvailable: false,
    endpointUrl: 'https://api.example.com/v1/audio/transcriptions',
    model: 'whisper-1',
    apiKeyRef: 'OPENAI_API_KEY',
    hasApiKey: true,
    apiKeyMasked: '****',
    configured: true,
  };
  const { w, calls } = makeAccountVoicePage({
    me: admin,
    cfg: startCfg,
    onSave: (body, cur) => {
      if ('endpointUrl' in body && body.endpointUrl.startsWith('http://bad.')) {
        return { status: 400, data: { error: 'endpointUrl must use https' } };
      }
      if ('localCmd' in body && body.localCmd === 'bad-cmd') {
        return { status: 400, data: { error: 'localCmd must be whisper-cli' } };
      }
      const next = { ...cur, engine: body.engine, language: body.language ?? cur.language };
      if ('endpointUrl' in body) next.endpointUrl = body.endpointUrl;
      if ('apiKeyRef' in body) next.apiKeyRef = body.apiKeyRef;
      if ('localCmd' in body) next.localCmd = body.localCmd;
      next.hasApiKey = Boolean(next.apiKeyRef) || (body.apiKey ? true : false);
      next.apiKeyMasked = next.hasApiKey ? '****' : '';
      return next;
    },
  });
  try {
    await w.CT_ACCOUNT.open(null, 'voice');
    await settle();

    // E5: Clear saved key disables apiKeyRef and sends both apiKey: "" and apiKeyRef: "".
    $(w, '#voice-key-clear').click();
    assert.equal($(w, '#voice-api-key-ref').disabled, true, 'apiKeyRef input must disable while clearing saved key');
    $(w, '#voice-save').click();
    await settle();
    const save1 = calls.filter((c) => c.method === 'POST' && c.url === '/api/voice/config')[0];
    assert.equal(save1.body.apiKey, '');
    assert.equal(save1.body.apiKeyRef, '', 'clearing saved key must also clear apiKeyRef');
    assert.equal($(w, '#voice-api-key-ref').value, '');
    assert.equal($(w, '#voice-key-clear'), null, 'hasApiKey must become false after clearing apiKeyRef');

    // E6: Invalid hidden inactive-mode fields must not be sent after switching engines.
    const urlInput = $(w, '#voice-endpoint-url');
    urlInput.value = 'http://bad.example.com/v1/audio/transcriptions';
    urlInput.dispatchEvent(new w.Event('input', { bubbles: true }));
    $(w, '#voice-engine-local').click();
    const cmdInput = $(w, '#voice-local-cmd');
    cmdInput.value = 'bad-cmd';
    cmdInput.dispatchEvent(new w.Event('input', { bubbles: true }));
    $(w, '#voice-engine-browser').click();
    $(w, '#voice-save').click();
    await settle();
    const save2 = calls.filter((c) => c.method === 'POST' && c.url === '/api/voice/config')[1];
    assert.deepEqual(Object.keys(save2.body).sort(), ['engine', 'language']);
    assert.equal(save2.body.engine, 'browser');
  } finally {
    w.close();
  }
});

// Bug it catches: E7 - mid-recording switch to browser returning HTTP 409 silently falling back to Browser Speech
// instead of failing explicitly and clearing any in-flight config request.
test('Voice dictation: HTTP 409 fails without silent fallback and refetches fresh config on next start()', async () => {
  let hostEngine = 'local';
  let configFetches = 0;
  let browserStarts = 0;
  let inFlightConfig = null;
  const dom = new JSDOM('<!doctype html><html><body><textarea id="manual" data-voice-no-auto="1"></textarea></body></html>', { runScripts: 'dangerously' });
  try {
    const w = dom.window;
    installFakeMedia(w);
    w.SpeechRecognition = class {
      start() { browserStarts += 1; }
      stop() {}
    };
    w.fetch = async (url) => {
      if (url === '/api/voice/config') {
        configFetches += 1;
        if (configFetches === 2 && inFlightConfig) return inFlightConfig;
        return jsonReply({ engine: hostEngine, language: 'en', localCmd: 'whisper-cli', localAvailable: true });
      }
      if (url === '/api/voice/transcribe') {
        if (hostEngine === 'browser') return jsonReply({ error: 'voice engine is set to browser; host transcription is disabled' }, 409);
        return jsonReply({ text: 'first' });
      }
      return jsonReply({}, 404);
    };
    w.eval(readDash('parts/voice-mic-rules.js'));
    w.eval(readDash('parts/voice-mic.js'));
    const input = w.document.querySelector('#manual');
    const handle = w.VOICE_MIC.attach(input, { key: 'e7-test', targetName: 'e7-test' });

    // Start recording while host engine is local, then another tab switches host engine to browser mid-recording.
    await handle.session.start();
    assert.equal(configFetches, 1);
    assert.equal(handle.session.state.phase, 'recording');
    // Hold a second /api/voice/config request in flight so HTTP 409 must clear configPromise before the next start().
    let resolveInFlightConfig;
    inFlightConfig = new Promise((resolve) => { resolveInFlightConfig = resolve; });
    const staleCfg = w.VOICE_MIC.getConfig();
    assert.equal(configFetches, 2);
    hostEngine = 'browser';
    handle.session.stop();
    await settle();
    await settle();
    assert.equal(handle.session.state.phase, 'error');
    assert.equal(browserStarts, 0, 'must not silently fall back to browser mode on the 409 attempt');
    handle.session.cancel();

    // Subsequent dictation starts a fresh GET /api/voice/config instead of reusing the stale in-flight request.
    const nextStart = handle.session.start();
    resolveInFlightConfig(jsonReply({ engine: 'local', language: 'en', localCmd: 'whisper-cli', localAvailable: true }));
    await staleCfg;
    await nextStart;
    assert.equal(configFetches, 3, 'next start() must fetch fresh /api/voice/config after HTTP 409');
    assert.equal(browserStarts, 1);
    assert.equal(handle.session.state.engine, 'browser');
    handle.destroy();
  } finally {
    dom.window.close();
  }
});

// Bug it catches: F1/E7 - getConfig() caching cachedConfig across start() calls, leaving /terminal stuck
// in browser mode, stuck on local instead of endpoint, or sending a stale language override after cross-tab saves.
test('Voice dictation: cross-tab switches out of browser, between local and endpoint, and language changes apply on next start()', async () => {
  let hostCfg = { engine: 'browser', language: 'en', localCmd: 'whisper-cli', localAvailable: true };
  let configFetches = 0;
  let browserStarts = 0;
  const postedPayloads = [];
  const dom = new JSDOM('<!doctype html><html><body><div class="chat-comp"><div class="chat-cbox"><div class="chat-input"></div><div class="chat-cbar"><div class="chat-cacts"><button class="chat-submit-btn">Send</button></div></div></div></div></body></html>', { runScripts: 'dangerously' });
  try {
    const w = dom.window;
    installFakeMedia(w);
    w.SpeechRecognition = class {
      start() { browserStarts += 1; }
      stop() {}
    };
    w.fetch = async (url, opts = {}) => {
      if (url === '/api/voice/config') {
        configFetches += 1;
        return jsonReply({ ...hostCfg });
      }
      if (url === '/api/voice/transcribe') {
        postedPayloads.push(JSON.parse(opts.body));
        return jsonReply({ text: 'ok' });
      }
      return jsonReply({}, 404);
    };
    w.eval(readDash('parts/voice-mic-rules.js'));
    w.eval(readDash('parts/voice-mic.js'));
    const micBtn = w.document.querySelector('.chat-cacts [data-voice-target="terminal-chat"]');
    assert.ok(micBtn);
    const clickCancel = () => {
      const cancelBtn = Array.from(w.document.querySelectorAll('.vm-bar .vm-act-btn')).find((b) => b.textContent === 'Cancel');
      assert.ok(cancelBtn, 'expected Cancel button');
      cancelBtn.click();
    };

    // 1. Start in browser mode (default).
    micBtn.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, bubbles: true }));
    await settle();
    assert.equal(configFetches, 1);
    assert.equal(browserStarts, 1);
    clickCancel();

    // 2. Another tab saves local mode with language 'fr'.
    hostCfg = { engine: 'local', language: 'fr', localCmd: 'whisper-cli', localAvailable: true };
    micBtn.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, bubbles: true }));
    await settle();
    assert.equal(configFetches, 2, 'must refetch /api/voice/config after cross-tab switch out of browser mode');
    assert.equal(browserStarts, 1, 'must not stay stuck in browser mode');
    assert.match(w.document.querySelector('.vm-status').textContent, /Local Whisper/);
    micBtn.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, bubbles: true }));
    await settle();
    await settle();
    assert.equal(postedPayloads.length, 1);
    assert.equal(postedPayloads[0].language, 'fr');
    clickCancel();

    // 3. Another tab saves endpoint mode with language 'de'.
    hostCfg = { engine: 'endpoint', language: 'de', endpointUrl: 'https://api.example.com/v1/audio/transcriptions', model: 'whisper-1' };
    micBtn.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, bubbles: true }));
    await settle();
    assert.equal(configFetches, 3, 'must refetch /api/voice/config after cross-tab switch from local to endpoint');
    assert.match(w.document.querySelector('.vm-status').textContent, /OpenAI Endpoint/);
    micBtn.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, bubbles: true }));
    await settle();
    await settle();
    assert.equal(postedPayloads.length, 2);
    assert.equal(postedPayloads[1].language, 'de');
    clickCancel();

    // 4. Another tab clears language to auto-detect ('').
    hostCfg = { engine: 'endpoint', language: '', endpointUrl: 'https://api.example.com/v1/audio/transcriptions', model: 'whisper-1' };
    micBtn.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, bubbles: true }));
    await settle();
    assert.equal(configFetches, 4, 'must refetch /api/voice/config after cross-tab language clear');
    micBtn.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, bubbles: true }));
    await settle();
    await settle();
    assert.equal(postedPayloads.length, 3);
    assert.equal('language' in postedPayloads[2], false, 'must not keep sending stale cached language override');
  } finally {
    dom.window.close();
  }
});

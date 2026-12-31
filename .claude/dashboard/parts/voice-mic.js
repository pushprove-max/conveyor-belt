// SPDX-License-Identifier: Apache-2.0
// Shared zero-friction voice dictation mic control for index.html and terminal.html.
// Supports 3 explicit engines from GET /api/voice/config with zero silent fallback:
//   - browser: Web Speech API (SpeechRecognition / webkitSpeechRecognition)
//   - local:   getUserMedia + MediaRecorder -> 16 kHz mono 16-bit PCM WAV -> POST /api/voice/transcribe
//   - endpoint: same in-memory WAV encoding -> POST /api/voice/transcribe (routed by host)
// Inserts editable text at the saved cursor via setRangeText() and dispatches a bubbling input event; never auto-sends.
(() => {
  'use strict';

  const rules = window.VOICE_MIC_RULES;
  if (!rules || typeof window === 'undefined' || typeof document === 'undefined') return;
  const { MAX_SECONDS, HOLD_MS, TARGET_RATE, modeLabel, formatElapsed, mixToMono, downsampleLinear, encodeWav16kMono, bytesToBase64, insertPlan, engineErrorText } = rules;
  const LEVEL_BARS = 5;

  let cachedConfig = null;
  let configPromise = null;
  const savedCursors = new Map();
  const autoHandles = new Set();

  function el(tag, cls, text) {
    const node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text !== undefined && text !== null) node.textContent = text;
    return node;
  }

  function micIcon() {
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('class', 'vm-mic-ico');
    svg.setAttribute('aria-hidden', 'true');
    const path = document.createElementNS(ns, 'path');
    path.setAttribute('d', 'M12 3a3 3 0 0 0-3 3v6a3 3 0 0 0 6 0V6a3 3 0 0 0-3-3zM5 11a7 7 0 0 0 14 0M12 18v3M8 21h8');
    svg.append(path);
    return svg;
  }

  function requestJson(method, path, body) {
    const opts = { method };
    if (method !== 'GET' && method !== 'HEAD') opts.headers = { 'Content-Type': 'application/json' };
    if (body !== undefined) opts.body = JSON.stringify(body);
    return window.fetch(path, opts).then((r) => {
      const ctype = (r.headers && r.headers.get('Content-Type')) || '';
      const isJson = /json/i.test(ctype);
      if (isJson) {
        return r.json().then((data) => ({
          ok: r.ok,
          status: r.status,
          data,
          error: (data && typeof data.error === 'string' && data.error) || (r.ok ? '' : `HTTP ${r.status}`),
        }));
      }
      return r.text().then((text) => ({
        ok: r.ok,
        status: r.status,
        data: null,
        error: text.trim() || (r.ok ? '' : `HTTP ${r.status}`),
      }));
    }).catch((err) => ({
      ok: false,
      status: 0,
      data: null,
      error: (err && err.message) || 'the server did not answer',
    }));
  }

  function clearConfigCache() {
    cachedConfig = null;
    configPromise = null;
  }

  function getConfig(force = false) {
    if (!force && cachedConfig) return Promise.resolve({ ok: true, status: 200, data: cachedConfig, error: '' });
    if (!force && configPromise) return configPromise;
    const p = requestJson('GET', '/api/voice/config').then((res) => {
      if (configPromise === p) {
        configPromise = null;
        if (res.ok && res.data && typeof res.data === 'object') cachedConfig = res.data;
      }
      return res;
    });
    configPromise = p;
    return p;
  }

  function saveConfig(patch) {
    return requestJson('POST', '/api/voice/config', patch).then((res) => {
      if (res.ok && res.data && typeof res.data === 'object') cachedConfig = res.data;
      return res;
    });
  }

  function transcribeWav(wavBytes, language, engine) {
    if (engine === 'browser') {
      return Promise.resolve({ ok: false, status: 409, text: '', error: engineErrorText('browser', 'host transcription is disabled for browser mode.', 409) });
    }
    const payload = { audio: bytesToBase64(wavBytes), mime: 'audio/wav' };
    if (language) payload.language = language;
    return requestJson('POST', '/api/voice/transcribe', payload).then((res) => {
      if (!res.ok) {
        if (res.status === 409) clearConfigCache();
        return { ok: false, status: res.status, text: '', error: engineErrorText(engine, res.error, res.status) };
      }
      if (!res.data || typeof res.data.text !== 'string') {
        return { ok: false, status: res.status, text: '', error: engineErrorText(engine, 'response missing text field', res.status) };
      }
      return { ok: true, status: res.status, text: res.data.text, error: '' };
    });
  }

  function readCursor(input) {
    if (!input) return { start: 0, end: 0 };
    const len = typeof input.value === 'string' ? input.value.length : 0;
    const s = Number.isInteger(input.selectionStart) ? input.selectionStart : len;
    const e = Number.isInteger(input.selectionEnd) ? input.selectionEnd : s;
    return { start: Math.max(0, Math.min(len, s)), end: Math.max(0, Math.min(len, e)) };
  }

  function speechCtor() {
    return window.SpeechRecognition || window.webkitSpeechRecognition || null;
  }

  function stopTracks(stream) {
    if (!stream || typeof stream.getTracks !== 'function') return;
    stream.getTracks().forEach((t) => { try { t.stop(); } catch { /* already stopped */ } });
  }

  function closeAudioCtx(ctx) {
    if (!ctx || typeof ctx.close !== 'function') return;
    try { const p = ctx.close(); if (p && typeof p.catch === 'function') p.catch(() => {}); } catch { /* ignore */ }
  }

  function createSession(opts) {
    const o = opts || {};
    const key = o.key || '';
    let liveInput = o.input || null;
    const resolveTarget = typeof o.resolveTarget === 'function' ? o.resolveTarget : () => liveInput;
    const onUpdate = typeof o.onUpdate === 'function' ? o.onUpdate : () => {};
    const resolveConfig = typeof o.getConfig === 'function' ? o.getConfig : () => getConfig(false);

    const st = {
      phase: 'idle', // idle | starting | recording | transcribing | ready | error
      engine: 'browser',
      language: '',
      elapsed: 0,
      transcript: '',
      interim: '',
      error: '',
      notice: '',
      levels: new Array(LEVEL_BARS).fill(0.15),
      lastClip: null, // { wavBytes, engine, language } retained on error so Retry resends exact clip
      cursor: key && savedCursors.has(key) ? savedCursors.get(key) : null,
    };

    let timerId = null;
    let meterId = null;
    let recStream = null;
    let recAudioCtx = null;
    let recAnalyser = null;
    let recorder = null;
    let chunks = [];
    let recognition = null;
    let runSeq = 0;
    let startedAt = 0;
    let pressAt = 0;
    let holding = false;
    let destroyed = false;

    function emit() {
      if (!destroyed) onUpdate(st);
    }

    function captureCursor() {
      const target = resolveTarget() || liveInput;
      if (!target) return;
      const cur = readCursor(target);
      st.cursor = cur;
      if (key) savedCursors.set(key, cur);
    }

    function stopTimer() {
      if (timerId !== null) { window.clearInterval(timerId); timerId = null; }
      if (meterId !== null) {
        if (typeof window.cancelAnimationFrame === 'function') window.cancelAnimationFrame(meterId);
        meterId = null;
      }
    }

    function releaseMedia() {
      stopTimer();
      const s = recStream; recStream = null;
      const c = recAudioCtx; recAudioCtx = null;
      recAnalyser = null;
      recorder = null;
      stopTracks(s);
      closeAudioCtx(c);
    }

    function stopRecognition() {
      const rec = recognition;
      recognition = null;
      if (!rec) return;
      try { rec.stop(); } catch { /* already stopped */ }
    }

    function abortAll() {
      runSeq += 1;
      startedAt = 0;
      holding = false;
      stopRecognition();
      if (recorder && recorder.state !== 'inactive') {
        try { recorder.ondataavailable = null; recorder.onstop = null; recorder.onerror = null; recorder.stop(); } catch { /* ignore */ }
      }
      chunks = [];
      releaseMedia();
    }

    function startClock(seq) {
      startedAt = Date.now();
      st.elapsed = 0;
      timerId = window.setInterval(() => {
        if (seq !== runSeq || st.phase !== 'recording') return;
        const sec = (Date.now() - startedAt) / 1000;
        st.elapsed = Math.min(MAX_SECONDS, sec);
        emit();
        if (sec >= MAX_SECONDS) stop();
      }, 250);
    }

    function startMeter(seq) {
      if (!recAnalyser || typeof window.requestAnimationFrame !== 'function') return;
      const buf = new Uint8Array(recAnalyser.frequencyBinCount || 32);
      const tick = () => {
        if (seq !== runSeq || st.phase !== 'recording' || !recAnalyser) return;
        recAnalyser.getByteFrequencyData(buf);
        const step = Math.max(1, Math.floor(buf.length / LEVEL_BARS));
        for (let i = 0; i < LEVEL_BARS; i += 1) {
          let sum = 0;
          const start = i * step;
          for (let j = 0; j < step && start + j < buf.length; j += 1) sum += buf[start + j];
          st.levels[i] = Math.max(0.15, Math.min(1, sum / (step * 255)));
        }
        emit();
        meterId = window.requestAnimationFrame(tick);
      };
      meterId = window.requestAnimationFrame(tick);
    }

    function sendClip(clip, seq) {
      st.phase = 'transcribing';
      st.error = '';
      st.notice = '';
      st.engine = clip.engine;
      st.language = clip.language;
      emit();
      return transcribeWav(clip.wavBytes, clip.language, clip.engine).then((res) => {
        if (seq !== runSeq) return;
        if (!res.ok) {
          st.phase = 'error';
          st.error = res.error;
          st.lastClip = clip; // preserve recording in memory for Retry
          emit();
          return;
        }
        const text = String(res.text || '').trim();
        st.lastClip = null;
        if (!text) {
          st.phase = 'error';
          st.error = engineErrorText(clip.engine, 'no speech detected in the recording.');
          emit();
          return;
        }
        st.transcript = text;
        st.interim = '';
        st.phase = 'ready';
        emit();
      });
    }

    function decodeAndSend(blob, engine, language, seq) {
      st.phase = 'transcribing';
      st.error = '';
      emit();
      const AudioCtx = window.AudioContext || window.webkitAudioContext;
      if (!AudioCtx) {
        st.phase = 'error';
        st.error = engineErrorText(engine, 'AudioContext is not available in this browser.');
        emit();
        return Promise.resolve();
      }
      const decodeCtx = new AudioCtx();
      return blob.arrayBuffer()
        .then((ab) => decodeCtx.decodeAudioData(ab))
        .then((decoded) => {
          const mono = mixToMono(decoded);
          const resampled = downsampleLinear(mono, decoded.sampleRate, TARGET_RATE);
          const maxSamples = MAX_SECONDS * TARGET_RATE;
          const capped = resampled.length > maxSamples ? resampled.subarray(0, maxSamples) : resampled;
          const wavBytes = encodeWav16kMono(capped);
          return { wavBytes, engine, language };
        })
        .finally(() => closeAudioCtx(decodeCtx))
        .then((clip) => {
          if (seq !== runSeq) return;
          st.lastClip = clip;
          return sendClip(clip, seq);
        })
        .catch((err) => {
          if (seq !== runSeq) return;
          st.phase = 'error';
          st.error = engineErrorText(engine, (err && err.message) || 'could not encode recording as 16 kHz mono WAV.');
          emit();
        });
    }

    function startBrowser(language, seq) {
      const Ctor = speechCtor();
      if (!Ctor) {
        st.phase = 'error';
        st.engine = 'browser';
        st.error = engineErrorText('browser', 'SpeechRecognition is not available in this browser. Choose Local Host Whisper or OpenAI Endpoint in Account & Security → Voice.');
        emit();
        return;
      }
      let rec;
      try {
        rec = new Ctor();
      } catch (err) {
        st.phase = 'error';
        st.error = engineErrorText('browser', (err && err.message) || 'could not start speech recognition.');
        emit();
        return;
      }
      recognition = rec;
      rec.continuous = true;
      rec.interimResults = true;
      if (language) rec.lang = language;
      let finalText = '';
      rec.onresult = (ev) => {
        if (seq !== runSeq) return;
        let interim = '';
        let finals = '';
        for (let i = 0; i < ev.results.length; i += 1) {
          const res = ev.results[i];
          const alt = res && res[0] ? String(res[0].transcript || '') : '';
          if (res.isFinal) finals += `${alt} `;
          else interim += alt;
        }
        finalText = finals.trim();
        st.transcript = finalText;
        st.interim = interim.trim();
        emit();
      };
      rec.onerror = (ev) => {
        if (seq !== runSeq) return;
        const code = (ev && ev.error) || 'error';
        if (code === 'aborted' && st.phase !== 'recording') return;
        stopTimer();
        recognition = null;
        st.phase = 'error';
        st.error = engineErrorText('browser', code);
        emit();
      };
      rec.onend = () => {
        if (seq !== runSeq) return;
        stopTimer();
        recognition = null;
        const combined = `${finalText} ${st.interim}`.trim();
        st.transcript = combined;
        st.interim = '';
        if (st.phase === 'recording') {
          if (combined) st.phase = 'ready';
          else { st.phase = 'error'; st.error = engineErrorText('browser', 'no speech detected.'); }
          emit();
        }
      };
      try {
        rec.start();
        st.phase = 'recording';
        st.engine = 'browser';
        st.language = language;
        st.transcript = '';
        st.interim = '';
        st.error = '';
        st.lastClip = null;
        startClock(seq);
        emit();
      } catch (err) {
        recognition = null;
        st.phase = 'error';
        st.error = engineErrorText('browser', (err && err.message) || 'could not start speech recognition.');
        emit();
      }
    }

    function startRecorded(engine, language, seq) {
      if (!navigator.mediaDevices || typeof navigator.mediaDevices.getUserMedia !== 'function') {
        st.phase = 'error';
        st.engine = engine;
        st.error = engineErrorText(engine, 'microphone access (getUserMedia) is not available in this browser.');
        emit();
        return Promise.resolve();
      }
      if (typeof window.MediaRecorder !== 'function') {
        st.phase = 'error';
        st.engine = engine;
        st.error = engineErrorText(engine, 'MediaRecorder is not available in this browser.');
        emit();
        return Promise.resolve();
      }
      return navigator.mediaDevices.getUserMedia({ audio: true }).then((stream) => {
        if (seq !== runSeq) { stopTracks(stream); return; }
        recStream = stream;
        const AudioCtx = window.AudioContext || window.webkitAudioContext;
        if (AudioCtx) {
          try {
            recAudioCtx = new AudioCtx();
            const src = recAudioCtx.createMediaStreamSource(stream);
            recAnalyser = recAudioCtx.createAnalyser();
            recAnalyser.fftSize = 64;
            src.connect(recAnalyser);
          } catch {
            closeAudioCtx(recAudioCtx);
            recAudioCtx = null;
            recAnalyser = null;
          }
        }
        chunks = [];
        let mr;
        try {
          mr = new window.MediaRecorder(stream);
        } catch (err) {
          releaseMedia();
          st.phase = 'error';
          st.error = engineErrorText(engine, (err && err.message) || 'could not create recorder.');
          emit();
          return;
        }
        recorder = mr;
        mr.ondataavailable = (ev) => {
          if (ev && ev.data && ev.data.size > 0) chunks.push(ev.data);
        };
        mr.onerror = () => {
          if (seq !== runSeq) return;
          releaseMedia();
          st.phase = 'error';
          st.error = engineErrorText(engine, 'microphone recording failed.');
          emit();
        };
        mr.onstop = () => {
          if (seq !== runSeq) return;
          const mimeType = mr.mimeType || 'audio/webm';
          const blob = new window.Blob(chunks, { type: mimeType });
          chunks = [];
          releaseMedia();
          if (!blob.size) {
            st.phase = 'error';
            st.error = engineErrorText(engine, 'recording was empty.');
            emit();
            return;
          }
          decodeAndSend(blob, engine, language, seq);
        };
        mr.start();
        st.phase = 'recording';
        st.engine = engine;
        st.language = language;
        st.transcript = '';
        st.interim = '';
        st.error = '';
        st.notice = '';
        st.lastClip = null;
        startClock(seq);
        startMeter(seq);
        emit();
      }).catch((err) => {
        if (seq !== runSeq) return;
        releaseMedia();
        st.phase = 'error';
        st.engine = engine;
        const msg = err && (err.name === 'NotAllowedError' || err.name === 'PermissionDeniedError')
          ? 'microphone permission was denied.'
          : (err && err.message) || 'could not open microphone.';
        st.error = engineErrorText(engine, msg);
        emit();
      });
    }

    function start() {
      abortAll();
      captureCursor();
      const seq = runSeq;
      st.phase = 'starting';
      st.error = '';
      st.notice = '';
      st.transcript = '';
      st.interim = '';
      emit();
      return resolveConfig().then((res) => {
        if (seq !== runSeq) return;
        if (!res.ok || !res.data || typeof res.data !== 'object') {
          st.phase = 'error';
          st.error = `Could not read voice settings: ${res.error || 'unknown error'}`;
          emit();
          return;
        }
        const cfg = res.data;
        const engine = cfg.engine;
        const language = typeof cfg.language === 'string' ? cfg.language : '';
        if (engine !== 'browser' && engine !== 'local' && engine !== 'endpoint') {
          st.phase = 'error';
          st.error = `Unknown voice engine "${String(engine || '')}".`;
          emit();
          return;
        }
        st.engine = engine;
        st.language = language;
        if (engine === 'browser') startBrowser(language, seq);
        else return startRecorded(engine, language, seq);
      });
    }

    function stop() {
      if (st.phase !== 'recording') return;
      stopTimer();
      holding = false;
      if (recognition) {
        const rec = recognition;
        recognition = null;
        const combined = `${st.transcript} ${st.interim}`.trim();
        st.transcript = combined;
        st.interim = '';
        try { rec.stop(); } catch { /* already stopped */ }
        if (combined) st.phase = 'ready';
        else { st.phase = 'error'; st.error = engineErrorText('browser', 'no speech detected.'); }
        emit();
        return;
      }
      if (recorder && recorder.state !== 'inactive') {
        st.phase = 'transcribing';
        emit();
        try { recorder.stop(); } catch {
          releaseMedia();
          st.phase = 'error';
          st.error = engineErrorText(st.engine, 'could not stop recorder.');
          emit();
        }
      }
    }

    function cancel() {
      abortAll();
      st.phase = 'idle';
      st.elapsed = 0;
      st.transcript = '';
      st.interim = '';
      st.error = '';
      st.notice = '';
      st.lastClip = null;
      emit();
    }

    function retry() {
      if (!st.lastClip) return Promise.resolve();
      const clip = st.lastClip;
      runSeq += 1;
      return sendClip(clip, runSeq);
    }

    function insertText() {
      const text = `${st.transcript} ${st.interim}`.trim();
      if (!text) return false;
      const target = resolveTarget() || liveInput;
      if (!target || target.disabled || target.readOnly) {
        st.phase = 'error';
        st.error = 'Target field is not editable.';
        emit();
        return false;
      }
      if (typeof target.setRangeText !== 'function') {
        st.phase = 'error';
        st.error = 'Target field does not support cursor insertion.';
        emit();
        return false;
      }
      const cur = st.cursor || readCursor(target);
      const maxLen = Number.isInteger(target.maxLength) && target.maxLength > 0 ? target.maxLength : 0;
      const plan = insertPlan(target.value, cur.start, cur.end, text, maxLen);
      if (!plan) return false;
      target.setRangeText(plan.insert, plan.start, plan.end, 'end');
      target.dispatchEvent(new window.Event('input', { bubbles: true }));
      if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusInto === 'function') {
        window.DASH_FOCUS.focusInto(target);
      }
      const nextCur = { start: plan.nextStart, end: plan.nextEnd };
      st.cursor = nextCur;
      if (key) savedCursors.set(key, nextCur);
      abortAll();
      st.phase = 'idle';
      st.transcript = '';
      st.interim = '';
      st.error = '';
      st.elapsed = 0;
      st.lastClip = null;
      st.notice = plan.truncated ? `Inserted up to ${maxLen} characters.` : '';
      emit();
      return true;
    }

    function pointerDown(ev) {
      if (ev && typeof ev.button === 'number' && ev.button !== 0) return;
      captureCursor();
      if (st.phase === 'recording') {
        stop();
        return;
      }
      if (st.phase === 'starting' || st.phase === 'transcribing') return;
      pressAt = Date.now();
      holding = true;
      start();
    }

    function pointerUp() {
      if (!holding) return;
      holding = false;
      if (st.phase === 'recording' && startedAt > 0 && Date.now() - Math.max(pressAt, startedAt) >= HOLD_MS) {
        stop();
      }
    }

    function toggleClick(ev) {
      // Keyboard activation (Enter/Space) fires click without pointerdown.
      if (ev && ev.detail === 0) {
        if (st.phase === 'recording') stop();
        else if (st.phase !== 'starting' && st.phase !== 'transcribing') start();
      }
    }

    const cursorEvents = ['focus', 'click', 'keyup', 'select', 'input'];

    function unbindTarget(target) {
      if (!target || typeof target.removeEventListener !== 'function') return;
      cursorEvents.forEach((evt) => {
        target.removeEventListener(evt, captureCursor);
      });
    }

    function bindTarget(target) {
      if (liveInput && liveInput !== target) unbindTarget(liveInput);
      liveInput = target;
      if (!target) return;
      cursorEvents.forEach((evt) => {
        target.addEventListener(evt, captureCursor);
      });
    }

    function destroy() {
      destroyed = true;
      abortAll();
      unbindTarget(liveInput);
      st.lastClip = null;
    }

    bindTarget(liveInput);

    return {
      state: st,
      start,
      stop,
      cancel,
      retry,
      insertText,
      pointerDown,
      pointerUp,
      toggleClick,
      captureCursor,
      setTarget: bindTarget,
      destroy,
    };
  }

  function buildMicButton(session, label) {
    const btn = el('button', 'vm-mic-btn');
    btn.type = 'button';
    btn.setAttribute('aria-label', label || 'Dictate');
    btn.setAttribute('aria-pressed', 'false');
    btn.title = 'Tap to toggle or hold (>=350ms) to talk';
    const text = el('span', 'vm-mic-lbl', '');
    text.hidden = true;
    btn.append(micIcon(), text);
    btn.addEventListener('pointerdown', (ev) => session.pointerDown(ev));
    btn.addEventListener('pointerup', () => session.pointerUp());
    btn.addEventListener('pointercancel', () => session.pointerUp());
    btn.addEventListener('click', (ev) => session.toggleClick(ev));
    return { btn, text };
  }

  function buildBar(session, compact) {
    const bar = el('div', 'vm-bar');
    bar.hidden = true;
    bar.setAttribute('role', 'status');
    bar.setAttribute('aria-live', 'polite');
    const top = el('div', 'vm-bar-top');
    const meta = el('div', 'vm-bar-meta');
    const heading = el('strong', 'vm-status', '');
    const levels = el('span', 'vm-levels');
    levels.setAttribute('aria-hidden', 'true');
    const levelNodes = [];
    for (let i = 0; i < LEVEL_BARS; i += 1) {
      const b = el('span');
      levels.append(b);
      levelNodes.push(b);
    }
    const timer = el('span', 'vm-timer', formatElapsed(0));
    meta.append(heading, levels, timer);

    const acts = el('div', 'vm-bar-acts');
    const stopBtn = el('button', 'vm-act-btn', 'Stop');
    stopBtn.type = 'button';
    stopBtn.addEventListener('click', () => session.stop());

    const insertBtn = el('button', 'vm-act-btn is-primary', 'Insert text');
    insertBtn.type = 'button';
    insertBtn.addEventListener('click', () => session.insertText());

    const retryBtn = el('button', 'vm-act-btn is-primary', 'Retry');
    retryBtn.type = 'button';
    retryBtn.addEventListener('click', () => session.retry());

    const cancelBtn = el('button', 'vm-act-btn', 'Cancel');
    cancelBtn.type = 'button';
    cancelBtn.addEventListener('click', () => session.cancel());

    acts.append(stopBtn, insertBtn, retryBtn, cancelBtn);
    top.append(meta, acts);

    const preview = el('p', 'vm-preview', '');
    preview.hidden = true;
    const errEl = el('div', 'vm-err-text', '');
    errEl.setAttribute('role', 'alert');
    errEl.hidden = true;

    bar.append(top, preview, errEl);
    if (!compact) {
      bar.append(el('span', 'vm-anchor-hint', 'Tap to toggle or hold (>=350ms) to talk. Inserts editable text at cursor via setRangeText() and dispatches input; never auto-sends.'));
    }
    return { bar, heading, levels, levelNodes, timer, stopBtn, insertBtn, retryBtn, cancelBtn, preview, errEl };
  }

  function renderSession(st, mic, barUi) {
    const rec = st.phase === 'recording';
    const busy = st.phase === 'starting' || st.phase === 'transcribing';
    const err = st.phase === 'error';
    const ready = st.phase === 'ready';

    mic.btn.classList.toggle('is-rec', rec);
    mic.btn.classList.toggle('is-busy', busy);
    mic.btn.classList.toggle('is-err', err);
    mic.btn.setAttribute('aria-pressed', String(rec));
    mic.btn.disabled = busy;
    mic.text.hidden = !rec;
    mic.text.textContent = rec ? 'Stop' : '';
    mic.btn.setAttribute('aria-label', rec ? 'Stop dictation' : 'Dictate');

    barUi.bar.hidden = st.phase === 'idle' && !st.notice;
    barUi.bar.classList.toggle('is-rec', rec);
    barUi.bar.classList.toggle('is-busy', busy);
    barUi.bar.classList.toggle('is-err', err);
    barUi.bar.classList.toggle('is-ok', ready || (st.phase === 'idle' && Boolean(st.notice)));

    const label = modeLabel(st.engine);
    if (st.phase === 'starting') barUi.heading.textContent = 'Starting microphone…';
    else if (rec) barUi.heading.textContent = `Listening (${label})`;
    else if (st.phase === 'transcribing') barUi.heading.textContent = `Transcribing (${label})…`;
    else if (ready) barUi.heading.textContent = `Ready (${label})`;
    else if (err) barUi.heading.textContent = `${label} error`;
    else barUi.heading.textContent = st.notice;

    barUi.levels.hidden = !rec;
    for (let i = 0; i < barUi.levelNodes.length; i += 1) {
      const h = Math.round(4 + (st.levels[i] || 0.15) * 12);
      barUi.levelNodes[i].style.height = `${h}px`;
    }
    barUi.timer.hidden = !rec && st.phase !== 'transcribing';
    barUi.timer.textContent = formatElapsed(st.elapsed);

    const shownText = `${st.transcript} ${st.interim}`.trim();
    barUi.preview.hidden = !shownText;
    barUi.preview.textContent = shownText;

    barUi.errEl.hidden = !err || !st.error;
    barUi.errEl.textContent = st.error || '';

    barUi.stopBtn.hidden = !rec;
    barUi.insertBtn.hidden = !shownText || busy;
    barUi.retryBtn.hidden = !err || !st.lastClip;
    barUi.cancelBtn.hidden = st.phase === 'idle';
  }

  function attach(input, opts = {}) {
    if (!input || input.dataset.voiceAttached === '1') return null;
    input.dataset.voiceAttached = '1';
    let micUi = null;
    let barUi = null;
    const session = createSession({
      key: opts.key || '',
      input,
      resolveTarget: opts.resolveTarget,
      getConfig: opts.getConfig,
      onUpdate: (st) => { if (micUi && barUi) renderSession(st, micUi, barUi); },
    });
    micUi = buildMicButton(session, opts.label || 'Dictate');
    if (opts.targetName) micUi.btn.dataset.voiceTarget = opts.targetName;
    barUi = buildBar(session, opts.compact !== false);
    if (opts.targetName) barUi.bar.dataset.voiceBar = opts.targetName;

    if (typeof opts.mountButton === 'function') opts.mountButton(micUi.btn);
    else if (input.parentNode) input.parentNode.insertBefore(micUi.btn, input.nextSibling);

    if (typeof opts.mountBar === 'function') opts.mountBar(barUi.bar);
    else if (input.parentNode) input.parentNode.insertBefore(barUi.bar, micUi.btn.nextSibling);

    renderSession(session.state, micUi, barUi);
    return {
      button: micUi.btn,
      bar: barUi.bar,
      session,
      destroy: () => {
        session.destroy();
        micUi.btn.remove();
        barUi.bar.remove();
        delete input.dataset.voiceAttached;
      },
    };
  }

  function mountInline(container, opts = {}) {
    const input = el('textarea', 'field vm-test-field');
    input.rows = 2;
    input.dataset.voiceNoAuto = '1';
    input.id = opts.inputId || 'vm-test-input';
    input.placeholder = opts.placeholder || 'Click the mic to test dictation — text inserts cleanly at cursor.';
    input.setAttribute('aria-label', opts.ariaLabel || 'Dictation test output');
    if (opts.value) input.value = opts.value;
    const row = el('div', 'vm-test-row');
    row.append(input);
    container.append(row);
    const handle = attach(input, {
      key: opts.key || 'voice-test',
      targetName: opts.targetName || 'voice-test',
      compact: false,
      getConfig: opts.getConfig,
      mountButton: (btn) => row.append(btn),
      mountBar: (bar) => container.append(bar),
    });
    return { input, row, ...handle };
  }

  const EDITOR_SPECS = [
    {
      sel: '#plan-brief',
      targetName: 'plan-brief',
      key: 'plan-brief',
      label: 'Dictate plan brief',
    },
    {
      sel: '#gh-refine-note',
      targetName: 'gh-refine-note',
      key: 'gh-refine-note',
      label: 'Dictate issue refine note',
    },
    {
      sel: '#plan-revise-input',
      targetName: 'plan-revise-input',
      key: 'plan-revise-input',
      label: 'Dictate revision note',
    },
    {
      sel: '#plan-picker-note-input',
      targetName: 'plan-picker-note-input',
      key: 'plan-picker-note-input',
      label: 'Dictate mockup note',
    },
    {
      sel: '.chat-input',
      targetName: 'terminal-chat',
      key: 'terminal-chat',
      label: 'Dictate chat message',
      mountButton: (btn, input) => {
        const cbox = input.closest('.chat-cbox');
        const cacts = cbox && cbox.querySelector('.chat-cacts');
        if (cacts) cacts.insertBefore(btn, cacts.firstChild);
        else if (input.parentNode) input.parentNode.insertBefore(btn, input.nextSibling);
      },
      mountBar: (bar, input) => {
        const comp = input.closest('.chat-comp');
        const cbox = input.closest('.chat-cbox');
        if (comp && cbox) comp.insertBefore(bar, cbox);
        else if (input.parentNode) input.parentNode.insertBefore(bar, input.nextSibling);
      },
    },
    {
      sel: '.custom-wrap > input.field',
      targetName: 'needs-custom',
      key: 'needs-custom',
      label: 'Dictate custom answer',
      mountBar: (bar, input) => {
        const wrap = input.closest('.custom-wrap');
        if (wrap && wrap.parentNode) wrap.parentNode.insertBefore(bar, wrap.nextSibling);
        else if (input.parentNode) input.parentNode.insertBefore(bar, input.nextSibling);
      },
    },
    {
      sel: '.dn-editor-text',
      targetName: 'diff-note',
      key: 'diff-note',
      label: 'Dictate diff note',
    },
    {
      sel: '.dn-custom-text',
      targetName: 'diff-custom-note',
      key: 'diff-custom-note',
      label: 'Dictate custom review note',
    },
  ];

  function pruneAutoHandles() {
    for (const entry of autoHandles) {
      if (!entry.input || !entry.input.isConnected) {
        autoHandles.delete(entry);
        entry.handle.destroy();
      }
    }
  }

  function scanAndAttach(root) {
    pruneAutoHandles();
    const scope = root && typeof root.querySelectorAll === 'function' ? root : document;
    EDITOR_SPECS.forEach((spec) => {
      const nodes = scope.querySelectorAll(spec.sel);
      nodes.forEach((node) => {
        if (!node || node.dataset.voiceAttached === '1' || node.dataset.voiceNoAuto === '1') return;
        const handle = attach(node, {
          key: spec.key,
          targetName: spec.targetName,
          label: spec.label,
          compact: true,
          resolveTarget: spec.sel.startsWith('#') ? () => document.querySelector(spec.sel) : () => node,
          mountButton: spec.mountButton ? (btn) => spec.mountButton(btn, node) : undefined,
          mountBar: spec.mountBar ? (bar) => spec.mountBar(bar, node) : undefined,
        });
        if (handle) autoHandles.add({ input: node, handle });
      });
    });
  }

  let observer = null;
  function startAutoAttach() {
    scanAndAttach(document);
    if (observer || typeof window.MutationObserver !== 'function') return;
    observer = new window.MutationObserver(() => scanAndAttach(document));
    observer.observe(document.body || document.documentElement, { childList: true, subtree: true });
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', startAutoAttach, { once: true });
  } else {
    startAutoAttach();
  }

  window.VOICE_MIC = {
    rules,
    requestJson,
    getConfig,
    saveConfig,
    transcribeWav,
    attach,
    mountInline,
    scanAndAttach,
    clearConfigCache,
  };
})();

// SPDX-License-Identifier: Apache-2.0
// Pure voice dictation rules and 16 kHz mono 16-bit PCM WAV encoder shared by parts/voice-mic.js
// and unit tests. Zero DOM dependency; loaded right before parts/voice-mic.js in index.html and terminal.html.
(() => {
  'use strict';

  const MAX_SECONDS = 120;
  const HOLD_MS = 350;
  const TARGET_RATE = 16000;

  const ENGINES = Object.freeze([
    Object.freeze({ id: 'browser', label: 'Browser (Instant)', short: 'Browser Speech' }),
    Object.freeze({ id: 'local', label: 'Local Host Whisper', short: 'Local Whisper' }),
    Object.freeze({ id: 'endpoint', label: 'OpenAI Endpoint', short: 'OpenAI Endpoint' }),
  ]);

  const LANGUAGES = Object.freeze([
    ['', 'Auto-detect'],
    ['en', 'English (en)'],
    ['en-US', 'English (US, en-US)'],
    ['en-GB', 'English (UK, en-GB)'],
    ['es', 'Spanish (es)'],
    ['fr', 'French (fr)'],
    ['de', 'German (de)'],
    ['pt', 'Portuguese (pt)'],
    ['it', 'Italian (it)'],
    ['nl', 'Dutch (nl)'],
    ['pl', 'Polish (pl)'],
    ['sv', 'Swedish (sv)'],
    ['ja', 'Japanese (ja)'],
    ['zh', 'Chinese (zh)'],
    ['ko', 'Korean (ko)'],
    ['ru', 'Russian (ru)'],
    ['ar', 'Arabic (ar)'],
    ['hi', 'Hindi (hi)'],
  ]);

  function modeLabel(engine) {
    const found = ENGINES.find((e) => e.id === engine);
    return found ? found.short : String(engine || 'Unknown');
  }

  function formatClock(sec) {
    const s = Math.max(0, Math.min(MAX_SECONDS, Math.floor(Number.isFinite(sec) ? sec : 0)));
    return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
  }

  function formatElapsed(sec) {
    return `${formatClock(sec)} / ${formatClock(MAX_SECONDS)}`;
  }

  function mixToMono(audioBuffer) {
    if (!audioBuffer || typeof audioBuffer.getChannelData !== 'function') {
      throw new Error('Decoded audio buffer is missing.');
    }
    const ch = Math.max(1, Number(audioBuffer.numberOfChannels) || 1);
    const len = Number(audioBuffer.length) || 0;
    if (len <= 0) throw new Error('Recording contains no audio samples.');
    if (ch === 1) return audioBuffer.getChannelData(0);
    const out = new Float32Array(len);
    for (let c = 0; c < ch; c += 1) {
      const data = audioBuffer.getChannelData(c);
      for (let i = 0; i < len; i += 1) out[i] += data[i];
    }
    for (let i = 0; i < len; i += 1) out[i] /= ch;
    return out;
  }

  function downsampleLinear(samples, inRate, outRate) {
    if (!samples || !samples.length) throw new Error('Recording contains no audio samples.');
    if (!Number.isFinite(inRate) || inRate <= 0 || !Number.isFinite(outRate) || outRate <= 0) {
      throw new Error('Audio sample rate is invalid.');
    }
    if (inRate === outRate) return samples;
    const ratio = inRate / outRate;
    const outLen = Math.max(1, Math.round(samples.length / ratio));
    const out = new Float32Array(outLen);
    for (let i = 0; i < outLen; i += 1) {
      const pos = i * ratio;
      const idx = Math.floor(pos);
      const frac = pos - idx;
      const a = samples[idx] || 0;
      const b = idx + 1 < samples.length ? samples[idx + 1] : a;
      out[i] = a + (b - a) * frac;
    }
    return out;
  }

  function writeAscii(view, offset, str) {
    for (let i = 0; i < str.length; i += 1) view.setUint8(offset + i, str.charCodeAt(i));
  }

  function encodeWav16kMono(samples) {
    if (!samples || !samples.length) throw new Error('Recording contains no audio samples.');
    const numSamples = samples.length;
    const dataBytes = numSamples * 2;
    const buf = new ArrayBuffer(44 + dataBytes);
    const view = new DataView(buf);
    writeAscii(view, 0, 'RIFF');
    view.setUint32(4, 36 + dataBytes, true);
    writeAscii(view, 8, 'WAVE');
    writeAscii(view, 12, 'fmt ');
    view.setUint32(16, 16, true); // PCM chunk size
    view.setUint16(20, 1, true); // PCM format
    view.setUint16(22, 1, true); // mono
    view.setUint32(24, TARGET_RATE, true);
    view.setUint32(28, TARGET_RATE * 2, true); // byte rate
    view.setUint16(32, 2, true); // block align
    view.setUint16(34, 16, true); // bits per sample
    writeAscii(view, 36, 'data');
    view.setUint32(40, dataBytes, true);
    let off = 44;
    for (let i = 0; i < numSamples; i += 1) {
      const s = Math.max(-1, Math.min(1, samples[i] || 0));
      view.setInt16(off, s < 0 ? Math.round(s * 0x8000) : Math.round(s * 0x7fff), true);
      off += 2;
    }
    return new Uint8Array(buf);
  }

  function bytesToBase64(bytes) {
    const u8 = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
    const chunk = 0x8000;
    const parts = [];
    for (let i = 0; i < u8.length; i += chunk) {
      parts.push(String.fromCharCode(...u8.subarray(i, i + chunk)));
    }
    if (typeof window !== 'undefined' && typeof window.btoa === 'function') {
      return window.btoa(parts.join(''));
    }
    throw new Error('Base64 encoding (window.btoa) is unavailable.');
  }

  function insertPlan(value, start, end, rawText, maxLength) {
    const cur = typeof value === 'string' ? value : '';
    const clean = String(rawText || '').trim();
    if (!clean) return null;
    const s = Number.isInteger(start) ? Math.max(0, Math.min(cur.length, start)) : cur.length;
    const e = Number.isInteger(end) ? Math.max(s, Math.min(cur.length, end)) : s;
    const needsSpace = s > 0 && !/\s/.test(cur[s - 1]) && !/^[,.;:!?\])]/.test(clean);
    let insert = needsSpace ? ` ${clean}` : clean;
    let truncated = false;
    if (Number.isInteger(maxLength) && maxLength > 0) {
      const kept = cur.length - (e - s);
      const avail = Math.max(0, maxLength - kept);
      if (insert.length > avail) {
        insert = insert.slice(0, avail);
        truncated = true;
      }
    }
    const nextPos = s + insert.length;
    return { insert, start: s, end: e, nextStart: nextPos, nextEnd: nextPos, truncated };
  }

  function engineErrorText(engine, detail, status) {
    const label = modeLabel(engine);
    const msg = String(detail || '').trim();
    if (status === 409) {
      return msg || `${label}: host transcription is disabled for this engine.`;
    }
    if (msg) return `${label} failed: ${msg}`;
    return `${label} failed${status ? ` (HTTP ${status})` : ''}.`;
  }

  const rules = Object.freeze({
    MAX_SECONDS,
    HOLD_MS,
    TARGET_RATE,
    ENGINES,
    LANGUAGES,
    modeLabel,
    formatClock,
    formatElapsed,
    mixToMono,
    downsampleLinear,
    encodeWav16kMono,
    bytesToBase64,
    insertPlan,
    engineErrorText,
  });

  if (typeof window !== 'undefined') window.VOICE_MIC_RULES = rules;
})();

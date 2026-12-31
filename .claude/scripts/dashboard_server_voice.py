# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: host voice configuration (GET/POST /api/voice/config) and transcription
# (POST /api/voice/transcribe). Stores host settings outside checkouts in 0600 dashboard-voice.json beside AUTH.
# Supports browser (default), local (whisper-cli, mlx_whisper, faster-whisper with HF_HUB_OFFLINE=1), and
# OpenAI-compatible HTTPS endpoints (loopback HTTP allowed), with no silent fallback between engines.
import base64
import binascii
import errno
import io
import ipaddress
import json
import os
import re
import secrets
import shutil
import ssl
import stat
import subprocess
import tempfile
import threading
import urllib.error
import urllib.parse
import urllib.request
import wave

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term_grants as _term_grants
import dashboard_server_tracker as _tracker
import dashboard_server_webpush as _webpush
from cryptography.fernet import InvalidToken

ENGINES = frozenset({'browser', 'local', 'endpoint'})
ALLOWED_LOCAL_CMDS = frozenset({'whisper-cli', 'mlx_whisper', 'faster-whisper'})
CONFIG_KEYS = frozenset({'engine', 'localCmd', 'localModel', 'endpointUrl', 'model', 'apiKeyRef', 'apiKey', 'language'})
TRANSCRIBE_JSON_KEYS = frozenset({'audio', 'language', 'mime'})
DEFAULT_MODEL = 'whisper-1'
MAX_VOICE_CONFIG_BODY = 16384
MAX_WAV_BYTES = int(5.2 * 1024 * 1024)  # 5.2 MiB (matches issue limit for 120 s 16 kHz mono 16-bit WAV + header margin)
MAX_JSON_TRANSCRIBE_BODY = 4 * ((MAX_WAV_BYTES + 2) // 3) + 4096
MAX_WAV_SECONDS = 120.0
WAV_SAMPLE_RATE = 16000
WAV_CHANNELS = 1
WAV_SAMPLE_WIDTH = 2
VOICE_TIMEOUT_SEC = 90
MAX_ENDPOINT_RESPONSE_BYTES = 1 << 20
MAX_URL_LEN = 2048
MAX_API_KEY_LEN = 512

_LANG_RE = re.compile(r'^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$')
_MODEL_RE = re.compile(r'^[A-Za-z0-9._:/-]{1,128}$')
_ENV_REF_RE = re.compile(r'^[A-Z_][A-Z0-9_]{0,63}$')
_REDIRECT_CODES = frozenset({301, 302, 303, 307, 308})
_NO_STORE = {'Cache-Control': 'no-store'}

_CONFIG_LOCK = threading.Lock()
_LOCAL_JOB_LOCK = threading.Lock()


class _VoiceError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def config_path():
    return os.path.join(os.path.dirname(_base.AUTH), 'dashboard-voice.json')


def _default_config():
    return {
        'engine': 'browser',
        'localCmd': '',
        'localModel': '',
        'endpointUrl': '',
        'model': DEFAULT_MODEL,
        'apiKeyRef': '',
        'encryptedKey': '',
        'language': '',
    }


def _resolve_local_cmd(cmd):
    """Return executable path if cmd is an allowed local Whisper CLI (absolute path or on PATH), else None."""
    if not isinstance(cmd, str) or not cmd or _tracker._has_ctrl(cmd) or any(c.isspace() for c in cmd):
        return None
    if os.path.basename(cmd) not in ALLOWED_LOCAL_CMDS:
        return None
    if os.sep in cmd:
        if not os.path.isabs(cmd) or '..' in cmd.split(os.sep):
            return None
        return cmd if os.path.isfile(cmd) and os.access(cmd, os.X_OK) else None
    return shutil.which(cmd)


def _validate_endpoint_url(url):
    """Return True if url is HTTPS, or loopback HTTP, without credentials, fragments, or whitespace/control chars."""
    if not isinstance(url, str) or not url or len(url) > MAX_URL_LEN:
        return False
    if ' ' in url or _tracker._has_ctrl(url):
        return False
    try:
        parsed = urllib.parse.urlsplit(url)
        _ = parsed.port
    except ValueError:
        return False
    if parsed.username is not None or parsed.password is not None or parsed.fragment:
        return False
    host = parsed.hostname
    if not host:
        return False
    if parsed.scheme == 'https':
        return True
    if parsed.scheme == 'http':
        if host == 'localhost':
            return True
        try:
            return ipaddress.ip_address(host).is_loopback
        except ValueError:
            return False
    return False


def _validate_language(lang):
    if not isinstance(lang, str):
        raise _VoiceError(400, 'language must be a string')
    if lang and _LANG_RE.fullmatch(lang) is None:
        raise _VoiceError(400, 'language must be a BCP-47 tag like "en" or "en-US"')
    return lang


def _read_config():
    """Return (config_dict, configured_bool). Absent file yields browser default; corrupt/symlink fails closed."""
    path = config_path()
    try:
        st = os.lstat(path)
    except OSError as err:
        if err.errno == errno.ENOENT:
            return _default_config(), False
        raise _VoiceError(500, f'cannot read voice config: {err.strerror or err}') from None
    if not stat.S_ISREG(st.st_mode):
        raise _VoiceError(500, 'voice config must be a regular file')
    try:
        raw = _term_grants._term_read_json_strict(path, None)
    except OSError as err:
        if err.errno == errno.ENOENT:
            return _default_config(), False
        raise _VoiceError(500, f'cannot read voice config: {err.strerror or err}') from None
    if not isinstance(raw, dict):
        raise _VoiceError(500, 'voice config is malformed JSON')
    cfg = _default_config()
    engine = raw.get('engine')
    if engine not in ENGINES:
        raise _VoiceError(500, 'voice config has an invalid engine')
    cfg['engine'] = engine
    for key in ('localCmd', 'localModel', 'endpointUrl', 'model', 'apiKeyRef', 'encryptedKey', 'language'):
        if key in raw:
            if not isinstance(raw[key], str):
                raise _VoiceError(500, f'voice config field {key} must be a string')
            cfg[key] = raw[key]
    if not cfg['model']:
        cfg['model'] = DEFAULT_MODEL
    return cfg, True


def _public_config(cfg, configured):
    """Build masked API view of voice config; never includes raw keys, ciphertext, or env values."""
    ref = cfg['apiKeyRef']
    has_key = bool(os.environ.get(ref)) if ref else bool(cfg['encryptedKey'])
    return {
        'engine': cfg['engine'],
        'language': cfg['language'],
        'localCmd': cfg['localCmd'],
        'localModel': cfg['localModel'],
        'localAvailable': _resolve_local_cmd(cfg['localCmd']) is not None if cfg['localCmd'] else False,
        'endpointUrl': cfg['endpointUrl'],
        'model': cfg['model'],
        'apiKeyRef': ref,
        'hasApiKey': has_key,
        'apiKeyMasked': '****' if has_key else '',
        'configured': configured,
    }


def _encrypt_api_key(api_key):
    os.makedirs(os.path.dirname(_auth.MFA_KEY), mode=0o700, exist_ok=True)
    return _auth.mfa_key(create=True).encrypt(api_key.encode('utf-8')).decode('ascii')


def _decrypt_api_key(token):
    try:
        return _auth.mfa_key(create=False).decrypt(token.encode('ascii')).decode('utf-8')
    except (OSError, InvalidToken, ValueError) as err:
        raise _VoiceError(500, f'cannot decrypt configured voice API key: {err.__class__.__name__}') from None


def _resolve_api_key(cfg):
    ref = cfg['apiKeyRef']
    if ref:
        val = os.environ.get(ref, '')
        if not val:
            raise _VoiceError(503, f'voice API key env var {ref} is not set')
        if _tracker._has_ctrl(val):
            raise _VoiceError(500, f'voice API key env var {ref} contains control characters')
        return val
    if cfg['encryptedKey']:
        return _decrypt_api_key(cfg['encryptedKey'])
    return ''


def _validate_config_update(body, existing):
    err = _base.check_extra(body, CONFIG_KEYS)
    if err:
        raise _VoiceError(400, err)
    engine = body.get('engine')
    if engine not in ENGINES:
        raise _VoiceError(400, 'engine must be "browser", "local", or "endpoint"')
    cfg = dict(existing)
    cfg['engine'] = engine
    if 'language' in body:
        cfg['language'] = _validate_language(body['language'])
    if 'localCmd' in body:
        cmd = body['localCmd']
        if not isinstance(cmd, str):
            raise _VoiceError(400, 'localCmd must be a string')
        if cmd and os.path.basename(cmd) not in ALLOWED_LOCAL_CMDS:
            raise _VoiceError(400, 'localCmd must be whisper-cli, mlx_whisper, or faster-whisper')
        if cmd and (_tracker._has_ctrl(cmd) or any(c.isspace() for c in cmd) or (os.sep in cmd and (not os.path.isabs(cmd) or '..' in cmd.split(os.sep)))):
            raise _VoiceError(400, 'localCmd must be a command name or clean absolute path')
        cfg['localCmd'] = cmd
    if 'localModel' in body:
        lm = body['localModel']
        if not isinstance(lm, str) or len(lm) > 512 or _tracker._has_ctrl(lm) or lm.startswith('-'):
            raise _VoiceError(400, 'localModel must be a non-flag path or model name without control characters')
        cfg['localModel'] = lm
    if 'endpointUrl' in body:
        url = body['endpointUrl']
        if not isinstance(url, str):
            raise _VoiceError(400, 'endpointUrl must be a string')
        if url and not _validate_endpoint_url(url):
            raise _VoiceError(400, 'endpointUrl must use https (or loopback http) with no credentials or fragment')
        cfg['endpointUrl'] = url
    if 'model' in body:
        model = body['model']
        if not isinstance(model, str) or (model and _MODEL_RE.fullmatch(model) is None):
            raise _VoiceError(400, 'model must be 1 to 128 safe characters')
        cfg['model'] = model or DEFAULT_MODEL
    if 'apiKeyRef' in body:
        ref = body['apiKeyRef']
        if not isinstance(ref, str) or (ref and _ENV_REF_RE.fullmatch(ref) is None):
            raise _VoiceError(400, 'apiKeyRef must be an uppercase env variable name')
        cfg['apiKeyRef'] = ref
        if ref:
            cfg['encryptedKey'] = ''
    if 'apiKey' in body:
        key = body['apiKey']
        if not isinstance(key, str) or len(key) > MAX_API_KEY_LEN or _tracker._has_ctrl(key):
            raise _VoiceError(400, 'apiKey must be a string up to 512 characters without control characters')
        if key:
            cfg['encryptedKey'] = _encrypt_api_key(key)
            cfg['apiKeyRef'] = ''
        else:
            cfg['encryptedKey'] = ''
    if engine == 'local':
        if not cfg['localCmd']:
            raise _VoiceError(400, 'localCmd is required when engine is "local"')
        if _resolve_local_cmd(cfg['localCmd']) is None:
            raise _VoiceError(400, f'local transcriber {cfg["localCmd"]} was not found or is not executable')
    if engine == 'endpoint':
        if not cfg['endpointUrl']:
            raise _VoiceError(400, 'endpointUrl is required when engine is "endpoint"')
        if not _validate_endpoint_url(cfg['endpointUrl']):
            raise _VoiceError(400, 'endpointUrl must use https (or loopback http) with no credentials or fragment')
    return cfg


def _validate_wav(data):
    """Validate 16 kHz mono 16-bit PCM WAV bytes within size and duration limits."""
    if not data:
        raise _VoiceError(400, 'audio payload is empty')
    if len(data) > MAX_WAV_BYTES:
        raise _VoiceError(413, 'audio payload exceeds 5.2 MiB limit')
    if len(data) < 44 or data[:4] != b'RIFF' or data[8:12] != b'WAVE':
        raise _VoiceError(400, 'audio must be a valid RIFF/WAVE file')
    try:
        with wave.open(io.BytesIO(data), 'rb') as wf:
            channels = wf.getnchannels()
            width = wf.getsampwidth()
            rate = wf.getframerate()
            frames = wf.getnframes()
            if channels != WAV_CHANNELS:
                raise _VoiceError(400, 'WAV audio must be mono (1 channel)')
            if rate != WAV_SAMPLE_RATE:
                raise _VoiceError(400, 'WAV audio must be 16000 Hz')
            if width != WAV_SAMPLE_WIDTH:
                raise _VoiceError(400, 'WAV audio must be 16-bit PCM')
            if frames <= 0:
                raise _VoiceError(400, 'WAV audio contains no frames')
            if frames / rate > MAX_WAV_SECONDS:
                raise _VoiceError(413, 'WAV audio exceeds 120 second limit')
            pcm = wf.readframes(frames)
    except (wave.Error, EOFError) as err:
        raise _VoiceError(400, f'invalid WAV audio: {err}') from None
    if len(pcm) != frames * channels * width:
        raise _VoiceError(400, 'WAV audio is truncated')


def _read_transcribe_request(handler):
    """Parse MIME, Content-Length, and WAV bytes (plus optional language override) from POST /api/voice/transcribe."""
    ctype = handler.headers.get('Content-Type', '').split(';', 1)[0].strip().lower()
    if ctype not in ('application/json', 'audio/wav'):
        raise _VoiceError(415, 'Content-Type must be application/json or audio/wav')
    length_raw = handler.headers.get('Content-Length', '')
    if not length_raw.isdigit():
        raise _VoiceError(400, 'Content-Length header is required')
    length = int(length_raw)
    limit = MAX_JSON_TRANSCRIBE_BODY if ctype == 'application/json' else MAX_WAV_BYTES
    if length > limit:
        raise _VoiceError(413, 'request body exceeds size limit')
    raw = handler.rfile.read(length)
    if len(raw) != length:
        raise _VoiceError(400, 'incomplete request body')
    if ctype == 'audio/wav':
        qs = urllib.parse.parse_qs(urllib.parse.urlsplit(handler.path).query)
        lang_list = qs.get('language')
        lang = _validate_language(lang_list[0]) if lang_list else None
        return raw, lang
    try:
        body = json.loads(raw.decode('utf-8'))
    except (UnicodeDecodeError, ValueError):
        raise _VoiceError(400, 'request body must be valid JSON') from None
    if not isinstance(body, dict):
        raise _VoiceError(400, 'request body must be a JSON object')
    err = _base.check_extra(body, TRANSCRIBE_JSON_KEYS)
    if err:
        raise _VoiceError(400, err)
    if 'mime' in body and body['mime'] != 'audio/wav':
        raise _VoiceError(415, 'mime must be audio/wav')
    audio_b64 = body.get('audio')
    if not isinstance(audio_b64, str) or not audio_b64:
        raise _VoiceError(400, 'audio must be a non-empty base64 string')
    try:
        wav_bytes = base64.b64decode(audio_b64, validate=True)
    except (binascii.Error, ValueError):
        raise _VoiceError(400, 'audio is not valid base64') from None
    lang = _validate_language(body['language']) if 'language' in body else None
    return wav_bytes, lang


def _local_argv(resolved, wav_path, tmp_dir, model, lang):
    name = os.path.basename(resolved)
    if name == 'whisper-cli':
        argv = [resolved, '-nt', '-f', wav_path]
        if model:
            argv += ['-m', model]
        if lang:
            argv += ['-l', lang]
        return argv
    flag_fmt = '--output-format' if name == 'mlx_whisper' else '--output_format'
    flag_dir = '--output-dir' if name == 'mlx_whisper' else '--output_dir'
    argv = [resolved, wav_path, flag_fmt, 'txt', flag_dir, tmp_dir]
    if model:
        argv += ['--model', model]
    if lang:
        argv += ['--language', lang]
    return argv


def _transcribe_local(cfg, wav_bytes, lang):
    resolved = _resolve_local_cmd(cfg['localCmd'])
    if resolved is None:
        raise _VoiceError(503, f'local transcriber {cfg["localCmd"] or "(unset)"} is not available')
    if not _LOCAL_JOB_LOCK.acquire(blocking=False):
        raise _VoiceError(429, 'a local transcription is already running; try again shortly')
    tmp_dir = None
    try:
        tmp_dir = tempfile.mkdtemp(prefix='conveyor-voice-')
        os.chmod(tmp_dir, 0o700)
        wav_path = os.path.join(tmp_dir, 'audio.wav')
        nofollow = getattr(os, 'O_NOFOLLOW', 0)
        fd = os.open(wav_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | nofollow, 0o600)
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, 'wb') as f:
                fd = -1
                f.write(wav_bytes)
        finally:
            if fd >= 0:
                os.close(fd)
        argv = _local_argv(resolved, wav_path, tmp_dir, cfg['localModel'], lang)
        env = dict(os.environ, HF_HUB_OFFLINE='1')
        try:
            run = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=VOICE_TIMEOUT_SEC, check=False, shell=False)
        except subprocess.TimeoutExpired:
            raise _VoiceError(504, f'local transcription timed out after {VOICE_TIMEOUT_SEC} s') from None
        except OSError as err:
            raise _VoiceError(502, f'could not start local transcriber: {err.strerror or err}') from None
        if run.returncode != 0:
            last = (run.stderr.strip().splitlines() or [f'exit {run.returncode}'])[-1]
            raise _VoiceError(502, f'local transcription failed: {last}')
        txt_path = os.path.join(tmp_dir, 'audio.txt')
        if os.path.basename(resolved) in ('mlx_whisper', 'faster-whisper') and os.path.isfile(txt_path):
            with open(txt_path, encoding='utf-8', errors='replace') as f:
                return f.read().strip()
        return run.stdout.strip()
    finally:
        if tmp_dir is not None:
            shutil.rmtree(tmp_dir, ignore_errors=True)
        _LOCAL_JOB_LOCK.release()


def _encode_multipart(wav_bytes, model, lang):
    boundary = f'----ConveyorVoice{secrets.token_hex(16)}'
    b = boundary.encode('ascii')
    parts = [
        b'--' + b + b'\r\n'
        b'Content-Disposition: form-data; name="file"; filename="audio.wav"\r\n'
        b'Content-Type: audio/wav\r\n\r\n' + wav_bytes + b'\r\n',
        b'--' + b + b'\r\n'
        b'Content-Disposition: form-data; name="model"\r\n\r\n' + model.encode('utf-8') + b'\r\n',
    ]
    if lang:
        parts.append(
            b'--' + b + b'\r\n'
            b'Content-Disposition: form-data; name="language"\r\n\r\n' + lang.encode('utf-8') + b'\r\n'
        )
    parts.append(b'--' + b + b'--\r\n')
    return b''.join(parts), f'multipart/form-data; boundary={boundary}'


def _ssl_context():
    return ssl.create_default_context()


def _build_opener():
    return urllib.request.build_opener(_webpush._NoRedirect, urllib.request.HTTPSHandler(context=_ssl_context()))


def _transcribe_endpoint(cfg, wav_bytes, lang):
    url = cfg['endpointUrl']
    if not _validate_endpoint_url(url):
        raise _VoiceError(500, 'configured voice endpointUrl is invalid')
    api_key = _resolve_api_key(cfg)
    body, content_type = _encode_multipart(wav_bytes, cfg['model'] or DEFAULT_MODEL, lang)
    headers = {'Content-Type': content_type, 'Content-Length': str(len(body))}
    if api_key:
        headers['Authorization'] = f'Bearer {api_key}'
    req = urllib.request.Request(url, data=body, headers=headers, method='POST')
    opener = _build_opener()
    try:
        with opener.open(req, timeout=VOICE_TIMEOUT_SEC) as resp:
            if resp.status in _REDIRECT_CODES:
                raise _VoiceError(502, 'voice endpoint redirected; redirects are refused')
            raw = resp.read(MAX_ENDPOINT_RESPONSE_BYTES + 1)
    except urllib.error.HTTPError as err:
        code = err.code
        err.close()
        if code in _REDIRECT_CODES:
            raise _VoiceError(502, 'voice endpoint redirected; redirects are refused') from None
        raise _VoiceError(502, f'voice endpoint returned HTTP {code}') from None
    except (OSError, ValueError) as err:
        raise _VoiceError(502, f'voice endpoint request failed: {err.__class__.__name__}') from None
    if len(raw) > MAX_ENDPOINT_RESPONSE_BYTES:
        raise _VoiceError(502, 'voice endpoint response exceeded size limit')
    try:
        data = json.loads(raw.decode('utf-8'))
    except (UnicodeDecodeError, ValueError):
        raise _VoiceError(502, 'voice endpoint returned invalid JSON') from None
    if not isinstance(data, dict) or not isinstance(data.get('text'), str):
        raise _VoiceError(502, 'voice endpoint response missing text field')
    return data['text']


def handle_get_config(handler):
    """GET /api/voice/config: authenticated read of active engine, language, and masked host config."""
    if not handler.authed():
        return handler.reply(401, 'log in to read voice settings')
    try:
        cfg, configured = _read_config()
    except _VoiceError as err:
        return handler.json_reply(err.code, {'error': str(err)}, _NO_STORE)
    return handler.json_reply(200, _public_config(cfg, configured), _NO_STORE)


def handle_post_config(handler):
    """POST /api/voice/config: admin + own_page() update of host voice config saved to 0600 dashboard-voice.json."""
    if not handler.own_page():
        return handler.send_error(403)
    user = handler.authed()
    if not user:
        return handler.reply(401, 'log in to configure voice')
    if not _auth.is_admin(user):
        return handler.reply(403, 'only an admin changes voice settings')
    body = handler.json_body(MAX_VOICE_CONFIG_BODY)
    if body is None:
        return None
    if handler.authed() != user or not _auth.is_admin(user):
        return handler.reply(401, 'log in to configure voice')
    try:
        with _CONFIG_LOCK:
            existing, _ = _read_config()
            updated = _validate_config_update(body, existing)
            _term_grants._term_write_json_atomic(config_path(), updated)
    except _VoiceError as err:
        return handler.json_reply(err.code, {'error': str(err)}, _NO_STORE)
    except OSError as err:
        return handler.json_reply(500, {'error': f'could not save voice config: {err.strerror or err}'}, _NO_STORE)
    return handler.json_reply(200, _public_config(updated, True), _NO_STORE)


def handle_post_transcribe(handler):
    """POST /api/voice/transcribe: authenticated + own_origin_ok() transcription with no silent engine fallback."""
    if not handler.own_origin():
        return handler.send_error(403)
    user = handler.authed()
    if not user:
        return handler.reply(401, 'log in to transcribe audio')
    try:
        wav_bytes, req_lang = _read_transcribe_request(handler)
        if handler.authed() != user:
            return handler.reply(401, 'log in to transcribe audio')
        _validate_wav(wav_bytes)
        cfg, _ = _read_config()
        lang = cfg['language'] if req_lang is None else req_lang
        engine = cfg['engine']
        if engine == 'browser':
            raise _VoiceError(409, 'voice engine is set to browser; host transcription is disabled')
        if engine == 'local':
            text = _transcribe_local(cfg, wav_bytes, lang)
        elif engine == 'endpoint':
            text = _transcribe_endpoint(cfg, wav_bytes, lang)
        else:
            raise _VoiceError(500, 'voice config has an invalid engine')
    except _VoiceError as err:
        return handler.json_reply(err.code, {'error': str(err)}, _NO_STORE)
    return handler.json_reply(200, {'text': text}, _NO_STORE)

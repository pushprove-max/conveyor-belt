# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: splits a Chat message and its attachments into the pastes that
# dashboard_server_term_chat_io.py sends to a terminal.
import os

import dashboard_server_base as _base

TERM_CHAT_IMAGE_EXTS = (
    frozenset(f'.{ext}' for ext in _base.SHOT_TYPES)
    | frozenset({'.jpeg', '.bmp', '.tif', '.tiff', '.svg', '.heic', '.heif'})
)


def _is_image_attachment(path):
    return os.path.splitext(path)[1].lower() in TERM_CHAT_IMAGE_EXTS


def _has_image_attachment(attachments):
    return any(_is_image_attachment(p) for p in attachments)


def _compose_payload(text, attachments):
    parts = []
    if text:
        parts.append(text)
    parts.extend(attachments)
    return '\n'.join(parts)


def _compose_pastes(text, attachments):
    """Split image paths into standalone pastes with a trailing space (matching Term), before text/files."""
    images = [p for p in attachments if _is_image_attachment(p)]
    files = [p for p in attachments if not _is_image_attachment(p)]
    pastes = [f'{path} ' for path in images]
    body = _compose_payload(text, files)
    if body:
        pastes.append(body)
    return pastes

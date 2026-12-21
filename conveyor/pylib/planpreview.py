# SPDX-License-Identifier: Apache-2.0
"""Disposable mockup pages. Only whole messages and accounting reach planwatch."""
import hashlib
import json
import logging
import os
import re
import select
import sys
import time
from html.parser import HTMLParser
from pathlib import Path

from .planreads import Reads, _Activity
from .snapshot.facts import writeatomic
from .watch import iso

START = re.compile(rb"<!doctype\s+html\b|<html(?=[\s>])", re.IGNORECASE)


class Page(HTMLParser):
    def __init__(self, text):
        super().__init__()
        self.styled = self.body = False
        self.end = 0
        self.text = text
        self.lines = [0] + [m.end() for m in re.finditer("\n", text)]
        self.feed(text)

    def position(self):
        line, column = self.getpos()
        return self.lines[line - 1] + column

    def handle_starttag(self, tag, attrs):
        if tag == "body":
            self.body = True
        if self.body and self.styled and tag not in ("style", "script"):
            self.end = self.position() + len(self.get_starttag_text() or "")

    def handle_endtag(self, tag):
        if tag == "style" and self.cdata_elem == "style":
            self.styled = True
        if self.styled and self.body:
            self.end = self.text.index(">", self.position()) + 1


class Preview:
    def __init__(self, base, limit, checkout):
        self.base = base
        self.reader = Reads(checkout)
        self.activity = _Activity(checkout)
        # Keep Reads in self.reader as the sole read counter so events are not parsed twice.
        self.activity.reader = None
        self.reads = 0
        self.files = []
        self.meta: dict = {"run": int(Path(base).name)}
        self.limit = limit
        self.seq = 0
        self.after = 0
        self.text = bytearray()
        self.started = False
        self.size = 0
        self.pending = False

    def describe(self):
        self.meta["activity"] = {
            "reads": self.reads,
            "files": self.files,
            "phase": self.activity.phase,
            "recent": self.activity.recent,
        }
        if not writeatomic(self.base + ".preview.json", json.dumps(self.meta)):
            raise OSError("cannot publish preview descriptor")

    def publish(self, page):
        data = page.encode()
        self.seq += 1
        self.meta.update(seq=self.seq, bytes=len(data), sha256=hashlib.sha256(data).hexdigest(), at=iso())
        if not writeatomic(self.base + ".preview.html", page):
            raise OSError("cannot publish preview")
        self.describe()
        self.size = len(data)
        self.after = time.monotonic() + 2

    def flush(self):
        self.pending = False
        text = self.text.decode()
        page = text[:Page(text).end]
        if len(page.encode()) > self.size:
            self.publish(page)

    def append(self, delta):
        if len(self.text) > self.limit:
            return
        self.text.extend(delta.encode())
        if not self.started:
            start = START.search(self.text)
            if not start:
                return
            del self.text[:start.start()]
            self.started = True
        self.pending = len(self.text) <= self.limit

    def record(self, e, markup=False):
        dirty = False
        for files in self.reader.files(e):
            self.reads += 1
            self.files = (self.files + files)[-5:]
            dirty = True
        prev_phase = self.activity.phase
        prev_recent = list(self.activity.recent)
        if markup:
            # Once the mockup HTML has started, later text deltas are page markup, not status prose.
            self.activity.phase = "writing"
        else:
            self.activity.feed(e)
        if dirty or self.activity.phase != prev_phase or self.activity.recent != prev_recent:
            self.describe()

    def event(self, e):
        step = e.get("step_update") or {}
        stream = e.get("event") if e.get("type") == "stream_event" else {}
        if (step.get("step_type") == "tool" or e.get("type") == "tool_use"
                or (e.get("type") == "item.completed" and e["item"]["type"] == "command_execution")
                or stream.get("content_block", {}).get("type") == "tool_use"
                or (e.get("type") == "assistant" and any(
                    c.get("type") == "tool_use" for c in e["message"]["content"]))):
            self.record(e)
            if self.text:
                self.text.clear()
                self.started = False
                self.pending = False
                if self.size:
                    self.publish("")
            return False
        if e.get("type") == "item.delta":
            delta = e["item"]["delta"]
        elif step.get("step_type") == "agent_response":
            delta = step.get("text_delta")
        else:
            delta = stream.get("delta", {}).get("text")
        self.record(e, markup=isinstance(delta, str) and self.started)
        if not isinstance(delta, str):
            return False
        self.append(delta)
        # A DONE step may also carry the only usage for this response.
        return "usage" not in step and "usage" not in e

    def consume(self, line):
        try:
            event = json.loads(line)
        except ValueError:
            return False
        return isinstance(event, dict) and self.event(event)

    def delay(self):
        if self.pending:
            remaining = self.after - time.monotonic()
            if remaining > 0:
                return remaining
            self.flush()
        return None


def filter_stream(preview):
    buf = bytearray()
    while True:
        delay = None
        if preview:
            try:
                delay = preview.delay()
            except Exception:
                logging.getLogger(__name__).exception("Preview stopped")
                preview = None
        if not select.select([0], [], [], delay)[0]:
            continue
        chunk = os.read(0, 65536)
        if not chunk:
            sys.stdout.buffer.write(buf)
            return
        buf.extend(chunk)
        lines = buf.split(b"\n")
        buf = lines.pop()
        for line in lines:
            if preview:
                try:
                    if preview.consume(line):
                        # plan list reads the output mtime even while we withhold deltas.
                        os.utime(preview.base + ".out")
                        continue
                except Exception:
                    logging.getLogger(__name__).exception("Preview stopped")
                    preview = None
            sys.stdout.buffer.write(line + b"\n")
            sys.stdout.buffer.flush()


if __name__ == "__main__":
    filter_stream(Preview(sys.argv[1], int(sys.argv[2]), sys.argv[3]))

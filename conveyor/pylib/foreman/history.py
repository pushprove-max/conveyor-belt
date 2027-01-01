# SPDX-License-Identifier: Apache-2.0
"""Terminal turns. All reads, settlements and writes run under claim.lock."""
import hashlib
import json
import os
import re
import sys
import time

from .. import nofollow
from ..tables import flushed
from . import (
    actions,
    common,
    common_claim,
    delivery,
    files,
    filing_plan,
    note,
    picker,
    procedures,
    step,
    stop,
    terminal_filing,
)

LIMIT = 16_777_216
MAX_LINE_BYTES = 16_777_216
MAX_FILE_BYTES = 32 * 1024 * 1024
DISPLAY_NAME = "turns-display.jsonl"
DISPLAY_LIMIT = 4 * 1024 * 1024
DISPLAY_MAX_ROWS = 5000
FIELDS = {"seq", "mark", "turn", "utc", "kind", "data"}
SECRET = re.compile(files.PRIVATE.pattern + r"|authorization['\"]?\s*[:=]|\bsk-[\w-]+")
PRIVATE_OUTPUT = re.compile(SECRET.pattern + r"|\b(?:reasoning|thinking|stdout|stderr)['\"]?\s*[:=]")


def private_output(value):
    """Check the original text before JSON escaping can hide credential separators."""
    if isinstance(value, dict):
        return any(private_output(item) for item in value.values())
    if isinstance(value, list):
        return any(private_output(item) for item in value)
    return isinstance(value, str) and bool(PRIVATE_OUTPUT.search(value))


def _line(row):
    return (json.dumps(row, allow_nan=False) + "\n").encode("ascii")


def _request(data):
    if not isinstance(data, dict):
        return False
    if "sha256" in data:
        standing = "standing" in data
        return (actions.valid(data.get("act")) and actions.valid_files(data)
                and (not standing or data["act"]["verb"] in actions.STANDING and data["act"]["rulingId"] is None)
                and data == actions.receipt(data["act"], data.get("files"), data.get("target"), standing=standing)
                and not private_output(data))
    if len(data) != 1 or next(iter(data)) not in ("act", "edit"):
        return False
    value = next(iter(data.values()))
    if "edit" in data and isinstance(value, dict) and "sha256" in value:
        return (value.keys() == {"path", "sha256"} and isinstance(value["path"], str)
                and not SECRET.search(value["path"]) and isinstance(value["sha256"], str)
                and bool(re.fullmatch("[0-9a-f]{64}", value["sha256"])))
    if isinstance(value, dict):
        if not value or not value.keys() <= {"command", "path", "repo", "issue", "action", "text", "old", "new"}:
            return False
        if not all(isinstance(x, str) or type(x) is int for x in value.values()):
            return False
    elif not isinstance(value, str) or not value.strip():
        return False
    return not private_output(data)


def _valid(kind, data):
    if not isinstance(data, dict):
        return False
    if kind == "ask":
        return (data.keys() - {"proposal", "card"} == {"ask", "decisionId", "askedAt", "root"} and picker.valid(data["ask"])
                and ("card" not in data or isinstance(data["card"], str) and bool(note.CARD_RE.fullmatch(data["card"])))
                and ("proposal" not in data or actions.valid_proposal(data))
                and all(isinstance(data[k], str) and data[k] for k in ("decisionId", "askedAt", "root"))
                and not private_output(data["ask"]) and not private_output(data.get("proposal")))
    if kind == "pick" and "call" in data:
        notes = data.get("annotations")
        return (data.keys() == {"call", "answer", "annotations", "rulingId", "decisionId"}
                and type(data["call"]) is int and all(isinstance(data[k], str) and data[k]
                                                      for k in ("answer", "rulingId", "decisionId"))
                and (notes is None or isinstance(notes, dict) and notes.keys() == {"notes"}
                     and isinstance(notes["notes"], str)))
    if kind == "accepted":
        return not data or data.keys() == {"interrupted"} and data["interrupted"] is True
    if kind == "result":
        return actions.valid_result(data) or (data.keys() == {"call", "status"} and type(data["call"]) is int
                                              and data["status"] in ("returned", "done", "absent"))
    if kind == "request":
        return _request(data)
    if kind == "push":
        return (data.keys() == {"project", "card"} and isinstance(data["project"], str)
                and (data["card"] is None or isinstance(data["card"], str)))
    if kind == "read" and "root" in data:
        return (data.keys() == {"root", "path", "size", "utc"}
                and all(isinstance(data[k], str) and data[k] and not SECRET.search(data[k]) for k in ("root", "path"))
                and type(data["size"]) is int and data["size"] >= 0 and type(data["utc"]) is int and data["utc"] > 0)
    if kind in ("owner", "read", "wake", "pick", "reply"):
        text = data.get("text")
        private = PRIVATE_OUTPUT if kind == "reply" else SECRET
        return (kind == "owner" and not data) or (isinstance(text, str) and not private.search(text)
                and (data.keys() == {"text"} or (kind == "wake" and data.keys() == {"files", "text"}
                     and bool(text.strip()) and delivery.valid(data["files"]))))
    return kind == "correction" and data.keys() == {"check"} and data["check"] in ("state", "reply", "duty")


class Repair(Exception):
    pass


class History:
    def __init__(self, mark):
        self.mark = mark
        self.path = common.FD + "/turns.jsonl"
        self.seq = self.turn = self.size = 0
        self.active = []
        self.accepted = set()
        self.keep = {}
        self.last = None
        self.pending = None
        self.sent = {}
        self.push_fixes = {}
        self.prompt_id = None

    def current(self):
        return self.mark == common_claim.terminal_sid and common.holds(self.mark)

    def _record(self, row):
        if not isinstance(row, dict) or row.keys() != FIELDS:
            raise ValueError
        seq, turn, mark, kind, data = (row[k] for k in ("seq", "turn", "mark", "kind", "data"))
        if (any(type(row[k]) is not int or row[k] < 1 for k in ("seq", "turn", "utc"))
                or not isinstance(mark, str) or not common.terminal(mark)):
            raise ValueError
        # Compaction leaves outstanding evidence followed by the last accepted row.
        if not self.active and self.last is None and isinstance(data, dict) and "outstanding" in data:
            if not (self.seq < seq and turn <= seq and self._restore(row)):
                raise ValueError
            self.seq = seq
            return
        if not _valid(kind, data):
            raise ValueError
        if not self.active and kind == "accepted" and turn < seq and seq > self.seq and self.last is None:
            self.seq = seq
            self.last = row
            return
        self._advance(row)

    def _check_continuation(self, row):
        kind, data, mark = row["kind"], row["data"], row["mark"]
        if row["turn"] != self.turn or kind in ("owner", "wake"):
            raise ValueError
        elif self.pending:
            if (kind != "result" or data["call"] != self.pending["seq"]
                    or data.get("status", "returned") == "returned" and (
                        mark != self.pending["mark"] or ("exit" in data) != ("sha256" in self.pending["data"]))):
                raise ValueError
            self.pending = None
        elif self.active[-1]["kind"] == "ask":
            if kind != "accepted" and (kind != "pick" or data.get("call") != self.seq
                                       or data["decisionId"] != self.active[-1]["data"]["decisionId"]):
                raise ValueError
        elif kind == "result" or kind == "pick" and "call" in data or (kind != "accepted" and mark != self.active[-1]["mark"]):
            raise ValueError

    def _advance(self, row):
        seq, kind = row["seq"], row["kind"]
        if seq != self.seq + 1 or self.keep and self.last is None:
            raise ValueError
        if self.active:
            self._check_continuation(row)
        else:
            if kind not in ("owner", "wake") or row["turn"] != seq:
                raise ValueError
            self.turn = seq
        self.seq = seq
        self.active.append(row)
        if kind == "request":
            self.pending = row
        if kind == "push":
            repo, card = row["data"]["project"], row["data"]["card"]
            if repo in self.push_fixes or not procedures.matches_fix(procedures.push_lines(self).get(repo, ""), card):
                raise ValueError
            self.push_fixes[repo] = card
        if kind == "accepted":
            self._accepted(row["data"])
            self.last = row
            self.active = []
            self.push_fixes.clear()

    def _accepted(self, interrupted):
        opening = self.active[0]
        if opening["kind"] == "wake":
            key = ("wake", opening["data"]["text"])
            if interrupted:
                self._retain(opening)
            else:
                self.keep.pop(key, None)
                self.accepted.update(opening["data"].get("files", []))
        for i, item in enumerate(self.active):
            if item["kind"] == "read":
                self._retain(item)
            elif item["kind"] == "result" and item["data"].get("status") != "absent":
                self._retain(item, self.active[i - 1]["data"])

    def _restore(self, row):
        data = row["data"].copy()
        value = data.pop("outstanding")
        if row["kind"] == "result":
            return (_valid("request", value) and _valid("result", data) and row["turn"] < data["call"] == row["seq"] - 1
                    and ("exit" not in data or "sha256" in value)
                    and self._retain(dict(row, data=data), value))
        if row["kind"] == "read" and isinstance(value, dict) and not data and _valid("read", value):
            return self._retain(dict(row, data=value))
        if row["kind"] not in ("read", "wake") or data or not _valid(row["kind"], {"text": value}):
            return False
        return self._retain(dict(row, data={"text": value}))

    def _retain(self, row, request=None):
        value = request or row["data"].get("text", row["data"])
        text = json.dumps(value) if isinstance(value, dict) else value
        if row["kind"] == "read" and "root" in row["data"]:
            text = json.dumps([value["root"], value["path"]])
            previous = self.keep.get(("read", text))
            if previous and isinstance(previous["data"]["outstanding"], dict):
                old = previous["data"]["outstanding"]
                old["size"] = max(old["size"], value["size"])
                return True
        paths = text.split('"')
        if (row["kind"] == "wake" or row["kind"] == "read" and "root" not in row["data"]
                or re.search(r"\b(plan|drop|mockup)\b", text, re.IGNORECASE)
                or any(filing_plan.MARKDOWN.search(p) or filing_plan.HTML.search(p) for p in paths)):
            data = row["data"].copy() if request else {}
            data["outstanding"] = value.copy() if isinstance(value, dict) else value
            self.keep[row["kind"], text] = dict(row, data=data)
            return True
        return False

    def evidence(self):
        for row in sorted(self.keep.values(), key=lambda r: r["seq"]):
            yield row, row["data"]["outstanding"]
        for i, row in enumerate(self.active):
            if row["kind"] == "read":
                yield row, row["data"]
            elif row["kind"] == "result":
                yield row, self.active[i - 1]["data"]

    def _read_display_rows(self, dir_fd, name):
        try:
            fd = nofollow.open_regular(dir_fd, name, max_bytes=MAX_FILE_BYTES, label="turn display history")
        except FileNotFoundError:
            return []
        rows = []
        with os.fdopen(fd, "rb") as f:
            for raw in f:
                try:
                    row = json.loads(raw.decode("utf-8"))
                except (UnicodeDecodeError, ValueError):
                    continue
                if isinstance(row, dict) and type(row.get("seq")) is int and row["seq"] >= 1:
                    rows.append(row)
        return rows

    def _save_display(self, dir_fd, source_name):
        """Archive a bounded display copy across compaction, preserving seq, turn, and mark IDs."""
        merged = {}
        for filename in (DISPLAY_NAME, source_name):
            for row in self._read_display_rows(dir_fd, filename):
                seq = row["seq"]
                data = row.get("data")
                is_outstanding = isinstance(data, dict) and "outstanding" in data
                prev = merged.get(seq)
                if prev is None or (isinstance(prev.get("data"), dict) and "outstanding" in prev["data"] and not is_outstanding):
                    merged[seq] = row
        ordered = [merged[k] for k in sorted(merged)][-DISPLAY_MAX_ROWS:]
        chunks = []
        total = 0
        for row in reversed(ordered):
            try:
                encoded = _line(row)
            except (ValueError, TypeError, RecursionError):
                continue
            if total + len(encoded) > DISPLAY_LIMIT:
                break
            chunks.append(encoded)
            total += len(encoded)
        chunks.reverse()
        nofollow.replace_atomic(dir_fd, DISPLAY_NAME, b"".join(chunks), sync=flushed,
                                prefix=".turns-display-", check_existing=True, label="turn display history")

    def _compact(self):
        chunks = [_line(row) for row in sorted(self.keep.values(), key=lambda r: r["seq"])]
        chunks.append(_line(self.last))
        data = b"".join(chunks)
        folder, name = os.path.split(self.path)
        try:
            with files._directory(folder) as dir_fd:
                self._save_display(dir_fd, name)
                nofollow.replace_atomic(dir_fd, name, data, sync=flushed, prefix=".turns-", check_existing=True, label="turn history")
        except (OSError, ValueError) as exc:
            raise step.Pause(f"Check {self.path}. {exc}") from exc
        self.size = len(data)
        if self.size >= LIMIT:
            raise step.Pause(f"{self.path} is full. Check outstanding work before starting another turn.")

    def _load(self):
        folder, name = os.path.split(self.path)
        try:
            with files._directory(folder) as dir_fd:
                fd = nofollow.open_regular(dir_fd, name, max_bytes=MAX_FILE_BYTES, label="turn history")
                with os.fdopen(fd, "rb") as f:
                    self._read(f)
        except FileNotFoundError:
            return
        except ValueError as exc:
            raise step.Pause(f"Check {self.path}. {exc}") from exc

    def _read(self, f):
        n = 0
        while True:
            remaining = MAX_FILE_BYTES - self.size
            limit = min(MAX_LINE_BYTES, remaining)
            line = f.readline(limit + 1)
            if not line:
                break
            n += 1
            if len(line) > remaining:
                raise step.Pause(f"Check {self.path} line {n}. Turn history exceeds {MAX_FILE_BYTES} bytes.")
            if len(line) > MAX_LINE_BYTES:
                raise step.Pause(f"Check {self.path} line {n}. Line exceeds {MAX_LINE_BYTES} bytes.")
            try:
                if not line.endswith(b"\n"):
                    raise ValueError
                self._record(json.loads(line.decode(), object_pairs_hook=step._unique,
                                        parse_constant=step._invalid_number))
            except (ValueError, TypeError, RecursionError, step.Pause) as exc:
                raise step.Pause(f"Check {self.path} line {n}. Invalid turn evidence.") from exc
            self.size += len(line)
        if not self.size:
            raise step.Pause(f"Check {self.path} line 1. The file is empty.")
        if self.keep and self.last is None:
            raise step.Pause(f"Check {self.path} line {n}. Missing accepted turn.")

    def _put(self, kind, data):
        settling = (kind == "result" and self.pending and "target" in self.pending["data"]
                    and self.pending["mark"] == self.mark == common_claim.terminal_sid
                    and data.get("call") == self.pending["seq"] and "exit" in data)
        if not settling and not self.current():
            raise step.Pause("This terminal no longer holds the role.")
        row = {"seq": self.seq + 1, "mark": self.mark, "turn": self.turn,
               "utc": int(time.time()), "kind": kind, "data": data}
        opening = self.active[0] if kind == "accepted" and self.active else None
        try:
            self._record(row)
            line = _line(row)
        except (ValueError, RecursionError) as exc:
            raise step.Pause("Cannot save this request safely. Check its fields and remove credentials.") from exc
        if kind == "wake" and "files" in data and self.size + len(line) > LIMIT:
            if self.last:
                self._compact()
            if self.size + len(line) > LIMIT:
                raise step.Pause("The wake exceeds the turn history limit. Check the files in pending.")
        folder, name = os.path.split(self.path)
        try:
            with files._directory(folder) as dir_fd:
                fd = nofollow.open_regular(
                    dir_fd, name,
                    flags=os.O_APPEND | os.O_WRONLY | os.O_CREAT | os.O_NONBLOCK | os.O_NOFOLLOW,
                    mode=0o600,
                    label="turn history",
                )
                with os.fdopen(fd, "ab") as f:
                    if os.fstat(fd).st_size != self.size:
                        raise step.Pause(f"Check {self.path}. The turn changed.")
                    f.write(line)
                    f.flush()
                    flushed(fd)
                if not self.size:
                    flushed(dir_fd)
        except ValueError as exc:
            raise step.Pause(f"Check {self.path}. {exc}") from exc
        self.size += len(line)
        if opening and not data and opening["kind"] == "wake" and "files" in opening["data"]:
            delivery.settle(opening["mark"], opening["data"]["files"])
        return row

    def _recover(self, reader, owner, call):
        seq, request = call["seq"], call["data"]
        if "target" in request and call["mark"] != self.mark and common.terminal_live(call["mark"]):
            print(f"Call {seq} is still filing. Wait for the other terminal to finish.", file=sys.stderr)
            return
        reconcile = None if "target" in request else getattr(reader, "reconcile", None)
        try:
            outcome = reconcile(seq, request) if reconcile else None
        except OSError:
            outcome = None
        if outcome is not True and outcome is not False:
            if owner not in (f"/settle {seq} done", f"/settle {seq} absent"):
                print(f"Check call {seq} {json.dumps(request)}. Enter /settle {seq} done if it took effect "
                      f"or /settle {seq} absent if it did not.", file=sys.stderr)
                return
            outcome = owner.endswith(" done")
        if "target" in request:
            terminal_filing.recover(call)
        status = "done" if outcome else "absent"
        self._put("result", {"call": seq, "status": status})
        self._put("accepted", {"interrupted": True})
        print(f"Call {seq} {json.dumps(request)} is {status}. Enter the next instruction.", flush=True)

    def begin(self, reader, owner, wake):
        if not self.current():
            return 1
        self._load()
        if callable(wake):
            if self.active and (self.active[0]["mark"] == self.mark or any(
                    row["kind"] in ("request", "ask") for row in self.active)):
                return 1
            wake = wake()
            if not wake:
                return 1
        if self.pending:
            self._recover(reader, owner, self.pending)
            return 1
        if owner and owner.startswith("/settle"):
            print("No matching pending call.", file=sys.stderr)
            return 1
        if self.active:
            calls = [r for r in self.active if r["kind"] == "request"]
            self._put("accepted", {"interrupted": True})
            if calls:
                for call in calls:
                    print(f'Call {call["seq"]} already returned: {json.dumps(call["data"])}', file=sys.stderr)
                print("Check the result before entering another instruction.", file=sys.stderr)
                return 1
        self._open_turn(owner, wake)
        return 0

    def _open_turn(self, owner, wake):
        if self.size >= LIMIT:
            self._compact()
        self.turn = self.seq + 1
        if wake is None:
            if owner:
                if SECRET.search(owner):
                    raise step.Pause("Remove credentials from the message.")
                self.prompt_id = picker.owner(owner)
            self._put("owner", {"text": owner} if owner else {})
        elif isinstance(wake, dict):
            self._put("wake", wake)
            delivery.save(wake)
        else:
            self._put("wake", {"text": wake})
        if wake:
            procedures.inspect_push(self)

    def block(self, reason, check="duty"):
        raise Repair(check, reason)

    def _stop(self, text):
        opening = self.active[0]
        wake = opening["data"]["text"] if opening["kind"] == "wake" else ""
        # The history reader pairs each successful pick with the preceding ask by call and decision ID.
        asks = [json.dumps(self.active[i - 1]["data"]["ask"]) for i, row in enumerate(self.active)
                if row["kind"] == "pick" and "call" in row["data"]]
        # Terminal corrections use history instead of reply-mark, but notes still belong to this turn.
        turn = {"uuid": None, "note_id": f"{opening['mark']}:{self.turn}",
                "opening": wake, "meta": bool(wake), "owner": bool(asks),
                "asks": asks, "reply": text}
        if wake:
            turn["waked"] = opening["utc"]
        previous = [r["data"]["check"] for r in self.active if r["kind"] == "correction"]
        check, reason = "state", stop.state_reason(state_corrected="state" in previous)
        try:
            stop.check_reply(self, turn, wake)
        except Repair as exc:
            if not reason:
                check, reason = exc.args
        if not reason:
            return None
        if len(previous) >= 3 or check != "duty" and check in previous:
            raise step.Pause({"state": "Check state.md and the profile send.",
                              "reply": "The reply still reports progress or unfinished work.",
                              "duty": "Check for unreported cards or unfiled plugin problems."}[check])
        self._put("correction", {"check": check})
        return reason.replace("AskUserQuestion", "ask")

    def _edit(self, request):
        key = json.dumps(request, sort_keys=True)
        if key in self.sent:
            return self.sent[key]
        value = request["edit"]
        valid = files.valid_edit(value)
        if private_output(value):
            raise step.Pause("Remove credentials from the edit.")
        if not valid:
            return "Use path, old and new strings for one Foreman edit. Give only the file name in path."
        receipt = {"path": value["path"], "sha256": hashlib.sha256(key.encode()).hexdigest()}
        call = self._put("request", {"edit": receipt})
        prompt = files.edit(value)
        self._put("result", {"call": call["seq"], "status": "returned"})
        self.sent[key] = prompt
        return prompt

    def dispatch(self, reader, request):
        name, value = next(iter(request.items()))
        if name == "ask":
            return picker.open_question(self, value)
        if name == "read":
            return files.read(self, value)
        if name == "act":
            return actions.dispatch(self, value)
        if name == "note":
            if private_output(value):
                raise step.Pause("Remove credentials from the note.")
            return note.dispatch(value)
        if name == "edit":
            return self._edit(request)
        return self._reply(reader, request)

    def _reply(self, reader, request):
        name, value = next(iter(request.items()))
        text = value["text"] if isinstance(value, dict) and value.keys() == {"text"} else value
        if not isinstance(text, str) or not text.strip() or private_output(text):
            raise step.Pause("Give a nonempty reply without credentials.")
        if outcome := procedures.outcome(self):
            other = [line for line in text.splitlines() if line.strip() != "Idle" and not stop.PUSHL.search(line)]
            text = "\n".join([*other, outcome])
            request = {"reply": {"text": text}}
        correction = self._stop(text)
        if correction:
            return correction
        self._put(name, {"text": text})
        prompt = reader(request)
        if prompt is None:
            self._put("accepted", {})
            print(text, flush=True)
        return prompt

# SPDX-License-Identifier: Apache-2.0
"""One Foreman turn. Only a verified final request reaches the action reader."""
import json
import os
import re
import selectors
import signal
import subprocess
import sys
import tempfile
import time

from ..snapshot.procs import started
from . import client, common, common_claim

SECONDS = 300
MAX_BYTES = 4_194_304
MAX_STEPS = 32
INSTRUCTION = """Return one JSON object with one key. Use read for information, edit for a change,
act for an owner action, note for a blocked card, ask for a question or reply for the final answer. Do not run commands.
reply takes an object with one nonempty string field, text.
note takes card (ID), ask (true only while waiting for the owner's answer), answer (boolean), text (current action or
question), options.
You get each blocked card first. Look at each one at once. Fix what the owner's standing yes allows, else note it with ask
true and options: does (what the card does), wrong (what is wrong), answers (2-4 objects with label, does, step,
instruction, adds, recommended). One answer is recommended. step is retry, fresh, land, stop or foreman. retry and fresh
need an instruction that names what removes the block. adds says what the instruction puts on the card: limit,
requirement, or null for neither and for no instruction. A plain retry is no answer. Name the card's ID in the text: a
text that another card's question has is refused. Then ask the same question with the same labels. The owner's answer goes
to the card at once, and the engine runs the step of the first answer. The pick says taken, or notTaken with the reason.
When the question was answered already, do nothing else on it. When the host did not answer, send a note with answer true
and the answer as text. Else set answer to false and options to null.
Follow the waiting, blocked-push and follow-up procedures. Diagnose before retrying. Never run the build.
act takes project (one group member), verb, args (array), rulingId (null for reads and proposals).
Ask status separately for each project. status, health, pitfalls and pack-commit take no args. procedures takes
an optional heading, check-issue a relative body path and optional fix or feat, diag an issue number or card ID.
retry, shut, hold and release take one issue number or card ID. decide takes a card ID and answer.
Use release-run with [version] or ["prep", version], land-branch with [branch], resume or push-now with [].
For a slow push follow the procedure A slow push. Use push-stop with [job, reason]: health's pushing.job and one line
in your words. It stops the push and logs the reason under standing yes. With that kind off only the owner can stop it.
To push what landed past its tests follow the procedure A push past its tests. Use push-anyway with [reason].
For these suite, branch and pack questions repeat the unchanged act with the picker rulingId, including pack No.
Do not add flags. Report the pack result. Route source fixes to a held issue. Never file a second push fix.
Use the named push fix only, retry by card ID. For a missing loop tell the owner to start it.
For each Yes to a Pitfalls question file one issue starting with the owner's words and the exact rule. Skip No.
When a push is blocked, name the separate waiting or blocked card by ID or #number in its issue.
file takes one object with kind (issue, testissue, card or release-fix), title, body, labels (array for
issue only), parent (relative test file for testissue only), version (release-fix only). Omit unused fields.
Show the owner the held links or card IDs. If filing fails check the result and never repeat it automatically.
Read the owner's plan and HTML in the project first. Use planissues with the plan path, optional --mockup
and HTML path, optional --check or --filed and comma-separated issue numbers, then up to 40 title, body pairs.
Use --check before filing. For a partial filing repeat all pairs with --filed and the original approval ID.
For plan-drop ask whether to drop the named plan with Drop and Keep choices. Give its path and the Drop rulingId.
mockup takes an issue number and HTML path. card takes a title and body. parts takes a parent number and
issue numbers or --new and title, body pairs. Before filing compare the issues with each other and active cards.
Add Depends on: #N (or @N for an earlier plan part) to the later body only if the card needs the result
of #N or both clearly rewrite the same lines or the same function. For different parts of one file, write
Beside: #N <what each card changes> and start both.
After Approve repeat the same act with the returned rulingId. Repeat for more pages only when indicated.
For an exact owner message "hold <project> <target>" only, hold may cite that prompt's ID from rulings.jsonl.
read takes root, path, offset and length (bytes, up to 65536). Use a project name and a Git-tracked path,
manual for installed pages, procedures for a section title, D for Foreman notes.
For a tracked PNG, JPG, JPEG or WebP image use offset 0 and length 10485760 to request one attachment.
edit takes path, old and new. Replace one exact match in state.md, rules.md or owner-way.md.
For rules and profile use the owner's exact answer followed by ruling:<id> on the same line.
Use a fresh ruling for a new or changed line. To delete a line include its valid citation in old and leave new empty.
For await-<project>.txt use empty old and one signed issue number as new.
ask takes header, question, options (2-4 objects with distinct label and description), and multiple (boolean).
End at most one label with (Recommended). The terminal supplies free text."""


class Pause(Exception):
    """The caller must leave the work pending."""


class LoginRequired(Pause):
    """The CLI's private Foreman profile needs sign-in."""

    def __init__(self, cli, message):
        super().__init__(message)
        self.cli = cli


def _unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise Pause("the answer repeats a JSON key")
    return obj


def _invalid_number(_):
    raise Pause("the answer contains an invalid JSON number")


def _request(text):
    obj = json.loads(text, object_pairs_hook=_unique, parse_constant=_invalid_number)
    if not isinstance(obj, dict) or len(obj) != 1 or next(iter(obj)) not in ("read", "edit", "act", "note", "ask", "reply"):
        raise Pause("expected one Foreman request")
    return obj


def valid_id(sid):
    return isinstance(sid, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,128}", sid) is not None


def read_step(events, expected):
    final = None
    for event in events:
        if not isinstance(event, dict) or event.keys() != {"id", "text", "finished", "error"}:
            raise Pause("the driver returned an unknown event")
        sid = event["id"]
        if not valid_id(sid):
            raise Pause("the driver did not identify the conversation")
        if expected is not None and expected != sid:
            raise Pause("the answer came from a different conversation")
        expected = sid
        if final is not None:
            raise Pause("the driver returned more events after the answer")
        if event["error"] is not False or not isinstance(event["finished"], bool) or not isinstance(event["text"], str):
            raise Pause("the driver reported an error or an invalid event")
        if event["finished"]:
            final = event["text"]
    if final is None:
        raise Pause("the conversation ended without a final answer")
    return expected, _request(final)


def _stop(pid, birth):
    # Keep the session leader unreaped through the grace period so its PID cannot be reused.
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            if os.getpgid(pid) != pid or (birth is not None and started(pid) != birth):
                return
            os.killpg(pid, sig)
        except ProcessLookupError:
            return
        if sig == signal.SIGTERM:
            time.sleep(5)


def _exchange(child, prompt, deadline):
    data = bytearray()
    pending = memoryview(prompt.encode())
    with selectors.DefaultSelector() as poll:
        poll.register(child.stdout, selectors.EVENT_READ)
        poll.register(child.stdin, selectors.EVENT_WRITE)
        while poll.get_map():
            left = deadline - time.monotonic()
            if left <= 0:
                raise Pause("the driver timed out")
            for key, _ in poll.select(left):
                if key.fileobj is child.stdin:
                    pending = pending[os.write(key.fd, pending[:512]):]
                    if not pending:
                        poll.unregister(key.fd)
                        child.stdin.close()
                else:
                    chunk = os.read(key.fd, 65536)
                    if not chunk:
                        poll.unregister(key.fd)
                    data.extend(chunk)
                    if len(data) > MAX_BYTES:
                        raise Pause("the driver exceeded the output limit")
    child.wait(timeout=deadline - time.monotonic())
    if time.monotonic() > deadline:
        raise Pause("the driver timed out")
    if child.returncode:
        raise Pause(f"the driver exited with status {child.returncode}")
    return bytes(data)


def _spend(driver, output):
    # These clients return usage on stdout. Keep only the counts, never the conversation.
    path = os.path.join(common.FD, driver.cli + "-spend.jsonl")
    script = r'''
CODE=$1
if [[ $2 == antigravity ]]; then
    source "$CODE/lib/agy.sh"
    base=null
    if [[ -s $4 ]]; then
        base=$(tail -n 1 "$4" | jq -c '.base')
    fi
    reader=$AGYREAD' | . + {base: {id: $cid, total: ([$b, .usage | objects] | agysum)}}'
else
    base=null
    reader=$(<"$CODE/jq/opencoderead.jq")
fi
jq -Rcen --arg m "$3" --arg e '' --argjson s 0 --argjson agyb "$base" "$reader"' |
    {time: (now | todateiso8601), base, step: {model, usage, tokens, unread}, usd: .usage.cost}' >> "$4"
'''
    try:
        subprocess.run(["bash", "-eo", "pipefail", "-c", script, "foreman", common.CODE, driver.cli,
                        driver.model or "", path], input=output, check=True)
    except (OSError, subprocess.CalledProcessError) as exc:
        raise Pause(f"Could not record {driver.cli} usage in {path}") from exc


def _run(driver, argv, prompt, image=None):
    env = client.profile(getattr(driver, "cli", None))
    # Codex records this folder in its rollout. The mark in the name tells Chat which Foreman the rollout belongs to
    # (_codex_foreman_rollout() in dashboard_server_term_chat_norm.py).
    with tempfile.TemporaryDirectory(prefix=common_claim.terminal_sid + ".", dir=client.scratch_root()) as cwd:
        # Only the engine driver can inspect the effective native policy, before any prompt.
        inspect = getattr(driver, "inspect", None)
        if not callable(inspect):
            raise Pause(f"{driver.cli} has no native tool policy check")
        policy = inspect(argv, cwd, env.copy())
        if (type(policy) is not dict or policy.get("authenticated") is not True
                or policy.get("deny_all") is not True or policy != {
                    "authenticated": True, "deny_all": True, "tools": [], "env": env, "cwd": cwd}):
            raise Pause(f"could not verify the {driver.cli} profile and native tool policy")
        if image:
            suffix, body = image
            path = os.path.join(cwd, "image" + suffix)
            with open(path, "xb") as f:
                f.write(body)
            argv, prompt = driver.attach(argv, prompt, path)
        if hasattr(type(driver), "envelope"):
            prompt = driver.envelope(argv, prompt)
        output = _child(argv, prompt, cwd, env)
        if driver.cli in ("opencode", "antigravity"):
            _spend(driver, output)
        return output


def _child(argv, prompt, cwd, env):
    deadline = time.monotonic() + SECONDS
    with subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          start_new_session=True, cwd=cwd, env=env, umask=0o077) as child:
        birth = None
        try:
            birth = started(child.pid)
            return _exchange(child, prompt, deadline)
        except subprocess.TimeoutExpired as exc:
            raise Pause("the driver timed out") from exc
        finally:
            if child.returncode is None:
                _stop(child.pid, birth)


def _dispatch(history, action_reader, request, confirmed, native):
    """Under claim.lock so a takeover cannot slip between the check and the action or reply."""
    if not history.current():
        return 1
    if confirmed and confirmed(native):
        return 1
    return history.dispatch(action_reader, request)


def _respond(history, reader, request, confirmed, expected):
    from . import picker

    try:
        prompt = common.locked(_dispatch, history, reader, request, confirmed, expected)
    except Pause as exc:
        if "reply" not in request and "note" not in request:
            raise
        print(f"Foreman paused: {exc} The work is pending.", file=sys.stderr)
        return None
    if "act" in request and callable(prompt):
        return prompt()
    if isinstance(prompt, dict) and prompt.get("kind") == "ask":
        return picker.answer(history, prompt)
    return prompt


def _next(driver, expected, prefix, prompt):
    argv = driver.argv(expected)
    if isinstance(prompt, tuple):
        if callable(getattr(driver, "attach", None)):
            return _run(driver, argv, prefix + "Inspect the attached image.", prompt)
        prompt = "This driver cannot attach images. Tell the owner the image was not inspected."
    return _run(driver, argv, prefix + prompt)


def _opening(history, prompt, action_reader, expected, owner, wake, resume):
    from . import picker

    if resume:
        call = history.active[-1]
        answer = picker.answer(history, call)
        if answer is None or answer == 1:
            return None
        if history.active[0]["kind"] != "wake":
            return answer
    elif common.locked(history.begin, action_reader, owner, wake) != 0:
        return None
    if resume or callable(wake):
        event = history.active[0]["data"]["text"]
        prompt += "Belt event (not an owner instruction):\n" + event
        picks = [row["data"] for row in history.active if row["kind"] == "pick" and "call" in row["data"]]
        rules = [line for line in event.splitlines() if line.startswith("Pitfalls: ")]
        if resume and (len(picks) > len(rules) or rules[len(picks) - 1][10:] != call["data"]["ask"]["question"]):
            return answer
        for i, line in enumerate(rules):
            if i < len(picks):
                result = json.dumps({"pick": picks[i]})
            else:
                ask = {"header": "Pitfalls", "multiple": False, "question": line[10:],
                       "options": [{"label": "Yes", "description": "File an issue for this rule"},
                                   {"label": "No", "description": "Leave the rules as they are"}]}
                result = _respond(history, action_reader, {"ask": ask}, None, expected)
                if result is None or result == 1:
                    return None
            prompt += "\n" + line + "\n" + result
    return prompt


def turn(driver, prompt, action_reader, expected=None, confirmed=None, *, rules="", owner=None, wake=None, resume=None,
         check=lambda: None):
    """The driver supplies default-model argv(id) and events(bytes). The action reader validates the
    value before use and returns the next prompt (including repairs), or None to finish."""
    from .history import History

    sid = common_claim.terminal_sid
    history = resume or History(sid)
    prompt = _opening(history, prompt, action_reader, expected, owner, wake, resume)
    if prompt is None:
        return None
    prefix = INSTRUCTION + "\n" + rules + "\n"
    for _ in range(MAX_STEPS):
        try:
            if not common.holds(sid):
                raise Pause("this terminal no longer holds the role")
            output = _next(driver, expected, prefix, prompt)
            prefix = ""
            expected, request = read_step(driver.events(output), expected)
        except (Pause, OSError, ValueError, TypeError, RecursionError) as exc:
            reason = str(exc) if isinstance(exc, Pause) else "could not verify the driver's answer"
            print(f"Foreman paused: {reason}. The work is pending.", file=sys.stderr)
            return None
        prompt = _respond(history, action_reader, request, confirmed, expected)
        check()
        confirmed = None
        if prompt == 1:
            print("Foreman paused: could not confirm the holder. The work is pending.", file=sys.stderr)
            return None
        if prompt is None:
            return expected if not history.active and history.last and not history.last["data"] else None
    print("Foreman paused at the step limit. The work is pending.", file=sys.stderr)
    return None

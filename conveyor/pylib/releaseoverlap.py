# SPDX-License-Identifier: Apache-2.0
"""Compare the work in an automated release before control changes any hold, and order split parts against overlapping work."""
import json
import re
import sys
from collections import deque
from pathlib import Path
from types import SimpleNamespace

from .claim.args import ID
from .claim.settle import git
from .foreman.plugin_issue import PATH
from .recordserver import read
from .rowsview import issuepick, wholeend
from .snapshot.cards import DEPID, PART, SLICE, carddeps, needs
from .snapshot.growwaits import slicefiles
from .snapshot.jqv import capture
from .snapshot.records import adopted, landedissues
from .snapshot.timesplan import globsrx
from .snapshot.upnext import END, ownbody_lines, ownlines, repair_title

SLICE_IDX = re.compile(r": slice ([1-9][0-9]*) of [0-9]+")
FILES_HEAD = "## Files"


def open_issues(stream):
    try:
        rows = json.load(stream)
    except ValueError as error:
        raise ValueError(f"cannot read open issue list: {error}") from error
    if not isinstance(rows, list):
        raise TypeError("cannot read open issue list: expected an array")
    issues = {}
    for i, row in enumerate(rows, 1):
        if (not isinstance(row, dict) or type(row.get("number")) is not int or row["number"] <= 0
                or row["number"] in issues or not isinstance(row.get("title"), str)
                or not isinstance(row.get("body"), str)):
            raise ValueError(f"cannot read open issue list at entry {i}: expected a unique issue number, title and body")
        issues[row["number"]] = row
    return issues


def release_fix(issue, run):
    fix = re.search(r"^Release fix: (\S+)$", issue["body"], re.MULTILINE)
    if not fix or not run.exists():
        return False
    release = json.loads(run.read_text())
    return (release.get("kind") == "release" and release.get("version") == fix[1]
            and release.get("state") == "failed" and not release.get("restarted")
            and any(x.get("issue") == issue["number"] for x in release.get("fixes", [])))


def output(folder, *args):
    result = git(folder, *args)
    if result.returncode:
        raise ValueError(f"cannot read files in {folder}: {result.stderr.decode(errors='replace').strip()}")
    return result.stdout.decode()


def head_and_tracked(main):
    head = output(main, "rev-parse", "HEAD").strip()
    tracked = {p for p in output(main, "ls-tree", "-rz", "--name-only", head).split("\0") if p and not p.endswith(".md")}
    return head, tracked


def named_files(item, tracked):
    listed = _listed_files(item.get("body") or "")
    if listed:
        return tracked.intersection(p.removeprefix("./") for p in listed)
    text = (item.get("title") or "") + "\n" + (item.get("body") or "")
    named = PATH.findall(text) + re.findall(r"`([^`\n]+)`", text)
    return tracked.intersection(p.removeprefix("./").rstrip(".") for p in named)


def card_changed(tree, head):
    changed = set()
    changed.update(output(tree, "diff", "--merge-base", "--name-only", "--no-renames", "-z", head).split("\0"))
    changed.update(output(tree, "ls-files", "--others", "--exclude-standard", "-z").split("\0"))
    changed.discard("")
    return changed


def _card_ended(lines):
    steps = {r["step"] for r in lines}
    return bool(steps & END or "pushed" in steps or (lines and wholeend(lines[0])))


def running_work(active, cards, head, *, strict=True, exclude_card=None, exclude_issue=None, err=sys.stderr):
    """Yield (card, issue, steps, changed_files) for active cards that have not ended or pushed."""
    for card, lines in active.items():
        n = lines[0]["issue"]
        if issuepick(card, n) or _card_ended(lines):
            continue
        steps = {r["step"] for r in lines}
        if card == exclude_card or (exclude_issue and n == exclude_issue):
            continue
        if not ID.fullmatch(card) or card in (".", ".."):
            if strict:
                raise ValueError(f"cannot read running card {card}")
            print(f"conveyor: split overlap check skipped unreadable running card {card}: invalid card id", file=err)
            continue
        changed = set()
        tree = cards / card
        if "worktree" in steps or tree.exists():
            try:
                changed = card_changed(tree, head)
            except (ValueError, OSError) as error:
                if strict:
                    raise
                print(f"conveyor: split overlap check could not read files of running card {card}: {error}", file=err)
        yield card, n, steps, changed


def beside(issue):
    answers = set()
    for i, line in enumerate(issue["body"].splitlines(), 1):
        if re.match(r"\s*Beside\s*:", line, re.IGNORECASE):
            match = re.fullmatch(rf"Beside: (?:#([1-9][0-9]*)|({DEPID}))[ \t]+\S.*", line)
            if not match:
                raise ValueError(f"#{issue['number']} line {i}: write Beside: #N <reason> or Beside: <card id> <reason>")
            answers.add(int(match[1]) if match[1] else match[2])
    return answers


def issue_files(main, issues):
    head, tracked = head_and_tracked(main)
    return head, {n: named_files(issue, tracked) for n, issue in issues.items()}


def check(main, state, cards, issues, held, batch, compare):
    head, files = issue_files(main, issues)
    answers = {n: beside(issues[n]) for n in compare}
    for n in compare:
        if not files[n]:
            print(f"conveyor: #{n} was not compared. It names no file on main apart from .md pages.", file=sys.stderr)
    if not any(files[n] for n in compare):
        return files

    active, rows = read(state, {}, "cards")
    archive = read(state, {}, "ended")[1]
    done = set(landedissues(SimpleNamespace(st=state), archive + rows))
    work = []
    running = set()
    for card, n, _, changed in running_work(active, cards, head, strict=True):
        running.add(n)
        if n in files:
            changed.update(files[n])
        elif n:
            print(f"conveyor: running card {card}: #{n} is absent from the open issue list. "
                  "Only worktree changes were compared. Check the files named in the issue.", file=sys.stderr)
        work.append((n, card, "running", changed))
    for n in issues:
        if n not in running and (n in batch or (n not in held and n not in done)):
            work.append((n, None, "same release" if n in batch else "open", files[n]))

    deps = {n: needs(x["body"])[0] for n, x in issues.items()}
    conflicts = []
    for n in compare:
        after = carddeps(issues[n]["body"])
        for other, card, status, names in work:
            shared = files[n] & names
            if (not shared or n == other or (other or card) in answers[n] or (other and other in deps[n])
                    or n in deps.get(other, ()) or card in after):
                continue
            label = f"#{other} ({card})" if card and other else card or f"#{other}"
            conflicts.append(f"#{n} and {label} ({status}) both change {', '.join(sorted(shared))}")
    if conflicts:
        from .foreman.lane_files import WAIT_RULE

        raise ValueError("\n" + "\n".join(conflicts) +
                         "\n" + WAIT_RULE +
                         "\nFor a card without an issue, use Depends on: <card id> or Beside: <card id> <reason>." +
                         "\nA `## Files` section with one `- path` on each line limits the check to the files it lists.")
    return files


def wait_notices(main, issues, batch, files=None):
    for n in sorted(batch.intersection(issues)):
        body = issues[n]["body"]
        for other in needs(body)[0]:
            if other not in issues:
                continue
            parent = _part_parent(body)
            if parent and parent == _part_parent(issues[other]["body"]):
                continue
            if files is None:
                try:
                    _, files = issue_files(main, issues)
                except (ValueError, OSError) as error:
                    print(f"conveyor: cannot list shared files for waits: {error}", file=sys.stderr)
                    files = {}
            shared = sorted(files[n] & files[other]) if files else []
            note = f" Both name {', '.join(shared)}." if shared else ""
            print(f"#{n} waits for #{other}. If it does not need the result of #{other}, "
                  f"change the line to `Beside: #{other} <reason>`.{note}", file=sys.stderr)


def _section_files(lines, heading):
    if heading not in lines:
        return []
    rest = [y for y in lines[lines.index(heading) + 1:] if y != ""]
    end = next((j for j, y in enumerate(rest) if not y.startswith("- ")), len(rest))
    items = (re.sub(r"^\s+", "", y[2:]).removeprefix("`").removesuffix("`").strip() for y in rest[:end])
    return [p for p in items if p]


def _listed_files(body):
    """Paths listed under ## Files outside code blocks, or [] when missing or empty."""
    if not isinstance(body, str) or FILES_HEAD not in body:
        return []
    return _section_files(ownbody_lines(body, html=False), FILES_HEAD)


def _body_files(body):
    return _listed_files(body) or slicefiles(ownlines(body)) or []


def _keep_code(paths, test_rx):
    out = set()
    for raw in paths:
        if not isinstance(raw, str):
            continue
        p = raw.strip().removeprefix("./").rstrip(".")
        if p and not p.lower().endswith(".md") and (test_rx is None or not test_rx.search(p)):
            out.add(p)
    return out


def _split_records(all_rows):
    """Map parent issue -> last split dict (with filed/cards/slices)."""
    splits = {}
    for row in all_rows:
        if row.get("step") == "split" and isinstance(row.get("split"), dict) and row["split"].get("verdict") == "split":
            n = row.get("issue")
            if type(n) is int and n > 0:
                splits[n] = row["split"]
    return splits


def _slice_meta(parent, ref, body, splits):
    """Return (index_from_1, recorded_files_list) for a part of parent."""
    sp = splits.get(parent)
    if sp:
        refs = [f"#{x}" for x in (sp.get("filed") or []) if type(x) is int] or [x for x in (sp.get("cards") or []) if isinstance(x, str)]
        if ref in refs:
            idx = refs.index(ref)
            sl = sp.get("slices") or []
            fs = sl[idx].get("files") if idx < len(sl) and isinstance(sl[idx], dict) and isinstance(sl[idx].get("files"), list) else []
            return idx + 1, fs
    for line in ownlines(body):
        m = SLICE_IDX.search(line)
        if m:
            return int(m.group(1)), []
    return 0, []


def _part_parent(body):
    for line in ownlines(body):
        c = capture(line, SLICE)
        if c is not None and c.get("p") and c["p"].isdigit():
            return int(c["p"])
    return None


def _part_files(item, recorded, tracked, extra, test_rx):
    listed = recorded or _body_files(item.get("body") or "")
    base = set(listed) if listed else named_files(item, tracked)
    return _keep_code(base | extra, test_rx)


def _body_deps(body, alias):
    here, _ = needs(body)
    refs = {f"#{n}" for n in here}
    for cid in carddeps(body):
        refs.add(alias.get(cid, cid))
    return refs


def _reachable(starts, graph):
    seen = set()
    queue = deque(starts)
    while queue:
        node = queue.popleft()
        if node in seen:
            continue
        seen.add(node)
        for nxt in graph.get(node, ()):
            if nxt not in seen:
                queue.append(nxt)
    return seen


def _prune_deps(deps, graph):
    """Drop any dep reachable from another kept dep, keeping one member of any cycle."""
    kept = []
    for d in dict.fromkeys(deps):
        d_reach = _reachable(graph.get(d, ()), graph)
        kept = [k for k in kept if k not in d_reach]
        if not any(d in _reachable(graph.get(k, ()), graph) for k in kept):
            kept.append(d)
    return kept


def _ordered_parts(parts, graph):
    """Order parts of one split by (slice_index, ref), ensuring dependencies precede dependents."""
    by_ref = {p["ref"]: p for p in parts}
    indeg = {r: 0 for r in by_ref}
    rev = {r: [] for r in by_ref}
    for r in by_ref:
        for d in graph.get(r, ()):
            if d in by_ref and d != r:
                indeg[r] += 1
                rev[d].append(r)
    key = lambda r: (by_ref[r]["idx"], r)
    ready = sorted((r for r, c in indeg.items() if c == 0), key=key)
    out = []
    while ready:
        cur = ready.pop(0)
        out.append(by_ref[cur])
        for nxt in rev[cur]:
            indeg[nxt] -= 1
            if indeg[nxt] == 0:
                ready.append(nxt)
                ready.sort(key=key)
    if len(out) < len(parts):
        seen = {p["ref"] for p in out}
        out.extend(sorted((p for p in parts if p["ref"] not in seen), key=lambda p: (p["idx"], p["ref"])))
    return out


def _overlap_kind(a, b):
    """Return ('large', sorted_shared), ('small', sorted_shared), or (None, [])."""
    if not a or not b:
        return None, []
    shared = sorted(a & b)
    if not shared:
        return None, []
    return ("large" if len(shared) * 2 >= min(len(a), len(b)) else "small"), shared


def now_waits(answer, issues, entries, lines, active):
    """Reserve the files of running and earlier ready Start now cards in list order."""
    items = {x["number"]: x for x in issues}
    items.update((x["id"], x) for x in entries)

    def files(key):
        item = items.get(key, {})
        return _part_files(item, [], set(), set(), None)

    taken = [(r["card"], files(r.get("issue") or r.get("entry"))) for r in lines
             if r.get("step") == "picked" and r.get("now") and r["card"] in active]
    ready = []
    for row in answer["ready"]:
        if row.get("now"):
            paths = files(row["id"])
            blocker = next((key for key, other in taken if _overlap_kind(paths, other)[0] == "large"), None)
            if blocker is not None:
                answer["waiting"].append({**row, "reason": "dependencies", "waitsFor": [blocker]})
                continue
            taken.append((row["id"], paths))
        ready.append(row)
    answer["ready"] = ready


def split_order(main, state, cards, tacards, payload, issues_list, control, err=sys.stderr):
    """Compare each new split slice against earlier slices, open parts of other splits, and other running cards."""
    head, tracked = head_and_tracked(main)
    test_patterns = payload.get("testPatterns") or []
    test_rx = re.compile(globsrx(test_patterns)) if test_patterns else None
    self_card = payload.get("card") or ""
    self_issue = payload.get("issue") or 0
    mode = payload.get("mode") or "issues"
    raw_slices = payload.get("slices") or []
    made = payload.get("made") or []
    completed = {int(x) for x in (payload.get("completed") or []) if type(x) is int or (isinstance(x, str) and x.isdigit())}
    followup = payload.get("followup") or ""
    owners = payload.get("owners") or []

    issues = {row["number"]: row for row in issues_list if isinstance(row, dict) and type(row.get("number")) is int}
    held = set(adopted(control, issues_list, followup, owners, None, None).get("held") or [])

    active, rows = read(state, {}, "cards")
    archive = read(state, {}, "ended")[1]
    all_rows = archive + rows
    done = set(landedissues(SimpleNamespace(st=state), all_rows))
    splits = _split_records(all_rows)
    ended_cards = {c for c, lines in active.items() if not issuepick(c, lines[0]["issue"]) and _card_ended(lines)}
    ended_cards.update(r.get("card") for r in archive if isinstance(r.get("card"), str))
    issue_cards = {}
    for r in all_rows:
        c, n = r.get("card"), r.get("issue")
        if isinstance(c, str) and type(n) is int and n > 0 and not issuepick(c, n):
            issue_cards.setdefault(n, {}).setdefault(c, []).append(r)

    running_by_card = {}
    running_by_issue = {}
    for card, n, steps, changed in running_work(active, cards, head, strict=False, exclude_card=self_card, exclude_issue=self_issue, err=err):
        running_by_card[card] = (n, steps, changed)
        if n and n > 0:
            running_by_issue[n] = (card, steps, changed)

    # Load no-issue cards queue entries (open split parts and running cards with no issue).
    tac_entries = []
    if tacards and Path(tacards).is_file():
        try:
            tac_data = json.loads(Path(tacards).read_text())
            tac_entries = [e for e in (tac_data.get("cards") or []) if isinstance(e, dict)]
        except (ValueError, OSError) as error:
            print(f"conveyor: split overlap check could not read {tacards}: {error}", file=err)

    alias = {}
    tac_by_card = {}
    for e in tac_entries:
        eid = e.get("id")
        ecard = e.get("card")
        canon = ecard if (isinstance(ecard, str) and ecard in running_by_card) else eid
        if isinstance(canon, str):
            for x in (eid, ecard, *(e.get("was") or [])):
                if isinstance(x, str):
                    alias[x] = canon
            if isinstance(ecard, str):
                tac_by_card[ecard] = e

    # Dependency graph across all known open issues and queued/active cards.
    graph = {}
    for n, iss in issues.items():
        graph[f"#{n}"] = _body_deps(iss.get("body") or "", alias)
    for e in tac_entries:
        eid = e.get("id")
        if not isinstance(eid, str):
            continue
        canon = alias.get(eid, eid)
        graph[canon] = _body_deps(e.get("body") or "", alias)

    # Map existing split-line card entries so retry card IDs still match their recorded slice index/files.
    card_split_meta = {}
    for parent, sp in splits.items():
        sc = sp.get("cards") or []
        sl = sp.get("slices") or []
        for idx, cid in enumerate(sc):
            if isinstance(cid, str):
                fs = sl[idx].get("files") if idx < len(sl) and isinstance(sl[idx], dict) and isinstance(sl[idx].get("files"), list) else []
                card_split_meta[cid] = (parent, idx + 1, fs)
                if cid in alias:
                    card_split_meta[alias[cid]] = (parent, idx + 1, fs)

    # Pool 2: open parts of other splits (queued or running; held, shut, landed and blocked excluded).
    other_splits = {}
    used_cards = set()
    used_issues = set()

    for n, iss in issues.items():
        if n == self_issue or n in held or n in done:
            continue
        parent = _part_parent(iss.get("body") or "")
        if parent is None or parent == self_issue:
            continue
        # Skip if the issue's active or archived cards have all ended (landed, shut or blocked).
        cards_of = issue_cards.get(n)
        if cards_of and all(_card_ended(lines) for lines in cards_of.values()):
            continue
        ref = f"#{n}"
        extra = set()
        if n in running_by_issue:
            rcard, _, extra = running_by_issue[n]
            used_cards.add(rcard)
        used_issues.add(n)
        idx, rec_files = _slice_meta(parent, ref, iss.get("body") or "", splits)
        fset = _part_files(iss, rec_files, tracked, extra, test_rx)
        other_splits.setdefault(parent, []).append({"ref": ref, "idx": idx, "files": fset})

    for e in tac_entries:
        if e.get("held") is True:
            continue
        lb = e.get("label") or ""
        m = PART.match(lb) if isinstance(lb, str) else None
        if not m:
            continue
        parent = int(m.group(1))
        if parent == self_issue:
            continue
        eid = e.get("id")
        ecard = e.get("card")
        if not isinstance(eid, str):
            continue
        extra = set()
        if isinstance(ecard, str):
            if ecard in running_by_card:
                _, _, extra = running_by_card[ecard]
                used_cards.add(ecard)
                ref = ecard
            elif ecard in ended_cards:
                continue
            else:
                ref = eid
        else:
            ref = eid
        idx, rec_files = _slice_meta(parent, ref, e.get("body") or "", splits)
        if not idx and ref in card_split_meta and card_split_meta[ref][0] == parent:
            _, idx, rec_files = card_split_meta[ref]
        elif not idx and eid in card_split_meta and card_split_meta[eid][0] == parent:
            _, idx, rec_files = card_split_meta[eid]
        fset = _part_files(e, rec_files, tracked, extra, test_rx)
        other_splits.setdefault(parent, []).append({"ref": ref, "idx": idx, "files": fset})

    ordered_splits = {p: _ordered_parts(parts, graph) for p, parts in sorted(other_splits.items())}

    # Pool 3: other running cards not already covered as a running split part.
    other_running = []
    for card, (n, _, changed) in running_by_card.items():
        if card in used_cards or (n and n in used_issues):
            continue
        if n and n > 0:
            ref = f"#{n}"
            item = issues.get(n)
            listed = named_files(item, tracked) if item else set()
        else:
            ref = card
            item = tac_by_card.get(card)
            listed = named_files(item, tracked) if item else set()
        other_running.append({"ref": ref, "files": _keep_code(changed | listed, test_rx)})

    # Pool 1 + per-slice overlap ordering for the new split's slices.
    k = len(raw_slices)
    slice_refs = []
    slice_files = []
    slice_done = set()
    slice_made = []
    updated_slices = []
    for i, s in enumerate(raw_slices):
        s_copy = dict(s)
        s_copy["dependsOn"] = list(dict.fromkeys(int(d) for d in (s.get("dependsOn") or [])))
        updated_slices.append(s_copy)
        mval = made[i] if i < len(made) else None
        is_made = (mode == "issues" and type(mval) is int) or (mode == "cards" and isinstance(mval, str) and bool(mval))
        slice_made.append(is_made)
        if mode == "issues" and type(mval) is int:
            slice_refs.append(f"#{mval}")
            if mval in completed:
                slice_done.add(i)
        elif mode == "cards" and isinstance(mval, str) and mval:
            slice_refs.append(alias.get(mval, mval))
        else:
            slice_refs.append(f"__SLICE_{i}__")
        slice_files.append(_keep_code(s.get("files") or [], test_rx))

    out_lines = []
    for i in range(k):
        my_ref = slice_refs[i]
        my_files = slice_files[i]
        existing = set(graph.get(my_ref, ()))
        direct = {slice_refs[d - 1] for d in updated_slices[i]["dependsOn"] if 1 <= d <= i}
        graph[my_ref] = existing | direct
        already = _reachable(graph[my_ref], graph)
        ext_deps = []
        beside_cands = []

        if slice_made[i] and mode == "cards":
            out_lines.append({"deps": [], "beside": []})
            continue

        # 1. The judge knows which functions change. Shared paths alone only warrant a notice.
        for j in range(i - 1, -1, -1):
            if j in slice_done or slice_refs[j] in already:
                continue
            kind, shared = _overlap_kind(my_files, slice_files[j])
            if kind in ("large", "small"):
                beside_cands.append({"slice": j, "ref": slice_refs[j], "files": shared})

        if slice_made[i]:
            updated_slices[i]["dependsOn"] = sorted(set(updated_slices[i]["dependsOn"]))
            out_lines.append({"deps": [], "beside": []})
            continue

        # 2. Other splits: at most one new Depends on per split (the last part in order with a large overlap).
        for parent, parts in ordered_splits.items():
            last_large = None
            for part in parts:
                if part["ref"] in already:
                    continue
                kind, shared = _overlap_kind(my_files, part["files"])
                if kind == "large":
                    last_large = part
                elif kind == "small":
                    beside_cands.append({"ref": part["ref"], "files": shared})
            if last_large is not None and last_large["ref"] not in already:
                ext_deps.append(last_large["ref"])
                graph[my_ref].add(last_large["ref"])
                already |= {last_large["ref"]} | _reachable([last_large["ref"]], graph)

        # 3. Other running cards (not part of Pool 2).
        for rc in other_running:
            if rc["ref"] in already:
                continue
            kind, shared = _overlap_kind(my_files, rc["files"])
            if kind == "large":
                ext_deps.append(rc["ref"])
                graph[my_ref].add(rc["ref"])
                already |= {rc["ref"]} | _reachable([rc["ref"]], graph)
            elif kind == "small":
                beside_cands.append({"ref": rc["ref"], "files": shared})

        ext_deps = _prune_deps(ext_deps, graph)
        intra_deps = {slice_refs[d - 1] for d in updated_slices[i]["dependsOn"] if 1 <= d <= i}
        graph[my_ref] = existing | intra_deps | set(ext_deps)
        updated_slices[i]["dependsOn"] = sorted(set(updated_slices[i]["dependsOn"]))
        kept_beside = []
        seen_beside = set()
        for b in beside_cands:
            if b["ref"] in already or b["ref"] in seen_beside:
                continue
            seen_beside.add(b["ref"])
            if "slice" in b:
                kept_beside.append({"slice": b["slice"], "files": b["files"]})
            else:
                kept_beside.append({"ref": b["ref"], "files": b["files"]})
        out_lines.append({"deps": ext_deps, "beside": kept_beside})

    return {"slices": updated_slices, "lines": out_lines}


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "--split":
        state, cards, main, tacards = sys.argv[2:6]
        try:
            data = json.load(sys.stdin)
            result = split_order(
                main,
                state,
                Path(cards),
                tacards,
                data["payload"],
                data.get("issues") or [],
                data.get("control") or {},
            )
            print(json.dumps(result))
        except (ValueError, OSError, TypeError, KeyError) as error:
            sys.exit(f"conveyor: split overlap check failed: {error}")
    elif sys.argv[1] == "--notices":
        main, numbers = sys.argv[2:]
        try:
            wait_notices(main, open_issues(sys.stdin), set(json.loads(numbers)))
        except (ValueError, OSError, TypeError) as error:
            sys.exit(f"conveyor: could not list waits: {error}")
    else:
        state, cards, main, followup, owners, action, *numbers = sys.argv[1:]
        try:
            issues = open_issues(sys.stdin)
            batch = set(map(int, numbers))
            compare = []
            for n in sorted(batch):
                if n not in issues:
                    raise ValueError(f"cannot read open issue #{n}")
                if not release_fix(issues[n], Path(cards, "release/run.json")) and not repair_title(issues[n]["title"]):
                    compare.append(n)
            files = None
            if compare:
                with open(3) as control:
                    held = adopted(json.load(control), list(issues.values()), followup, json.loads(owners), None, None)["held"]
                files = check(main, state, Path(cards), issues, held, batch, compare)
        except (ValueError, OSError, TypeError, KeyError) as error:
            sys.exit(f"conveyor: release refused: {error}")
        if action == "release":
            try:
                wait_notices(main, issues, batch, files)
            except (ValueError, OSError, TypeError) as error:
                print(f"conveyor: could not list waits: {error}", file=sys.stderr)

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: a plan of a project whose issues are not on GitHub (tracker.type of the pack): the Plan page's issue
# list, plan start --issue, plan update-issue and plan file, each in the project's tracker and with no call of gh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# <tracker json>: the project keeps its issues there, and a call of gh is written down and refused.
pt_tracker() {
  tune --argjson t "$1" '.tracker = $t' || fail "the tracker could not be set"
  rm -f "$STUB/gh" "$STUB/gh-called"
  # stub: a gh that must not run, so a case can prove that no step asked GitHub.
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/gh-called"\nexit 99\n' "$STUB" > "$STUB/gh" && chmod +x "$STUB/gh" || fail "no gh spy"
}
pt_local() { pt_tracker '{"type":"local","storage":"state","forge":"none"}'; }
pt_nogh() { [ ! -e "$STUB/gh-called" ] || fail "$1 called gh: $(cat "$STUB/gh-called")"; }
# <function> [<argument>...]: a function of lib/tracker.sh in main, with no engine loaded, as the Board runs it.
pt_ask() { ( unset HERE CODE; cd "$R" && . "$SRC/lib/portable.sh" && . "$SRC/lib/tracker.sh" && . "$SRC/lib/splithelpers.sh" && "$@" ); }
# [<text>]: the stored batch of two issues, an umbrella and one child that builds both other items of the plan and ends
# in the text.
pt_batch() {
  pf_batch_put "$PFB2"$'\n- Draw the start button.'"${1:-}" "$PFB3N" 'del(.mockup) | .plan = "plain" | .issues |= .[:2]'
}
# A Jira at $JIRA, its issues in memory, none with the label of the project's queue filter: a Server, or Cloud when the
# case sets JIRA_EMAIL. With $STUB/jira-down each read gives 503 and that file's text. With $STUB/jira-open anyone can
# read the project, and with $STUB/no-queue a search by the queue filter fails. Its /graphql is a Linear of two
# teams, each with an issue 12: Ops #1 (key OPS) and Ops #2 (key DEV), the names the other way round with $STUB/swapped.
# Its workspace is the credentials', and $STUB/linear-issue, when there, gives the title and description of its issues.
# Each team has the Linear projects Alpha and Beta, none with $STUB/no-project, and with $STUB/reused two others of those
# names. The first new issue of Jira makes $STUB/jira-switch, when there, the project's pack. With $STUB/jira-nolabel it
# makes issues but refuses each label edit.
pt_jira() {
  cat > "$T/$CASE/jira.py" <<'PY'
import http.server, json, os, sys

down, log, issues = sys.argv[1], sys.argv[2], {}

def there(name):
    return os.path.exists(os.path.join(os.path.dirname(down), name))

def add(fields):
    n = len(issues) + 12
    issues[f"ABC-{n}"] = {"id": str(n), "key": f"ABC-{n}", "fields": {
        "status": {"name": "To Do", "statusCategory": {"key": "new"}},
        "created": "2027-01-02T03:04:05.000+0100", "labels": [], **fields}}
    return issues[f"ABC-{n}"]

def linear(variables, workspace):
    def conn(*nodes):
        return {"nodes": list(nodes), "pageInfo": {"hasNextPage": False}}
    names = ["Ops #1", "Ops #2"]
    if os.path.exists(os.path.join(os.path.dirname(down), "swapped")):
        names.reverse()
    key = "DEV" if "DEV" in json.dumps(variables) else "OPS"
    issue = {"id": f"{key}-id", "number": 12, "identifier": f"{key}-12", "title": "Queue order", "description": "Keep the order.",
             "url": f"https://linear.example.com/{key}-12", "createdAt": "2027-01-02T03:04:05.000Z", "state": {"type": "unstarted", "name": "Todo"}}
    text = os.path.join(os.path.dirname(down), "linear-issue")
    if os.path.exists(text):
        issue.update(json.load(open(text, encoding="utf-8")))
    def matches(name, text):
        return not variables or name not in variables or json.dumps(text) in json.dumps(variables[name])
    gone = os.path.exists(os.path.join(os.path.dirname(down), "no-project"))
    projects = [{"id": n + "-2" * there("reused"), "name": n} for n in ("Alpha", "Beta") if matches("project", n) and not gone]
    teams = [{"id": k, "key": k, "name": n, "projects": conn(*projects)} for k, n in zip(["OPS", "DEV"], names) if matches("team", n)]
    labels = conn({"id": "l-bug", "name": "bug"}, {"id": "l-built", "name": "awaiting-deploy"})
    parts = {k: conn() for k in ("comments", "relations", "inverseRelations", "children", "history")}
    return {"viewer": {"id": "bot"}, "organization": {"id": f"workspace-of-{workspace}"}, "teams": conn(*teams),
            "team": {"issues": conn({**issue, "labels": labels, **parts}), "labels": conn(), "projects": conn(*projects)}, "issueUpdate": {"success": True, "issue": issue}, "issueRemoveLabel": {"success": True},
            "issue": {"id": issue["id"], "labels": labels, **parts}}

class Handler(http.server.BaseHTTPRequestHandler):
    def answer(self):
        size = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(size) or "{}")
        path = self.path.split("?")[0].removeprefix("/rest/api/2").removeprefix("/rest/api/3")
        key = path.rsplit("/", 1)[-1]
        code, out = 404, {"errorMessages": [f"no {path}"]}
        if os.path.exists(down):
            code, out = 503, {"errorMessages": [open(down, encoding="utf-8").read().strip()]}
        elif not self.headers.get("Authorization") and not (path == "/project/ABC" and there("jira-open")):
            code, out = 401, {}
        elif path == "/graphql":
            code, out = 200, {"data": linear(body.get("variables"), self.headers["Authorization"])}
        elif path == "/myself":
            code, out = 200, {"name": "bot"}
        elif path == "/project/ABC":
            code, out = 200, {"key": "ABC"}
        elif path in ("/search", "/search/jql") and "labels = queued" in body["jql"] and there("no-queue"):
            code, out = 400, {"errorMessages": ["The filter is gone."]}
        elif path in ("/search", "/search/jql"):
            rows = [] if "labels = queued" in body["jql"] else list(issues.values())
            code, out = 200, {"startAt": 0, "total": len(rows), "isLast": True, "issues": rows}
        elif key == "comment":
            code, out = 200, {"total": 0, "comments": []}
        elif path == "/issue" and self.command == "POST":
            code, out = 201, add(body["fields"])
            if there("jira-switch"):
                os.replace(os.path.join(os.path.dirname(down), "jira-switch"), sys.argv[3])
        elif key in issues and "update" in body and there("jira-nolabel"):
            code, out = 400, {"errorMessages": ["Labels are locked."]}
        elif key in issues and self.command == "PUT":
            fields = issues[key]["fields"]
            fields.update(body.get("fields", {}))
            gone = [op["remove"] for op in body.get("update", {}).get("labels", [])]
            fields["labels"] = [name for name in fields["labels"] if name not in gone]
            code, out = 204, None
        elif key in issues:
            code, out = 200, issues[key]
        with open(log, "a", encoding="utf-8") as f:
            f.write(json.dumps([self.command, path, body]) + "\n")
        raw = b"" if out is None else json.dumps(out).encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    do_GET = do_POST = do_PUT = answer

    def log_message(self, *args):
        pass

add({"summary": "Queue order", "description": "Keep the order."})
srv = http.server.HTTPServer(("127.0.0.1", 0), Handler)
print(srv.server_address[1], flush=True)
srv.serve_forever()
PY
  local port fd
  exec {fd}< <(exec python3 "$T/$CASE/jira.py" "$STUB/jira-down" "$STUB/jira-log" "$R/.conveyor/project.json")
  PTPID=$!
  IFS= read -r -u "$fd" port && [ -n "$port" ] || fail "the Jira stub did not start"
  exec {fd}<&-
  JIRA=http://127.0.0.1:$port
  export JIRA_PAT=pt-token CONVEYOR_TRACKER_TOKEN_HOST=$JIRA
  pt_tracker "{\"type\":\"jira\",\"host\":\"$JIRA\",\"project\":\"ABC\",\"queueFilter\":\"labels = queued\",\"forge\":\"none\"}"
}

# Bug: the Plan page's list, plan start --issue and plan update-issue asked gh in a project with another tracker, so a
# Local Markdown project saw no issue, or one of an unrelated GitHub repository.
t_plantrackerlocal() {
  local id rev f from copy
  pl_setup_nohost
  pt_local
  pt_ask tracker_call create_issue '{"title":"Queue order","body":"Keep the order."}' > /dev/null || fail "no local issue"
  pt_ask tracker_planissues > "$T/$CASE/list" 2>&1 \
    && jq -e 'length == 1 and .[0].key == "#1" and .[0].number == 1 and .[0].title == "Queue order" and .[0].body == "Keep the order." and .[0].url == null' "$T/$CASE/list" > /dev/null \
    || fail "wrong list: $(cat "$T/$CASE/list")"
  # Bug: a pack with a second JSON value, which the engine refuses, was read as one of a GitHub project.
  f=$R/.conveyor/project.json
  cp "$f" "$T/$CASE/pack" && echo '{}' >> "$f" || fail "no invalid pack"
  pf_exit 1 "$T/$CASE/out" pt_ask tracker_planissues && grep -q 'project\.json' "$T/$CASE/out" || fail "the list of an invalid pack: $(cat "$T/$CASE/out")"
  # Bug: a pack that the engine refuses, as it is a link or not UTF-8, was read as one of a GitHub project.
  echo '{"tracker":{"type":"github"}}' > "$T/$CASE/linked" && ln -sf "$T/$CASE/linked" "$f" || fail "no linked pack"
  pf_exit 1 "$T/$CASE/out" pt_ask tracker_planissues && grep -q 'cannot read .conveyor/project\.json' "$T/$CASE/out" || fail "the list of a linked pack: $(cat "$T/$CASE/out")"
  ln -sf "$T/$CASE/none" "$f" || fail "no broken link"
  pf_exit 1 "$T/$CASE/out" pt_ask tracker_planissues && grep -q 'cannot read .conveyor/project\.json' "$T/$CASE/out" || fail "the list of a pack that is a broken link: $(cat "$T/$CASE/out")"
  ln -f "$T/$CASE/linked" "$f" || fail "no hard-linked pack"
  pf_exit 1 "$T/$CASE/out" pt_ask tracker_planissues && grep -q 'hard link' "$T/$CASE/out" || fail "the list of a hard-linked pack: $(cat "$T/$CASE/out")"
  # Bug: with no python3 on the PATH, as in an ssh shell, jq read such a pack, and the list came from GitHub.
  mkdir "$T/$CASE/nopy" && ln -s "$(type -P jq)" "$(type -P find)" "$(type -P sed)" "$T/$CASE/nopy/" && [ -x "$T/$CASE/nopy/jq" ] || fail "no folder of tools"
  PATH=$T/$CASE/nopy pf_exit 1 "$T/$CASE/nopy.out" pt_ask tracker_planissues
  grep -q 'python3 is required' "$T/$CASE/nopy.out" || fail "the list of a hard-linked pack with no python3: $(cat "$T/$CASE/nopy.out")"
  rm "$f" && printf '{"name":"\xff"}' > "$f" || fail "no pack with a bad byte"
  pf_exit 1 "$T/$CASE/out" pt_ask tracker_planissues && grep -q 'project\.json is not valid JSON' "$T/$CASE/out" || fail "the list of a pack not in UTF-8: $(cat "$T/$CASE/out")"
  pt_nogh "the list of a pack that the engine refuses"
  # Bug: a GitHub pack with a U+FEFF in a text, which the engine takes, was listed with other fields than before.
  printf '{"owner":{"name":"A\xef\xbb\xbfB"},"tracker":{"type":"github"}}' > "$f" || fail "no pack with a U+FEFF"
  pf_exit 1 "$T/$CASE/out" pt_ask tracker_planissues || fail "the gh spy gave a list: $(cat "$T/$CASE/out")"
  [ "$(cat "$STUB/gh-called")" = 'issue list --state open --limit 1000 --json number,title,labels,body' ] || fail "wrong calls of gh: $(cat "$STUB/gh-called")"
  rm "$STUB/gh-called"
  cp "$T/$CASE/pack" "$f" || fail "the pack is not back"
  # Bug: an issue picked from the GitHub list before the project's tracker was changed started a plan of the local issue
  # of the same number.
  for from in github "local:$T/$CASE/other"; do
    pf_exit 2 "$T/$CASE/out" loop plan start --from "$from" --issue 1 --cli claude --model claude-sonnet-5-5 --effort high - <<< "Refine" && grep -q 'Issue 1 was picked from the list of another issue tracker' "$T/$CASE/out" \
      || fail "the pick from $from is not refused: $(cat "$T/$CASE/out")"
  done
  loop plan list | jq -e '. == []' > /dev/null || fail "a refused start made a plan"
  from=$(jq -r '.[0].from' "$T/$CASE/list")
  tuned '.tracker = {"type":"github"}' loop plan start --from "$from" --issue 1 --cli claude --model claude-sonnet-5-5 --effort high - <<< "Refine" > "$T/$CASE/out" 2>&1 && fail "a local pick started a plan of a GitHub issue"
  grep -q 'Issue 1 was picked from the list of another issue tracker' "$T/$CASE/out" || fail "the local pick is not named: $(cat "$T/$CASE/out")"
  id=$(loop plan start --from "$from" --issue 1 --cli claude --model claude-sonnet-5-5 --effort high - <<< "Refine") || fail "no plan from issue 1"
  pl_wait "$id" 'done' # Only the background runner delivers the prompt.
  [ "$(pl_rec "$id" '[.issueNum, .issueKey, .issueUrl, .description, has("issueRepo"), (.issueTarget | startswith("local:"))] | tojson')" = '[1,"#1",null,"Keep the order.",false,true]' ] \
    || fail "wrong record: $(pl_rec "$id" .)"
  grep -q 'Local Markdown issue #1' "$STUB/pl-prompt" && ! grep -q 'GitHub issue' "$STUB/pl-prompt" || fail "the prompt names another tracker"
  # Bug: a Board member, who may not read a local issue, read the plan started from it, or a copy of that plan.
  copy=$(loop plan copy "$id" --rev "$(pl_rec "$id" .planRev)" - < <(printf Copy)) || fail "no copy"
  loop plan list | jq -e 'length == 2 and all(.[]; .adminOnly == true)' > /dev/null || fail "a plan of a local issue has no mark"
  loop plan list --all --member | jq -e '. == []' > /dev/null || fail "a member gets a plan of a local issue"
  rm -rf "${ST:?}/plans/${copy:?}"
  printf '%s\n' '# Queue plan' > "$T/$CASE/plan"
  pf_put --id "$id" decision plan "$T/$CASE/plan"
  rev=$(pl_rec "$id" .planRev)
  loop plan update-issue "$id" --rev "$rev" > "$T/$CASE/out" 2>&1 || fail "no update: $(cat "$T/$CASE/out")"
  pt_ask tracker_call get_issue '{"number":1}' | jq -e '.body == "# Queue plan" and .title == "Queue order"' > /dev/null || fail "issue 1 kept its old body"
  # Bug: a tracker saved after the check of the plan's place and before the write got the update, in its own issue 1.
  # This python3 saves one when the read of the place has ended.
  cp "$f" "$T/$CASE/pack" && tune '.tracker.path = "other"' && cp "$f" "$T/$CASE/switch" || fail "no other store"
  pt_ask tracker_call create_issue '{"title":"Other","body":"Not the plan."}' > /dev/null && cp "$T/$CASE/pack" "$f" || fail "no issue in the other store"
  printf '#!/usr/bin/env bash\n%q "$@"; rc=$?\n[[ " $* " != *" issue_target "* ]] || cp %q %q\nexit $rc\n' "$(command -v python3)" "$T/$CASE/switch" "$f" > "$STUB/python3" && chmod +x "$STUB/python3" || fail "no python3 that switches"
  pf_exit 1 "$T/$CASE/out" loop plan update-issue "$id" --rev "$rev" && grep -q 'tracker was changed after this work began' "$T/$CASE/out" || fail "the update after a switch is not refused: $(cat "$T/$CASE/out")"
  rm "$STUB/python3"
  cmp -s "$T/$CASE/switch" "$f" && pt_ask tracker_call get_issue '{"number":1}' | jq -e '.body == "Not the plan."' > /dev/null || fail "the other store's issue 1 lost its body"
  cp "$T/$CASE/pack" "$f" || fail "the pack is not back"
  # Bug: an invalid tracker setting read as GitHub, so the list was that of the GitHub repository.
  tuned '.tracker.type = null' pt_ask tracker_planissues > "$T/$CASE/out" 2>&1 && fail "an invalid tracker gave a list: $(cat "$T/$CASE/out")"
  grep -q 'invalid tracker.type None' "$T/$CASE/out" || fail "the invalid setting is not named: $(cat "$T/$CASE/out")"
  pt_nogh "the plan of a local issue"
  # A plan of a GitHub issue opens as before, but its update must not land on the local issue of the same number.
  f=$ST/plans/$id/plan.json
  jq -c 'del(.issueKey, .issueUrl, .issueTarget) | .issueRepo = "github.com/o/r"' "$f" > "$f.new" && mv "$f.new" "$f" || fail "no old plan"
  loop plan list | jq -e '.[0].issueNum == 1 and .[0].issueRepo == "github.com/o/r"' > /dev/null || fail "the old plan does not open"
  ! loop plan update-issue "$id" --rev "$(pl_rec "$id" .planRev)" > "$T/$CASE/out" 2>&1 && grep -q 'in GitHub .* in Local Markdown .*nothing changed' "$T/$CASE/out" \
    || fail "a GitHub plan was updated in another tracker: $(cat "$T/$CASE/out")"
  pt_nogh "the refused update"
}

# Bug: plan file made its issues with gh whatever the tracker, and read the link of each as github.com's.
t_plantrackerfile() {
  local out=$T/$CASE/out j args
  pf_setup_plain
  pt_local
  pt_batch
  # Bug: planissues --umbrella filed both issues, then could not attach the second.
  mapfile -d '' args < <(jq -j '.issues[] | .title, "\u0000", .body, "\u0000"' "$ST/plans/$PFID/artifacts/decision/batch")
  [ "${#args[@]}" = 4 ] || fail "the batch does not give two issues"
  pf_exit 1 "$out" loop planissues "$ST/plans/$PFID/artifacts/decision/plain" --umbrella "${args[@]}" && grep -q 'Local Markdown has no sub-issues.*nothing filed' "$out" || fail "the umbrella is not refused: $(cat "$out")"
  pt_ask tracker_planissues | jq -e '. == []' > /dev/null || fail "a refused umbrella filed an issue"
  loop plan preflight "$PFID" > "$out" 2>&1 || fail "preflight refused: $(cat "$out")"
  loop plan file "$PFID" > "$out" 2>&1 || fail "not filed: $(cat "$out")"
  pt_nogh "the filing"
  j=$(pf_journal .)
  jq -e '.state == "done" and has("repo") == false and (.target | startswith("local:")) and [.issues[] | [.key, .number, .url, .ready, .attached]] == [["#1",1,null,true,null],["#2",2,null,true,null]]' <<<"$j" > /dev/null \
    || fail "wrong journal: $j"
  grep -q '@2 reconciled: #2' "$out" && grep -q 'not attached to #1, as Local Markdown has no sub-issues' "$out" && ! grep -q GitHub "$out" || fail "wrong receipt: $(cat "$out")"
  pt_ask tracker_planissues | jq -e 'length == 2 and all(.[]; [.labels[].name] | index("awaiting-deploy") | not)' > /dev/null || fail "the two issues are not open with the built label off"
  loop plan list | jq -e '.[0].filing | .tracker == "local" and [.issues[].key] == ["#1", "#2"]' > /dev/null || fail "the Board gets no key"
}

# Bug: the owner's answer after a stopped filing took only a github.com link, so a filing in another tracker could not go
# on; and a filing that went on after the tracker was changed wrote to the new one.
t_plantrackerfound() {
  local out=$T/$CASE/out j
  pf_setup_plain
  pt_local
  pt_batch $'\n\n```\nstop\n\nstart\n```'
  loop plan file "$PFID" > "$out" 2>&1 || fail "not filed: $(cat "$out")"
  j=$ST/plans/$PFID/filing/journal.json
  # The create of @2 was asked and its answer was lost.
  jq -c '. + {state: "stopped", reason: "test"} | .issues[1] += {state: "ambiguous", number: null, key: null, ready: false}' "$j" > "$j.new" && mv "$j.new" "$j" || fail "no stopped journal"
  tuned '.tracker = {"type":"github"}' loop plan file "$PFID" --found '#2' > "$out" 2>&1 && fail "went on in another tracker"
  grep -q 'in Local Markdown .* in GitHub .*nothing changed' "$out" || fail "the changed tracker is not named: $(cat "$out")"
  pt_nogh "the refused filing"
  pf_exit 2 "$out" loop plan file "$PFID" && grep -q 'look on Local Markdown for @2.*--found <its key>' "$out" || fail "wrong advice: $(cat "$out")"
  pf_exit 2 "$out" loop plan file "$PFID" --found '#1' && grep -q '#1 is another issue of its journal' "$out" || fail "took @1 for @2: $(cat "$out")"
  pt_ask tracker_call create_issue '{"title":"Other","body":"Not the plan."}' > /dev/null || fail "no third issue"
  pf_exit 2 "$out" loop plan file "$PFID" --found '#3' && grep -q '#3 is not @2: its title or body' "$out" || fail "took an unrelated issue: $(cat "$out")"
  # Bug: blank lines did not count, so an issue whose code example lacks one was taken for @2.
  pt_ask tracker_call get_issue '{"number":2}' | jq -c '{title, body: (.body | sub("stop\n\nstart"; "stop\nstart"))}' > "$T/$CASE/near" && grep -qF 'stop\nstart' "$T/$CASE/near" || fail "no near copy of @2"
  pt_ask tracker_call create_issue - < "$T/$CASE/near" > /dev/null || fail "no fourth issue"
  pf_exit 2 "$out" loop plan file "$PFID" --found '#4' && grep -q '#4 is not @2: its title or body' "$out" || fail "took an issue with another code example: $(cat "$out")"
  loop plan file "$PFID" --found '#2' > "$out" 2>&1 || fail "#2 refused: $(cat "$out")"
  jq -e '.state == "done" and .issues[1].key == "#2" and .issues[1].number == 2' "$j" > /dev/null || fail "wrong journal: $(cat "$j")"
  pt_ask tracker_planissues | jq -e 'length == 4' > /dev/null || fail "an issue was filed twice"
  pt_nogh "the answer"
}

# Bug: each project with the default local store named it the same, so a plan of issue 1 that was moved to another one
# replaced the body of that project's issue 1.
t_plantrackermove() {
  local src tgt tplans out=$T/$CASE/out target
  pl_move_setup
  pt_local
  cp "$R/.conveyor/project.json" "$tgt/.conveyor/project.json" || fail "beta has no tracker"
  ( R=$tgt; pt_ask tracker_call create_issue '{"title":"Other","body":"Not the plan."}' ) > /dev/null || fail "no issue in beta"
  target=$(pt_ask tracker_call issue_target | jq -er .) || fail "no target"
  jq -c --arg t "$target" '. + {issueNum: 1, issueKey: "#1", issueUrl: null, issueTitle: "Queue order", description: "Keep the order.", issueTarget: $t}' "$src/plan.json" > "$src/plan.new" \
    && mv "$src/plan.new" "$src/plan.json" || fail "no linked plan"
  printf '%s\n' '# Queue plan' > "$T/$CASE/plan"
  pf_put decision plan "$T/$CASE/plan"
  loop plan move "$PFID" --to beta --rev "$(pl_rec "$PFID" .planRev)" > "$out" 2>&1 || fail "not moved: $(cat "$out")"
  pf_exit 2 "$out" env CONVEYOR_MAIN="$tgt" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" plan update-issue "$PFID" --rev "$(jq .planRev "$tplans/$PFID/plan.json")" \
    && grep -q 'but the project now keeps its issues in .*nothing changed' "$out" || fail "the moved plan was not refused: $(cat "$out")"
  ( R=$tgt; pt_ask tracker_call get_issue '{"number":1}' ) | jq -e '.body == "Not the plan."' > /dev/null || fail "beta's issue 1 lost its body"
}

# Bug: the place of a Linear filing left out the Linear project, so a filing that stopped went on in another project of
# the team. An issue of the team keeps its key there, so its update is not refused.
t_plantrackerlinear() {
  local out=$T/$CASE/out JIRA PTPID j target x
  pf_setup_plain
  # A fenced block with a list line that looks like its closing fence, then a block of indented code.
  pt_batch $'\n\n## Example\n\n- Stop it.\n- Start it.\n\n~~~text\n- ~~~\nstop\n\nstart\n~~~\n\n    halt\n\n    go'
  # Bug: the preflight read the workspace alone, so it passed with the Linear project deleted, and the filing then failed.
  pt_jira
  export LINEAR_API_KEY=pt-token
  pt_linear Alpha 'Ops #1' "$JIRA"
  : > "$STUB/no-project"
  pf_exit 1 "$out" loop plan preflight "$PFID" && grep -q "Linear gave no place for its issues: Linear project 'Alpha' not found in team 'OPS'" "$out" || fail "the deleted project passed the preflight: $(cat "$out")"
  rm "$STUB/no-project"
  loop plan preflight "$PFID" > "$out" 2>&1 || fail "preflight refused: $(cat "$out")"
  : > "$STUB/jira-log"
  fx_in '. "$HERE/commands/plan-file.sh" && pfplace'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/jira-log")" = 1 ] || fail "the place took more than one read: $(cat "$STUB/jira-log" "$T/$CASE/run.out")"
  pt_local
  loop plan file "$PFID" > "$out" 2>&1 || fail "not filed: $(cat "$out")"
  j=$ST/plans/$PFID/filing/journal.json
  pt_ask tracker_call get_issue '{"number":2}' > "$T/$CASE/at2" || fail "no issue 2"
  pt_linear Alpha 'Ops #1' "$JIRA"
  target=$(pt_ask tracker_call issue_target | jq -er .) || fail "no target"
  jq -c --arg t "$target" '. + {state: "stopped", reason: "test", target: $t, created: "2027-01-01T00:00:00Z"} | .issues[1] += {state: "unfiled", number: null, key: null, ready: false}' "$j" > "$j.new" && mv "$j.new" "$j" || fail "no stopped journal"
  pt_linear Beta 'Ops #1' "$JIRA"
  pf_exit 2 "$out" loop plan file "$PFID" && grep -q '/OPS#Alpha.*/OPS#Beta.*nothing changed' "$out" || fail "the other Linear project is not refused: $(cat "$out")"
  # Bug: the place had the names of the team and the project, so a filing went on in another one that got the name since.
  pt_linear Alpha 'Ops #1' "$JIRA"
  for x in 'swapped /DEV#Alpha' 'reused /OPS#Alpha-2'; do
    : > "$STUB/${x% *}"
    pf_exit 2 "$out" loop plan file "$PFID" && grep -q "/OPS#Alpha).*${x#* }).*nothing changed" "$out" || fail "${x% *}: another place of the same name is not refused: $(cat "$out")"
    rm "$STUB/${x% *}"
  done
  pt_linear Beta 'Ops #1' "$JIRA"
  fx_in "tracker_same '${target%%#*}' 'The issue is'"
  [ "$RC" = 0 ] || fail "an issue of the team is refused in another project: $(cat "$T/$CASE/run.out")"
  # Bug: the credentials of another workspace, with a team of the same name, gave the same place.
  pt_linear Alpha 'Ops #1' "$JIRA"
  LINEAR_API_KEY=other-token pf_exit 2 "$out" loop plan file "$PFID" && grep -q 'workspace-of-pt-token/.*workspace-of-other-token/.*nothing changed' "$out" || fail "the other workspace is not refused: $(cat "$out")"
  jq -e '.state == "stopped" and .issues[1].state == "unfiled"' "$j" > /dev/null || fail "the refused filing went on: $(cat "$j")"
  # Linear gives a body back with blank lines and `*` for `-`: that is @2, but one with another code example is not.
  jq -c '.issues[1].state = "ambiguous"' "$j" > "$j.new" && mv "$j.new" "$j" || fail "no ambiguous issue"
  # Bug: the literal `- ~~~` ended the fenced block, and indented code was no code, so a blank line in either did not count.
  for x in 'stop\n\nstart' 'halt\n\n    go'; do
    jq -c --arg x "$x" '("\"\($x)\"" | fromjson) as $x | {title, description: (.body | split($x) | select(length == 2) | join($x | sub("\n\n"; "\n")))}' "$T/$CASE/at2" > "$STUB/linear-issue" && [ -s "$STUB/linear-issue" ] || fail "no near copy of @2 with another $x"
    pf_exit 2 "$out" loop plan file "$PFID" --found OPS-12 && grep -q 'OPS-12 is not @2: its title or body' "$out" || fail "took an issue with another code example ($x): $(cat "$out")"
  done
  # Bug: a space at the end of a line of code did not count, though after a `\` it breaks the line of a Python example.
  for x in stop '    halt'; do
    jq -c --arg x "$x" '{title, description: (.body | sub("\n" + $x + "\n"; "\n" + $x + " \n"))}' "$T/$CASE/at2" > "$STUB/linear-issue" && grep -qF "\\n$x \\n" "$STUB/linear-issue" || fail "no copy of @2 with a space after $x"
    pf_exit 2 "$out" loop plan file "$PFID" --found OPS-12 && grep -q 'OPS-12 is not @2: its title or body' "$out" || fail "took an issue with a space after the code line $x: $(cat "$out")"
  done
  # A space at the end of a line of text does not count.
  jq -c '{title, description: (.body | sub("- Stop it.\n- Start it."; "* Stop it. \n\n* Start it."))}' "$T/$CASE/at2" > "$STUB/linear-issue" && grep -qF '* Stop it. \n\n* Start' "$STUB/linear-issue" || fail "no body as Linear writes it"
  : > "$STUB/jira-log"
  loop plan file "$PFID" --found OPS-12 > "$out" 2>&1 && jq -e '.state == "done" and .issues[1].key == "OPS-12"' "$j" > /dev/null || fail "its own issue refused: $(cat "$out")"
  # Bug: the built label came off with a read of the team, the issue and the team's labels, and a write of all the others.
  # What is before the two requests is the read of the issue for --found, which ends with its comments.
  jq -se '[.[][2] | if .query | contains("labels(first: $first") then "checked" elif .variables == {id: "OPS-12"} then "read"
      elif .query | contains("issueRemoveLabel") then .variables elif .query | contains("issueUpdate") then "update" else "other" end]
    | index("read") as $i | .[$i - 1:] == ["other", "read", {id: "OPS-id", labelId: "l-built"}]' "$STUB/jira-log" > /dev/null || fail "the built label took other requests: $(cat "$STUB/jira-log")"
  kill "$PTPID"; unset LINEAR_API_KEY JIRA_PAT CONVEYOR_TRACKER_TOKEN_HOST
  # Azure DevOps files in an area path, and gives back a body that it does not keep as Markdown as the text of HTML.
  pt_tracker '{"type":"azure-devops","host":"https://dev.example.com","org":"acme","project":"Proj","areaPath":"Proj/Web","markdownFields":[],"forge":"none"}'
  pt_ask tracker_call issue_target > "$out" 2>&1 && jq -e '. == "azure-devops:https://dev.example.com/acme/Proj/_workitems/edit#Proj/Web"' "$out" > /dev/null || fail "wrong Azure DevOps target: $(cat "$out")"
  pt_ask tracker_call stored_bodies '{"bodies":["a\nb"]}' | jq -e '. == ["a b"]' > /dev/null || fail "wrong stored body"
}
pt_linear() { pt_tracker "{\"type\":\"linear\",\"host\":\"$3\",\"team\":\"$2\",\"project\":\"$1\",\"forge\":\"none\"}"; } # <project> <team> <host>

# Bug: the place of a Linear issue was cut at the `#` of its team's name, and its update sent the number with no team, so
# the update of issue 12 of one team replaced the body of issue 12 of another.
t_plantrackerteam() {
  local out=$T/$CASE/out JIRA PTPID id rev
  pl_setup_nohost
  pt_jira
  export LINEAR_API_KEY=pt-token
  pt_linear Alpha 'Ops #1' "$JIRA"
  # Linear ends a link with the title, which a rename changes: the pick is still OPS-12, and not that of another workspace.
  echo '{"url":"https://linear.example.com/acme/issue/OPS-12/new-title"}' > "$STUB/linear-issue"
  pt_ask tracker_planissues | jq -e '.[0].from == "https://linear.example.com/acme/issue/OPS-12"' > /dev/null || fail "the list does not say where OPS-12 is"
  pf_exit 2 "$out" loop plan start --from https://linear.example.com/other/issue/OPS-12 --issue 12 --cli claude --model claude-sonnet-5-5 --effort high - <<< "Refine" && grep -q 'Issue 12 was picked from the list of another' "$out" || fail "the pick of another workspace is not refused: $(cat "$out")"
  id=$(loop plan start --from https://linear.example.com/acme/issue/OPS-12/old-title --issue 12 --cli claude --model claude-sonnet-5-5 --effort high - <<< "Refine") || fail "no plan from issue 12"
  pl_wait "$id" 'done' # Only the background runner delivers the prompt.
  [ "$(pl_rec "$id" .issueKey)" = OPS-12 ] || fail "wrong issue: $(pl_rec "$id" .)"
  printf '%s\n' '# Queue plan' > "$T/$CASE/plan"
  pf_put --id "$id" decision plan "$T/$CASE/plan"
  rev=$(pl_rec "$id" .planRev)
  pt_linear Alpha 'Ops #2' "$JIRA"
  pf_exit 2 "$out" loop plan update-issue "$id" --rev "$rev" && grep -q 'but the project now keeps its issues in Linear .*nothing changed' "$out" || fail "the other team is not refused: $(cat "$out")"
  pt_linear Alpha 'Ops #1' "$JIRA"
  # Bug: the credentials of another workspace, which also has an OPS-12, gave the same place.
  LINEAR_API_KEY=other-token pf_exit 2 "$out" loop plan update-issue "$id" --rev "$rev" && grep -q 'workspace-of-other-token/.*nothing changed' "$out" || fail "the other workspace is not refused: $(cat "$out")"
  # The team's name now means the other team.
  : > "$STUB/swapped"
  pf_exit 2 "$out" loop plan update-issue "$id" --rev "$rev" && grep -q '/OPS).*/DEV#Alpha).*nothing changed' "$out" || fail "the renamed team is not refused: $(cat "$out")"
  ! grep -q issueUpdate "$STUB/jira-log" || fail "a refused update wrote to Linear"
  rm "$STUB/swapped"
  loop plan update-issue "$id" --rev "$rev" > "$out" 2>&1 || fail "no update: $(cat "$out")"
  grep issueUpdate "$STUB/jira-log" | jq -se 'length == 1 and .[0][2].variables == {id: "OPS-id", input: {description: "# Queue plan"}}' > /dev/null || fail "wrong update of Linear"
  kill "$PTPID"; unset LINEAR_API_KEY JIRA_PAT CONVEYOR_TRACKER_TOKEN_HOST
}

# Bug: Jira Cloud numbers a list again, so --found refused the very issue that the stopped filing had made; and it
# refused one of a long body, as the body in both forms is over Linux's limit for one argument (128 KiB).
t_plantrackercloud() {
  local out=$T/$CASE/out JIRA PTPID j long
  pf_setup_plain
  export JIRA_EMAIL=bot@example.com
  pt_jira
  long=$(jq -nr '"\u3042" * 26000') # 78,000 bytes, under Jira's limit of 32,767 characters
  pt_batch $'\n\n1. Stop the queue.\n1. Start it again.\n\n'"$long"
  loop plan file "$PFID" > "$out" 2>&1 || fail "not filed: $(cat "$out")"
  j=$ST/plans/$PFID/filing/journal.json
  pt_ask tracker_call get_issue '{"number":14}' | jq -e '.body | contains("2. Start it again.")' > /dev/null || fail "the stub is not Jira Cloud"
  jq -c '. + {state: "stopped", reason: "test", created: "2027-01-01T00:00:00Z"} | .issues[1] += {state: "ambiguous", url: null, number: null, key: null, ready: false, attached: false}' "$j" > "$j.new" && mv "$j.new" "$j" || fail "no stopped journal"
  pf_exit 2 "$out" loop plan file "$PFID" --found ABC-12 && grep -q 'ABC-12 is not @2: its title or body' "$out" || fail "took an unrelated issue: $(cat "$out")"
  # ZYG_LOOP and BASH_ENV empty: a process of its own that runs the jq program. The run's jq builtin has no argument limit.
  ZYG_LOOP='' BASH_ENV='' loop plan file "$PFID" --found ABC-14 > "$out" 2>&1 && jq -e '.state == "done" and .issues[1].key == "ABC-14"' "$j" > /dev/null || fail "its own issue refused: $(cat "$out")"
  kill "$PTPID"; unset JIRA_EMAIL JIRA_PAT CONVEYOR_TRACKER_TOKEN_HOST
}

# Bug: the visibility of a tracker project was kept for an hour, so a filing after the project was made public posted
# text that its privacy check stops. Each filing reads it once, and a public or an unread one runs the check.
t_plantrackervis() {
  local out=$T/$CASE/out JIRA PTPID why args vis f
  pf_setup_plain
  pt_jira
  pt_batch $'\n\n'"$(printf 'The log is in /%s/zed/notes.' home)"
  loop plan preflight "$PFID" > "$out" 2>&1 || fail "the preflight of a private project failed: $(cat "$out")"
  for why in jira-open no-queue; do
    : > "$STUB/$why"; : > "$STUB/jira-log"
    loop plan file "$PFID" > "$out" 2>&1 && fail "$why: filed: $(cat "$out")"
    grep -q 'privacy: issue 2: the check flags home path' "$out" || fail "$why: not stopped by the privacy check: $(cat "$out")"
    jq -se 'all(.[]; .[1] != "/issue") and ([.[] | select(.[1] == "/myself")] | length == 1)' "$STUB/jira-log" > /dev/null || fail "$why: a write, or not one read: $(cat "$STUB/jira-log")"
    rm "$STUB/$why"
  done
  : > "$STUB/jira-log"
  loop plan file "$PFID" > "$out" 2>&1 && jq -e '.state == "done"' "$ST/plans/$PFID/filing/journal.json" > /dev/null || fail "not filed in the private project: $(cat "$out")"
  jq -se '[.[] | select(.[1] == "/myself")] | length == 1' "$STUB/jira-log" > /dev/null || fail "the filing did not read the visibility once: $(cat "$STUB/jira-log")"
  # Bug: planissues --umbrella read the visibility again to attach each child.
  mapfile -d '' args < <(jq -j '.issues[] | .title, "\u0000", .body, "\u0000"' "$ST/plans/$PFID/artifacts/decision/batch")
  : > "$STUB/jira-log"
  loop planissues "$ST/plans/$PFID/artifacts/decision/plain" --umbrella "${args[@]}" > "$out" 2>&1 || fail "the umbrella is not filed: $(cat "$out")"
  jq -se '([.[] | select(.[1] == "/myself")] | length == 1) and any(.[]; .[0] == "PUT" and .[2].fields.parent != null)' "$STUB/jira-log" > /dev/null || fail "no child attached, or not one read of the visibility: $(cat "$STUB/jira-log")"
  # Bug: a TRACKERVIS in the caller's environment that calls the public project private turned the privacy check off.
  vis="private $(jq -r .target "$ST/plans/$PFID/filing/journal.json")" && [[ $vis == "private jira:"* ]] || fail "no place of the project: $vis"
  : > "$STUB/jira-open"; : > "$STUB/jira-log"
  TRACKERVIS=$vis loop planissues "$ST/plans/$PFID/artifacts/decision/plain" "${args[@]}" > "$out" 2>&1 && fail "planissues took the caller's word: $(cat "$out")"
  grep -q 'privacy: issue 2: the check flags home path' "$out" || fail "planissues is not stopped by the privacy check: $(cat "$out")"
  printf '# Queue plan\n\nThe log is in /%s/zed/notes.\n' home > "$T/$CASE/plan"
  pf_put decision plan "$T/$CASE/plan"
  f=$ST/plans/$PFID/plan.json
  jq -c --arg u "$JIRA/browse/ABC-12" --arg t "${vis#* }" '. + {issueNum: 12, issueKey: "ABC-12", issueTitle: "Queue order", issueUrl: $u, issueTarget: $t}' "$f" > "$f.new" && mv "$f.new" "$f" || fail "no plan of ABC-12"
  TRACKERVIS=$vis loop plan update-issue "$PFID" --rev "$(jq .planRev "$f")" > "$out" 2>&1 && fail "the update took the caller's word: $(cat "$out")"
  grep -q 'home path' "$out" || fail "the update is not stopped by the privacy check: $(cat "$out")"
  jq -se 'all(.[]; .[0] != "PUT" and .[1] != "/issue")' "$STUB/jira-log" > /dev/null || fail "a write to the public project: $(cat "$STUB/jira-log")"
  kill "$PTPID"; unset JIRA_PAT CONVEYOR_TRACKER_TOKEN_HOST
}

# Bug: each write of a filing read the pack again, so a tracker saved after the first issue got the other issues.
t_plantrackerswitch() {
  local out=$T/$CASE/out JIRA PTPID j log f
  pf_setup_plain
  # From GitHub: the pack is switched when the filing has read its repository.
  f=$R/.conveyor/project.json
  jq '.tracker = {"type":"local","storage":"state","forge":"none"}' "$f" > "$T/$CASE/switch" && cp "$f" "$T/$CASE/pack" && mv "$STUB/gh" "$STUB/gh-real" || fail "no switch"
  # stub: the shared gh, which also saves the other tracker once it has named the repository.
  printf '#!/usr/bin/env bash\n%q "$@"; rc=$?\n[[ "$*" != "repo view --json url"* ]] || cp %q %q\nexit $rc\n' "$STUB/gh-real" "$T/$CASE/switch" "$f" > "$STUB/gh" && chmod +x "$STUB/gh" || fail "no gh that switches"
  pt_batch
  loop plan file "$PFID" > "$out" 2>&1 || fail "not filed: $(cat "$out")"
  cmp -s "$T/$CASE/switch" "$f" || fail "the tracker was not switched"
  j=$ST/plans/$PFID/filing/journal.json
  jq -e '.state == "done" and has("repo") and all(.issues[]; .url | test("^https://.*/issues/[0-9]+$"))' "$j" > /dev/null || fail "an issue is not on GitHub: $(cat "$j")"
  pt_ask tracker_planissues | jq -e '. == []' > /dev/null || fail "an issue went to the other tracker"
  # From one Jira project to another: the pack is switched when Jira has made the first issue.
  chmod -R u+w "${j%/*}" && rm -rf "${j%/*}" && cp "$T/$CASE/pack" "$f" || fail "the first filing is not gone"
  pt_jira
  log=$STUB/jira-log
  jq '.tracker.project = "DEF"' "$f" > "$STUB/jira-switch" || fail "no switch to DEF"
  pf_exit 2 "$out" loop plan file "$PFID" && grep -q 'tracker was changed after this work began' "$out" || fail "the switch is not named: $(cat "$out")"
  jq -e '.tracker.project == "DEF"' "$f" > /dev/null || fail "the project was not switched"
  jq -se '[.[] | select(.[0] != "GET" and .[1] != "/search" and .[1] != "/search/jql") | .[2].fields.project.key] == ["ABC"]' "$log" > /dev/null || fail "a write after the switch: $(cat "$log")"
  # Bug: the second create, refused before it was sent, was ambiguous, so the filing went on only with --not-filed.
  jq -e '.state == "stopped" and [.issues[] | [.key, .state]] == [["ABC-13", "filed"], [null, "unfiled"]]' "$j" > /dev/null || fail "wrong journal: $(cat "$j")"
  tune '.tracker.project = "ABC"' || fail "the project is not back"
  loop plan file "$PFID" >"$out" 2>&1 && jq -e '.state == "done" and [.issues[].key] == ["ABC-13", "ABC-14"]' "$j" > /dev/null || fail "the filing did not go on in ABC: $(cat "$out")"
  kill "$PTPID"; unset JIRA_PAT CONVEYOR_TRACKER_TOKEN_HOST
}

# Bug: when Jira made the issue but refused the edit of its label, the first cleanup and its retry both left out the
# reason, so the Board only said to run the filing again.
t_plantrackerlabel() {
  local out=$T/$CASE/out JIRA PTPID j
  pf_setup_plain
  pt_jira
  pt_batch
  : > "$STUB/jira-nolabel"
  pf_exit 1 "$out" loop plan file "$PFID" || fail "the filing did not stop: $(cat "$out")"
  grep -q '^conveyor: #13 is held, but the awaiting-deploy label could not be taken off it: .*Labels are locked\.' "$out" || fail "the first cleanup lost the reason of Jira: $(cat "$out")"
  j=$ST/plans/$PFID/filing/journal.json
  jq -e '.state == "stopped" and (.reason | test("^@1 \\(ABC-13\\) could not be held with its awaiting-deploy label taken off: .*Labels are locked\\."))' "$j" > /dev/null || fail "the journal, which the Board shows, lost the reason of Jira: $(cat "$j")"
  rm "$STUB/jira-nolabel"
  loop plan file "$PFID" > "$out" 2>&1 && jq -e '.state == "done" and [.issues[].key] == ["ABC-13", "ABC-14"]' "$j" > /dev/null || fail "the filing did not go on: $(cat "$out")"
  kill "$PTPID"; unset JIRA_PAT CONVEYOR_TRACKER_TOKEN_HOST
}

# Bug: a Jira project's list came from GitHub, a failed read included, or left out each issue outside the belt's queue
# filter, and its filed issues had no key or link.
t_plantrackerjira() {
  local out=$T/$CASE/out JIRA PTPID j args ask
  pf_setup_plain
  pt_jira
  pt_batch
  pt_ask tracker_planissues > "$out" 2>&1 && jq -e --arg u "$JIRA/browse/ABC-12" 'length == 1 and .[0].key == "ABC-12" and .[0].url == $u' "$out" > /dev/null || fail "wrong list: $(cat "$out")"
  echo 'The site is in maintenance.' > "$STUB/jira-down"
  pf_exit 1 "$out" pt_ask tracker_planissues && grep -q '^Jira gave no issue list: .*The site is in maintenance\.' "$out" || fail "the reason of Jira is lost: $(cat "$out")"
  pf_exit 1 "$out" loop plan preflight "$PFID" && grep -q 'Jira gave no place for its issues: .*maintenance' "$out" || fail "the preflight passed with Jira down: $(cat "$out")"
  rm "$STUB/jira-down"
  # Bug: the place was read with the whole reach check (the account, the project and its queue), where GitHub gets one read.
  : > "$STUB/jira-log"
  fx_in '. "$HERE/commands/plan-file.sh" && pfplace'
  [ "$RC" = 0 ] && jq -se 'map(.[:2]) == [["GET", "/project/ABC"]]' "$STUB/jira-log" > /dev/null || fail "the place took other reads: $(cat "$STUB/jira-log" "$T/$CASE/run.out")"
  loop plan file "$PFID" > "$out" 2>&1 || fail "not filed: $(cat "$out")"
  j=$ST/plans/$PFID/filing/journal.json
  jq -e --arg u "$JIRA/browse/ABC-" '.state == "done" and [.issues[] | [.key, .url, .attached]] == [["ABC-13", $u + "13", null], ["ABC-14", $u + "14", true]]' "$j" > /dev/null || fail "wrong journal: $(cat "$j")"
  grep -q '@2 to @2 attached to ABC-13' "$out" || fail "wrong receipt: $(cat "$out")"
  # Bug: the built label came off with a read of the issue's labels and a write of all the others.
  jq -se '[.[] | select(.[0] == "PUT" and .[2].update != null)] | length > 0 and all(.[]; .[2] == {update: {labels: [{remove: "awaiting-deploy"}]}})' "$STUB/jira-log" > /dev/null || fail "the built label was not taken off alone"
  # Bug: Jira's new issue and its label removal each read the issue and its comments again.
  jq -se '. as $r | [range(length) | select($r[.][2].update != null) | $r[. + 1] | values | select(.[0] == "GET" and (.[1] | startswith("/issue/")))] == []
    and ([$r[] | select(.[1] | endswith("/comment"))] == [])' "$STUB/jira-log" > /dev/null || fail "the filing took more reads: $(cat "$STUB/jira-log")"
  # Bug: the privacy check of each write read the account, the project, its queue and its visibility again.
  jq -se '[.[] | select(.[1] == "/myself")] | length == 1' "$STUB/jira-log" > /dev/null || fail "the filing read the visibility of Jira more than once: $(cat "$STUB/jira-log")"
  pt_ask tracker_planissues | jq -e 'all(.[]; [.labels[].name] | index("awaiting-deploy") | not)' > /dev/null || fail "a filed issue kept the built label"
  grep -q '\["PUT", "/issue/ABC-14", {"fields": {"parent": {"key": "ABC-13"}}}\]' "$STUB/jira-log" || fail "@2 has no parent in Jira"
  jq -c '. + {state: "stopped", reason: "test", created: "2027-01-01T00:00:00Z"} | .issues[1] += {state: "ambiguous", url: null, number: null, key: null, ready: false, attached: false}' "$j" > "$j.new" && mv "$j.new" "$j" || fail "no stopped journal"
  # The same number under another host is not the issue that Jira shows.
  pf_exit 2 "$out" loop plan file "$PFID" --found https://example.com/browse/ABC-14 && grep -q 'Jira gave .*/browse/ABC-14 for https://example.com' "$out" || fail "took a link of another host: $(cat "$out")"
  loop plan file "$PFID" --found "$JIRA/browse/ABC-14" > "$out" 2>&1 && jq -e '.state == "done" and .issues[1].key == "ABC-14"' "$j" > /dev/null || fail "its link refused: $(cat "$out")"
  # Bug: the reason of Jira was left out when the built label could not be taken off.
  jq -c '. + {state: "stopped", reason: "test"} | .issues[1].ready = false' "$j" > "$j.new" && mv "$j.new" "$j" || fail "no issue left to settle"
  echo 'The site is in maintenance.' > "$STUB/jira-down"
  pf_exit 1 "$out" loop plan file "$PFID" && grep -q '@2 (ABC-14) could not be held with its awaiting-deploy label taken off: Jira gave .*maintenance' "$out" || fail "the reason of the label is lost: $(cat "$out")"
  rm "$STUB/jira-down"
  # Bug: an ask that lost its connection after Jira made the issues looked for a GitHub link alone, so it named none of them.
  mapfile -d '' args < <(jq -j '.issues[] | .title, "\u0000", .body, "\u0000"' "$ST/plans/$PFID/artifacts/decision/batch")
  loop planissues "$ST/plans/$PFID/artifacts/decision/plain" "${args[@]}" > "$T/$CASE/receipt" 2> "$out" && grep -q "^conveyor: filed ABC-15 $JIRA/browse/ABC-15\$" "$T/$CASE/receipt" || fail "no receipt: $(cat "$T/$CASE/receipt" "$out")"
  ask="cat $(printf %q "$T/$CASE/receipt"); exit 255"
  mkdir "$T/$CASE/foreman" || fail "no Foreman folder"
  pf_exit 255 "$out" env PYTHONPATH="$SRC" python3 -c 'import sys
from pylib.foreman import common_filing
common_filing.common.FD = sys.argv[2]
sys.exit(common_filing.askfiling("sample", sys.argv[1], 45, 2, None, True))' "$ask" "$T/$CASE/foreman" && grep -q 'after it filed ABC-15 ABC-16: do not file those again' "$out" || fail "the ask does not name the issues of Jira: $(cat "$out")"
  [ "$(cat "$T/$CASE/foreman/filed.txt")" = $'sample 15\nsample 16' ] || fail "the filed issues are not noted as the Foreman's: $(cat "$T/$CASE/foreman/filed.txt")"
  pf_exit 255 "$out" env CONVEYOR_FOREMAN_DIR="$T/$CASE/foreman" ASKPARTS=2 bash -c '. "$0/foreman/lib.sh" && askfiling sample "$1"' "$SRC" "$ask" && grep -q 'the split .* after it filed ABC-15 ABC-16: do not file those again' "$out" \
    || fail "the bash ask does not name the issues of Jira: $(cat "$out")"
  pt_nogh "the Jira project"
  kill "$PTPID"; unset JIRA_PAT CONVEYOR_TRACKER_TOKEN_HOST
}

# SPDX-License-Identifier: Apache-2.0
# Shared local stdlib HTTPServer mock of Linear's `/graphql` endpoint for tracker shell tests.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

lin_write_server() {
  local script_path=$1
  cat > "$script_path" <<'PY'
import http.server, json, os, sys

port_file, log_file = sys.argv[1], sys.argv[2]
fail_auth = os.environ.get("LIN_FAIL_AUTH", "0") == "1"
expect_auth = os.environ.get("LIN_EXPECT_AUTH", "")
fail_close = os.environ.get("LIN_FAIL_CLOSE", "0") == "1"
STATES = [
    {"id": "st-todo", "name": "Todo", "type": "unstarted", "position": 0},
    {"id": "st-done", "name": "Done", "type": "completed", "position": 1},
    {"id": "st-canc", "name": "Canceled", "type": "canceled", "position": 2},
]
LABELS = [{"id": "lb-1", "name": "bug", "color": "#ff0000", "description": ""}]
ISSUE_42 = {
    "id": "iss-42", "number": 42, "identifier": "ENG-42", "title": "Linear widget",
    "description": "Ship widget.", "url": "https://linear.app/acme/issue/ENG-42", "priority": 2,
    "createdAt": "2026-12-20T01:00:00Z", "updatedAt": "2026-12-20T02:00:00Z",
    "state": STATES[0], "creator": {"id": "u-1", "displayName": "owner"},
    "labels": {"nodes": [{"id": "lb-1", "name": "bug"}]},
    "project": {"id": "proj-1", "name": "Core", "slugId": "core"},
    "projectMilestone": None, "cycle": None, "parent": None,
}
ISSUES = json.loads(os.environ["LIN_ISSUES_JSON"]) if os.environ.get("LIN_ISSUES_JSON") else [ISSUE_42]

def conn(nodes):
    return {"nodes": nodes, "pageInfo": {"hasNextPage": False, "endCursor": None}}

ISSUE_42_ROWS = {
    "history": [{"id": "h1", "createdAt": "2026-12-20T01:00:00Z", "actor": {"displayName": "owner"},
                 "fromState": STATES[1], "toState": STATES[0],
                 "addedLabels": [{"id": "lb-b", "name": "benefit-approved"}], "removedLabels": []}],
    "children": [],
    "relations": [],
    "inverseRelations": [{"id": "r1", "type": "blocks", "issue": {
        "id": "iss-10", "number": 10, "identifier": "ENG-10", "state": STATES[0],
        "team": {"id": "team-1", "key": "ENG"}}}],
}

def issue_connections(query, issue_id):
    return {name: conn(rows if issue_id == ISSUE_42["id"] else [])
            for name, rows in ISSUE_42_ROWS.items() if name + "(" in query}

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return

    def _reply(self, code, payload, extra_headers=None):
        raw = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("X-RateLimit-Requests-Limit", "1500")
        self.send_header("X-RateLimit-Requests-Remaining", "1499")
        self.send_header("X-RateLimit-Requests-Reset", "1766188800000")
        for k, v in (extra_headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(raw)

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(length).decode("utf-8")) if length else {}
        q = body.get("query", "")
        v = body.get("variables") or {}
        if log_file:
            with open(log_file, "a", encoding="utf-8") as lf:
                lf.write(json.dumps({"path": self.path, "auth": self.headers.get("Authorization", ""), "query": q.split("(")[0].strip()[:40], "variables": v}) + "\n")
        if self.path != "/graphql":
            return self._reply(404, {"message": f"unexpected path {self.path}"})
        if fail_auth or (expect_auth and self.headers.get("Authorization", "") != expect_auth):
            return self._reply(401, {"errors": [{"message": "Invalid API key"}]})
        if "issueUpdate" in q:
            if fail_close:
                return self._reply(500, {"errors": [{"message": "Linear outage"}]})
            return self._reply(200, {"data": {"issueUpdate": {"success": True, "issue": {**ISSUE_42, "state": STATES[1]}}}})
        if "commentCreate" in q:
            return self._reply(200, {"data": {"commentCreate": {"success": True, "comment": {"id": "cm-1", "body": v.get("input", {}).get("body", ""), "createdAt": "2026-12-20T04:00:00Z", "url": "https://linear.app/acme/c/1"}}}})
        if "viewer" in q:
            return self._reply(200, {"data": {"viewer": {"id": "u-1", "displayName": "owner"}}})
        if "teams(" in q:
            return self._reply(200, {"data": {"teams": conn([{"id": "team-1", "key": "ENG", "name": "Engineering"}])}})
        if "projects(" in q:
            return self._reply(200, {"data": {"team": {"projects": conn([{"id": "proj-1", "name": "Core", "slugId": "core"}])}}})
        if "states(" in q:
            return self._reply(200, {"data": {"team": {"states": conn(STATES)}}})
        if "issues(" in q:
            flt = (v.get("filter") or {}).get("state") or {}
            types = ((flt.get("type") or {}).get("in")) or []
            rows = [i for i in ISSUES if i["state"]["type"] in types] if types else ISSUES
            rows = [{**i, **issue_connections(q, i["id"])} for i in rows]
            return self._reply(200, {"data": {"team": {"issues": conn(rows)}}})
        if "issueLabelCreate" in q:
            inp = v.get("input") or {}
            lbl = {"id": f"lb-{len(LABELS) + 1}", "name": inp.get("name", ""), "color": inp.get("color"), "description": inp.get("description") or ""}
            LABELS.append(lbl)
            return self._reply(200, {"data": {"issueLabelCreate": {"success": True, "issueLabel": lbl}}})
        if "issue(" in q:
            fields = issue_connections(q, v["id"])
            if fields:
                return self._reply(200, {"data": {"issue": fields}})
        if "labels(" in q:
            return self._reply(200, {"data": {"team": {"labels": conn(LABELS)}}})
        return self._reply(404, {"errors": [{"message": f"unmocked query: {q[:60]}"}]})

srv = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w", encoding="utf-8") as f:
    f.write(str(srv.server_address[1]) + "\n")
srv.serve_forever()
PY
}

lin_mock_start() {
  local dir=$1 log_file=${2:-}
  LIN_PORT_FILE=$dir/mock.fifo
  LIN_LOG=$log_file
  mkdir -p "$dir"
  [ -z "$LIN_LOG" ] || : > "$LIN_LOG"
  mkfifo "$LIN_PORT_FILE"
  lin_write_server "$dir/mock_linear.py"
  python3 "$dir/mock_linear.py" "$LIN_PORT_FILE" "$LIN_LOG" >/dev/null 2>&1 &
  LIN_PID=$!
  LIN_PORT=$(cat "$LIN_PORT_FILE")
  [ -n "$LIN_PORT" ] || fail "mock Linear server did not report a port"
  LIN_URL="http://127.0.0.1:$LIN_PORT"
}

lin_mock_stop() {
  kill "${LIN_PID:-}" 2>/dev/null || :
  wait "${LIN_PID:-}" 2>/dev/null || :
  rm -f "${LIN_PORT_FILE:-}"
}

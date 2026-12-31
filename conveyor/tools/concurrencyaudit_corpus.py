# SPDX-License-Identifier: Apache-2.0
"""Labelled precision corpus for the stale-async detector in concurrencyaudit_scan.py."""

# Each entry is (name, lang, path, code, expected_positive).
STALE_ASYNC_CORPUS = (
    (
        'js_dom_fetch_unbounded', 'javascript', 'ui/search.js',
        """\
async function loadSearch(query) {
  const res = await fetch(`/api?q=${query}`);
  const data = await res.json();
  el.innerHTML = data.html;
}
""",
        True,
    ),
    (
        'js_then_state_write', 'javascript', 'ui/profile.js',
        """\
function selectUser(id) {
  fetch(`/u/${id}`).then(r => r.json()).then(d => {
    state.user = d;
  });
}
""",
        True,
    ),
    (
        'js_react_effect_race', 'typescript', 'ui/panel.tsx',
        """\
function updatePanel(tab: string) {
  fetch(`/t/${tab}`).then(r => r.json()).then(d => {
    setPanel(d);
  });
}
""",
        True,
    ),
    (
        'py_async_state_race', 'python', 'app/view.py',
        """\
async def load_item(self, item_id):
    data = await fetch_item(item_id)
    self.current_item = data
""",
        True,
    ),
    (
        'js_abort_controller_safe', 'javascript', 'ui/safe_abort.js',
        """\
async function loadSearch(query) {
  const ctrl = new AbortController();
  const res = await fetch(`/api?q=${query}`, { signal: ctrl.signal });
  el.innerHTML = await res.text();
}
""",
        False,
    ),
    (
        'js_generation_counter_safe', 'javascript', 'ui/safe_gen.js',
        """\
let latestReq = 0;
async function loadSearch(query) {
  const reqId = ++latestReq;
  const res = await fetch(`/api?q=${query}`);
  if (reqId !== latestReq) return;
  el.innerHTML = await res.text();
}
""",
        False,
    ),
    (
        'js_identity_check_safe', 'javascript', 'ui/safe_id.js',
        """\
function selectUser(id) {
  fetch(`/u/${id}`).then(r => r.json()).then(d => {
    if (state.selected === id) { state.user = d; }
  });
}
""",
        False,
    ),
    (
        'js_cancelled_flag_safe', 'javascript', 'ui/safe_cancel.js',
        """\
function useData(id) {
  let cancelled = false;
  fetch(`/u/${id}`).then(r => r.json()).then(d => {
    if (!cancelled) setPanel(d);
  });
}
""",
        False,
    ),
    (
        'js_oneshot_init_safe', 'javascript', 'ui/init.js',
        """\
function boot() {
  fetch("/api/config").then(r => r.json()).then(d => {
    console.log(d);
  });
}
""",
        False,
    ),
)

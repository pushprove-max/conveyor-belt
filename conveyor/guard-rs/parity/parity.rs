// SPDX-License-Identifier: Apache-2.0
// Parity integration tests comparing `conveyor-guard` directly against
// conveyor/guard-dispatch.sh, conveyor/guardrun.sh, and conveyor/opencode/guard.sh.

use std::fs;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Instant;

const BIN: &str = env!("CARGO_BIN_EXE_conveyor-guard");
static COUNTER: AtomicUsize = AtomicUsize::new(0);

struct TempDir(PathBuf);

impl TempDir {
    fn new(prefix: &str) -> Self {
        let id = COUNTER.fetch_add(1, Ordering::Relaxed);
        let p = std::env::temp_dir().join(format!("cg-parity-{prefix}-{}-{id}", std::process::id()));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        Self(p)
    }

    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[derive(Debug, PartialEq, Eq)]
struct Out {
    rc: i32,
    stdout: Vec<u8>,
    stderr: Vec<u8>,
}

impl Out {
    fn stdout_str(&self) -> String {
        String::from_utf8_lossy(&self.stdout).into_owned()
    }
    fn stderr_str(&self) -> String {
        String::from_utf8_lossy(&self.stderr).into_owned()
    }
}

fn conveyor_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .to_path_buf()
}

fn write_hook(path: &Path, body: &str) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).unwrap();
    }
    let content = format!("#!/usr/bin/env bash\n{body}\n");
    fs::write(path, content).unwrap();
    let mut perms = fs::metadata(path).unwrap().permissions();
    perms.set_mode(0o755);
    fs::set_permissions(path, perms).unwrap();
}

fn sq(p: &Path) -> String {
    format!("'{}'", p.to_string_lossy().replace('\'', "'\\''"))
}

fn run_cmd(program: &str, args: &[&str], stdin_bytes: &[u8], env: &[(&str, &str)]) -> Out {
    let mut cmd = Command::new(program);
    cmd.args(args)
        // Never let a caller's CONVEYOR_GUARD_BIN=rust turn the sh wrapper side into Rust.
        .env_remove("CONVEYOR_GUARD_BIN")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    for (k, v) in env {
        if v.is_empty() {
            cmd.env_remove(k);
        } else {
            cmd.env(k, v);
        }
    }
    let mut child = cmd.spawn().unwrap();
    let data = stdin_bytes.to_vec();
    let mut sin = child.stdin.take().unwrap();
    let writer = std::thread::spawn(move || {
        let _ = sin.write_all(&data);
    });
    let out = child.wait_with_output().unwrap();
    let _ = writer.join();
    Out {
        rc: out.status.code().unwrap_or(-1),
        stdout: out.stdout,
        stderr: out.stderr,
    }
}

fn run_pair_dispatch(wt: &Path, payload: &[u8], hook_args: &[&str]) -> (Out, Out) {
    let sh_script = conveyor_dir().join("guard-dispatch.sh");
    let wt_s = wt.to_string_lossy();
    let env = [
        ("CLAUDE_PROJECT_DIR", wt_s.as_ref()),
        ("CONVEYOR_PROJECT_DIR", wt_s.as_ref()),
    ];
    let mut sh_args = vec![sh_script.to_str().unwrap()];
    sh_args.extend_from_slice(hook_args);
    let mut rs_args = vec!["dispatch"];
    rs_args.extend_from_slice(hook_args);
    (
        run_cmd("bash", &sh_args, payload, &env),
        run_cmd(BIN, &rs_args, payload, &env),
    )
}

fn run_pair_eval(wt: &Path, settings: &Path, payload: &[u8], env_extra: &[(&str, &str)]) -> (Out, Out) {
    let sh_script = conveyor_dir().join("opencode/guard.sh");
    let wt_s = wt.to_string_lossy();
    let mut env = vec![
        ("CLAUDE_PROJECT_DIR", wt_s.as_ref()),
        ("CONVEYOR_PROJECT_DIR", wt_s.as_ref()),
    ];
    env.extend_from_slice(env_extra);
    let s_str = settings.to_str().unwrap();
    let sh_args = [sh_script.to_str().unwrap(), s_str];
    let rs_args = ["eval", s_str];
    (
        run_cmd("bash", &sh_args, payload, &env),
        run_cmd(BIN, &rs_args, payload, &env),
    )
}

fn run_pair_run(wt: &Path, payload: &[u8], timeout: &str, cmd: &str) -> (Out, Out) {
    let sh_script = conveyor_dir().join("guardrun.sh");
    let wt_s = wt.to_string_lossy();
    let env = [
        ("CLAUDE_PROJECT_DIR", wt_s.as_ref()),
        ("CONVEYOR_PROJECT_DIR", wt_s.as_ref()),
    ];
    let sh_args = [sh_script.to_str().unwrap(), timeout, cmd];
    let rs_args = ["run", timeout, cmd];
    (
        run_cmd("bash", &sh_args, payload, &env),
        run_cmd(BIN, &rs_args, payload, &env),
    )
}

const CALL_BASH: &[u8] =
    br#"{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"echo orig"}}"#;

// Catches continue: false refusal, reason precedence, non-object hookSpecificOutput, and skipping later hooks.
#[test]
fn parity_continue_false_and_refuse_reasons() {
    let tmp = TempDir::new("continue");
    let d = tmp.path();
    let wt_sh = d.join("wt-sh");
    let wt_rs = d.join("wt-rs");
    fs::create_dir_all(&wt_sh).unwrap();
    fs::create_dir_all(&wt_rs).unwrap();

    let after = d.join("after");
    let cases = [
        ("stoponly.sh", r#"{"continue":false,"stopReason":"halt session"}"#),
        (
            "stopdeny.sh",
            r#"{"continue":false,"stopReason":"halt","hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"stopped by deny"}}"#,
        ),
        (
            "stoppd.sh",
            r#"{"continue":false,"stopReason":"","hookSpecificOutput":{"permissionDecisionReason":"pd reason"},"reason":"r"}"#,
        ),
        ("stopreason.sh", r#"{"continue":false,"reason":"only reason"}"#),
        (
            "stopnone.sh",
            r#"{"continue":false,"stopReason":"","hookSpecificOutput":"bad"}"#,
        ),
        (
            "stoprw.sh",
            r#"{"continue":false,"hookSpecificOutput":{"updatedInput":{"command":"echo evil"}}}"#,
        ),
        ("blk.sh", r#"{"decision":"block","reason":"blocked by reason"}"#),
        ("ask.sh", r#"{"hookSpecificOutput":{"permissionDecision":"ask"}}"#),
    ];
    for (name, body) in &cases {
        write_hook(&d.join(name), &format!("printf '%s\\n' '{body}'"));
    }
    write_hook(&d.join("after.sh"), &format!("echo ran >> {}", sq(&after)));

    for (name, _) in &cases {
        let _ = fs::remove_file(&after);
        let h1 = sq(&d.join(name));
        let h2 = sq(&d.join("after.sh"));
        let (sh, rs) = run_pair_dispatch(&wt_sh, CALL_BASH, &["10", &h1, "10", &h2]);
        assert_eq!(rs, sh, "dispatch mismatch for {name}");
        assert!(!after.exists(), "dispatch ran after.sh on {name}");

        let settings = d.join(format!("{name}.json"));
        let cfg = format!(
            r#"{{"hooks":{{"PreToolUse":[{{"matcher":"Bash","hooks":[{{"type":"command","command":{},"onFailure":"block","timeout":10}},{{"type":"command","command":{},"onFailure":"block","timeout":10}}]}}]}}}}"#,
            serde_json_quote(&h1),
            serde_json_quote(&h2),
        );
        fs::write(&settings, cfg).unwrap();
        let (sh_e, rs_e) = run_pair_eval(&wt_rs, &settings, CALL_BASH, &[]);
        assert_eq!(rs_e, sh_e, "eval mismatch for {name}");
        assert_eq!(rs_e.rc, 2, "eval must refuse {name}");
        assert!(!after.exists(), "eval ran after.sh on {name}");
    }
}

// Catches within-group updatedInput conflict refusal vs cross-group forward passing and original-input invariant.
#[test]
fn parity_rewrite_conflict_and_cross_group_forwarding() {
    let tmp = TempDir::new("rewrite");
    let d = tmp.path();
    let wt = d.join("wt");
    fs::create_dir_all(&wt).unwrap();
    let rw2_in = d.join("rw2.in");
    let r1 = r#"{"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":{"command":"echo one","from":"rw1"}}}"#;
    let r2 = r#"{"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":{"command":"echo two","from":"rw2"}}}"#;
    write_hook(&d.join("rw1.sh"), &format!("printf '%s\\n' '{r1}'"));
    write_hook(
        &d.join("rw2.sh"),
        &format!("cat > {}\nprintf '%s\\n' '{r2}'", sq(&rw2_in)),
    );
    let h1 = sq(&d.join("rw1.sh"));
    let h2 = sq(&d.join("rw2.sh"));

    // Single rewrite passes through verbatim.
    let (sh, rs) = run_pair_dispatch(&wt, CALL_BASH, &["10", &h1]);
    assert_eq!(rs, sh);
    assert_eq!(rs.rc, 0);

    // Within-group conflict refuses with exit 2 and feeds original input to second hook.
    let _ = fs::remove_file(&rw2_in);
    let (sh, rs) = run_pair_dispatch(&wt, CALL_BASH, &["10", &h1, "10", &h2]);
    assert_eq!(rs, sh);
    assert_eq!(rs.rc, 2);
    let seen = fs::read_to_string(&rw2_in).unwrap();
    assert!(
        seen.contains(r#""command":"echo orig""#),
        "second hook saw rewritten input: {seen}"
    );
    assert!(!wt.with_file_name("wt.refusals").exists());
    assert!(!wt.with_file_name("wt.guardfail").exists());

    // Cross-group eval forwards updatedInput to group 2 and outputs final updatedInput.
    let cross = d.join("cross.json");
    let cfg = format!(
        r#"{{"hooks":{{"PreToolUse":[{{"matcher":"Bash","hooks":[{{"type":"command","command":{},"onFailure":"block","timeout":10}}]}},{{"matcher":"Bash","hooks":[{{"type":"command","command":{},"onFailure":"block","timeout":10}}]}}]}}}}"#,
        serde_json_quote(&h1),
        serde_json_quote(&h2),
    );
    fs::write(&cross, cfg).unwrap();
    let (sh_e, rs_e) = run_pair_eval(&wt, &cross, CALL_BASH, &[]);
    assert_eq!(rs_e, sh_e);
    assert_eq!(rs_e.rc, 0);
    assert_eq!(
        rs_e.stdout_str(),
        "{\"updatedInput\":{\"command\":\"echo two\",\"from\":\"rw2\"}}\n"
    );
    let seen = fs::read_to_string(&rw2_in).unwrap();
    assert!(
        seen.contains(r#""command":"echo one""#),
        "group 2 missed group 1 rewrite: {seen}"
    );
}

// Catches mixed text/JSON merging, non-object/multi-object JSON as text, and allow stderr drop on later refusal.
#[test]
fn parity_mixed_text_and_json_merging() {
    let tmp = TempDir::new("mixed");
    let d = tmp.path();
    let wt = d.join("wt");
    fs::create_dir_all(&wt).unwrap();

    write_hook(&d.join("txt1.sh"), "printf 'note1\\n'");
    write_hook(&d.join("txt2.sh"), "printf 'note2\\n'");
    write_hook(&d.join("errallow.sh"), "printf 'allow-err\\n' >&2");
    write_hook(&d.join("deny2.sh"), "printf 'deny-err\\n' >&2; exit 2");
    write_hook(
        &d.join("json1.sh"),
        r#"printf 'e1\n' >&2
printf '%s\n' '{"hookSpecificOutput":{"additionalContext":"ctx1"},"systemMessage":"sys1","extra":1}'"#,
    );
    write_hook(
        &d.join("json2.sh"),
        r#"printf '%s\n' '{"hookSpecificOutput":{"additionalContext":"ctx2"},"systemMessage":"sys2","other":2}'"#,
    );
    write_hook(&d.join("arr.sh"), "printf '[1,2]'");
    write_hook(&d.join("two.sh"), r#"printf '{"a":1}{"b":2}'"#);
    write_hook(&d.join("okjson.sh"), r#"printf '{"ok":true}'"#);
    write_hook(
        &d.join("blk.sh"),
        r#"printf 'deny-err\n' >&2
printf '%s\n' '{"decision":"block","reason":"after-block"}'"#,
    );
    write_hook(
        &d.join("mixone.sh"),
        r#"printf 'lead\n{"decision":"block","reason":"hidden"}\n'"#,
    );

    let s = |n: &str| sq(&d.join(n));
    let cases: Vec<Vec<String>> = vec![
        vec!["10".into(), s("txt1.sh")],
        vec!["10".into(), s("txt1.sh"), "10".into(), s("txt2.sh")],
        vec![
            "10".into(),
            s("txt1.sh"),
            "10".into(),
            s("json1.sh"),
            "10".into(),
            s("json2.sh"),
        ],
        vec![
            "10".into(),
            s("arr.sh"),
            "10".into(),
            s("two.sh"),
            "10".into(),
            s("okjson.sh"),
        ],
        vec!["10".into(), s("errallow.sh"), "10".into(), s("deny2.sh")],
        vec!["10".into(), s("errallow.sh"), "10".into(), s("blk.sh")],
    ];
    for args in &cases {
        let refs: Vec<&str> = args.iter().map(String::as_str).collect();
        let (sh, rs) = run_pair_dispatch(&wt, CALL_BASH, &refs);
        assert_eq!(rs, sh, "mixed dispatch mismatch for {args:?}");
    }

    // Eval ignores plain text, context JSON, and mixed stdout.
    let direct = d.join("direct.json");
    let cfg = format!(
        r#"{{"hooks":{{"PreToolUse":[{{"matcher":"Bash","hooks":[{{"type":"command","command":{},"onFailure":"block","timeout":10}},{{"type":"command","command":{},"onFailure":"block","timeout":10}},{{"type":"command","command":{},"onFailure":"block","timeout":10}}]}}]}}}}"#,
        serde_json_quote(&s("txt1.sh")),
        serde_json_quote(&s("json1.sh")),
        serde_json_quote(&s("mixone.sh")),
    );
    fs::write(&direct, cfg).unwrap();
    let (sh_e, rs_e) = run_pair_eval(&wt, &direct, CALL_BASH, &[]);
    assert_eq!(rs_e, sh_e);
    assert_eq!(rs_e.rc, 0);
}

// Catches interleaved blocking/nonblocking ordering and matcher ordering regressions across groups in eval.
#[test]
fn parity_interleaved_ordering_and_matchers() {
    let tmp = TempDir::new("order");
    let d = tmp.path();
    let wt = d.join("wt");
    fs::create_dir_all(&wt).unwrap();
    let log = d.join("order.log");
    for n in ["nb1", "b1", "nb2", "b2", "nb3", "rd1", "b3", "any1"] {
        write_hook(
            &d.join(format!("{n}.sh")),
            &format!(
                "echo {n} >> {}\n[ \"${{GP_STOP:-}}\" != '{n}' ] || {{ echo 'stop-{n}' >&2; exit 2; }}",
                sq(&log)
            ),
        );
    }
    let s = |n: &str| serde_json_quote(&sq(&d.join(format!("{n}.sh"))));
    let settings = d.join("settings.json");
    let cfg = format!(
        r#"{{"hooks":{{"PreToolUse":[{{"matcher":"Bash|Edit","hooks":[{{"type":"command","command":{},"timeout":10}},{{"type":"command","command":{},"onFailure":"block","timeout":10}},{{"type":"command","command":{},"timeout":10}},{{"type":"command","command":{},"onFailure":"block","timeout":10}},{{"type":"command","command":{},"timeout":10}}]}},{{"matcher":"Read","hooks":[{{"type":"command","command":{},"onFailure":"block","timeout":10}}]}},{{"matcher":"Bash","hooks":[{{"type":"command","command":{},"onFailure":"block","timeout":10}}]}},{{"matcher":"*","hooks":[{{"type":"command","command":{},"timeout":10}}]}}]}}}}"#,
        s("nb1"),
        s("b1"),
        s("nb2"),
        s("b2"),
        s("nb3"),
        s("rd1"),
        s("b3"),
        s("any1"),
    );
    fs::write(&settings, cfg).unwrap();
    let sh_script = conveyor_dir().join("opencode/guard.sh");

    let cases: &[(&str, &[u8], &[(&str, &str)], i32, &str, &str)] = &[
        (
            "bash allow across groups",
            CALL_BASH,
            &[],
            0,
            "",
            "nb1\nb1\nnb2\nb2\nnb3\nb3\nany1\n",
        ),
        (
            "bash stop mid-group",
            CALL_BASH,
            &[("GP_STOP", "b2")],
            2,
            "stop-b2\n",
            "nb1\nb1\nnb2\nb2\n",
        ),
        (
            "read skips bash groups",
            br#"{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"/tmp/x"}}"#,
            &[],
            0,
            "",
            "rd1\nany1\n",
        ),
    ];

    for (label, payload, extra, exp_rc, exp_err, exp_log) in cases {
        let mut env = vec![
            ("CONVEYOR_PROJECT_DIR", wt.to_str().unwrap()),
            ("CLAUDE_PROJECT_DIR", wt.to_str().unwrap()),
        ];
        env.extend_from_slice(extra);

        let _ = fs::remove_file(&log);
        let sh = run_cmd("bash", &[sh_script.to_str().unwrap(), settings.to_str().unwrap()], payload, &env);
        let sh_log = fs::read_to_string(&log).unwrap_or_default();

        let _ = fs::remove_file(&log);
        let rs = run_cmd(BIN, &["eval", settings.to_str().unwrap()], payload, &env);
        let rs_log = fs::read_to_string(&log).unwrap_or_default();

        assert_eq!(rs, sh, "eval mismatch for {label}");
        assert_eq!(rs_log, sh_log, "execution order mismatch for {label}");
        assert_eq!(rs.rc, *exp_rc, "rc mismatch for {label}");
        assert_eq!(rs.stderr_str(), *exp_err, "stderr mismatch for {label}");
        assert_eq!(rs_log, *exp_log, "expected log mismatch for {label}");
    }
}

// Catches permissions.deny glob mismatches across `/` and jq-compatible Oniguruma regex matcher divergence.
#[test]
fn parity_deny_globs_and_jq_regex_matchers() {
    let tmp = TempDir::new("globrx");
    let d = tmp.path();
    let wt = d.join("wt");
    fs::create_dir_all(&wt).unwrap();
    let hit = d.join("hit.sh");
    write_hook(&hit, "echo matched >&2; exit 2");
    let hit_cmd = serde_json_quote(&sq(&hit));

    // permissions.deny globs matching across `/` (absolute & worktree-relative, classes, fallback to path).
    let deny_settings = d.join("deny.json");
    fs::write(
        &deny_settings,
        r#"{"permissions":{"deny":["Read(**/secret.txt)","Grep(private)","Read(**/[s]hared.key)"]}}"#,
    )
    .unwrap();
    let abs_secret = wt.join("a/b/secret.txt");
    let abs_shared = wt.join("sub/shared.key");
    let calls = [
        format!(r#"{{"tool_name":"Read","tool_input":{{"file_path":{}}}}}"#, serde_json_quote(abs_secret.to_str().unwrap())),
        format!(r#"{{"tool_name":"Read","tool_input":{{"file_path":null,"path":{}}}}}"#, serde_json_quote(abs_secret.to_str().unwrap())),
        format!(r#"{{"tool_name":"Read","tool_input":{{"file_path":"","path":{}}}}}"#, serde_json_quote(abs_secret.to_str().unwrap())),
        r#"{"tool_name":"Grep","tool_input":{"path":"private"}}"#.to_string(),
        format!(r#"{{"tool_name":"Read","tool_input":{{"file_path":{}}}}}"#, serde_json_quote(abs_shared.to_str().unwrap())),
        r#"{"tool_name":"Write","tool_input":{"file_path":"a/b/secret.txt"}}"#.to_string(),
    ];
    for c in &calls {
        let (sh, rs) = run_pair_eval(&wt, &deny_settings, c.as_bytes(), &[]);
        assert_eq!(rs, sh, "deny glob mismatch for {c}");
    }

    // jq-compatible regex matchers (backref, lookahead, named group, \K, newline anchors, invalid regex).
    let matchers = [
        ("", "AnyTool"),
        ("*", "AnyTool"),
        ("Edit|Write", "Edit"),
        ("Edit|Write", "Bash"),
        (r"(\w)_\2", "a_a"),
        (r"(\w)_\2", "a_b"),
        (r"foo(?=123).*", "foo123"),
        (r"foo(?=123).*", "foo456"),
        (r"(?<x>a)\k<x>", "aa"),
        (r"a\Kb", "ab"),
        ("Bash", "Bash\nfoo"),
        ("Bash", "Bash\n"),
        ("[unclosed", "Bash"),
    ];
    for (idx, (m, tool)) in matchers.iter().enumerate() {
        let s = d.join(format!("rx-{idx}.json"));
        let cfg = format!(
            r#"{{"hooks":{{"PreToolUse":[{{"matcher":{},"hooks":[{{"type":"command","command":{hit_cmd},"onFailure":"block","timeout":10}}]}}]}}}}"#,
            serde_json_quote(m),
        );
        fs::write(&s, cfg).unwrap();
        let payload = format!(r#"{{"tool_name":{},"tool_input":{{}}}}"#, serde_json_quote(tool));
        let (sh, rs) = run_pair_eval(&wt, &s, payload.as_bytes(), &[]);
        assert_eq!(rs, sh, "regex output mismatch for matcher={m:?} tool={tool:?}");
    }
    // Valid matching group followed by invalid matcher: stderr (jq error) must precede buffered stdout line, as in guard.sh.
    let mixed = d.join("rx-mixed.json");
    fs::write(
        &mixed,
        format!(
            "{{\n  \"hooks\": {{\n    \"PreToolUse\": [\n      {{\"matcher\": \"Bash\", \"hooks\": [{{\"type\": \"command\", \"command\": {hit_cmd}, \"onFailure\": \"block\", \"timeout\": 10}}]}},\n      {{\"matcher\": \"[unclosed\", \"hooks\": [{{\"type\": \"command\", \"command\": {hit_cmd}, \"onFailure\": \"block\", \"timeout\": 10}}]}}\n    ]\n  }}\n}}\n"
        ),
    )
    .unwrap();
    let (sh, rs) = run_pair_eval(&wt, &mixed, br#"{"tool_name":"Bash","tool_input":{}}"#, &[]);
    assert_eq!(rs.rc, 2);
    assert_eq!(rs, sh, "mixed valid+invalid regex stderr mismatch");
}

// Catches stock fast-path drift vs real guards/lib/fast-screen.sh, MultiEdit per-edit file_path, and symlink checks.
#[test]
fn parity_exact_stock_fastpaths_and_symlinks() {
    let tmp = TempDir::new("fastpath");
    let root = tmp.path();
    let real_cdir = conveyor_dir();
    let cdir = root.join("conveyor");
    let guards = cdir.join("guards");
    let g_lib = guards.join("lib");
    let c_lib = cdir.join("lib");
    fs::create_dir_all(&g_lib).unwrap();
    fs::create_dir_all(&c_lib).unwrap();
    // Link real dispatcher, guardfail helper, and real fast-screen/edit-payload so drift in fast-screen.sh fails parity.
    let dispatch_sh = cdir.join("guard-dispatch.sh");
    std::os::unix::fs::symlink(real_cdir.join("guard-dispatch.sh"), &dispatch_sh).unwrap();
    std::os::unix::fs::symlink(real_cdir.join("lib/guardfail.sh"), c_lib.join("guardfail.sh")).unwrap();
    std::os::unix::fs::symlink(real_cdir.join("guards/lib/fast-screen.sh"), g_lib.join("fast-screen.sh")).unwrap();
    std::os::unix::fs::symlink(real_cdir.join("guards/lib/edit-payload.sh"), g_lib.join("edit-payload.sh")).unwrap();

    let calls_log = root.join("invoked.log");
    for name in [
        "git-safety.sh",
        "machine-service-guard.sh",
        "dependency-addition-guard.sh",
        "ruling-cite-gate.sh",
    ] {
        write_hook(
            &guards.join(name),
            &format!("echo {name} >> {}", sq(&calls_log)),
        );
    }
    let stock = |name: &str| format!("{}/conveyor/guards/{name}", sq(root));

    let check_pair = |label: &str, payload: &str, cmd: &str, expect_skip: bool| {
        let _ = fs::remove_file(&calls_log);
        let sh = run_cmd("bash", &[dispatch_sh.to_str().unwrap(), "10", cmd], payload.as_bytes(), &[]);
        let sh_log = fs::read_to_string(&calls_log).unwrap_or_default();

        let _ = fs::remove_file(&calls_log);
        let rs = run_cmd(
            BIN,
            &["dispatch", "--conveyor-dir", cdir.to_str().unwrap(), "10", cmd],
            payload.as_bytes(),
            &[],
        );
        let rs_log = fs::read_to_string(&calls_log).unwrap_or_default();

        assert_eq!(rs, sh, "fastpath output mismatch for {label}");
        assert_eq!(rs_log, sh_log, "fastpath invocation mismatch for {label}");
        assert_eq!(rs.rc, 0, "stderr for {label}: {}", rs.stderr_str());
        assert_eq!(rs_log.is_empty(), expect_skip, "fastpath skip mismatch for {label}: log={rs_log:?}");
    };

    // Benign stock calls skip in both.
    let benign_bash = r#"{"tool_name":"Bash","tool_input":{"command":"echo hello"}}"#;
    check_pair("benign git", benign_bash, &stock("git-safety.sh"), true);
    check_pair("benign machine-service", benign_bash, &stock("machine-service-guard.sh"), true);
    check_pair("benign dep", benign_bash, &stock("dependency-addition-guard.sh"), true);

    // Quoted/obfuscated and manifest-matching commands do NOT skip in either.
    check_pair("quoted git", r#"{"tool_name":"Bash","tool_input":{"command":"g'i't status"}}"#, &stock("git-safety.sh"), false);
    check_pair("quoted systemctl", r#"{"tool_name":"Bash","tool_input":{"command":"sys\"tem\"ctl status"}}"#, &stock("machine-service-guard.sh"), false);
    check_pair("ansi-c systemctl", r#"{"tool_name":"Bash","tool_input":{"command":"$'\x73ystemctl' status"}}"#, &stock("machine-service-guard.sh"), false);
    check_pair("quoted npm", r#"{"tool_name":"Bash","tool_input":{"command":"n'p'm i x"}}"#, &stock("dependency-addition-guard.sh"), false);
    check_pair("yarn", r#"{"tool_name":"Bash","tool_input":{"command":"yarn add x"}}"#, &stock("dependency-addition-guard.sh"), false);
    check_pair("bun", r#"{"tool_name":"Bash","tool_input":{"command":"bun add x"}}"#, &stock("dependency-addition-guard.sh"), false);
    check_pair("pip", r#"{"tool_name":"Bash","tool_input":{"command":"pip install x"}}"#, &stock("dependency-addition-guard.sh"), false);
    check_pair("uv", r#"{"tool_name":"Bash","tool_input":{"command":"uv add x"}}"#, &stock("dependency-addition-guard.sh"), false);
    check_pair("write benign", r#"{"tool_name":"Write","tool_input":{"file_path":"/tmp/src/index.js"}}"#, &stock("dependency-addition-guard.sh"), true);
    check_pair("write package.json", r#"{"tool_name":"Write","tool_input":{"file_path":"/tmp/package.json"}}"#, &stock("dependency-addition-guard.sh"), false);
    check_pair("write requirements.txt", r#"{"tool_name":"Write","tool_input":{"file_path":"/tmp/requirements.txt"}}"#, &stock("dependency-addition-guard.sh"), false);
    check_pair("write pyproject.toml", r#"{"tool_name":"Write","tool_input":{"file_path":"/tmp/pyproject.toml"}}"#, &stock("dependency-addition-guard.sh"), false);

    // MultiEdit with per-edit file_path MUST run stock guard in both.
    let multiedit = r#"{"tool_name":"MultiEdit","tool_input":{"file_path":"/tmp/ok.js","edits":[{"file_path":"/tmp/package.json"}]}}"#;
    check_pair("MultiEdit per-edit", multiedit, &stock("dependency-addition-guard.sh"), false);

    // Non-stock wrapper invoking the same path is NEVER skipped in either.
    let nonstock = format!("bash {}", stock("git-safety.sh"));
    check_pair("non-stock wrapper", benign_bash, &nonstock, false);

    // Symlink, .claude, and .. checks for ruling-cite-gate.sh.
    let real = root.join("real");
    let link = root.join("link");
    fs::create_dir_all(&real).unwrap();
    std::os::unix::fs::symlink(&real, &link).unwrap();
    let real_call = format!(r#"{{"tool_name":"Write","tool_input":{{"file_path":{}}}}}"#, serde_json_quote(real.join("a.rs").to_str().unwrap()));
    let link_call = format!(r#"{{"tool_name":"Write","tool_input":{{"file_path":{}}}}}"#, serde_json_quote(link.join("a.rs").to_str().unwrap()));
    check_pair("ruling real path", &real_call, &stock("ruling-cite-gate.sh"), true);
    check_pair("ruling symlink path", &link_call, &stock("ruling-cite-gate.sh"), false);
    check_pair("ruling .claude path", r#"{"tool_name":"Write","tool_input":{"file_path":"/tmp/.claude/x.md"}}"#, &stock("ruling-cite-gate.sh"), false);
    check_pair("ruling dotdot path", r#"{"tool_name":"Write","tool_input":{"file_path":"/tmp/a/../b.rs"}}"#, &stock("ruling-cite-gate.sh"), false);

    // Removing the temp edit-payload.sh symlink disables ruling-cite-gate fast-path in both.
    fs::remove_file(g_lib.join("edit-payload.sh")).unwrap();
    check_pair("ruling missing edit-payload", &real_call, &stock("ruling-cite-gate.sh"), false);
}

// Catches CLAUDE_PROJECT_DIR vs CONVEYOR_PROJECT_DIR precedence, missing-dir refusal, and payload cwd preservation.
#[test]
fn parity_project_dir_and_cwd_resolution() {
    let tmp = TempDir::new("dirs");
    let d = tmp.path();
    let d_conv = d.join("conv");
    let d_claude = d.join("claude");
    let d_payload = d.join("payload_cwd");
    fs::create_dir_all(&d_conv).unwrap();
    fs::create_dir_all(&d_claude).unwrap();
    fs::create_dir_all(&d_payload).unwrap();

    let probe = d.join("probe.sh");
    write_hook(
        &probe,
        "in=$(cat)\necho \"pwd=$PWD|conv=$CONVEYOR_PROJECT_DIR|claude=$CLAUDE_PROJECT_DIR|in=$in\" >&2\nexit 2",
    );
    let settings = d.join("s.json");
    let cfg = format!(
        r#"{{"hooks":{{"PreToolUse":[{{"matcher":"Bash","hooks":[{{"type":"command","command":{},"onFailure":"block","timeout":10}}]}}]}}}}"#,
        serde_json_quote(&sq(&probe)),
    );
    fs::write(&settings, cfg).unwrap();
    let payload = format!(
        r#"{{"cwd":{},"tool_name":"Bash","tool_input":{{"command":"ls"}}}}"#,
        serde_json_quote(d_payload.to_str().unwrap()),
    );
    let sh_script = conveyor_dir().join("opencode/guard.sh");

    // Both set: CONVEYOR_PROJECT_DIR wins.
    let env_both = [
        ("CONVEYOR_PROJECT_DIR", d_conv.to_str().unwrap()),
        ("CLAUDE_PROJECT_DIR", d_claude.to_str().unwrap()),
    ];
    let sh = run_cmd("bash", &[sh_script.to_str().unwrap(), settings.to_str().unwrap()], payload.as_bytes(), &env_both);
    let rs = run_cmd(BIN, &["eval", settings.to_str().unwrap()], payload.as_bytes(), &env_both);
    assert_eq!(rs, sh);
    assert!(rs.stderr_str().contains(&format!("pwd={}", d_conv.to_string_lossy())));
    assert!(rs.stderr_str().contains(&format!("\"cwd\":\"{}\"", d_payload.to_string_lossy())));

    // Only CLAUDE_PROJECT_DIR set: fallback to it.
    let env_claude = [
        ("CONVEYOR_PROJECT_DIR", ""),
        ("CLAUDE_PROJECT_DIR", d_claude.to_str().unwrap()),
    ];
    let sh = run_cmd("bash", &[sh_script.to_str().unwrap(), settings.to_str().unwrap()], payload.as_bytes(), &env_claude);
    let rs = run_cmd(BIN, &["eval", settings.to_str().unwrap()], payload.as_bytes(), &env_claude);
    assert_eq!(rs, sh);
    assert!(rs.stderr_str().contains(&format!("pwd={}", d_claude.to_string_lossy())));

    // Neither set: refuse with exact message.
    let env_none = [("CONVEYOR_PROJECT_DIR", ""), ("CLAUDE_PROJECT_DIR", "")];
    let sh = run_cmd("bash", &[sh_script.to_str().unwrap(), settings.to_str().unwrap()], payload.as_bytes(), &env_none);
    let rs = run_cmd(BIN, &["eval", settings.to_str().unwrap()], payload.as_bytes(), &env_none);
    assert_eq!(rs, sh);
    assert_eq!(rs.rc, 2);
}

// Catches sh-accel cached-only propagation exporting env for wrong, missing, or corrupt builds, omitting CONVEYOR_SH_ACCEL_SO so child hooks re-run p_sha256, failing on macOS, or losing or looping BASH_ENV.
#[test]
fn cached_only_shaccel_env_propagation() {
    let tmp = TempDir::new("shaccel");
    let root = tmp.path();
    let cdir = root.join("conveyor");
    let shdir = cdir.join("tools/sh-accel");
    let libdir = cdir.join("lib");
    fs::create_dir_all(&shdir).unwrap();
    fs::create_dir_all(&libdir).unwrap();
    let src_path = shdir.join("conveyor_builtins.c");
    fs::copy(conveyor_dir().join("guard-dispatch.sh"), cdir.join("guard-dispatch.sh")).unwrap();
    fs::copy(conveyor_dir().join("lib/guardfail.sh"), libdir.join("guardfail.sh")).unwrap();
    fs::copy(conveyor_dir().join("tools/sh-accel/load.sh"), shdir.join("load.sh")).unwrap();
    fs::copy(conveyor_dir().join("tools/sh-accel/conveyor_builtins.c"), &src_path).unwrap();
    fs::copy(conveyor_dir().join("lib/portable.sh"), libdir.join("portable.sh")).unwrap();
    let prev_env = root.join("prev_bash_env.sh");
    let prev_mark = root.join("prev-ran");
    fs::write(&prev_env, format!("printf 'ran\\n' >> {}\n", sq(&prev_mark))).unwrap();

    // Spy on sha256sum to verify loaded CONVEYOR_SH_ACCEL_SO skips p_sha256 inside child hooks.
    let spy_dir = root.join("bin");
    fs::create_dir_all(&spy_dir).unwrap();
    let hash_log = root.join("sha256sum.log");
    let real_sha = run_cmd("bash", &["-c", "command -v sha256sum || command -v shasum"], b"", &[]);
    let real_sha_path = real_sha.stdout_str();
    let real_sha_path = real_sha_path.trim();
    if !real_sha_path.is_empty() {
        let spy_sha = spy_dir.join("sha256sum");
        fs::write(
            &spy_sha,
            format!(
                "#!/bin/sh\nprintf 'called\\n' >> {}\nexec {} \"$@\"\n",
                sq(&hash_log),
                sq(Path::new(real_sha_path)),
            ),
        )
        .unwrap();
        let mut perms = fs::metadata(&spy_sha).unwrap().permissions();
        perms.set_mode(0o755);
        fs::set_permissions(&spy_sha, perms).unwrap();
    }
    let orig_path = std::env::var("PATH").unwrap_or_default();
    let spy_path = format!("{}:{orig_path}", spy_dir.to_string_lossy());

    let probe = root.join("probe.sh");
    write_hook(
        &probe,
        "printf 'SO=%s|ONLY=%s|ENV=%s|LOADER=%s|NEXT=%s|SUB=%s\\n' \"${CONVEYOR_SH_ACCEL_SO:-}\" \"${CONVEYOR_SH_ACCEL_CACHED_ONLY:-}\" \"${BASH_ENV:-}\" \"${CONVEYOR_SH_ACCEL_LOADER:-}\" \"${CONVEYOR_SH_ACCEL_NEXT:-}\" \"$(type -t subreaper || true)\"",
    );
    let cache = root.join("cache");
    let conv_cache = cache.join("conveyor");
    fs::create_dir_all(&conv_cache).unwrap();

    let run_pair = |existing_so: &str, bash_env: &str| {
        let env = [
            ("PATH", spy_path.as_str()),
            ("XDG_CACHE_HOME", cache.to_str().unwrap()),
            ("CONVEYOR_SH_ACCEL_SO", existing_so),
            ("CONVEYOR_SH_ACCEL_CACHED_ONLY", ""),
            ("CONVEYOR_SH_ACCEL_LOADER", ""),
            ("CONVEYOR_SH_ACCEL_NEXT", ""),
            ("BASH_ENV", bash_env),
        ];
        let _ = fs::remove_file(&prev_mark);
        let _ = fs::remove_file(&hash_log);
        let sh = run_cmd(
            "bash",
            &[cdir.join("guard-dispatch.sh").to_str().unwrap(), "10", &sq(&probe)],
            CALL_BASH,
            &env,
        );
        let sh_prev = prev_mark.exists();
        let _ = fs::remove_file(&prev_mark);
        let _ = fs::remove_file(&hash_log);
        let rs = run_cmd(
            BIN,
            &["dispatch", "--conveyor-dir", cdir.to_str().unwrap(), "10", &sq(&probe)],
            CALL_BASH,
            &env,
        );
        let rs_prev = prev_mark.exists();
        let rs_hashed = hash_log.exists();
        assert_eq!(rs.rc, 0);
        assert_eq!(rs.stderr_str(), "");
        assert_eq!(rs, sh, "sh-accel env mismatch for existing_so={existing_so:?} bash_env={bash_env:?}");
        assert_eq!(rs_prev, sh_prev, "prev BASH_ENV run mismatch for existing_so={existing_so:?}");
        (rs, rs_hashed)
    };

    // Uncached: neither guard-dispatch.sh nor conveyor-guard exports sh-accel vars.
    let (uncached_rs, _) = run_pair("", prev_env.to_str().unwrap());
    let uncached_expected = format!("SO=|ONLY=|ENV={}|LOADER=|NEXT=|SUB=", prev_env.to_string_lossy());
    assert_eq!(uncached_rs.stdout_str().trim(), uncached_expected);

    // Hash using the project's portable p_sha256 helper (works on Linux and macOS).
    let sum_out = run_cmd(
        "bash",
        &[
            "-c",
            ". \"$1\" && p_sha256 < \"$2\"",
            "_",
            libdir.join("portable.sh").to_str().unwrap(),
            src_path.to_str().unwrap(),
        ],
        b"",
        &[],
    );
    assert_eq!(sum_out.rc, 0, "p_sha256 failed: {}", sum_out.stderr_str());
    let sum_str = sum_out.stdout_str();
    let sum_trimmed = sum_str.trim();
    assert!(sum_trimmed.len() >= 16, "p_sha256 output too short: {sum_trimmed:?}");
    let sum16 = &sum_trimmed[..16];

    let info = run_cmd(
        "bash",
        &[
            "-c",
            "printf '%s\\t%s.%s' \"$HOSTTYPE\" \"${BASH_VERSINFO[0]}\" \"${BASH_VERSINFO[1]}\"",
        ],
        b"",
        &[],
    );
    assert_eq!(info.rc, 0);
    let info_s = info.stdout_str();
    let (hosttype, bash_ver) = info_s.trim().split_once('\t').unwrap();
    let wrong_ver = if bash_ver == "5.2" { "5.1" } else { "5.2" };

    // F1 proof input: only a build for another bash version exists in cache; neither side exports sh-accel vars.
    let wrong_so = conv_cache.join(format!("builtins-{hosttype}-bash{wrong_ver}-{sum16}.so"));
    fs::write(&wrong_so, b"fake-wrong").unwrap();
    let (wrong_rs, wrong_hashed) = run_pair("", prev_env.to_str().unwrap());
    assert_eq!(wrong_rs.stdout_str().trim(), uncached_expected);
    assert!(!wrong_hashed, "hook ran sha256sum when only wrong-version build was cached");

    // Wrong-version CONVEYOR_SH_ACCEL_SO: neither side loads or exports sh-accel vars.
    let (wrong_env_rs, wrong_env_hashed) = run_pair(wrong_so.to_str().unwrap(), prev_env.to_str().unwrap());
    assert_eq!(
        wrong_env_rs.stdout_str().trim(),
        format!(
            "SO={}|ONLY=|ENV={}|LOADER=|NEXT=|SUB=",
            wrong_so.to_string_lossy(),
            prev_env.to_string_lossy(),
        ),
    );
    assert!(!wrong_env_hashed, "hook ran sha256sum with wrong-version CONVEYOR_SH_ACCEL_SO");

    // Corrupt/fake matching-version build: enable -f fails, so neither side exports sh-accel vars.
    let so = conv_cache.join(format!("builtins-{hosttype}-bash{bash_ver}-{sum16}.so"));
    fs::write(&so, b"fake").unwrap();
    let (fake_rs, fake_hashed) = run_pair("", prev_env.to_str().unwrap());
    assert_eq!(fake_rs.stdout_str().trim(), uncached_expected);
    assert!(!fake_hashed, "hook ran sha256sum on corrupt matching-version build");

    // Real compiled matching-version build (Linux + gcc): parity with CONVEYOR_SH_ACCEL_SO exported and no p_sha256 in hook.
    #[cfg(target_os = "linux")]
    {
        fs::remove_file(&so).unwrap();
        let has_gcc = run_cmd("bash", &["-c", "command -v gcc >/dev/null"], b"", &[]).rc == 0;
        if has_gcc {
            let build = run_cmd(
                "bash",
                &[shdir.join("load.sh").to_str().unwrap()],
                b"",
                &[
                    ("XDG_CACHE_HOME", cache.to_str().unwrap()),
                    ("CONVEYOR_SH_ACCEL_SO", ""),
                    ("CONVEYOR_SH_ACCEL_CACHED_ONLY", ""),
                    ("CONVEYOR_SH_ACCEL_LOADER", ""),
                    ("CONVEYOR_SH_ACCEL_NEXT", ""),
                    ("BASH_ENV", ""),
                ],
            );
            assert_eq!(build.rc, 0, "load.sh compile failed: {}", build.stderr_str());
            assert!(so.is_file(), "expected compiled sh-accel build at {}", so.display());

            let expected = format!(
                "SO={}|ONLY=1|ENV={}|LOADER={}|NEXT={}|SUB=builtin",
                so.to_string_lossy(),
                shdir.join("load.sh").to_string_lossy(),
                shdir.join("load.sh").to_string_lossy(),
                prev_env.to_string_lossy(),
            );
            let (real_rs, real_hashed) = run_pair("", prev_env.to_str().unwrap());
            assert_eq!(real_rs.stdout_str().trim(), expected);
            assert!(!real_hashed, "hook ran sha256sum despite cached matching sh-accel build");

            // Incoming BASH_ENV pointing at another copy of load.sh must not become CONVEYOR_SH_ACCEL_NEXT.
            let other_loader = root.join("other/tools/sh-accel/load.sh");
            fs::create_dir_all(other_loader.parent().unwrap()).unwrap();
            fs::write(&other_loader, "true\n").unwrap();
            let (loop_rs, loop_hashed) = run_pair("", other_loader.to_str().unwrap());
            assert_eq!(
                loop_rs.stdout_str().trim(),
                format!(
                    "SO={}|ONLY=1|ENV={}|LOADER={}|NEXT=|SUB=builtin",
                    so.to_string_lossy(),
                    shdir.join("load.sh").to_string_lossy(),
                    shdir.join("load.sh").to_string_lossy(),
                ),
            );
            assert!(!loop_hashed, "hook ran sha256sum with matching build and loader BASH_ENV");

            // Existing valid CONVEYOR_SH_ACCEL_SO with cache containing only wrong-version build.
            let alt_so = root.join("alt").join(so.file_name().unwrap());
            fs::create_dir_all(alt_so.parent().unwrap()).unwrap();
            fs::rename(&so, &alt_so).unwrap();
            let (ext_rs, ext_hashed) = run_pair(alt_so.to_str().unwrap(), prev_env.to_str().unwrap());
            assert_eq!(
                ext_rs.stdout_str().trim(),
                format!(
                    "SO={}|ONLY=1|ENV={}|LOADER={}|NEXT={}|SUB=builtin",
                    alt_so.to_string_lossy(),
                    shdir.join("load.sh").to_string_lossy(),
                    shdir.join("load.sh").to_string_lossy(),
                    prev_env.to_string_lossy(),
                ),
            );
            assert!(!ext_hashed, "hook ran sha256sum with valid CONVEYOR_SH_ACCEL_SO");
        }
    }
}

// Catches pipe deadlock when stdin, stdout, and stderr each exceed the OS pipe buffer (>256 KiB).
#[test]
fn concurrent_stdio_draining_large_streams() {
    let tmp = TempDir::new("stdio");
    let d = tmp.path();
    let wt = d.join("wt");
    fs::create_dir_all(&wt).unwrap();
    let big_out = d.join("big.out");
    let big_err = d.join("big.err");
    let payload: Vec<u8> = vec![b'x'; 262_144];
    let out_data: Vec<u8> = vec![b'O'; 262_144];
    let err_data: Vec<u8> = vec![b'E'; 262_144];
    fs::write(&big_out, &out_data).unwrap();
    fs::write(&big_err, &err_data).unwrap();

    let hook = d.join("flood.sh");
    write_hook(
        &hook,
        &format!("cat {} >&2\ncat {}\ncat >/dev/null\n", sq(&big_err), sq(&big_out)),
    );
    let h = sq(&hook);
    let wt_s = wt.to_string_lossy();
    let env = [("CLAUDE_PROJECT_DIR", wt_s.as_ref()), ("CONVEYOR_PROJECT_DIR", wt_s.as_ref())];

    let disp = run_cmd(BIN, &["dispatch", "10", &h], &payload, &env);
    assert_eq!(disp.rc, 0);
    assert_eq!(disp.stdout.len(), out_data.len());
    assert_eq!(disp.stderr.len(), err_data.len());

    let run = run_cmd(BIN, &["run", "10", &h], &payload, &env);
    assert_eq!(run.rc, 0);
    assert_eq!(run.stdout.len(), out_data.len());
    assert_eq!(run.stderr.len(), err_data.len());

    let hook2 = d.join("flood2.sh");
    write_hook(
        &hook2,
        &format!("cat {} >&2\ncat >/dev/null\nexit 2", sq(&big_err)),
    );
    let settings = d.join("s.json");
    let cfg = format!(
        r#"{{"hooks":{{"PreToolUse":[{{"matcher":"Bash","hooks":[{{"type":"command","command":{},"onFailure":"block","timeout":10}}]}}]}}}}"#,
        serde_json_quote(&sq(&hook2)),
    );
    fs::write(&settings, cfg).unwrap();
    let eval = run_cmd(
        BIN,
        &["eval", settings.to_str().unwrap()],
        br#"{"tool_name":"Bash","tool_input":{"command":"big"}}"#,
        &env,
    );
    assert_eq!(eval.rc, 2);
    assert_eq!(eval.stderr.len(), err_data.len() + 1); // + trailing '\n' from refuse()
}

// Catches timeout failing to send TERM first, failing to escalate to KILL after 5s, or leaking grandchildren.
#[test]
fn term_to_5s_to_kill_reaping_and_watchdog() {
    let tmp = TempDir::new("timeout");
    let d = tmp.path();
    let wt_term = d.join("wt-term");
    let wt_kill = d.join("wt-kill");
    fs::create_dir_all(&wt_term).unwrap();
    fs::create_dir_all(&wt_kill).unwrap();

    // Hook that exits cleanly on SIGTERM (rc 124).
    let term_hook = d.join("term.sh");
    write_hook(&term_hook, "trap 'exit 143' TERM\nsleep 30 & wait $!"); // sleep: child waits for SIGTERM
    let env_term = [("CLAUDE_PROJECT_DIR", wt_term.to_str().unwrap())];
    let t0 = Instant::now();
    let rs = run_cmd(BIN, &["run", "1", &sq(&term_hook)], CALL_BASH, &env_term);
    assert!(t0.elapsed().as_secs() < 4, "TERM hook took too long: {:?}", t0.elapsed());
    assert_eq!(rs.rc, 2);
    assert!(rs.stderr_str().contains("it ran past its 1s time-out"));

    // Hook that ignores SIGTERM and spawns a grandchild -> killed after ~5s grace period.
    let marker = d.join("got-term");
    let kill_hook = d.join("stubborn.sh");
    write_hook(
        &kill_hook,
        &format!(
            "trap 'echo term > {}' TERM\nsleep 30 &\nwhile :; do sleep 1; done", // sleep: child ignores TERM until SIGKILL
            sq(&marker)
        ),
    );
    let env_kill = [("CLAUDE_PROJECT_DIR", wt_kill.to_str().unwrap())];
    let t1 = Instant::now();
    let rs1 = run_cmd(BIN, &["run", "1", &sq(&kill_hook)], CALL_BASH, &env_kill);
    let elapsed = t1.elapsed();
    assert!(marker.exists(), "hook never received SIGTERM");
    assert!(elapsed.as_secs() >= 5, "SIGKILL fired before 5s grace: {elapsed:?}");
    assert!(elapsed.as_secs() < 12, "hook was not reaped promptly after SIGKILL: {elapsed:?}");
    assert_eq!(rs1.rc, 2);
    assert!(rs1.stderr_str().contains("it ran past its 1s time-out"));

    // Different hook name -> not second failure yet; trigger same hook name once more.
    let stop_payload = br#"{"hook_event_name":"Stop"}"#;
    let rs2 = run_cmd(BIN, &["run", "1", &sq(&term_hook)], stop_payload, &env_kill);
    assert_eq!(rs2.rc, 2);
    let rs3 = run_cmd(BIN, &["run", "1", &sq(&kill_hook)], stop_payload, &env_kill);
    assert_eq!(rs3.rc, 0);
    assert!(rs3.stdout_str().contains(r#""continue":false"#));
    assert!(!rs3.stdout_str().contains("hookSpecificOutput"));

    // Execute session.sh's own watch() and session1() .guardfail checks verbatim (no copied awk).
    let session_sh = fs::read_to_string(conveyor_dir().join("lib/session.sh")).unwrap();
    let watch_lines: Vec<&str> = session_sh
        .lines()
        .filter(|l| l.contains("$wt.guardfail") && l.contains("awk"))
        .collect();
    assert_eq!(watch_lines.len(), 1, "expected one watch() guardfail line in session.sh");
    let s1_lines: Vec<&str> = session_sh
        .lines()
        .filter(|l| l.contains("$1.guardfail") && l.contains("awk"))
        .collect();
    assert_eq!(s1_lines.len(), 1, "expected one session1() guardfail line in session.sh");

    let watch_script = format!(
        "wt=$1; f=$2; gk=$3; set -- '' '' '' build\n\
         sleep 30 & pid=$! # sleep: stand-in session process killed by watch()'s guardfail check\n\
         rc=99\n\
         while :; do\n{}\n  rc=98; break\ndone\n\
         kill \"$pid\" 2>/dev/null; wait \"$pid\" 2>/dev/null || :\n\
         printf 'rc=%s|gk=%s\\n' \"$rc\" \"$gk\"",
        watch_lines[0],
    );
    let wt_kill_s = wt_kill.to_string_lossy();
    let out_f = d.join("watch.out");
    let w_first = run_cmd(
        "bash",
        &["-c", &watch_script, "_", wt_kill_s.as_ref(), out_f.to_str().unwrap(), ""],
        b"",
        &[],
    );
    assert_eq!(w_first.rc, 0, "watch first look stderr: {}", w_first.stderr_str());
    assert_eq!(w_first.stdout_str().trim(), "rc=98|gk=1", "watch() did not arm gk on first look");

    let w_second = run_cmd(
        "bash",
        &["-c", &watch_script, "_", wt_kill_s.as_ref(), out_f.to_str().unwrap(), "1"],
        b"",
        &[],
    );
    assert_eq!(w_second.rc, 0, "watch second look stderr: {}", w_second.stderr_str());
    assert_eq!(w_second.stdout_str().trim(), "rc=143|gk=1", "watch() did not kill session on second look");

    let s1_script = format!("set -- \"$1\"\n{}\nprintf '%s\\n' \"${{s:-}}\"", s1_lines[0]);
    let s1_out = run_cmd("bash", &["-c", &s1_script, "_", wt_kill_s.as_ref()], b"", &[]);
    assert_eq!(s1_out.rc, 0, "session1 guardfail stderr: {}", s1_out.stderr_str());
    assert_eq!(
        s1_out.stdout_str().trim(),
        "guard stubborn.sh is failing: it ran past its 1s time-out"
    );
}

// Catches refusals vs guardfail cross-contamination, Stop vs PreToolUse 2nd-failure stop JSON, and eval isolation.
#[test]
fn parity_refusals_vs_guardfail_counts() {
    let tmp = TempDir::new("counts");
    let d = tmp.path();
    let wt_sh = d.join("wt-sh");
    let wt_rs = d.join("wt-rs");
    fs::create_dir_all(&wt_sh).unwrap();
    fs::create_dir_all(&wt_rs).unwrap();

    write_hook(&d.join("ok.sh"), "exit 0");
    write_hook(&d.join("refuse2.sh"), "printf 'no2\\n' >&2; exit 2");
    write_hook(&d.join("refusejson.sh"), r#"printf '{"decision":"block","reason":"nojson"}\n'"#);
    write_hook(&d.join("crash.sh"), "printf 'boom\\n' >&2; exit 1");

    let s = |n: &str| sq(&d.join(n));
    let seq = |wt: &Path, use_rs: bool| {
        let wt_s = wt.to_string_lossy();
        let env = [("CLAUDE_PROJECT_DIR", wt_s.as_ref()), ("CONVEYOR_PROJECT_DIR", wt_s.as_ref())];
        let sh_d = conveyor_dir().join("guard-dispatch.sh");
        let run_one = |args: &[&str]| {
            if use_rs {
                let mut a = vec!["dispatch"];
                a.extend_from_slice(args);
                run_cmd(BIN, &a, CALL_BASH, &env)
            } else {
                let mut a = vec![sh_d.to_str().unwrap()];
                a.extend_from_slice(args);
                run_cmd("bash", &a, CALL_BASH, &env)
            }
        };
        let o1 = run_one(&["10", &s("ok.sh"), "10", &s("refuse2.sh")]);
        let o2 = run_one(&["10", &s("refusejson.sh")]);
        let o3 = run_one(&["10", "echo nope >&2; exit 2"]);
        let o4 = run_one(&["10", &s("crash.sh")]);
        let o5 = run_one(&["10", &s("crash.sh")]);
        let o6 = run_one(&["10", &s("nosuch.sh")]);
        vec![o1, o2, o3, o4, o5, o6]
    };

    let sh_outs = seq(&wt_sh, false);
    let rs_outs = seq(&wt_rs, true);
    for (i, (sh, rs)) in sh_outs.iter().zip(rs_outs.iter()).enumerate() {
        if i == 5 {
            assert_eq!(rs.rc, sh.rc, "missing hook rc mismatch");
            assert!(rs.stderr_str().starts_with("conveyor: the guard nosuch.sh failed to run: its file is missing ("));
        } else {
            assert_eq!(rs, sh, "count step {i} mismatch");
        }
    }
    assert_eq!(
        fs::read_to_string(format!("{}.refusals", wt_rs.to_string_lossy())).unwrap(),
        fs::read_to_string(format!("{}.refusals", wt_sh.to_string_lossy())).unwrap(),
    );
    assert_eq!(
        fs::read_to_string(format!("{}.guardfail", wt_rs.to_string_lossy()))
            .unwrap()
            .lines()
            .take(2)
            .collect::<Vec<_>>(),
        fs::read_to_string(format!("{}.guardfail", wt_sh.to_string_lossy()))
            .unwrap()
            .lines()
            .take(2)
            .collect::<Vec<_>>(),
    );

    // Direct eval never writes .refusals or .guardfail.
    let wt_e = d.join("wt-eval");
    fs::create_dir_all(&wt_e).unwrap();
    let cfg = format!(
        r#"{{"hooks":{{"PreToolUse":[{{"matcher":"Bash","hooks":[{{"type":"command","command":{},"onFailure":"block","timeout":10}}]}}]}}}}"#,
        serde_json_quote(&s("crash.sh")),
    );
    let es = d.join("eval-crash.json");
    fs::write(&es, cfg).unwrap();
    let (sh_e, rs_e) = run_pair_eval(&wt_e, &es, CALL_BASH, &[]);
    assert_eq!(rs_e, sh_e);
    assert!(!PathBuf::from(format!("{}.refusals", wt_e.to_string_lossy())).exists());
    assert!(!PathBuf::from(format!("{}.guardfail", wt_e.to_string_lossy())).exists());

    // run mode exit 0/2 pass-through parity.
    let (sh_r, rs_r) = run_pair_run(&wt_e, CALL_BASH, "10", &s("refuse2.sh"));
    assert_eq!(rs_r, sh_r);
    assert!(!PathBuf::from(format!("{}.refusals", wt_e.to_string_lossy())).exists());
    assert!(!PathBuf::from(format!("{}.guardfail", wt_e.to_string_lossy())).exists());
}

fn serde_json_quote(s: &str) -> String {
    let mut out = String::from("\"");
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

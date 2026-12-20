// SPDX-License-Identifier: Apache-2.0
// jq-compatible Oniguruma regex matcher (`OnigSyntaxPerl_NG` + UTF-8) via dlopen of `libonig`,
// with a pure-Rust fast-path for literal pipe-lists and `jq` fallback when `libonig` is absent.

use std::ffi::{c_char, c_int, c_uint, c_void, CString};
use std::io::Write;
use std::process::{Command, Stdio};
use std::ptr;
use std::sync::{Once, OnceLock};

/// Matches `tool` against jq's `test("^(" + matcher + ")$")`.
pub fn matches_tool_matcher(matcher: &str, tool: &str) -> Result<bool, String> {
    if matcher.is_empty() || matcher == "*" {
        return Ok(true);
    }
    if is_literal_pipe_list(matcher) && !tool.contains('\n') {
        return Ok(matcher.split('|').any(|name| name == tool));
    }
    let anchored = format!("^({matcher})$");
    if let Some(lib) = onig_lib() {
        lib.is_match(&anchored, tool)
    } else {
        jq_test_fallback(matcher, tool)
    }
}

fn is_literal_pipe_list(s: &str) -> bool {
    let mut parts = s.split('|');
    let mut any = false;
    for part in &mut parts {
        if part.is_empty()
            || !part
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_')
        {
            return false;
        }
        any = true;
    }
    any
}

type OnigNewFn = unsafe extern "C" fn(
    reg: *mut *mut c_void,
    pattern: *const u8,
    pattern_end: *const u8,
    option: c_uint,
    enc: *const c_void,
    syntax: *const c_void,
    err_info: *mut c_void,
) -> c_int;

type OnigSearchFn = unsafe extern "C" fn(
    reg: *mut c_void,
    s: *const u8,
    end: *const u8,
    start: *const u8,
    range: *const u8,
    region: *mut c_void,
    option: c_uint,
) -> c_int;

type OnigFreeFn = unsafe extern "C" fn(reg: *mut c_void);
type OnigInitFn = unsafe extern "C" fn(encodings: *mut *const c_void, number_of_encodings: c_int) -> c_int;

struct OnigLib {
    onig_new: OnigNewFn,
    onig_search: OnigSearchFn,
    onig_free: OnigFreeFn,
    enc_utf8: *const c_void,
    syntax_perl_ng: *const c_void,
}

// Function pointers and static Oniguruma encoding/syntax descriptors are immutable after init.
unsafe impl Send for OnigLib {}
unsafe impl Sync for OnigLib {}

static ONIG_ONCE: Once = Once::new();
static ONIG_CELL: OnceLock<Option<OnigLib>> = OnceLock::new();

#[cfg(target_os = "linux")]
const ONIG_CANDIDATES: &[&str] = &["libonig.so.5", "libonig.so.4", "libonig.so"];

#[cfg(target_os = "macos")]
const ONIG_CANDIDATES: &[&str] = &[
    "libonig.5.dylib",
    "libonig.dylib",
    "/opt/homebrew/lib/libonig.5.dylib",
    "/usr/local/lib/libonig.5.dylib",
];

#[cfg(not(any(target_os = "linux", target_os = "macos")))]
const ONIG_CANDIDATES: &[&str] = &["libonig.so.5", "libonig.so"];

fn onig_lib() -> Option<&'static OnigLib> {
    ONIG_CELL
        .get_or_init(|| {
            for name in ONIG_CANDIDATES {
                if let Some(lib) = unsafe { try_load_onig(name) } {
                    return Some(lib);
                }
            }
            None
        })
        .as_ref()
}

unsafe fn sym_ptr(handle: *mut c_void, name: &str) -> Option<*mut c_void> {
    let cname = CString::new(name).ok()?;
    let p = libc::dlsym(handle, cname.as_ptr() as *const c_char);
    if p.is_null() {
        None
    } else {
        Some(p)
    }
}

unsafe fn try_load_onig(soname: &str) -> Option<OnigLib> {
    let cname = CString::new(soname).ok()?;
    let handle = libc::dlopen(cname.as_ptr() as *const c_char, libc::RTLD_NOW | libc::RTLD_LOCAL);
    if handle.is_null() {
        return None;
    }
    let onig_new: OnigNewFn = std::mem::transmute(sym_ptr(handle, "onig_new")?);
    let onig_search: OnigSearchFn = std::mem::transmute(sym_ptr(handle, "onig_search")?);
    let onig_free: OnigFreeFn = std::mem::transmute(sym_ptr(handle, "onig_free")?);
    let enc_utf8 = sym_ptr(handle, "OnigEncodingUTF8")? as *const c_void;
    let syntax_perl_ng = sym_ptr(handle, "OnigSyntaxPerl_NG")? as *const c_void;
    if let Some(init_p) = sym_ptr(handle, "onig_initialize") {
        let init_fn: OnigInitFn = std::mem::transmute(init_p);
        ONIG_ONCE.call_once(|| {
            let mut encs = [enc_utf8];
            let _ = init_fn(encs.as_mut_ptr(), 1);
        });
    }
    Some(OnigLib {
        onig_new,
        onig_search,
        onig_free,
        enc_utf8,
        syntax_perl_ng,
    })
}

impl OnigLib {
    fn is_match(&self, pattern: &str, text: &str) -> Result<bool, String> {
        let pb = pattern.as_bytes();
        let tb = text.as_bytes();
        let mut reg: *mut c_void = ptr::null_mut();
        let mut err_info = [0u8; 64];
        let rc = unsafe {
            (self.onig_new)(
                &mut reg,
                pb.as_ptr(),
                pb.as_ptr().add(pb.len()),
                0, // ONIG_OPTION_NONE
                self.enc_utf8,
                self.syntax_perl_ng,
                err_info.as_mut_ptr() as *mut c_void,
            )
        };
        if rc != 0 {
            if !reg.is_null() {
                unsafe { (self.onig_free)(reg) };
            }
            return Err(format!("Regex failure (onig code {rc}) for pattern {pattern:?}"));
        }
        let pos = unsafe {
            (self.onig_search)(
                reg,
                tb.as_ptr(),
                tb.as_ptr().add(tb.len()),
                tb.as_ptr(),
                tb.as_ptr().add(tb.len()),
                ptr::null_mut(),
                0,
            )
        };
        unsafe { (self.onig_free)(reg) };
        if pos >= 0 {
            Ok(true)
        } else if pos == -1 {
            Ok(false)
        } else {
            Err(format!("Regex execution failure (onig code {pos}) for pattern {pattern:?}"))
        }
    }
}

fn jq_test_fallback(matcher: &str, tool: &str) -> Result<bool, String> {
    let child = Command::new("jq")
        .args(["-en", "--arg", "t", tool, "--arg", "m", matcher, r#"$t | test("^(" + $m + ")$")"#])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("failed to invoke jq for regex matcher: {e}"))?;
    let out = child
        .wait_with_output()
        .map_err(|e| format!("failed waiting for jq regex matcher: {e}"))?;
    match out.status.code() {
        Some(0) => Ok(true),
        Some(1) => Ok(false),
        _ => {
            let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
            let _ = std::io::sink().write_all(&out.stdout);
            Err(if err.is_empty() {
                format!("jq regex matcher failed for {matcher:?}")
            } else {
                err
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Catches divergence from jq's Oniguruma regex dialect (backrefs, lookaround, named groups, \K, newline anchors).
    #[test]
    fn matches_jq_oniguruma_semantics() {
        assert_eq!(matches_tool_matcher("", "Anything").unwrap(), true);
        assert_eq!(matches_tool_matcher("*", "Anything").unwrap(), true);
        assert_eq!(matches_tool_matcher("Edit|Write", "Edit").unwrap(), true);
        assert_eq!(matches_tool_matcher("Edit|Write", "Bash").unwrap(), false);
        assert_eq!(matches_tool_matcher(r"(\w)_\2", "a_a").unwrap(), true);
        assert_eq!(matches_tool_matcher(r"(\w)_\2", "a_b").unwrap(), false);
        assert_eq!(matches_tool_matcher(r"foo(?=123).*", "foo123").unwrap(), true);
        assert_eq!(matches_tool_matcher(r"foo(?=123).*", "foo456").unwrap(), false);
        assert_eq!(matches_tool_matcher(r"(?<x>a)\k<x>", "aa").unwrap(), true);
        assert_eq!(matches_tool_matcher(r"a\Kb", "ab").unwrap(), true);
        assert_eq!(matches_tool_matcher("Bash", "Bash\nfoo").unwrap(), false);
        assert_eq!(matches_tool_matcher("Bash", "Bash\n").unwrap(), true);
        assert_eq!(matches_tool_matcher("a.b", "a\nb").unwrap(), false);
        assert_eq!(matches_tool_matcher("(?s)a.b", "a\nb").unwrap(), true);
        assert_eq!(matches_tool_matcher("(?m)b", "a\nb").unwrap(), false);
        assert_eq!(matches_tool_matcher("(?s).*?(?m)^b", "a\nb").unwrap(), true);
        assert!(matches_tool_matcher("[unclosed", "a").is_err());
    }
}

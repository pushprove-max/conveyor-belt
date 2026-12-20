// SPDX-License-Identifier: Apache-2.0
// Cached-only `sh-accel` environment propagation (parity with conveyor/tools/sh-accel/load.sh --cached-only).
// Never compiles, never locks, never reads stdin, and never writes to stderr. When a candidate build or
// CONVEYOR_SH_ACCEL_SO is present, one `bash --noprofile --norc` probe verifies $OSTYPE, $HOSTTYPE,
// $BASH_VERSINFO, and `enable -f`, then exports CONVEYOR_SH_ACCEL_SO so child hooks skip p_sha256.

use std::path::Path;

#[cfg(target_os = "linux")]
fn has_cached_candidate(cache_dir: &Path, sum16: &str) -> bool {
    use std::fs;
    let suffix = format!("-{sum16}.so");
    let Ok(entries) = fs::read_dir(cache_dir) else {
        return false;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name_str) = name.to_str() else {
            continue;
        };
        if name_str.starts_with("builtins-")
            && name_str.contains("-bash")
            && name_str.ends_with(&suffix)
            && entry.path().is_file()
        {
            return true;
        }
    }
    false
}

#[cfg(target_os = "linux")]
fn probe_loaded_so(cache_dir: Option<&Path>, sum16: Option<&str>) -> Option<String> {
    use std::process::{Command, Stdio};
    const PROBE: &str = r#"case ${OSTYPE:-} in linux*) ;; *) exit 0 ;; esac
if [[ ${CONVEYOR_SH_ACCEL_SO:-} == */builtins-$HOSTTYPE-bash${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}-*.so ]] \
  && [ -f "$CONVEYOR_SH_ACCEL_SO" ] \
  && enable -f "$CONVEYOR_SH_ACCEL_SO" subreaper stdb_rpc zygote_serve zygote_call 2>/dev/null; then
  printf '%s' "$CONVEYOR_SH_ACCEL_SO"
elif [ -n "$1" ] && [ -n "$2" ]; then
  so="$1/builtins-$HOSTTYPE-bash${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}-$2.so"
  [ -f "$so" ] && enable -f "$so" subreaper stdb_rpc zygote_serve zygote_call 2>/dev/null && printf '%s' "$so"
fi"#;
    let dir_arg = cache_dir
        .map(|p| p.to_string_lossy().into_owned())
        .unwrap_or_default();
    let sum_arg = sum16.unwrap_or("");
    let out = Command::new("bash")
        .args(["--noprofile", "--norc", "-c", PROBE, "_", &dir_arg, sum_arg])
        .env_remove("BASH_ENV")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .output()
        .ok()?;
    if !out.status.success() || out.stdout.is_empty() {
        return None;
    }
    String::from_utf8(out.stdout).ok()
}

#[cfg(target_os = "linux")]
pub fn cached_env(conveyor_dir: Option<&Path>) -> Vec<(String, String)> {
    use std::{env, fs};
    let Some(cdir) = conveyor_dir else {
        return Vec::new();
    };
    let load_sh = cdir.join("tools/sh-accel/load.sh");
    let src = cdir.join("tools/sh-accel/conveyor_builtins.c");
    if !load_sh.is_file() || !src.is_file() {
        return Vec::new();
    }
    let existing_so = env::var("CONVEYOR_SH_ACCEL_SO").ok();
    let has_existing = existing_so
        .as_deref()
        .is_some_and(|p| p.ends_with(".so") && Path::new(p).is_file());
    let cache_dir = env::var("XDG_CACHE_HOME")
        .ok()
        .filter(|v| !v.is_empty())
        .or_else(|| {
            env::var("HOME")
                .ok()
                .filter(|v| !v.is_empty())
                .map(|h| format!("{h}/.cache"))
        })
        .map(|base| Path::new(&base).join("conveyor"));
    let sum16 = fs::read(&src)
        .ok()
        .map(|bytes| sha256_hex(&bytes)[..16].to_string());
    let has_candidate = cache_dir
        .as_deref()
        .zip(sum16.as_deref())
        .is_some_and(|(dir, sum)| has_cached_candidate(dir, sum));
    if !has_existing && !has_candidate {
        return Vec::new();
    }
    let Some(loaded_so) = probe_loaded_so(cache_dir.as_deref(), sum16.as_deref()) else {
        return Vec::new();
    };
    let abs_load = if load_sh.is_absolute() {
        load_sh
    } else {
        match env::current_dir() {
            Ok(cwd) => cwd.join(&load_sh),
            Err(_) => return Vec::new(),
        }
    };

    // Mirror shaccel_export (load.sh:74-76) including CONVEYOR_SH_ACCEL_SO so hooks skip p_sha256.
    let load_str = abs_load.to_string_lossy().into_owned();
    let mut vars = vec![
        ("CONVEYOR_SH_ACCEL_SO".to_string(), loaded_so),
        ("CONVEYOR_SH_ACCEL_CACHED_ONLY".to_string(), "1".to_string()),
        ("BASH_ENV".to_string(), load_str.clone()),
        ("CONVEYOR_SH_ACCEL_LOADER".to_string(), load_str.clone()),
    ];
    let prev_bash_env = env::var("BASH_ENV").unwrap_or_default();
    let prev_loader = env::var("CONVEYOR_SH_ACCEL_LOADER").unwrap_or_default();
    if !prev_bash_env.is_empty()
        && prev_bash_env != load_str
        && prev_bash_env != prev_loader
        && !prev_bash_env.ends_with("/tools/sh-accel/load.sh")
    {
        vars.push(("CONVEYOR_SH_ACCEL_NEXT".to_string(), prev_bash_env));
    }
    vars
}

#[cfg(not(target_os = "linux"))]
pub fn cached_env(_conveyor_dir: Option<&Path>) -> Vec<(String, String)> {
    Vec::new()
}

/// Pure-Rust FIPS 180-4 SHA-256 returning lowercase hex.
pub fn sha256_hex(data: &[u8]) -> String {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
        0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
        0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
        0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
        0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
        0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
        0xc67178f2,
    ];
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
        0x5be0cd19,
    ];
    let bit_len = (data.len() as u64) * 8;
    let mut msg = data.to_vec();
    msg.push(0x80);
    while (msg.len() % 64) != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_be_bytes());
    for chunk in msg.chunks_exact(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes(chunk[i * 4..i * 4 + 4].try_into().unwrap());
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = hh
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
        h[5] = h[5].wrapping_add(f);
        h[6] = h[6].wrapping_add(g);
        h[7] = h[7].wrapping_add(hh);
    }
    let mut out = String::with_capacity(64);
    for word in h {
        use std::fmt::Write;
        let _ = write!(out, "{word:08x}");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    // Catches SHA-256 digest mismatch against load.sh's p_sha256 cache key.
    #[test]
    fn sha256_matches_nist_vectors() {
        assert_eq!(
            sha256_hex(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }
}

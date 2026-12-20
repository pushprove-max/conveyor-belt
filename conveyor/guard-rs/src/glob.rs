// SPDX-License-Identifier: Apache-2.0
// Bash `[[ $text == $pattern ]]` glob matcher where `*` and `?` match across `/` and newlines.

/// Matches `text` against a bash pattern (`*`, `?`, `[...]`, `\x`), matching across `/`.
pub fn bash_glob_match(pattern: &str, text: &str) -> bool {
    let pat: Vec<char> = pattern.chars().collect();
    let txt: Vec<char> = text.chars().collect();
    let (mut pi, mut ti) = (0usize, 0usize);
    let mut star_pi: Option<usize> = None;
    let mut star_ti = 0usize;

    while ti < txt.len() {
        if pi < pat.len() && pat[pi] == '*' {
            star_pi = Some(pi);
            star_ti = ti;
            pi += 1;
            continue;
        }
        if pi < pat.len() {
            if let Some(next_pi) = match_atom(&pat, pi, txt[ti]) {
                pi = next_pi;
                ti += 1;
                continue;
            }
        }
        if let Some(sp) = star_pi {
            star_ti += 1;
            ti = star_ti;
            pi = sp + 1;
        } else {
            return false;
        }
    }

    while pi < pat.len() && pat[pi] == '*' {
        pi += 1;
    }
    pi == pat.len()
}

/// Attempts to match one non-`*` atom starting at `pat[pi]` against `ch`.
/// Returns `Some(next_pi)` on match, `None` on mismatch.
fn match_atom(pat: &[char], pi: usize, ch: char) -> Option<usize> {
    match pat[pi] {
        '?' => Some(pi + 1),
        '\\' => {
            let escaped = if pi + 1 < pat.len() {
                pat[pi + 1]
            } else {
                // Trailing unescaped backslash in bash pattern matches nothing literally.
                return None;
            };
            if ch == escaped {
                Some(pi + 2)
            } else {
                None
            }
        }
        '[' => match_char_class(pat, pi, ch),
        lit => {
            if ch == lit {
                Some(pi + 1)
            } else {
                None
            }
        }
    }
}

fn match_char_class(pat: &[char], pi: usize, ch: char) -> Option<usize> {
    let mut i = pi + 1;
    if i >= pat.len() {
        // Unclosed '[' matches literal '[' in bash.
        return if ch == '[' { Some(pi + 1) } else { None };
    }
    let negate = pat[i] == '!' || pat[i] == '^';
    if negate {
        i += 1;
    }
    let mut matched = false;
    let mut first = true;
    while i < pat.len() {
        if pat[i] == ']' && !first {
            return if matched != negate {
                Some(i + 1)
            } else {
                None
            };
        }
        first = false;
        let c1 = if pat[i] == '\\' && i + 1 < pat.len() {
            i += 1;
            pat[i]
        } else {
            pat[i]
        };
        i += 1;
        if i + 1 < pat.len() && pat[i] == '-' && pat[i + 1] != ']' {
            i += 1; // skip '-'
            let c2 = if pat[i] == '\\' && i + 1 < pat.len() {
                i += 1;
                pat[i]
            } else {
                pat[i]
            };
            i += 1;
            if c1 <= ch && ch <= c2 {
                matched = true;
            }
        } else if ch == c1 {
            matched = true;
        }
    }
    // No closing ']' -> treat '[' as a literal character.
    if ch == '[' {
        Some(pi + 1)
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Catches bash glob matching failing to cross `/`, mishandling character classes, or backtracking exponentially.
    #[test]
    fn matches_across_slashes_and_classes() {
        assert!(bash_glob_match("**/secret.txt", "a/b/c/secret.txt"));
        assert!(bash_glob_match("**/secret.txt", "/secret.txt"));
        assert!(!bash_glob_match("**/secret.txt", "secret.txt"));
        assert!(bash_glob_match("**/[s]ecret.txt", "sub/secret.txt"));
        assert!(bash_glob_match("**/[!a]ecret.txt", "sub/secret.txt"));
        assert!(!bash_glob_match("**/[!s]ecret.txt", "sub/secret.txt"));
        assert!(bash_glob_match("a?c", "a/c"));
        assert!(bash_glob_match("a\\*b", "a*b"));
        assert!(!bash_glob_match("a\\*b", "axb"));
        assert!(bash_glob_match("*.pem", "dir/sub\nline/key.pem"));
        assert!(!bash_glob_match("a*a*a*a*a*a*a*b", "aaaaaaaaaaaaaaaaaaaaaaaa"));
    }
}

// SPDX-License-Identifier: Apache-2.0
// Minimal order- and raw-number-preserving JSON stream parser, serializer, and jq-style object merge.

const MAX_DEPTH: usize = 512;

#[derive(Clone, Debug, PartialEq)]
pub enum Value {
    Null,
    Bool(bool),
    Number(String),
    String(String),
    Array(Vec<Value>),
    Object(Vec<(String, Value)>),
}

impl Value {
    pub fn as_object(&self) -> Option<&[(String, Value)]> {
        match self {
            Value::Object(entries) => Some(entries),
            _ => None,
        }
    }

    pub fn as_object_mut(&mut self) -> Option<&mut Vec<(String, Value)>> {
        match self {
            Value::Object(entries) => Some(entries),
            _ => None,
        }
    }

    pub fn as_array(&self) -> Option<&[Value]> {
        match self {
            Value::Array(items) => Some(items),
            _ => None,
        }
    }

    pub fn as_str(&self) -> Option<&str> {
        match self {
            Value::String(s) => Some(s),
            _ => None,
        }
    }

    pub fn as_bool(&self) -> Option<bool> {
        match self {
            Value::Bool(b) => Some(*b),
            _ => None,
        }
    }

    pub fn get(&self, key: &str) -> Option<&Value> {
        self.as_object()?
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v)
    }

    pub fn has_key(&self, key: &str) -> bool {
        self.get(key).is_some()
    }

    pub fn insert(&mut self, key: String, val: Value) {
        if let Value::Object(entries) = self {
            if let Some((_, existing)) = entries.iter_mut().find(|(k, _)| k == &key) {
                *existing = val;
            } else {
                entries.push((key, val));
            }
        }
    }

    /// jq's recursive object multiplication (`$a * $b`): objects merge recursively preserving key order.
    pub fn jq_merge(&mut self, other: Value) {
        match (self, other) {
            (Value::Object(left), Value::Object(right)) => {
                for (k, v) in right {
                    if let Some((_, existing)) = left.iter_mut().find(|(ek, _)| ek == &k) {
                        if matches!(existing, Value::Object(_)) && matches!(v, Value::Object(_)) {
                            existing.jq_merge(v);
                        } else {
                            *existing = v;
                        }
                    } else {
                        left.push((k, v));
                    }
                }
            }
            (slot, val) => *slot = val,
        }
    }

    pub fn to_compact_string(&self) -> String {
        let mut out = String::new();
        self.write_compact(&mut out);
        out
    }

    pub fn write_compact(&self, out: &mut String) {
        match self {
            Value::Null => out.push_str("null"),
            Value::Bool(true) => out.push_str("true"),
            Value::Bool(false) => out.push_str("false"),
            Value::Number(raw) => out.push_str(raw),
            Value::String(s) => write_json_string(s, out),
            Value::Array(items) => {
                out.push('[');
                for (i, v) in items.iter().enumerate() {
                    if i > 0 {
                        out.push(',');
                    }
                    v.write_compact(out);
                }
                out.push(']');
            }
            Value::Object(entries) => {
                out.push('{');
                for (i, (k, v)) in entries.iter().enumerate() {
                    if i > 0 {
                        out.push(',');
                    }
                    write_json_string(k, out);
                    out.push(':');
                    v.write_compact(out);
                }
                out.push('}');
            }
        }
    }

    /// Formats a value as `jq -r` does (strings unquoted, other values compact JSON).
    pub fn to_raw_string(&self) -> String {
        match self {
            Value::String(s) => s.clone(),
            other => other.to_compact_string(),
        }
    }

    /// Returns true if jq treats this value as truthy (everything except `false` and `null`).
    pub fn is_truthy(&self) -> bool {
        !matches!(self, Value::Null | Value::Bool(false))
    }
}

fn write_json_string(s: &str, out: &mut String) {
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\u{0008}' => out.push_str("\\b"),
            '\u{000C}' => out.push_str("\\f"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                use std::fmt::Write;
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

pub fn parse_one(input: &[u8]) -> Result<Value, String> {
    let mut vals = parse_stream(input)?;
    if vals.len() == 1 {
        Ok(vals.pop().unwrap())
    } else {
        Err(format!("expected 1 JSON value, got {}", vals.len()))
    }
}

pub fn parse_stream(input: &[u8]) -> Result<Vec<Value>, String> {
    let s = std::str::from_utf8(input).map_err(|e| format!("invalid UTF-8: {e}"))?;
    let mut p = Parser {
        bytes: s.as_bytes(),
        pos: 0,
    };
    let mut out = Vec::new();
    loop {
        p.skip_ws();
        if p.pos >= p.bytes.len() {
            break;
        }
        out.push(p.parse_value(0)?);
    }
    Ok(out)
}

struct Parser<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> Parser<'a> {
    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    fn bump(&mut self) -> Option<u8> {
        let b = self.peek()?;
        self.pos += 1;
        Some(b)
    }

    fn skip_ws(&mut self) {
        while let Some(b) = self.peek() {
            if matches!(b, b' ' | b'\t' | b'\n' | b'\r') {
                self.pos += 1;
            } else {
                break;
            }
        }
    }

    fn expect_bytes(&mut self, lit: &[u8]) -> Result<(), String> {
        if self.bytes[self.pos..].starts_with(lit) {
            self.pos += lit.len();
            Ok(())
        } else {
            Err(format!("unexpected token at byte {}", self.pos))
        }
    }

    fn parse_value(&mut self, depth: usize) -> Result<Value, String> {
        if depth > MAX_DEPTH {
            return Err("JSON nesting depth exceeded".to_string());
        }
        self.skip_ws();
        match self.peek() {
            Some(b'n') => {
                self.expect_bytes(b"null")?;
                Ok(Value::Null)
            }
            Some(b't') => {
                self.expect_bytes(b"true")?;
                Ok(Value::Bool(true))
            }
            Some(b'f') => {
                self.expect_bytes(b"false")?;
                Ok(Value::Bool(false))
            }
            Some(b'"') => self.parse_string().map(Value::String),
            Some(b'[') => self.parse_array(depth + 1),
            Some(b'{') => self.parse_object(depth + 1),
            Some(b'-' | b'0'..=b'9') => self.parse_number(),
            Some(b) => Err(format!("unexpected byte 0x{b:02x} at {}", self.pos)),
            None => Err("unexpected end of JSON".to_string()),
        }
    }

    fn parse_hex4(&mut self) -> Result<u16, String> {
        if self.pos + 4 > self.bytes.len() {
            return Err("truncated unicode escape".to_string());
        }
        let slice = &self.bytes[self.pos..self.pos + 4];
        let s = std::str::from_utf8(slice).map_err(|_| "invalid unicode escape")?;
        let val = u16::from_str_radix(s, 16).map_err(|_| "invalid hex in unicode escape")?;
        self.pos += 4;
        Ok(val)
    }

    fn parse_string(&mut self) -> Result<String, String> {
        if self.bump() != Some(b'"') {
            return Err("expected '\"'".to_string());
        }
        let mut out = String::new();
        let mut run_start = self.pos;
        while let Some(b) = self.peek() {
            match b {
                b'"' => {
                    let s = std::str::from_utf8(&self.bytes[run_start..self.pos])
                        .map_err(|_| "invalid UTF-8 in string")?;
                    out.push_str(s);
                    self.pos += 1;
                    return Ok(out);
                }
                b'\\' => {
                    let s = std::str::from_utf8(&self.bytes[run_start..self.pos])
                        .map_err(|_| "invalid UTF-8 in string")?;
                    out.push_str(s);
                    self.pos += 1;
                    let esc = self.bump().ok_or("truncated escape sequence")?;
                    match esc {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'b' => out.push('\u{0008}'),
                        b'f' => out.push('\u{000C}'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' => {
                            let u1 = self.parse_hex4()?;
                            if (0xD800..=0xDBFF).contains(&u1) {
                                self.expect_bytes(b"\\u")?;
                                let u2 = self.parse_hex4()?;
                                if !(0xDC00..=0xDFFF).contains(&u2) {
                                    return Err("invalid low surrogate".to_string());
                                }
                                let cp = 0x10000
                                    + (((u1 - 0xD800) as u32) << 10)
                                    + ((u2 - 0xDC00) as u32);
                                let ch =
                                    char::from_u32(cp).ok_or("invalid surrogate codepoint")?;
                                out.push(ch);
                            } else if (0xDC00..=0xDFFF).contains(&u1) {
                                return Err("unpaired low surrogate".to_string());
                            } else {
                                let ch =
                                    char::from_u32(u1 as u32).ok_or("invalid unicode escape")?;
                                out.push(ch);
                            }
                        }
                        _ => return Err(format!("invalid escape '\\{}'", esc as char)),
                    }
                    run_start = self.pos;
                }
                c if c < 0x20 => {
                    return Err(format!("unescaped control byte 0x{c:02x} at {}", self.pos));
                }
                _ => {
                    self.pos += 1;
                }
            }
        }
        Err("unterminated string".to_string())
    }

    fn parse_number(&mut self) -> Result<Value, String> {
        let start = self.pos;
        if self.peek() == Some(b'-') {
            self.pos += 1;
        }
        match self.peek() {
            Some(b'0') => self.pos += 1,
            Some(b'1'..=b'9') => {
                self.pos += 1;
                while matches!(self.peek(), Some(b'0'..=b'9')) {
                    self.pos += 1;
                }
            }
            _ => return Err(format!("invalid number at {start}")),
        }
        if self.peek() == Some(b'.') {
            self.pos += 1;
            if !matches!(self.peek(), Some(b'0'..=b'9')) {
                return Err(format!("invalid fraction at {}", self.pos));
            }
            while matches!(self.peek(), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
        }
        if matches!(self.peek(), Some(b'e' | b'E')) {
            self.pos += 1;
            if matches!(self.peek(), Some(b'+' | b'-')) {
                self.pos += 1;
            }
            if !matches!(self.peek(), Some(b'0'..=b'9')) {
                return Err(format!("invalid exponent at {}", self.pos));
            }
            while matches!(self.peek(), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
        }
        let raw = std::str::from_utf8(&self.bytes[start..self.pos])
            .map_err(|_| "invalid number utf8")?;
        Ok(Value::Number(raw.to_string()))
    }

    fn parse_array(&mut self, depth: usize) -> Result<Value, String> {
        self.bump(); // '['
        let mut items = Vec::new();
        self.skip_ws();
        if self.peek() == Some(b']') {
            self.pos += 1;
            return Ok(Value::Array(items));
        }
        loop {
            items.push(self.parse_value(depth)?);
            self.skip_ws();
            match self.bump() {
                Some(b',') => continue,
                Some(b']') => return Ok(Value::Array(items)),
                _ => return Err(format!("expected ',' or ']' at {}", self.pos)),
            }
        }
    }

    fn parse_object(&mut self, depth: usize) -> Result<Value, String> {
        self.bump(); // '{'
        let mut entries: Vec<(String, Value)> = Vec::new();
        self.skip_ws();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Ok(Value::Object(entries));
        }
        loop {
            self.skip_ws();
            let key = self.parse_string()?;
            self.skip_ws();
            if self.bump() != Some(b':') {
                return Err(format!("expected ':' at {}", self.pos));
            }
            let val = self.parse_value(depth)?;
            if let Some((_, existing)) = entries.iter_mut().find(|(k, _)| k == &key) {
                *existing = val;
            } else {
                entries.push((key, val));
            }
            self.skip_ws();
            match self.bump() {
                Some(b',') => continue,
                Some(b'}') => return Ok(Value::Object(entries)),
                _ => return Err(format!("expected ',' or '}}' at {}", self.pos)),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Catches JSON stream splitting regressions (e.g. treating {"a":1}{"b":2} as a single object).
    #[test]
    fn parses_stream_and_rejects_multi_in_one() {
        let vals = parse_stream(b" {\"a\":1} {\"b\":2}\n").unwrap();
        assert_eq!(vals.len(), 2);
        assert!(parse_one(b"{\"a\":1}{\"b\":2}").is_err());
        assert!(parse_one(b"   ").is_err());
    }

    // Catches jq-style recursive object merge order and duplicate-key overwrite bugs.
    #[test]
    fn merge_preserves_order_and_nests() {
        let mut a = parse_one(br#"{"hookSpecificOutput":{"a":1},"extra":1,"x":0}"#).unwrap();
        let b = parse_one(br#"{"hookSpecificOutput":{"b":2},"other":2,"x":1.0}"#).unwrap();
        a.jq_merge(b);
        assert_eq!(
            a.to_compact_string(),
            r#"{"hookSpecificOutput":{"a":1,"b":2},"extra":1,"x":1.0,"other":2}"#
        );
        let dup = parse_one(br#"{"k":1,"m":2,"k":3}"#).unwrap();
        assert_eq!(dup.to_compact_string(), r#"{"k":3,"m":2}"#);
    }

    // Catches surrogate pair and control-char escape bugs.
    #[test]
    fn handles_unicode_escapes_and_rejects_bad_surrogates() {
        let v = parse_one(br#""\uD83D\uDE00\u0007\n\t\"\\""#).unwrap();
        assert_eq!(v.as_str(), Some("😀\u{0007}\n\t\"\\"));
        assert_eq!(v.to_compact_string(), "\"😀\\u0007\\n\\t\\\"\\\\\"");
        assert!(parse_one(br#""\uDC00""#).is_err());
        assert!(parse_one(b"\"a\nb\"").is_err());
    }
}

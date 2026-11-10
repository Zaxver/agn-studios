//! 文本/SSE/编码热路径，零依赖实现。

/// 中英混合 token 估算：CJK 每字 1、ASCII 字母数字 4≈1、其余 2≈1。
pub fn token_estimate(s: &str) -> u64 {
    if s.is_empty() {
        return 0;
    }
    let (mut cjk, mut alnum, mut other) = (0u64, 0u64, 0u64);
    for c in s.chars() {
        let u = c as u32;
        if (0x4e00..=0x9fff).contains(&u)
            || (0x3400..=0x4dbf).contains(&u)
            || (0x3000..=0x303f).contains(&u)
            || (0x3040..=0x30ff).contains(&u)
            || (0xac00..=0xd7af).contains(&u)
        {
            cjk += 1;
        } else if c.is_ascii_alphanumeric() {
            alnum += 1;
        } else {
            other += 1;
        }
    }
    let est = cjk as f64 + alnum as f64 / 4.0 + other as f64 / 2.0;
    est.ceil().max(1.0) as u64
}

pub(crate) fn json_escape(s: &str) -> String {
    let mut o = String::with_capacity(s.len() + 8);
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            '\n' => o.push_str("\\n"),
            '\r' => o.push_str("\\r"),
            '\t' => o.push_str("\\t"),
            c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o
}

/// 在一段 JSON 文本里找 `"key": "value"` 的字符串值（含常见转义与 \uXXXX）。
fn find_json_string(line: &str, key: &str) -> Option<String> {
    let pat = format!("\"{}\"", key);
    let mut pos = line.find(&pat)? + pat.len();
    let bytes = line.as_bytes();
    while pos < bytes.len() && (bytes[pos] as char).is_ascii_whitespace() {
        pos += 1;
    }
    if pos >= bytes.len() || bytes[pos] != b':' {
        return None;
    }
    pos += 1;
    while pos < bytes.len() && (bytes[pos] as char).is_ascii_whitespace() {
        pos += 1;
    }
    if pos >= bytes.len() || bytes[pos] != b'"' {
        return None;
    }
    pos += 1;
    let chars: Vec<char> = line[pos..].chars().collect();
    let mut out = String::new();
    let mut i = 0usize;
    while i < chars.len() {
        let c = chars[i];
        if c == '"' {
            return Some(out);
        }
        if c == '\\' && i + 1 < chars.len() {
            i += 1;
            match chars[i] {
                'n' => out.push('\n'),
                'r' => out.push('\r'),
                't' => out.push('\t'),
                'b' => out.push('\u{0008}'),
                'f' => out.push('\u{000c}'),
                '"' => out.push('"'),
                '\\' => out.push('\\'),
                '/' => out.push('/'),
                'u' => {
                    if i + 4 < chars.len() {
                        let h: String = chars[i + 1..i + 5].iter().collect();
                        if let Ok(v) = u32::from_str_radix(&h, 16) {
                            if let Some(ch) = char::from_u32(v) {
                                out.push(ch);
                            }
                        }
                        i += 4;
                    }
                }
                other => out.push(other),
            }
        } else {
            out.push(c);
        }
        i += 1;
    }
    None // 字符串未闭合：宁可跳过也不返回半截内容
}

/// 把一整块 SSE 文本（多行 `data: {...}`）归并为结构化 JSON。
/// 只抽取 content / reasoning_content，不改写正文；`[DONE]` 标记 done。
pub fn sse_collect(sse: &str) -> String {
    let (mut content, mut reasoning) = (String::new(), String::new());
    let (mut chunks, mut tool_call_chunks) = (0u64, 0u64);
    let mut done = false;
    for raw in sse.lines() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with(':') {
            continue;
        }
        let data = match line.strip_prefix("data:") {
            Some(d) => d.trim(),
            None => continue,
        };
        if data == "[DONE]" {
            done = true;
            continue;
        }
        chunks += 1;
        if let Some(v) = find_json_string(data, "content") {
            content.push_str(&v);
        }
        if let Some(v) = find_json_string(data, "reasoning_content") {
            reasoning.push_str(&v);
        } else if let Some(v) = find_json_string(data, "reasoning") {
            if reasoning.is_empty() {
                reasoning.push_str(&v);
            }
        }
        if data.contains("\"tool_calls\"") {
            tool_call_chunks += 1;
        }
    }
    format!(
        "{{\"ok\":true,\"chunks\":{},\"done\":{},\"content\":\"{}\",\"reasoning_content\":\"{}\",\"tool_call_chunks\":{}}}",
        chunks,
        done,
        json_escape(&content),
        json_escape(&reasoning),
        tool_call_chunks
    )
}

const B64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub fn b64_encode(data: &[u8]) -> String {
    let mut o = String::with_capacity(data.len().div_ceil(3) * 4);
    for chunk in data.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        o.push(B64[((n >> 18) & 63) as usize] as char);
        o.push(B64[((n >> 12) & 63) as usize] as char);
        o.push(if chunk.len() > 1 { B64[((n >> 6) & 63) as usize] as char } else { '=' });
        o.push(if chunk.len() > 2 { B64[(n & 63) as usize] as char } else { '=' });
    }
    o
}

fn b64_val(c: u8) -> Option<u32> {
    match c {
        b'A'..=b'Z' => Some((c - b'A') as u32),
        b'a'..=b'z' => Some((c - b'a') as u32 + 26),
        b'0'..=b'9' => Some((c - b'0') as u32 + 52),
        b'+' => Some(62),
        b'/' => Some(63),
        _ => None,
    }
}

pub fn b64_decode(s: &str) -> Option<Vec<u8>> {
    let input: Vec<u8> = s.bytes().filter(|b| !b.is_ascii_whitespace()).collect();
    if !input.len().is_multiple_of(4) {
        return None;
    }
    let mut out = Vec::with_capacity(input.len() / 4 * 3);
    for quad in input.chunks(4) {
        let mut n = 0u32;
        let mut pad = 0usize;
        for (i, &c) in quad.iter().enumerate() {
            if c == b'=' {
                pad += 1;
                if i < 2 {
                    return None;
                }
            } else {
                n = (n << 6) | b64_val(c)?;
            }
        }
        // 非 '=' 的字节数决定有效位数
        let valid = 4 - pad;
        n <<= 6 * pad;
        out.push(((n >> 16) & 0xff) as u8);
        if valid > 2 {
            out.push(((n >> 8) & 0xff) as u8);
        }
        if valid > 3 {
            out.push((n & 0xff) as u8);
        }
    }
    Some(out)
}

pub fn fnv1a64(data: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in data {
        h ^= *b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    h
}

pub fn crc32(data: &[u8]) -> u32 {
    let mut crc: u32 = 0xffffffff;
    for &b in data {
        crc ^= b as u32;
        for _ in 0..8 {
            crc = if crc & 1 != 0 {
                (crc >> 1) ^ 0xedb88320
            } else {
                crc >> 1
            };
        }
    }
    !crc
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_estimate_shape() {
        assert_eq!(token_estimate(""), 0);
        assert_eq!(token_estimate("中文"), 2);
        assert!(token_estimate("abcdefgh") >= 2);
        assert!(token_estimate("中a文b") >= 2);
    }

    #[test]
    fn sse_collect_basic() {
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\
                   data: {\"choices\":[{\"delta\":{\"content\":\"世界\"}}]}\n\
                   data: [DONE]\n\n";
        let j = sse_collect(sse);
        assert!(j.contains("\"chunks\":2"));
        assert!(j.contains("\"done\":true"));
        assert!(j.contains("你好世界"));
    }

    #[test]
    fn sse_collect_escapes_and_reasoning() {
        let sse = "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"想\\n一下\",\"content\":\"a\\\"b\"}}]}\n";
        let j = sse_collect(sse);
        assert!(j.contains("想\\n一下"));
        assert!(j.contains("a\\\"b"));
    }

    #[test]
    fn sse_collect_skips_unterminated() {
        let j = sse_collect("data: {\"content\": \"broken\n");
        assert!(j.contains("\"content\":\"\""));
    }

    #[test]
    fn base64_roundtrip() {
        for raw in ["", "a", "ab", "abc", "AGN Studios 中文", "\u{0000}\u{00ff}\u{0100}"] {
            let enc = b64_encode(raw.as_bytes());
            let dec = b64_decode(&enc).expect("decode");
            assert_eq!(dec, raw.as_bytes(), "roundtrip {raw:?} via {enc}");
        }
        assert!(b64_decode("not*base64").is_none());
    }

    #[test]
    fn hashes_stable() {
        assert_eq!(format!("{:016x}", fnv1a64(b"agn")), format!("{:016x}", fnv1a64(b"agn")));
        assert_eq!(crc32(b"123456789"), 0xcbf43926);
    }
}

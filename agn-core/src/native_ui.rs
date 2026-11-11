//! native_ui —— P1-2 无障碍节点树 / P1-3 MediaProjection 截屏的「数据准备层」纯计算原语。
//!
//! 零外部 crate，仅依赖 std 与 `crate::text` 的 `json_escape` / `b64_encode` / `b64_decode`。
//! 本模块**不接触任何系统能力**：无障碍点击、MediaProjection 真截屏仍需真机 + 用户授权，
//! 这里只做节点树扁平化/检索、帧的字节级 RLE 编码与差异统计。
//!
//! ## dispatch 返回约定（供 `lib.rs` 接线，务必对齐）
//! `dispatch(op, payload)` 返回的每个 `Some(String)` 都是**最终完整响应 JSON**，已自带
//! `ok` / `op` 字段：成功 `{"ok":true,"op":"<op>","data":{...}}`、失败
//! `{"ok":false,"op":"<op>","error":"..."}`。`lib.rs` 的 `agn_native_dispatch` 应把
//! 第一个 `Some` **原样透传**给调用方，不要再二次包装 `op` / `data`；仅当所有模块都返回
//! `None` 时才自行组装 `unknown native op`。`None` 表示该 op 不属于本模块。
//!
//! ## screen.frame.rle 的 RLE 字节格式（b64 字段解码后）
//! 以「像素」为行程单位，一个像素 = `channels` 字节（按输入顺序原样保留）。
//! 字节流由若干 run 顺序拼接，每个 run 为 `[count_lo, count_hi, pixel_bytes…]`：
//!   * `count_lo/count_hi`：该行程包含的像素个数，`u16` 小端，范围 `1..=65535`；
//!   * `pixel_bytes`：该行程重复的像素，恰好 `channels` 字节。
//!
//! 相邻同值像素合并为一个 run；单个 run 最多 65535 像素，超过则拆成多个 run。
//! 解码时循环读取 2 字节 count + `channels` 字节像素并重复写回，得到原始 RGBA/灰度
//! 字节流；`roundtrip_ok` 即该解码结果与原始字节完全相等（每次调用都真实校验一次）。

use crate::text::{b64_decode, b64_encode, json_escape};

/// 本模块注册的全部 op（顺序即 `agn_native_ops` 中的顺序）。
pub const OPS: &[&str] = &[
    "a11y.tree.flatten",
    "a11y.tree.find",
    "screen.frame.rle",
    "screen.frame.diff",
];

// ---- 安全上限：防栈溢出 / 防超大输入，全部为业务常量，不依赖外部配置 ------------
const MAX_JSON_DEPTH: usize = 200; // JSON 解析器容器嵌套上限（防递归爆栈）
const MAX_NODE_DEPTH: usize = 64; // 节点树按 children 计的层级上限，>64 拒绝
const MAX_NODES: usize = 20_000; // 单次扁平化/检索的节点总数上限
const DEFAULT_FIND_LIMIT: usize = 20;
const MAX_FIND_LIMIT: usize = 200;

// ============================================================================
// 一、极简 JSON 解析器（object/array/string/number/bool/null，带深度上限）
// ============================================================================

enum Json {
    Null,
    Bool(bool),
    Num(f64),
    Str(String),
    Arr(Vec<Json>),
    Obj(Vec<(String, Json)>),
}

struct Parser<'a> {
    b: &'a [u8],
    p: usize,
    depth: usize,
}

impl<'a> Parser<'a> {
    fn new(s: &'a str) -> Self {
        Self { b: s.as_bytes(), p: 0, depth: 0 }
    }

    fn parse(mut self) -> Result<Json, String> {
        self.ws();
        let v = self.value()?;
        self.ws();
        if self.p != self.b.len() {
            return Err("trailing characters after JSON value".into());
        }
        Ok(v)
    }

    fn ws(&mut self) {
        while self.p < self.b.len() && matches!(self.b[self.p], b' ' | b'\t' | b'\n' | b'\r') {
            self.p += 1;
        }
    }

    fn enter(&mut self) -> Result<(), String> {
        self.depth += 1;
        if self.depth > MAX_JSON_DEPTH {
            return Err("JSON nesting too deep".into());
        }
        Ok(())
    }

    fn value(&mut self) -> Result<Json, String> {
        self.ws();
        if self.p >= self.b.len() {
            return Err("unexpected end of input".into());
        }
        match self.b[self.p] {
            b'{' => self.object(),
            b'[' => self.array(),
            b'"' => self.string().map(Json::Str),
            b't' => self.literal("true", Json::Bool(true)),
            b'f' => self.literal("false", Json::Bool(false)),
            b'n' => self.literal("null", Json::Null),
            b'-' | b'0'..=b'9' => self.number(),
            c => Err(format!("unexpected byte 0x{c:02x}")),
        }
    }

    fn literal(&mut self, word: &str, val: Json) -> Result<Json, String> {
        if self.b[self.p..].starts_with(word.as_bytes()) {
            self.p += word.len();
            Ok(val)
        } else {
            Err(format!("invalid literal, expected {word}"))
        }
    }

    fn object(&mut self) -> Result<Json, String> {
        self.enter()?;
        self.p += 1; // 跳过 '{'
        let mut items: Vec<(String, Json)> = Vec::new();
        self.ws();
        if self.p < self.b.len() && self.b[self.p] == b'}' {
            self.p += 1;
            self.depth -= 1;
            return Ok(Json::Obj(items));
        }
        loop {
            self.ws();
            if self.p >= self.b.len() || self.b[self.p] != b'"' {
                return Err("expected object key string".into());
            }
            let key = self.string()?;
            self.ws();
            if self.p >= self.b.len() || self.b[self.p] != b':' {
                return Err("expected ':' after object key".into());
            }
            self.p += 1;
            let val = self.value()?;
            items.push((key, val));
            self.ws();
            if self.p >= self.b.len() {
                return Err("unterminated object".into());
            }
            match self.b[self.p] {
                b',' => self.p += 1,
                b'}' => {
                    self.p += 1;
                    self.depth -= 1;
                    return Ok(Json::Obj(items));
                }
                _ => return Err("expected ',' or '}' in object".into()),
            }
        }
    }

    fn array(&mut self) -> Result<Json, String> {
        self.enter()?;
        self.p += 1; // 跳过 '['
        let mut items: Vec<Json> = Vec::new();
        self.ws();
        if self.p < self.b.len() && self.b[self.p] == b']' {
            self.p += 1;
            self.depth -= 1;
            return Ok(Json::Arr(items));
        }
        loop {
            items.push(self.value()?);
            self.ws();
            if self.p >= self.b.len() {
                return Err("unterminated array".into());
            }
            match self.b[self.p] {
                b',' => self.p += 1,
                b']' => {
                    self.p += 1;
                    self.depth -= 1;
                    return Ok(Json::Arr(items));
                }
                _ => return Err("expected ',' or ']' in array".into()),
            }
        }
    }

    /// 解析字符串：普通 UTF-8 字节原样累积，转义序列解码为字符后再编码回 UTF-8。
    fn string(&mut self) -> Result<String, String> {
        self.p += 1; // 跳过起始 '"'
        let mut buf: Vec<u8> = Vec::new();
        loop {
            if self.p >= self.b.len() {
                return Err("unterminated string".into());
            }
            let c = self.b[self.p];
            self.p += 1;
            match c {
                b'"' => {
                    return String::from_utf8(buf).map_err(|_| "invalid UTF-8 in string".to_string());
                }
                b'\\' => {
                    if self.p >= self.b.len() {
                        return Err("dangling escape".into());
                    }
                    let e = self.b[self.p];
                    self.p += 1;
                    match e {
                        b'"' => buf.push(b'"'),
                        b'\\' => buf.push(b'\\'),
                        b'/' => buf.push(b'/'),
                        b'b' => buf.push(0x08),
                        b'f' => buf.push(0x0c),
                        b'n' => buf.push(b'\n'),
                        b'r' => buf.push(b'\r'),
                        b't' => buf.push(b'\t'),
                        b'u' => {
                            let hi = self.hex4()?;
                            let cp = if (0xd800..=0xdbff).contains(&hi) {
                                // 高代理：尝试与紧随的低代理合成一个码点
                                if self.p + 1 < self.b.len()
                                    && self.b[self.p] == b'\\'
                                    && self.b[self.p + 1] == b'u'
                                {
                                    self.p += 2;
                                    let lo = self.hex4()?;
                                    if (0xdc00..=0xdfff).contains(&lo) {
                                        0x1_0000 + ((hi - 0xd800) << 10) + (lo - 0xdc00)
                                    } else {
                                        0xfffd
                                    }
                                } else {
                                    0xfffd
                                }
                            } else {
                                hi
                            };
                            match char::from_u32(cp) {
                                Some(ch) => {
                                    let mut tmp = [0u8; 4];
                                    buf.extend_from_slice(ch.encode_utf8(&mut tmp).as_bytes());
                                }
                                None => buf.extend_from_slice("\u{fffd}".as_bytes()),
                            }
                        }
                        _ => buf.push(e), // 未知转义：宽松保留其字符，不 panic
                    }
                }
                0x00..=0x1f => return Err("unescaped control character in string".into()),
                _ => buf.push(c),
            }
        }
    }

    fn hex4(&mut self) -> Result<u32, String> {
        if self.p + 4 > self.b.len() {
            return Err("short \\u escape".into());
        }
        let mut v = 0u32;
        for _ in 0..4 {
            let c = self.b[self.p];
            self.p += 1;
            let d = match c {
                b'0'..=b'9' => (c - b'0') as u32,
                b'a'..=b'f' => (c - b'a') as u32 + 10,
                b'A'..=b'F' => (c - b'A') as u32 + 10,
                _ => return Err("bad \\u hex digit".into()),
            };
            v = (v << 4) | d;
        }
        Ok(v)
    }

    fn number(&mut self) -> Result<Json, String> {
        let start = self.p;
        if self.b[self.p] == b'-' {
            self.p += 1;
        }
        if self.p >= self.b.len() {
            return Err("bad number".into());
        }
        match self.b[self.p] {
            b'0' => self.p += 1,
            b'1'..=b'9' => {
                while self.p < self.b.len() && self.b[self.p].is_ascii_digit() {
                    self.p += 1;
                }
            }
            _ => return Err("bad number".into()),
        }
        if self.p < self.b.len() && self.b[self.p] == b'.' {
            self.p += 1;
            let d0 = self.p;
            while self.p < self.b.len() && self.b[self.p].is_ascii_digit() {
                self.p += 1;
            }
            if self.p == d0 {
                return Err("bad number fraction".into());
            }
        }
        if self.p < self.b.len() && matches!(self.b[self.p], b'e' | b'E') {
            self.p += 1;
            if self.p < self.b.len() && matches!(self.b[self.p], b'+' | b'-') {
                self.p += 1;
            }
            let d0 = self.p;
            while self.p < self.b.len() && self.b[self.p].is_ascii_digit() {
                self.p += 1;
            }
            if self.p == d0 {
                return Err("bad number exponent".into());
            }
        }
        let s = std::str::from_utf8(&self.b[start..self.p])
            .map_err(|_| "bad number UTF-8".to_string())?;
        let n: f64 = s.parse().map_err(|_| "number parse failed".to_string())?;
        if !n.is_finite() {
            return Err("number is not finite".into());
        }
        Ok(Json::Num(n))
    }
}

// ---- JSON 取值辅助（全部返回 owned 或明确生命周期的借用，避免 panic） ----------

fn jget<'a>(v: &'a Json, key: &str) -> Option<&'a Json> {
    match v {
        Json::Obj(items) => items.iter().find(|(k, _)| k.as_str() == key).map(|(_, val)| val),
        _ => None,
    }
}

fn val_i64(v: &Json) -> Option<i64> {
    match v {
        Json::Num(f)
            if f.is_finite()
                && f.fract() == 0.0
                && *f >= i64::MIN as f64
                && *f <= i64::MAX as f64 =>
        {
            Some(*f as i64)
        }
        _ => None,
    }
}

fn get_str<'a>(v: &'a Json, key: &str) -> Option<&'a str> {
    match jget(v, key)? {
        Json::Str(s) => Some(s),
        _ => None,
    }
}

fn get_bool(v: &Json, key: &str) -> Option<bool> {
    match jget(v, key)? {
        Json::Bool(b) => Some(*b),
        _ => None,
    }
}

fn get_usize(v: &Json, key: &str) -> Option<usize> {
    jget(v, key)
        .and_then(val_i64)
        .and_then(|n| usize::try_from(n).ok())
}

fn get_arr<'a>(v: &'a Json, key: &str) -> Option<&'a [Json]> {
    match jget(v, key)? {
        Json::Arr(a) => Some(a),
        _ => None,
    }
}

fn req<'a>(v: &'a Json, key: &str) -> Result<&'a Json, String> {
    jget(v, key).ok_or_else(|| format!("missing '{key}'"))
}

fn req_str<'a>(v: &'a Json, key: &str) -> Result<&'a str, String> {
    get_str(v, key).ok_or_else(|| format!("missing/invalid '{key}'"))
}

fn req_usize(v: &Json, key: &str) -> Result<usize, String> {
    get_usize(v, key).ok_or_else(|| format!("missing/invalid '{key}'"))
}

// ============================================================================
// 二、统一响应包装
// ============================================================================

fn ok_data(op: &str, data: &str) -> String {
    format!("{{\"ok\":true,\"op\":\"{}\",\"data\":{}}}", json_escape(op), data)
}

fn fail(op: &str, err: &str) -> String {
    format!(
        "{{\"ok\":false,\"op\":\"{}\",\"error\":\"{}\"}}",
        json_escape(op),
        json_escape(err)
    )
}

/// 统一分派入口。`None` = 非本模块 op；其余一律返回 Some(完整响应 JSON)，永不 panic。
pub fn dispatch(op: &str, payload: &str) -> Option<String> {
    let computed: Result<String, String> = match op {
        "a11y.tree.flatten" => op_flatten(payload),
        "a11y.tree.find" => op_find(payload),
        "screen.frame.rle" => op_rle(payload),
        "screen.frame.diff" => op_diff(payload),
        _ => return None,
    };
    Some(match computed {
        Ok(data) => ok_data(op, &data),
        Err(e) => fail(op, &e),
    })
}

// ============================================================================
// 三、a11y.tree.* —— 节点树扁平化 / 检索
// ============================================================================

/// 深度优先前序收集 `(节点引用, 节点深度)`。迭代实现避免递归爆栈；
/// 超过深度/数量上限时安全拒绝（返回 Err），永不 panic。
fn collect_nodes<'a>(tree: &'a Json) -> Result<Vec<(&'a Json, usize)>, String> {
    let mut out: Vec<(&'a Json, usize)> = Vec::new();
    let mut stack: Vec<(&'a Json, usize)> = vec![(tree, 0)];
    while let Some((node, depth)) = stack.pop() {
        if depth > MAX_NODE_DEPTH {
            return Err("node tree too deep (>64)".into());
        }
        if out.len() >= MAX_NODES {
            return Err("node count exceeds 20000".into());
        }
        out.push((node, depth));
        if let Some(children) = get_arr(node, "children") {
            // 倒序入栈以保持前序遍历顺序
            for child in children.iter().rev() {
                stack.push((child, depth + 1));
            }
        }
    }
    Ok(out)
}

fn node_field_str<'a>(node: &'a Json, key: &str) -> &'a str {
    get_str(node, key).unwrap_or("")
}

fn node_clickable(node: &Json) -> bool {
    get_bool(node, "clickable").unwrap_or(false)
}

fn bounds_json(node: &Json) -> String {
    match get_arr(node, "bounds") {
        Some(a) => {
            let parts: Vec<String> = a.iter().map(|v| val_i64(v).unwrap_or(0).to_string()).collect();
            format!("[{}]", parts.join(","))
        }
        None => "[]".to_string(),
    }
}

/// 单个扁平节点对象的 JSON（字符串字段一律经 json_escape）。
fn flat_node_json(node: &Json, depth: usize, index: usize) -> String {
    format!(
        "{{\"id\":\"{}\",\"text\":\"{}\",\"desc\":\"{}\",\"class\":\"{}\",\"clickable\":{},\"bounds\":{},\"depth\":{},\"index\":{}}}",
        json_escape(node_field_str(node, "id")),
        json_escape(node_field_str(node, "text")),
        json_escape(node_field_str(node, "desc")),
        json_escape(node_field_str(node, "class")),
        node_clickable(node),
        bounds_json(node),
        depth,
        index,
    )
}

fn op_flatten(payload: &str) -> Result<String, String> {
    let root = Parser::new(payload).parse()?;
    let tree = req(&root, "tree")?;
    let nodes = collect_nodes(tree)?;

    let mut parts = Vec::with_capacity(nodes.len());
    let mut max_depth = 0usize;
    let mut clickable_count = 0usize;
    let mut text_count = 0usize;
    for (index, &(node, depth)) in nodes.iter().enumerate() {
        parts.push(flat_node_json(node, depth, index));
        max_depth = max_depth.max(depth);
        if node_clickable(node) {
            clickable_count += 1;
        }
        if !node_field_str(node, "text").is_empty() {
            text_count += 1;
        }
    }
    let count = nodes.len();
    Ok(format!(
        "{{\"nodes\":[{}],\"count\":{},\"max_depth\":{},\"clickable_count\":{},\"text_count\":{}}}",
        parts.join(","),
        count,
        max_depth,
        clickable_count,
        text_count,
    ))
}

struct Predicate {
    text: Option<String>,
    desc: Option<String>,
    class: Option<String>,
    clickable_only: bool,
    limit: usize,
}

fn parse_predicate(root: &Json) -> Predicate {
    let pred = jget(root, "predicate");
    let cond = |key: &str| -> Option<String> {
        pred.and_then(|p| get_str(p, key))
            .filter(|v| !v.is_empty())
            .map(|v| v.to_string())
    };
    let text = cond("text_contains");
    let desc = cond("desc_contains");
    let class = cond("class_equals");
    let clickable_only = pred
        .and_then(|p| get_bool(p, "clickable_only"))
        .unwrap_or(false);
    let limit = pred
        .and_then(|p| jget(p, "limit"))
        .and_then(val_i64)
        .map(|n| n.clamp(0, MAX_FIND_LIMIT as i64) as usize)
        .unwrap_or(DEFAULT_FIND_LIMIT);
    Predicate { text, desc, class, clickable_only, limit }
}

fn node_matches(node: &Json, p: &Predicate) -> bool {
    if p.clickable_only && !node_clickable(node) {
        return false;
    }
    if let Some(t) = &p.text {
        if !node_field_str(node, "text").contains(t.as_str()) {
            return false;
        }
    }
    if let Some(d) = &p.desc {
        if !node_field_str(node, "desc").contains(d.as_str()) {
            return false;
        }
    }
    if let Some(c) = &p.class {
        if node_field_str(node, "class") != c.as_str() {
            return false;
        }
    }
    true
}

fn op_find(payload: &str) -> Result<String, String> {
    let root = Parser::new(payload).parse()?;
    let tree = req(&root, "tree")?;
    let pred = parse_predicate(&root);
    let has_cond = pred.text.is_some()
        || pred.desc.is_some()
        || pred.class.is_some()
        || pred.clickable_only;
    if !has_cond {
        // 空条件明确返回空匹配，绝不退化成全量返回
        return Ok("{\"matches\":[],\"count\":0,\"scanned\":0,\"truncated\":false}".to_string());
    }

    let nodes = collect_nodes(tree)?;
    let mut matches: Vec<String> = Vec::new();
    let mut truncated = false;
    let mut scanned = 0usize;
    for (index, &(node, depth)) in nodes.iter().enumerate() {
        scanned += 1;
        if node_matches(node, &pred) {
            if matches.len() < pred.limit {
                matches.push(flat_node_json(node, depth, index));
            } else {
                truncated = true;
            }
        }
    }
    let count = matches.len();
    Ok(format!(
        "{{\"matches\":[{}],\"count\":{},\"scanned\":{},\"truncated\":{}}}",
        matches.join(","),
        count,
        scanned,
        truncated,
    ))
}

// ============================================================================
// 四、screen.frame.* —— RLE 编码 / 帧差异统计
// ============================================================================

/// 校验 `width * height * channels == 原始字节数`，并取出三个尺寸量。
fn frame_dims(root: &Json, raw_len: usize) -> Result<(usize, usize, usize), String> {
    let w = req_usize(root, "width")?;
    let h = req_usize(root, "height")?;
    let ch = req_usize(root, "channels")?;
    if ch == 0 {
        return Err("channels must be > 0".into());
    }
    let expected = w
        .checked_mul(h)
        .and_then(|v| v.checked_mul(ch))
        .ok_or_else(|| "frame size overflow".to_string())?;
    if expected != raw_len {
        return Err(format!("size mismatch: expected {expected} bytes, got {raw_len}"));
    }
    Ok((w, h, ch))
}

/// 按像素行程编码，返回 (RLE 字节流, run 数)。
fn rle_encode(raw: &[u8], channels: usize) -> (Vec<u8>, usize) {
    let n_pixels = raw.len() / channels;
    let mut out: Vec<u8> = Vec::new();
    let mut runs = 0usize;
    let mut p = 0usize;
    while p < n_pixels {
        let cur = &raw[p * channels..(p + 1) * channels];
        let mut run = 1usize;
        while p + run < n_pixels
            && run < 65535
            && &raw[(p + run) * channels..(p + run + 1) * channels] == cur
        {
            run += 1;
        }
        out.push((run & 0xff) as u8);
        out.push(((run >> 8) & 0xff) as u8);
        out.extend_from_slice(cur);
        runs += 1;
        p += run;
    }
    (out, runs)
}

/// 解码 RLE 字节流；格式非法（截断 / count=0）返回 None，永不 panic。
fn rle_decode(enc: &[u8], channels: usize) -> Option<Vec<u8>> {
    let mut out: Vec<u8> = Vec::new();
    let step = 2 + channels;
    let mut i = 0usize;
    while i < enc.len() {
        if i + step > enc.len() {
            return None;
        }
        let count = (enc[i] as usize) | ((enc[i + 1] as usize) << 8);
        if count == 0 {
            return None;
        }
        let pix = &enc[i + 2..i + 2 + channels];
        let start = out.len();
        let total = count.checked_mul(channels)?;
        out.resize(start.checked_add(total)?, 0u8);
        for slot in out[start..].chunks_mut(channels) {
            slot.copy_from_slice(pix);
        }
        i += step;
    }
    Some(out)
}

fn op_rle(payload: &str) -> Result<String, String> {
    let root = Parser::new(payload).parse()?;
    let b64 = req_str(&root, "b64")?;
    let raw = b64_decode(b64).ok_or_else(|| "invalid base64".to_string())?;
    let channels = frame_dims(&root, raw.len())?.2;

    let (enc, runs) = rle_encode(&raw, channels);
    // 每次都真做一次解码校验
    let roundtrip_ok = rle_decode(&enc, channels).as_deref() == Some(raw.as_slice());
    let raw_len = raw.len();
    let encoded_len = enc.len();
    let ratio = if raw_len == 0 {
        0.0
    } else {
        (encoded_len as f64 / raw_len as f64).min(1.0)
    };
    let b64_out = b64_encode(&enc);
    Ok(format!(
        "{{\"raw_len\":{},\"encoded_len\":{},\"ratio\":{:.6},\"runs\":{},\"b64\":\"{}\",\"roundtrip_ok\":{}}}",
        raw_len,
        encoded_len,
        ratio,
        runs,
        json_escape(&b64_out),
        roundtrip_ok,
    ))
}

fn op_diff(payload: &str) -> Result<String, String> {
    let root = Parser::new(payload).parse()?;
    let prev_b64 = req_str(&root, "prev_b64")?;
    let cur_b64 = req_str(&root, "cur_b64")?;
    let prev = b64_decode(prev_b64).ok_or_else(|| "invalid prev_b64".to_string())?;
    let cur = b64_decode(cur_b64).ok_or_else(|| "invalid cur_b64".to_string())?;
    if prev.len() != cur.len() {
        return Err("prev/cur frame length mismatch".into());
    }
    let (w, _, channels) = frame_dims(&root, prev.len())?;
    let total_pixels = prev.len() / channels;

    let mut changed = 0u64;
    let mut bbox: Option<[usize; 4]> = None;
    for (p, (a, b)) in prev.chunks(channels).zip(cur.chunks(channels)).enumerate() {
        if a == b {
            continue;
        }
        changed += 1;
        // w=0 的退化情形也绝不触发除零
        let (x, y) = if w == 0 { (p, 0) } else { (p % w, p / w) };
        match &mut bbox {
            None => bbox = Some([x, y, x + 1, y + 1]),
            Some(bb) => {
                bb[0] = bb[0].min(x);
                bb[1] = bb[1].min(y);
                bb[2] = bb[2].max(x + 1);
                bb[3] = bb[3].max(y + 1);
            }
        }
    }
    let identical = changed == 0;
    let ratio = if total_pixels == 0 {
        0.0
    } else {
        changed as f64 / total_pixels as f64
    };
    let bbox_json = match bbox {
        Some([l, t, r, b]) => format!("[{l},{t},{r},{b}]"),
        None => "null".to_string(),
    };
    Ok(format!(
        "{{\"changed_pixels\":{},\"total_pixels\":{},\"change_ratio\":{:.6},\"bbox\":{},\"identical\":{}}}",
        changed, total_pixels, ratio, bbox_json, identical,
    ))
}

// ============================================================================
// 五、单测
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    // ---- 测试辅助 ----------------------------------------------------------
    fn call(op: &str, payload: &str) -> String {
        dispatch(op, payload).unwrap_or_else(|| panic!("op {op} unexpectedly returned None"))
    }

    fn result(op: &str, payload: &str) -> Json {
        let text = call(op, payload);
        Parser::new(&text)
            .parse()
            .unwrap_or_else(|e| panic!("result is not valid JSON: {e}; text={text}"))
    }

    fn ok(j: &Json) -> bool {
        get_bool(j, "ok").unwrap_or(false)
    }

    fn data(j: &Json) -> &Json {
        jget(j, "data").unwrap_or_else(|| panic!("missing data field"))
    }

    fn s<'a>(j: &'a Json, k: &str) -> &'a str {
        get_str(j, k).unwrap_or("")
    }

    fn n(j: &Json, k: &str) -> f64 {
        match jget(j, k) {
            Some(Json::Num(v)) => *v,
            _ => f64::NAN,
        }
    }

    fn b(j: &Json, k: &str) -> bool {
        get_bool(j, k).unwrap_or(false)
    }

    fn arrlen(j: &Json, k: &str) -> usize {
        get_arr(j, k).map(<[Json]>::len).unwrap_or(usize::MAX)
    }

    fn numval(v: &Json) -> f64 {
        val_i64(v).unwrap_or(0) as f64
    }

    fn b64(bytes: &[u8]) -> String {
        b64_encode(bytes)
    }

    fn frame_payload(data_b64: &str, w: usize, h: usize, ch: usize) -> String {
        format!(
            "{{\"b64\":\"{}\",\"width\":{},\"height\":{},\"channels\":{}}}",
            json_escape(data_b64), w, h, ch
        )
    }

    fn diff_payload(prev: &str, cur: &str, w: usize, h: usize, ch: usize) -> String {
        format!(
            "{{\"prev_b64\":\"{}\",\"cur_b64\":\"{}\",\"width\":{},\"height\":{},\"channels\":{}}}",
            json_escape(prev), json_escape(cur), w, h, ch
        )
    }

    /// 确定性 xorshift 伪随机字节（保证相邻像素几乎不可能相同）。
    fn noise(len: usize) -> Vec<u8> {
        let mut x: u64 = 0x9e37_79b9_7f4a_7c15;
        let mut out = Vec::with_capacity(len);
        for _ in 0..len {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            out.push((x >> 24) as u8);
        }
        out
    }

    /// 大块同色帧：每 8 行一个色带，带内所有像素完全一致。
    fn solid_bands(w: usize, h: usize, ch: usize) -> Vec<u8> {
        let mut out = vec![0u8; w * h * ch];
        for (i, byte) in out.iter_mut().enumerate() {
            let pixel = i / ch;
            let y = pixel / w;
            let band = y / 8;
            let color = (band as u8).wrapping_mul(37).wrapping_add(10);
            *byte = color.wrapping_add((i % ch) as u8);
        }
        out
    }

    fn deep_tree(depth: usize) -> String {
        let mut s = "{}".to_string();
        for _ in 0..depth {
            s = format!("{{\"children\":[{s}]}}");
        }
        s
    }

    fn many_nodes(count: usize) -> String {
        let children = vec!["{}"; count].join(",");
        format!("{{\"tree\":{{\"children\":[{children}]}}}}")
    }

    // ---- 1. OPS 与 dispatch ------------------------------------------------
    #[test]
    fn ops_array_exact() {
        let expected: &[&str] = &[
            "a11y.tree.flatten",
            "a11y.tree.find",
            "screen.frame.rle",
            "screen.frame.diff",
        ];
        assert_eq!(OPS, expected);
    }

    #[test]
    fn dispatch_unknown_returns_none() {
        assert!(dispatch("no.such.op", "{}").is_none());
        assert!(dispatch("", "{}").is_none());
        assert!(dispatch("a11y.tree.flatten.extra", "{}").is_none());
    }

    #[test]
    fn dispatch_known_always_some_and_wellformed() {
        for op in OPS {
            let text = call(op, "{}");
            let j = Parser::new(&text).parse().expect("valid JSON");
            assert_eq!(s(&j, "op"), *op);
            assert!(matches!(jget(&j, "ok"), Some(Json::Bool(_))));
        }
    }

    #[test]
    fn outputs_have_ok_and_op_for_all_ops() {
        // 成功路径也必须是合法且自带 ok/op 的完整响应
        let payloads: Vec<(&str, &str)> = vec![
            ("a11y.tree.flatten", "{\"tree\":{}}"),
            ("a11y.tree.find", "{\"tree\":{},\"predicate\":{\"text_contains\":\"x\"}}"),
            ("screen.frame.rle", "{\"b64\":\"\",\"width\":0,\"height\":0,\"channels\":4}"),
            ("screen.frame.diff", "{\"prev_b64\":\"\",\"cur_b64\":\"\",\"width\":0,\"height\":0,\"channels\":4}"),
        ];
        for (op, p) in payloads {
            let j = result(op, p);
            assert!(ok(&j), "{op} should succeed");
            assert_eq!(s(&j, "op"), op);
            assert!(jget(&j, "data").is_some());
        }
    }

    // ---- 2. JSON 解析器 ----------------------------------------------------
    #[test]
    fn parser_handles_all_types_and_utf8() {
        let payload = "{\"s\":\"中文\\\"x\\n\",\"u\":\"\\uD83D\\uDE00\",\"n\":-12.5,\
                        \"t\":true,\"f\":false,\"z\":null,\"a\":[1,2,3],\"o\":{\"k\":\"v\"}}";
        let root = Parser::new(payload).parse().expect("parse");
        assert_eq!(s(&root, "s"), "中文\"x\n");
        assert_eq!(s(&root, "u"), "\u{1f600}");
        assert_eq!(n(&root, "n"), -12.5);
        assert!(b(&root, "t"));
        assert!(!b(&root, "f"));
        assert!(matches!(jget(&root, "z"), Some(Json::Null)));
        assert_eq!(arrlen(&root, "a"), 3);
        assert_eq!(s(jget(&root, "o").unwrap(), "k"), "v");
    }

    #[test]
    fn parser_rejects_trailing_and_bad() {
        assert!(Parser::new("{\"a\":1} garbage").parse().is_err());
        assert!(Parser::new("{\"a\":}").parse().is_err());
        assert!(Parser::new("[1,2,]").parse().is_err());
        assert!(Parser::new("nul").parse().is_err());
        assert!(Parser::new("\"unterminated").parse().is_err());
        assert!(Parser::new("01").parse().is_err());
    }

    #[test]
    fn parser_rejects_over_deep_no_panic() {
        let mut s = "0".to_string();
        for _ in 0..MAX_JSON_DEPTH + 20 {
            s = format!("[{s}]");
        }
        assert!(Parser::new(&s).parse().is_err());
        let j = result("a11y.tree.flatten", &format!("{{\"tree\":{s}}}"));
        assert!(!ok(&j)); // 超深输入安全拒绝，不 panic
    }

    #[test]
    fn parser_surrogate_pair_and_lone_surrogate() {
        let j = Parser::new("{\"a\":\"\\uD83D\\uDE00\",\"b\":\"\\uD83D\"}")
            .parse()
            .expect("parse");
        assert_eq!(s(&j, "a"), "\u{1f600}");
        assert_eq!(s(&j, "b"), "\u{fffd}");
    }

    // ---- 3. a11y.tree.flatten ----------------------------------------------
    #[test]
    fn flatten_normal_tree_preorder_and_stats() {
        let tree = "{\"id\":\"root\",\"text\":\"你好\",\"children\":[\
                    {\"id\":\"c1\",\"clickable\":true,\"bounds\":[1,2,3,4]},\
                    {\"id\":\"c2\",\"children\":[{\"id\":\"g\",\"text\":\"世界\",\"class\":\"android.widget.TextView\"}]}]}";
        let j = result("a11y.tree.flatten", &format!("{{\"tree\":{tree}}}"));
        assert!(ok(&j));
        let d = data(&j);
        assert_eq!(n(d, "count"), 4.0);
        assert_eq!(n(d, "max_depth"), 2.0);
        assert_eq!(n(d, "clickable_count"), 1.0);
        assert_eq!(n(d, "text_count"), 2.0);
        assert_eq!(arrlen(d, "nodes"), 4);

        let nodes = get_arr(d, "nodes").unwrap();
        assert_eq!(s(&nodes[0], "id"), "root");
        assert_eq!(s(&nodes[0], "text"), "你好");
        assert_eq!(n(&nodes[0], "depth"), 0.0);
        assert_eq!(n(&nodes[0], "index"), 0.0);
        assert_eq!(s(&nodes[1], "id"), "c1");
        assert!(b(&nodes[1], "clickable"));
        let bnds = get_arr(&nodes[1], "bounds").unwrap();
        assert_eq!(numval(&bnds[0]), 1.0);
        assert_eq!(numval(&bnds[3]), 4.0);
        assert_eq!(s(&nodes[2], "id"), "c2");
        assert_eq!(s(&nodes[3], "id"), "g");
        assert_eq!(n(&nodes[3], "depth"), 2.0);
        assert_eq!(n(&nodes[3], "index"), 3.0);
    }

    #[test]
    fn flatten_defaults_for_missing_fields() {
        let j = result("a11y.tree.flatten", "{\"tree\":{}}");
        assert!(ok(&j));
        let d = data(&j);
        assert_eq!(n(d, "count"), 1.0); // 空节点仍是 1 个节点
        assert_eq!(n(d, "max_depth"), 0.0);
        let n0 = &get_arr(d, "nodes").unwrap()[0];
        assert_eq!(s(n0, "id"), "");
        assert_eq!(s(n0, "text"), "");
        assert_eq!(s(n0, "desc"), "");
        assert_eq!(s(n0, "class"), "");
        assert!(!b(n0, "clickable"));
        assert_eq!(arrlen(n0, "bounds"), 0);
        assert_eq!(n(n0, "depth"), 0.0);
        assert_eq!(n(n0, "index"), 0.0);
    }

    #[test]
    fn flatten_null_tree_is_safe() {
        let j = result("a11y.tree.flatten", "{\"tree\":null}");
        assert!(ok(&j));
        assert_eq!(n(data(&j), "count"), 1.0);
    }

    #[test]
    fn flatten_missing_tree_fails() {
        let j = result("a11y.tree.flatten", "{}");
        assert!(!ok(&j));
        assert!(!s(&j, "error").is_empty());
        assert_eq!(s(&j, "op"), "a11y.tree.flatten");
    }

    #[test]
    fn flatten_bad_payload_fails() {
        assert!(!ok(&result("a11y.tree.flatten", "{not json")));
        assert!(!ok(&result("a11y.tree.flatten", "")));
    }

    #[test]
    fn flatten_too_deep_fails() {
        let payload = format!("{{\"tree\":{}}}", deep_tree(70));
        let j = result("a11y.tree.flatten", &payload);
        assert!(!ok(&j));
        assert!(s(&j, "error").contains("deep"));
    }

    #[test]
    fn flatten_too_many_nodes_fails() {
        let j = result("a11y.tree.flatten", &many_nodes(MAX_NODES + 5));
        assert!(!ok(&j));
        assert!(s(&j, "error").contains("20000"));
    }

    #[test]
    fn flatten_chinese_utf8_and_escape_output() {
        let tree = "{\"text\":\"中文\\\"引号\\n换行\",\"desc\":\"\\\\反斜杠\"}";
        let text = call("a11y.tree.flatten", &format!("{{\"tree\":{tree}}}"));
        let j = Parser::new(&text).parse().expect("output valid JSON");
        let node = &get_arr(data(&j), "nodes").unwrap()[0];
        assert_eq!(s(node, "text"), "中文\"引号\n换行");
        assert_eq!(s(node, "desc"), "\\反斜杠");
        // 输出里的换行必须是转义形式，而非裸控制字符（json_escape 生效）
        assert!(text.contains("\\n"));
        assert!(!text.contains("引号\n换行"));
    }

    // ---- 4. a11y.tree.find -------------------------------------------------
    #[test]
    fn find_text_contains_chinese() {
        let tree = "{\"children\":[{\"text\":\"hello 世界\"},{\"text\":\"其他\"},{\"desc\":\"世界\"}]}";
        let payload = format!("{{\"tree\":{tree},\"predicate\":{{\"text_contains\":\"世界\"}}}}");
        let j = result("a11y.tree.find", &payload);
        assert!(ok(&j));
        let d = data(&j);
        assert_eq!(n(d, "count"), 1.0);
        assert_eq!(n(d, "scanned"), 4.0);
        assert!(!b(d, "truncated"));
        let m = get_arr(d, "matches").unwrap();
        assert_eq!(s(&m[0], "text"), "hello 世界");
    }

    #[test]
    fn find_multi_condition_and() {
        let tree = "{\"children\":[\
                    {\"text\":\"buy\",\"desc\":\"button\",\"class\":\"Btn\",\"clickable\":true},\
                    {\"text\":\"buy\",\"desc\":\"label\",\"class\":\"Btn\",\"clickable\":true},\
                    {\"text\":\"sell\",\"desc\":\"button\",\"class\":\"Btn\",\"clickable\":true}]}";
        let pred = "{\"text_contains\":\"buy\",\"desc_contains\":\"button\",\
                    \"class_equals\":\"Btn\",\"clickable_only\":true}";
        let j = result("a11y.tree.find", &format!("{{\"tree\":{tree},\"predicate\":{pred}}}"));
        let d = data(&j);
        assert_eq!(n(d, "count"), 1.0); // 仅第一个满足全部 AND 条件
        assert_eq!(n(d, "scanned"), 4.0);
    }

    #[test]
    fn find_empty_predicate_returns_empty_not_all() {
        let tree = "{\"children\":[{\"text\":\"a\"},{\"text\":\"b\"}]}";
        let payloads = [
            format!("{{\"tree\":{tree},\"predicate\":{{}}}}"),
            format!("{{\"tree\":{tree}}}"),
            format!("{{\"tree\":{tree},\"predicate\":{{\"clickable_only\":false}}}}"),
            format!("{{\"tree\":{tree},\"predicate\":{{\"text_contains\":\"\"}}}}"),
        ];
        for p in payloads {
            let j = result("a11y.tree.find", &p);
            let d = data(&j);
            assert_eq!(n(d, "count"), 0.0);
            assert_eq!(arrlen(d, "matches"), 0);
            assert_ne!(n(d, "count"), 3.0); // 绝不是全量返回
        }
    }

    #[test]
    fn find_limit_truncated() {
        let tree = "{\"children\":[{\"text\":\"x\"},{\"text\":\"x\"},{\"text\":\"x\"},{\"text\":\"x\"},{\"text\":\"x\"}]}";
        let payload = format!("{{\"tree\":{tree},\"predicate\":{{\"text_contains\":\"x\",\"limit\":2}}}}");
        let j = result("a11y.tree.find", &payload);
        let d = data(&j);
        assert_eq!(n(d, "count"), 2.0);
        assert_eq!(arrlen(d, "matches"), 2);
        assert!(b(d, "truncated"));
        assert_eq!(n(d, "scanned"), 6.0);
    }

    #[test]
    fn find_limit_capped_at_200() {
        let children = vec!["{\"text\":\"x\"}"; 205].join(",");
        let tree = format!("{{\"children\":[{children}]}}");
        let payload = format!("{{\"tree\":{tree},\"predicate\":{{\"text_contains\":\"x\",\"limit\":999}}}}");
        let j = result("a11y.tree.find", &payload);
        let d = data(&j);
        assert_eq!(n(d, "count"), 200.0);
        assert!(b(d, "truncated"));
    }

    #[test]
    fn find_default_limit_is_20() {
        let children = vec!["{\"text\":\"x\"}"; 25].join(",");
        let tree = format!("{{\"children\":[{children}]}}");
        let payload = format!("{{\"tree\":{tree},\"predicate\":{{\"text_contains\":\"x\"}}}}");
        let j = result("a11y.tree.find", &payload);
        let d = data(&j);
        assert_eq!(n(d, "count"), 20.0);
        assert!(b(d, "truncated"));
    }

    #[test]
    fn find_limit_zero_no_matches() {
        let tree = "{\"children\":[{\"text\":\"x\"},{\"text\":\"x\"}]}";
        let payload = format!("{{\"tree\":{tree},\"predicate\":{{\"text_contains\":\"x\",\"limit\":0}}}}");
        let j = result("a11y.tree.find", &payload);
        let d = data(&j);
        assert_eq!(n(d, "count"), 0.0);
        assert!(b(d, "truncated"));
    }

    #[test]
    fn find_chinese_class_equals() {
        let tree = "{\"children\":[{\"class\":\"按钮\"},{\"class\":\"文本\"}]}";
        let payload = format!("{{\"tree\":{tree},\"predicate\":{{\"class_equals\":\"按钮\"}}}}");
        let j = result("a11y.tree.find", &payload);
        let d = data(&j);
        assert_eq!(n(d, "count"), 1.0);
        assert_eq!(s(&get_arr(d, "matches").unwrap()[0], "class"), "按钮");
    }

    #[test]
    fn find_missing_tree_fails() {
        assert!(!ok(&result("a11y.tree.find", "{\"predicate\":{\"text_contains\":\"x\"}}")));
    }

    // ---- 5. screen.frame.rle -----------------------------------------------
    #[test]
    fn rle_roundtrip_and_ratio() {
        let raw = solid_bands(16, 12, 4);
        let j = result("screen.frame.rle", &frame_payload(&b64(&raw), 16, 12, 4));
        assert!(ok(&j));
        let d = data(&j);
        assert!(b(d, "roundtrip_ok"));
        assert_eq!(n(d, "raw_len"), (16 * 12 * 4) as f64);
        assert!(n(d, "ratio") >= 0.0 && n(d, "ratio") <= 1.0);
        assert_eq!(n(d, "encoded_len"), n(d, "runs") * 6.0); // 每 run = 2 + 4 字节
        // 完整链路：解码返回的 b64 字段 → rle_decode → 还原原始帧
        let enc = b64_decode(s(d, "b64")).expect("b64 field decodable");
        assert_eq!(rle_decode(&enc, 4).expect("rle decodable"), raw);
    }

    #[test]
    fn rle_empty_frame() {
        let j = result("screen.frame.rle", &frame_payload("", 0, 0, 4));
        assert!(ok(&j));
        let d = data(&j);
        assert_eq!(n(d, "raw_len"), 0.0);
        assert_eq!(n(d, "encoded_len"), 0.0);
        assert_eq!(n(d, "runs"), 0.0);
        assert_eq!(n(d, "ratio"), 0.0);
        assert_eq!(s(d, "b64"), "");
        assert!(b(d, "roundtrip_ok"));
    }

    #[test]
    fn rle_invalid_b64_fails() {
        assert!(!ok(&result("screen.frame.rle", &frame_payload("%%%notbase64", 2, 2, 4))));
        assert!(!ok(&result("screen.frame.rle", &frame_payload("!!!!", 2, 2, 4))));
    }

    #[test]
    fn rle_size_mismatch_and_empty_data_fail() {
        // b64 为空但尺寸非零 -> 尺寸不符
        assert!(!ok(&result("screen.frame.rle", &frame_payload("", 2, 2, 4))));
        let raw = vec![0u8; 8];
        assert!(!ok(&result("screen.frame.rle", &frame_payload(&b64(&raw), 2, 2, 4))));
    }

    #[test]
    fn rle_missing_fields_fail() {
        assert!(!ok(&result("screen.frame.rle", "{}")));
        assert!(!ok(&result("screen.frame.rle", "{\"b64\":\"\",\"width\":0,\"height\":0}")));
        assert!(!ok(&result("screen.frame.rle", "{\"b64\":\"\",\"width\":0,\"height\":0,\"channels\":0}")));
    }

    #[test]
    fn rle_solid_frame_beats_noise() {
        let (w, h, ch) = (64usize, 64usize, 4usize);
        let solid = solid_bands(w, h, ch);
        let noisy = noise(w * h * ch);
        let js = result("screen.frame.rle", &frame_payload(&b64(&solid), w, h, ch));
        let jn = result("screen.frame.rle", &frame_payload(&b64(&noisy), w, h, ch));
        let ds = data(&js);
        let dn = data(&jn);
        let es = n(ds, "encoded_len");
        let en = n(dn, "encoded_len");
        assert!(es < en / 10.0, "solid={es} should be far smaller than noise={en}");
        assert!(n(ds, "ratio") < n(dn, "ratio"), "solid ratio must beat noise ratio");
        assert!(b(ds, "roundtrip_ok") && b(dn, "roundtrip_ok"));
    }

    #[test]
    fn rle_grayscale_single_channel() {
        let raw = vec![7u8; 10 * 5]; // 50 个灰度像素
        let j = result("screen.frame.rle", &frame_payload(&b64(&raw), 10, 5, 1));
        let d = data(&j);
        assert!(b(d, "roundtrip_ok"));
        assert_eq!(n(d, "runs"), 1.0);
        assert_eq!(n(d, "encoded_len"), 3.0); // 2 字节 count + 1 字节像素
    }

    // ---- 6. screen.frame.diff ----------------------------------------------
    #[test]
    fn diff_identical_null_bbox() {
        let raw = solid_bands(8, 8, 4);
        let j = result("screen.frame.diff", &diff_payload(&b64(&raw), &b64(&raw), 8, 8, 4));
        assert!(ok(&j));
        let d = data(&j);
        assert!(b(d, "identical"));
        assert_eq!(n(d, "changed_pixels"), 0.0);
        assert_eq!(n(d, "total_pixels"), 64.0);
        assert_eq!(n(d, "change_ratio"), 0.0);
        assert!(matches!(jget(d, "bbox"), Some(Json::Null)));
    }

    #[test]
    fn diff_single_changed_pixel_bbox() {
        let prev = vec![0u8; 8 * 8 * 4];
        let mut cur = prev.clone();
        cur[(5 * 8 + 3) * 4] = 99; // 像素 (3, 5)
        let j = result("screen.frame.diff", &diff_payload(&b64(&prev), &b64(&cur), 8, 8, 4));
        let d = data(&j);
        assert_eq!(n(d, "changed_pixels"), 1.0);
        assert!(!b(d, "identical"));
        let bb = get_arr(d, "bbox").unwrap();
        assert_eq!(numval(&bb[0]), 3.0);
        assert_eq!(numval(&bb[1]), 5.0);
        assert_eq!(numval(&bb[2]), 4.0);
        assert_eq!(numval(&bb[3]), 6.0);
    }

    #[test]
    fn diff_multiple_pixels_bbox_union() {
        let (w, h) = (16usize, 16usize);
        let prev = vec![0u8; w * h];
        let mut cur = prev.clone();
        cur[w + 1] = 1; // (1, 1)
        cur[7 * w + 6] = 2; // (6, 7)
        let j = result("screen.frame.diff", &diff_payload(&b64(&prev), &b64(&cur), w, h, 1));
        let d = data(&j);
        assert_eq!(n(d, "changed_pixels"), 2.0);
        assert_eq!(n(d, "total_pixels"), 256.0);
        let bb = get_arr(d, "bbox").unwrap();
        assert_eq!(
            [numval(&bb[0]), numval(&bb[1]), numval(&bb[2]), numval(&bb[3])],
            [1.0, 1.0, 7.0, 8.0]
        );
    }

    #[test]
    fn diff_all_changed_full_bbox() {
        let prev = vec![0u8; 64];
        let cur = vec![1u8; 64];
        let j = result("screen.frame.diff", &diff_payload(&b64(&prev), &b64(&cur), 8, 8, 1));
        let d = data(&j);
        assert_eq!(n(d, "changed_pixels"), 64.0);
        assert_eq!(n(d, "change_ratio"), 1.0);
        assert!(!b(d, "identical"));
        let bb = get_arr(d, "bbox").unwrap();
        assert_eq!(
            [numval(&bb[0]), numval(&bb[1]), numval(&bb[2]), numval(&bb[3])],
            [0.0, 0.0, 8.0, 8.0]
        );
    }

    #[test]
    fn diff_length_mismatch_fails() {
        let j = result(
            "screen.frame.diff",
            &diff_payload(&b64(&[0u8; 16]), &b64(&[0u8; 8]), 4, 4, 1),
        );
        assert!(!ok(&j));
    }

    #[test]
    fn diff_invalid_b64_fails() {
        assert!(!ok(&result(
            "screen.frame.diff",
            &diff_payload("!!!!", &b64(&[0u8; 16]), 4, 4, 1),
        )));
        assert!(!ok(&result(
            "screen.frame.diff",
            &diff_payload(&b64(&[0u8; 16]), "@@@@", 4, 4, 1),
        )));
    }

    #[test]
    fn diff_size_mismatch_fails() {
        let j = result(
            "screen.frame.diff",
            &diff_payload(&b64(&[0u8; 16]), &b64(&[0u8; 16]), 8, 8, 1),
        );
        assert!(!ok(&j));
    }

    // ---- 7. 鲁棒性：任何输入都不 panic --------------------------------------
    #[test]
    fn never_panics_on_garbage() {
        let garbage = [
            "", "{", "[]", "null", "12345", "\"str\"", "{\"tree\":",
            "{\"b64\":123}", "{\"prev_b64\":true}", "not json at all",
            "{\"tree\":[[[[", "\u{0}\u{1}", "{\"tree\":{\"children\":[1,null,\"x\"]}}",
        ];
        for op in OPS {
            for g in garbage {
                let text = call(op, g);
                assert!(
                    Parser::new(&text).parse().is_ok(),
                    "op={op} garbage={g:?} produced invalid JSON: {text}"
                );
            }
        }
    }

    #[test]
    fn large_input_never_panics() {
        let raw = noise(200_000);
        let j = result("screen.frame.rle", &frame_payload(&b64(&raw), 200, 250, 4));
        assert!(ok(&j));
        assert!(b(data(&j), "roundtrip_ok"));
        let d = result(
            "screen.frame.diff",
            &diff_payload(&b64(&raw), &b64(&raw), 200, 250, 4),
        );
        assert!(ok(&d));
        assert!(b(data(&d), "identical"));
    }
}

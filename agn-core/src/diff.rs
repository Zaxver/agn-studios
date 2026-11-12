//! diff —— v1.4.30「P2 A-6 代码 Diff / 变更追踪」的 Rust 纯计算原语。
//!
//! 三个 op，全部零外部依赖（仅 std + `crate::text::json_escape`），只做纯计算，
//! 不接触系统能力。`dispatch` 返回的每个 `Some(String)` 都是**最终完整响应 JSON**
//! （自带 `ok` / `op` 字段），`lib.rs` 原样透传、绝不二次包装；`None` 表示该 op
//! 不属于本模块。顶层 payload 必须是 JSON 对象，否则 `ok:false`。
//!
//! ## 精确语义（契约未钉死处，在此明确定义并已在单测中固定）
//!
//! * **行切分**：`a` / `b` 按 `\n` 切行，采用 Rust `str::split('\n')` 语义 ——
//!   **保留末尾空行**，空文本得到 1 个空行（`""` → `[""]`）。`\r` 属于行内容、
//!   原样保留（CRLF 文本可无损闭环）。因此 `lines.join("\n")` 恒等于原文。
//! * **LCS diff**：标准行列 DP（u32 表，`(n+1)*(m+1)`），回溯生成
//!   `equal|insert|delete` op 序列（每个 op 携带单行 `text`）。输入行数上限
//!   [`MAX_LINES`] = 2000（任一 a/b 超限即 `ok:false`，防 DP 内存爆炸，G2）。
//!   回溯确定性：match 优先取 equal；不 match 时 `dp[i][j-1] >= dp[i-1][j]` 取
//!   insert，否则取 delete。
//! * **统计**：`added` = insert op 数、`removed` = delete op 数、
//!   `unchanged` = equal op 数、`lines_a` / `lines_b` = 切分行数。恒有
//!   `unchanged + added == lines_b`、`unchanged + removed == lines_a`。
//! * **hunks**：把连续的非 equal op 视作「变更段」，两变更段之间相隔的 equal
//!   行数 `gap <= 2*context` 时合并为同一 hunk，否则拆开（同 difflib
//!   `get_grouped_opcodes`）；每个 hunk 向两侧各扩展 `context` 行 equal 上下文，
//!   越界钳到 `[0, ops.len())`。`a_start` / `b_start` 为 hunk 首个 op 起始处的
//!   1-based 行号（类似 unified diff `@@ -a +b @@`；insert 不消耗 a 行、
//!   delete 不消耗 b 行）。**无变更时 `hunks` 为 `[]`，但 `ops` 仍完整**。
//!   `context` 可选、默认 3，钳制到 `[0, MAX_CONTEXT]`；缺失/非数字回退默认 3。
//! * **patch 闭环**：`code.diff.lines` 输出的 `ops` 直接喂给 `code.patch.apply`
//!   必可还原 `b` 文本 —— 因为 forward 序中 equal/insert op 的 `text` 恰为
//!   `b` 的每一行，用 `\n` 拼接即 `b`（delete 被跳过）。
//! * **`applied` 定义**：`code.patch.apply` 的 `applied` = **实际写入 `text` 的
//!   op 数（equal + insert）**；`delete` 被「跳过」，既不写入也不计入。故闭环时
//!   `applied == lines_b`。每个 op 必须是对象且带 `kind`(字符串) 与 `text`(字符串)；
//!   未知 kind / 缺 `text` / `ops` 非数组一律 `ok:false`。

use crate::text::json_escape;

/// 本模块注册的全部 op（顺序即接线后 `agn_native_ops` 追加的顺序）。
pub const OPS: &[&str] = &[
    "code.diff.lines",
    "code.diff.stat",
    "code.patch.apply",
];

// ---- 安全上限：防内存爆炸 / 防栈溢出，全部为业务常量，不依赖外部配置 ------------
const MAX_LINES: usize = 2000; // a/b 行数上限（LCS DP 表 (n+1)*(m+1)）
const MAX_PAYLOAD_BYTES: usize = 4_000_000; // payload 字节上限
const MAX_JSON_DEPTH: usize = 128; // JSON 解析器容器嵌套上限
const DEFAULT_CONTEXT: usize = 3;
const MAX_CONTEXT: i64 = 1000; // context 钳制上限（防 2*context 溢出）

// ============================================================================
// 一、极简 JSON 解析器 / 序列化器（零外部 crate）
//    Num 保留原始词素，序列化时原样回写；仅供本模块读取字段与拼装输出，
//    不对外暴露。字符串/对象 key 一律经 [`json_escape`] 转义。
// ============================================================================

#[derive(Clone, Debug, PartialEq)]
enum Json {
    Null,
    Bool(bool),
    Num(String),
    Str(String),
    Arr(Vec<Json>),
    Obj(Vec<(String, Json)>),
}

impl Json {
    fn get(&self, key: &str) -> Option<&Json> {
        match self {
            Json::Obj(pairs) => pairs
                .iter()
                .find(|(k, _)| k.as_str() == key)
                .map(|(_, v)| v),
            _ => None,
        }
    }
    fn as_str(&self) -> Option<&str> {
        match self {
            Json::Str(s) => Some(s.as_str()),
            _ => None,
        }
    }
    fn as_arr(&self) -> Option<&[Json]> {
        match self {
            Json::Arr(a) => Some(a.as_slice()),
            _ => None,
        }
    }
    /// 仅用于读取可选整数 `context`；保留词素经 f64 解析后取整数部分。
    fn as_i64(&self) -> Option<i64> {
        match self {
            Json::Num(s) => s.parse::<f64>().ok().map(|f| f as i64),
            _ => None,
        }
    }
}

fn parse_json(s: &str) -> Result<Json, String> {
    Parser::new(s).parse()
}

struct Parser {
    chars: Vec<char>,
    pos: usize,
}

impl Parser {
    fn new(s: &str) -> Self {
        Parser { chars: s.chars().collect(), pos: 0 }
    }

    fn peek(&self) -> Option<char> {
        self.chars.get(self.pos).copied()
    }
    fn peek_is(&self, off: usize, c: char) -> bool {
        self.chars.get(self.pos + off).copied() == Some(c)
    }
    fn bump(&mut self) -> Option<char> {
        let c = self.chars.get(self.pos).copied();
        if c.is_some() {
            self.pos += 1;
        }
        c
    }
    fn skip_ws(&mut self) {
        while matches!(self.peek(), Some(' ' | '\t' | '\n' | '\r')) {
            self.pos += 1;
        }
    }

    fn parse(mut self) -> Result<Json, String> {
        self.skip_ws();
        let v = self.value(0)?;
        self.skip_ws();
        if self.pos != self.chars.len() {
            return Err("trailing characters after JSON value".into());
        }
        Ok(v)
    }

    fn value(&mut self, depth: usize) -> Result<Json, String> {
        if depth > MAX_JSON_DEPTH {
            return Err("JSON exceeds max depth".into());
        }
        self.skip_ws();
        match self.peek() {
            Some('{') => self.object(depth + 1),
            Some('[') => self.array(depth + 1),
            Some('"') => self.string().map(Json::Str),
            Some('t') => {
                self.literal("true")?;
                Ok(Json::Bool(true))
            }
            Some('f') => {
                self.literal("false")?;
                Ok(Json::Bool(false))
            }
            Some('n') => {
                self.literal("null")?;
                Ok(Json::Null)
            }
            Some(c) if c == '-' || c.is_ascii_digit() => self.number().map(Json::Num),
            Some(c) => Err(format!("unexpected character '{c}'")),
            None => Err("unexpected end of JSON".into()),
        }
    }

    fn literal(&mut self, lit: &str) -> Result<(), String> {
        for ch in lit.chars() {
            if self.bump() != Some(ch) {
                return Err(format!("expected '{lit}'"));
            }
        }
        Ok(())
    }

    fn object(&mut self, depth: usize) -> Result<Json, String> {
        self.bump(); // '{'
        let mut pairs: Vec<(String, Json)> = Vec::new();
        self.skip_ws();
        if self.peek() == Some('}') {
            self.bump();
            return Ok(Json::Obj(pairs));
        }
        loop {
            self.skip_ws();
            if self.peek() != Some('"') {
                return Err("expected string key in object".into());
            }
            let key = self.string()?;
            self.skip_ws();
            if self.bump() != Some(':') {
                return Err("expected ':' after object key".into());
            }
            let val = self.value(depth)?;
            // 同键去重：保留首次位置、更新其值（last-wins）。
            if let Some(pos) = pairs.iter().position(|(k, _)| k.as_str() == key.as_str()) {
                pairs[pos].1 = val;
            } else {
                pairs.push((key, val));
            }
            self.skip_ws();
            match self.bump() {
                Some(',') => continue,
                Some('}') => break,
                _ => return Err("expected ',' or '}' in object".into()),
            }
        }
        Ok(Json::Obj(pairs))
    }

    fn array(&mut self, depth: usize) -> Result<Json, String> {
        self.bump(); // '['
        let mut items: Vec<Json> = Vec::new();
        self.skip_ws();
        if self.peek() == Some(']') {
            self.bump();
            return Ok(Json::Arr(items));
        }
        loop {
            let val = self.value(depth)?;
            items.push(val);
            self.skip_ws();
            match self.bump() {
                Some(',') => continue,
                Some(']') => break,
                _ => return Err("expected ',' or ']' in array".into()),
            }
        }
        Ok(Json::Arr(items))
    }

    fn hex4(&mut self) -> Result<u32, String> {
        let mut code = 0u32;
        for _ in 0..4 {
            let c = self.bump().ok_or("truncated \\u escape")?;
            let d = c.to_digit(16).ok_or("invalid \\u hex digit")?;
            code = code * 16 + d;
        }
        Ok(code)
    }

    fn string(&mut self) -> Result<String, String> {
        self.bump(); // 开头的 '"'
        let mut out = String::new();
        loop {
            match self.bump() {
                Some('"') => return Ok(out),
                Some('\\') => match self.bump() {
                    Some('"') => out.push('"'),
                    Some('\\') => out.push('\\'),
                    Some('/') => out.push('/'),
                    Some('n') => out.push('\n'),
                    Some('r') => out.push('\r'),
                    Some('t') => out.push('\t'),
                    Some('b') => out.push('\u{0008}'),
                    Some('f') => out.push('\u{000c}'),
                    Some('u') => {
                        let hi = self.hex4()?;
                        let mut cp: u32 = hi;
                        // 合法 UTF-16 代理对：\uD800-\uDBFF 后紧跟 \uDC00-\uDFFF 时合并。
                        if (0xD800..=0xDBFF).contains(&hi)
                            && self.peek_is(0, '\\')
                            && self.peek_is(1, 'u')
                        {
                            self.bump();
                            self.bump();
                            let lo = self.hex4()?;
                            cp = if (0xDC00..=0xDFFF).contains(&lo) {
                                0x10000 + ((hi - 0xD800) << 10) + (lo - 0xDC00)
                            } else {
                                0xFFFD
                            };
                        }
                        // 孤立代理项 / 非法标量 → 替换字符 U+FFFD
                        out.push(char::from_u32(cp).unwrap_or('\u{fffd}'));
                    }
                    Some(c) => return Err(format!("invalid escape '\\{c}'")),
                    None => return Err("truncated escape".into()),
                },
                Some(c) if (c as u32) < 0x20 => {
                    let code = c as u32;
                    return Err(format!("unescaped control char U+{code:04X}"));
                }
                Some(c) => out.push(c),
                None => return Err("unterminated string".into()),
            }
        }
    }

    fn number(&mut self) -> Result<String, String> {
        let start = self.pos;
        if self.peek() == Some('-') {
            self.bump();
        }
        match self.peek() {
            Some('0') => {
                self.bump();
            }
            Some(c) if c.is_ascii_digit() => {
                while matches!(self.peek(), Some(d) if d.is_ascii_digit()) {
                    self.bump();
                }
            }
            _ => return Err("invalid number".into()),
        }
        if self.peek() == Some('.') {
            self.bump();
            if !matches!(self.peek(), Some(d) if d.is_ascii_digit()) {
                return Err("invalid number fraction".into());
            }
            while matches!(self.peek(), Some(d) if d.is_ascii_digit()) {
                self.bump();
            }
        }
        if matches!(self.peek(), Some('e' | 'E')) {
            self.bump();
            if matches!(self.peek(), Some('+' | '-')) {
                self.bump();
            }
            if !matches!(self.peek(), Some(d) if d.is_ascii_digit()) {
                return Err("invalid number exponent".into());
            }
            while matches!(self.peek(), Some(d) if d.is_ascii_digit()) {
                self.bump();
            }
        }
        let lexeme: String = self.chars[start..self.pos].iter().collect();
        let n: f64 = lexeme.parse().map_err(|_| "invalid number".to_string())?;
        if !n.is_finite() {
            return Err("number is not finite".into());
        }
        validate_num_lexeme(&lexeme)?;
        Ok(lexeme)
    }
}

fn validate_num_lexeme(s: &str) -> Result<(), String> {
    let body = s.strip_prefix('-').unwrap_or(s);
    let int_part = body.split(['.', 'e', 'E']).next().unwrap_or(body);
    if int_part.len() > 1 && int_part.starts_with('0') {
        return Err("leading zero in number".into());
    }
    Ok(())
}

/// 序列化为 JSON 文本；所有字符串、对象 key 均经 [`json_escape`] 转义。
fn to_json(v: &Json) -> String {
    match v {
        Json::Null => "null".to_string(),
        Json::Bool(b) => b.to_string(),
        Json::Num(s) => s.clone(),
        Json::Str(s) => {
            let s = json_escape(s);
            format!("\"{s}\"")
        }
        Json::Arr(items) => {
            let body = items.iter().map(to_json).collect::<Vec<String>>().join(",");
            format!("[{body}]")
        }
        Json::Obj(pairs) => {
            let parts: Vec<String> = pairs
                .iter()
                .map(|(k, val)| {
                    let k = json_escape(k);
                    let val = to_json(val);
                    format!("\"{k}\":{val}")
                })
                .collect();
            let body = parts.join(",");
            format!("{{{body}}}")
        }
    }
}

fn jnum<T: ToString>(n: T) -> Json {
    Json::Num(n.to_string())
}

// ============================================================================
// 二、统一响应包装 / 分派
// ============================================================================

fn ok_data(op: &str, data: &str) -> String {
    let op = json_escape(op);
    format!("{{\"ok\":true,\"op\":\"{op}\",\"data\":{data}}}")
}

fn fail(op: &str, err: &str) -> String {
    let op = json_escape(op);
    let err = json_escape(err);
    format!("{{\"ok\":false,\"op\":\"{op}\",\"error\":\"{err}\"}}")
}

/// 统一分派入口。`None` = 非本模块 op；其余一律返回 Some(完整响应 JSON)，永不 panic。
pub fn dispatch(op: &str, payload: &str) -> Option<String> {
    if !OPS.contains(&op) {
        return None;
    }
    if payload.len() > MAX_PAYLOAD_BYTES {
        return Some(fail(op, "payload too large"));
    }
    let parsed = match parse_json(payload) {
        Ok(v) => v,
        Err(e) => return Some(fail(op, &e)),
    };
    // 三个 op 都以「带字段的 JSON 对象」为输入；顶层标量/数组/null 一律 ok:false。
    if !matches!(parsed, Json::Obj(_)) {
        return Some(fail(op, "payload must be a JSON object"));
    }
    let computed: Result<Json, String> = match op {
        "code.diff.lines" => op_lines(&parsed),
        "code.diff.stat" => op_stat(&parsed),
        "code.patch.apply" => op_patch_apply(&parsed),
        _ => return None,
    };
    Some(match computed {
        Ok(data) => ok_data(op, &to_json(&data)),
        Err(e) => fail(op, &e),
    })
}

// ============================================================================
// 三、行级 LCS diff
// ============================================================================

/// 一个 diff op；`kind` ∈ {"equal","insert","delete"}，`text` 为单行文本。
struct Op {
    kind: &'static str,
    text: String,
}

struct Diff {
    ops: Vec<Op>,
    added: usize,
    removed: usize,
    unchanged: usize,
    lines_a: usize,
    lines_b: usize,
}

/// 标准行列 DP 的 LCS，回溯出 equal/insert/delete op 序列（前序，确定性）。
/// 调用方已保证 `a.len()`、`b.len()` <= [`MAX_LINES`]。
fn lcs_ops(a: &[&str], b: &[&str]) -> Vec<Op> {
    let n = a.len();
    let m = b.len();
    let w = m + 1;
    // dp[i][j] = LCS(a[..i], b[..j])，扁平存储，u32 足够（长度 <= 2000）。
    let mut dp = vec![0u32; (n + 1) * w];
    for (i, &ai) in a.iter().enumerate() {
        let row = (i + 1) * w;
        let prev = i * w;
        for (j, &bj) in b.iter().enumerate() {
            let j1 = j + 1;
            dp[row + j1] = if ai == bj {
                dp[prev + j1 - 1] + 1
            } else {
                dp[prev + j1].max(dp[row + j1 - 1])
            };
        }
    }
    // 从 (n, m) 回溯；b[j-1] 被 insert / equal 消费，a[i-1] 被 delete / equal 消费。
    let mut ops: Vec<Op> = Vec::new();
    let (mut i, mut j) = (n, m);
    while i > 0 || j > 0 {
        if i > 0 && j > 0 && a[i - 1] == b[j - 1] {
            ops.push(Op { kind: "equal", text: a[i - 1].to_string() });
            i -= 1;
            j -= 1;
        } else if j > 0 && (i == 0 || dp[i * w + (j - 1)] >= dp[(i - 1) * w + j]) {
            ops.push(Op { kind: "insert", text: b[j - 1].to_string() });
            j -= 1;
        } else {
            ops.push(Op { kind: "delete", text: a[i - 1].to_string() });
            i -= 1;
        }
    }
    ops.reverse();
    ops
}

fn compute_diff(a: &str, b: &str) -> Result<Diff, String> {
    // 按 \n 切行，保留末尾空行（str::split 语义，空文本为 1 个空行）。
    let al: Vec<&str> = a.split('\n').collect();
    let bl: Vec<&str> = b.split('\n').collect();
    if al.len() > MAX_LINES || bl.len() > MAX_LINES {
        let max = MAX_LINES;
        return Err(format!("input exceeds max {max} lines"));
    }
    let ops = lcs_ops(&al, &bl);
    let added = ops.iter().filter(|o| o.kind == "insert").count();
    let removed = ops.iter().filter(|o| o.kind == "delete").count();
    let unchanged = ops.iter().filter(|o| o.kind == "equal").count();
    Ok(Diff {
        ops,
        added,
        removed,
        unchanged,
        lines_a: al.len(),
        lines_b: bl.len(),
    })
}

// ============================================================================
// 四、ops / hunks 序列化
// ============================================================================

fn op_to_json(op: &Op) -> Json {
    Json::Obj(vec![
        ("kind".to_string(), Json::Str(op.kind.to_string())),
        ("text".to_string(), Json::Str(op.text.clone())),
    ])
}

fn ops_to_json(ops: &[Op]) -> Json {
    Json::Arr(ops.iter().map(op_to_json).collect())
}

/// 读取可选 `context`：缺失/非数字回退默认 3，数字钳制到 `[0, MAX_CONTEXT]`。
fn context_of(p: &Json) -> usize {
    p.get("context")
        .and_then(Json::as_i64)
        .map(|n| n.clamp(0, MAX_CONTEXT) as usize)
        .unwrap_or(DEFAULT_CONTEXT)
}

/// 按 `context` 合并连续变更段，生成 hunks 的 JSON 数组。
fn build_hunks(ops: &[Op], context: usize) -> Json {
    // 每个 op 起始处的 1-based a/b 行号（insert 不消耗 a 行、delete 不消耗 b 行）。
    let mut pos_a = Vec::with_capacity(ops.len());
    let mut pos_b = Vec::with_capacity(ops.len());
    let (mut pa, mut pb) = (1usize, 1usize);
    for op in ops {
        pos_a.push(pa);
        pos_b.push(pb);
        match op.kind {
            "equal" => {
                pa += 1;
                pb += 1;
            }
            "insert" => pb += 1,
            _ => pa += 1,
        }
    }

    let change_idx: Vec<usize> = ops
        .iter()
        .enumerate()
        .filter(|(_, o)| o.kind != "equal")
        .map(|(idx, _)| idx)
        .collect();
    if change_idx.is_empty() {
        return Json::Arr(Vec::new());
    }

    // 相邻变更段间隔的 equal 行数 <= 2*context 则并入同一 hunk。
    let threshold = 2 * context;
    let mut groups: Vec<(usize, usize)> = Vec::new();
    let mut first = change_idx[0];
    let mut last = change_idx[0];
    let mut prev = change_idx[0];
    for &c in change_idx.iter().skip(1) {
        let gap = c - prev - 1;
        if gap <= threshold {
            last = c;
        } else {
            groups.push((first, last));
            first = c;
            last = c;
        }
        prev = c;
    }
    groups.push((first, last));

    let hunks: Vec<Json> = groups
        .iter()
        .map(|&(f, l)| {
            let e = (l + context + 1).min(ops.len());
            let s = f.saturating_sub(context).min(e);
            Json::Obj(vec![
                ("a_start".to_string(), jnum(pos_a[s])),
                ("b_start".to_string(), jnum(pos_b[s])),
                ("ops".to_string(), ops_to_json(&ops[s..e])),
            ])
        })
        .collect();
    Json::Arr(hunks)
}

// ============================================================================
// 五、三个 op
// ============================================================================

fn op_lines(p: &Json) -> Result<Json, String> {
    let a = p
        .get("a")
        .and_then(Json::as_str)
        .ok_or("missing/invalid 'a' (expected string)")?;
    let b = p
        .get("b")
        .and_then(Json::as_str)
        .ok_or("missing/invalid 'b' (expected string)")?;
    let context = context_of(p);
    let d = compute_diff(a, b)?;
    Ok(Json::Obj(vec![
        ("ops".to_string(), ops_to_json(&d.ops)),
        ("hunks".to_string(), build_hunks(&d.ops, context)),
        ("added".to_string(), jnum(d.added)),
        ("removed".to_string(), jnum(d.removed)),
        ("unchanged".to_string(), jnum(d.unchanged)),
        ("lines_a".to_string(), jnum(d.lines_a)),
        ("lines_b".to_string(), jnum(d.lines_b)),
        ("context".to_string(), jnum(context)),
    ]))
}

fn op_stat(p: &Json) -> Result<Json, String> {
    let a = p
        .get("a")
        .and_then(Json::as_str)
        .ok_or("missing/invalid 'a' (expected string)")?;
    let b = p
        .get("b")
        .and_then(Json::as_str)
        .ok_or("missing/invalid 'b' (expected string)")?;
    let d = compute_diff(a, b)?;
    Ok(Json::Obj(vec![
        ("added".to_string(), jnum(d.added)),
        ("removed".to_string(), jnum(d.removed)),
        ("unchanged".to_string(), jnum(d.unchanged)),
        ("lines_a".to_string(), jnum(d.lines_a)),
        ("lines_b".to_string(), jnum(d.lines_b)),
    ]))
}

fn op_patch_apply(p: &Json) -> Result<Json, String> {
    let ops = p
        .get("ops")
        .and_then(Json::as_arr)
        .ok_or("missing/invalid 'ops' (expected array)")?;
    let mut parts: Vec<String> = Vec::new();
    for item in ops {
        let kind = item
            .get("kind")
            .and_then(Json::as_str)
            .ok_or("missing/invalid 'kind' (expected string)")?;
        let text = item
            .get("text")
            .and_then(Json::as_str)
            .ok_or("missing/invalid 'text' (expected string)")?;
        match kind {
            "equal" | "insert" => parts.push(text.to_string()),
            "delete" => {} // 跳过：不写入 text，也不计入 applied
            _ => return Err(format!("unknown kind '{kind}'")),
        }
    }
    let text = parts.join("\n");
    let applied = parts.len();
    Ok(Json::Obj(vec![
        ("text".to_string(), Json::Str(text)),
        ("applied".to_string(), jnum(applied)),
    ]))
}

// ============================================================================
// 六、单测
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    /// 组装 a/b payload（用 json_escape 生成合法 JSON 字符串）。
    fn ab(a: &str, b: &str, context: Option<i64>) -> String {
        let a = crate::text::json_escape(a);
        let b = crate::text::json_escape(b);
        match context {
            Some(c) => format!("{{\"a\":\"{a}\",\"b\":\"{b}\",\"context\":{c}}}"),
            None => format!("{{\"a\":\"{a}\",\"b\":\"{b}\"}}"),
        }
    }

    fn call(op: &str, payload: &str) -> String {
        dispatch(op, payload).unwrap_or_else(|| panic!("op {op} unexpectedly returned None"))
    }

    /// 断言 ok:true 并返回 data 对象（同时验证响应是可解析的合法 JSON）。
    fn data(op: &str, payload: &str) -> Json {
        let resp = call(op, payload);
        let root = parse_json(&resp).unwrap_or_else(|e| panic!("response not JSON: {e}: {resp}"));
        assert_eq!(root.get("ok").cloned(), Some(Json::Bool(true)), "resp={resp}");
        root.get("data").cloned().expect("response has data")
    }

    /// 断言 ok:false 且含 error 字段。
    fn assert_err(op: &str, payload: &str) {
        let resp = call(op, payload);
        let root = parse_json(&resp).unwrap_or_else(|e| panic!("response not JSON: {e}: {resp}"));
        assert_eq!(root.get("ok").cloned(), Some(Json::Bool(false)), "resp={resp}");
        assert!(root.get("error").is_some(), "resp={resp}");
    }

    fn field<'a>(v: &'a Json, key: &str) -> &'a Json {
        v.get(key).unwrap_or_else(|| panic!("missing field {key}"))
    }
    fn sval(v: &Json, key: &str) -> String {
        field(v, key).as_str().expect("string").to_string()
    }
    fn ival(v: &Json, key: &str) -> i64 {
        field(v, key).as_i64().expect("number")
    }
    fn arr<'a>(v: &'a Json, key: &str) -> &'a [Json] {
        field(v, key).as_arr().expect("array")
    }
    fn op_pairs(d: &Json) -> Vec<(String, String)> {
        arr(d, "ops")
            .iter()
            .map(|o| (sval(o, "kind"), sval(o, "text")))
            .collect()
    }

    /// lines 输出的 ops → patch.apply → data.text 必须等于 b（闭环）。
    fn roundtrip(a: &str, b: &str) {
        let d = data("code.diff.lines", &ab(a, b, None));
        let ops_json = to_json(field(&d, "ops"));
        let payload = format!("{{\"ops\":{ops_json}}}");
        let pd = data("code.patch.apply", &payload);
        assert_eq!(sval(&pd, "text"), b, "roundtrip a={a:?} b={b:?}");
    }

    // ---- 1. OPS / dispatch 基础 -------------------------------------------
    #[test]
    fn ops_array_exact_content() {
        assert_eq!(
            OPS,
            &["code.diff.lines", "code.diff.stat", "code.patch.apply"]
        );
        assert_eq!(OPS.len(), 3);
    }

    #[test]
    fn unknown_op_returns_none() {
        assert!(dispatch("nope", "{}").is_none());
        assert!(dispatch("", "{}").is_none());
        assert!(dispatch("code.diff.lines.extra", "{}").is_none());
        assert!(dispatch("a11y.tree.flatten", "{}").is_none());
    }

    #[test]
    fn known_ops_return_some_and_valid_json() {
        for &op in OPS {
            let resp = call(op, "{}");
            let root = parse_json(&resp).unwrap_or_else(|e| panic!("{op}: {e}: {resp}"));
            assert_eq!(sval(&root, "op"), op);
            assert!(root.get("ok").is_some(), "{op}");
        }
    }

    #[test]
    fn non_object_top_level_all_fail() {
        for p in ["[]", "null", "123", "\"x\"", "true"] {
            for &op in OPS {
                assert_err(op, p);
            }
        }
    }

    #[test]
    fn invalid_json_all_fail() {
        for p in ["not json at all", "{", "{\"a\":}", ""] {
            assert_err("code.diff.lines", p);
            assert_err("code.diff.stat", p);
            assert_err("code.patch.apply", p);
        }
    }

    #[test]
    fn oversized_payload_rejected() {
        let big = "x".repeat(MAX_PAYLOAD_BYTES + 1);
        for &op in OPS {
            assert_err(op, &big);
        }
    }

    #[test]
    fn all_ops_never_panic_on_garbage() {
        for &op in OPS {
            for p in [
                "",
                "{}",
                "null",
                "123",
                "\"x\"",
                "[]",
                "{\"ops\":[1,null,\"x\"]}",
                "{\"a\":1e999}",
            ] {
                let r = dispatch(op, p);
                assert!(r.is_some(), "op={op} p={p}");
                let s = r.unwrap();
                assert!(parse_json(&s).is_ok(), "op={op} p={p} resp={s}");
            }
        }
    }

    #[test]
    fn success_responses_carry_op_and_ok() {
        let samples: &[(&str, &str)] = &[
            ("code.diff.lines", "{\"a\":\"x\",\"b\":\"y\"}"),
            ("code.diff.stat", "{\"a\":\"x\",\"b\":\"y\"}"),
            (
                "code.patch.apply",
                "{\"ops\":[{\"kind\":\"equal\",\"text\":\"x\"}]}",
            ),
        ];
        for (op, p) in samples {
            let resp = call(op, p);
            let root = parse_json(&resp).unwrap_or_else(|e| panic!("{op}: {e}: {resp}"));
            assert_eq!(root.get("ok").cloned(), Some(Json::Bool(true)), "{op}");
            assert_eq!(sval(&root, "op"), *op);
            assert!(root.get("data").is_some(), "{op}");
            assert!(root.get("error").is_none(), "{op}");
        }
    }

    // ---- 2. LCS 正确性 ----------------------------------------------------
    #[test]
    fn lcs_basic_kinds_and_counts() {
        let d = data("code.diff.lines", &ab("a\nb\nc", "a\nX\nc", None));
        assert_eq!(ival(&d, "added"), 1);
        assert_eq!(ival(&d, "removed"), 1);
        assert_eq!(ival(&d, "unchanged"), 2);
        assert_eq!(ival(&d, "lines_a"), 3);
        assert_eq!(ival(&d, "lines_b"), 3);
        assert_eq!(ival(&d, "context"), 3);
    }

    #[test]
    fn lcs_texts_sequence() {
        let d = data("code.diff.lines", &ab("a\nb\nc", "a\nX\nc", None));
        let pairs = op_pairs(&d);
        let kinds: Vec<&str> = pairs.iter().map(|(k, _)| k.as_str()).collect();
        let texts: Vec<&str> = pairs.iter().map(|(_, t)| t.as_str()).collect();
        assert_eq!(kinds, vec!["equal", "delete", "insert", "equal"]);
        assert_eq!(texts, vec!["a", "b", "X", "c"]);
    }

    #[test]
    fn lcs_counts_identities_hold() {
        for (a, b) in [
            ("a\nb\nc", "a\nX\nc"),
            ("", ""),
            ("x\ny", ""),
            ("", "x\ny"),
            ("1\n2\n3\n4", "1\n3\n5"),
        ] {
            let d = data("code.diff.lines", &ab(a, b, None));
            let (ad, rm, un, la, lb) = (
                ival(&d, "added"),
                ival(&d, "removed"),
                ival(&d, "unchanged"),
                ival(&d, "lines_a"),
                ival(&d, "lines_b"),
            );
            assert_eq!(un + ad, lb, "a={a:?} b={b:?}");
            assert_eq!(un + rm, la, "a={a:?} b={b:?}");
        }
    }

    #[test]
    fn lcs_reorder_case() {
        let d = data("code.diff.lines", &ab("A\nB\nC", "C\nB\nA", None));
        assert_eq!(ival(&d, "unchanged"), 1);
        assert_eq!(ival(&d, "added"), 2);
        assert_eq!(ival(&d, "removed"), 2);
        assert_eq!(ival(&d, "lines_a"), 3);
        assert_eq!(ival(&d, "lines_b"), 3);
    }

    // ---- 3. 空输入 / 无变更 / 全删全增 ------------------------------------
    #[test]
    fn empty_text_is_one_empty_line() {
        let d = data("code.diff.lines", &ab("", "", None));
        assert_eq!(ival(&d, "lines_a"), 1);
        assert_eq!(ival(&d, "lines_b"), 1);
        assert_eq!(ival(&d, "unchanged"), 1);
        assert_eq!(ival(&d, "added"), 0);
        assert_eq!(ival(&d, "removed"), 0);
        assert_eq!(arr(&d, "ops").len(), 1);
        assert_eq!(op_pairs(&d)[0], ("equal".to_string(), "".to_string()));
    }

    #[test]
    fn no_change_produces_empty_hunks_and_full_ops() {
        let d = data("code.diff.lines", &ab("x\ny\nz", "x\ny\nz", None));
        assert_eq!(ival(&d, "added"), 0);
        assert_eq!(ival(&d, "removed"), 0);
        assert_eq!(ival(&d, "unchanged"), 3);
        assert_eq!(ival(&d, "lines_a"), 3);
        assert_eq!(ival(&d, "lines_b"), 3);
        assert!(arr(&d, "hunks").is_empty());
        assert_eq!(arr(&d, "ops").len(), 3); // ops 仍完整
        assert!(op_pairs(&d).iter().all(|(k, _)| k == "equal"));
    }

    #[test]
    fn all_deleted() {
        let d = data("code.diff.lines", &ab("x\ny", "", None));
        assert_eq!(ival(&d, "lines_a"), 2);
        assert_eq!(ival(&d, "lines_b"), 1);
        assert_eq!(ival(&d, "added"), 1);
        assert_eq!(ival(&d, "removed"), 2);
        assert_eq!(ival(&d, "unchanged"), 0);
    }

    #[test]
    fn all_inserted() {
        let d = data("code.diff.lines", &ab("", "x\ny", None));
        assert_eq!(ival(&d, "lines_a"), 1);
        assert_eq!(ival(&d, "lines_b"), 2);
        assert_eq!(ival(&d, "added"), 2);
        assert_eq!(ival(&d, "removed"), 1);
        assert_eq!(ival(&d, "unchanged"), 0);
    }

    // ---- 4. hunks 合并 / context 边界 -------------------------------------
    /// 两个变更段之间恰好 6 行 equal 上下文。
    fn two_changes() -> (String, String) {
        let a = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10"].join("\n");
        let b = ["1", "TWO", "3", "4", "5", "6", "7", "8", "NINE", "10"].join("\n");
        (a, b)
    }

    #[test]
    fn hunk_structure_two_change_groups() {
        let (a, b) = two_changes();
        let d = data("code.diff.lines", &ab(&a, &b, Some(0)));
        let pairs = op_pairs(&d);
        let changes = pairs.iter().filter(|(k, _)| k != "equal").count();
        let equals = pairs.iter().filter(|(k, _)| k == "equal").count();
        assert_eq!(changes, 4, "pairs={pairs:?}"); // 2 delete + 2 insert
        assert_eq!(equals, 8);
    }

    #[test]
    fn hunk_merge_with_large_context() {
        let (a, b) = two_changes();
        // gap(6) <= 2*context(6) → 合并为 1 个 hunk
        let d = data("code.diff.lines", &ab(&a, &b, Some(3)));
        assert_eq!(arr(&d, "hunks").len(), 1);
    }

    #[test]
    fn hunk_split_with_small_context() {
        let (a, b) = two_changes();
        // gap(6) > 2*context(4) → 拆成 2 个 hunk
        let d = data("code.diff.lines", &ab(&a, &b, Some(2)));
        assert_eq!(arr(&d, "hunks").len(), 2);
    }

    #[test]
    fn hunk_context_zero() {
        let (a, b) = two_changes();
        let d = data("code.diff.lines", &ab(&a, &b, Some(0)));
        assert_eq!(ival(&d, "context"), 0);
        assert_eq!(arr(&d, "hunks").len(), 2);
        // context=0：hunk 只含变更 op，不含 equal 上下文
        for h in arr(&d, "hunks") {
            for (k, _) in op_pairs(h) {
                assert_ne!(k, "equal");
            }
        }
    }

    #[test]
    fn hunk_context_boundary_gap_equals_2ctx_merges() {
        let (a, b) = two_changes();
        // gap=6 == 2*3 → 合并；gap=6 > 2*2 → 拆分（边界两侧）
        assert_eq!(arr(&data("code.diff.lines", &ab(&a, &b, Some(3))), "hunks").len(), 1);
        assert_eq!(arr(&data("code.diff.lines", &ab(&a, &b, Some(2))), "hunks").len(), 2);
    }

    #[test]
    fn hunks_have_start_and_ops_fields() {
        let (a, b) = two_changes();
        let d = data("code.diff.lines", &ab(&a, &b, Some(3)));
        let hunks = arr(&d, "hunks");
        assert!(!hunks.is_empty());
        let h0 = &hunks[0];
        assert!(ival(h0, "a_start") >= 1);
        assert!(ival(h0, "b_start") >= 1);
        assert!(!arr(h0, "ops").is_empty());
        // 首个 hunk 从最前的 op 开始 → a_start/b_start = 1
        assert_eq!(ival(h0, "a_start"), 1);
        assert_eq!(ival(h0, "b_start"), 1);
    }

    #[test]
    fn context_default_is_three() {
        let d = data("code.diff.lines", &ab("a", "b", None));
        assert_eq!(ival(&d, "context"), 3);
    }

    #[test]
    fn context_echo_and_clamp() {
        assert_eq!(ival(&data("code.diff.lines", &ab("a", "b", Some(5))), "context"), 5);
        assert_eq!(ival(&data("code.diff.lines", &ab("a", "b", Some(-3))), "context"), 0);
        assert_eq!(
            ival(&data("code.diff.lines", &ab("a", "b", Some(999_999))), "context"),
            MAX_CONTEXT
        );
    }

    #[test]
    fn context_non_numeric_falls_back_to_default() {
        let d = data("code.diff.lines", "{\"a\":\"x\",\"b\":\"y\",\"context\":\"oops\"}");
        assert_eq!(ival(&d, "context"), 3);
    }

    // ---- 5. 2000 行上限 ---------------------------------------------------
    #[test]
    fn max_lines_boundary_2000_ok() {
        let a = (0..MAX_LINES).map(|_| "x").collect::<Vec<_>>().join("\n");
        let d = data("code.diff.lines", &ab(&a, "one", None));
        assert_eq!(ival(&d, "lines_a"), MAX_LINES as i64);
    }

    #[test]
    fn max_lines_2001_rejected_lines() {
        let a = (0..MAX_LINES + 1).map(|_| "x").collect::<Vec<_>>().join("\n");
        assert_err("code.diff.lines", &ab(&a, "one", None));
    }

    #[test]
    fn max_lines_2001_rejected_stat() {
        let a = (0..MAX_LINES + 1).map(|_| "x").collect::<Vec<_>>().join("\n");
        assert_err("code.diff.stat", &ab(&a, "one", None));
    }

    // ---- 6. code.diff.stat -------------------------------------------------
    #[test]
    fn stat_matches_lines_counts() {
        let d_lines = data("code.diff.lines", &ab("a\nb\nc", "a\nX\nc", None));
        let d_stat = data("code.diff.stat", &ab("a\nb\nc", "a\nX\nc", None));
        for k in ["added", "removed", "unchanged", "lines_a", "lines_b"] {
            assert_eq!(ival(&d_lines, k), ival(&d_stat, k), "field {k}");
        }
    }

    #[test]
    fn stat_has_only_five_fields() {
        let d = data("code.diff.stat", &ab("a\nb", "a\nX", None));
        assert!(d.get("context").is_none());
        assert!(d.get("ops").is_none());
        assert!(d.get("hunks").is_none());
        assert_eq!(ival(&d, "added"), 1);
        assert_eq!(ival(&d, "removed"), 1);
        assert_eq!(ival(&d, "unchanged"), 1);
        assert_eq!(ival(&d, "lines_a"), 2);
        assert_eq!(ival(&d, "lines_b"), 2);
    }

    #[test]
    fn stat_empty() {
        let d = data("code.diff.stat", &ab("", "", None));
        assert_eq!(ival(&d, "added"), 0);
        assert_eq!(ival(&d, "removed"), 0);
        assert_eq!(ival(&d, "unchanged"), 1);
        assert_eq!(ival(&d, "lines_a"), 1);
        assert_eq!(ival(&d, "lines_b"), 1);
    }

    // ---- 7. 缺字段 / 非法字段 ---------------------------------------------
    #[test]
    fn missing_a_or_b_fails() {
        assert_err("code.diff.lines", "{}");
        assert_err("code.diff.lines", "{\"a\":\"x\"}");
        assert_err("code.diff.lines", "{\"b\":\"x\"}");
        assert_err("code.diff.stat", "{}");
        assert_err("code.diff.lines", "{\"a\":1,\"b\":\"x\"}");
    }

    // ---- 8. code.patch.apply ----------------------------------------------
    #[test]
    fn patch_applied_definition() {
        // 纯 equal/insert：applied = 写入的 op 数
        let d = data(
            "code.patch.apply",
            "{\"ops\":[{\"kind\":\"equal\",\"text\":\"a\"},{\"kind\":\"insert\",\"text\":\"b\"}]}",
        );
        assert_eq!(sval(&d, "text"), "a\nb");
        assert_eq!(ival(&d, "applied"), 2);
        // 含 delete：delete 跳过、不写入也不计入
        let d = data(
            "code.patch.apply",
            "{\"ops\":[{\"kind\":\"equal\",\"text\":\"a\"},{\"kind\":\"delete\",\"text\":\"x\"},{\"kind\":\"equal\",\"text\":\"b\"}]}",
        );
        assert_eq!(sval(&d, "text"), "a\nb");
        assert_eq!(ival(&d, "applied"), 2);
    }

    #[test]
    fn patch_delete_skipped() {
        let d = data(
            "code.patch.apply",
            "{\"ops\":[{\"kind\":\"equal\",\"text\":\"a\"},{\"kind\":\"delete\",\"text\":\"SECRET\"},{\"kind\":\"insert\",\"text\":\"c\"},{\"kind\":\"equal\",\"text\":\"d\"}]}",
        );
        assert_eq!(sval(&d, "text"), "a\nc\nd");
        assert!(!sval(&d, "text").contains("SECRET"));
        assert_eq!(ival(&d, "applied"), 3);
    }

    #[test]
    fn patch_empty_ops() {
        let d = data("code.patch.apply", "{\"ops\":[]}");
        assert_eq!(sval(&d, "text"), "");
        assert_eq!(ival(&d, "applied"), 0);
    }

    #[test]
    fn patch_unknown_kind_fails() {
        assert_err("code.patch.apply", "{\"ops\":[{\"kind\":\"modify\",\"text\":\"x\"}]}");
        assert_err("code.patch.apply", "{\"ops\":[{\"kind\":\"Equal\",\"text\":\"x\"}]}");
    }

    #[test]
    fn patch_missing_text_fails() {
        assert_err("code.patch.apply", "{\"ops\":[{\"kind\":\"equal\"}]}");
    }

    #[test]
    fn patch_missing_kind_fails() {
        assert_err("code.patch.apply", "{\"ops\":[{\"text\":\"x\"}]}");
    }

    #[test]
    fn patch_ops_not_array_fails() {
        assert_err("code.patch.apply", "{}");
        assert_err("code.patch.apply", "{\"ops\":\"x\"}");
        assert_err("code.patch.apply", "{\"ops\":null}");
    }

    #[test]
    fn patch_ops_element_not_object_fails() {
        assert_err("code.patch.apply", "{\"ops\":[1]}");
        assert_err("code.patch.apply", "{\"ops\":[\"x\"]}");
        assert_err("code.patch.apply", "{\"ops\":[null]}");
    }

    // ---- 9. patch 闭环（lines 输出 ops → apply → b）-----------------------
    #[test]
    fn patch_roundtrip_lcs_case() {
        roundtrip("a\nb\nc", "a\nX\nc");
    }

    #[test]
    fn patch_roundtrip_empty() {
        roundtrip("", "");
    }

    #[test]
    fn patch_roundtrip_all_delete_insert() {
        roundtrip("x\ny", "");
        roundtrip("", "x\ny");
    }

    #[test]
    fn patch_roundtrip_no_change() {
        roundtrip("x\ny\nz", "x\ny\nz");
    }

    #[test]
    fn patch_roundtrip_unicode() {
        roundtrip("第一行\n第二行", "第一行\n第X行\n第三行");
    }

    #[test]
    fn patch_roundtrip_crlf() {
        roundtrip("a\r\nb\r\n", "a\r\nc\r\n");
    }

    #[test]
    fn patch_roundtrip_trailing_newline() {
        roundtrip("a\nb", "a\nb\n");
        roundtrip("a\nb\n", "a\nb");
    }

    #[test]
    fn patch_roundtrip_escapes() {
        roundtrip("say \"hi\"\npath\\to", "say \"hi\"\npath\\to\nnew\ttab");
    }

    // ---- 10. unicode / CRLF 文本 ------------------------------------------
    #[test]
    fn unicode_text_lines_and_stat() {
        let a = "中文\n第一行";
        let b = "中文\n第二行 世界";
        let d = data("code.diff.lines", &ab(a, b, None));
        assert_eq!(ival(&d, "added"), 1);
        assert_eq!(ival(&d, "removed"), 1);
        assert_eq!(ival(&d, "unchanged"), 1);
        assert_eq!(ival(&d, "lines_a"), 2);
        assert_eq!(ival(&d, "lines_b"), 2);
        assert!(op_pairs(&d).iter().any(|(_, t)| t.contains("世界")));
    }

    #[test]
    fn crlf_preserved_in_lines_ops() {
        let d = data("code.diff.lines", &ab("a\r\nb\r\n", "a\r\nc\r\n", None));
        // \r 属于行内容、原样保留
        assert!(op_pairs(&d).iter().any(|(_, t)| t.contains('\r')));
    }

    // ---- 11. 手写 JSON 解析器 / 序列化器自测 -------------------------------
    #[test]
    fn parser_unicode_and_escapes() {
        let v = parse_json("{\"s\":\"中文\\\"q\\n\",\"u\":\"\\uD83D\\uDE00\",\"n\":2,\"b\":true,\"z\":null,\"a\":[1,[],{}]}")
            .expect("parse");
        assert_eq!(sval(&v, "s"), "中文\"q\n");
        assert_eq!(sval(&v, "u"), "\u{1f600}");
        assert_eq!(ival(&v, "n"), 2);
        assert_eq!(v.get("b").cloned(), Some(Json::Bool(true)));
        assert_eq!(v.get("z").cloned(), Some(Json::Null));
        let out = to_json(&v);
        assert!(out.contains("中文"));
        assert_eq!(parse_json(&out).unwrap(), v); // 无损 roundtrip
    }

    #[test]
    fn parser_rejects_malformed() {
        assert!(parse_json("01").is_err());
        assert!(parse_json("1.").is_err());
        assert!(parse_json("{\"a\":}").is_err());
        assert!(parse_json("\"unterminated").is_err());
        assert!(parse_json("{\"a\":1} trailing").is_err());
        assert!(parse_json("\"\\x\"").is_err());
    }
}

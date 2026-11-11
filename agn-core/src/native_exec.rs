//! native_exec —— P1-16 PTY / P1-7 工作流 / P1-8 增量写 / P1-1 proot / P1-4 GGUF
//! 的「纯计算层」原语。
//!
//! 零外部 crate，仅依赖 std 与 `crate::text` 的 `json_escape` / `b64_decode` /
//! `b64_encode`。本模块**不接触任何系统能力**：真 PTY、proot 真跑、本地 GGUF 推理
//! 仍需真机 + 用户授权，这里只做 ANSI 清洗、行装配、DAG 拓扑、JSON 增量合并、
//! 静态命令串校验与 GGUF 头解析。`proot.cmd.check` 的 `would_execute` 恒为 `false`，
//! **绝不真执行**。
//!
//! ## dispatch 返回约定（供 `lib.rs` 接线，务必对齐 `native_ui`）
//! `dispatch(op, payload)` 返回的每个 `Some(String)` 都是**最终完整响应 JSON**，已自带
//! `ok` / `op` 字段：成功 `{"ok":true,"op":"<op>","data":{...}}`、失败
//! `{"ok":false,"op":"<op>","error":"..."}`。`lib.rs` 的 `agn_native_dispatch` 应把
//! 第一个 `Some` **原样透传**，不要再二次包装；仅当所有模块都返回 `None` 时才组装
//! `unknown native op`。`None` 表示该 op 不属于本模块。
//!
//! `dispatch` 永不 panic：payload 非合法 JSON / 字段缺失或类型错误 / 超长 / 超深，
//! 一律返回 `Some(ok:false)`。所有字符串输出（含对象 key）均经 [`json_escape`] 转义，
//! 保证 Dart `jsonDecode` 可解析。
//!
//! ## 各 op 的语义约定（契约未完全钉死处，在此明确定义）
//! * `pty.ansi.strip`：按**序列**处理 CSI（`ESC [` + 参数/中间字节 + `@`~`~` 末字节）、
//!   OSC（`ESC ]` … BEL(`0x07`) / ST(`ESC \`)）、单字符转义（`ESC` + 任意一字节）。
//!   `removed` = 被剥离的转义序列条数（含结尾不完整序列也算一条）；`\n \r \t` 等普通
//!   控制符**原样保留**交给下一层。`had_cursor_control` = 出现过「游标控制类」CSI
//!   （末字节 ∈ `A B C D E F G H d f s u`；SGR 颜色码 `m` 不计）；`had_osc` = 出现过
//!   OSC。结尾不完整转义（例如 `ESC [31`、`ESC`）安全吞掉、不 panic。
//! * `pty.line.feed`：从 `buffer`（上次残余行）续写 `chunk`。`\n` 结束并输出一行；
//!   `\r` **覆盖当前行**（清空后重写；若紧接 `\n` 则视为 CRLF 行结束符、不清空）；
//!   `\b` 退格删除行尾一字符。`lines` 为本次产出的完整行，`buffer` 为新的残余行，
//!   `complete` = 残余行为空（流正好处于行边界），`truncated` = 行数超过 `max_lines`
//!   被截断（缺省 1000，钳制到 `1..=100000`）。
//! * `workflow.dag.topo`：Kahn 分层算法，同层按节点输入顺序稳定；节点 id 去重（保留
//!   首次出现），引用未知端点的边忽略，自环留在 `cycle_nodes`。有环时 `has_cycle:true`、
//!   `order` 为已排序部分、`cycle_nodes` 列出未能输出的节点（环上或被环阻塞的节点）。
//! * `workflow.dag.validate`：`node_count`/`edge_count` 取 nodes/edges 数组原始长度；
//!   `errors[].code ∈ {empty_graph,duplicate_id,unknown_endpoint,self_loop,isolated_node}`，
//!   按 id/边输入顺序确定性收集，`valid` = 无错误。`isolated_node` 指无任何关联边的节点。
//! * `store.patch.merge`：`base`/`patch` 均为任意 JSON 值，必须存在。对象递归合并，
//!   数组/标量/`patch` 顶层非对象一律**直接替换**；`patch` 中键值为显式 `null` 表示
//!   **删除该键**。`changed_keys` 为变更键的点号路径（如 `a.b.c`），新增整棵子树只记录
//!   其顶层路径；顶层整体替换无键路径可记，返回空数组。`depth` = 合并结果的最大容器
//!   嵌套层数。`base`/`patch` 任一深度 `>32` 安全拒绝（返回 `ok:false`）——解析出的
//!   JSON 是树、天然无环，故无「循环」需处理，深度上限即防递归爆栈。数字以原始词素
//!   保真回写，任意 JSON 无损。
//! * `proot.cmd.check`：纯静态校验。`cmd` 为空/超长（>4096 字符）返回 `ok:false`。
//!   检测 shell 元字符注入（`; && | ` `$(` 重定向/换行）、危险 token（内置 +
//!   `deny_tokens`）、越界 root（`-r`/`--rootfs`/`-r=`/`--rootfs=` 显式指定的根，
//!   当 `allowed_roots` 非空且不在其中时判定越界；`allowed_roots` 为空则跳过该项）。
//!   `normalized` = 折叠空白后的命令串，`token_count` = 空白切分 token 数，
//!   `would_execute` 恒 `false`。`safe` = `reasons` 为空。
//! * `gguf.header.parse`：`b64` 非法或缺失 → `ok:false`（输入本身非法）；b64 合法
//!   但头非法 → `ok:true, data.valid:false`（业务结果，带 `reason`）。头按小端解析：
//!   magic(4B `"GGUF"`) + version(u32) + v1 的 tensor_count/kv_count(u32 each，固定头
//!   16B) 或 v2/v3 的(u64 each，固定头 24B)。`declared_header_bytes` = 该版本固定头
//!   字节数，`实际字节数` = 解码后的 `data.len()`，要求 `实际 >= declared`；version
//!   必须 ∈ {1,2,3}；`tensor_count`/`kv_count` 不得超过 [`MAX_GGUF_COUNT`]（计数字段
//!   合理性）。`magic` 回写实际 4 字节（有效时为 `"GGUF"`），`reason` 有效时为空串。

use crate::text::{b64_decode, json_escape};
use std::collections::{HashMap, HashSet};

/// 本模块注册的全部 op（顺序即 `agn_native_ops` 中的顺序）。
pub const OPS: &[&str] = &[
    "pty.ansi.strip",
    "pty.line.feed",
    "workflow.dag.topo",
    "workflow.dag.validate",
    "store.patch.merge",
    "proot.cmd.check",
    "gguf.header.parse",
];

// ---- 安全上限：防栈溢出 / 防超大输入，全部为业务常量，不依赖外部配置 ------------
const MAX_JSON_DEPTH: usize = 128; // JSON 解析器容器嵌套上限（防递归爆栈）
const MAX_MERGE_DEPTH: usize = 32; // store.patch.merge 深度上限，>32 安全拒绝
const MAX_PAYLOAD_BYTES: usize = 4_000_000; // payload 字节上限
const MAX_CMD_CHARS: usize = 4096; // proot 命令串长度上限
const DEFAULT_MAX_LINES: usize = 1000; // pty.line.feed 默认行数上限
const MAX_MAX_LINES: usize = 100_000; // pty.line.feed 行数上限钳制
const MAX_GGUF_COUNT: u64 = 10_000_000; // GGUF tensor_count / kv_count 合理性上限

const BUILTIN_DENY: &[&str] = &["rm -rf /", "mkfs", "dd if="];
const SHELL_METAS: &[(&str, &str)] = &[
    (";", "semicolon ';'"),
    ("&&", "logical-and '&&'"),
    ("|", "pipe '|'"),
    ("`", "backtick '`'"),
    ("$(", "command substitution '$('"),
    (">", "redirect"),
    ("<", "redirect"),
    ("\n", "newline"),
    ("\r", "carriage return"),
];

// ============================================================================
// 一、私有 JSON 解析 / 序列化（零外部 crate）
//    Num 保留原始词素字符串，序列化时原样回写，保证任意 JSON 数字无损、jsonDecode 可解析。
// ============================================================================

#[derive(Clone, Debug, PartialEq)]
enum Json {
    Null,
    Bool(bool),
    Num(String),
    Str(String),
    Arr(Vec<Json>),
    Obj(Vec<(String, Json)>), // 保留键的插入顺序；解析时同键去重（保留位置、更新值）
}

impl Json {
    fn get(&self, key: &str) -> Option<&Json> {
        match self {
            Json::Obj(pairs) => pairs.iter().find(|(k, _)| k.as_str() == key).map(|(_, v)| v),
            _ => None,
        }
    }
    fn as_str(&self) -> Option<&str> {
        match self {
            Json::Str(s) => Some(s),
            _ => None,
        }
    }
    fn as_arr(&self) -> Option<&Vec<Json>> {
        match self {
            Json::Arr(a) => Some(a),
            _ => None,
        }
    }
    fn as_i64(&self) -> Option<i64> {
        match self {
            Json::Num(s) => s.parse::<f64>().ok().map(|f| f as i64),
            _ => None,
        }
    }
}

/// 把一个 `&str` 解析为 [`Json`]；失败返回人类可读错误，永不 panic。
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
                    return Err(format!("unescaped control char U+{:04X}", c as u32));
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
        // 数值合法性：能被 f64 解析且有限；且整数部分无前导零（JSON 不允许）。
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
        Json::Str(s) => format!("\"{}\"", json_escape(s)),
        Json::Arr(items) => {
            let parts: Vec<String> = items.iter().map(to_json).collect();
            format!("[{}]", parts.join(","))
        }
        Json::Obj(pairs) => {
            let parts: Vec<String> = pairs
                .iter()
                .map(|(k, val)| format!("\"{}\":{}", json_escape(k), to_json(val)))
                .collect();
            format!("{{{}}}", parts.join(","))
        }
    }
}

fn jnum<T: ToString>(n: T) -> Json {
    Json::Num(n.to_string())
}

fn err_obj(code: &str, detail: &str) -> Json {
    Json::Obj(vec![
        ("code".into(), Json::Str(code.to_string())),
        ("detail".into(), Json::Str(detail.to_string())),
    ])
}

fn push_reason(out: &mut Vec<String>, r: String) {
    if !out.contains(&r) {
        out.push(r);
    }
}

// ============================================================================
// 二、统一响应包装
// ============================================================================

fn ok_data(op: &str, data: &str) -> String {
    format!("{{\"ok\":true,\"op\":\"{}\",\"data\":{data}}}", json_escape(op))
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
    // 全部 7 个 op 都以「带字段的 JSON 对象」为输入；顶层标量/数组/null 属于
    // 类型错误，按模块契约一律 ok:false，绝不把它们当成空输入伪造成功结果。
    if !matches!(parsed, Json::Obj(_)) {
        return Some(fail(op, "payload must be a JSON object"));
    }
    let computed: Result<Json, String> = match op {
        "pty.ansi.strip" => op_ansi_strip(&parsed),
        "pty.line.feed" => op_line_feed(&parsed),
        "workflow.dag.topo" => op_topo(&parsed),
        "workflow.dag.validate" => op_validate(&parsed),
        "store.patch.merge" => op_patch_merge(&parsed),
        "proot.cmd.check" => op_proot_check(&parsed),
        "gguf.header.parse" => op_gguf(&parsed),
        _ => return None,
    };
    Some(match computed {
        Ok(data) => ok_data(op, &to_json(&data)),
        Err(e) => fail(op, &e),
    })
}

// ============================================================================
// 三、pty.ansi.strip
// ============================================================================

/// CSI 末字节是否属于「游标控制」类（SGR 颜色码 `m` 不计）。
fn is_cursor_final(c: char) -> bool {
    matches!(c, 'A' | 'B' | 'C' | 'D' | 'E' | 'F' | 'G' | 'H' | 'd' | 'f' | 's' | 'u')
}

/// 返回 `(plain, removed, had_cursor_control, had_osc)`。按字符迭代，ESC 结构字节均为
/// ASCII，UTF-8 多字节字符不会误判；结尾不完整转义安全吞掉、不 panic、不越界。
fn ansi_strip(text: &str) -> (String, usize, bool, bool) {
    let chars: Vec<char> = text.chars().collect();
    let n = chars.len();
    let mut plain = String::with_capacity(n);
    let mut removed = 0usize;
    let mut had_cursor = false;
    let mut had_osc = false;
    let mut i = 0usize;
    while i < n {
        if chars[i] != '\x1b' {
            plain.push(chars[i]);
            i += 1;
            continue;
        }
        // ESC
        if i + 1 >= n {
            removed += 1; // 结尾孤立 ESC
            break;
        }
        match chars[i + 1] {
            '[' => {
                // CSI：ESC [ + 参数/中间字节(0x20..=0x3f) + 末字节(0x40..=0x7e)
                let mut j = i + 2;
                let mut final_byte = None;
                while j < n {
                    let u = chars[j] as u32;
                    if (0x40..=0x7e).contains(&u) {
                        final_byte = Some(chars[j]);
                        j += 1;
                        break;
                    }
                    if (0x20..=0x3f).contains(&u) {
                        j += 1;
                    } else {
                        break; // 意外字节：留待下一轮正常处理，避免吞掉正常文本
                    }
                }
                removed += 1;
                if let Some(fb) = final_byte {
                    if is_cursor_final(fb) {
                        had_cursor = true;
                    }
                }
                i = j;
            }
            ']' => {
                // OSC：ESC ] … BEL(0x07) 或 ST(ESC \)；未终止则吞到结尾
                had_osc = true;
                removed += 1;
                let mut j = i + 2;
                let mut end = n;
                while j < n {
                    if chars[j] == '\x07' {
                        end = j + 1;
                        break;
                    }
                    if chars[j] == '\x1b' && j + 1 < n && chars[j + 1] == '\\' {
                        end = j + 2;
                        break;
                    }
                    j += 1;
                }
                i = end;
            }
            _ => {
                // 单字符转义：ESC + 一字节
                removed += 1;
                i += 2;
            }
        }
    }
    (plain, removed, had_cursor, had_osc)
}

fn op_ansi_strip(p: &Json) -> Result<Json, String> {
    let text = p.get("text").and_then(Json::as_str).ok_or("missing/invalid 'text' (expected string)")?;
    let (plain, removed, had_cursor, had_osc) = ansi_strip(text);
    Ok(Json::Obj(vec![
        ("plain".into(), Json::Str(plain)),
        ("removed".into(), jnum(removed)),
        ("had_cursor_control".into(), Json::Bool(had_cursor)),
        ("had_osc".into(), Json::Bool(had_osc)),
    ]))
}

// ============================================================================
// 四、pty.line.feed
// ============================================================================

fn line_feed(chunk: &str, buffer: &str, max_lines: usize) -> (Vec<String>, String, bool) {
    let chars: Vec<char> = chunk.chars().collect();
    let mut line = buffer.to_string();
    let mut lines: Vec<String> = Vec::new();
    let mut i = 0usize;
    while i < chars.len() {
        match chars[i] {
            '\r' => {
                // CRLF：视为行结束符，不清空；否则 \r 覆盖（清空）当前行
                if chars.get(i + 1) != Some(&'\n') {
                    line.clear();
                }
                i += 1;
            }
            '\n' => {
                lines.push(std::mem::take(&mut line));
                i += 1;
            }
            '\x08' => {
                line.pop(); // 退格
                i += 1;
            }
            c => {
                line.push(c);
                i += 1;
            }
        }
    }
    let truncated = lines.len() > max_lines;
    if truncated {
        lines.truncate(max_lines);
    }
    (lines, line, truncated)
}

fn op_line_feed(p: &Json) -> Result<Json, String> {
    let chunk = p.get("chunk").and_then(Json::as_str).ok_or("missing/invalid 'chunk' (expected string)")?;
    let buffer = match p.get("buffer") {
        None => String::new(),
        Some(v) => v.as_str().ok_or("invalid 'buffer' (expected string)")?.to_string(),
    };
    let max_lines: usize = match p.get("max_lines") {
        None => DEFAULT_MAX_LINES,
        Some(v) => v
            .as_i64()
            .ok_or("invalid 'max_lines' (expected number)")?
            .clamp(1, MAX_MAX_LINES as i64) as usize,
    };
    let (lines, new_buffer, truncated) = line_feed(chunk, &buffer, max_lines);
    let complete = new_buffer.is_empty();
    Ok(Json::Obj(vec![
        ("lines".into(), Json::Arr(lines.into_iter().map(Json::Str).collect())),
        ("buffer".into(), Json::Str(new_buffer)),
        ("complete".into(), Json::Bool(complete)),
        ("truncated".into(), Json::Bool(truncated)),
    ]))
}

// ============================================================================
// 五、workflow.dag.*
// ============================================================================

/// 解析 nodes/edges；缺字段视为空数组，非数组报错；元素缺 id/from/to 则跳过。
type GraphParts = (Vec<String>, Vec<(String, String)>);
fn parse_graph(p: &Json) -> Result<GraphParts, String> {
    let nodes: Vec<String> = match p.get("nodes") {
        None => Vec::new(),
        Some(Json::Arr(arr)) => arr
            .iter()
            .filter_map(|n| n.get("id").and_then(Json::as_str).map(|s| s.to_string()))
            .collect(),
        Some(_) => return Err("invalid field: nodes (expected array)".into()),
    };
    let edges: Vec<(String, String)> = match p.get("edges") {
        None => Vec::new(),
        Some(Json::Arr(arr)) => arr
            .iter()
            .filter_map(|e| {
                let f = e.get("from").and_then(Json::as_str)?;
                let t = e.get("to").and_then(Json::as_str)?;
                Some((f.to_string(), t.to_string()))
            })
            .collect(),
        Some(_) => return Err("invalid field: edges (expected array)".into()),
    };
    Ok((nodes, edges))
}

fn raw_len(p: &Json, key: &str) -> usize {
    p.get(key).and_then(Json::as_arr).map_or(0, |a| a.len())
}

/// 去重、保留首次出现顺序。
fn dedup(ids: Vec<String>) -> Vec<String> {
    let mut seen: HashSet<&str> = HashSet::new();
    let mut out: Vec<String> = Vec::new();
    for id in &ids {
        if seen.insert(id.as_str()) {
            out.push(id.clone());
        }
    }
    out
}

fn op_topo(p: &Json) -> Result<Json, String> {
    let (nodes, edges) = parse_graph(p)?;
    let ids = dedup(nodes);
    let n = ids.len();
    let index: HashMap<String, usize> =
        ids.iter().enumerate().map(|(i, id)| (id.clone(), i)).collect();
    let mut adj: Vec<Vec<usize>> = vec![Vec::new(); n];
    let mut indeg: Vec<usize> = vec![0; n];
    for (f, t) in &edges {
        if let (Some(&fi), Some(&ti)) = (index.get(f.as_str()), index.get(t.as_str())) {
            adj[fi].push(ti);
            indeg[ti] += 1;
        }
    }
    let mut emitted = vec![false; n];
    let mut order: Vec<String> = Vec::new();
    let mut layers: Vec<Vec<String>> = Vec::new();
    loop {
        // 同层按输入顺序稳定：按索引升序取 indeg==0 且未输出的节点
        let layer: Vec<usize> = (0..n).filter(|&i| !emitted[i] && indeg[i] == 0).collect();
        if layer.is_empty() {
            break;
        }
        for &i in &layer {
            emitted[i] = true;
            order.push(ids[i].clone());
        }
        for &i in &layer {
            for &j in &adj[i] {
                indeg[j] = indeg[j].saturating_sub(1);
            }
        }
        layers.push(layer.iter().map(|&i| ids[i].clone()).collect());
    }
    let has_cycle = order.len() < n;
    let cycle_nodes: Vec<String> = ids
        .iter()
        .enumerate()
        .filter(|(i, _)| !emitted[*i])
        .map(|(_, id)| id.clone())
        .collect();
    Ok(Json::Obj(vec![
        ("order".into(), Json::Arr(order.into_iter().map(Json::Str).collect())),
        (
            "layers".into(),
            Json::Arr(
                layers
                    .into_iter()
                    .map(|l| Json::Arr(l.into_iter().map(Json::Str).collect()))
                    .collect(),
            ),
        ),
        ("has_cycle".into(), Json::Bool(has_cycle)),
        ("cycle_nodes".into(), Json::Arr(cycle_nodes.into_iter().map(Json::Str).collect())),
    ]))
}

fn op_validate(p: &Json) -> Result<Json, String> {
    let (nodes, edges) = parse_graph(p)?;
    let node_count = raw_len(p, "nodes");
    let edge_count = raw_len(p, "edges");
    let mut errors: Vec<Json> = Vec::new();

    if nodes.is_empty() {
        errors.push(err_obj("empty_graph", "graph has no nodes"));
    }
    let mut seen: HashSet<String> = HashSet::new();
    let mut dup_seen: HashSet<String> = HashSet::new();
    for id in &nodes {
        if !seen.insert(id.clone()) && dup_seen.insert(id.clone()) {
            errors.push(err_obj("duplicate_id", &format!("duplicate id: {id}")));
        }
    }
    let id_set: HashSet<String> = nodes.iter().cloned().collect();
    let mut touched: HashSet<String> = HashSet::new();
    for (f, t) in &edges {
        if !id_set.contains(f.as_str()) || !id_set.contains(t.as_str()) {
            errors.push(err_obj(
                "unknown_endpoint",
                &format!("edge {f} -> {t} references unknown node"),
            ));
        }
        if f == t {
            errors.push(err_obj("self_loop", &format!("self loop on node {f}")));
        }
        touched.insert(f.clone());
        touched.insert(t.clone());
    }
    let mut iso_seen: HashSet<String> = HashSet::new();
    for id in &nodes {
        if !touched.contains(id) && iso_seen.insert(id.clone()) {
            errors.push(err_obj("isolated_node", &format!("node {id} has no edges")));
        }
    }
    let valid = errors.is_empty();
    Ok(Json::Obj(vec![
        ("valid".into(), Json::Bool(valid)),
        ("errors".into(), Json::Arr(errors)),
        ("node_count".into(), jnum(node_count)),
        ("edge_count".into(), jnum(edge_count)),
    ]))
}

// ============================================================================
// 六、store.patch.merge
// ============================================================================

/// 最大容器嵌套层数（迭代实现，无递归爆栈风险）。
fn tree_depth(v: &Json) -> usize {
    let mut stack: Vec<(&Json, usize)> = vec![(v, 0)];
    let mut max_depth = 0usize;
    while let Some((node, d)) = stack.pop() {
        match node {
            Json::Arr(items) => {
                max_depth = max_depth.max(d + 1);
                for x in items {
                    stack.push((x, d + 1));
                }
            }
            Json::Obj(pairs) => {
                max_depth = max_depth.max(d + 1);
                for (_, x) in pairs {
                    stack.push((x, d + 1));
                }
            }
            _ => {}
        }
    }
    max_depth
}

/// 深合并；`changed` 收集变更键点号路径。`base`/`patch` 深度已由调用方校验 <= 32，
/// 故此处递归深度有界；JSON 为树、天然无环。
fn merge(base: &Json, patch: &Json, path: &str, changed: &mut Vec<String>) -> Json {
    match (base, patch) {
        (Json::Obj(bp), Json::Obj(pp)) => {
            let mut result: Vec<(String, Json)> = bp.clone();
            for (k, pv) in pp {
                let cp = if path.is_empty() { k.clone() } else { format!("{path}.{k}") };
                if matches!(pv, Json::Null) {
                    // 显式 null：删除该键（仅当键存在才算变更）
                    if let Some(pos) = result.iter().position(|(bk, _)| bk.as_str() == k.as_str()) {
                        result.remove(pos);
                        changed.push(cp);
                    }
                    continue;
                }
                let base_child = result
                    .iter()
                    .find(|(bk, _)| bk.as_str() == k.as_str())
                    .map(|(_, v)| v.clone())
                    .unwrap_or(Json::Null);
                let merged_child = merge(&base_child, pv, &cp, changed);
                if let Some(pos) = result.iter().position(|(bk, _)| bk.as_str() == k.as_str()) {
                    result[pos].1 = merged_child;
                } else {
                    result.push((k.clone(), merged_child));
                }
            }
            Json::Obj(result)
        }
        _ => {
            // 数组/标量/patch 顶层非对象：直接替换
            if base != patch && !path.is_empty() {
                changed.push(path.to_string());
            }
            patch.clone()
        }
    }
}

fn op_patch_merge(p: &Json) -> Result<Json, String> {
    let base = p.get("base").cloned().ok_or("missing 'base'")?;
    let patch = p.get("patch").cloned().ok_or("missing 'patch'")?;
    if tree_depth(&base) > MAX_MERGE_DEPTH || tree_depth(&patch) > MAX_MERGE_DEPTH {
        return Err("merge depth exceeds limit (32)".into());
    }
    let mut changed: Vec<String> = Vec::new();
    let merged = merge(&base, &patch, "", &mut changed);
    let depth = tree_depth(&merged);
    Ok(Json::Obj(vec![
        ("merged".into(), merged),
        ("changed_keys".into(), Json::Arr(changed.into_iter().map(Json::Str).collect())),
        ("depth".into(), jnum(depth)),
    ]))
}

// ============================================================================
// 七、proot.cmd.check
// ============================================================================

fn get_str_arr(p: &Json, key: &str) -> Result<Vec<String>, String> {
    match p.get(key) {
        None => Ok(Vec::new()),
        Some(Json::Arr(arr)) => Ok(arr
            .iter()
            .filter_map(|x| x.as_str().map(|s| s.to_string()))
            .collect()),
        Some(_) => Err(format!("invalid field: {key} (expected array)")),
    }
}

fn op_proot_check(p: &Json) -> Result<Json, String> {
    let cmd = p.get("cmd").and_then(Json::as_str).ok_or("missing/invalid 'cmd' (expected string)")?;
    if cmd.trim().is_empty() {
        return Err("cmd is empty".into());
    }
    if cmd.chars().count() > MAX_CMD_CHARS {
        return Err("cmd too long".into());
    }
    let mut deny = get_str_arr(p, "deny_tokens")?;
    for b in BUILTIN_DENY {
        deny.push((*b).to_string());
    }
    let allowed = get_str_arr(p, "allowed_roots")?;
    let tokens: Vec<&str> = cmd.split_whitespace().collect();
    let normalized = tokens.join(" ");
    let token_count = tokens.len();
    let mut reasons: Vec<String> = Vec::new();

    for &(pat, label) in SHELL_METAS {
        if cmd.contains(pat) {
            push_reason(&mut reasons, format!("shell metacharacter {label} detected"));
        }
    }
    for t in &deny {
        let t = t.trim();
        if !t.is_empty() && cmd.contains(t) {
            push_reason(&mut reasons, format!("dangerous token '{t}' detected"));
        }
    }

    // 检测显式 root 覆盖参数： -r X / --rootfs X / -r=X / --rootfs=X
    let mut roots: Vec<String> = Vec::new();
    let mut i = 0usize;
    while let Some(tk) = tokens.get(i).copied() {
        if (tk == "-r" || tk == "--rootfs") && tokens.get(i + 1).is_some() {
            roots.push(tokens[i + 1].to_string());
            i += 2;
            continue;
        }
        if let Some(r) = tk.strip_prefix("-r=") {
            roots.push(r.to_string());
        } else if let Some(r) = tk.strip_prefix("--rootfs=") {
            roots.push(r.to_string());
        }
        i += 1;
    }
    if !allowed.is_empty() {
        for r in &roots {
            let rn = r.trim_end_matches('/');
            let ok = allowed.iter().any(|a| a.trim_end_matches('/') == rn);
            if !ok {
                push_reason(&mut reasons, format!("root '{r}' is not in allowed_roots"));
            }
        }
    }

    let safe = reasons.is_empty();
    Ok(Json::Obj(vec![
        ("safe".into(), Json::Bool(safe)),
        ("reasons".into(), Json::Arr(reasons.into_iter().map(Json::Str).collect())),
        ("normalized".into(), Json::Str(normalized)),
        ("token_count".into(), jnum(token_count)),
        ("would_execute".into(), Json::Bool(false)), // 恒 false，绝不真执行
    ]))
}

// ============================================================================
// 八、gguf.header.parse
// ============================================================================

fn read_u32_le(b: &[u8], off: usize) -> Option<u32> {
    let s = b.get(off..off.checked_add(4)?)?;
    Some(u32::from_le_bytes([s[0], s[1], s[2], s[3]]))
}

fn read_u64_le(b: &[u8], off: usize) -> Option<u64> {
    let s = b.get(off..off.checked_add(8)?)?;
    Some(u64::from_le_bytes([
        s[0], s[1], s[2], s[3], s[4], s[5], s[6], s[7],
    ]))
}

/// 解析 GGUF 头，返回 data 对象（业务结果，永远 Ok 型 Json，绝不因「头非法」报错）。
fn gguf_parse(data: &[u8]) -> Json {
    let len = data.len();
    let magic = String::from_utf8_lossy(&data[..len.min(4)]).into_owned();
    let mut version = 0u64;
    let mut tensor_count = 0u64;
    let mut kv_count = 0u64;
    let mut declared = 0u64;
    let (valid, reason) = if len < 4 {
        (false, "truncated: magic needs 4 bytes".to_string())
    } else if data[0] != b'G' || data[1] != b'G' || data[2] != b'U' || data[3] != b'F' {
        (false, "bad magic: expected 'GGUF'".to_string())
    } else if len < 8 {
        (false, "truncated: version needs 4 bytes".to_string())
    } else {
        version = read_u32_le(data, 4).unwrap_or(0) as u64;
        declared = match version {
            1 => 16,
            2 | 3 => 24,
            _ => 0,
        };
        if declared == 0 {
            (false, format!("unsupported version: {version}"))
        } else if len < declared as usize {
            (false, format!("truncated header: declared {declared} bytes, got {len}"))
        } else {
            if version == 1 {
                tensor_count = read_u32_le(data, 8).unwrap_or(0) as u64;
                kv_count = read_u32_le(data, 12).unwrap_or(0) as u64;
            } else {
                tensor_count = read_u64_le(data, 8).unwrap_or(0);
                kv_count = read_u64_le(data, 16).unwrap_or(0);
            }
            if tensor_count > MAX_GGUF_COUNT || kv_count > MAX_GGUF_COUNT {
                (false, "unreasonable tensor_count/kv_count".to_string())
            } else {
                (true, String::new())
            }
        }
    };
    Json::Obj(vec![
        ("valid".into(), Json::Bool(valid)),
        ("magic".into(), Json::Str(magic)),
        ("version".into(), jnum(version)),
        ("tensor_count".into(), jnum(tensor_count)),
        ("kv_count".into(), jnum(kv_count)),
        ("declared_header_bytes".into(), jnum(declared)),
        ("reason".into(), Json::Str(reason)),
    ])
}

fn op_gguf(p: &Json) -> Result<Json, String> {
    // b64 非法/缺失 = 输入本身非法 → Err(ok:false)；b64 合法但头非法 → 业务结果 valid:false。
    let b64 = p.get("b64").and_then(Json::as_str).ok_or("missing/invalid 'b64' (expected string)")?;
    let data = b64_decode(b64).ok_or("invalid base64")?;
    Ok(gguf_parse(&data))
}

// ============================================================================
// 九、单测
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;
    use crate::text::b64_encode;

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
    fn bval(v: &Json, key: &str) -> bool {
        match field(v, key) {
            Json::Bool(b) => *b,
            _ => panic!("field {key} is not bool"),
        }
    }
    fn strs(v: &Json, key: &str) -> Vec<String> {
        match field(v, key) {
            Json::Arr(a) => a.iter().map(|x| x.as_str().unwrap().to_string()).collect(),
            _ => panic!("field {key} is not array"),
        }
    }

    // ---- OPS / dispatch 基础 ----
    #[test]
    fn ops_array_exact_content() {
        assert_eq!(
            OPS,
            &[
                "pty.ansi.strip",
                "pty.line.feed",
                "workflow.dag.topo",
                "workflow.dag.validate",
                "store.patch.merge",
                "proot.cmd.check",
                "gguf.header.parse",
            ]
        );
        assert_eq!(OPS.len(), 7);
    }

    #[test]
    fn unknown_op_returns_none() {
        assert!(dispatch("a11y.tree.flatten", "{}").is_none());
        assert!(dispatch("nope", "{}").is_none());
        assert!(dispatch("", "{}").is_none());
    }

    #[test]
    fn invalid_json_returns_ok_false() {
        for op in OPS {
            assert_err(op, "not json at all");
            assert_err(op, "{");
            assert_err(op, "[]"); // 顶层是数组，但多数 op 需要对象 -> 部分 ok:false；至少不 panic
        }
    }

    #[test]
    fn all_ops_never_panic_on_garbage() {
        for op in OPS {
            for payload in ["{}", "null", "123", "\"x\"", "[]", "{\"x\":1e999}", ""] {
                let r = dispatch(op, payload);
                assert!(r.is_some(), "op={op} payload={payload}");
                let s = r.unwrap();
                assert!(parse_json(&s).is_ok(), "op={op} payload={payload} resp={s}");
            }
        }
    }

    #[test]
    fn oversized_payload_rejected() {
        let big = "x".repeat(MAX_PAYLOAD_BYTES + 10);
        assert_err("pty.ansi.strip", &format!("{{\"text\":\"{big}\"}}"));
    }

    // ---- JSON 解析器/序列化器 ----
    #[test]
    fn json_roundtrip_arbitrary() {
        // 用原始字符串明确 JSON 文本里的转义：\" / \\ / \n
        let src = r#"{"n":1.5e3,"neg":-2,"z":0,"b":true,"nil":null,"s":"中文\"q\\\n","arr":[1,[],{}],"obj":{"k":false}}"#;
        let v = parse_json(src).expect("parse");
        let out = to_json(&v);
        // 再解析一次验证可解析，并断言数字词素、中文、转义保真
        let v2 = parse_json(&out).expect("reparse");
        assert_eq!(v, v2);
        assert_eq!(v.get("n").and_then(Json::as_str), None); // 数字不是字符串
        assert!(out.contains("1.5e3"));
        assert!(out.contains("中文"));
        assert_eq!(sval(&v, "s"), "中文\"q\\\n"); // 解码为 中文 + " + q + \ + 换行
    }

    #[test]
    fn json_rejects_malformed() {
        assert!(parse_json("01").is_err());
        assert!(parse_json("1.").is_err());
        assert!(parse_json("{\"a\":}").is_err());
        assert!(parse_json("\"unterminated").is_err());
        assert!(parse_json("\"\\x\"").is_err());
        assert!(parse_json("{\"a\":1} trailing").is_err());
    }

    #[test]
    fn json_unicode_and_surrogate() {
        assert_eq!(parse_json("\"\\u4e2d\\u6587\"").unwrap(), Json::Str("中文".into()));
        // 合法代理对 -> emoji
        assert_eq!(
            parse_json("\"\\uD83D\\uDE00\"").unwrap(),
            Json::Str("😀".into())
        );
        // 孤立代理项 -> 替换字符，不 panic
        assert_eq!(parse_json("\"\\uD800\"").unwrap(), Json::Str("\u{fffd}".into()));
    }

    // ---- pty.ansi.strip ----
    #[test]
    fn ansi_plain_text_no_escape() {
        let d = data("pty.ansi.strip", r#"{"text":"hello 世界"}"#);
        assert_eq!(sval(&d, "plain"), "hello 世界");
        assert_eq!(ival(&d, "removed"), 0);
        assert!(!bval(&d, "had_cursor_control"));
        assert!(!bval(&d, "had_osc"));
    }

    #[test]
    fn ansi_csi_color_removed() {
        let d = data("pty.ansi.strip", r#"{"text":"\u001b[31m红\u001b[0m"}"#);
        assert_eq!(sval(&d, "plain"), "红");
        assert_eq!(ival(&d, "removed"), 2);
        assert!(!bval(&d, "had_cursor_control")); // SGR 颜色码不算游标控制
    }

    #[test]
    fn ansi_cursor_control_detected() {
        let d = data("pty.ansi.strip", r#"{"text":"\u001b[2J\u001b[10;20H清屏"}"#);
        assert!(bval(&d, "had_cursor_control")); // 末字节 H
        assert_eq!(sval(&d, "plain"), "清屏");
        assert_eq!(ival(&d, "removed"), 2);
    }

    #[test]
    fn ansi_osc_bel() {
        let d = data("pty.ansi.strip", r#"{"text":"\u001b]0;title\u0007hello"}"#);
        assert!(bval(&d, "had_osc"));
        assert_eq!(sval(&d, "plain"), "hello");
        assert_eq!(ival(&d, "removed"), 1);
    }

    #[test]
    fn ansi_osc_st() {
        // ST 终止符 = ESC \ ，JSON 里为 \u001b\\
        let d = data("pty.ansi.strip", r#"{"text":"\u001b]52;c;abc\u001b\\end"}"#);
        assert!(bval(&d, "had_osc"));
        assert_eq!(sval(&d, "plain"), "end");
    }

    #[test]
    fn ansi_single_char_escape() {
        let d = data("pty.ansi.strip", r#"{"text":"\u001b7A\u001b8B"}"#);
        assert_eq!(sval(&d, "plain"), "AB");
        assert_eq!(ival(&d, "removed"), 2);
    }

    #[test]
    fn ansi_incomplete_csi_at_end() {
        // 结尾不完整 CSI（无末字节）不得 panic，安全吞掉
        let d = data("pty.ansi.strip", r#"{"text":"abc\u001b[31"}"#);
        assert_eq!(sval(&d, "plain"), "abc");
        assert_eq!(ival(&d, "removed"), 1);
    }

    #[test]
    fn ansi_lone_trailing_esc() {
        let d = data("pty.ansi.strip", r#"{"text":"x\u001b"}"#);
        assert_eq!(sval(&d, "plain"), "x");
        assert_eq!(ival(&d, "removed"), 1);
    }

    #[test]
    fn ansi_keeps_ordinary_control_chars() {
        let d = data("pty.ansi.strip", r#"{"text":"a\nb\tc\u001b[0m"}"#);
        assert_eq!(sval(&d, "plain"), "a\nb\tc"); // \n \t 原样保留
        assert_eq!(ival(&d, "removed"), 1);
    }

    #[test]
    fn ansi_chinese_mixed() {
        let d = data("pty.ansi.strip", r#"{"text":"中文\u001b[1m粗体\u001b[0m结束"}"#);
        assert_eq!(sval(&d, "plain"), "中文粗体结束");
        assert_eq!(ival(&d, "removed"), 2);
    }

    #[test]
    fn ansi_invalid_payload() {
        assert_err("pty.ansi.strip", "{}");
        assert_err("pty.ansi.strip", r#"{"text":123}"#);
    }

    // ---- pty.line.feed ----
    #[test]
    fn feed_basic_lines() {
        let d = data("pty.line.feed", r#"{"chunk":"a\nb\nc","buffer":""}"#);
        assert_eq!(strs(&d, "lines"), vec!["a", "b"]);
        assert_eq!(sval(&d, "buffer"), "c");
        assert!(!bval(&d, "complete"));
        assert!(!bval(&d, "truncated"));
    }

    #[test]
    fn feed_trailing_newline_complete() {
        let d = data("pty.line.feed", r#"{"chunk":"a\nb\n"}"#);
        assert_eq!(strs(&d, "lines"), vec!["a", "b"]);
        assert_eq!(sval(&d, "buffer"), "");
        assert!(bval(&d, "complete"));
    }

    #[test]
    fn feed_buffer_continuation() {
        let d = data("pty.line.feed", r#"{"chunk":"lo\nworld","buffer":"hel"}"#);
        assert_eq!(strs(&d, "lines"), vec!["hello"]);
        assert_eq!(sval(&d, "buffer"), "world");
        assert!(!bval(&d, "complete"));
    }

    #[test]
    fn feed_backspace() {
        let d = data("pty.line.feed", r#"{"chunk":"abc\bd\n"}"#);
        assert_eq!(strs(&d, "lines"), vec!["abd"]);
        assert!(bval(&d, "complete"));
    }

    #[test]
    fn feed_cr_overwrite() {
        let d = data("pty.line.feed", r#"{"chunk":"10%\r20%\n"}"#);
        assert_eq!(strs(&d, "lines"), vec!["20%"]);
    }

    #[test]
    fn feed_crlf_not_lost() {
        let d = data("pty.line.feed", r#"{"chunk":"a\r\nb\r\n"}"#);
        assert_eq!(strs(&d, "lines"), vec!["a", "b"]);
        assert!(bval(&d, "complete"));
    }

    #[test]
    fn feed_max_lines_truncate() {
        let d = data("pty.line.feed", r#"{"chunk":"1\n2\n3\n4\n","max_lines":2}"#);
        assert_eq!(strs(&d, "lines"), vec!["1", "2"]);
        assert!(bval(&d, "truncated"));
        assert!(bval(&d, "complete"));
    }

    #[test]
    fn feed_chinese() {
        let d = data("pty.line.feed", r#"{"chunk":"中文\n行"}"#);
        assert_eq!(strs(&d, "lines"), vec!["中文"]);
        assert_eq!(sval(&d, "buffer"), "行");
        assert!(!bval(&d, "complete"));
    }

    #[test]
    fn feed_invalid_payload() {
        assert_err("pty.line.feed", "{}");
        assert_err("pty.line.feed", r#"{"chunk":5}"#);
    }

    // ---- workflow.dag.topo ----
    #[test]
    fn topo_linear() {
        let d = data(
            "workflow.dag.topo",
            r#"{"nodes":[{"id":"a"},{"id":"b"},{"id":"c"}],"edges":[{"from":"a","to":"b"},{"from":"b","to":"c"}]}"#,
        );
        assert_eq!(strs(&d, "order"), vec!["a", "b", "c"]);
        assert!(!bval(&d, "has_cycle"));
        assert!(strs(&d, "cycle_nodes").is_empty());
    }

    #[test]
    fn topo_stable_same_layer() {
        // a,b 同层，按输入顺序稳定为 ["a","b"]
        let d = data(
            "workflow.dag.topo",
            r#"{"nodes":[{"id":"a"},{"id":"b"},{"id":"c"},{"id":"d"}],"edges":[{"from":"a","to":"c"},{"from":"b","to":"c"},{"from":"c","to":"d"}]}"#,
        );
        assert_eq!(strs(&d, "order"), vec!["a", "b", "c", "d"]);
        let layers = field(&d, "layers");
        if let Json::Arr(ls) = layers {
            let first: Vec<String> = match &ls[0] {
                Json::Arr(x) => x.iter().map(|v| v.as_str().unwrap().to_string()).collect(),
                _ => panic!(),
            };
            assert_eq!(first, vec!["a", "b"]);
        } else {
            panic!("layers not array");
        }
    }

    #[test]
    fn topo_cycle() {
        let d = data(
            "workflow.dag.topo",
            r#"{"nodes":[{"id":"a"},{"id":"b"},{"id":"c"}],"edges":[{"from":"a","to":"b"},{"from":"b","to":"c"},{"from":"c","to":"a"}]}"#,
        );
        assert!(bval(&d, "has_cycle"));
        assert!(strs(&d, "order").is_empty());
        assert_eq!(strs(&d, "cycle_nodes"), vec!["a", "b", "c"]);
    }

    #[test]
    fn topo_self_loop() {
        let d = data(
            "workflow.dag.topo",
            r#"{"nodes":[{"id":"a"},{"id":"b"}],"edges":[{"from":"a","to":"a"},{"from":"a","to":"b"}]}"#,
        );
        assert!(bval(&d, "has_cycle"));
        assert!(strs(&d, "cycle_nodes").contains(&"a".to_string()));
    }

    #[test]
    fn topo_empty_graph() {
        let d = data("workflow.dag.topo", r#"{"nodes":[],"edges":[]}"#);
        assert!(strs(&d, "order").is_empty());
        assert!(!bval(&d, "has_cycle"));
        assert!(strs(&d, "cycle_nodes").is_empty());
    }

    #[test]
    fn topo_duplicate_ids_dedup() {
        let d = data(
            "workflow.dag.topo",
            r#"{"nodes":[{"id":"a"},{"id":"a"},{"id":"b"}],"edges":[{"from":"a","to":"b"}]}"#,
        );
        assert_eq!(strs(&d, "order"), vec!["a", "b"]);
        assert!(!bval(&d, "has_cycle"));
    }

    #[test]
    fn topo_unknown_endpoint_ignored() {
        let d = data(
            "workflow.dag.topo",
            r#"{"nodes":[{"id":"a"}],"edges":[{"from":"a","to":"x"}]}"#,
        );
        assert_eq!(strs(&d, "order"), vec!["a"]);
        assert!(!bval(&d, "has_cycle"));
    }

    #[test]
    fn topo_invalid_payload() {
        assert_err("workflow.dag.topo", r#"{"nodes":"x"}"#);
        assert_err("workflow.dag.topo", r#"{"edges":"y"}"#);
    }

    // ---- workflow.dag.validate ----
    #[test]
    fn validate_ok() {
        let d = data(
            "workflow.dag.validate",
            r#"{"nodes":[{"id":"a"},{"id":"b"}],"edges":[{"from":"a","to":"b"}]}"#,
        );
        assert!(bval(&d, "valid"));
        assert_eq!(ival(&d, "node_count"), 2);
        assert_eq!(ival(&d, "edge_count"), 1);
    }

    #[test]
    fn validate_empty_graph() {
        let d = data("workflow.dag.validate", r#"{"nodes":[],"edges":[]}"#);
        assert!(!bval(&d, "valid"));
        assert!(to_json(field(&d, "errors")).contains("empty_graph"));
    }

    #[test]
    fn validate_duplicate_id() {
        let d = data("workflow.dag.validate", r#"{"nodes":[{"id":"a"},{"id":"a"}],"edges":[]}"#);
        assert!(!bval(&d, "valid"));
        assert!(to_json(field(&d, "errors")).contains("duplicate_id"));
    }

    #[test]
    fn validate_unknown_endpoint() {
        let d = data(
            "workflow.dag.validate",
            r#"{"nodes":[{"id":"a"}],"edges":[{"from":"a","to":"x"}]}"#,
        );
        assert!(!bval(&d, "valid"));
        assert!(to_json(field(&d, "errors")).contains("unknown_endpoint"));
    }

    #[test]
    fn validate_self_loop() {
        let d = data(
            "workflow.dag.validate",
            r#"{"nodes":[{"id":"a"}],"edges":[{"from":"a","to":"a"}]}"#,
        );
        assert!(!bval(&d, "valid"));
        assert!(to_json(field(&d, "errors")).contains("self_loop"));
    }

    #[test]
    fn validate_isolated_node() {
        let d = data(
            "workflow.dag.validate",
            r#"{"nodes":[{"id":"a"},{"id":"b"},{"id":"c"}],"edges":[{"from":"a","to":"b"}]}"#,
        );
        assert!(!bval(&d, "valid"));
        assert!(to_json(field(&d, "errors")).contains("isolated_node"));
    }

    #[test]
    fn validate_all_error_codes() {
        let d = data(
            "workflow.dag.validate",
            r#"{"nodes":[{"id":"a"},{"id":"a"},{"id":"iso"}],"edges":[{"from":"a","to":"a"},{"from":"a","to":"ghost"}]}"#,
        );
        assert!(!bval(&d, "valid"));
        let s = to_json(field(&d, "errors"));
        for code in ["duplicate_id", "self_loop", "unknown_endpoint", "isolated_node"] {
            assert!(s.contains(code), "missing {code} in {s}");
        }
    }

    #[test]
    fn validate_invalid_payload() {
        assert_err("workflow.dag.validate", r#"{"nodes":5}"#);
    }

    // ---- store.patch.merge ----
    #[test]
    fn patch_merge_deep_and_changed_keys() {
        let d = data(
            "store.patch.merge",
            r#"{"base":{"a":{"b":1,"c":2}},"patch":{"a":{"b":9}}}"#,
        );
        assert_eq!(to_json(field(&d, "merged")), r#"{"a":{"b":9,"c":2}}"#);
        assert_eq!(strs(&d, "changed_keys"), vec!["a.b"]);
        assert_eq!(ival(&d, "depth"), 2);
    }

    #[test]
    fn patch_merge_delete_null() {
        let d = data("store.patch.merge", r#"{"base":{"a":1,"b":2},"patch":{"a":null}}"#);
        assert_eq!(to_json(field(&d, "merged")), r#"{"b":2}"#);
        assert_eq!(strs(&d, "changed_keys"), vec!["a"]);
    }

    #[test]
    fn patch_merge_nested_delete() {
        let d = data(
            "store.patch.merge",
            r#"{"base":{"a":{"b":1,"c":2}},"patch":{"a":{"b":null}}}"#,
        );
        assert_eq!(to_json(field(&d, "merged")), r#"{"a":{"c":2}}"#);
        assert_eq!(strs(&d, "changed_keys"), vec!["a.b"]);
    }

    #[test]
    fn patch_merge_list_replace() {
        let d = data("store.patch.merge", r#"{"base":{"a":[1,2,3]},"patch":{"a":[9]}}"#);
        assert_eq!(to_json(field(&d, "merged")), r#"{"a":[9]}"#);
        assert_eq!(strs(&d, "changed_keys"), vec!["a"]);
    }

    #[test]
    fn patch_merge_add_key() {
        let d = data("store.patch.merge", r#"{"base":{"a":1},"patch":{"b":{"c":true}}}"#);
        assert_eq!(to_json(field(&d, "merged")), r#"{"a":1,"b":{"c":true}}"#);
        assert_eq!(strs(&d, "changed_keys"), vec!["b"]);
        assert_eq!(ival(&d, "depth"), 2);
    }

    #[test]
    fn patch_merge_scalar_replace() {
        let d = data("store.patch.merge", r#"{"base":{"a":1},"patch":{"a":"x"}}"#);
        assert_eq!(to_json(field(&d, "merged")), r#"{"a":"x"}"#);
        assert_eq!(strs(&d, "changed_keys"), vec!["a"]);
    }

    #[test]
    fn patch_merge_top_level_replace() {
        let d = data("store.patch.merge", r#"{"base":{"a":1},"patch":5}"#);
        assert_eq!(to_json(field(&d, "merged")), "5");
        assert!(strs(&d, "changed_keys").is_empty());
        assert_eq!(ival(&d, "depth"), 0);
    }

    #[test]
    fn patch_merge_no_change() {
        let d = data("store.patch.merge", r#"{"base":{"a":1},"patch":{"a":1}}"#);
        assert_eq!(to_json(field(&d, "merged")), r#"{"a":1}"#);
        assert!(strs(&d, "changed_keys").is_empty());
    }

    #[test]
    fn patch_merge_chinese_and_arbitrary_json() {
        let d = data(
            "store.patch.merge",
            r#"{"base":{"中文":{"键":"值","列":[1,2.5,null,true]},"escaped":"a\"b"},"patch":{"中文":{"键":"新值"}}}"#,
        );
        let m = to_json(field(&d, "merged"));
        assert!(m.contains("中文"));
        assert!(m.contains("新值"));
        assert!(m.contains("2.5"));
        assert!(m.contains("null"));
        assert!(m.contains("true"));
        assert!(m.contains("a\\\"b"));
        assert_eq!(strs(&d, "changed_keys"), vec!["中文.键"]);
        // 合并结果可被再次解析（任意 JSON 无损）
        assert!(parse_json(&m).is_ok());
    }

    #[test]
    fn patch_merge_depth_guard() {
        // 构造 34 层嵌套对象，超过 32 -> 安全拒绝 ok:false
        let depth = 34;
        let inner = "1".to_string();
        let mut nested = inner;
        for _ in 0..depth {
            nested = format!("{{\"a\":{nested}}}");
        }
        let payload = format!("{{\"base\":{nested},\"patch\":{{}}}}");
        assert_err("store.patch.merge", &payload);
    }

    #[test]
    fn patch_merge_cycle_impossible_and_invalid() {
        // JSON 是树、天然无环；缺字段视为非法输入
        assert_err("store.patch.merge", r#"{"base":1}"#);
        assert_err("store.patch.merge", r#"{"patch":1}"#);
        assert_err("store.patch.merge", "{}");
    }

    // ---- proot.cmd.check ----
    #[test]
    fn proot_safe_example() {
        let d = data(
            "proot.cmd.check",
            r#"{"cmd":"proot -r /rootfs /bin/bash -c 'ls'","allowed_roots":["/rootfs"],"deny_tokens":["rm -rf /","mkfs","dd if="]}"#,
        );
        assert!(bval(&d, "safe"));
        assert!(strs(&d, "reasons").is_empty());
        assert_eq!(sval(&d, "normalized"), "proot -r /rootfs /bin/bash -c 'ls'");
        assert_eq!(ival(&d, "token_count"), 6);
        assert!(!bval(&d, "would_execute"));
    }

    #[test]
    fn proot_shell_metachar() {
        let d = data("proot.cmd.check", r#"{"cmd":"echo hi; echo bye"}"#);
        assert!(!bval(&d, "safe"));
        assert!(to_json(field(&d, "reasons")).contains("semicolon"));
        assert!(!bval(&d, "would_execute"));
    }

    #[test]
    fn proot_command_substitution() {
        let d = data("proot.cmd.check", r#"{"cmd":"echo $(whoami)"}"#);
        assert!(!bval(&d, "safe"));
        assert!(to_json(field(&d, "reasons")).contains("substitution"));
    }

    #[test]
    fn proot_deny_token() {
        let d = data(
            "proot.cmd.check",
            r#"{"cmd":"proot -r /rootfs /bin/sh -c 'dd if=/dev/zero'","deny_tokens":["dd if="]}"#,
        );
        assert!(!bval(&d, "safe"));
        assert!(to_json(field(&d, "reasons")).contains("dangerous token"));
    }

    #[test]
    fn proot_out_of_bounds_root() {
        let d = data(
            "proot.cmd.check",
            r#"{"cmd":"proot -r /etc /bin/sh","allowed_roots":["/rootfs"]}"#,
        );
        assert!(!bval(&d, "safe"));
        assert!(to_json(field(&d, "reasons")).contains("not in allowed_roots"));
    }

    #[test]
    fn proot_root_forms_detected() {
        for cmd in [
            "proot -r=/etc /bin/sh",
            "proot --rootfs=/etc /bin/sh",
            "proot --rootfs /etc /bin/sh",
        ] {
            let payload = format!("{{\"cmd\":\"{cmd}\",\"allowed_roots\":[\"/rootfs\"]}}");
            let d = data("proot.cmd.check", &payload);
            assert!(!bval(&d, "safe"), "cmd={cmd}");
        }
    }

    #[test]
    fn proot_empty_and_too_long() {
        assert_err("proot.cmd.check", r#"{"cmd":""}"#);
        assert_err("proot.cmd.check", r#"{"cmd":"   "}"#);
        let long = "x".repeat(MAX_CMD_CHARS + 1);
        assert_err("proot.cmd.check", &format!("{{\"cmd\":\"{long}\"}}"));
        assert_err("proot.cmd.check", "{}");
        assert_err("proot.cmd.check", r#"{"cmd":5}"#);
    }

    #[test]
    fn proot_would_execute_always_false() {
        for cmd in ["ls", "rm -rf /", "a && b", "proot -r /etc sh"] {
            let d = data("proot.cmd.check", &format!("{{\"cmd\":\"{cmd}\"}}"));
            assert!(!bval(&d, "would_execute"), "cmd={cmd}");
        }
    }

    #[test]
    fn proot_invalid_array_fields() {
        assert_err("proot.cmd.check", r#"{"cmd":"ls","deny_tokens":5}"#);
        assert_err("proot.cmd.check", r#"{"cmd":"ls","allowed_roots":"x"}"#);
    }

    // ---- gguf.header.parse ----
    fn v3_header(tensor: u64, kv: u64) -> Vec<u8> {
        let mut b = Vec::new();
        b.extend_from_slice(b"GGUF");
        b.extend_from_slice(&3u32.to_le_bytes());
        b.extend_from_slice(&tensor.to_le_bytes());
        b.extend_from_slice(&kv.to_le_bytes());
        b
    }
    fn gguf_payload(bytes: &[u8]) -> String {
        format!("{{\"b64\":\"{}\"}}", b64_encode(bytes))
    }

    #[test]
    fn gguf_valid_v3() {
        let bytes = v3_header(2, 3);
        let d = data("gguf.header.parse", &gguf_payload(&bytes));
        assert!(bval(&d, "valid"));
        assert_eq!(sval(&d, "magic"), "GGUF");
        assert_eq!(ival(&d, "version"), 3);
        assert_eq!(ival(&d, "tensor_count"), 2);
        assert_eq!(ival(&d, "kv_count"), 3);
        assert_eq!(ival(&d, "declared_header_bytes"), 24);
        assert_eq!(sval(&d, "reason"), "");
    }

    #[test]
    fn gguf_valid_v1() {
        let mut b = Vec::new();
        b.extend_from_slice(b"GGUF");
        b.extend_from_slice(&1u32.to_le_bytes());
        b.extend_from_slice(&7u32.to_le_bytes()); // tensor_count
        b.extend_from_slice(&0u32.to_le_bytes()); // kv_count
        let d = data("gguf.header.parse", &gguf_payload(&b));
        assert!(bval(&d, "valid"));
        assert_eq!(ival(&d, "version"), 1);
        assert_eq!(ival(&d, "tensor_count"), 7);
        assert_eq!(ival(&d, "declared_header_bytes"), 16);
    }

    #[test]
    fn gguf_bad_magic_is_business_result() {
        let mut b = v3_header(0, 0);
        b[0..4].copy_from_slice(b"XXXX");
        let d = data("gguf.header.parse", &gguf_payload(&b)); // ok:true
        assert!(!bval(&d, "valid"));
        assert_eq!(sval(&d, "magic"), "XXXX");
        assert!(sval(&d, "reason").contains("magic"));
    }

    #[test]
    fn gguf_bad_version() {
        let mut b = v3_header(0, 0);
        b[4..8].copy_from_slice(&9u32.to_le_bytes());
        let d = data("gguf.header.parse", &gguf_payload(&b));
        assert!(!bval(&d, "valid"));
        assert!(sval(&d, "reason").contains("version"));
    }

    #[test]
    fn gguf_truncated() {
        let b = v3_header(0, 0)[..10].to_vec();
        let d = data("gguf.header.parse", &gguf_payload(&b));
        assert!(!bval(&d, "valid"));
        assert!(sval(&d, "reason").contains("truncated"));
    }

    #[test]
    fn gguf_unreasonable_count() {
        let b = v3_header(u64::MAX, 0);
        let d = data("gguf.header.parse", &gguf_payload(&b));
        assert!(!bval(&d, "valid"));
        assert!(sval(&d, "reason").contains("unreasonable"));
    }

    #[test]
    fn gguf_invalid_b64_is_input_error() {
        assert_err("gguf.header.parse", r#"{"b64":"@@@notbase64@@@"}"#);
        assert_err("gguf.header.parse", r#"{"b64":123}"#);
        assert_err("gguf.header.parse", "{}");
    }

    #[test]
    fn gguf_empty_b64_business_result() {
        let d = data("gguf.header.parse", r#"{"b64":""}"#); // 合法 b64，空字节 -> 头非法
        assert!(!bval(&d, "valid"));
        assert!(sval(&d, "reason").contains("truncated"));
    }

    #[test]
    fn gguf_chinese_ok_true_not_ok_false() {
        // 明确验证：头非法（合法输入）时是 ok:true + data.valid:false，而非 ok:false
        let resp = call("gguf.header.parse", &gguf_payload(b"GGUF"));
        let root = parse_json(&resp).unwrap();
        assert_eq!(root.get("ok").cloned(), Some(Json::Bool(true)));
        assert_eq!(root.get("data").and_then(|d| d.get("valid")).cloned(), Some(Json::Bool(false)));
    }

    // ---- 响应整体：所有成功响应都是可解析 JSON 且带 op ----
    #[test]
    fn success_responses_carry_op_and_escape() {
        let samples: &[(&str, &str)] = &[
            ("pty.ansi.strip", r#"{"text":"hi"}"#),
            ("pty.line.feed", r#"{"chunk":"x\n"}"#),
            ("workflow.dag.topo", r#"{"nodes":[],"edges":[]}"#),
            ("workflow.dag.validate", r#"{"nodes":[],"edges":[]}"#),
            ("store.patch.merge", r#"{"base":{},"patch":{}}"#),
            ("proot.cmd.check", r#"{"cmd":"ls"}"#),
            ("gguf.header.parse", r#"{"b64":"R0dVRgAAAAA="}"#),
        ];
        for (op, payload) in samples {
            let resp = call(op, payload);
            let root = parse_json(&resp).unwrap_or_else(|e| panic!("{op}: {e}: {resp}"));
            assert_eq!(root.get("ok").cloned(), Some(Json::Bool(true)), "{op}");
            assert_eq!(root.get("op").and_then(Json::as_str), Some(*op), "{op}");
            assert!(root.get("data").is_some(), "{op}");
        }
    }

}

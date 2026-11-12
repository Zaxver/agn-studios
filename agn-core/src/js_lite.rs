//! v1.4.31 · A-15 自定义 JS 搜索（方案 B：Rust 零外部 crate 的 JS 子集求值原语）。
//!
//! 交付的是可离线完整验证的数据层，绝不冒充完整 JS 引擎：
//! - `js.expr.eval`：JSON 上下文里的布尔/比较表达式求值（短路 &&/||、!、==/!=、大小比较、路径 `a.b[0].c`、`.length`、内置纯函数）。
//! - `js.query.path`：按路径从 JSON 取值（不执行任意代码）。
//! - `js.search.text`：把文本逐行构造成 `{line,text,lower,len}` 上下文，用同一子集表达式过滤命中行。
//! - 三 op 复用统一 C ABI `agn_native_dispatch(op, payload_json)`，不新增导出符号。
//! - 响应格式与其他原生原语一致（ok/op/data 或 ok/op/error），永不 panic、永不返回 null。
//! - 输入护栏：payload <= 512 KiB、expr <= 2000 字符、行数 <= 2000、命中 <= 200。
//! - 边界：不是 QuickJS/JNI，不执行任意 JavaScript；真 QuickJS-JNI 需 Android 真机 + JNI。
//! - 与 `diff.rs` 一样自带手写 JSON 解析器，不改动任何既有模块（G4 别修坏）。
pub const OPS: &[&str] = &[
    "js.expr.eval",
    "js.query.path",
    "js.search.text",
];

const MAX_PAYLOAD_BYTES: usize = 512 * 1024;
const MAX_EXPR_CHARS: usize = 2000;
const MAX_LINES: usize = 2000;
const MAX_MATCHES: usize = 200;

// ============================================================================
// 一、极简 JSON 值 + 手写解析 / 序列化
// ============================================================================

#[derive(Clone, Debug, PartialEq)]
pub enum J {
    Null,
    Bool(bool),
    Num(f64),
    Str(String),
    Arr(Vec<J>),
    Obj(Vec<(String, J)>),
}

impl J {
    pub fn type_name(&self) -> &'static str {
        match self {
            J::Null => "null",
            J::Bool(_) => "bool",
            J::Num(_) => "number",
            J::Str(_) => "string",
            J::Arr(_) => "array",
            J::Obj(_) => "object",
        }
    }

    fn truthy(&self) -> bool {
        match self {
            J::Null => false,
            J::Bool(b) => *b,
            J::Num(n) => *n != 0.0,
            J::Str(s) => !s.is_empty(),
            J::Arr(a) => !a.is_empty(),
            J::Obj(o) => !o.is_empty(),
        }
    }

    fn key(&self, k: &str) -> Option<&J> {
        match self {
            J::Obj(o) => o.iter().find(|(name, _)| name == k).map(|(_, v)| v),
            _ => None,
        }
    }
}

struct JsonParser<'a> {
    s: &'a [u8],
    i: usize,
}

impl<'a> JsonParser<'a> {
    fn new(s: &'a str) -> Self {
        Self { s: s.as_bytes(), i: 0 }
    }

    fn ws(&mut self) {
        while self.i < self.s.len() && matches!(self.s[self.i], b' ' | b'\t' | b'\n' | b'\r') {
            self.i += 1;
        }
    }

    fn peek(&self) -> Option<u8> {
        self.s.get(self.i).copied()
    }

    fn parse(mut self) -> Result<J, String> {
        self.ws();
        let v = self.value()?;
        self.ws();
        if self.i != self.s.len() {
            return Err("trailing characters after JSON value".to_string());
        }
        Ok(v)
    }

    fn value(&mut self) -> Result<J, String> {
        self.ws();
        match self.peek() {
            Some(b'n') => { self.lit(b"null")?; Ok(J::Null) }
            Some(b't') => { self.lit(b"true")?; Ok(J::Bool(true)) }
            Some(b'f') => { self.lit(b"false")?; Ok(J::Bool(false)) }
            Some(b'"') => Ok(J::Str(self.string()?)),
            Some(b'[') => self.array(),
            Some(b'{') => self.object(),
            Some(b'-' | b'0'..=b'9') => self.number(),
            _ => Err(format!("unexpected JSON byte at {}", self.i)),
        }
    }

    fn lit(&mut self, word: &[u8]) -> Result<(), String> {
        if self.s.get(self.i..self.i + word.len()) == Some(word) {
            self.i += word.len();
            Ok(())
        } else {
            Err("invalid JSON literal".to_string())
        }
    }

    fn string(&mut self) -> Result<String, String> {
        if self.peek() != Some(b'"') {
            return Err("expected string".to_string());
        }
        self.i += 1;
        let mut out = String::new();
        while self.i < self.s.len() {
            let c = self.s[self.i];
            self.i += 1;
            match c {
                b'"' => return Ok(out),
                b'\\' => {
                    let e = *self.s.get(self.i).ok_or("bad escape")?;
                    self.i += 1;
                    match e {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'b' => out.push('\u{0008}'),
                        b'f' => out.push('\u{000c}'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' => {
                            let hex = std::str::from_utf8(
                                self.s.get(self.i..self.i + 4).ok_or("bad \\u escape")?,
                            )
                            .map_err(|_| "bad \\u escape".to_string())?;
                            let cp = u32::from_str_radix(hex, 16)
                                .map_err(|_| "bad \\u hex".to_string())?;
                            self.i += 4;
                            out.push(char::from_u32(cp).ok_or("bad \\u codepoint")?);
                        }
                        _ => return Err("unknown escape".to_string()),
                    }
                }
                0..=0x1f => return Err("control character in string".to_string()),
                _ => {
                    // 按 UTF-8 字符边界推进：以当前字节为起点取一个完整 char。
                    let start = self.i - 1;
                    let rest = std::str::from_utf8(&self.s[start..])
                        .map_err(|_| "invalid utf8".to_string())?;
                    let ch = rest.chars().next().ok_or("invalid utf8")?;
                    out.push(ch);
                    self.i = start + ch.len_utf8();
                }
            }
        }
        Err("unterminated string".to_string())
    }

    fn number(&mut self) -> Result<J, String> {
        let start = self.i;
        while let Some(c) = self.peek() {
            if matches!(c, b'-' | b'+' | b'.' | b'e' | b'E' | b'0'..=b'9') {
                self.i += 1;
            } else {
                break;
            }
        }
        let text = std::str::from_utf8(&self.s[start..self.i])
            .map_err(|_| "bad number".to_string())?;
        // 拒绝 "1." / "1e" / "+" 等尾随不完整数字（f64 FromStr 会宽松接受）。
        if text.is_empty() || !self.s[self.i - 1].is_ascii_digit() {
            return Err("bad number".to_string());
        }
        // JSON 数字不允许前导零（0 本身 / 0.x 除外）。
        let digits = text.strip_prefix('-').unwrap_or(text);
        if digits.starts_with('0') && digits.len() > 1 && !digits.starts_with("0.") {
            return Err("leading zero in number".to_string());
        }
        let n: f64 = text.parse().map_err(|_| "bad number".to_string())?;
        Ok(J::Num(n))
    }

    fn array(&mut self) -> Result<J, String> {
        self.i += 1;
        let mut out = Vec::new();
        self.ws();
        if self.peek() == Some(b']') {
            self.i += 1;
            return Ok(J::Arr(out));
        }
        loop {
            out.push(self.value()?);
            self.ws();
            match self.peek() {
                Some(b',') => { self.i += 1; }
                Some(b']') => { self.i += 1; return Ok(J::Arr(out)); }
                _ => return Err("expected , or ]".to_string()),
            }
        }
    }

    fn object(&mut self) -> Result<J, String> {
        self.i += 1;
        let mut out: Vec<(String, J)> = Vec::new();
        self.ws();
        if self.peek() == Some(b'}') {
            self.i += 1;
            return Ok(J::Obj(out));
        }
        loop {
            self.ws();
            let k = self.string()?;
            self.ws();
            if self.peek() != Some(b':') {
                return Err("expected :".to_string());
            }
            self.i += 1;
            let v = self.value()?;
            out.push((k, v));
            self.ws();
            match self.peek() {
                Some(b',') => { self.i += 1; }
                Some(b'}') => { self.i += 1; return Ok(J::Obj(out)); }
                _ => return Err("expected , or }".to_string()),
            }
        }
    }
}

fn parse_json(s: &str) -> Result<J, String> {
    JsonParser::new(s).parse()
}

fn esc(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}

fn to_json(v: &J) -> String {
    match v {
        J::Null => "null".to_string(),
        J::Bool(b) => b.to_string(),
        J::Num(n) => {
            if n.fract() == 0.0 && n.is_finite() {
                format!("{}", *n as i64)
            } else {
                format!("{n}")
            }
        }
        J::Str(s) => format!("\"{}\"", esc(s)),
        J::Arr(a) => {
            let items: Vec<String> = a.iter().map(to_json).collect();
            format!("[{}]", items.join(","))
        }
        J::Obj(o) => {
            let items: Vec<String> = o
                .iter()
                .map(|(k, v)| format!("\"{}\":{}", esc(k), to_json(v)))
                .collect();
            format!("{{{}}}", items.join(","))
        }
    }
}

fn obj(fields: Vec<(&str, J)>) -> J {
    J::Obj(fields.into_iter().map(|(k, v)| (k.to_string(), v)).collect())
}

fn jstr(s: &str) -> J {
    J::Str(s.to_string())
}

fn jnum(n: usize) -> J {
    J::Num(n as f64)
}

// ============================================================================
// 二、JS 子集：词法 / AST / 递归下降解析
// ============================================================================

#[derive(Clone, Debug)]
enum Tok {
    Num(f64),
    Str(String),
    Ident(String),
    Op(String),
    LParen,
    RParen,
    LBracket,
    RBracket,
    Dot,
    Comma,
}

fn lex(expr: &str) -> Result<Vec<Tok>, String> {
    let b = expr.as_bytes();
    let mut i = 0usize;
    let mut out = Vec::new();
    while i < b.len() {
        let c = b[i];
        if c.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        match c {
            b'(' => { out.push(Tok::LParen); i += 1; }
            b')' => { out.push(Tok::RParen); i += 1; }
            b'[' => { out.push(Tok::LBracket); i += 1; }
            b']' => { out.push(Tok::RBracket); i += 1; }
            b'.' => { out.push(Tok::Dot); i += 1; }
            b',' => { out.push(Tok::Comma); i += 1; }
            b'"' | b'\'' => {
                let quote = c;
                i += 1;
                let mut s = String::new();
                while i < b.len() && b[i] != quote {
                    if b[i] == b'\\' {
                        i += 1;
                        let e = *b.get(i).ok_or("bad string escape")?;
                        s.push(match e {
                            b'n' => '\n', b'r' => '\r', b't' => '\t',
                            b'\\' => '\\', b'"' => '"', b'\'' => '\'',
                            _ => return Err("unsupported string escape".to_string()),
                        });
                        i += 1;
                    } else {
                        let rest = std::str::from_utf8(&b[i..])
                            .map_err(|_| "invalid utf8 in string".to_string())?;
                        let ch = rest.chars().next().ok_or("invalid utf8")?;
                        s.push(ch);
                        i += ch.len_utf8();
                    }
                }
                if i >= b.len() {
                    return Err("unterminated string literal".to_string());
                }
                i += 1;
                out.push(Tok::Str(s));
            }
            b'0'..=b'9' => {
                let start = i;
                while i < b.len() && (b[i].is_ascii_digit() || b[i] == b'.') {
                    i += 1;
                }
                let text = std::str::from_utf8(&b[start..i]).unwrap();
                let n: f64 = text.parse().map_err(|_| "bad number literal")?;
                out.push(Tok::Num(n));
            }
            b'=' | b'!' | b'>' | b'<' | b'&' | b'|' => {
                // 按字节判断双字符运算符，避免 `&expr[i..i+2]` 落在 UTF-8 多字节
                // 字符中间导致 panic（中文表达式必须如实报错，绝不能崩）。
                let next = b.get(i + 1).copied();
                let is_two = matches!(
                    (c, next),
                    (b'=', Some(b'='))
                        | (b'!', Some(b'='))
                        | (b'>', Some(b'='))
                        | (b'<', Some(b'='))
                        | (b'&', Some(b'&'))
                        | (b'|', Some(b'|'))
                );
                let op = if is_two {
                    String::from_utf8_lossy(&b[i..i + 2]).to_string()
                } else {
                    (c as char).to_string()
                };
                i += if is_two { 2 } else { 1 };
                out.push(Tok::Op(op));
            }
            _ => {
                if !(c.is_ascii_alphabetic() || c == b'_') {
                    return Err(format!("unexpected character '{}'", c as char));
                }
                let start = i;
                while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'_') {
                    i += 1;
                }
                out.push(Tok::Ident(expr[start..i].to_string()));
            }
        }
    }
    Ok(out)
}

#[derive(Clone, Debug)]
enum Seg {
    Key(String),
    Index(usize),
}

#[derive(Clone, Debug)]
enum Expr {
    Lit(J),
    Path(Vec<Seg>),
    Call(String, Vec<Expr>),
    Len(Box<Expr>),
    Not(Box<Expr>),
    Bin(String, Box<Expr>, Box<Expr>),
}

struct Parser {
    toks: Vec<Tok>,
    pos: usize,
}

impl Parser {
    fn peek(&self) -> Option<&Tok> {
        self.toks.get(self.pos)
    }

    fn bump(&mut self) -> Option<Tok> {
        let t = self.toks.get(self.pos).cloned();
        if t.is_some() {
            self.pos += 1;
        }
        t
    }

    fn parse(mut self) -> Result<Expr, String> {
        let e = self.parse_or()?;
        if self.pos != self.toks.len() {
            return Err(format!("unexpected trailing token at {}", self.pos));
        }
        Ok(e)
    }

    fn parse_or(&mut self) -> Result<Expr, String> {
        let mut left = self.parse_and()?;
        while matches!(self.peek(), Some(Tok::Op(o)) if o == "||") {
            self.bump();
            left = Expr::Bin("||".to_string(), Box::new(left), Box::new(self.parse_and()?));
        }
        Ok(left)
    }

    fn parse_and(&mut self) -> Result<Expr, String> {
        let mut left = self.parse_cmp()?;
        while matches!(self.peek(), Some(Tok::Op(o)) if o == "&&") {
            self.bump();
            left = Expr::Bin("&&".to_string(), Box::new(left), Box::new(self.parse_cmp()?));
        }
        Ok(left)
    }

    fn parse_cmp(&mut self) -> Result<Expr, String> {
        let mut left = self.parse_unary()?;
        while matches!(self.peek(), Some(Tok::Op(o))
            if matches!(o.as_str(), "==" | "!=" | ">" | "<" | ">=" | "<="))
        {
            let op = match self.bump() {
                Some(Tok::Op(o)) => o,
                _ => unreachable!(),
            };
            left = Expr::Bin(op, Box::new(left), Box::new(self.parse_unary()?));
        }
        Ok(left)
    }

    fn parse_unary(&mut self) -> Result<Expr, String> {
        if matches!(self.peek(), Some(Tok::Op(o)) if o == "!") {
            self.bump();
            return Ok(Expr::Not(Box::new(self.parse_unary()?)));
        }
        self.parse_primary()
    }

    fn parse_primary(&mut self) -> Result<Expr, String> {
        match self.bump() {
            Some(Tok::Num(n)) => Ok(Expr::Lit(J::Num(n))),
            Some(Tok::Str(s)) => Ok(Expr::Lit(J::Str(s))),
            Some(Tok::LParen) => {
                let e = self.parse_or()?;
                if !matches!(self.bump(), Some(Tok::RParen)) {
                    return Err("missing )".to_string());
                }
                Ok(e)
            }
            Some(Tok::Ident(name)) => {
                if matches!(self.peek(), Some(Tok::LParen)) {
                    self.bump();
                    let mut args = Vec::new();
                    if !matches!(self.peek(), Some(Tok::RParen)) {
                        loop {
                            args.push(self.parse_or()?);
                            match self.peek() {
                                Some(Tok::Comma) => { self.bump(); }
                                Some(Tok::RParen) => break,
                                _ => return Err("expected , or ) in call".to_string()),
                            }
                        }
                    }
                    if !matches!(self.bump(), Some(Tok::RParen)) {
                        return Err("missing ) in call".to_string());
                    }
                    return Ok(Expr::Call(name, args));
                }
                match name.as_str() {
                    "true" => return Ok(Expr::Lit(J::Bool(true))),
                    "false" => return Ok(Expr::Lit(J::Bool(false))),
                    "null" => return Ok(Expr::Lit(J::Null)),
                    _ => {}
                }
                let mut segs = vec![Seg::Key(name)];
                loop {
                    match self.peek() {
                        Some(Tok::Dot) => {
                            self.bump();
                            match self.bump() {
                                Some(Tok::Ident(k)) => {
                                    if k == "length" {
                                        return Ok(Expr::Len(Box::new(Expr::Path(segs))));
                                    }
                                    segs.push(Seg::Key(k));
                                }
                                _ => return Err("expected identifier after .".to_string()),
                            }
                        }
                        Some(Tok::LBracket) => {
                            self.bump();
                            let idx = match self.bump() {
                                Some(Tok::Num(n)) if n >= 0.0 && n.fract() == 0.0 => n as usize,
                                _ => return Err("array index must be a non-negative integer".to_string()),
                            };
                            if !matches!(self.bump(), Some(Tok::RBracket)) {
                                return Err("missing ]".to_string());
                            }
                            segs.push(Seg::Index(idx));
                        }
                        _ => break,
                    }
                }
                Ok(Expr::Path(segs))
            }
            other => Err(format!("unexpected token: {other:?}")),
        }
    }
}

fn compile(expr: &str) -> Result<Expr, String> {
    if expr.chars().count() > MAX_EXPR_CHARS {
        return Err("expression too long".to_string());
    }
    Parser { toks: lex(expr)?, pos: 0 }.parse()
}

// ============================================================================
// 三、求值（真实短路，无副作用、无网络、无任意 JS 执行）
// ============================================================================

fn resolve<'a>(root: &'a J, segs: &[Seg]) -> Option<&'a J> {
    let mut cur = root;
    for seg in segs {
        cur = match seg {
            Seg::Key(k) => cur.key(k)?,
            Seg::Index(i) => match cur {
                J::Arr(a) => a.get(*i)?,
                _ => return None,
            },
        };
    }
    Some(cur)
}

fn eval(e: &Expr, ctx: &J) -> Result<J, String> {
    match e {
        Expr::Lit(v) => Ok(v.clone()),
        Expr::Path(segs) => Ok(resolve(ctx, segs).cloned().unwrap_or(J::Null)),
        Expr::Len(inner) => {
            let v = eval(inner, ctx)?;
            let n = match v {
                J::Str(s) => s.chars().count(),
                J::Arr(a) => a.len(),
                J::Obj(o) => o.len(),
                _ => return Err("len/.length expects string, array or object".to_string()),
            };
            Ok(J::Num(n as f64))
        }
        Expr::Not(inner) => Ok(J::Bool(!eval(inner, ctx)?.truthy())),
        Expr::Bin(op, l, r) => {
            if op == "&&" {
                let lv = eval(l, ctx)?;
                if !lv.truthy() {
                    return Ok(J::Bool(false));
                }
                return Ok(J::Bool(eval(r, ctx)?.truthy()));
            }
            if op == "||" {
                let lv = eval(l, ctx)?;
                if lv.truthy() {
                    return Ok(J::Bool(true));
                }
                return Ok(J::Bool(eval(r, ctx)?.truthy()));
            }
            let lv = eval(l, ctx)?;
            let rv = eval(r, ctx)?;
            match op.as_str() {
                "==" => Ok(J::Bool(lv == rv)),
                "!=" => Ok(J::Bool(lv != rv)),
                ">" | "<" | ">=" | "<=" => {
                    let ord = match (&lv, &rv) {
                        (J::Num(a), J::Num(b)) => a.partial_cmp(b),
                        (J::Str(a), J::Str(b)) => Some(a.cmp(b)),
                        _ => return Err("ordering requires two numbers or two strings".to_string()),
                    };
                    let cmp = ord.ok_or("incomparable values")?;
                    use std::cmp::Ordering::*;
                    let yes = match op.as_str() {
                        ">" => cmp == Greater,
                        "<" => cmp == Less,
                        ">=" => cmp != Less,
                        "<=" => cmp != Greater,
                        _ => unreachable!(),
                    };
                    Ok(J::Bool(yes))
                }
                _ => Err(format!("unsupported operator {op}")),
            }
        }
        Expr::Call(name, args) => {
            let vals: Result<Vec<J>, String> = args.iter().map(|a| eval(a, ctx)).collect();
            let v = vals?;
            match name.as_str() {
                "len" => eval(&Expr::Len(Box::new(Expr::Lit(v.first().cloned().unwrap_or(J::Null)))), ctx),
                "lower" => match v.first() {
                    Some(J::Str(s)) => Ok(J::Str(s.to_lowercase())),
                    _ => Err("lower(string) expects a string".to_string()),
                },
                "contains" | "includes" => {
                    let hit = match (v.first(), v.get(1)) {
                        (Some(J::Str(hay)), Some(J::Str(needle))) => hay.contains(needle.as_str()),
                        (Some(J::Arr(a)), Some(x)) => a.contains(x),
                        _ => return Err("contains(haystack, needle) expects string/array".to_string()),
                    };
                    Ok(J::Bool(hit))
                }
                "startsWith" => match (v.first(), v.get(1)) {
                    (Some(J::Str(s)), Some(J::Str(p))) => Ok(J::Bool(s.starts_with(p.as_str()))),
                    _ => Err("startsWith(string, prefix)".to_string()),
                },
                "endsWith" => match (v.first(), v.get(1)) {
                    (Some(J::Str(s)), Some(J::Str(p))) => Ok(J::Bool(s.ends_with(p.as_str()))),
                    _ => Err("endsWith(string, suffix)".to_string()),
                },
                _ => Err(format!("unknown function {name} (JS 子集只提供纯函数，不执行任意代码)")),
            }
        }
    }
}

// ============================================================================
// 四、三个 op
// ============================================================================

fn field<'a>(obj: &'a J, key: &str) -> Result<&'a J, String> {
    obj.key(key).ok_or_else(|| format!("missing field: {key}"))
}

fn string_field(obj: &J, key: &str) -> Result<String, String> {
    match field(obj, key)? {
        J::Str(s) => Ok(s.clone()),
        _ => Err(format!("field {key} must be a string")),
    }
}

fn path_value(root: &J, path: &str) -> Result<(bool, J), String> {
    let mut segs = Vec::new();
    let mut buf = String::new();
    let chars: Vec<char> = path.chars().collect();
    let mut i = 0usize;
    while i < chars.len() {
        match chars[i] {
            '.' => {
                if !buf.is_empty() {
                    segs.push(Seg::Key(std::mem::take(&mut buf)));
                }
                i += 1;
            }
            '[' => {
                if !buf.is_empty() {
                    segs.push(Seg::Key(std::mem::take(&mut buf)));
                }
                let mut num = String::new();
                i += 1;
                while i < chars.len() && chars[i] != ']' {
                    num.push(chars[i]);
                    i += 1;
                }
                if i >= chars.len() {
                    return Err("unterminated [ in path".to_string());
                }
                let idx: usize = num.trim().parse().map_err(|_| "array index must be an integer")?;
                segs.push(Seg::Index(idx));
                i += 1;
            }
            c => {
                buf.push(c);
                i += 1;
            }
        }
    }
    if !buf.is_empty() {
        segs.push(Seg::Key(buf));
    }
    if segs.is_empty() {
        return Ok((true, root.clone()));
    }
    Ok(match resolve(root, &segs) {
        Some(v) => (true, v.clone()),
        None => (false, J::Null),
    })
}

fn op_expr_eval(p: &J) -> Result<J, String> {
    let expr = string_field(p, "expr")?;
    let ctx = p.key("context").cloned().unwrap_or(J::Obj(vec![]));
    let ast = compile(&expr)?;
    let value = eval(&ast, &ctx)?;
    Ok(obj(vec![
        ("value", value.clone()),
        ("type", jstr(value.type_name())),
        ("engine", jstr("agn-core/js-lite")),
        ("full_js_engine", J::Bool(false)),
    ]))
}

fn op_query_path(p: &J) -> Result<J, String> {
    let path = string_field(p, "path")?;
    let data = p.key("data").cloned().ok_or("missing field: data")?;
    let (found, value) = path_value(&data, &path)?;
    Ok(obj(vec![
        ("found", J::Bool(found)),
        ("value", value.clone()),
        ("type", jstr(value.type_name())),
        ("path", jstr(&path)),
    ]))
}

fn op_search_text(p: &J) -> Result<J, String> {
    let text = string_field(p, "text")?;
    let expr = string_field(p, "expr")?;
    let ast = compile(&expr)?;
    let max_matches = match p.key("max_matches") {
        Some(J::Num(n)) if *n >= 0.0 => (*n as usize).min(MAX_MATCHES),
        _ => MAX_MATCHES,
    };
    let mut matches: Vec<J> = Vec::new();
    let mut total = 0usize;
    let lines: Vec<&str> = text.split('\n').take(MAX_LINES).collect();
    for (idx, line) in lines.iter().enumerate() {
        let lower = line.to_lowercase();
        let ctx = obj(vec![
            ("line", jnum(idx + 1)),
            ("text", jstr(line)),
            ("lower", jstr(&lower)),
            ("len", J::Num(line.chars().count() as f64)),
        ]);
        if eval(&ast, &ctx)?.truthy() {
            total += 1;
            if matches.len() < max_matches {
                matches.push(obj(vec![
                    ("line", jnum(idx + 1)),
                    ("text", jstr(line)),
                ]));
            }
        }
    }
    Ok(obj(vec![
        ("matches", J::Arr(matches)),
        ("total", jnum(total)),
        ("truncated", J::Bool(total > max_matches)),
        ("lines_scanned", jnum(lines.len())),
        ("engine", jstr("agn-core/js-lite")),
    ]))
}

fn ok_data(op: &str, data: &J) -> String {
    format!("{{\"ok\":true,\"op\":\"{}\",\"data\":{}}}", esc(op), to_json(data))
}

fn fail(op: &str, err: &str) -> String {
    format!("{{\"ok\":false,\"op\":\"{}\",\"error\":\"{}\"}}", esc(op), esc(err))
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
    if !matches!(parsed, J::Obj(_)) {
        return Some(fail(op, "payload must be a JSON object"));
    }
    let computed: Result<J, String> = match op {
        "js.expr.eval" => op_expr_eval(&parsed),
        "js.query.path" => op_query_path(&parsed),
        "js.search.text" => op_search_text(&parsed),
        _ => return None,
    };
    Some(match computed {
        Ok(data) => ok_data(op, &data),
        Err(e) => fail(op, &e),
    })
}

// ============================================================================
// 五、单元测试
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    fn data(op: &str, payload: &str) -> String {
        let r = dispatch(op, payload).expect("op dispatched");
        assert!(r.contains("\"ok\":true"), "unexpected failure: {r}");
        r
    }

    #[test]
    fn ops_are_three_and_dispatchable() {
        assert_eq!(OPS.len(), 3);
        assert!(dispatch("no.such.op", "{}").is_none());
        for op in OPS {
            assert!(dispatch(op, "{}").is_some());
        }
    }

    #[test]
    fn expr_literals_and_logic_short_circuit() {
        assert!(data("js.expr.eval", "{\"expr\":\"true && !false\"}")
            .contains("\"value\":true"));
        assert!(data("js.expr.eval", "{\"expr\":\"false && noSuchFn(1)\"}")
            .contains("\"value\":false"), "&& 必须短路，不求值右侧");
        assert!(data("js.expr.eval", "{\"expr\":\"true || noSuchFn(1)\"}")
            .contains("\"value\":true"), "|| 必须短路");
        assert!(data("js.expr.eval", "{\"expr\":\"2 > 1 && 3 <= 3\"}")
            .contains("\"value\":true"));
    }

    #[test]
    fn expr_path_index_and_length() {
        let p = "{\"expr\":\"user.tags[1] == 'beta' && user.name.length > 2\",\"context\":{\"user\":{\"name\":\"Ada\",\"tags\":[\"alpha\",\"beta\"]}}}";
        assert!(data("js.expr.eval", p).contains("\"value\":true"));
        assert!(data("js.expr.eval", "{\"expr\":\"len('中文abc')\"}")
            .contains("\"value\":5"));
    }

    #[test]
    fn expr_missing_path_is_null_not_fabricated() {
        assert!(data("js.expr.eval", "{\"expr\":\"a.b == null\"}")
            .contains("\"value\":true"));
    }

    #[test]
    fn expr_builtin_functions() {
        assert!(data("js.expr.eval", "{\"expr\":\"contains(lower('Hello World'), 'world')\"}")
            .contains("\"value\":true"));
        assert!(data("js.expr.eval", "{\"expr\":\"startsWith('agn-core', 'agn')\"}")
            .contains("\"value\":true"));
        // 数组通过 context 传入（子集表达式不含数组字面量语法，如实标注能力边界）。
        assert!(data("js.expr.eval", "{\"expr\":\"includes(a, 2)\",\"context\":{\"a\":[1,2,3]}}")
            .contains("\"value\":true"));
    }

    #[test]
    fn expr_rejects_arbitrary_js_and_bad_syntax() {
        assert!(dispatch("js.expr.eval", "{\"expr\":\"while(true){}\"}")
            .unwrap()
            .contains("\"ok\":false"));
        assert!(dispatch("js.expr.eval", "{\"expr\":\"fetch('http://x')\"}")
            .unwrap()
            .contains("unknown function"));
        assert!(dispatch("js.expr.eval", "{\"expr\":\"1 +\"}")
            .unwrap()
            .contains("\"ok\":false"));
    }

    #[test]
    fn expr_ordering_rejects_mixed_types() {
        let r = dispatch("js.expr.eval", "{\"expr\":\"'3' > 2\"}").unwrap();
        assert!(r.contains("\"ok\":false") && r.contains("ordering requires"));
    }

    #[test]
    fn query_path_found_and_missing() {
        let p = "{\"path\":\"a.b[1].c\",\"data\":{\"a\":{\"b\":[{\"c\":0},{\"c\":\"命中\"}]}}}";
        let r = data("js.query.path", p);
        assert!(r.contains("\"found\":true") && r.contains("命中"));
        let m = dispatch("js.query.path", "{\"path\":\"a.no\",\"data\":{\"a\":{}}}").unwrap();
        assert!(m.contains("\"found\":false"));
    }

    #[test]
    fn query_path_empty_means_whole_document() {
        let r = data("js.query.path", "{\"path\":\"\",\"data\":{\"x\":1}}");
        assert!(r.contains("\"found\":true") && r.contains("\"x\":1"));
    }

    #[test]
    fn search_text_filters_lines_by_expression() {
        let p = "{\"text\":\"alpha\\nERROR beta\\nok\\nERROR gamma\",\"expr\":\"contains(lower, 'error') && line > 1\",\"max_matches\":10}";
        let r = data("js.search.text", p);
        assert!(r.contains("\"total\":2"), "r={r}");
        assert!(r.contains("ERROR beta") && r.contains("ERROR gamma"));
        assert!(r.contains("\"lines_scanned\":4"));
    }

    #[test]
    fn search_text_respects_max_matches_and_truncates() {
        let p = "{\"text\":\"hit\\nhit\\nhit\",\"expr\":\"text == 'hit'\",\"max_matches\":1}";
        let r = data("js.search.text", p);
        assert!(r.contains("\"total\":3") && r.contains("\"truncated\":true"));
        assert_eq!(r.matches("\"line\":").count(), 1);
    }

    #[test]
    fn search_text_bad_expression_fails_honestly() {
        let r = dispatch("js.search.text", "{\"text\":\"a\",\"expr\":\"1 >\"}").unwrap();
        assert!(r.contains("\"ok\":false"));
    }

    #[test]
    fn top_level_non_object_payload_rejected() {
        for op in OPS {
            let r = dispatch(op, "[]").unwrap();
            assert!(r.contains("\"ok\":false") && r.contains("payload must be a JSON object"));
        }
    }

    #[test]
    fn oversized_payload_rejected() {
        let big = "x".repeat(MAX_PAYLOAD_BYTES + 1);
        let r = dispatch("js.expr.eval", &format!("{{\"expr\":\"{big}\"}}")).unwrap();
        assert!(r.contains("payload too large"));
    }

    #[test]
    fn json_parser_handles_unicode_escapes_and_roundtrip() {
        let v = parse_json("{\"s\":\"中文\\\"q\\n\",\"u\":\"\\u4e2d\",\"n\":2,\"b\":true,\"z\":null,\"a\":[1,[],{}]}")
            .expect("parse");
        assert_eq!(v.key("u"), Some(&J::Str("中".to_string())));
        assert_eq!(v.key("s"), Some(&J::Str("中文\"q\n".to_string())));
        assert_eq!(parse_json(&to_json(&v)).unwrap(), v);
    }

    #[test]
    fn json_parser_rejects_malformed() {
        for bad in ["01", "1.", "{\"a\":}", "\"unterminated", "{\"a\":1} trailing", "\"\\x\""] {
            assert!(parse_json(bad).is_err(), "should reject {bad}");
        }
    }

    #[test]
    fn dispatch_never_panics_on_hostile_input() {
        let inputs = ["", "null", "[", "{\"expr\":", "{\"expr\":\"'\"}",
                      "{\"expr\":\"a[999999999999999999999]\"}"];
        for op in OPS {
            for p in inputs {
                let r = dispatch(op, p).unwrap();
                assert!(r.starts_with('{') && r.ends_with('}'), "r={r}");
                assert!(r.contains("\"op\":"));
            }
        }
    }
}

//! agn-core —— AGN Studios Rust 核心层（方案 B）。
//!
//! 定位：只承担性能敏感 / 密码学 / 编码 / 流解析等原语，通过稳定 C ABI 暴露；
//! Dart/shelf 仍是 REST/SSE 编排层。所有导出函数：
//!   * 不 panic 跨 FFI 边界（release `panic = "abort"` + 入参全校验）
//!   * 不接受所有权不明的内存（返回的字符串一律由 `agn_string_free` 释放）
//!   * 出错时返回空指针 / 0 / `ok:false`，并把原因写进 `agn_last_error()`
//!
//! 线程安全：`LAST_ERROR` 为 thread-local，其余函数无共享可变状态。

mod crypto;
mod text;

use std::cell::RefCell;
use std::ffi::{c_char, CStr, CString};
use std::time::Instant;

const VERSION: &str = "1.4.27";
pub const ABI_VERSION: u32 = 1;

thread_local! {
    static LAST_ERROR: RefCell<String> = const { RefCell::new(String::new()) };
}

fn set_err(s: impl Into<String>) {
    LAST_ERROR.with(|e| *e.borrow_mut() = s.into());
}

fn clear_err() {
    LAST_ERROR.with(|e| e.borrow_mut().clear());
}

fn take_err() -> String {
    LAST_ERROR.with(|e| {
        let s = e.borrow().clone();
        e.borrow_mut().clear();
        s
    })
}

/// 把 Rust String 交给调用方；调用方必须 `agn_string_free`。
fn out_string(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(c) => c.into_raw(),
        Err(_) => {
            set_err("output contains interior NUL");
            std::ptr::null_mut()
        }
    }
}

/// 读取 C 字符串参数；null / 非法 UTF-8 都会被安全拒绝。
unsafe fn arg_str<'a>(p: *const c_char) -> Option<&'a str> {
    if p.is_null() {
        set_err("null pointer argument");
        return None;
    }
    match CStr::from_ptr(p).to_str() {
        Ok(s) => Some(s),
        Err(_) => {
            set_err("argument is not valid UTF-8");
            None
        }
    }
}

fn err_json(msg: &str) -> String {
    format!("{{\"ok\":false,\"error\":\"{}\"}}", text::json_escape(msg))
}

// ---------------------------------------------------------------- C ABI

/// 返回版本字符串（调用方 free）。
#[no_mangle]
pub extern "C" fn agn_version() -> *mut c_char {
    clear_err();
    out_string(VERSION.to_string())
}

/// ABI 版本号，Dart 侧据此决定是否可用。
#[no_mangle]
pub extern "C" fn agn_abi_version() -> u32 {
    ABI_VERSION
}

/// 中英混合 token 估算。出错返回 0。
/// # Safety
///
/// 指针参数必须为 `null` 或指向存活的、以 NUL 结尾的合法 C 字符串；悬垂指针、
/// 非 NUL 结尾缓冲区与并发释放均属未定义行为。`null` 与非法 UTF-8 会被安全拒绝。
/// 返回的非空字符串指针必须且仅能由 `agn_string_free` 释放一次。
#[no_mangle]
pub unsafe extern "C" fn agn_token_estimate(p: *const c_char) -> u64 {
    clear_err();
    match arg_str(p) {
        Some(s) => text::token_estimate(s),
        None => 0,
    }
}

/// 归并一整块 SSE 文本为结构化 JSON（调用方 free）。
/// # Safety
///
/// 指针参数必须为 `null` 或指向存活的、以 NUL 结尾的合法 C 字符串；悬垂指针、
/// 非 NUL 结尾缓冲区与并发释放均属未定义行为。`null` 与非法 UTF-8 会被安全拒绝。
/// 返回的非空字符串指针必须且仅能由 `agn_string_free` 释放一次。
#[no_mangle]
pub unsafe extern "C" fn agn_sse_collect(p: *const c_char) -> *mut c_char {
    clear_err();
    match arg_str(p) {
        Some(s) => out_string(text::sse_collect(s)),
        None => out_string(err_json(&take_err())),
    }
}

/// # Safety
///
/// 指针参数必须为 `null` 或指向存活的、以 NUL 结尾的合法 C 字符串；悬垂指针、
/// 非 NUL 结尾缓冲区与并发释放均属未定义行为。`null` 与非法 UTF-8 会被安全拒绝。
/// 返回的非空字符串指针必须且仅能由 `agn_string_free` 释放一次。
#[no_mangle]
pub unsafe extern "C" fn agn_sha256_hex(p: *const c_char) -> *mut c_char {
    clear_err();
    match arg_str(p) {
        Some(s) => out_string(crypto::sha256_hex(s.as_bytes())),
        None => std::ptr::null_mut(),
    }
}

/// # Safety
///
/// 指针参数必须为 `null` 或指向存活的、以 NUL 结尾的合法 C 字符串；悬垂指针、
/// 非 NUL 结尾缓冲区与并发释放均属未定义行为。`null` 与非法 UTF-8 会被安全拒绝。
/// 返回的非空字符串指针必须且仅能由 `agn_string_free` 释放一次。
#[no_mangle]
pub unsafe extern "C" fn agn_hmac_sha256_hex(k: *const c_char, m: *const c_char) -> *mut c_char {
    clear_err();
    let (Some(key), Some(msg)) = (arg_str(k), arg_str(m)) else {
        return std::ptr::null_mut();
    };
    out_string(crypto::hmac_sha256_hex(key.as_bytes(), msg.as_bytes()))
}

/// # Safety
///
/// 指针参数必须为 `null` 或指向存活的、以 NUL 结尾的合法 C 字符串；悬垂指针、
/// 非 NUL 结尾缓冲区与并发释放均属未定义行为。`null` 与非法 UTF-8 会被安全拒绝。
/// 返回的非空字符串指针必须且仅能由 `agn_string_free` 释放一次。
#[no_mangle]
pub unsafe extern "C" fn agn_base64_encode(p: *const c_char) -> *mut c_char {
    clear_err();
    match arg_str(p) {
        Some(s) => out_string(text::b64_encode(s.as_bytes())),
        None => std::ptr::null_mut(),
    }
}

/// 返回 `{"ok":true,"utf8":"...","bytes":N}`；非 UTF-8 时 utf8 为 null。
/// # Safety
///
/// 指针参数必须为 `null` 或指向存活的、以 NUL 结尾的合法 C 字符串；悬垂指针、
/// 非 NUL 结尾缓冲区与并发释放均属未定义行为。`null` 与非法 UTF-8 会被安全拒绝。
/// 返回的非空字符串指针必须且仅能由 `agn_string_free` 释放一次。
#[no_mangle]
pub unsafe extern "C" fn agn_base64_decode(p: *const c_char) -> *mut c_char {
    clear_err();
    let Some(s) = arg_str(p) else {
        return out_string(err_json(&take_err()));
    };
    match text::b64_decode(s) {
        Some(bytes) => {
            let n = bytes.len();
            let utf8 = String::from_utf8(bytes).ok();
            let body = match utf8 {
                Some(v) => format!(
                    "{{\"ok\":true,\"utf8\":\"{}\",\"bytes\":{}}}",
                    text::json_escape(&v),
                    n
                ),
                None => format!("{{\"ok\":true,\"utf8\":null,\"bytes\":{},\"note\":\"binary\"}}", n),
            };
            out_string(body)
        }
        None => out_string(err_json("invalid base64")),
    }
}

/// 返回 16 位小写 hex 的 FNV-1a 64 指纹（调用方 free）。
/// # Safety
///
/// 指针参数必须为 `null` 或指向存活的、以 NUL 结尾的合法 C 字符串；悬垂指针、
/// 非 NUL 结尾缓冲区与并发释放均属未定义行为。`null` 与非法 UTF-8 会被安全拒绝。
/// 返回的非空字符串指针必须且仅能由 `agn_string_free` 释放一次。
#[no_mangle]
pub unsafe extern "C" fn agn_fnv1a64_hex(p: *const c_char) -> *mut c_char {
    clear_err();
    match arg_str(p) {
        Some(s) => out_string(format!("{:016x}", text::fnv1a64(s.as_bytes()))),
        None => std::ptr::null_mut(),
    }
}

/// # Safety
///
/// 指针参数必须为 `null` 或指向存活的、以 NUL 结尾的合法 C 字符串；悬垂指针、
/// 非 NUL 结尾缓冲区与并发释放均属未定义行为。`null` 与非法 UTF-8 会被安全拒绝。
/// 返回的非空字符串指针必须且仅能由 `agn_string_free` 释放一次。
#[no_mangle]
pub unsafe extern "C" fn agn_crc32(p: *const c_char) -> u32 {
    clear_err();
    match arg_str(p) {
        Some(s) => text::crc32(s.as_bytes()),
        None => 0,
    }
}

/// 健康信息（调用方 free），供 `/api/rust` 与启动日志使用。
#[no_mangle]
pub extern "C" fn agn_health_json() -> *mut c_char {
    clear_err();
    out_string(format!(
        "{{\"ok\":true,\"engine\":\"agn-core\",\"version\":\"{}\",\"abi\":{},\"capabilities\":[\"token_estimate\",\"sse_collect\",\"sha256\",\"hmac_sha256\",\"base64\",\"fnv1a64\",\"crc32\",\"bench\"]}}",
        VERSION, ABI_VERSION
    ))
}

/// 微基准：返回 iters 次调用的耗时（微秒）。name ∈ token/sha256/sse/base64。
/// # Safety
///
/// 指针参数必须为 `null` 或指向存活的、以 NUL 结尾的合法 C 字符串；悬垂指针、
/// 非 NUL 结尾缓冲区与并发释放均属未定义行为。`null` 与非法 UTF-8 会被安全拒绝。
/// 返回的非空字符串指针必须且仅能由 `agn_string_free` 释放一次。
#[no_mangle]
pub unsafe extern "C" fn agn_bench(name: *const c_char, iters: u64) -> u64 {
    clear_err();
    let Some(which) = arg_str(name) else {
        return 0;
    };
    let n = iters.min(2_000_000);
    let start = Instant::now();
    match which {
        "token" => {
            let sample = "AGN Studios 中文与 English mixed 123456，性能基线 bench。";
            let mut acc = 0u64;
            for _ in 0..n {
                acc = acc.wrapping_add(text::token_estimate(sample));
            }
            std::hint::black_box(acc);
        }
        "sha256" => {
            let mut acc = 0u8;
            for _ in 0..n {
                acc ^= crypto::sha256(b"agn-benchmark-payload")[0];
            }
            std::hint::black_box(acc);
        }
        "sse" => {
            let sample = "data: {\"choices\":[{\"delta\":{\"content\":\"hello 世界\"}}]}\n";
            let mut acc = 0usize;
            for _ in 0..n {
                acc += text::sse_collect(sample).len();
            }
            std::hint::black_box(acc);
        }
        "base64" => {
            let mut acc = 0usize;
            for _ in 0..n {
                acc += text::b64_encode(b"agn-benchmark-payload").len();
            }
            std::hint::black_box(acc);
        }
        _ => {
            set_err("unknown bench name");
            return 0;
        }
    }
    start.elapsed().as_micros() as u64
}

/// 取最后一次错误并清空（调用方 free）；无错误时返回空串。
#[no_mangle]
pub extern "C" fn agn_last_error() -> *mut c_char {
    out_string(take_err())
}

/// 释放由本库返回的所有字符串。传入 null 安全。
///
/// # Safety
///
/// `p` 必须是本库 `agn_*` 函数返回的、由 `CString::into_raw` 产生且尚未释放的指针，
/// 或 `null`。传入其它来源的指针、已释放的指针，或释放后再次使用，均属未定义行为。
#[no_mangle]
pub unsafe extern "C" fn agn_string_free(p: *mut c_char) {
    if !p.is_null() {
        drop(CString::from_raw(p));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    fn c(s: &str) -> CString {
        CString::new(s).unwrap()
    }

    unsafe fn take(p: *mut c_char) -> String {
        assert!(!p.is_null(), "unexpected null: {}", take_err());
        let s = CStr::from_ptr(p).to_string_lossy().into_owned();
        agn_string_free(p);
        s
    }

    #[test]
    fn abi_version_and_health() {
        assert_eq!(agn_abi_version(), 1);
        let h = unsafe { take(agn_health_json()) };
        assert!(h.contains("agn-core"));
        assert!(h.contains("\"abi\":1"));
    }

    #[test]
    fn token_through_abi() {
        unsafe {
            assert_eq!(agn_token_estimate(c("中文").as_ptr()), 2);
            assert_eq!(agn_token_estimate(std::ptr::null()), 0);
            assert!(!take(agn_last_error()).is_empty());
        }
    }

    #[test]
    fn sse_through_abi() {
        unsafe {
            let j = take(agn_sse_collect(c(
                "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\ndata: [DONE]",
            ).as_ptr()));
            assert!(j.contains("你好"));
            assert!(j.contains("\"done\":true"));
        }
    }

    #[test]
    fn crypto_through_abi() {
        unsafe {
            let h = take(agn_sha256_hex(c("abc").as_ptr()));
            assert_eq!(h, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
            let m = take(agn_hmac_sha256_hex(c("key").as_ptr(), c("msg").as_ptr()));
            assert_eq!(m.len(), 64);
            let f = take(agn_fnv1a64_hex(c("agn").as_ptr()));
            assert_eq!(f.len(), 16);
            assert_eq!(agn_crc32(c("123456789").as_ptr()), 0xcbf43926);
        }
    }

    #[test]
    fn base64_through_abi() {
        unsafe {
            let e = take(agn_base64_encode(c("AGN 中文").as_ptr()));
            let d = take(agn_base64_decode(c(&e).as_ptr()));
            assert!(d.contains("AGN 中文"), "decode={d}");
            let bad = take(agn_base64_decode(c("***").as_ptr()));
            assert!(bad.contains("\"ok\":false"));
        }
    }

    #[test]
    fn bench_and_error_handling() {
        unsafe {
            assert!(agn_bench(c("token").as_ptr(), 200) > 0);
            assert_eq!(agn_bench(c("nope").as_ptr(), 10), 0);
            assert!(!take(agn_last_error()).is_empty());
            agn_string_free(std::ptr::null_mut()); // 必须安全
        }
    }
}

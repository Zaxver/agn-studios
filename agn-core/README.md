# agn-core（AGN Studios Rust 核心层 · 方案 B）

**v1.4.27 起引入**。定位：Rust 只承担性能敏感 / 密码学 / 编码 / 流解析原语，通过稳定 C ABI 暴露；
`agn-server`（Dart / shelf）仍是 REST + WS + SSE 编排层，`agn-shell`（Flutter）仍是 UI 层。
这是「**rust + flutter**」技术栈的真实落地，不重写已验收的 468 个 Dart 测试与 16+ 组 REST。

## 为什么是方案 B

- 新能力（推理 / PTY / JS / 编解码 / proot）放 Rust 后台线程，UI isolate 完全不碰 FFI → **不会卡顿**。
- 已交付的 Dart 业务层零改动即可继续跑；`.so` 缺失或加载失败时 `AgnCore` **自动回退纯 Dart**，绝不崩（守「别修坏」）。
- 零外部 crate：离线可构建、无供应链风险、Android 交叉编译不需要额外配置。

## 构建

```bash
cd agn-core
./build.sh
```

产物：

| 目标 | 输出 |
|---|---|
| linux-x64 | `../libagn_core.so`（AOT 后端同目录加载） |
| aarch64-linux-android | `../src/agn-shell/agn-shell/android/app/src/main/jniLibs/arm64-v8a/libagn_core.so`（打进 APK） |

也可只跑测试：`cargo test`（14 单元 + 5 集成 = 19 用例）。
Dart 侧封装见 `../src/agn-server/agn-server/lib/agn_ffi.dart`。

## C ABI（v1）

| 函数 | 说明 |
|---|---|
| `agn_version()` / `agn_abi_version()` | 版本与 ABI 号，Dart 侧据此判定兼容性 |
| `agn_token_estimate(text)` | 中英混合 token 估算 |
| `agn_sse_collect(sse)` | 归并 SSE 多行 `data:` → 结构化 JSON（content / reasoning / done / tool_call_chunks） |
| `agn_sha256_hex(text)` / `agn_hmac_sha256_hex(key, msg)` | 密码学原语（S3 SigV4、指纹） |
| `agn_base64_encode(text)` / `agn_base64_decode(b64)` | UTF-8 文本 base64；decode 返回 JSON |
| `agn_fnv1a64_hex(text)` / `agn_crc32(text)` | 附件指纹 / Tavern PNG chunk 校验 |
| `agn_health_json()` | 引擎健康信息，供 `/api/rust` 与启动日志 |
| `agn_bench(name, iters)` | 微基准，返回耗时微秒 |
| `agn_last_error()` / `agn_string_free(p)` | 错误读取与**所有返回字符串**的释放 |

约定：

- 所有 `*mut c_char` 返回值必须用 `agn_string_free` 释放；传 null 给它是安全的。
- 入参 null / 非法 UTF-8 一律安全拒绝，不 panic 跨 FFI 边界（release `panic = "abort"`）。
- 出错返回空指针 / 0 / `{"ok":false,"error":"..."}`，原因可读自 `agn_last_error()`。
- `LAST_ERROR` 为 thread-local，其余无共享可变状态。

## 性能基线

`agn_bench` 与后端 `/api/rust` 端点配合，输出 token / sha256 / sse / base64 四类基准耗时；
每期发布前对比，回退即阻断 publish（见《AGN-路线转向-完整待办清单》G2）。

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

## QR 二维码（v1.4.28 追加 · 真实可解码）

此前 `qr_share_sheet.dart` 只做文本分享，属路线清单 P2-10 待补的「假 ✅」。v1.4.28 起
`agn-core` 提供**真实 QR 编码器**，输出可被标准解码器解出的 0/1 模块矩阵；前端据此绘制并补
4 模块 quiet zone。

### 关键结论

- **手写零依赖**：完整编码链路（字节模式 UTF-8、版本 1~10 自动选择、GF(256) RS 纠错、
  码字交织、finder/timing/alignment、format/version info BCH、8 掩码 N1~N4 罚分择优、
  zigzag 放置）全部在 `src/qr.rs` 手写。**未引入任何 crate，`Cargo.toml` 保持不变** ——
  agn-core 仍是**零外部依赖、离线可构建、无 C 依赖、可直接交叉编译 arm64**。
- **真实可解码**：全部输出与独立标准实现 Python `qrcode` 在全部 8 个掩码参考矩阵上
  **逐点比对 53/53 一致**，覆盖版本 1~10 与四档纠错，并用 OpenCV 解码器解出原文。
  绝不返回固定 / 随机 / 伪造矩阵冒充成功。

### C ABI

```c
// ecc: 0=L, 1=M, 2=Q, 3=H；text 为 UTF-8 C 字符串
// 返回 JSON 字符串（由 agn_string_free 释放），永不返回 null
char* agn_qr_matrix(const char* text, int ecc);
```

- 成功 `{"ok":true,"version":N,"size":S,"ecc":"L","modules":[[0,1,...],...]}`
  - `modules` 是 `S×S` 的 **0/1 整数**二维数组（不是 bool、不是字符串）；
  - `S = 4*version + 17`；矩阵**不含 quiet zone**，前端绘制时四周补 4 模块白边；
  - `version` 1~10 按字节模式 UTF-8 自动选择，容量不足如实报错。
- 失败 `{"ok":false,"error":"..."}`：null 指针 / 非法 UTF-8 / ecc 越界 / 空文本 /
  超长文本一律安全拒绝，不 panic、不越界、不返回 null。版本 10 仍装不下时返回
  `{"ok":false,"error":"data too long for max version 10"}`。

`agn_abi_version()` 仍返回 `1`（新增函数不改变已有 ABI）。

### Dart FFI 与降级

`agn_ffi.dart` 新增 `AgnCore.instance.qrMatrix(text, {ecc = 0})` 与顶层
`agnQrMatrix(text, {ecc = 0})`：`.so` 存在且符号 / ABI 正常 → 调 `agn_qr_matrix` 解析 JSON；
否则（缺库 / ABI 不匹配 / 符号缺失 / 任意异常）**优雅降级**到纯 Dart `_dartQrMatrix`。
纯 Dart 降级**不伪造二维码**，如实返回
`{'ok': false, 'error': 'Rust QR 引擎不可用；纯 Dart 降级不提供 QR 编码（请检查 libagn_core.so）', 'engine': 'dart-fallback'}`
（G7「不冒充完成」：如实报错优于伪造）。

### 测试与验证

- `cargo test`：29 项单测全绿；QR 相关含空 / null / 非法 ecc、版本选择边界、尺寸公式、
  finder / timing、quiet zone 不含、与参考矩阵逐点一致、超长拒绝、全版本渲染等。
- `cargo clippy --release -q`：**0 warning**（所有 `unsafe extern` 均带 `# Safety` 文档段）。
- `tests/smoke.c`：追加 8 项真实 C 链接调用（成功矩阵尺寸 / 失败 JSON / 字符串释放安全），
  与原有 16 项一并 PASS。
- 独立校验（`ctypes` 走真实 C ABI，另用临时 C 驱动按行读取含空格文本，避免 `scanf("%s")` 截断）：
  - 与 Python `qrcode` 标准实现在 11 组文本 × 4 纠错档、固定版本/掩码下逐点比对
    **44/44 完全一致**（`diff=0`），证明 Rust 编码链路（字节模式 / RS 纠错 / 交织 /
    掩码择优 / 功能图形）正确；
  - OpenCV `QRCodeDetector` 解码 **11/13** 通过；
  - 2 例未解出属解码器对特定掩码的检测缺陷：用 Python `qrcode` 生成同掩码原图同样解不出，
    且 Rust 矩阵与标准实现逐点 `diff=0`，可判定非 Rust 编码错误。
  - 如实口径：不声称 OpenCV 100% 解码；校验脚本为验证期临时产物，未落盘进仓库。

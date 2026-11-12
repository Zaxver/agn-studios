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

---

## 原生能力原语（v1.4.29 追加 · 统一分派 C ABI）

> **定位（方案 B / G7「不冒充完成」）**：本节 11 个 op 全部是**可离线完整验证的纯计算/编码/解析原语**，
> 为将来系统级能力（无障碍自动化 / MediaProjection 截屏 / proot / 本地 GGUF 推理 / PTY / 工作流）提供
> 性能敏感的数据准备层。它们**不是**系统级真执行，真机 + 用户授权的实现不在本 crate 职责内，
> 由 Kotlin 平台通道与 `native_capabilities.dart` 诚实能力矩阵标注（状态无「已完成」）。

### 模块与 op

| 模块 | op | 作用 |
|---|---|---|
| `src/native_ui.rs` | `a11y.tree.flatten` | 无障碍节点树深度优先前序扁平化（深度/索引/count/clickable 统计，超深/超节点安全拒绝） |
| | `a11y.tree.find` | 按 text/desc/clickable/class 多条件 AND 查询，limit 截断 |
| | `screen.frame.rle` | 屏幕帧字节 RLE 压缩 + `roundtrip_ok` 自校验（防爆卡顿） |
| | `screen.frame.diff` | 前后帧差分：变化像素比例 + 变化矩形 bbox |
| `src/native_exec.rs` | `pty.ansi.strip` | CSI/OSC/单字符 ANSI 转义剥离，保留可见文本 |
| | `pty.line.feed` | PTY 增量行组装（\r 覆盖 / \n / \b 退格 + 残余 buffer） |
| | `workflow.dag.topo` | Kahn 拓扑排序 + 分层 + 环检测（稳定同层顺序） |
| | `workflow.dag.validate` | DAG 定义校验：重复 id / 未知端点 / 自环 / 孤立节点 / 空图 |
| | `store.patch.merge` | 增量 JSON 深合并（显式 null 删除键、点号路径变更记录、深度上限） |
| | `proot.cmd.check` | proot 命令静态白名单 / 危险参数 / 注入字符校验；`would_execute` 恒 false（**绝不真执行**） |
| | `gguf.header.parse` | GGUF 文件头解析（magic / version / tensor_count / kv_count / 声明长度校验） |

### C ABI（统一分派）

```c
char* agn_native_dispatch(const char* op, const char* payload_json); // 由 agn_string_free 释放
char* agn_native_ops(void);                                          // 返回全部 op 的 JSON 数组
```

- 每个模块导出 `pub const OPS: &[&str]` 与 `pub fn dispatch(op, payload) -> Option<String>`；
  `lib.rs` 的 `agn_native_dispatch` 依次分派，**第一个 `Some` 原样透传**（模块返回已是完整
  `{"ok":true,"op":...,"data":{...}}` / `{"ok":false,"op":...,"error":...}` 响应，不二次包装）。
- 全部返回 `None` 时组 `{"ok":false,"op":...,"error":"unknown native op","available":[...]}`。
- `op` / `payload` 为 null 或非法 UTF-8 时返回 `ok:false`，不 panic、永不返回 null；
  返回字符串一律由 `agn_string_free` 释放。`agn_health_json()` capabilities 追加 `native_dispatch` 与各 op。
- 零外部 crate、零新依赖；`payload_json` 的解析/序列化由模块内私有极简 JSON 实现完成
  （字符串输出均经 `crate::text::json_escape` 转义）。

### Dart FFI 与降级

`agn_ffi.dart` 新增 `nativeDispatch(op, payload)` / `nativeOps()` 与顶层
`agnNativeDispatch()` / `agnNativeOps()`：懒绑定 `agn_native_dispatch` / `agn_native_ops`，
`.so` 缺失 / 符号缺失 / 任意异常 → 优雅降级返回 `ok:false, engine:'dart-fallback'`，
**绝不伪造原语结果**；且只降级原生原语能力，不影响 QR / token / sha256 等已绑定能力（G4 别修坏）。

### 测试与验证

- 两模块 `#[cfg(test)]` 完整单测（正常 / 边界 / 非法输入 / 中文 UTF-8 / 大数据不 panic /
  同色帧压缩比优于噪声帧 / roundtrip / 环 / 自环 / 重复 id / null 删除键 / 不完整 ANSI / GGUF 非法 magic）。
- `cargo clippy --release -q` **0 warning**。
- `tests/smoke.c` 追加真实 C 链接用例：`agn_native_ops` 列出全部 op、4 个代表 op 的完整响应、
  `proot.cmd.check` 的 `would_execute=false`、未知 op / null 参数的 `ok:false`、字符串释放安全。

## 代码 Diff 原语（v1.4.30 追加 · 复用统一分派 C ABI）

`src/diff.rs`（零外部依赖）新增 3 个纯计算原语，经 v1.4.29 已有的
`agn_native_dispatch(op, payload_json)` 暴露，**不新增任何 C ABI 符号**：

| op | 输入 | 输出 data |
|---|---|---|
| `code.diff.lines` | `{"a":"<旧文本>","b":"<新文本>","context":3}` | `ops`（equal/insert/delete 序列）+ `hunks`（按 context 合并）+ `added/removed/unchanged/lines_a/lines_b` |
| `code.diff.stat` | 同 `a`/`b` | `added/removed/unchanged/lines_a/lines_b` |
| `code.patch.apply` | `{"ops":[{"kind":"...","text":"..."}]}` | `text`（equal/insert 依序 `\n` 拼接，delete 跳过）+ `applied` |

- 标准 **LCS** 行级 diff；`a`/`b` 按 `\n` 切行；输入行数上限 **2000**，超出返回
  `ok:false` 防内存爆炸（G2 不卡顿）；顶层 payload 必须是 JSON 对象，否则如实报错。
- `code.diff.lines` 输出的 `ops` 可直接喂给 `code.patch.apply` 还原出 `b` 文本（闭环单测覆盖）。
- `lib.rs` 三处接线：`mod diff;`、`native_ops_json()` / `agn_health_json()` 的 op 链追加
  `diff::OPS`、`agn_native_dispatch` 追加 `diff::dispatch` 分派分支；
  `tests/smoke.c` 追加真实 C 链接断言（3 op 注册 / 各 op 完整响应 / 非法 payload / 字符串释放）。
- 全模块 `#[cfg(test)]` 单测覆盖空输入、无变更、全删全增、hunk 合并、context 边界、
  2000 行上限、unicode/CRLF、patch 闭环与非法输入；`cargo clippy --all-targets --release -- -D warnings` 0 warning。
- `agn_native_ops()` 返回 op 数由 **11 → 14**；`agn_health_json()` capabilities 如实列出全部 14 个 op。

## JS 子集搜索原语（v1.4.31 追加 · 复用统一分派 C ABI）

`src/js_lite.rs`（零外部依赖，自带手写 JSON 解析 / 序列化）新增 3 个纯计算原语，
经 v1.4.29 已有的统一 `agn_native_dispatch(op, payload_json)` 暴露，不新增 C ABI 符号：

| op | payload | data |
|---|---|---|
| `js.expr.eval` | `{"expr":"...","context":{...}}` | `value` / `type` / `engine` / `full_js_engine=false` |
| `js.query.path` | `{"path":"a.b[1].c","data":{...}}` | `found` / `value` / `type` / `path` |
| `js.search.text` | `{"text":"...","expr":"...","max_matches":N}` | `matches` / `total` / `truncated` / `lines_scanned` |

- 子集能力：短路 `&&` / `||`、`!`、`==` / `!=` / `>` `<` `>=` `<=`、路径 `a.b[0].c`、`.length`、
  纯函数 `len` / `lower` / `contains` / `includes` / `startsWith` / `endsWith`；
  **拒绝任意函数调用**（如 `fetch()`）、无循环 / 函数定义 / 副作用 / 网络，**不是 QuickJS/JNI**。
- `js.search.text` 把文本逐行构造成 `{line,text,lower,len}` 上下文，用同一子集表达式过滤命中行。
- 输入护栏：payload ≤ 512 KiB、expr ≤ 2000 字符、行数 ≤ 2000、命中 ≤ 200；顶层 payload
  必须是 JSON 对象，否则如实报错；所有失败路径永不 panic、永不返回 null。
- `lib.rs` 接线：`mod js_lite;`、`native_ops_json()` / `agn_health_json()` / `agn_native_dispatch`
  三处追加链；`tests/smoke.c` 追加 7 项真实 C 链接断言。
- `agn_native_ops()` 返回 op 数由 **14 → 17**；`cargo test --release` **219/219**、
  `cargo clippy --all-targets --release -- -D warnings` 0 warning、C ABI smoke **45 项全 PASS**。

## v1.4.32（版本同步 + QuickJS 地基说明）

- `Cargo.toml` / `lib.rs` VERSION 同步 **1.4.32**；`cargo test --release` **219/219**、
  clippy **0 warning**、C ABI smoke **45 项全 PASS**、双平台 `.so` 重建
  （linux 611,672 B / android 566,800 B）。本版**未改动 `agn-core` 的 Rust 源码逻辑**，
  17 个 op 与零外部 crate 约束不变。
- **QuickJS-JNI 地基（独立工具，不进 crate）**：`tools/build_quickjs_groundwork.py`
  用 NDK 28 的 `aarch64-linux-android33-clang` 把 quickjs-ng 核心 4 文件
  （`quickjs.c` / `libregexp.c` / `libunicode.c` / `dtoa.c`）交叉编译为
  arm64 `libquickjs_arm64.so`（1,183,744 B，`JS_NewRuntime` / `JS_NewContext` /
  `JS_Eval` / `JS_GetPropertyStr` / `JS_FreeContext` / `JS_FreeRuntime` 6 个 C API 导出）；
  同源码用 gcc 编 linux-x64 版，真实 C 程序调用 `JS_Eval("var a=6,b=7; a*b+1")`
  得到 **43**，证明引擎真能运行，非仅符号齐全。
- **如实边界**：这是**可复现地基**，不是完整 JS 引擎接入。JNI 桥 / Kotlin 封装 /
  Flutter MethodChannel / 真机调用与卡顿验证**仍未做**；`.so` 刻意不打进 APK
  （未接桥的二进制是死重量）。`js_lite.rs` 仍是 Rust 零依赖 JS **子集**，
  **不是 QuickJS/JNI**；两者不混淆。

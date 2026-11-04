# AGN Shell — Debug 壳子（纯前端版）

AGN Studios 的 **UI 调试壳子**：只包含前端界面与交互，不启动、不依赖 Rust 后端。
用于验收 UI/交互效果，以及在后端不可用时仍能打开全部页面。

## 与完整版（agn-app）的差异

| 项目 | 完整版 agn-app | 本壳子 agn-shell |
|------|----------------|------------------|
| Rust 后端 | 内嵌进程（libagn.so / assets/bin/agn） | ❌ 完全移除 |
| 数据来源 | 本地 HTTP API (127.0.0.1:11828) + WebSocket | 内存 Mock（`lib/services/agn_api.dart`） |
| 设置页 | 调 `PUT /api/config` 写入后端 | 仅修改内存，保存弹 toast「Debug 壳子：仅内存生效」 |
| 聊天 | 真实 LLM 流式回复 | 模拟流式输出（打字机效果 + Token 统计） |
| 工具调用 | 真实执行 | 发送含「工具/命令/tool」的消息即可演示 tool_call/tool_result UI |
| 数据持久化 | JSON 落盘 | 无（重启即丢） |
| OOBE | 权限请求 + 文件标记 | 保留（权限请求为纯前端行为，完成后直接进主界面） |

## 界面说明

- **顶栏**：对话标题 · `DEBUG` 徽标 · 连接状态灯（Mock 恒绿）· 新对话 · 设置
- **主聊天**：rikkahub 风格气泡（用户右侧红、AI 左侧深灰 + 渐变圆角方块头像）、流式打字、长按消息复制/删除
- **抽屉**：对话列表（预置 3 个示例对话）、新对话、Key 状态入口
- **设置页**：主题/权限/回车发送/Token 统计/模型/上下文长度/系统提示词/自动压缩，全部可点但仅内存生效
- **Key 状态页**：预置 5 个假 Key（可用/冷却/失效/网络异常/未使用）演示全部状态样式

## 构建

```bash
cd agn-shell
flutter pub get
flutter build apk --release --target-platform android-arm64
# 产物: build/app/outputs/flutter-apk/app-release.apk
```

无需 Rust / NDK / Android Studio，纯 Flutter 构建即可。

> 注意：`pubspec.yaml` 已移除 `assets/bin/agn` 资产声明与 `http`/`web_socket_channel`
> 依赖（Mock 不需要）。若日后切回完整版，请使用原 agn-app 工程。

## 恢复真实后端的接入点

1. `lib/services/agn_api.dart` — 换回完整版的 HTTP/WebSocket 实现（类名/签名一致，UI 层零改动）
2. `lib/main.dart` — 恢复 BackendService 启动流程
3. `pubspec.yaml` — 恢复 assets 与依赖

## Mock 行为速查

| 操作 | 演示效果 |
|------|----------|
| 打开应用 | OOBE（首次）→ 主界面，预置 3 个示例对话 |
| 任意消息 | 「正在生成...」→ 流式打字 → done 后自动刷新气泡与 Token 统计 |
| 消息含「工具」 | tool_call(terminal) → tool_result → 汇总回复 |
| 设置 → 保存 | toast「仅内存生效」 |
| 长按消息 | 复制 / 删除（删除会更新 Mock 存储） |
| 顶栏模型按钮 | 底部弹出 4 个 Mock 模型可选 |

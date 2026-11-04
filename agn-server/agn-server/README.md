# AGN Server

AGN Studios 后端服务（v1.1.0）。

**两种运行方式：**
1. **App 内嵌（自给自足）**：Flutter 端 `AgnApi.embeddedEnabled = true`（main.dart 默认开启），
   进程内直接启动本服务（仅 127.0.0.1 回环），数据持久化在 App 文档目录 `agn-data/`。
   APK 无需任何外部依赖即为完整可用的真实应用。
2. **独立进程**：PC/其他设备上运行（0.0.0.0 对外），App 设置 → 后端 → 关闭「App 自带后端」并填地址。与前端 `agn-shell` 的 `AgnApi` **一一对应**：
前端 Mock 里的每个方法在这里都有真实实现（REST + WebSocket），并带 JSON 文件持久化。

## 运行

```bash
# 方式一：AOT 二进制（无依赖）
AGN_DATA=./data ./agn-server 11828

# 方式二：源码运行
dart pub get
dart run bin/server.dart 11828
```

- REST：`http://0.0.0.0:11828/api/*`
- WebSocket 聊天：`ws://0.0.0.0:11828/ws`
- 数据目录：`./data/agn_data.json`（首次启动自动种子）

## 与前端的对应关系

| 前端 AgnApi 方法 | 服务端端点 |
|---|---|
| `ping()` | `GET /api/health` |
| `getConversations()` | `GET /api/conversations` |
| `createConversation(title)` | `POST /api/conversations` |
| `getConversation(id)` | `GET /api/conversations/{id}` |
| `deleteConversation(id)` | `DELETE /api/conversations/{id}` |
| `deleteMessage(convId, msgId)` | `DELETE /api/conversations/{id}/messages/{mid}` |
| `updateGroup(convId, group)` | `PATCH /api/conversations/{id}` |
| 聊天流（status/tool_call/tool_result/text_chunk/done） | `WS /ws`（协议同 Mock，含 thinking/usage） |
| `getConfig()/patchConfig()/updateConfig()` | `GET/PATCH/PUT /api/config`（深合并） |
| Key 池（添加/编辑/删除/回收） | `GET/POST/PATCH/DELETE /api/keys`、`POST /api/keys/recycle` |
| `getKeyStatus()` | `GET /api/key-status` |
| 提供商 CRUD | `GET/POST/PATCH/DELETE /api/providers` |
| `getModels()` | `GET /api/models` |
| 角色卡 CRUD | `GET/POST/DELETE /api/personas` |
| 记忆库 CRUD | `GET/POST/DELETE /api/memories` |
| `getSkills()` / 开关 | `GET /api/skills`、`PATCH /api/skills/{name}` |
| `getStats()` | `GET /api/stats`、`POST /api/stats/reset` |
| 终端命令 | `POST /api/terminal`（演示白名单 shell） |
| 策略 dry-run | `POST /api/strategy/dry-run` |
| 调试器日志 | `GET /api/logs` |

## 前端接入

设置 → 通用 → 后端：关闭「使用 App 自带后端」，填主机地址 + 端口即可。
前端自动切换到远程模式：聊天走 WS（流式/思考/工具演示一致），会话/配置/Key 池/统计走 REST，
顶栏横幅绿=已连接、黄=连接中、红=断开。

## 结构

```
bin/server.dart   入口（端口/数据目录/静态 WebUI 托管）
lib/store.dart    存储层（种子数据 + JSON 持久化 + 统计）
lib/api.dart      REST 路由（每个端点注释对应的前端方法）
lib/chat.dart     WS 聊天（流式生成 / 工具演示 / usage 统计）
```

## v1.1.0 新增

- 默认不再填充任何演示数据（记忆/Key/对话为空，开箱即干净）
- `POST /api/files/upload?name=` 附件真实上传（存 workspace/uploads/）
- 聊天附件消费：文本文件注入上下文（截断 8KB），图片走 OpenAI vision base64 格式
- 上下文按 `max_context_length` 预算裁剪；自动总结达到阈值写入记忆库
- 内置迷你 WebUI：浏览器直接访问 `http://host:port/` 即可聊天
- Android 终端 shell 自动回退（bash → /system/bin/sh）

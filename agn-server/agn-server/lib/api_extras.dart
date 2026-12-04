/// AGN Server —— v1.4.25 扩展 REST 聚合层
///
/// 覆盖《复比-剩余差距》P1 第二批 / P2 的后端端点：
///  - 逐工具三档权限、消息全文搜索、会话收藏 / 文件夹 / 锁定 / 批量迁移
///  - AI 翻译、内置供应商预设、模型能力注册表、provider 连接测试
///  - 文档解析、WebDAV / S3 云同步与自动备份、定时触发、快捷消息
///
/// 所有端点通过 [register] 以**精确路由**挂在 `/api/` 通配 mount 之前
/// （与 v1.4.23 的 MCP 端点同策略），避免被 mount 吞掉。
/// 配置统一持久化在 `store.config['extras']`（PATCH /api/config 深合并兼容）。
/// 鉴权 / CORS 由 bootstrap 中间件统一覆盖，真实 `data/` 只在运行时由 Store 管理。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as ziparc;
import 'package:crypto/crypto.dart' as crypto;
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'workflow_engine.dart' show WorkflowDef, runWorkflow;

import 'cloud_sync.dart';
import 'conversation_meta.dart';
// v4 目标系统（第 94 批）：goal 状态机纯函数（meta 体系复用存 goal_state）。
import 'goal.dart';
// v4 需求清单 13-F（第 109 批）：Patch 高权限包管理（纯框架——包格式 +
// 导入/激活/删除 + 断点续跑执行引擎；当前无可用包，动作枚举仅 noop 占位）。
import 'patch_engine.dart';
import 'dart:typed_data' show Uint8List;
// v5 S-2：subpack 高权限子包工具域（发现二进制 + PE/APK 只读解析）。
import 'subpack_tools.dart'
    show
        SubpackService,
        apkZipInfo,
        parsePeSummary,
        sandboxSubpackPath;
import 'importer.dart' show importFrom;
import 'migration_rikka_operit.dart'
    show migrateExport, migrateImport;
import 'theme_presets.dart'
    show kThemePresets, themePresetPatch, parseAssistantPreset;
import 'ids.dart' show Ids;
// v3 审计 §7.5（第七十三批）：工具确认门（类型仅用于 /api/chat/confirm）。
import 'llm.dart' show LlmService;
import 'tool_confirm_gate.dart' show parseConfirmDecision;
// v1.4.34 审计 O1：Skills 三路导入（本地 ZIP / 单 Markdown / GitHub URL）。
// v4 审计 R2（第九十五批）：github_mirror 镜像 + mirrorWrap 导出。
import 'skill_importer.dart'
    show
        importSkillFromGithub,
        importSkillFromMarkdown,
        importSkillFromZipBytes,
        kDefaultGithubMirror;
import 'document_parser.dart';
import 'message_index.dart';
import 'model_registry.dart';
import 'provider_spec.dart';
import 'store.dart';
import 'agn_export.dart';
import 'deepseek_web_importer.dart';
import 'export_targets.dart';
import 'userscripts.dart';
import 'tool_permissions.dart';
// v5 S-6：年度报告纯逻辑（Operit annualreport 三件套源码级移植）。
import 'annual_report.dart';

class ApiExtras {
  ApiExtras(this.store, {this.workspaceDir = '', this.llm});

  final Store store;
  final String workspaceDir;
  /// v3 审计 §7.5（第七十三批）：LlmService 单例（confirmGate 注册表所在）。
  /// 可选注入——bootstrap 传 chat.llm；纯 store 测试不传时
  /// /api/chat/confirm 如实报「确认门不可用」而非崩溃。
  final LlmService? llm;

  // ---------------- 注册 ----------------

  void register(Router root) {
    root.get('/api/tool-permissions', _getToolPermissions);
    root.post('/api/tool-permissions', _setToolPermissions);
    root.get('/api/messages/search', _searchMessages);
    root.patch('/api/conversations/<id>/meta', _patchConvMeta);
    // v4 目标系统（第 94 批）：会话级 goal——POST 设定 / GET 查询 /
    // PATCH 完成（{status:'done'}）/ DELETE 清除。
    root.post('/api/conversations/<id>/goal', _setConvGoal);
    root.get('/api/conversations/<id>/goal', _getConvGoal);
    root.patch('/api/conversations/<id>/goal', _patchConvGoal);
    root.delete('/api/conversations/<id>/goal', _deleteConvGoal);
    root.post('/api/conversations/bulk', _bulkConversations);
    root.get('/api/folders', _getFolders);
    root.post('/api/translate', _translate);
    root.get('/api/sync/config', _getSyncConfig);
    root.post('/api/sync/config', _setSyncConfig);
    root.post('/api/sync/run', _syncRun);
    // 审计 2026-11 §二.9：云同步双向闭环——补列表 + 恢复端点
    // （此前只有 PUT 上传，数据只出不进，备份形同虚设）。
    root.get('/api/sync/backups', _syncListBackups);
    root.post('/api/sync/restore', _syncRestore);
    root.get('/api/triggers', _getTriggers);
    root.post('/api/triggers', _saveTrigger);
    root.delete('/api/triggers/<id>', _deleteTrigger);
    // v1.4.34 审计 I1：外部触发上报（Tasker/Intent/开机广播 → Dart 补交）。
    root.post('/api/triggers/external', _externalTrigger);
    // v4 审计 P0（第九十批）：防起火装置——前端把 Kotlin MemoryFireguard
    // 的 fireguard_kill 事件转发到此后端队列（工具循环/buildSystem 消费注入）。
    root.post('/api/fireguard/report', _fireguardReport);
    // 审计 v3 §三 #9（第六十三批）：Tasker 专用触发动作（trigger_tasker_event）
    // ——Tasker「HTTP Request」动作直连本端点，事件落收件箱。
    root.post('/api/tasker/trigger', _taskerTrigger);
    root.get('/api/quick-phrases', _getQuickPhrases);
    root.post('/api/quick-phrases', _setQuickPhrases);
    // v1.4.34 审计 A4：自定义价格表 + 按模型成本报表。
    // 价格表为用户自填（config.extras.model_prices，per-1M-token USD），
    // 绝不伪造厂商价格；未配置的模型如实标注 unknown。
    root.get('/api/usage/prices', _getUsagePrices);
    root.post('/api/usage/prices', _setUsagePrices);
    root.get('/api/usage/cost', _getUsageCost);
    // v5 S-6：年度报告（Operit annualreport 三件套源码级移植，数据源适配）。
    root.get('/api/annual-report', _getAnnualReport);
    // v3 审计不完整#13（第六十九批）：逐次用量记录查询（RikkaHub
    // UsageRecorder 四维对齐：provider/model/tag=convId/usage）。
    // usageLog 落库已含 v（provider）/g（tag=convId），此处提供过滤
    // + 聚合视图；旧数据无 v/g 键如实缺省（不伪造）。
    root.get('/api/usage/records', _getUsageRecords);
    // v1.4.34 审计 L3：消息级收藏夹（跨会话收藏任意消息 + 备注）。
    root.get('/api/message-favorites', _listMessageFavorites);
    root.post('/api/message-favorites', _addMessageFavorite);
    // v5 P2-21：PATCH 收藏项（改备注），与 GET/POST/DELETE 补全 CRUD。
    root.patch('/api/message-favorites/<id>', _patchMessageFavorite);
    root.delete('/api/message-favorites/<id>', _deleteMessageFavorite);
    // v1.4.34 审计 E1：工作流持久化——CRUD（引擎已就绪，补存储与管理面）。
    // run_workflow 工具支持 workflow_id 引用持久化定义（免临时 JSON）。
    root.get('/api/workflows', _listWorkflows);
    root.post('/api/workflows', _saveWorkflow);
    root.get('/api/workflows/<id>', _getWorkflow);
    root.delete('/api/workflows/<id>', _deleteWorkflow);
    root.post('/api/workflows/<id>/run', _runStoredWorkflow);
    // v1.4.34 审计 B11（第五十四批）：Userscript 用户脚本 CRUD。
    root.get('/api/userscripts', _listUserscripts);
    root.post('/api/userscripts', _installUserscript);
    root.get('/api/userscripts/<name>', _getUserscript);
    root.delete('/api/userscripts/<name>', _deleteUserscript);
    root.post('/api/userscripts/<name>/toggle', _toggleUserscript);
    // v1.4.34 审计 L6：消息队列——离线排队发送/恢复（上游同款实现）。
    // 前端发送失败（断网/Key 失效）时入队，网络恢复后手动/自动 dispatch。
    root.post('/api/chat/queue', _enqueueMessage);
    root.get('/api/chat/queue', _listMessageQueue);
    root.post('/api/chat/queue/<id>/dispatch', _dispatchQueuedMessage);
    root.delete('/api/chat/queue/<id>', _deleteQueuedMessage);
    // v1.4.34 审计 M4：三方迁移导入器（Chatbox/CherryStudio/DeepSeek）。
    // format 未知 → 400；解析结果逐条容错（skipped 计数不中断）。
    root.post('/api/import', _importExternalData);
    // v1.4.34 审计 R2：RikkaHub / Operit 双向互导
    root.post('/api/migrate/import', _migrateImport);
    root.post('/api/migrate/export', _migrateExport);
    // v4 需求清单八章（第 104 批）：数据导出与导入。
    // GET /api/export：AGN 自有格式全量导出（.agn.json，敏感凭据已过滤）；
    // POST /api/import：.agn.json 导入（会话按 id 去重跳过，事务式：
    // 校验全部通过才落库，任一步失败回滚已写入部分）；
    // POST /api/export/target：导出为其他家格式（dshgo/operit/rikkahub）；
    // POST /api/import/deepseek：DeepSeek 网页端单会话 JSON 导入。
    root.get('/api/export', _agnExport);
    // POST /api/import 已由上方 M4 的 _importExternalData 注册（shelf_router
    // 不查重复、先匹配者胜）；AGN 自有格式在其中按 format=='agn-export'
    // 委派 _agnImportCore，避免重复注册导致本批实现永不被调用。
    root.post('/api/export/target', _exportToTarget);
    root.post('/api/import/deepseek', _importDeepSeekWeb);
    // v1.4.34 审计 J3：主题预设库 + 助手预设导入。
    // GET /api/theme-presets 列 8 套内置预设；POST /api/theme-presets/apply
    // 应用三键补丁（深合并进 general）；POST /api/assistants/import
    // 助手预设 JSON → personas 骨架（缺 name 逐条跳过计数）。
    root.get('/api/theme-presets', _listThemePresets);
    root.post('/api/theme-presets/apply', _applyThemePreset);
    root.post('/api/assistants/import', _importAssistantPreset);
    // v1.4.34 审计 O1：Skills 三路导入（本地 ZIP / 单 Markdown / GitHub URL）。
    // 模式判定：base64_zip / markdown / github_url；dry_run 只预览不入库。
    root.post('/api/skills/import', _importSkills);
    // v1.4.34 审计 C5：工作区变更追踪（文件 hash 快照 + 变更对比）。
    root.post('/api/workspace/snapshot', _takeWorkspaceSnapshot);
    root.get('/api/workspace/changes', _workspaceChangesSinceSnapshot);
    root.get('/api/workspace/snapshots', _listWorkspaceSnapshots);
    // v1.4.34 审计 I4：本地备份快照（ZIP 打包 agn_data.json + workspace，
    // 存 dataDir/backups/；列表 / 下载 / 恢复 / 删除）。
    root.post('/api/backups/local', _createLocalBackup);
    root.get('/api/backups/local', _listLocalBackups);
    root.get('/api/backups/local/<id>/download', _downloadLocalBackup);
    root.post('/api/backups/local/<id>/restore', _restoreLocalBackup);
    root.delete('/api/backups/local/<id>', _deleteLocalBackup);
    root.get('/api/providers/presets', _getPresets);
    root.get('/api/models/capabilities', _getCapabilities);
    root.post('/api/models/capabilities', _setCapabilities);
    root.post('/api/providers/test', _testProvider);
    root.post('/api/documents/parse', _parseDocument);
    root.get('/api/inbox', _getInbox);
    root.post('/api/inbox/read', _markInboxRead);
    // v3 审计 §7.5（第七十三批）：工具确认门回传——前端授权卡气泡三态答复
    // （allow / allow_always / deny）经本端点唤醒挂起中的工具执行。
    root.post('/api/chat/confirm', _chatConfirm);
    // v4 需求清单 13-F（第 109 批）：Patch 高权限包管理（纯框架）——
    // 列表 / 导入（body base64 zip）/ 激活（3 秒确认由前端完成，后端只
    // 登记激活态）/ 删除 + 执行状态查询（前端断点续跑提示轮询用）。
    root.get('/api/patches', _listPatches);
    root.post('/api/patches/import', _importPatch);
    root.post('/api/patches/<id>/activate', _activatePatch);
    root.delete('/api/patches/<id>', _deletePatch);
    root.get('/api/patches/state', _getPatchState);
    root.post('/api/patches/run', _runPatch);
    // v5 审计 P1-16：执行事件流轮询端点——引擎 onEvent 收集进内存事件
    // 环（容量截断防泄漏），前端 PatchRunScreen 轮询 since=<seq> 增量
    // 拉取，逐步推进双进度条（替代此前「整体等待后跳 100%」跳变）。
    root.get('/api/patches/events', _listPatchEvents);
    // v5 审计 P2-30：回滚 REST 端点——按 undo 日志倒序恢复本包全部
    // 变更；done 状态的包可回滚（备份即回滚依据）。
    root.post('/api/patches/<id>/rollback', _rollbackPatch);
    // —— v5 S-2：subpack 高权限子包工具域（Operit core/subpack 对标）——
    root.post('/api/subpack/tool', _runSubpackTool);
    root.post('/api/subpack/analyze', _analyzeBinary);
  }

  // ---------------- 通用辅助 ----------------

  Map<String, dynamic> _map(dynamic v) => v is Map<String, dynamic>
      ? v
      : (v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{});

  Map<String, dynamic> _extras() {
    final cur = store.config['extras'];
    if (cur is Map) return Map<String, dynamic>.from(cur);
    final fresh = <String, dynamic>{};
    store.config['extras'] = fresh;
    return fresh;
  }

  void _writeExtras(Map<String, dynamic> e) {
    store.config['extras'] = e;
    store.markDirty();
  }

  Response _json(Object? obj, [int status = 200]) => Response(status,
      body: jsonEncode(obj),
      headers: {'content-type': 'application/json; charset=utf-8'});

  Future<Map<String, dynamic>> _body(Request req) async {
    try {
      final txt = await req.readAsString();
      if (txt.isEmpty) return {};
      final j = jsonDecode(txt);
      return j is Map ? Map<String, dynamic>.from(j) : {};
    } catch (_) {
      return {};
    }
  }

  String _baseName(String name) => name.split('/').last.split('\\').last;

  // ---------------- 逐工具三档权限 ----------------

  Response _getToolPermissions(Request req) {
    final agent = _map(store.config['agent']);
    final perms = ToolPermissionSet.fromConfig(agent['tool_permissions']);
    return _json({
      'default': toolPolicyName(perms.defaultPolicy),
      'per_tool': perms.perTool
          .map((k, v) => MapEntry(k, toolPolicyName(v))),
      'confirm_tools': perms.confirmTools.toList(),
      'config': perms.toConfig(),
    });
  }

  Future<Response> _setToolPermissions(Request req) async {
    final body = await _body(req);
    final perms = ToolPermissionSet.fromConfig(body);
    final agent = _map(store.config['agent']);
    agent['tool_permissions'] = perms.toConfig();
    store.config['agent'] = agent;
    store.markDirty();
    return _json({'ok': true, 'config': perms.toConfig()});
  }

  // ---------------- 消息全文搜索 / 会话元数据 ----------------

  Response _searchMessages(Request req) {
    final q = req.url.queryParameters['q'] ?? '';
    final conv = req.url.queryParameters['conv'];
    final idx = MessageIndex();
    for (final c in store.conversations) {
      idx.indexConversation((c['id'] ?? '').toString(),
          (c['messages'] as List?) ?? const []);
    }
    final limit = int.tryParse(req.url.queryParameters['limit'] ?? '') ?? 50;
    final hits = idx.search(q,
        limit: limit.clamp(1, 200),
        convId: (conv == null || conv.isEmpty) ? null : conv);
    return _json({
      'query': q,
      'total': hits.length,
      'hits': hits.map((h) => h.toJson()).toList(),
    });
  }

  Future<Response> _patchConvMeta(Request req, String id) async {
    final body = await _body(req);
    for (var i = 0; i < store.conversations.length; i++) {
      final c = store.conversations[i];
      if ((c['id'] ?? '').toString() == id) {
        // v5 审计 P0-14：模式锁定服务端补验——列表接口剥 messages 导致前端
        // isConvModeLocked 恒 false，锁定纯前端拦可被 curl 绕过。服务端是
        // 锁定语义的唯一权威：目标会话已有消息（messages 非空）时拒改 mode。
        if (body.containsKey('mode')) {
          final msgs = c['messages'];
          final msgCount =
              (msgs is List) ? msgs.where((m) => m is Map).length : 0;
          if (msgCount > 0) {
            return _json({
              'error': 'mode_locked',
              'message': '会话已有消息，模式已锁定，不可更改',
            }, 400);
          }
        }
        store.conversations[i] = applyConversationMeta(c, body);
        store.markDirty();
        return _json(store.conversations[i]);
      }
    }
    return _json({'error': 'not found'}, 404);
  }

  // ---------------- v4 目标系统（第 94 批）：会话级 goal ----------------
  int _convIndex(String id) {
    for (var i = 0; i < store.conversations.length; i++) {
      if ((store.conversations[i]['id'] ?? '').toString() == id) return i;
    }
    return -1;
  }
  Future<Response> _setConvGoal(Request req, String id) async {
    final body = await _body(req);
    final i = _convIndex(id);
    if (i < 0) return _json({'error': 'not found'}, 404);
    final text = (body['text'] ?? '').toString();
    try {
      store.conversations[i] = setGoal(store.conversations[i], text);
    } on ArgumentError {
      return _json({'error': 'text is required'}, 400);
    }
    store.markDirty();
    return _json(getGoalState(store.conversations[i]));
  }
  Response _getConvGoal(Request req, String id) {
    final i = _convIndex(id);
    if (i < 0) return _json({'error': 'not found'}, 404);
    return _json(getGoalState(store.conversations[i]));
  }
  Future<Response> _patchConvGoal(Request req, String id) async {
    final body = await _body(req);
    final i = _convIndex(id);
    if (i < 0) return _json({'error': 'not found'}, 404);
    final status = (body['status'] ?? '').toString();
    // v5 P1-10：三态 → 五态迁移。done 走 completeGoal（历史路径不变），
    // paused/blocked/active 走 transitionGoal（白名单校验 + 幂等）。
    try {
      if (status == 'done') {
        store.conversations[i] = completeGoal(store.conversations[i]);
      } else if (status == 'paused' || status == 'blocked' ||
          status == 'active') {
        store.conversations[i] =
            transitionGoal(store.conversations[i], status);
      } else {
        return _json({'error': 'unsupported status: $status'}, 400);
      }
    } on ArgumentError {
      return _json({'error': 'unsupported status: $status'}, 400);
    } on StateError catch (e) {
      return _json({'error': e.message}, 409);
    }
    store.markDirty();
    return _json(getGoalState(store.conversations[i]));
  }
  Future<Response> _deleteConvGoal(Request req, String id) async {
    final i = _convIndex(id);
    if (i < 0) return _json({'error': 'not found'}, 404);
    try {
      store.conversations[i] = clearGoal(store.conversations[i]);
    } on StateError catch (e) {
      return _json({'error': e.message}, 409);
    }
    store.markDirty();
    return _json(getGoalState(store.conversations[i]));
  }
  Future<Response> _bulkConversations(Request req) async {
    final body = await _body(req);
    final ids = ((body['ids'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList();
    final action = (body['action'] ?? '').toString();
    final value = body['value'] == true || body['value'] == 1;
    List<String> changed;
    switch (action) {
      case 'move':
        changed = bulkMoveToFolder(
            store.conversations, ids, (body['folder'] ?? '').toString());
        break;
      case 'favorite':
      case 'lock':
      case 'archive':
        changed = bulkSetFlag(
            store.conversations, ids, action == 'lock' ? 'locked' : action, value);
        break;
      default:
        return _json({'error': 'unknown action: $action'}, 400);
    }
    store.markDirty();
    return _json({'ok': true, 'action': action, 'changed': changed});
  }

  Response _getFolders(Request req) =>
      _json({'folders': folderSummary(store.conversations)});

  // ---------------- AI 翻译（走真实上游） ----------------

  Future<Response> _translate(Request req) async {
    final body = await _body(req);
    final text = (body['text'] ?? '').toString();
    final target = (body['target'] ?? 'zh').toString();
    final source = (body['source'] ?? 'auto').toString();
    if (text.trim().isEmpty) {
      return _json({'error': 'text is required'}, 400);
    }
    final prompt = '把下面的内容翻译成$target（源语言：$source）。'
        '只输出译文本身，不要解释、不要加引号、不要附加语种说明。\n\n$text';
    // v1.4.34 审计 A3：翻译走 agent.task_models.translate 专用模型（未配置回落默认）。
    final out = await _callLlmText(prompt, 4096, task: 'translate');
    if (out == null || out.trim().isEmpty) {
      return _json({
        'ok': false,
        'text': '',
        'error': '未配置可用模型 / Key，或上游调用失败（翻译不伪造结果）',
      }, 503);
    }
    return _json({
      'ok': true,
      'text': out.trim(),
      'target': target,
      'source': source,
    });
  }

  /// 复用 provider_spec 的协议适配，向默认模型发一次非流式补全。
  /// 找不到模型 / 提供商 / Key 或上游失败时返回 null（绝不伪造）。
  /// v1.4.34 审计 A3：支持 task 路由——taskModels(task) 命中专用模型时优先用之，
  /// 否则回落 selected_model → 首个启用模型（既有行为逐字不变）。
  Future<String?> _callLlmText(String prompt, int maxTokens,
      {String task = ''}) async {
    final general = _map(store.config['general']);
    final agent = _map(store.config['agent']);
    var model = (general['selected_model'] ?? agent['selected_model'] ?? '')
        .toString();
    if (task.isNotEmpty) {
      final tm = resolveTaskModels(_map(agent['task_models']), model);
      final dedicated = tm[task]?.toString() ?? '';
      if (dedicated.isNotEmpty && dedicated != 'auto') {
        model = dedicated;
      }
    }
    if (model.isEmpty) {
      for (final m in store.models) {
        if (m['on'] != false) {
          model = (m['id'] ?? '').toString();
          break;
        }
      }
    }
    if (model.isEmpty) return null;
    String provName = '';
    for (final m in store.models) {
      if ((m['id'] ?? '').toString() == model) {
        provName = (m['prov'] ?? '').toString();
        break;
      }
    }
    if (provName.isEmpty && store.providers.isNotEmpty) {
      provName = (store.providers.first['name'] ?? '').toString();
    }
    if (provName.isEmpty) return null;
    Map<String, dynamic>? prov;
    for (final p in store.providers) {
      if ((p['name'] ?? '').toString() == provName) {
        prov = _map(p);
        break;
      }
    }
    final base = (prov?['base'] ?? '').toString();
    if (base.isEmpty) return null;
    Map<String, dynamic>? key;
    for (final k in store.keys) {
      final st = (k['status'] ?? 'available').toString();
      if ((k['prov'] ?? '').toString() == provName &&
          st != 'cooling' &&
          st != 'disabled' &&
          st != 'invalid') {
        key = _map(k);
        break;
      }
    }
    if (key == null) return null;
    final protocol = resolveProtocol(prov?['protocol']);
    final spec = buildUpstreamRequest(
      protocol: protocol,
      base: base,
      apiKey: (key['realKey'] ?? '').toString(),
      model: model,
      messages: [
        {'role': 'user', 'content': prompt}
      ],
      stream: false,
      maxTokens: maxTokens,
      temperature: 0.2,
      customHeaders: prov?['headers'] is Map
          ? (prov!['headers'] as Map)
              .map((k, v) => MapEntry(k.toString(), v.toString()))
          : null,
    );
    final client = HttpClient();
    try {
      final rq = await client
          .openUrl(spec.method, spec.uri)
          .timeout(const Duration(seconds: 15));
      spec.headers.forEach((k, v) => rq.headers.set(k, v));
      rq.add(utf8.encode(spec.body));
      final rs = await rq.close().timeout(const Duration(seconds: 40));
      final raw = await rs.transform(utf8.decoder).join();
      if (rs.statusCode != 200) {
        store.log('warn', 'extras',
            '翻译上游 HTTP ${rs.statusCode}: ${raw.substring(0, raw.length > 200 ? 200 : raw.length)}');
        return null;
      }
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      final decoded =
          decodeNonStreamResponse(protocol, Map<String, dynamic>.from(j));
      final c = decoded['content'];
      return c is String && c.trim().isNotEmpty ? c : null;
    } catch (e) {
      store.log('warn', 'extras', '翻译上游调用失败: $e');
      return null;
    } finally {
      client.close();
    }
  }

  // ---------------- 云同步 / 自动备份 ----------------

  Response _getSyncConfig(Request req) {
    final e = _extras();
    final target = SyncTarget.fromMap(_map(e['sync']));
    final plan = BackupPlan.fromMap(_map(e['backup']));
    final secret = target.toSecretMap();
    return _json({
      'target': target.toMap(),
      'credentials_set':
          (secret['password'] ?? '').toString().isNotEmpty ||
              (secret['secretKey'] ?? '').toString().isNotEmpty,
      'backup': plan.toMap(),
    });
  }

  Future<Response> _setSyncConfig(Request req) async {
    final body = await _body(req);
    final e = _extras();
    if (body['target'] is Map) {
      e['sync'] = Map<String, dynamic>.from(body['target'] as Map);
    } else {
      e['sync'] = body;
    }
    if (body['backup'] is Map) {
      e['backup'] = Map<String, dynamic>.from(body['backup'] as Map);
    }
    _writeExtras(e);
    return _json({'ok': true, 'target': SyncTarget.fromMap(_map(e['sync'])).toMap()});
  }

  Future<Response> _syncRun(Request req) async {
    final e = _extras();
    final target = SyncTarget.fromMap(_map(e['sync']));
    final plan = BackupPlan.fromMap(_map(e['backup']));
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final name = plan.backupName(nowMs);
    // 备份内容如实注明：不含 API Key 明文（Key 由 KeyCipher 单独混淆落盘）。
    final payload = jsonEncode({
      'format': 'agn-backup',
      'version': '1.4.25',
      'exported_at': DateTime.now().toIso8601String(),
      'config': store.config,
      'conversations': store.conversations,
      'memories': store.memories,
      'personas': store.personas,
      'skills': store.skills,
      'injects': store.injects,
      'note': '不含 API Key 明文；恢复请在 App 内用「导出 / 恢复」操作',
    });
    final bytes = utf8.encode(payload);
    bool ok = false;
    String detail = '';
    int status = 0;
    if (target.kind == 'local' || target.kind.isEmpty) {
      final dir = Directory(
          '${workspaceDir.isEmpty ? '.' : workspaceDir}/backups');
      try {
        dir.createSync(recursive: true);
        final f = File('${dir.path}/$name');
        f.writeAsBytesSync(bytes);
        ok = true;
        status = 200;
        detail = f.path;
      } catch (err) {
        detail = '本地备份写入失败: $err';
      }
    } else {
      final SyncRequest spec;
      try {
        spec = target.kind == 'webdav'
            ? buildWebDavPut(target, name, bytes)
            : buildS3Put(target, name, bytes);
      } catch (err) {
        return _json({'ok': false, 'error': '构造同步请求失败: $err'}, 400);
      }
      final client = HttpClient();
      try {
        final rq = await client
            .openUrl(spec.method, spec.uri)
            .timeout(const Duration(seconds: 15));
        spec.headers.forEach((k, v) => rq.headers.set(k, v));
        if (spec.body != null) rq.add(spec.body!);
        final rs = await rq.close().timeout(const Duration(seconds: 30));
        final resp = await rs.transform(utf8.decoder).join();
        status = rs.statusCode;
        ok = status >= 200 && status < 300;
        detail = resp.length > 300 ? resp.substring(0, 300) : resp;
      } catch (err) {
        detail = '同步请求失败: $err';
      } finally {
        client.close();
      }
    }
    // 成功后记录上次备份时间（BackupPlan 为不可变对象 → 由 fromMap 重建）
    if (ok) {
      final updated = <String, dynamic>{
        ...plan.toMap(),
        'last_backup_ms': nowMs,
        'lastBackupMs': nowMs,
      };
      e['backup'] = BackupPlan.fromMap(updated).toMap();
      _writeExtras(e);
    }
    return _json({
      'ok': ok,
      'kind': target.kind,
      'remote': name,
      'bytes': bytes.length,
      'status': status,
      'detail': detail,
    }, ok ? 200 : 502);
  }

  // 审计 2026-11 §二.9：列出云端/本地备份（此前只有上传，无法查看已有备份）。
  Future<Response> _syncListBackups(Request req) async {
    final e = _extras();
    final target = SyncTarget.fromMap(_map(e['sync']));
    if (target.kind == 'local' || target.kind.isEmpty) {
      final dir = Directory('${workspaceDir.isEmpty ? '.' : workspaceDir}/backups');
      final names = <String>[];
      if (dir.existsSync()) {
        for (final f in dir.listSync()) {
          final n = f.uri.pathSegments.isNotEmpty ? f.uri.pathSegments.last : '';
          if (n.isNotEmpty && !n.startsWith('.')) names.add(n);
        }
      }
      names.sort();
      return _json({'ok': true, 'kind': 'local', 'backups': names.reversed.toList()});
    }
    final SyncRequest spec;
    try {
      spec = target.kind == 'webdav'
          ? buildWebDavList(target)
          : buildS3List(target);
    } catch (err) {
      return _json({'ok': false, 'error': '构造列表请求失败: $err'}, 400);
    }
    final client = HttpClient();
    try {
      final rq = await client
          .openUrl(spec.method, spec.uri)
          .timeout(const Duration(seconds: 15));
      spec.headers.forEach((k, v) => rq.headers.set(k, v));
      final rs = await rq.close().timeout(const Duration(seconds: 30));
      final body = await rs.transform(utf8.decoder).join();
      if (rs.statusCode < 200 || rs.statusCode >= 300) {
        return _json(
            {'ok': false, 'status': rs.statusCode,
             'error': body.length > 300 ? body.substring(0, 300) : body},
            502);
      }
      final names = target.kind == 'webdav'
          ? parseWebDavList(body)
          : parseS3List(body);
      final list = names.split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      return _json({'ok': true, 'kind': target.kind, 'backups': list});
    } catch (err) {
      return _json({'ok': false, 'error': '列表请求失败: $err'}, 502);
    } finally {
      client.close();
    }
  }

  // 审计 2026-11 §二.9：从云端/本地恢复备份（此前数据只出不进）。
  // 安全设计：
  //  1) dry_run=true 只预检（解析 + 汇报会覆盖的数据段与条数），不动任何数据；
  //  2) 默认只恢复数据段（conversations/memories/personas/skills/injects），
  //     不覆盖 config/keys/providers/models（防恢复动作本身弄丢运行配置与密钥）；
  //  3) 恢复前把当前数据段拷贝进内存快照，异常时回滚，全部成功才落盘。
  Future<Response> _syncRestore(Request req) async {
    final body = await _body(req);
    final e = _extras();
    final target = SyncTarget.fromMap(_map(e['sync']));
    final name = (body['name'] ?? '').toString().trim();
    final dryRun = body['dry_run'] == true;
    if (name.isEmpty) {
      return _json({'ok': false, 'error': '缺少 name（备份文件名）'}, 400);
    }
    if (name.contains('..') || name.contains('/') || name.contains('\\')) {
      return _json({'ok': false, 'error': 'name 含非法路径分隔符'}, 400);
    }
    List<int> bytes;
    if (target.kind == 'local' || target.kind.isEmpty) {
      final f = File('${workspaceDir.isEmpty ? '.' : workspaceDir}/backups/$name');
      if (!f.existsSync()) {
        return _json({'ok': false, 'error': '本地备份不存在: $name'}, 404);
      }
      bytes = f.readAsBytesSync();
    } else {
      final SyncRequest spec;
      try {
        spec = target.kind == 'webdav'
            ? buildWebDavGet(target, name)
            : buildS3Get(target, name);
      } catch (err) {
        return _json({'ok': false, 'error': '构造下载请求失败: $err'}, 400);
      }
      final client = HttpClient();
      try {
        final rq = await client
            .openUrl(spec.method, spec.uri)
            .timeout(const Duration(seconds: 15));
        spec.headers.forEach((k, v) => rq.headers.set(k, v));
        final rs = await rq.close().timeout(const Duration(seconds: 60));
        bytes = await rs.fold<List<int>>(
            <int>[], (acc, chunk) => acc..addAll(chunk));
        if (rs.statusCode == 404) {
          return _json(
              {'ok': false, 'error': '云端备份不存在: $name'}, 404);
        }
        if (rs.statusCode < 200 || rs.statusCode >= 300) {
          return _json({'ok': false, 'status': rs.statusCode, 'error': '下载失败'}, 502);
        }
      } catch (err) {
        return _json({'ok': false, 'error': '下载请求失败: $err'}, 502);
      } finally {
        client.close();
      }
    }
    // 解析与校验（畸形备份 → 400，不动任何数据）
    Map<String, dynamic> payload;
    try {
      payload = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } catch (err) {
      return _json({'ok': false, 'error': '备份不是合法 JSON: $err'}, 400);
    }
    if (payload['format'] != 'agn-backup') {
      return _json({'ok': false, 'error': "format != 'agn-backup'（不认识的备份格式）"}, 400);
    }
    final sections = <String>['conversations', 'memories', 'personas', 'skills', 'injects'];
    final preview = <String, dynamic>{};
    for (final s in sections) {
      final v = payload[s];
      preview[s] = v is List ? v.length : 0;
    }
    if (dryRun) {
      return _json({
        'ok': true,
        'dry_run': true,
        'name': name,
        'bytes': bytes.length,
        'format': payload['format'],
        'backup_version': payload['version'],
        'exported_at': payload['exported_at'],
        'sections': preview,
      });
    }
    // 快照回滚保护：全部成功才落盘
    final snapshots = <String, List<Map<String, dynamic>>>{
      'conversations': List<Map<String, dynamic>>.from(store.conversations),
      'memories': List<Map<String, dynamic>>.from(store.memories),
      'personas': List<Map<String, dynamic>>.from(store.personas),
      'skills': List<Map<String, dynamic>>.from(store.skills),
      'injects': List<Map<String, dynamic>>.from(store.injects),
    };
    try {
      store.conversations = (payload['conversations'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      store.memories = (payload['memories'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      store.personas = (payload['personas'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      store.skills = (payload['skills'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      store.injects = (payload['injects'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      store.markDirty();
      store.flush();
    } catch (err) {
      // 回滚
      store.conversations = snapshots['conversations']!;
      store.memories = snapshots['memories']!;
      store.personas = snapshots['personas']!;
      store.skills = snapshots['skills']!;
      store.injects = snapshots['injects']!;
      store.markDirty();
      return _json({'ok': false, 'error': '恢复失败已回滚: $err'}, 500);
    }
    return _json({
      'ok': true,
      'restored': name,
      'sections': preview,
      'note': '仅恢复数据段；config/keys/providers/models 未动（运行配置与密钥安全）',
    });
  }

  // ---------------- 定时触发 ----------------

  Response _getTriggers(Request req) => _json({
        'triggers': (_extras()['triggers'] as List?) ?? const [],
        'server_time': DateTime.now().toUtc().toIso8601String(),
      });

  Future<Response> _saveTrigger(Request req) async {
    final body = await _body(req);
    final e = _extras();
    final list = List<dynamic>.from((e['triggers'] as List?) ?? const []);
    final id = (body['id'] ?? '').toString();
    if (id.isNotEmpty) {
      list.removeWhere(
          (x) => x is Map && (x['id'] ?? '').toString() == id);
    }
    final item = Map<String, dynamic>.from(body);
    if ((item['id'] ?? '').toString().isEmpty) {
      item['id'] = 'trig-${DateTime.now().millisecondsSinceEpoch}';
    }
    try {
      final next = nextTriggers(item, DateTime.now().toUtc(), count: 1);
      item['next_run'] = next.isEmpty ? null : next.first.toIso8601String();
    } catch (_) {
      item['next_run'] = null;
    }
    item['enabled'] = item['enabled'] != false;
    list.add(item);
    e['triggers'] = list;
    _writeExtras(e);
    return _json({'ok': true, 'trigger': item});
  }

  Response _deleteTrigger(Request req, String id) {
    final e = _extras();
    final list = List<dynamic>.from((e['triggers'] as List?) ?? const []);
    final before = list.length;
    list.removeWhere((x) => x is Map && (x['id'] ?? '').toString() == id);
    e['triggers'] = list;
    _writeExtras(e);
    return _json({'ok': true, 'removed': before - list.length});
}

  /// v1.4.34 审计 I1：外部触发上报落收件箱。
  ///
  /// 前端 Dart（listenExternalTrigger）把 Tasker / am 显式 Intent /
  /// 开机 BOOT_COMPLETED 事件 POST 到这里；后端写 `config.extras.inbox`
  /// （与定时触发同构，最多 100 条）。source 白名单 external / boot /
  /// boot_variant，未知 source 如实 400。
  Future<Response> _externalTrigger(Request req) async {
    final body = await _body(req);
    final source = (body['source'] ?? '').toString();
    if (!const <String>['external', 'boot', 'boot_variant'].contains(source)) {
      return _json(
          <String, dynamic>{
            'ok': false,
            'error': 'source must be external / boot / boot_variant',
          },
          400);
    }
    final e = _extras();
    final inbox = List<dynamic>.from((e['inbox'] as List?) ?? const []);
    final now = DateTime.now();
    inbox.insert(0, <String, dynamic>{
      'id': 'ext-${now.millisecondsSinceEpoch}',
      'at': now.toIso8601String(),
      'title': (body['title'] ?? '外部触发').toString(),
      'body': (body['body'] ?? body['message'] ?? '外部 Intent 触发').toString(),
      'trigger_id': (body['trigger_id'] ?? '').toString(),
      'source': source,
      'read': false,
    });
    while (inbox.length > 100) {
      inbox.removeLast();
    }
    e['inbox'] = inbox;
    _writeExtras(e);
    return _json(<String, dynamic>{
      'ok': true,
      'inbox_count': inbox.length,
      'source': source,
    });
  }

  /// v4 审计 P0（第九十批）：防起火装置——前端转发 fireguard_kill 事件。
  ///
  /// 前端（main_screen listenFireguardKill）把 Kotlin 层
  /// MemoryFireguard.notifyFlutter 的 {taskId, reason} POST 到这里；
  /// 后端只入 LlmService.fireguardQueue（工具循环/buildSystem 消费注入
  /// 「内存耗尽，任务 X 已终止，请调整策略」提示），不杀会话、不动生成流。
  /// taskId 缺失 → 如实 400（不伪造事件）；llm 单例未注入 → 如实报
  /// 不可用（与 /api/chat/confirm 同款语义）。
  Future<Response> _fireguardReport(Request req) async {
    final body = await _body(req);
    final taskId = (body['taskId'] ?? body['task_id'] ?? '').toString().trim();
    if (taskId.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'missing required field: taskId',
      }, 400);
    }
    final reason = (body['reason'] ?? 'memory').toString();
    final llm = this.llm;
    if (llm == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'fireguard 不可用（后端 LlmService 未注入）',
      }, 503);
    }
    llm.fireguardQueue.report(taskId, reason: reason);
    return _json(<String, dynamic>{
      'ok': true,
      'queued': llm.fireguardQueue.length,
      'note': '已入队；工具循环下一轮将注入提示（drainNotice 消费型）',
    });
  }

  /// 审计 v3 §三 #9（第六十三批）：Tasker 专用触发动作（trigger_tasker_event）。
  ///
  /// Tasker 侧用「HTTP Request」动作直连本端点（Method=POST、
  /// Body={"event": "...", "data": "..."}），与 I1 批的
  /// ExternalTriggerReceiver（自定义广播 + BOOT_COMPLETED）互补：
  /// 广播链路适合 App 间 Intent 事件；本端点适合 Tasker 等
  /// 只有 HTTP 能力的自动化 App（对比 Operit integrations/tasker 的
  /// AIAgentTasker/WorkflowTaskerReceiver 动作）。
  /// 事件落 `config.extras.inbox`（与定时触发 / 外部触发同构，
  /// 最多 100 条），source 固定为 tasker。
  Future<Response> _taskerTrigger(Request req) async {
    final body = await _body(req);
    final event = (body['event'] ?? '').toString().trim();
    if (event.isEmpty) {
      return _json(
          <String, dynamic>{
            'ok': false,
            'error': 'missing required field: event',
          },
          400);
    }
    final e = _extras();
    final inbox = List<dynamic>.from((e['inbox'] as List?) ?? const []);
    final now = DateTime.now();
    inbox.insert(0, <String, dynamic>{
      'id': 'tasker-${now.millisecondsSinceEpoch}',
      'at': now.toIso8601String(),
      'title': event,
      'body': (body['data'] ?? body['message'] ?? '').toString(),
      'trigger_id': 'tasker-$event',
      'source': 'tasker',
      'read': false,
    });
    while (inbox.length > 100) {
      inbox.removeLast();
    }
    e['inbox'] = inbox;
    _writeExtras(e);
    return _json(<String, dynamic>{
      'ok': true,
      'inbox_count': inbox.length,
      'event': event,
      'source': 'tasker',
    });
  }

  // ---------------- 快捷消息 ----------------
  /// v1.4.34 审计 v3 #14（第六十五批）：快捷消息升级为带 id 的对象模型。
  ///
  /// 旧存储是纯字符串数组（extras.quick_phrases = ['你好', '继续']），
  /// 助手绑定（personas.quickMessageIds）需要按 id 引用，纯字符串无 id。
  /// 升级为对象数组：{id: 'qp-1', content: '你好'}；读取兼容三种形态：
  ///   - 旧字符串数组（GET 时逐条迁移成对象，迁移结果即时落盘）；
  ///   - 旧/新对象数组（新缺 id 时现场补齐 qpm-<ts>-<i> 并落盘）；
  ///   - 旧 extras.quick_phrases 命名（沿用，不另立新键，零数据迁移成本）。
  static Map<String, dynamic> _qpItem(dynamic v, int i, String ts) {
    if (v is Map) {
      final m = Map<String, dynamic>.from(v);
      final id = (m['id'] ?? '').toString().trim();
      if (id.isEmpty) m['id'] = 'qpm-$ts-$i';
      m['content'] = (m['content'] ?? '').toString();
      return m;
    }
    return <String, dynamic>{
      'id': 'qpm-$ts-$i',
      'content': v?.toString() ?? '',
    };
  }
  List<Map<String, dynamic>> _loadQuickPhrases() {
    final e = _extras();
    final raw = e['quick_phrases'];
    if (raw is! List) return <Map<String, dynamic>>[];
    final ts = DateTime.now().millisecondsSinceEpoch.toString();
    var changed = false;
    final items = <Map<String, dynamic>>[];
    for (var i = 0; i < raw.length; i++) {
      final v = raw[i];
      // 旧字符串条目：原样转对象（id 现场生成）。
      if (v is! Map) {
        items.add(_qpItem(v, i, ts));
        changed = true;
        continue;
      }
      final m = Map<String, dynamic>.from(v);
      if ((m['id'] ?? '').toString().trim().isEmpty) {
        items.add(_qpItem(m, i, ts));
        changed = true;
      } else {
        items.add(m);
      }
    }
    // 旧格式 → 新格式：迁移结果即时落盘（幂等；二次读取零迁移）。
    if (changed) {
      e['quick_phrases'] = items;
      _writeExtras(e);
    }
    return items;
  }
  Response _getQuickPhrases(Request req) {
    final items = _loadQuickPhrases();
    return _json({'items': items, 'total': items.length});
  }
  Future<Response> _setQuickPhrases(Request req) async {
    final body = await _body(req);
    final e = _extras();
    final raw = body['items'];
    final ts = DateTime.now().millisecondsSinceEpoch.toString();
    // 保存兼容：条目可为字符串（旧客户端原样提交）或对象（新客户端带 id），
    // 统一规范成对象；items 非 List 或存在「非字符串/非对象」的非法条目
    // 直接 400（不静默丢弃、不猜测修复）。
    final list = raw ?? const <dynamic>[];
    if (list is! List) {
      return _json({
        'ok': false,
        'error': 'items must be an array of strings or {id, content} objects',
      }, 400);
    }
    for (final v in list) {
      if (v is! String && v is! Map) {
        return _json({
          'ok': false,
          'error': 'items must be an array of strings or {id, content} objects',
        }, 400);
      }
    }
    final items = <Map<String, dynamic>>[
      for (var i = 0; i < list.length; i++) _qpItem(list[i], i, ts),
    ];
    e['quick_phrases'] = items;
    if (body['mode_injections'] is List) {
      e['mode_injections'] = List<dynamic>.from(body['mode_injections'] as List);
    }
    _writeExtras(e);
    return _json({'ok': true, 'items': items});
  }

  // ---------------- Provider 预设 / 能力注册表 / 连接测试 ----------------

  Response _getPresets(Request req) => _json({
        'presets': builtinProviderPresets.map((p) => p.toJson()).toList(),
      });

  Response _getCapabilities(Request req) {
    final e = _extras();
    final raw = e['model_registry'];
    final reg = raw is String
        ? ModelRegistry.fromJson(raw)
        : ModelRegistry.fromJson(jsonEncode(raw ?? <String, dynamic>{}));
    return _json({
      'size': reg.size,
      'registry': jsonDecode(reg.toJson()),
    });
  }

  Future<Response> _setCapabilities(Request req) async {
    final body = await _body(req);
    final e = _extras();
    ModelRegistry reg;
    if (body['models_dev'] is String) {
      reg = ModelRegistry.fromModelsDev(body['models_dev'] as String);
    } else if (body['capabilities'] is List) {
      reg = ModelRegistry((body['capabilities'] as List)
          .whereType<Map>()
          .map((m) => ModelCapability.fromJson(Map<String, dynamic>.from(m))));
    } else {
      return _json({'error': '需要 capabilities[] 或 models_dev 字符串'}, 400);
    }
    e['model_registry'] = jsonDecode(reg.toJson());
    _writeExtras(e);
    return _json({'ok': true, 'size': reg.size});
  }

  Future<Response> _testProvider(Request req) async {
    final body = await _body(req);
    final base = (body['base'] ?? '').toString();
    final apiKey = (body['api_key'] ?? '').toString();
    if (base.isEmpty) return _json({'ok': false, 'error': 'base is required'}, 400);
    final protocol = resolveProtocol(body['protocol']);
    final spec = buildConnectionTestSpec(base, apiKey, protocol);
    final client = HttpClient();
    try {
      final uri = Uri.parse(spec['uri'].toString());
      final rq = await client
          .openUrl(spec['method'].toString(), uri)
          .timeout(const Duration(seconds: 10));
      final headers = spec['headers'];
      if (headers is Map) {
        headers.forEach((k, v) => rq.headers.set(k.toString(), v.toString()));
      }
      final b = spec['body'];
      if (b != null && b.toString().isNotEmpty) rq.add(utf8.encode(b.toString()));
      final rs = await rq.close().timeout(const Duration(seconds: 12));
      final raw = await rs.transform(utf8.decoder).join();
      return _json({
        'ok': rs.statusCode < 400,
        'status': rs.statusCode,
        'protocol': protocolName(protocol),
        'body': raw.length > 500 ? raw.substring(0, 500) : raw,
      });
    } catch (e) {
      return _json({'ok': false, 'error': '连接测试失败: $e'}, 502);
    } finally {
      client.close();
    }
  }

  // ---------------- 定时触发收件箱 ----------------

  Response _getInbox(Request req) {
    final e = _extras();
    final items = (e['inbox'] as List?) ?? const [];
    final unread = items
        .where((x) => x is Map && x['read'] != true)
        .length;
    return _json({'items': items, 'unread': unread, 'total': items.length});
  }

  Future<Response> _markInboxRead(Request req) async {
    final body = await _body(req);
    final e = _extras();
    final items = List<dynamic>.from((e['inbox'] as List?) ?? const []);
    final all = body['all'] == true;
    final ids = ((body['ids'] as List?) ?? const [])
        .map((x) => x.toString())
        .toSet();
    var changed = 0;
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (it is! Map || it['read'] == true) continue;
      final id = (it['id'] ?? '').toString();
      if (all || ids.contains(id)) {
        items[i] = <String, dynamic>{...Map<String, dynamic>.from(it), 'read': true};
        changed++;
      }
    }
    e['inbox'] = items;
    _writeExtras(e);
    return _json({'ok': true, 'changed': changed});
  }

  // ================= v3 审计 §7.5（第七十三批）：工具确认门回传 =================
  /// POST /api/chat/confirm {convId, id, decision}
  /// - decision ∈ allow / allow_always / deny（其余 → 400，不静默放行）
  /// - id 无挂起（迟到/伪造/已超时）→ ok:false 如实告知（不冒充成功回传）
  /// - convId 校验：挂起事件的会话与回传会话不一致 → 拒绝（防跨会话越权放行）
  /// - 正常 → 唤醒挂起方，工具执行继续/短路
  Future<Response> _chatConfirm(Request req) async {
    final body = await _body(req);
    final l = llm;
    if (l == null) {
      return _json(
          {'ok': false, 'error': '确认门不可用（后端未注入 LlmService）'}, 503);
    }
    final id = (body['id'] ?? '').toString();
    if (id.isEmpty) {
      return _json({'ok': false, 'error': '缺少 id（confirm_request 的唯一 id）'}, 400);
    }
    final decision = parseConfirmDecision(body['decision']);
    if (decision == null) {
      return _json({
        'ok': false,
        'error': 'decision 必须是 allow / allow_always / deny',
      }, 400);
    }
    final convId = (body['convId'] ?? body['conv_id'] ?? '').toString();
    // 会话归属校验：挂起条目登记的 convId 与回传不符 → 拒绝（越权防护）。
    // 挂起条目查表由 gate 内部完成，这里先经 pendingMap 比对——gate 未登记
    // 该 id 时 resolve 也会返回 false，两道防线一致。
    if (!l.confirmGate.hasPending(id, convId)) {
      return _json({
        'ok': false,
        'error': convId.isEmpty
            ? '确认请求不存在或已结束（迟到/已超时/伪造 id）'
            : '确认请求不存在、已结束或不属于该会话（迟到/已超时/越权）',
      }, 404);
    }
    final resolved = l.confirmGate.resolve(id, decision);
    if (!resolved) {
      // 竞态：查表后恰被超时摘除——如实告知。
      return _json({'ok': false, 'error': '确认请求刚刚超时，未生效'}, 409);
    }
    store.log('info', 'confirm_gate',
        '回传决定 id=$id decision=${body['decision']} conv=$convId');
    return _json({'ok': true, 'decision': body['decision']});
  }

  // ---------------- 文档解析 ----------------

  Future<Response> _parseDocument(Request req) async {
    final body = await _body(req);
    final name = _baseName((body['name'] ?? '').toString());
    if (name.isEmpty) return _json({'error': 'name is required'}, 400);
    final f = File(
        '${workspaceDir.isEmpty ? '.' : workspaceDir}/uploads/$name');
    if (!f.existsSync()) {
      return _json({'error': 'file not found: $name'}, 404);
    }
    final maxChars =
        int.tryParse((body['max_chars'] ?? '20000').toString()) ?? 20000;
    final doc = parseDocument(name, f.readAsBytesSync(), maxChars: maxChars);
    return _json({
      'ok': doc.ok,
      'name': doc.name,
      'format': doc.format,
      'text': doc.text,
      'error': doc.error,
      'visible': doc.toVisibleText(),
    });
  }

  // ================= v1.4.34 审计 A4：价格表 + 成本报表 =================

  /// 价格表存 config.extras.model_prices：
  /// { '<model-id>': {'prompt': 2.5, 'completion': 10.0} }（USD / 1M tokens）。
  /// 用户自填；G7 原则——绝不内置伪造的厂商价格。
  Map<String, dynamic> _modelPrices() {
    final e = store.config['extras'];
    if (e is! Map || e['model_prices'] is! Map) return <String, dynamic>{};
    return Map<String, dynamic>.from(e['model_prices'] as Map);
  }

  Future<Response> _getUsagePrices(Request req) async =>
      _json({'ok': true, 'prices': _modelPrices()});

  Future<Response> _setUsagePrices(Request req) async {
    final body = await _body(req);
    final prices = body['prices'];
    if (prices is! Map) {
      return _json({'error': 'prices (Map) is required'}, 400);
    }
    // 逐条校验：数值必须 ≥ 0（容错字符串数字）。
    final clean = <String, dynamic>{};
    for (final entry in prices.entries) {
      final k = entry.key.toString();
      if (k.isEmpty) continue;
      final v = entry.value;
      if (v is Map) {
        final p = _numOrNegative(v['prompt']);
        final c = _numOrNegative(v['completion']);
        if (p == null || p < 0 || c == null || c < 0) {
          return _json({'error': 'invalid price for model "$k"'}, 400);
        }
        clean[k] = {'prompt': p, 'completion': c};
      } else if (v is num || v is String) {
        final p = _numOrNegative(v);
        if (p == null || p < 0) {
          return _json({'error': 'invalid price for model "$k"'}, 400);
        }
        clean[k] = {'prompt': p, 'completion': p};
      }
    }
    final e = store.config['extras'] is Map
        ? Map<String, dynamic>.from(store.config['extras'] as Map)
        : <String, dynamic>{};
    e['model_prices'] = clean;
    store.config['extras'] = e;
    store.markDirty();
    return _json({'ok': true, 'prices': clean});
  }

  double? _numOrNegative(Object? v) =>
      v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');

  /// 按模型成本报表：stats.per_model 聚合 × 价格表换算。
  /// - 无 per_model 数据 → 空表 + total 0（不报错，未用过自然没有）。
  /// - 未配置价格的模型 → price_known=false，cost 如实为 null。
  // v3 审计不完整#13（第六十九批）：逐次用量记录查询。
  // GET /api/usage/records?provider=&model=&tag=&limit=&offset=&aggregate=
  // - 过滤：provider（v 键）/ model（m 键）/ tag（g 键 = convId）
  // - limit/offset：分页（limit 默认 100、上限 1000，倒序最新在前）
  // - aggregate=provider|model|tag|day：按维度聚合（非法值回退逐次列表）
  // 旧数据无 v/g 键如实缺省不伪造。
  Future<Response> _getUsageRecords(Request req) async {
    final q = req.url.queryParameters;
    final provider = (q['provider'] ?? '').trim();
    final model = (q['model'] ?? '').trim();
    final tag = (q['tag'] ?? '').trim();
    var limit = int.tryParse(q['limit'] ?? '') ?? 100;
    if (limit <= 0) limit = 100;
    if (limit > 1000) limit = 1000;
    var offset = int.tryParse(q['offset'] ?? '') ?? 0;
    if (offset < 0) offset = 0;
    final aggregate = (q['aggregate'] ?? '').trim();
    final aggregateMode = switch (aggregate) {
      'provider' || 'model' || 'tag' || 'day' => aggregate,
      _ => '',
    };

    Iterable<Map<String, dynamic>> rows = store.usageLog;
    if (provider.isNotEmpty) {
      rows = rows.where((r) => (r['v'] ?? '') == provider);
    }
    if (model.isNotEmpty) {
      rows = rows.where((r) => (r['m'] ?? '') == model);
    }
    if (tag.isNotEmpty) {
      rows = rows.where((r) => (r['g'] ?? '') == tag);
    }
    // 新记录在前（usageLog 追加序 = 时间升序，倒序取最新）。
    final all = rows.toList();
    final total = all.length;

    if (aggregateMode.isNotEmpty) {
      final key = switch (aggregateMode) {
        'provider' => (Map<String, dynamic> r) => (r['v'] ?? '') as String,
        'model' => (Map<String, dynamic> r) => (r['m'] ?? '') as String,
        'tag' => (Map<String, dynamic> r) => (r['g'] ?? '') as String,
        'day' => (Map<String, dynamic> r) =>
            (r['t'] ?? '').toString().length >= 10
                ? (r['t'] ?? '').toString().substring(0, 10)
                : '',
        _ => (Map<String, dynamic> r) => '',
      };
      final groups = <String, Map<String, dynamic>>{};
      for (final r in all) {
        final k = key(r);
        final g = groups.putIfAbsent(
            k, () => <String, dynamic>{
          'key': k, 'prompt': 0, 'completion': 0, 'requests': 0});
        g['prompt'] = ((g['prompt'] ?? 0) as int) +
            ((r['p'] ?? 0) as num).toInt();
        g['completion'] = ((g['completion'] ?? 0) as int) +
            ((r['c'] ?? 0) as num).toInt();
        g['requests'] = ((g['requests'] ?? 0) as int) + 1;
      }
      final list = groups.values.toList()
        ..sort((a, b) => (((b['prompt'] as int) + (b['completion'] as int))
            .compareTo((a['prompt'] as int) + (a['completion'] as int))));
      return _json({
        'ok': true,
        'aggregate': aggregate,
        'total': total,
        'groups': list,
      });
    }

    final page = (total - offset) > 0
        ? all.reversed.skip(offset).take(limit).toList()
        : <Map<String, dynamic>>[];
    // 展开为自描述键（t/p/c/m/v/g → 长键），调用方无需知晓短键约定。
    final mapped = page
        .map((r) => <String, dynamic>{
              't': r['t'],
              'prompt_tokens': ((r['p'] ?? 0) as num).toInt(),
              'completion_tokens': ((r['c'] ?? 0) as num).toInt(),
              if ((r['m'] ?? '') != '') 'model': r['m'],
              if ((r['v'] ?? '') != '') 'provider': r['v'],
              if ((r['g'] ?? '') != '') 'tag': r['g'],
            })
        .toList();
    return _json({
      'ok': true,
      'total': total,
      'limit': limit,
      'offset': offset,
      'records': mapped,
    });
  }

  Future<Response> _getUsageCost(Request req) async {
    final prices = _modelPrices();
    final perModel = store.stats['per_model'];
    final rows = <Map<String, dynamic>>[];
    var totalCost = 0.0;
    var knownCount = 0;
    if (perModel is Map) {
      perModel.forEach((model, v) {
        if (v is! Map) return;
        final prompt = (((v['prompt'] ?? 0) as num).toInt());
        final completion = (((v['completion'] ?? 0) as num).toInt());
        final price = prices[model.toString()];
        double? cost;
        var known = false;
        if (price is Map) {
          final p = _numOrNegative(price['prompt']) ?? 0;
          final c = _numOrNegative(price['completion']) ?? 0;
          cost = prompt / 1e6 * p + completion / 1e6 * c;
          known = true;
          totalCost += cost;
          knownCount++;
        }
        rows.add(<String, dynamic>{
          'model': model.toString(),
          'prompt_tokens': prompt,
          'completion_tokens': completion,
          'requests': (((v['requests'] ?? 0) as num).toInt()),
          'price_known': known,
          'cost_usd': cost,
        });
      });
    }
    rows.sort((a, b) =>
        ((b['prompt_tokens'] as int) + (b['completion_tokens'] as int))
            .compareTo((a['prompt_tokens'] as int) + (a['completion_tokens'] as int)));
    return _json({
      'ok': true,
      'total_cost_usd': totalCost,
      'priced_models': knownCount,
      'total_models': rows.length,
      'rows': rows,
    });
  }
  // ================= v5 S-6：年度报告 =================
  /// GET /api/annual-report?year=YYYY（缺省当年）。installAt 用 data 目录
  /// 创建时间近似（AGN store 无首装时间戳，如实近似并标注）。
  Future<Response> _getAnnualReport(Request req) async {
    final q = req.url.queryParameters;
    final now = DateTime.now();
    var year = now.year;
    if ((q['year'] ?? '').isNotEmpty) {
      final parsed = int.tryParse(q['year']!);
      if (parsed == null || parsed < 1970 || parsed > now.year + 1) {
        return _json({'ok': false, 'error': 'year 参数非法（1970-${now.year + 1}）'}, 400);
      }
      year = parsed;
    }
    final report = buildAnnualReport(
      year: year,
      conversations: store.conversations,
      usageLog: store.usageLog,
      memoriesCount: store.memories.length,
      personasCount: store.personas.length,
      workflowsCount: store.workflows.length,
      favoritesCount: store.messageFavorites.length,
      toolStats: store.toolUsageOfYear(year),
      now: now,
    );
    if (report == null) {
      return _json({'ok': false, 'error': '年份 $year 尚未开始'}, 400);
    }
    return _json({'ok': true, 'year': year, 'report': report});
  }
  // ================= v1.4.34 审计 L3：消息级收藏夹 =================
  // ================= v1.4.34 审计 E1：工作流持久化 CRUD =================
  Future<Response> _listWorkflows(Request req) async {
    return _json({
      'ok': true,
      'count': store.workflows.length,
      'workflows': store.workflows,
    });
  }

  Future<Response> _saveWorkflow(Request req) async {
    final body = await _body(req);
    final id = (body['id'] ?? '').toString();
    final name = (body['name'] ?? '').toString();
    if (id.isEmpty || name.isEmpty) {
      return _json({'error': 'id and name are required'}, 400);
    }
    final steps = (body['steps'] as List? ?? const [])
        .whereType<Map>()
        .map((s) => Map<String, dynamic>.from(s))
        .toList();
    if (steps.isEmpty) {
      return _json({'error': 'steps must be a non-empty list'}, 400);
    }
    // 校验每个 step 的必备字段（id/tool；args 可选）
    for (final s in steps) {
      if ((s['id'] ?? '').toString().isEmpty ||
          (s['tool'] ?? '').toString().isEmpty) {
        return _json({'error': 'each step needs id and tool'}, 400);
      }
    }
    final onFail = (body['on_fail'] ?? 'stop').toString();
    if (onFail != 'stop' && onFail != 'continue') {
      return _json({'error': 'on_fail must be stop or continue'}, 400);
    }
    final wf = <String, dynamic>{
      'id': id,
      'name': name,
      'steps': steps,
      'on_fail': onFail,
    };
    // upsert：同 id 覆盖（保存即更新）
    final idx =
        store.workflows.indexWhere((w) => (w['id'] ?? '') == id);
    if (idx >= 0) {
      store.workflows[idx] = wf;
    } else {
      store.workflows.add(wf);
    }
    store.markDirty();
    return _json({'ok': true, 'workflow': wf, 'created': idx < 0});
  }

  Future<Response> _getWorkflow(Request req, String id) async {
    final wf = store.workflows
        .where((w) => (w['id'] ?? '') == id)
        .firstOrNull;
    if (wf == null) return _json({'error': 'workflow not found: $id'}, 404);
    return _json({'ok': true, 'workflow': wf});
  }

  Future<Response> _deleteWorkflow(Request req, String id) async {
    final before = store.workflows.length;
    store.workflows.removeWhere((w) => (w['id'] ?? '') == id);
    final removed = store.workflows.length < before;
    if (removed) store.markDirty();
    return _json({'ok': true, 'removed': removed});
  }

  // ================= v1.4.34 审计 B11：Userscript CRUD =================
  Future<Response> _listUserscripts(Request req) async {
    // 列表不回传 code 全文（省流量；详情/注入走单查）。
    final rows = <Map<String, dynamic>>[
      for (final s in store.userscripts)
        <String, dynamic>{
          ...s,
          'code': null,
        }
    ];
    return _json({
      'ok': true,
      'count': rows.length,
      'userscripts': rows,
    });
  }
  Future<Response> _installUserscript(Request req) async {
    final body = await _body(req);
    final code = (body['code'] ?? '').toString();
    if (code.isEmpty) {
      return _json({'error': 'code is required'}, 400);
    }
    final r = installUserscript(store.userscripts, code);
    if (r['ok'] == true) {
      store.markDirty();
    }
    return _json(r, r['ok'] == true ? 200 : 400);
  }
  Future<Response> _getUserscript(Request req, String name) async {
    final s = store.userscripts
        .where((s) => (s['name'] ?? '') == name)
        .firstOrNull;
    if (s == null) return _json({'error': 'userscript not found: $name'}, 404);
    return _json({'ok': true, 'userscript': s});
  }
  Future<Response> _deleteUserscript(Request req, String name) async {
    final before = store.userscripts.length;
    store.userscripts.removeWhere((s) => (s['name'] ?? '') == name);
    final removed = store.userscripts.length < before;
    if (removed) store.markDirty();
    return _json({'ok': true, 'removed': removed});
  }
  Future<Response> _toggleUserscript(Request req, String name) async {
    final s = store.userscripts
        .where((s) => (s['name'] ?? '') == name)
        .firstOrNull;
    if (s == null) return _json({'error': 'userscript not found: $name'}, 404);
    s['enabled'] = s['enabled'] != true; // 单次真翻转（null/缺省=启用 → 停用）
    store.markDirty();
    return _json({'ok': true, 'name': name, 'enabled': s['enabled']});
  }
  Future<Response> _runStoredWorkflow(Request req, String id) async {
    final wf = store.workflows
        .where((w) => (w['id'] ?? '') == id)
        .firstOrNull;
    if (wf == null) return _json({'error': 'workflow not found: $id'}, 404);
    // 引用持久化定义执行：REST 面仅验证定义可执行（工具桥接需
    // 会话上下文，正式执行经 run_workflow 工具——同引擎同语义）。
    final run = await runWorkflow(
      WorkflowDef.fromJson(wf),
      (tool, args) async => <String, dynamic>{
        'success': false,
        'error': 'REST run 未接 tool bridge，请经 run_workflow 工具执行',
      },
    );
    return _json({'ok': run.ok, 'run': run.toJson()});
  }

  // ================= v1.4.34 审计 L3 复用（勿动） =================
  // ================= v1.4.34 审计 L6：消息队列（离线排队发送/恢复） =================
  // ================= v1.4.34 审计 M4：三方迁移导入器 =================
  Future<Response> _importExternalData(Request req) async {
    final body = await _body(req);
    final format = (body['format'] ?? '').toString().trim();
    if (format.isEmpty) {
      return _json({'error': 'format is required (chatbox/cherrystudio/deepseek)'}, 400);
    }
    // v4 审计批：AGN 自有格式（.agn.json）导入委派 AGN 导入核心逻辑。
    // shelf 的 Request body 只能读一次，故此处把已解析的 body 直接传入，
    // 不再重复读流（_agnImportCore 只处理 Map）。
    if (format.toLowerCase() == kAgnExportFormat) {
      return _agnImportCore(body);
    }
    if (!['chatbox', 'cherrystudio', 'cherry_studio', 'deepseek']
        .contains(format.toLowerCase())) {
      return _json({'error': 'unknown format: $format'}, 400);
    }
    final data = body['data'];
    if (data is! Map) {
      return _json({'error': 'data must be a JSON object'}, 400);
    }
    final r = importFrom(format, Map<String, dynamic>.from(data));
    if (r.imported == 0) {
      // 格式正确但无可导入会话：如实返回（不伪造成功）
      return _json({
        'ok': false,
        'error': '未解析到可导入会话（检查导出格式）',
        'imported': 0,
        'skipped': r.skipped,
      }, 422);
    }
    // dry_run：只验证解析不入库
    final dryRun = body['dry_run'] == true;
    if (!dryRun) {
      store.conversations.addAll(r.conversations);
      store.markDirty();
    }
    return _json({
      'ok': true,
      'dry_run': dryRun,
      'imported': r.imported,
      'skipped': r.skipped,
      if (dryRun)
        'preview': r.conversations.take(3).map((c) => {
              'id': c['id'],
              'title': c['title'],
              'messages': ((c['messages'] as List).length),
            }).toList(),
    });
  }
  // ================= v1.4.34 审计 R2：RikkaHub / Operit 双向互导 =================
  /// POST /api/migrate/import
  /// body: {format: 'rikkahub'|'operit', data: {...}, dry_run?}
  Future<Response> _migrateImport(Request req) async {
    final body = await _body(req);
    final format = (body['format'] ?? '').toString().trim().toLowerCase();
    if (format.isEmpty) {
      return _json({'ok': false,
        'error': 'format is required (rikkahub / operit)'}, 400);
    }
    final data = body['data'];
    if (data is! Map) {
      return _json({'ok': false, 'error': 'data must be a JSON object'}, 400);
    }
    final r = migrateImport(format, Map<String, dynamic>.from(data));
    if (r['error'] != null) {
      return _json({'ok': false, 'error': r['error']}, 400);
    }
    final imported = (r['imported'] ?? 0) as int;
    if (imported == 0) {
      // 格式正确但无可导入会话：如实返回（不伪造成功）
      return _json({
        'ok': false,
        'error': '未解析到可导入会话（检查导出格式）',
        'imported': 0,
        'skipped': r['skipped'],
      }, 422);
    }
    final dryRun = body['dry_run'] == true;
    if (!dryRun) {
      store.conversations
          .addAll((r['conversations'] as List).cast<Map<String, dynamic>>());
      store.markDirty();
    }
    return _json({
      'ok': true,
      'format': format,
      'dry_run': dryRun,
      'imported': imported,
      'skipped': r['skipped'],
      if (r['nodes_skipped'] != null) 'nodes_skipped': r['nodes_skipped'],
      if (dryRun)
        'preview': (r['conversations'] as List).take(3).map((c) => {
              'id': c['id'],
              'title': c['title'],
              'messages': ((c['messages'] as List).length),
            }).toList(),
    });
  }

  /// POST /api/migrate/export
  /// body: {format: 'rikkahub'|'operit', conversation_ids?: [...], all?: bool}
  /// 不传 conversation_ids 且 all != true → 400（不导出整个库以免误操作）。
  Future<Response> _migrateExport(Request req) async {
    final body = await _body(req);
    final format = (body['format'] ?? '').toString().trim().toLowerCase();
    if (format.isEmpty) {
      return _json({'ok': false,
        'error': 'format is required (rikkahub / operit)'}, 400);
    }
    final ids = body['conversation_ids'];
    final all = body['all'] == true;
    if (ids is! List && !all) {
      return _json({
        'ok': false,
        'error': '需指定 conversation_ids 数组，或 all: true 导出全部',
      }, 400);
    }
    final selected = all
        ? store.conversations
        : store.conversations
            .where((c) => ids.contains(c['id']))
            .toList();
    if (selected.isEmpty) {
      return _json({'ok': false,
        'error': '未匹配到任何会话（ids 无效或库为空）'}, 422);
    }
    final r = migrateExport(format, selected);
    if (r['ok'] != true) {
      return _json(r, 400);
    }
    return _json(r);
  }
  // ================= v4 第八章（第 104 批）：数据导出与导入 =================
  /// GET /api/export —— AGN 自有格式全量导出（.agn.json 内容）。
  ///
  /// 敏感过滤在纯函数层（sanitizeConfigForExport）；此处导出后再自检一次
  /// （findSensitiveLeaks 非空 → 500，绝不把带凭据的文件交出去）。
  Response _agnExport(Request req) {
    final export = buildAgnExport(
      conversations: store.conversations,
      memories: store.memories,
      config: store.config,
      personas: store.personas,
    );
    final leaks = findSensitiveLeaks(export);
    if (leaks.isNotEmpty) {
      return _json({
        'ok': false,
        'error': '导出自检发现敏感字段泄漏（已拦截）: ${leaks.join(', ')}',
      }, 500);
    }
    return _json(export);
  }
  /// POST /api/import —— .agn.json 导入。
  /// body：导出文件 JSON 对象本体（GET /api/export 的产物）。
  ///
  /// 事务式：importAgnExport 全量校验通过后才在 commit 回调落库；
  /// commit 内任何异常（cast 崩溃等）→ 快照回滚（与 _restoreLocalBackup
  /// 同构），已写入部分全部还原，绝不留半截数据。
  /// .agn.json 导入核心（body 已解析；由 _importExternalData 在
  /// format=='agn-export' 时委派，shelf Request body 只能读一次）。
  Response _agnImportCore(Map<String, dynamic> body) {
    if (body.isEmpty) {
      return _json({'ok': false, 'error': '导入内容为空（需要 .agn.json 导出文件的 JSON 对象）'}, 400);
    }
    // 快照（事务回滚用）
    final snapConvs = List<Map<String, dynamic>>.from(store.conversations);
    final snapMemories = List<Map<String, dynamic>>.from(store.memories);
    final snapPersonas = List<Map<String, dynamic>>.from(store.personas);
    final snapConfig = Map<String, dynamic>.from(store.config);
    final result = importAgnExport(
      body,
      existingConversationIds:
          store.conversations.map((c) => (c['id'] ?? '').toString()),
      existingPersonaIds0:
          store.personas.map((p) => (p['id'] ?? '').toString()),
      commit: ({
        required conversations,
        required memories,
        required config,
        personas = const [],
      }) {
        try {
          store.conversations.addAll(conversations);
          store.memories.addAll(memories);
          store.personas.addAll(personas);
          if (config.isNotEmpty) {
            mergeConfigInto(store.config, config);
          }
          store.markDirty();
        } catch (e) {
          // 回滚（事务保证：无部分写入）
          store.conversations
            ..clear()
            ..addAll(snapConvs);
          store.memories
            ..clear()
            ..addAll(snapMemories);
          store.personas
            ..clear()
            ..addAll(snapPersonas);
          store.config
            ..clear()
            ..addAll(snapConfig);
          store.markDirty();
          rethrow;
        }
      },
    );
    if (!result.ok) {
      return _json({'ok': false, 'error': result.error}, 400);
    }
    return _json({
      'ok': true,
      'conversations_imported': result.conversationsImported,
      'conversations_skipped': result.conversationsSkipped,
      'memories_imported': result.memoriesImported,
      'personas_imported': result.personasImported,
      'personas_skipped': result.personasSkipped,
      'config_merged': result.configMerged,
    });
  }

  /// POST /api/export/target —— 导出为其他家格式。
  /// body：{format: dshgo|operit|rikkahub, conversation_ids?: [...], all?: bool}
  /// 与 /api/migrate/export 同防误操作口径：不传 ids 且非 all → 400。
  Future<Response> _exportToTarget(Request req) async {
    final body = await _body(req);
    final format = (body['format'] ?? '').toString().trim().toLowerCase();
    if (format.isEmpty) {
      return _json({'ok': false,
        'error': 'format is required（dshgo / operit / rikkahub）'}, 400);
    }
    if (!kExportTargetFormats.containsKey(format)) {
      return _json({'ok': false,
        'error': 'unknown format: $format（支持 dshgo / operit / rikkahub）'}, 400);
    }
    final ids = body['conversation_ids'];
    final all = body['all'] == true;
    if (ids is! List && !all) {
      return _json({
        'ok': false,
        'error': '需指定 conversation_ids 数组，或 all: true 导出全部',
      }, 400);
    }
    final selected = all
        ? store.conversations
        : store.conversations.where((c) => ids.contains(c['id'])).toList();
    if (selected.isEmpty) {
      return _json({'ok': false,
        'error': '未匹配到任何会话（ids 无效或库为空）'}, 422);
    }
    // v5 P2-39：dshgo 导出带 uploads 目录路径——用户消息附件图片
    // 从 workspace/uploads/ 读出进 assets 段（内容寻址 id，与对端一致）。
    final r = exportToTarget(format, selected, uploadsDir: '$_wsRoot/uploads');
    if (r['ok'] != true) {
      return _json(r, 400);
    }
    return _json(r);
  }
  /// POST /api/import/deepseek —— DeepSeek 网页端单会话 JSON 导入。
  /// body：{data: <单会话 JSON 对象>}（网页端导出 ZIP 内 chat_sessions/
  /// <uuid>.json 的内容）。
  Future<Response> _importDeepSeekWeb(Request req) async {
    final body = await _body(req);
    final data = body['data'];
    if (data is! Map) {
      return _json({
        'ok': false,
        'error': 'data 必须为 DeepSeek 网页端单会话 JSON 对象',
      }, 400);
    }
    final Map<String, dynamic> conv;
    try {
      conv = parseDeepSeekWeb(data);
    } on FormatException catch (e) {
      return _json({'ok': false, 'error': e.message}, 400);
    }
    final skippedFrags = conv.remove('ds_skipped_fragments');
    // 会话 id 去重：已存在同 id → 422 如实报（前端可提示用户）
    final id = (conv['id'] ?? '').toString();
    if (store.conversations.any((c) => (c['id'] ?? '') == id)) {
      return _json({
        'ok': false,
        'error': '会话已存在（id=$id，重复导入请先删除）',
        'imported': 0,
      }, 422);
    }
    store.conversations.insert(0, conv);
    store.markDirty();
    return _json({
      'ok': true,
      'imported': 1,
      'conversation': {
        'id': conv['id'],
        'title': conv['title'],
        'messages': (conv['messages'] as List).length,
      },
      if (skippedFrags is Map && skippedFrags.isNotEmpty)
        'skipped_fragments': skippedFrags,
    });
  }
  // ================= v1.4.34 审计 J3：主题预设 + 助手预设 =================
  /// config 深合并（与 Api._mergeInto 同构：只覆盖同名键、保留未提及子键）。
  void _mergeGeneral(Map<String, dynamic> base, Map<String, dynamic> patch) {
    patch.forEach((k, v) {
      if (v is Map && base[k] is Map) {
        final sub = Map<String, dynamic>.from(base[k] as Map);
        _mergeGeneral(sub, Map<String, dynamic>.from(v));
        base[k] = sub;
      } else {
        base[k] = v;
      }
    });
  }
  Future<Response> _listThemePresets(Request req) async {
    return _json({'ok': true, 'presets': kThemePresets});
  }
  Future<Response> _applyThemePreset(Request req) async {
    final body = await _body(req);
    final id = (body['preset_id'] ?? body['id'] ?? '').toString().trim();
    if (id.isEmpty) {
      return _json({'error': 'preset_id is required'}, 400);
    }
    final patch = themePresetPatch(id);
    if (patch.isEmpty) {
      return _json({'error': 'unknown preset: $id'}, 404);
    }
    // 深合并进 config.general（与 PATCH /config 同一机制；configRevision 广播）
    final general = (store.config['general'] ?? const {}) as Map;
    final merged = <String, dynamic>{...general, ...patch};
    _mergeGeneral(store.config, {'general': merged});
    store.markDirty();
    return _json({'ok': true, 'preset_id': id, 'applied': patch});
  }
  Future<Response> _importAssistantPreset(Request req) async {
    final body = await _body(req);
    final data = body['data'];
    if (data is! Map) {
      return _json({'error': 'data must be a JSON object'}, 400);
    }
    final r = parseAssistantPreset(Map<String, dynamic>.from(data));
    if (r.imported == 0) {
      return _json({
        'ok': false,
        'error': r.skippedReasons.isNotEmpty
            ? r.skippedReasons.first
            : '未解析到助手条目',
        'imported': 0,
        'skipped': r.skippedReasons,
      }, 422);
    }
    final dryRun = body['dry_run'] == true;
    if (!dryRun) {
      // personas 骨架入库（与 POST /personas 同构；重名不覆盖——加序号后缀）
      var name = r.persona['name'] as String;
      if (store.personas.any((p) => p['name'] == name)) {
        var i = 2;
        while (store.personas.any((p) => p['name'] == '$name ($i)')) {
          i++;
        }
        name = '$name ($i)';
      }
      store.personas.add(<String, dynamic>{
        'id': Ids.next('p'),
        'name': name,
        'emoji': '',
        'avatar': '',
        'color': 0xFFA5B4FC,
        'desc': r.persona['desc'] ?? '',
        'prompt': r.persona['prompt'] ?? '',
        'character_setting': '',
        'opening_statement': '',
        'other_content_chat': '',
        'other_content_voice': '',
        'advanced_custom_prompt': '',
        'marks': '',
        'tags': r.persona['tags'] ?? <String>[],
        'is_default': false,
      });
      if (r.generalPatch.isNotEmpty) {
        final general = (store.config['general'] ?? const {}) as Map;
        final merged = <String, dynamic>{...general, ...r.generalPatch};
        _mergeGeneral(store.config, {'general': merged});
      }
      store.markDirty();
    }
    return _json({
      'ok': true,
      'dry_run': dryRun,
      'imported': r.imported,
      'name': dryRun
          ? (r.names.isNotEmpty ? r.names.first : null)
          : (store.personas.isNotEmpty ? store.personas.last['name'] : null),
      if (r.generalPatch.isNotEmpty) 'theme_applied': r.generalPatch,
      if (r.skippedReasons.isNotEmpty) 'skipped': r.skippedReasons,
    });
  }
  // v1.4.34 审计 O1：Skills 三路导入 handler。
  // 模式判定：mode=zip(markdown→base64_zip)/markdown/github(url)；或按
  // body 键自动识别（zip_base64 / markdown / github_url）。
  Future<Response> _importSkills(Request req) async {
    final body = await _body(req);
    final dryRun = body['dry_run'] == true;
    final mode = (body['mode'] ?? '').toString().trim().toLowerCase();
    // —— GitHub URL 路 ——
    final ghUrl = (body['github_url'] ?? body['url'] ?? '').toString().trim();
    if (mode == 'github' || (mode.isEmpty && ghUrl.isNotEmpty)) {
      if (ghUrl.isEmpty) {
        return _json({'error': 'github_url is required'}, 400);
      }
      final branch = (body['branch'] ?? '').toString().trim();
      // v4 R2（第九十五批）：GitHub 拉取镜像——store.config['github_mirror']
      // 缺省 gh-proxy；空串 = 直连。直连失败自动镜像重试一次。
      final mirrorRaw = store.config['github_mirror'];
      final mirror = mirrorRaw is String ? mirrorRaw : kDefaultGithubMirror;
      final r = await importSkillFromGithub(
          ghUrl, branch: branch.isEmpty ? null : branch, mirror: mirror);
      if (r.imported == 0) {
        return _json({
          'ok': false,
          'error': switch (r.source) {
            'bad_url' => '无法解析 GitHub URL（需要 owner/repo 或完整 codeload 链接）',
            'network_error' => 'tarball 拉取失败（网络不可达或仓库不存在）',
            'no_skills_dir' => '仓库内未找到 .md 文件',
            'no_md_in_skills' => '仓库内无 skills/skill/agents 目录下的 .md',
            _ => '未导入任何技能',
          },
          'imported': 0,
        }, 422);
      }
      final saved = dryRun ? 0 : _upsertSkills(r.skills);
      return _json({
        'ok': true,
        'dry_run': dryRun,
        'imported': r.imported,
        'skipped': r.skipped,
        'source': r.source,
        if (dryRun) 'preview': r.skills.take(5).map((s) => s['name']).toList(),
        if (!dryRun) 'saved': saved,
      });
    }
    // —— 本地 ZIP 路（base64）——
    final zipB64 = (body['zip_base64'] ?? body['base64_zip'] ?? '').toString();
    if (mode == 'zip' || (mode.isEmpty && zipB64.isNotEmpty)) {
      if (zipB64.isEmpty) {
        return _json({'error': 'zip_base64 is required'}, 400);
      }
      Uint8List zipBytes;
      try {
        zipBytes = base64Decode(zipB64);
      } catch (e) {
        return _json({'error': 'zip_base64 解码失败: $e'}, 400);
      }
      final r = importSkillFromZipBytes(zipBytes);
      if (r.imported == 0) {
        return _json({
          'ok': false,
          'error': 'ZIP 内未找到可导入的 .md 技能文件',
          'imported': 0,
          'skipped': r.skipped,
        }, 422);
      }
      final saved = dryRun ? 0 : _upsertSkills(r.skills);
      return _json({
        'ok': true,
        'dry_run': dryRun,
        'imported': r.imported,
        'skipped': r.skipped,
        'source': r.source,
        if (dryRun) 'preview': r.skills.take(5).map((s) => s['name']).toList(),
        if (!dryRun) 'saved': saved,
      });
    }
    // —— 单 Markdown 路 ——
    final md = (body['markdown'] ?? body['content'] ?? '').toString();
    if (mode == 'markdown' || mode.isEmpty) {
      if (md.trim().isEmpty) {
        return _json({'error': 'markdown content is required'}, 400);
      }
      final name = (body['name'] ?? '').toString().trim();
      final r = importSkillFromMarkdown(md, sourcePath: name.isEmpty ? 'inline.md' : '$name.md');
      if (r.imported == 0) {
        return _json({'error': 'markdown 内容为空'}, 422);
      }
      final saved = dryRun ? 0 : _upsertSkills(r.skills);
      return _json({
        'ok': true,
        'dry_run': dryRun,
        'imported': r.imported,
        'source': r.source,
        if (dryRun) 'preview': r.skills.map((s) => s['name']).toList(),
        if (!dryRun) 'saved': saved,
      });
    }
    return _json({'error': 'unknown mode: $mode'}, 400);
  }
  /// 技能入库（同名覆盖 upsert，与 POST /skills 语义一致）。
  int _upsertSkills(List<Map<String, dynamic>> skills) {
    var n = 0;
    for (final sk in skills) {
      final name = (sk['name'] ?? '').toString();
      if (name.isEmpty) continue;
      final i = store.skills.indexWhere((s) => s['name'] == name);
      if (i >= 0) {
        store.skills[i] = sk;
      } else {
        store.skills.add(sk);
      }
      n++;
    }
    if (n > 0) store.markDirty();
    return n;
  }
  List<Map<String, dynamic>> _queue() {
    final e = store.config['extras'];
    if (e is! Map || e['message_queue'] is! List) {
      return [];
    }
    return (e['message_queue'] as List)
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  void _saveQueue(List<Map<String, dynamic>> q) {
    final e = Map<String, dynamic>.from(store.config['extras'] as Map? ?? {});
    e['message_queue'] = q;
    store.config['extras'] = e;
    store.markDirty();
  }

  Future<Response> _enqueueMessage(Request req) async {
    final body = await _body(req);
    final convId = (body['conv_id'] ?? '').toString();
    final content = (body['content'] ?? '').toString();
    final model = (body['model'] ?? '').toString();
    if (convId.isEmpty || content.isEmpty) {
      return _json({'error': 'conv_id and content are required'}, 400);
    }
    // 会话必须存在（防伪造队列指向空引用）
    if (store.convById(convId) == null) {
      return _json({'error': 'conversation not found: $convId'}, 404);
    }
    final q = _queue()..add({
        'id': 'q-${DateTime.now().millisecondsSinceEpoch}',
        'conv_id': convId,
        'content': content,
        'model': model,
        'status': 'pending',
        'attempts': 0,
        'queued_at': DateTime.now().toIso8601String(),
      });
    _saveQueue(q);
    return _json({'ok': true, 'queued': q.length, 'id': q.last['id']});
  }

  Future<Response> _listMessageQueue(Request req) async {
    final q = _queue();
    final status = req.url.queryParameters['status'];
    final list = status == null || status.isEmpty
        ? q
        : q.where((m) => m['status'] == status).toList();
    return _json({'ok': true, 'count': list.length, 'queue': list});
  }

  Future<Response> _deleteQueuedMessage(Request req, String id) async {
    final q = _queue();
    final before = q.length;
    q.removeWhere((m) => (m['id'] ?? '') == id);
    final removed = q.length < before;
    if (removed) _saveQueue(q);
    return _json({'ok': true, 'removed': removed});
  }

  Future<Response> _dispatchQueuedMessage(Request req, String id) async {
    final q = _queue();
    final entry = q.where((m) => (m['id'] ?? '') == id).firstOrNull;
    if (entry == null) {
      return _json({'error': 'queue entry not found: $id'}, 404);
    }
    if (entry['status'] == 'dispatched') {
      return _json({'ok': true, 'already': true, 'status': 'dispatched'});
    }
    // 发送即经现有 streamChat 路径（客户端/前端通过 SSE 消费事件流；
    // REST dispatch 只标记重试语义——真实发送由前端拉取后走 /chat 接口）。
    // 此处如实返回 pending 状态（不冒充已发送）。
    return _json({
      'ok': true,
      'note': 'REST dispatch 为标记语义；真实发送经 /chat SSE 通道',
      'entry': entry,
    });
  }

  Future<Response> _listMessageFavorites(Request req) async {
    final q = req.url.queryParameters;
    var list = store.messageFavorites.toList();
    // 可选过滤：conv_id（按会话）/ role（user/assistant）。
    final convFilter = (q['conv_id'] ?? '').toString();
    if (convFilter.isNotEmpty) {
      list = list
          .where((f) => (f['convId'] ?? '').toString() == convFilter)
          .toList();
    }
    final roleFilter = (q['role'] ?? '').toString();
    if (roleFilter.isNotEmpty) {
      list = list
          .where((f) => (f['role'] ?? '').toString() == roleFilter)
          .toList();
    }
    return _json({'ok': true, 'count': list.length, 'favorites': list});
  }

  Future<Response> _addMessageFavorite(Request req) async {
    final body = await _body(req);
    final convId = (body['conv_id'] ?? body['convId'] ?? '').toString();
    final msgId = (body['msg_id'] ?? body['msgId'] ?? '').toString();
    if (convId.isEmpty || msgId.isEmpty) {
      return _json({'error': 'conv_id and msg_id are required'}, 400);
    }
    // 会话与消息必须真实存在（防伪造收藏指向空引用）。
    final conv = store.conversations
        .where((c) => (c['id'] ?? '').toString() == convId)
        .firstOrNull;
    if (conv == null) {
      return _json({'error': 'conversation not found: $convId'}, 404);
    }
    final msgs = (conv['messages'] as List?) ?? const [];
    Map<String, dynamic>? msg;
    for (final m in msgs) {
      if (m is Map && (m['id'] ?? '').toString() == msgId) {
        msg = Map<String, dynamic>.from(m);
        break;
      }
    }
    if (msg == null) {
      return _json({'error': 'message not found: $msgId'}, 404);
    }
    // 幂等：同 conv+msg 已收藏 → 返回既有条目（不重复插入）。
    final existed = store.messageFavorites
        .where((f) =>
            (f['convId'] ?? '').toString() == convId &&
            (f['msgId'] ?? '').toString() == msgId)
        .firstOrNull;
    if (existed != null) {
      return _json({'ok': true, 'already': true, 'favorite': existed});
    }
    final fav = <String, dynamic>{
      'id': 'fav-${DateTime.now().millisecondsSinceEpoch}',
      'convId': convId,
      'msgId': msgId,
      'convTitle': (conv['title'] ?? '').toString(),
      'role': (msg['role'] ?? '').toString(),
      'content': (msg['content'] ?? '').toString(),
      'note': (body['note'] ?? '').toString(),
      'savedAt': DateTime.now().toIso8601String(),
    };
    store.messageFavorites.add(fav);
    store.markDirty();
    return _json({'ok': true, 'already': false, 'favorite': fav});
  }

  Future<Response> _deleteMessageFavorite(Request req) async {
    final id = req.url.pathSegments.last;
    final before = store.messageFavorites.length;
    store.messageFavorites.removeWhere(
        (f) => (f['id'] ?? '').toString() == id);
    if (store.messageFavorites.length == before) {
      return _json({'error': 'favorite not found: $id'}, 404);
    }
    store.markDirty();
    return _json({'ok': true});
  }

  /// v5 P2-21：PATCH 收藏项（改备注）。不存在 → 404；note 必须为字符串。
  Future<Response> _patchMessageFavorite(Request req) async {
    final id = req.url.pathSegments.last;
    final body = await _body(req);
    final fav = store.messageFavorites
        .where((f) => (f['id'] ?? '').toString() == id)
        .firstOrNull;
    if (fav == null) {
      return _json({'error': 'favorite not found: $id'}, 404);
    }
    if (body['note'] == null) {
      return _json({'error': 'note is required'}, 400);
    }
    fav['note'] = body['note'].toString();
    store.markDirty();
    return _json({'ok': true, 'favorite': fav});
  }

  // ================= v1.4.34 审计 C5：工作区变更追踪 =================

  /// 工作区根（与 llm.dart workspaceDir 同源：绑定目录优先，回退默认）。
  String get _wsRoot {
    final bp = ((store.config['workspace'] ?? const {})['bind_path'] ?? '')
        .toString();
    if (bp.isNotEmpty && Directory(bp).existsSync()) return bp;
    return '${store.dataDir}/workspace';
  }

  /// 遍历工作区文件 → {相对路径: md5}（只记文件，跳过目录；上限 5000 文件）。
  Map<String, String> _scanWorkspaceHashes() {
    final out = <String, String>{};
    final root = Directory(_wsRoot);
    if (!root.existsSync()) return out;
    var count = 0;
    // 用 listSync 递归（工作区为用户数据，量级可控；快照端点为手动触发）。
    for (final e in root.listSync(recursive: true)) {
      if (count >= 5000) break;
      if (e is! File) continue;
      final rel = e.path.substring(root.path.length + 1);
      try {
        final bytes = e.readAsBytesSync();
        out[rel] = _md5Hex(bytes);
        count++;
      } catch (_) {
        // 单文件读取失败（权限/并发删除）→ 跳过，不中断快照
      }
    }
    return out;
  }

  String _md5Hex(List<int> bytes) {
    final digest = crypto.md5.convert(bytes);
    return digest.toString();
  }

  /// 快照持久化（config.extras.workspace_snapshots：时间序，上限 20 份）。
  List<Map<String, dynamic>> _snapshots() {
    final e = store.config['extras'];
    if (e is! Map || e['workspace_snapshots'] is! List) {
      return const <Map<String, dynamic>>[];
    }
    return (e['workspace_snapshots'] as List)
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  Future<Response> _takeWorkspaceSnapshot(Request req) async {
    final hashes = _scanWorkspaceHashes();
    final snap = <String, dynamic>{
      'id': 'ws-${DateTime.now().millisecondsSinceEpoch}',
      'taken_at': DateTime.now().toIso8601String(),
      'file_count': hashes.length,
      'hashes': hashes,
    };
    final list = _snapshots().toList()..add(snap);
    while (list.length > 20) {
      list.removeAt(0);
    }
    final e = store.config['extras'] is Map
        ? Map<String, dynamic>.from(store.config['extras'] as Map)
        : <String, dynamic>{};
    e['workspace_snapshots'] = list;
    store.config['extras'] = e;
    store.markDirty();
    return _json({
      'ok': true,
      'snapshot': {
        'id': snap['id'],
        'taken_at': snap['taken_at'],
        'file_count': snap['file_count'],
      },
    });
  }

  Future<Response> _listWorkspaceSnapshots(Request req) async {
    final list = _snapshots()
        .map((s) => {
              'id': s['id'],
              'taken_at': s['taken_at'],
              'file_count': s['file_count'],
            })
        .toList();
    return _json({'ok': true, 'count': list.length, 'snapshots': list});
  }

  /// 与指定快照（缺 id = 最新一份）对比：added / modified / removed 三组。
  /// 无快照 → 如实空结果 + has_snapshot=false（不报错）。
  Future<Response> _workspaceChangesSinceSnapshot(Request req) async {
    final snaps = _snapshots();
    final q = req.url.queryParameters;
    final wanted = (q['id'] ?? '').toString();
    Map<String, dynamic>? snap;
    if (wanted.isNotEmpty) {
      snap = snaps
          .where((s) => (s['id'] ?? '').toString() == wanted)
          .cast<Map<String, dynamic>?>()
          .firstOrNull;
    } else if (snaps.isNotEmpty) {
      snap = snaps.last;
    }
    if (snap == null) {
      return _json({
        'ok': true,
        'has_snapshot': false,
        'snapshot_id': '',
        'added': const <String>[],
        'modified': const <String>[],
        'removed': const <String>[],
        'unchanged': 0,
      });
    }
    final old = (snap['hashes'] is Map)
        ? (snap['hashes'] as Map)
            .map((k, v) => MapEntry(k.toString(), v.toString()))
        : const <String, String>{};
    final now = _scanWorkspaceHashes();
    final added = <String>[];
    final modified = <String>[];
    final removed = <String>[];
    var unchanged = 0;
    now.forEach((path, hash) {
      final oldHash = old[path];
      if (oldHash == null) {
        added.add(path);
      } else if (oldHash != hash) {
        modified.add(path);
      } else {
        unchanged++;
      }
    });
    old.forEach((path, _) {
      if (!now.containsKey(path)) removed.add(path);
    });
    // 大小写排序，输出稳定
    added.sort();
    modified.sort();
    removed.sort();
    return _json({
      'ok': true,
      'has_snapshot': true,
      'snapshot_id': snap['id'],
      'snapshot_taken_at': snap['taken_at'],
      'added': added,
      'modified': modified,
      'removed': removed,
      'unchanged': unchanged,
    });
  }

  // ================= v1.4.34 审计 I4：本地备份快照（ZIP） =================

  Directory get _backupDir {
    final d = Directory('${store.dataDir}/backups');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  /// 构建一份完整备份 ZIP：
  /// - agn_data.json（主数据）；
  /// - workspace/ 全部文件（≤5000 个，防失控）。
  /// 命名 backup-<ts>.zip，保留最近 30 份（超出删旧）。
  Future<Response> _createLocalBackup(Request req) async {
    store.flush();
    final archive = ziparc.Archive();
    // 1. 主数据文件
    final dataFile = File('${store.dataDir}/agn_data.json');
    if (dataFile.existsSync()) {
      archive.addFile(ziparc.ArchiveFile(
          'agn_data.json', dataFile.lengthSync(), dataFile.readAsBytesSync()));
    } else {
      return _json({'error': 'agn_data.json not found'}, 500);
    }
    // 2. workspace 全部文件
    var wsCount = 0;
    final wsRoot = Directory(_wsRoot);
    if (wsRoot.existsSync()) {
      for (final e in wsRoot.listSync(recursive: true)) {
        if (wsCount >= 5000) break;
        if (e is! File) continue;
        final rel = 'workspace/${e.path.substring(wsRoot.path.length + 1)}';
        try {
          final bytes = e.readAsBytesSync();
          archive.addFile(ziparc.ArchiveFile(rel, bytes.length, bytes));
          wsCount++;
        } catch (_) {
          // 单文件读取失败 → 跳过（备份其余）
        }
      }
    }
    final zipData = ziparc.ZipEncoder().encode(archive);
    final ts = DateTime.now().millisecondsSinceEpoch;
    final backupFile = File('${_backupDir.path}/backup-$ts.zip');
    backupFile.writeAsBytesSync(zipData);
    // 轮换：只保留最近 30 份
    final all = _backupDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.zip'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    while (all.length > 30) {
      final oldest = all.removeAt(0);
      try {
        oldest.deleteSync();
      } catch (_) {}
    }
    return _json({
      'ok': true,
      'id': 'backup-$ts',
      'file': 'backup-$ts.zip',
      'size_bytes': zipData.length,
      'workspace_files': wsCount,
    });
  }

  Future<Response> _listLocalBackups(Request req) async {
    final files = _backupDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.zip'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path)); // 新→旧
    return _json({
      'ok': true,
      'count': files.length,
      'backups': [
        for (final f in files)
          {
            'id': f.uri.pathSegments.last.replaceAll('.zip', ''),
            'file': f.uri.pathSegments.last,
            'size_bytes': f.lengthSync(),
            'modified': f.lastModifiedSync().toIso8601String(),
          }
      ],
    });
  }

  ziparc.ArchiveFile? _backupEntry(String id) {
    final safe = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    if (safe.isEmpty) return null;
    final f = File('${_backupDir.path}/$safe.zip');
    if (!f.existsSync()) return null;
    return ziparc.ArchiveFile(safe, f.lengthSync(), f.readAsBytesSync());
  }

  /// 下载备份 ZIP（二进制响应）。
  Future<Response> _downloadLocalBackup(Request req, String id) async {
    final entry = _backupEntry(id);
    if (entry == null) return _json({'error': 'backup not found: $id'}, 404);
    final bytes = entry.content as List<int>;
    return Response.ok(
      bytes,
      headers: {
        'content-type': 'application/zip',
        'content-disposition': 'attachment; filename="$id.zip"',
      },
    );
  }

  /// 从本地备份恢复：agn_data.json 回写 + workspace 还原（文件级覆盖，不删
  /// 备份中没有的用户新文件——保守恢复，不丢数据），然后重载 store。
  Future<Response> _restoreLocalBackup(Request req, String id) async {
    final entry = _backupEntry(id);
    if (entry == null) return _json({'error': 'backup not found: $id'}, 404);
    List<int> zipBytes;
    try {
      zipBytes = entry.content as List<int>;
      final archive = ziparc.ZipDecoder().decodeBytes(zipBytes);
      var dataRestored = false;
      var filesRestored = 0;
      for (final f in archive.files) {
        if (!f.isFile) continue;
        final name = f.name;
        try {
          if (name == 'agn_data.json') {
            // 恢复前先 flush 现有数据（避免覆盖时丢未写盘数据——虽然即将被覆盖，
            // 但保留一份最近态供对比）。
            store.flush();
            final dst = File('${store.dataDir}/agn_data.json');
            // 覆盖前另存当前态（.pre-restore 快照，防误恢复）
            if (dst.existsSync()) {
              dst.copySync('${dst.path}.pre-restore');
            }
            dst.writeAsBytesSync(f.content as List<int>);
            dataRestored = true;
          } else if (name.startsWith('workspace/')) {
            final rel = name.substring('workspace/'.length);
            if (rel.isEmpty) continue;
            final dst = File('$_wsRoot/$rel');
            if (!dst.parent.existsSync()) {
              dst.parent.createSync(recursive: true);
            }
            dst.writeAsBytesSync(f.content as List<int>);
            filesRestored++;
          }
        } catch (_) {
          // 单文件恢复失败 → 继续其余
        }
      }
      if (!dataRestored) {
        return _json({'error': 'backup missing agn_data.json'}, 422);
      }
      // 重新加载 store（内存态被备份内容替换）
      store.load();
      return _json({
        'ok': true,
        'restored': id,
        'workspace_files_restored': filesRestored,
      });
    } catch (e) {
      return _json({'error': 'restore failed: $e'}, 500);
    }
  }

  Future<Response> _deleteLocalBackup(Request req, String id) async {
    final safe = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    final f = File('${_backupDir.path}/$safe.zip');
    if (!f.existsSync()) return _json({'error': 'backup not found: $id'}, 404);
    f.deleteSync();
    return _json({'ok': true});
  }

  // ---------------- v4 需求清单 13-F（第 109 批）：Patch 高权限包管理 ----------------

  /// 后端内 PatchEngine 实例（懒构造；store 绑定）。
  PatchEngine? _patchEngine;
  PatchEngine get patchEngine => _patchEngine ??= PatchEngine(store);

  /// 列表：{patches:[…], state:{…}|null}。磁盘坏包如实带 error 信息列出。
  Response _listPatches(Request req) => _json({
        'patches': patchEngine.list().map((p) => p.toJson()).toList(),
        if (patchEngine.readState() != null)
          'state': patchEngine.readState()!.toJson(),
      });

  /// 导入：body {zip_base64}（multipart 由前端读文件后转 base64——与
  /// skills/import 同款通道）。校验失败 → 400 带明确错误。
  Future<Response> _importPatch(Request req) async {
    final body = await _body(req);
    final b64 = (body['zip_base64'] ?? body['zip'] ?? '').toString();
    if (b64.isEmpty) {
      return _json({'ok': false, 'error': '缺少 zip_base64（zip 文件 base64）'}, 400);
    }
    Uint8List bytes;
    try {
      bytes = base64Decode(b64);
    } catch (e) {
      return _json({'ok': false, 'error': 'zip_base64 不是合法 base64: $e'}, 400);
    }
    try {
      final pkg = await patchEngine.importZip(bytes);
      return _json({'ok': true, 'patch': pkg.toJson()});
    } on PatchEngineException catch (e) {
      return _json({'ok': false, 'error': e.message}, 400);
    } catch (e) {
      return _json({'ok': false, 'error': '导入失败: $e'}, 400);
    }
  }

  /// 激活：登记激活态（status=pending）。v5 审计 P1-17：服务端确认闸
  /// ——body 必须带 confirm=true（缺省/false → 403 拒绝；此前可被 curl
  /// 直接绕过前端 3 秒倒计时）。正常用户路径：前端 3 秒倒计时完成后由
  /// 前端携带 confirm=true——倒计时天然满足冷却闸间隔。
  Future<Response> _activatePatch(Request req, String id) async {
    final body = await _body(req);
    final confirm = body['confirm'] == true;
    try {
      await patchEngine.activate(id, confirm: confirm);
      return _json({'ok': true, 'id': id, 'activated': true});
    } on PatchEngineException catch (e) {
      // 闸 1（confirm≠true）→ 403；冷却连点 → 403（均属用户侧误用）；
      // 包不存在 → 404。
      final msg = e.message;
      if (msg.contains('确认') || msg.contains('频繁')) {
        return _json({'ok': false, 'error': msg}, 403);
      }
      return _json({'ok': false, 'error': msg}, 404);
    }
  }

  /// 删除：连带清除激活态/未完成执行状态。
  Future<Response> _deletePatch(Request req, String id) async {
    await patchEngine.delete(id);
    return _json({'ok': true, 'id': id, 'deleted': true});
  }

  /// 执行状态查询：{state: …|null}（无状态文件 → null）。
  Response _getPatchState(Request req) =>
      _json({'state': patchEngine.readState()?.toJson()});

  /// 立即执行（前端 patch 执行界面实时进度用：POST /api/patches/run
  /// {id}——按断点续跑语义执行；事件流由 onEvent 转 SSE/轮询状态文件）。
  Future<Response> _runPatch(Request req) async {
    final body = await _body(req);
    final id = (body['id'] ?? '').toString();
    if (id.isEmpty) {
      return _json({'ok': false, 'error': '缺少 id'}, 400);
    }
    try {
      // v5 P1-16：走事件挂接实例——run 期间 onEvent 收集进事件环，
      // 前端轮询 /api/patches/events 拿增量进度。
      final r = await _eventPatchedEngine.run(id);
      return _json(r.toJson());
    } on PatchEngineException catch (e) {
return _json({'ok': false, 'error': e.message}, 404);
    }
  }

  // ---------------- v5 P1-16：执行事件环 ----------------

  /// 内存事件环（List<PatchEvent> + 全局序号；容量截断防泄漏——截断后
  /// 旧事件的 seq 从窗口中消失，前端轮询拿不到即重置窗口，不会死循环）。
  /// REST 层单进程单引擎实例，无并发写问题；patchEngine 为懒构造，
  /// 事件环在首次访问时同步挂接 onEvent。
  final List<Map<String, dynamic>> _patchEvents = <Map<String, dynamic>>[];
  int _patchEventSeq = 0;
  static const int _kPatchEventRingCapacity = 256;

  PatchEngine get _eventPatchedEngine {
    final e = patchEngine;
    // 单次挂接：引擎懒构造后第一次访问时挂接事件收集器（引擎实例
    // 不重建——懒构造缓存），后续直接复用，不重复挂接。
    if (e.onEvent == null) {
      e.onEvent = (event) {
        _patchEventSeq++;
        _patchEvents.add({
          ...event.toJson(),
          'seq': _patchEventSeq,
        });
        if (_patchEvents.length > _kPatchEventRingCapacity) {
          _patchEvents.removeAt(0);
        }
      };
    }
    return e;
  }

  /// v5 P1-16：事件轮询端点。GET /api/patches/events?since=<seq>——
  /// 返回 seq > since 的全部事件 + 当前已发总序号 next_seq。前端首次
  /// since=0 起轮询，此后每次带 next_seq-1 增量拉取；事件窗口截断后
  /// 拿不到旧事件时前端直接从 next_seq 重置继续（进度条已由 done 事件
  /// 推到头，个别中间事件丢失不影响收敛）。
  Response _listPatchEvents(Request req) {
    _eventPatchedEngine; // 确保挂接（懒挂接幂等）
    final qs = req.url.queryParameters;
    var since = 0;
    if (qs['since'] != null) {
      since = int.tryParse(qs['since']!) ?? 0;
    }
    final next = _patchEventSeq;
    final evs = _patchEvents.where((e) => (e['seq'] as int) > since).toList();
    return _json({
      'ok': true,
      'events': evs,
      'next_seq': next,
    });
  }

  /// v5 P2-30：回滚 REST 端点。POST /api/patches/<id>/rollback——
  /// 按 undo 日志倒序恢复本包全部变更（备份即回滚依据）；无日志 →
  /// 如实成功（无可恢复即目标态）。完成后状态置 aborted。
  Future<Response> _rollbackPatch(Request req, String id) async {
    try {
      await _eventPatchedEngine.rollback(id);
      return _json({'ok': true, 'id': id, 'rolled_back': true});
    } on PatchEngineException catch (e) {
      return _json({'ok': false, 'error': e.message}, 404);
    } catch (e) {
      return _json({'ok': false, 'error': '回滚失败: $e'}, 500);
    }
  }
  // ---------------- v5 S-2：subpack 高权限子包工具域 ----------------

  /// 后端内 SubpackService 实例（懒构造；store 绑定）。
  SubpackService? _subpack;
  SubpackService get subpack => _subpack ??= SubpackService(store);

  /// POST /api/subpack/tool —— 工具二进制执行（apksigner / zipalign /
  /// keytool；workspace 沙箱 + 结构化 argv，不走 shell）。
  /// body：{tool: apksigner|zipalign|keytool, args: [...], timeout_secs?}
  /// 工具名白名单外 → 400（防任意命令执行）。
  Future<Response> _runSubpackTool(Request req) async {
    final body = await _body(req);
    final tool = (body['tool'] ?? '').toString().trim();
    const allowed = <String>{'apksigner', 'zipalign', 'keytool'};
    if (!allowed.contains(tool)) {
      return _json({
        'ok': false,
        'error': 'unknown tool: $tool（支持 apksigner / zipalign / keytool）',
      }, 400);
    }
    final rawArgs = body['args'];
    if (rawArgs is! List) {
      return _json({'ok': false, 'error': 'args 必须是数组'}, 400);
    }
    final args = rawArgs.map((e) => e.toString()).toList();
    // 参数白名单防线：工具路径外的绝对路径 / 命令注入形态拒绝
    for (final a in args) {
      if (a.contains(';') || a.contains('&&') || a.contains('|')) {
        return _json({
          'ok': false,
          'error': '参数含 shell 元字符，已拒绝（结构化 argv 直跑）',
        }, 400);
      }
    }
    final timeoutSecs = ((body['timeout_secs'] ?? 0) as num?)?.toInt() ?? 0;
    final r = await subpack.runToolBinary(tool, args,
        timeout: Duration(seconds: timeoutSecs > 0 ? timeoutSecs : 60));
    return _json(r, r['ok'] == true ? 200 : 422);
  }

  /// POST /api/subpack/analyze —— 二进制只读分析（纯 Dart PE/APK 解析，
  /// 零依赖零执行）。body：{file: <workspace 相对路径>}。
  Future<Response> _analyzeBinary(Request req) async {
    final body = await _body(req);
    final rel = (body['file'] ?? '').toString();
    final path = sandboxSubpackPath(rel, _wsRoot);
    if (path == null) {
      return _json({'ok': false, 'error': '非法路径（空或含 ..）'}, 400);
    }
    final f = File(path);
    if (!f.existsSync()) {
      return _json({'ok': false, 'error': '文件不存在: $rel'}, 404);
    }
    Uint8List bytes;
    try {
      bytes = f.readAsBytesSync();
    } catch (e) {
      return _json({'ok': false, 'error': '读取失败: $e'}, 400);
    }
    // 先 PE 后 APK（MZ 头判定 PE；PK 头判定 ZIP/APK）
    if (bytes.length >= 2 && bytes[0] == 0x4D && bytes[1] == 0x5A) {
      final pe = parsePeSummary(bytes);
      return _json({
        'ok': true,
        'kind': 'pe',
        'file': rel,
        'is_pe': pe.isPe,
        'dos_signature': pe.dosSignature,
        'machine': pe.machine,
        'sections': pe.sections,
        'resource_table_rva': pe.resourceTableRva,
        'resource_table_size': pe.resourceTableSize,
        'icon_group_count': pe.iconGroupCount,
        'size_bytes': bytes.length,
      });
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B) {
      final info = apkZipInfo(bytes);
      return _json({
        'ok': true,
        'kind': 'apk',
        'file': rel,
        ...info,
      });
    }
    return _json({
      'ok': false,
      'error': '未识别格式（非 PE / 非 ZIP）：MZ 或 PK 魔数均未命中',
    }, 422);
  }
}

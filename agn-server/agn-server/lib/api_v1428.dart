// v1.4.28 · 第 2 期 Agent 能力 + 第 3 期收尾的统一 REST 聚合层。
//
// 设计原则（G7「不冒充完成」）：
//  - 子 agent 交付的 6 个纯函数/纯数据层在这里被真实接线为 REST 端点，
//    并在 llm.dart 里注册为模型可自主调用的 function calling 工具。
//  - 所有能力如实分层标注：配置层 / 数据层 / 真实上游执行 / 需真机验证。
//  - 不引入任何联网在线市场：ToolPkg 仅本地 manifest 校验（G8 永久红线）。
//  - 精确路由必须在 bootstrap 的 `/api/` 通配 mount 之前注册。
library;
import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'agent_tools.dart' show shouldRefreshSnapshot;
import 'agn_ffi.dart' show agnQrMatrix;
import 'http_proxy.dart'
    show
        basicAuthHeader,
        parseProxyConfig,
        proxyDiagnostics,
        proxyUri,
        shouldBypassProxy;
import 'ids.dart' show Ids;
// v5 P1-14：插件工具动态注册——llm.dart 顶层 pluginDynamicTools /
// pluginToolInvoker（PLUGIN_TOOL_HOOK 契约，与 mcpDynamicTools 同构）。
import 'llm.dart'
    show LlmService, pluginDynamicTools, pluginToolInvoker;
// v1.4.34 审计 G1/G2：媒体生成服务（图像/视频生成 provider）。
import 'media_ffmpeg.dart' show MediaFfmpegService;
import 'media_generation.dart' show MediaGenService;
import 'memory_graph.dart' show MemoryGraph;
// v1.4.34 审计 M4：三方迁移导入器（Chatbox / CherryStudio / DeepSeek）。
// detectFormat 由 parseSessions('auto', …) 内部调用（库内未直接引用）。
import 'migration_importer.dart'
    show kMaxImportJsonChars, parseSessions;
import 'plugin_dsh.dart'
    show dshManifestToToolPkg, parseDshManifest, parseDshView;
import 'plugin_dsh_downloader.dart'
    show
        downloadDshTarball,
        extractDshPackage,
        fetchDshVersionMeta;
import 'plugin_runtime.dart'
    show
        PluginSettingItem,
        parsePluginSettings,
        pluginInvoke,
        PluginScriptStore,
        PluginSettingsGate,
        collectPluginMsgMenu,
        normalizePluginMounts,
        normalizePluginRisk;
import 'models_dev_catalog.dart'
    show
        builtinModelCatalog,
        catalogModels,
        catalogProviders,
        mergeCatalogWithLive,
        searchCatalog;
import 'store.dart' show Store;
import 'sub_agent.dart'
    show SubAgentSpec, a2aAgentCard, parseSubAgentSpec;
// v5 审计 P0-1 / P0-2：子会话树派生（主会话 → 子会话节点，从会话列表
// 派生而非内存态；侧栏树数据源）。
import 'sub_agent_session.dart'
    show subAgentChildIds, subAgentNodeOf;
import 'tool_pkg.dart'
    show
        ToolPkgManifest,
        filterPermissions,
        toolPkgInstallPlan,
        toolPkgSummary,
        validateToolPkg;
import 'tool_pkg_runtime.dart'
    show InstalledToolPkg, ToolPkgRuntime;
import 'version.dart';

/// v1.4.28 全部新增 REST 端点的注册器。
class ApiV1428 {
  ApiV1428(this.store, {this.llm, this.workspaceDir = ''});
  final Store store;
  final LlmService? llm;
  final String workspaceDir;
  /// v1.4.34: ToolPkg 运行时实例（进程内存态）。
  final ToolPkgRuntime toolPkgRuntime = ToolPkgRuntime();
  /// v1.4.34 审计 G1/G2：媒体生成服务（惰性初始化，进程内存态）。
  MediaGenService? _mediaGen;
  MediaGenService get mediaGen => _mediaGen ??= MediaGenService(store);
  /// v1.4.34 审计 B6：FFmpeg 服务（惰性初始化，进程内存态）。
  MediaFfmpegService? _ffmpeg;
  MediaFfmpegService get ffmpeg => _ffmpeg ??= MediaFfmpegService(
        store,
        workspaceDir.isNotEmpty ? workspaceDir : '${store.dataDir}/workspace',
      );
  void register(Router root) {
    // v5 P1-14/P0-12：启动恢复——从持久化 tool_pkgs_installed 还原已装包
    // 进内存 runtime（进程重启后工具映射不丢），再同步 Agent 工具循环。
    _restoreInstalledPkgs();
    // —— Rust QR 真二维码（P2-10）——
    root.get('/api/qr/matrix', _qrMatrix);
    // —— 子 Agent / A2A / 任务委派（P2-3）——
    root.get('/api/agents', _listAgents);
    root.post('/api/agents', _saveAgent);
    root.delete('/api/agents/<id>', _deleteAgent);
    root.get('/api/agents/card', _agentCard);
    root.post('/api/agents/delegate', _delegateAgent);
    // v1.4.34 审计 R1：多-Key 并行委派——tasks 数组 → 各持专属 Key 并行执行。
    root.post('/api/agents/delegate-parallel', _delegateParallel);
    // v5 审计 P0-1 / P0-2：子会话树查询——主会话 id → 子会话节点列表
    //（侧栏树从会话列表派生，替代内存级 _subAgentRuns 生命周期）。
    root.get('/api/agents/children', _agentChildren);
    // —— 记忆图谱（P2-13）——
    root.get('/api/memory/graph', _getGraph);
    root.post('/api/memory/graph', _setGraph);
    // —— 本地 ToolPkg（P2-14，仅本地包，无在线分发）——
    root.get('/api/tool-pkgs', _listToolPkgs);
    root.post('/api/tool-pkgs/validate', _validateToolPkg);
    root.post('/api/tool-pkgs/install-plan', _toolPkgPlan);
    // v1.4.34: ToolPkg 运行时（DEV-06）
    root.post('/api/tool-pkgs/install', _toolPkgInstall);
    // v5 P0-11/P0-12：dsh 插件包 npm 安装链（registry 元数据 → integrity
    // 校验 tarball → 解包 → manifest 映射 → 转交 _toolPkgInstall 同链安装）。
    root.post('/api/tool-pkgs/install-dsh', _toolPkgInstallDsh);
    root.delete('/api/tool-pkgs/<name>', _toolPkgUninstall);
    root.get('/api/tool-pkgs/runtime', _toolPkgRuntimeSummary);
    // v5 P1-27/P2-12：msgmenu 注册表端点——前端长按消息菜单动态合并。
    root.get('/api/plugins/msgmenu', _pluginMsgMenu);
    // v5 P0-12：dsh 插件 view JSON 读取端点（panel 挂载位渲染消费）。
    root.get('/api/plugins/<name>/views', _pluginViewsGet);
    // —— v3 审计报告 7.2（第七十八批）：插件生态 AGNP v1 ——
    root.get('/api/plugins/<name>/settings', _pluginSettingsGet);
    root.post('/api/plugins/<name>/settings', _pluginSettingsSet);
    root.post('/api/plugins/<name>/invoke', _pluginInvoke);
    // —— HTTP 代理（P2-1）——
    root.get('/api/proxy/config', _getProxy);
    root.post('/api/proxy/config', _setProxy);
    // —— models.dev 快照目录（§4.2-19）——
    root.get('/api/models/catalog', _modelCatalog);
    root.get('/api/models/catalog/refresh', _refreshCatalog);
    // —— 翻译历史落盘（§4.2-18）——
    root.get('/api/translate/history', _getTranslateHistory);
    root.post('/api/translate/history', _addTranslateHistory);
    root.delete('/api/translate/history', _clearTranslateHistory);
    // —— 消息队列完整闭环（§4.2-20）——
    root.post('/api/inbox/push', _pushInbox);
    // —— 渲染配置全量下发（§4.2-21，前端按 key 生效）——
    root.get('/api/render/config', _getRenderConfig);
    root.post('/api/render/config', _setRenderConfig);
    // —— 工具测试器真实试跑（P2-12 收口）——
    root.post('/api/tools/run', _runTool);

    // —— v1.4.34 审计 G1/G2：媒体生成（图像/视频 provider）——
    root.post('/api/mediagen/image', _mediagenImage);
    root.post('/api/mediagen/video', _mediagenVideo);
    // —— v1.4.34 审计 B6：FFmpeg 音视频处理——
    root.post('/api/media/ffmpeg', _mediaFfmpeg);
    // —— v1.4.34 审计 M4：三方迁移导入器（Chatbox / CherryStudio / DeepSeek）——
    // body: {format: chatbox|cherry_studio|deepseek|auto, data: Map|JSON 字符串}
    root.post('/api/import/sessions', _importSessions);
  }

  // ---------------- 工具测试器真实试跑（P2-12）----------------
  /// POST /api/tools/run —— 工具测试器的真实后端。
  /// 未注入 llm 时如实 503，不本地伪造；只跑纯函数/只读工具。
  Future<Response> _runTool(Request req) async {
    final body = await _body(req);
    final tool = (body['tool'] ?? '').toString().trim();
    if (tool.isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'tool is required'}, 400);
    }
    final service = llm;
    if (service == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'LlmService 未注入：工具测试器不可用（不本地伪造结果）',
      }, 503);
    }
    final args = body['args'] is Map<String, dynamic>
        ? body['args'] as Map<String, dynamic>
        : <String, dynamic>{};
    final r = await service.runToolForTester(tool, args);
    return _json(<String, dynamic>{
      'ok': r['success'] == true,
      'success': r['success'] == true,
      'output': r['output'],
      'tool': tool,
    });
  }

  // ---------------- v1.4.34 审计 G1/G2：媒体生成 ----------------

  /// POST /api/mediagen/image —— G1 图像生成（真上游，绝不本地伪造）。
  Future<Response> _mediagenImage(Request req) async {
    final body = await _body(req);
    final prompt = (body['prompt'] ?? '').toString().trim();
    if (prompt.isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'prompt is required'}, 400);
    }
    final r = await mediaGen.generateImage(
      prompt: prompt,
      model: body['model']?.toString(),
      size: body['size']?.toString(),
      n: body['n'] is int ? body['n'] as int : null,
      providerName: body['provider']?.toString(),
    );
    return _json(r);
  }

  /// POST /api/mediagen/video —— G2 视频生成（异步任务轮询，内置超限）。
  Future<Response> _mediagenVideo(Request req) async {
    final body = await _body(req);
    final prompt = (body['prompt'] ?? '').toString().trim();
    if (prompt.isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'prompt is required'}, 400);
    }
    final r = await mediaGen.generateVideo(
      prompt: prompt,
      model: body['model']?.toString(),
      providerName: body['provider']?.toString(),
    );
    return _json(r);
  }

  /// POST /api/media/ffmpeg —— B6 FFmpeg 音视频处理。
  /// 任务预设：probe / extract_audio / convert / thumbnail / concat；
  /// 结构化参数直传 argv，运行时发现二进制，未安装时如实报错。
  Future<Response> _mediaFfmpeg(Request req) async {
    final body = await _body(req);
    final task = (body['task'] ?? '').toString().trim();
    if (task.isEmpty) {
      return _json(
          <String, dynamic>{'ok': false, 'error': 'task is required'}, 400);
    }
    final r = await ffmpeg.run(
      task: task,
      input: body['input']?.toString(),
      output: body['output']?.toString(),
      videoCodec: body['video_codec']?.toString(),
      audioCodec: body['audio_codec']?.toString(),
      format: body['format']?.toString(),
      scale: body['scale']?.toString(),
      ss: body['ss']?.toString(),
      to: body['to']?.toString(),
      crf: body['crf']?.toString(),
      fps: body['fps']?.toString(),
      time: body['time']?.toString(),
      inputs: body['inputs'] is List
          ? (body['inputs'] as List).map((e) => e.toString()).toList()
          : null,
      timeoutSec:
          body['timeout_sec'] is num ? (body['timeout_sec'] as num).toInt() : 300,
    );
    return _json(r);
  }
  // ---------------- v1.4.34 审计 M4：三方迁移导入器 ----------------
  /// POST /api/import/sessions —— Chatbox / CherryStudio / DeepSeek 官方 App
  /// 导出的会话 JSON 批量导入为 AGN 会话。
  ///
  /// - 入参：`{format: chatbox|cherry_studio|deepseek|auto, data: Map|JSON 字符串}`；
  /// - `data` 为字符串时自动 [jsonDecode]（超 [kMaxImportJsonChars] 上限
  ///   直接 413，防误把超大文件塞进请求体耗尽内存）；
  /// - 落库策略：每条会话先 [Store.createConversation] 真建会话，再**直写**
  ///   `messages` 列表（不走 appendUserTurn/appendAssistantTurn——二者带
  ///   「同文幂等跳过 + 首条消息自动改标题」副作用，会吞掉导入数据中合法的
  ///   重复消息；导入语义是忠实搬运历史，不做任何加工）；
  /// - 单条失败收集到 `errors`（含 index/title/reason）不中断整批，成功的
  ///   会话已落库保留（部分成功如实上报，绝不静默回滚成「全部失败」）；
  /// - 解析层（[parseSessions]）已按严格校验抛 [FormatException]，因此
  ///   解析失败整体 400（结构错误无法定位到单条会话级别）。
  Future<Response> _importSessions(Request req) async {
    final body = await _body(req);
    final format = (body['format'] ?? '').toString().trim();
    if (format.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'format is required (chatbox / cherry_studio / deepseek / auto)',
      }, 400);
    }
    // data：Map 直接用；字符串自动 jsonDecode（同样须为 JSON 对象）
    dynamic data = body['data'];
    if (data is String) {
      if (data.length > kMaxImportJsonChars) {
        return _json(<String, dynamic>{
          'ok': false,
          'error': 'data 字符串超过上限 ${kMaxImportJsonChars} 字符'
              '（请拆分导出文件分批导入）',
        }, 413);
      }
      final decoded = _decodeImportJson(data);
      if (decoded == null) {
        return _json(<String, dynamic>{
          'ok': false,
          'error': 'data JSON 字符串解析失败（非法 JSON）',
        }, 400);
      }
      if (decoded is! Map) {
        return _json(<String, dynamic>{
          'ok': false,
          'error': 'data JSON 字符串解析结果须为 JSON 对象，'
              '实际为 ${decoded.runtimeType}',
        }, 400);
      }
      data = decoded;
    }
    if (data is! Map) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'data 缺失或不是 JSON 对象/JSON 字符串',
      }, 400);
    }
    // 解析层（严格校验）：auto → detectFormat；结构非法 → FormatException
    final List<Map<String, dynamic>> parsed;
    try {
      parsed = parseSessions(format, Map<String, dynamic>.from(data));
    } on FormatException catch (e) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '导入数据结构非法: ${e.message}',
      }, 400);
    }
    // 落库：逐条建会话+直写消息；单条失败收集 errors 不中断
    var imported = 0;
    var skipped = 0;
    final errors = <Map<String, dynamic>>[];
    for (var i = 0; i < parsed.length; i++) {
      final s = parsed[i];
      final title = (s['title'] ?? '').toString();
      final msgs = s['messages'];
      if (msgs is! List) {
        skipped++;
        errors.add(<String, dynamic>{
          'index': i,
          'title': title,
          'reason': 'messages 缺失或不是数组',
        });
        continue;
      }
      try {
        final conv = store.createConversation(title);
        final now = _importNow();
        for (final m in msgs) {
          if (m is! Map) continue; // 解析层已校验，防御性兜底
          (conv['messages'] as List).add(<String, dynamic>{
            'id': Ids.timeOrdered('m'),
            'role': (m['role'] ?? 'system').toString(),
            'content': (m['content'] ?? '').toString(),
            'timestamp': now,
          });
        }
        if ((conv['messages'] as List).isEmpty) {
          // 空会话如实计 skipped（不建占位空壳）
          store.conversations.remove(conv);
          skipped++;
          errors.add(<String, dynamic>{
            'index': i,
            'title': title,
            'reason': '会话无任何消息（未创建）',
          });
          continue;
        }
        imported++;
      } catch (e) {
        skipped++;
        errors.add(<String, dynamic>{
          'index': i,
          'title': title,
          'reason': '落库失败: $e',
        });
      }
    }
    return _json(<String, dynamic>{
      'ok': errors.isEmpty,
      'imported': imported,
      'skipped': skipped,
      'errors': errors,
    });
  }
  /// 导入消息时间戳统一用导入时刻（上游时间字段三家格式互不相同——
  /// Chatbox 是毫秒时间戳、DeepSeek 是字符串、CherryStudio 是 ISO——
  /// 不伪造精度，也不引入时区解析错误，统一按导入时刻补齐）。
  static String _importNow() {
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }
  /// data JSON 字符串安全解码：非法 JSON / 非对象返回 null（由调用方 400），
  /// 绝不让 jsonDecode 的 FormatException 漏成 500。
  static Object? _decodeImportJson(String s) {
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }
  // ---------------- 通用辅助 ----------------

  Response _json(Object? obj, [int status = 200]) => Response(
        status,
        body: jsonEncode(obj),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  Future<Map<String, dynamic>> _body(Request req) async {
    try {
      final v = jsonDecode(await req.readAsString());
      return v is Map<String, dynamic> ? v : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// 落在 config['extras'] 下的 v1.4.28 命名空间，不预置进 defaultConfig，
  /// 保证旧数据文件零迁移（沿用 v1.4.25 的 extras 约定）。
  Map<String, dynamic> _v28() {
    final e = store.config['extras'];
    final m = e is Map<String, dynamic> ? e : <String, dynamic>{};
    if (e is! Map<String, dynamic>) store.config['extras'] = m;
    final v = m['v1428'];
    final r = v is Map<String, dynamic> ? v : <String, dynamic>{};
    if (v is! Map<String, dynamic>) m['v1428'] = r;
    return r;
  }

  Map<String, dynamic> _inbox() {
    final e = store.config['extras'];
    final m = e is Map<String, dynamic> ? e : <String, dynamic>{};
    if (e is! Map<String, dynamic>) store.config['extras'] = m;
    final v = m['inbox'];
    final list = v is List ? v : <dynamic>[];
    if (v is! List) m['inbox'] = list;
    return m;
  }

  List<Map<String, dynamic>> _agentSpecs() {
    final list = _v28()['sub_agents'];
    if (list is! List) return <Map<String, dynamic>>[];
    return list
        .whereType<Map<String, dynamic>>()
        .toList(growable: true);
  }

  void _persist() {
    store.markDirty();
  }

  // ---------------- Rust QR 真二维码（P2-10）----------------

  /// GET /api/qr/matrix?text=...&ecc=0
  /// 由 Rust `agn_qr_matrix` 真实编码；`.so` 缺失时 agn_ffi 优雅降级并如实报错，
  /// 绝不返回伪造矩阵（前端 QrCodeView 收到 ok:false 会降级为可复制文本）。
  Response _qrMatrix(Request req) {
    final text = (req.url.queryParameters['text'] ?? '').trim();
    final ecc = int.tryParse(req.url.queryParameters['ecc'] ?? '0') ?? 0;
    if (text.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'text is required',
      }, 400);
    }
    final r = agnQrMatrix(text, ecc: ecc);
    return _json(r, r['ok'] == true ? 200 : 503);
  }

  // ---------------- 子 Agent / A2A（P2-3）----------------

  Response _listAgents(Request req) {
    final specs = <SubAgentSpec>[];
    for (final m in _agentSpecs()) {
      final s = parseSubAgentSpec(m);
      if (s != null) specs.add(s);
    }
    return _json(<String, dynamic>{
      'agents': specs.map((s) => s.toJson()).toList(),
      'total': specs.length,
      'note': '本地子 Agent 注册表；真实委派执行走 /api/agents/delegate 与主循环 delegate_agent 工具',
    });
  }

  Future<Response> _saveAgent(Request req) async {
    final body = await _body(req);
    final spec = parseSubAgentSpec(body);
    if (spec == null) {
      return _json(<String, dynamic>{'ok': false, 'error': '非法的 SubAgentSpec'}, 400);
    }
    final list = _agentSpecs();
    final i = list.indexWhere((m) => (m['id'] ?? '').toString() == spec.id);
    if (i >= 0) {
      list[i] = spec.toJson();
    } else {
      list.add(spec.toJson());
    }
    _v28()['sub_agents'] = list;
    _persist();
    return _json(<String, dynamic>{'ok': true, 'agent': spec.toJson()});
  }

  Response _deleteAgent(Request req, String id) {
    final list = _agentSpecs();
    final before = list.length;
    list.removeWhere((m) => (m['id'] ?? '').toString() == id);
    _v28()['sub_agents'] = list;
    _persist();
    return _json(<String, dynamic>{'ok': true, 'removed': before - list.length});
  }

  Response _agentCard(Request req) {
    final specs = <SubAgentSpec>[];
    for (final m in _agentSpecs()) {
      final s = parseSubAgentSpec(m);
      if (s != null) specs.add(s);
    }
    return _json(a2aAgentCard(
      name: 'AGN Studios',
      description: '本地 Agent 平台（子 Agent / A2A / 任务委派），完全离线、无在线市场',
      agents: specs,
      version: agnSoftwareVersion,
    ));
  }

  /// POST /api/agents/delegate —— 真实委派执行：
  /// 走 LlmService.delegateToSubAgent（真实上游补全 + 深度/循环防护），
  /// 未注入 llm（如纯 REST 单测）时如实返回 503，不伪造结果。
  Future<Response> _delegateAgent(Request req) async {
    final body = await _body(req);
    final task = (body['task'] ?? '').toString().trim();
    if (task.isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'task is required'}, 400);
    }
    final service = llm;
    if (service == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'LlmService 未注入：真实委派不可用（不降级为伪造结果）',
      }, 503);
    }
    final r = await service.delegateToSubAgent(
      agentId: (body['agent_id'] ?? '').toString(),
      task: task,
      depth: int.tryParse(body['depth'].toString()) ?? 0,
      chain: ((body['chain'] as List?) ?? const [])
          .map((x) => x.toString())
          .toList(),
      context: body['context']?.toString(),
    );
    return _json(r, r['ok'] == true ? 200 : 422);
  }
  /// v1.4.34 审计 R1：POST /api/agents/delegate-parallel —— 多-Key 并行委派。
  ///
  /// body: {tasks: [{agent_id?, task, context?}, ...], depth?, chain?, maxDepth?}
  /// 走 LlmService.delegateParallel（Key 均分 + Future.wait 并行），
  /// 未注入 llm 时如实 503，不伪造结果。
  Future<Response> _delegateParallel(Request req) async {
    final body = await _body(req);
    final rawTasks = body['tasks'];
    if (rawTasks is! List || rawTasks.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'tasks is required (non-empty array)',
      }, 400);
    }
    final service = llm;
    if (service == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'LlmService 未注入：真实委派不可用（不降级为伪造结果）',
      }, 503);
    }
    final tasks = <Map<String, dynamic>>[
      for (final t in rawTasks)
        if (t is Map) Map<String, dynamic>.from(t),
    ];
    final r = await service.delegateParallel(
      tasks: tasks,
      depth: int.tryParse(body['depth'].toString()) ?? 0,
      chain: ((body['chain'] as List?) ?? const [])
          .map((x) => x.toString())
          .toList(),
      maxDepth: int.tryParse(body['maxDepth'].toString()) ?? 3,
    );
    return _json(r, r['ok'] == true ? 200 : 422);
  }

  /// v5 审计 P0-1 / P0-2：GET /api/agents/children?parent=<主会话id>
  /// —— 子会话树查询（侧栏树从会话列表派生）。节点字段见
  /// subAgentNodeOf：{id, title, agent_id, status, rounds, elapsed_ms, depth}。
  Response _agentChildren(Request req) {
    final parent = (req.url.queryParameters['parent'] ?? '').trim();
    if (parent.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'parent is required（主会话 id）',
      }, 400);
    }
    final ids = subAgentChildIds(store.conversations, parent);
    final nodes = <Map<String, dynamic>>[];
    for (final id in ids) {
      final conv = store.convById(id);
      if (conv == null) continue;
      nodes.add(subAgentNodeOf(conv));
    }
    return _json(<String, dynamic>{
      'ok': true,
      'parent': parent,
      'children': nodes,
      'total': nodes.length,
    });
  }

  // ---------------- 记忆图谱（P2-13）----------------

  Response _getGraph(Request req) {
    final v = _v28()['memory_graph'];
    final g = v is Map<String, dynamic>
        ? MemoryGraph.fromJson(v)
        : MemoryGraph.fromMemories(store.memories);
    return _json(<String, dynamic>{
      'graph': g.toJson(),
      'stats': g.stats(),
      'note': 'nodes/edges 可编辑；首次访问自动从现有 memories 兼容导入',
    });
  }

  Future<Response> _setGraph(Request req) async {
    final body = await _body(req);
    final raw = body['graph'] ?? body;
    final g = MemoryGraph.fromJson(raw);
    _v28()['memory_graph'] = g.toJson();
    _persist();
    return _json(<String, dynamic>{
      'ok': true,
      'graph': g.toJson(),
      'stats': g.stats(),
    });
  }

  // ---------------- 本地 ToolPkg（P2-14）----------------

  Response _listToolPkgs(Request req) {
    final list = _v28()['tool_pkgs'];
    final items = list is List ? list : <dynamic>[];
    return _json(<String, dynamic>{
      'pkgs': items,
      'total': items.length,
      'note': '仅本地包注册；在线市场/远程下载永久排除（G8）',
    });
  }

  Future<Response> _validateToolPkg(Request req) async {
    final body = await _body(req);
    return _json(validateToolPkg(body['manifest'] ?? body));
  }

  Future<Response> _toolPkgPlan(Request req) async {
    final body = await _body(req);
    final v = validateToolPkg(body['manifest'] ?? body);
    if (v['ok'] != true) {
      return _json(<String, dynamic>{
        'ok': false,
        'errors': v['errors'],
        'warnings': v['warnings'],
      }, 422);
    }
    final m = ToolPkgManifest.tryParse(body['manifest'] ?? body);
    if (m == null) {
      return _json(<String, dynamic>{'ok': false, 'errors': const ['manifest 解析失败']}, 422);
    }
    final granted = ((body['granted'] as List?) ?? const [])
        .map((x) => x.toString())
        .toList();
    return _json(<String, dynamic>{
      'ok': true,
      'plan': toolPkgInstallPlan(m,
          enabledTools: ((body['enabled_tools'] as List?) ?? const [])
              .map((x) => x.toString())
              .toList()),
      'permissions': filterPermissions(m, granted),
      'summary': toolPkgSummary(m),
    });
  }
  // v1.4.34: ToolPkg 运行时端点（DEV-06）
  Future<Response> _toolPkgInstall(Request req) async {
    final body = await _body(req);
    final manifest = body['manifest'] ?? body;
    final v = validateToolPkg(manifest);
    if (v['ok'] != true) {
      return _json(<String, dynamic>{
        'ok': false,
        'errors': v['errors'],
        'warnings': v['warnings'],
      }, 422);
    }
    final m = manifest is Map<String, dynamic>
        ? manifest
        : <String, dynamic>{};
    final granted = ((body['granted'] as List?) ?? const [])
        .map((x) => x.toString())
        .toList();
    final enabledTools = ((body['enabled_tools'] as List?) ?? const [])
        .map((x) => x.toString())
        .toList();
    final result = toolPkgRuntime.install(m,
        enabledTools: enabledTools, grantedPermissions: granted);
    // 持久化已安装列表到 config extras
    if (result['ok'] == true) {
      _v28()['tool_pkgs_installed'] = toolPkgRuntime.toJsonList();
      // —— v3 报告 7.2（第七十八批）：登记插件脚本（AGNP v1）——
      // scripts: {tool名: {source, sha256}}；v5 P2-11 起摘要为真 SHA-256
      // （此前 FNV-1a 变体已退役——字段名曾冒名 sha256，审计 P2-11 修正）。
      final name = m['name']?.toString().trim() ?? '';
      final ex = store.config['extras'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(
              store.config['extras'] as Map<String, dynamic>)
          : <String, dynamic>{};
      final scripts = <String, String>{};
      final raw = m['scripts'];
      if (raw is Map) {
        for (final e in raw.entries) {
          final k = e.key.toString().trim();
          final src = e.value?.toString() ?? '';
          if (k.isNotEmpty && src.isNotEmpty) scripts[k] = src;
        }
      }
      store.config['extras'] = PluginScriptStore.putPackage(ex, name, scripts);
      _persist();
      // v5 P1-14：安装成功后同步插件工具进 Agent 工具循环。
      _syncPluginTools();
    }
    return _json(result, result['ok'] == true ? 200 : 422);
}
  // v5 P0-11/P0-12：dsh 插件包 npm 安装链。
  // 链路：npm registry 元数据（npmjs → npmmirror 回落，两次失败如实报）
  // → tarball 下载 + sha512 integrity 校验（dsh 市场 dist.integrity 同款）
  // → 解包（package/ 前缀 + 路径穿越防线）→ parseDshManifest 校验
  // → dshManifestToToolPkg 字段映射（缺失维度如实进 unmapped）
  // → view JSON 校验（panels[].view 提取 + parseDshView）
  // → 转交 _toolPkgInstall 同链安装（scripts 从 lib/index.js 登记）。
  Future<Response> _toolPkgInstallDsh(Request req) async {
    final body = await _body(req);
    final name = (body['name'] ?? '').toString().trim();
    final version = (body['version'] ?? '').toString().trim();
    if (name.isEmpty || version.isEmpty) {
      return _json(
          <String, dynamic>{'ok': false, 'error': '缺少 name 或 version'}, 400);
    }
    // ① registry 元数据（npmjs → npmmirror；失败如实报两次原因）。
    final meta = await fetchDshVersionMeta(name, version);
    if (meta['ok'] != true) {
      return _json(<String, dynamic>{
        'ok': false,
        'stage': 'registry_meta',
        'error': 'npm registry 元数据拉取失败（$name@$version）',
        'errors': meta['errors'],
      }, 502);
    }
    // ② tarball 下载 + sha512 integrity 校验。
    final tarball = await downloadDshTarball(
        meta['tarball'].toString(), meta['integrity'].toString());
    if (tarball['ok'] != true) {
      return _json(<String, dynamic>{
        'ok': false,
        'stage': 'tarball',
        'error': (tarball['errors'] as List).firstOrNull ?? 'tarball 下载失败',
        'registry': meta['registry'],
      }, 502);
    }
    // ③ 解包（package/ 前缀 + 路径穿越防线）。
    final extracted = extractDshPackage(tarball['bytes']);
    if (extracted['ok'] != true) {
      return _json(<String, dynamic>{
        'ok': false,
        'stage': 'extract',
        'errors': extracted['errors'],
      }, 422);
    }
    final packageJson =
        extracted['packageJson'] as Map<String, dynamic>? ?? <String, dynamic>{};
    // ④ dshGo manifest 校验（缺失字段如实报错不伪造）。
    final manifestCheck = parseDshManifest(packageJson);
    if (manifestCheck['ok'] != true) {
      return _json(<String, dynamic>{
        'ok': false,
        'stage': 'dsh_manifest',
        'errors': manifestCheck['errors'],
        'warnings': manifestCheck['warnings'],
      }, 422);
    }
    // ⑤ 字段映射（dshGo → AGN ToolPkg manifest）。
    final mapped = dshManifestToToolPkg(manifestCheck);
    final agnManifest = mapped['manifest'] as Map<String, dynamic>;
    // ⑥ view JSON 校验（panels[].view 提取）。
    final views = extracted['views'] as Map<String, dynamic>;
    final viewReports = <String, dynamic>{};
    final viewErrors = <String>[];
    for (final entry in views.entries) {
      final r = parseDshView(entry.value);
      viewReports[entry.key] = <String, dynamic>{
        'ok': r['ok'],
        'stats': r['stats'],
        if ((r['errors'] as List).isNotEmpty) 'errors': r['errors'],
        if ((r['warnings'] as List).isNotEmpty) 'warnings': r['warnings'],
      };
      viewErrors.addAll((r['errors'] as List).cast<String>());
    }
    if (viewErrors.isNotEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'stage': 'dsh_views',
        'errors': viewErrors,
      }, 422);
    }
    // ⑦ 工具脚本登记（lib/index.js → 每个映射出的工具名同一脚本源；
    // dsh 协议工具入口即 index.js，AGNP scripts 以工具名为键）。
    final script = (extracted['scripts'] as String?) ?? '';
    if (agnManifest['tools'] is List &&
        (agnManifest['tools'] as List).isNotEmpty) {
      agnManifest['scripts'] = <String, dynamic>{
        for (final t in (agnManifest['tools'] as List))
          t.toString(): script,
      };
    }
    // ⑧ 转交同链安装（validateToolPkg → runtime install → 脚本登记
    // → P1-14 工具同步）。dsh manifest 不含 url/downloadurl/remoteurl
    // 字段（G8 红线走 manifest 原生字段，npm 下载链在本端点而非字段内）。
    final v = validateToolPkg(agnManifest);
    if (v['ok'] != true) {
      return _json(<String, dynamic>{
        'ok': false,
        'stage': 'agn_validate',
        'errors': v['errors'],
        'warnings': v['warnings'],
      }, 422);
    }
    final granted = ((body['granted'] as List?) ?? const [])
        .map((x) => x.toString())
        .toList();
    final install = toolPkgRuntime.install(agnManifest,
        grantedPermissions: granted);
    if (install['ok'] == true) {
      _v28()['tool_pkgs_installed'] = toolPkgRuntime.toJsonList();
      // 脚本登记（同 _toolPkgInstall 路径）。
      final ex = store.config['extras'] is Map<String, dynamic>
          ? Map<String, dynamic>.from(
              store.config['extras'] as Map<String, dynamic>)
          : <String, dynamic>{};
      final scripts = <String, String>{};
      final raw = agnManifest['scripts'];
      if (raw is Map) {
        for (final e in raw.entries) {
          final k = e.key.toString().trim();
          final src = e.value?.toString() ?? '';
          if (k.isNotEmpty && src.isNotEmpty) scripts[k] = src;
        }
      }
      store.config['extras'] = PluginScriptStore.putPackage(
          ex, agnManifest['name'].toString(), scripts);
      // dsh 专属：view JSON 持久化（extras.plugin_views.{pkg}.{面板id}）。
      if (views.isNotEmpty) {
        final exNow = store.config['extras'] is Map<String, dynamic>
            ? Map<String, dynamic>.from(
                store.config['extras'] as Map<String, dynamic>)
            : <String, dynamic>{};
        final pv = exNow['plugin_views'] is Map<String, dynamic>
            ? Map<String, dynamic>.from(exNow['plugin_views'] as Map<String, dynamic>)
            : <String, dynamic>{};
        pv[agnManifest['name'].toString()] = views;
        exNow['plugin_views'] = pv;
        store.config['extras'] = exNow;
      }
      _persist();
      _syncPluginTools();
    }
    return _json(<String, dynamic>{
      ...install,
      'source': 'dsh_npm',
      'registry': meta['registry'],
      'integrity': meta['integrity'],
      'unmapped': mapped['unmapped'],
      'mapping_warnings': mapped['warnings'],
      'views': viewReports,
    }, install['ok'] == true ? 200 : 422);
  }
  // v5 P1-27/P2-12：msgmenu 注册表端点。
  // GET /api/plugins/msgmenu → {entries: [{pkg, id, label, kind}]}。
  // 前端长按消息菜单（main_screen._showMsgMenu）动态合并插件贡献项。
  Response _pluginMsgMenu(Request req) {
    final list = _v28()['tool_pkgs_installed'];
    final pkgs = <Map<String, dynamic>>[
      if (list is List)
        for (final e in list)
          if (e is Map) Map<String, dynamic>.from(e),
    ];
    return _json(<String, dynamic>{
      'entries': collectPluginMsgMenu(pkgs),
    });
  }
  // v5 P1-14/P0-12：启动恢复——持久化 tool_pkgs_installed → 内存 runtime
  // + Agent 工具循环。幂等（restore 会清空重建）；首次启动空列表 = no-op。
  void _restoreInstalledPkgs() {
    final list = _v28()['tool_pkgs_installed'];
    if (list is! List || list.isEmpty) {
      _syncPluginTools();
      return;
    }
    final data = <Map<String, dynamic>>[
      for (final e in list)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
    toolPkgRuntime.restore(data);
    _syncPluginTools();
  }
  // v5 P1-14：插件工具动态注册进 Agent 工具循环（function calling）。
  // 安装/卸载插件后同步刷新 llm.dart 顶层 pluginDynamicTools +
  // pluginToolInvoker（PLUGIN_TOOL_HOOK；与 mcpDynamicTools 同构）。
  // schema 生成：每包 tools → 通用参数 schema（dsh 工具无参数描述面，
  // 用宽松 object；AGNP manifest tools 同理）。
  void _syncPluginTools() {
    final entries = <Map<String, dynamic>>[];
    for (final pkg in toolPkgRuntime.installed) {
      for (final tool in pkg.tools) {
        entries.add(<String, dynamic>{
          'type': 'function',
          'function': <String, dynamic>{
            'name': tool,
            'description':
                '插件 ${pkg.name}@${pkg.version} 的工具（本地 ToolPkg 注册，'
                '经 QuickJS sandbox 执行）',
            'parameters': <String, dynamic>{
              'type': 'object',
              'properties': <String, dynamic>{
                'args': <String, dynamic>{
                  'type': 'object',
                  'description': '工具参数（透传给插件脚本 __pluginArgs）',
                },
              },
            },
          },
        });
      }
    }
    pluginDynamicTools
      ..clear()
      ..addAll(entries);
    if (entries.isEmpty) {
      pluginToolInvoker = null;
      return;
    }
    // 调用回调：工具名 → 所属包 → pluginInvoke 七步链（权限门→设置门→
    // 脚本定位→摘要核对→注入→QuickJS→归一化）。
    final llmSvc = llm;
    pluginToolInvoker = (String name, Map<String, dynamic> args) async {
      final pkgName = toolPkgRuntime.pkgOfTool(name);
      if (pkgName == null) {
        return <String, dynamic>{
          'success': false,
          'output': '未知插件工具: $name',
        };
      }
      if (llmSvc == null) {
        return <String, dynamic>{
          'success': false,
          'output': '插件执行需要 LLM 服务（js_eval 桥）在线',
        };
      }
      // pkgOfTool 已保证包存在；orElse 仅为类型完备（空哨兵——权限字段
      // 名为 permissions 非 grantedPermissions，且 granted 集为空）。
      final pkg = toolPkgRuntime.installed.firstWhere(
        (p) => p.name == pkgName,
        orElse: () => InstalledToolPkg(
            name: pkgName,
            version: '',
            installedAt: '',
            manifest: const <String, dynamic>{}),
      );
      final manifest = _pkgManifestOf(pkgName);
      final parsed = parsePluginSettings(manifest['settings']);
      // 权限门：已授予集合 = 安装时 effective permissions（持久化在
      // tool_pkgs_installed，即 pkg.permissions）。
      final granted = <String>{
        for (final p in pkg.permissions) p.trim(),
      };
      final requiredPerms = <String>{
        for (final p in (manifest['permissions'] is List
            ? manifest['permissions'] as List
            : const <String>[]))
          p.toString(),
      };
      final extras = store.config['extras'] is Map<String, dynamic>
          ? store.config['extras'] as Map<String, dynamic>
          : <String, dynamic>{};
      final r = await pluginInvoke(
        pkg: pkgName,
        tool: name,
        args: args,
        extras: extras,
        granted: granted,
        requiredPerms: requiredPerms,
        settingsItems: parsed['items'] as List<PluginSettingItem>,
        jsEval: (bridgeArgs) async =>
            await llmSvc.bridgeToolPublic('js_eval', bridgeArgs),
        workspace: workspaceDir,
      );
      return <String, dynamic>{
        'success': r['ok'] == true,
        'output': r['ok'] == true
            ? r['result'].toString()
            : (r['error']?.toString() ?? '插件工具执行失败'),
      };
    };
  }
  Response _toolPkgUninstall(Request req, String name) {
    final result = toolPkgRuntime.uninstall(name);
    _v28()['tool_pkgs_installed'] = toolPkgRuntime.toJsonList();
    // —— v3 报告 7.2（第七十八批）：同步清理插件脚本与设置（AGNP v1）——
    final ex = store.config['extras'] is Map<String, dynamic>
        ? Map<String, dynamic>.from(
            store.config['extras'] as Map<String, dynamic>)
        : <String, dynamic>{};
    store.config['extras'] = PluginScriptStore.removePackage(ex, name);
    _pluginSettingsStore().remove(name);
    // v5 P0-12：同步清理该包的 view JSON（extras.plugin_views.{pkg}）。
    if (ex['plugin_views'] is Map) {
      final pv =
          Map<String, dynamic>.from(ex['plugin_views'] as Map<String, dynamic>);
      if (pv.remove(name) != null) {
        ex['plugin_views'] = pv;
        store.config['extras'] = ex;
      }
    }
    _persist();
    // v5 P1-14：卸载后同步插件工具（刷新 pluginDynamicTools）。
    _syncPluginTools();
    return _json(result);
  }
  Response _toolPkgRuntimeSummary(Request req) {
    return _json(toolPkgRuntime.summary());
  }
  /// v5 P0-12：GET /api/plugins/<name>/views —— 已安装 dsh 插件的
  /// view JSON（extras.plugin_views.{pkg}，安装链校验过的组件树）。
  /// 前端 panel 挂载位渲染消费；未安装/无 views 如实 404。
  Response _pluginViewsGet(Request req, String name) {
    final ex = store.config['extras'];
    final pv = ex is Map<String, dynamic> ? ex['plugin_views'] : null;
    final views = pv is Map ? pv[name] : null;
    if (views is! Map) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '插件「$name」无已登记的 view JSON',
      }, 404);
    }
    return _json(<String, dynamic>{
      'ok': true,
      'name': name,
      'views': views,
    });
  }
  // ---------------- v3 审计报告 7.2（第七十八批）：插件生态 AGNP v1 ----------------
  /// GET /api/plugins/<name>/settings —— 设置 schema + 当前值 + missing。
  Response _pluginSettingsGet(Request req, String name) {
    final pkg = _findInstalledPkg(name);
    if (pkg == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '插件包「$name」未安装',
      }, 404);
    }
    final manifest = _pkgManifestOf(name);
    final parsed = parsePluginSettings(manifest['settings']);
    final gate = PluginSettingsGate(parsed['items'] as List<PluginSettingItem>);
    final values = _pluginSettingsValues(name);
    final cfgOk = gate.checkConfigured(values);
    return _json(<String, dynamic>{
      'ok': true,
      'name': name,
      'version': pkg.version,
      'items': (parsed['items'] as List<PluginSettingItem>)
          .map((i) => i.toJson())
          .toList(),
      'values': values,
      'missing': cfgOk['missing'],
      'warnings': parsed['warnings'],
      'mounts': normalizePluginMounts(manifest['mounts']),
      'risk': normalizePluginRisk(manifest['risk']),
    });
  }

  /// POST /api/plugins/<name>/settings —— 保存设置值（类型归一化 + 白名单）。
  Future<Response> _pluginSettingsSet(Request req, String name) async {
    final pkg = _findInstalledPkg(name);
    if (pkg == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '插件包「$name」未安装',
      }, 404);
    }
    final body = await _body(req);
    final raw = body['values'] is Map
        ? Map<String, dynamic>.from(body['values'] as Map)
        : <String, dynamic>{};
    final manifest = _pkgManifestOf(name);
    final parsed = parsePluginSettings(manifest['settings']);
    final gate = PluginSettingsGate(parsed['items'] as List<PluginSettingItem>);
    final norm = gate.normalizeValues(raw);
    final errors = norm['errors'] as List;
    if (errors.isNotEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '设置值校验失败',
        'errors': errors,
      }, 422);
    }
    final ps = _pluginSettingsStore();
    ps[name] = norm['values'];
    _persist();
    final cfgOk = gate.checkConfigured(_pluginSettingsValues(name));
    return _json(<String, dynamic>{
      'ok': true,
      'values': norm['values'],
      'missing': cfgOk['missing'],
    });
  }

  /// POST /api/plugins/<name>/invoke —— 工具执行（AGNP v1 invoke schema）。
  Future<Response> _pluginInvoke(Request req, String name) async {
    final pkg = _findInstalledPkg(name);
    if (pkg == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '插件包「$name」未安装',
      }, 404);
    }
    final body = await _body(req);
    final tool = (body['tool'] ?? '').toString().trim();
    if (tool.isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': '缺少 tool'}, 400);
    }
    if (!pkg.tools.contains(tool)) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '工具「$tool」不在包「$name」的 tools 清单内',
      }, 404);
    }
    final args = body['args'] is Map
        ? Map<String, dynamic>.from(body['args'] as Map)
        : <String, dynamic>{};
    final manifest = _pkgManifestOf(name);
    final parsed = parsePluginSettings(manifest['settings']);
    // 权限门：已授予集合 = 安装时 granted（持久化在 tool_pkgs_installed）。
    final granted = <String>{
      for (final p in pkg.grantedPermissions)
        if (p.trim().isNotEmpty) p.trim(),
    };
    final requiredPerms = <String>{
      for (final p in (manifest['permissions'] is List
          ? manifest['permissions'] as List
          : const <String>[]))
        p.toString(),
    };
    // jsEval 桥：经 llm.dart 既有 _bridgeTool('js_eval') 通道（前端
    // WS 在线时真实执行；离线时桥返回不可用，如实失败）。
    final llmSvc = llm;
    if (llmSvc == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '插件执行需要 LLM 服务（js_eval 桥）在线',
      }, 503);
    }
    final extras = store.config['extras'] is Map<String, dynamic>
        ? store.config['extras'] as Map<String, dynamic>
        : <String, dynamic>{};
    final r = await pluginInvoke(
      pkg: name,
      tool: tool,
      args: args,
      extras: extras,
      granted: granted,
      requiredPerms: requiredPerms,
      settingsItems: parsed['items'] as List<PluginSettingItem>,
      jsEval: (bridgeArgs) async {
        final out = await llmSvc.bridgeToolPublic('js_eval', bridgeArgs);
        return out;
      },
      workspace: workspaceDir,
    );
    return _json(r, r['ok'] == true ? 200 : 422);
  }

  /// 已安装包查找（toolPkgRuntime.registered）。
  dynamic _findInstalledPkg(String name) {
    for (final p in toolPkgRuntime.installed) {
      if (p.name == name) return p;
    }
    return null;
  }

  /// 安装时登记的完整 manifest（settings/mounts/risk 等扩展字段的真源）。
  Map<String, dynamic> _pkgManifestOf(String name) {
    final list = _v28()['tool_pkgs_installed'];
    if (list is List) {
      for (final e in list) {
        if (e is Map && (e['name'] ?? '') == name) {
          final m = e['manifest'];
          return m is Map<String, dynamic> ? m : <String, dynamic>{};
        }
      }
    }
    return <String, dynamic>{};
  }

  /// plugin_settings 存储区（extras 顶层）。
  Map<String, dynamic> _pluginSettingsStore() {
    final e = store.config['extras'];
    final m = e is Map<String, dynamic> ? e : <String, dynamic>{};
    if (e is! Map<String, dynamic>) store.config['extras'] = m;
    final ps = m['plugin_settings'];
    final r = ps is Map<String, dynamic> ? ps : <String, dynamic>{};
    if (ps is! Map<String, dynamic>) m['plugin_settings'] = r;
    return r;
  }

  Map<String, dynamic> _pluginSettingsValues(String name) {
    final v = _pluginSettingsStore()[name];
    return v is Map<String, dynamic> ? v : <String, dynamic>{};
  }

  // ---------------- HTTP 代理（P2-1）----------------

  Response _getProxy(Request req) {
    final c = parseProxyConfig(_v28()['proxy']);
    return _json(<String, dynamic>{
      'config': c?.toJson(),
      'diagnostics': proxyDiagnostics(c),
    });
  }

  Future<Response> _setProxy(Request req) async {
    final body = await _body(req);
    final raw = body['config'] ?? body;
    if (raw is Map && (raw['host'] ?? '').toString().trim().isEmpty &&
        raw['enabled'] != false) {
      // 允许「清空配置」：显式 enabled:false 时保留禁用态。
      _v28()['proxy'] = <String, dynamic>{'enabled': false};
      _persist();
      return _json(<String, dynamic>{
        'ok': true,
        'config': <String, dynamic>{'enabled': false},
        'diagnostics': proxyDiagnostics(null),
      });
    }
    final c = parseProxyConfig(raw);
    if (c == null) {
      return _json(<String, dynamic>{'ok': false, 'error': '非法的代理配置（host 必填、port 需在 1..65535）'}, 400);
    }
    _v28()['proxy'] = c.toJson();
    _persist();
    return _json(<String, dynamic>{
      'ok': true,
      'config': c.toJson(),
      'proxy_uri_masked': proxyUri(c)?.replaceAll(RegExp(r'//[^@/]*@'), '//***@'),
      'has_auth': basicAuthHeader(c) != null,
      'loopback_bypass': shouldBypassProxy(c, '127.0.0.1'),
    });
  }

  // ---------------- models.dev 快照目录（§4.2-19）----------------

  Response _modelCatalog(Request req) {
    final q = (req.url.queryParameters['q'] ?? '').trim();
    final provider = (req.url.queryParameters['provider'] ?? '').trim();
    final liveRaw = _v28()['models_dev_snapshot'];
    final merged = mergeCatalogWithLive(
        builtinModelCatalog(),
        liveRaw is Map<String, dynamic> ? liveRaw : null,
        etag: _v28()['models_dev_etag']?.toString());
    if (q.isNotEmpty) {
      return _json(<String, dynamic>{
        'models': searchCatalog(q),
        'query': q,
        'source': 'builtin-snapshot',
      });
    }
    if (provider.isNotEmpty) {
      return _json(<String, dynamic>{
        'models': catalogModels(provider),
        'provider': provider,
        'source': 'builtin-snapshot',
      });
    }
    return _json(<String, dynamic>{
      ...merged,
      'providers': catalogProviders(),
      'catalog': builtinModelCatalog(),
      'note': '内置目录为非实时快照；live 快照需 /api/models/catalog/refresh 拉取（需配置上游，不伪造实时数据）',
    });
  }

  /// 每日刷新判定（纯配置层）：按 ETag + 24h 间隔决定是否应拉取。
  /// 真实联网拉取由调用方/定时任务执行，本端点只做判定与状态登记，
  /// 不伪造「已刷新成功」。
  Response _refreshCatalog(Request req) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = int.tryParse(_v28()['models_dev_last_refresh']?.toString() ?? '') ?? 0;
    final etag = _v28()['models_dev_etag']?.toString();
    final due = shouldRefreshSnapshot(null, etag, last, now);
    return _json(<String, dynamic>{
      'should_refresh': due,
      'last_refresh_ms': last,
      'etag': etag,
      'has_live_snapshot': _v28()['models_dev_snapshot'] != null,
      'note': due
          ? '到达刷新窗口；请由具备联网能力的调用方拉取后 POST 落盘，本端点不伪造实时数据'
          : '未到刷新窗口（24h）或已有 ETag，跳过',
    });
  }

  // ---------------- 翻译历史落盘（§4.2-18）----------------

  Response _getTranslateHistory(Request req) {
    final list = _v28()['translate_history'];
    final items = list is List ? list : <dynamic>[];
    final limit = int.tryParse(req.url.queryParameters['limit'] ?? '') ?? 50;
    return _json(<String, dynamic>{
      'items': items.take(limit).toList(),
      'total': items.length,
      'note': 'v1.4.28 起落 config.extras.v1428.translate_history（此前仅内存）',
    });
  }

  Future<Response> _addTranslateHistory(Request req) async {
    final body = await _body(req);
    final text = (body['text'] ?? '').toString();
    final out = (body['translated'] ?? body['result'] ?? '').toString();
    if (text.trim().isEmpty || out.trim().isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'text 与 translated 必填'}, 400);
    }
    final list = _v28()['translate_history'] is List
        ? List<dynamic>.from(_v28()['translate_history'] as List)
        : <dynamic>[];
    list.insert(0, <String, dynamic>{
      'id': 'th-${DateTime.now().millisecondsSinceEpoch}',
      'text': text.length > 4000 ? text.substring(0, 4000) : text,
      'translated': out.length > 4000 ? out.substring(0, 4000) : out,
      'target': (body['target'] ?? 'zh').toString(),
      'source': (body['source'] ?? 'auto').toString(),
      'at': DateTime.now().toIso8601String(),
    });
    while (list.length > 200) {
      list.removeLast();
    }
    _v28()['translate_history'] = list;
    _persist();
    return _json(<String, dynamic>{'ok': true, 'total': list.length});
  }

  Response _clearTranslateHistory(Request req) {
    _v28()['translate_history'] = <dynamic>[];
    _persist();
    return _json(<String, dynamic>{'ok': true, 'total': 0});
  }

  // ---------------- 消息队列闭环（§4.2-20）----------------

  /// POST /api/inbox/push —— 命令/任务结束后主动入队，
  /// 下一轮 buildSystem() 会消费 pendingNotifications() 注入对话（v1.4.27 已接线）。
  Future<Response> _pushInbox(Request req) async {
    final body = await _body(req);
    final title = (body['title'] ?? '').toString().trim();
    if (title.isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'title is required'}, 400);
    }
    final e = _inbox();
    final items = List<dynamic>.from((e['inbox'] as List?) ?? const <dynamic>[]);
    items.insert(0, <String, dynamic>{
      'id': 'in-${DateTime.now().millisecondsSinceEpoch}-${items.length}',
      'title': title,
      'body': (body['body'] ?? '').toString(),
      'kind': (body['kind'] ?? 'task').toString(),
      'read': false,
      'at': DateTime.now().toIso8601String(),
    });
    while (items.length > 200) {
      items.removeLast();
    }
    e['inbox'] = items;
    _persist();
    return _json(<String, dynamic>{
      'ok': true,
      'total': items.length,
      'unread': items.where((x) => x is Map && x['read'] != true).length,
      'note': '入队成功；pendingNotifications() 将在下一轮 buildSystem() 注入对话',
    });
  }

  // ---------------- 渲染配置全量下发（§4.2-21）----------------

  static Map<String, dynamic> defaultRenderConfig() => <String, dynamic>{
        'mermaid': true,
        'mermaid_mode': 'graph', // graph | source
        'citation_highlight': true,
        'code_line_numbers': true,
        'thinking_expand_lines': 5,
        'qr_quiet_zone': 4,
        'link_preview': false,
        'note': 'mermaid_mode=graph 走纯 Dart CustomPainter（不引 WebView，G2 不卡顿）',
      };

  Response _getRenderConfig(Request req) {
    final v = _v28()['render_config'];
    final cfg = v is Map<String, dynamic>
        ? <String, dynamic>{...defaultRenderConfig(), ...v}
        : defaultRenderConfig();
    return _json(<String, dynamic>{'config': cfg});
  }

  Future<Response> _setRenderConfig(Request req) async {
    final body = await _body(req);
    final raw = body['config'] ?? body;
    if (raw is! Map) {
      return _json(<String, dynamic>{'ok': false, 'error': 'config must be object'}, 400);
    }
    final cur = _v28()['render_config'] is Map<String, dynamic>
        ? Map<String, dynamic>.from(_v28()['render_config'] as Map)
        : defaultRenderConfig();
    for (final k in defaultRenderConfig().keys) {
      if (raw.containsKey(k)) cur[k] = raw[k];
    }
    _v28()['render_config'] = cur;
    _persist();
    return _json(<String, dynamic>{'ok': true, 'config': cur});
  }
}

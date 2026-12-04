/// AGN Server —— LLM 真实代理
/// 从 Key 池按提供商轮换可用 Key，调用 OpenAI 兼容 /chat/completions（SSE 流式），
/// 转换为前端事件协议（text_chunk / reasoning / done.thinking / usage）。
/// 无可用 Key / 上游全失败时推送 error 事件（v1.2.0 起不回退演示流）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive_io.dart';

import 'agent_tools.dart'
    show advancedToolSchemas, renderPendingNotifications, runAdvancedTool;
import 'agent_tools_v1428.dart'
    show runV1428Tool, v1428ToolNames, v1428ToolSchemas;
import 'agn_ffi.dart' show AgnCore, agnQrMatrix;
import 'attachment_cache.dart';
// v1.4.33 P0-2/3/5：原生通道 + 浏览器 Agent 工具声明（Agent 工具链可达）。
import 'device_tool_schemas.dart'
    show browserToolSchemas, deviceToolSchemas;
import 'document_parser.dart';
// v4 审计 P0（第九十批）：防起火装置——内存 OOM 事件队列（REST 落地，
// 工具循环消费注入；fireguardNotice 文案见 fireguard.dart）。
import 'fireguard.dart';
// 审计 2026-11 bug #1：主聊天路径复用网关的 normalizeUsage 归一化 usage
// （Anthropic input/output_tokens 字段互译、缺失字段按文本估算、绝不 `as int` 崩溃）。
import 'gateway.dart' show normalizeUsage;
// v4 目标系统（第 94 批）：goal 状态机（system prompt 注入 active 目标）。
import 'goal.dart';
// v5 审计 P0-15：chat 模式行为约束注入（mode 读取走 conversation_meta）。
import 'conversation_meta.dart' show readConversationMeta;
import 'http_proxy.dart'
    show
        ProxyConfig,
        parseProxyConfig,
        proxyUri,
        shouldBypassProxy,
        basicAuthHeader;
import 'ids.dart';
import 'memory_graph.dart' show MemoryGraph;
// v1.4.34 审计 G1/G2：媒体生成服务（图像/视频 provider）。
import 'media_ffmpeg.dart' show MediaFfmpegService;
import 'media_generation.dart' show MediaGenService;
import 'memory_rank.dart';
import 'message_index.dart';
import 'model_config.dart';
import 'model_registry.dart';
import 'models_dev_catalog.dart' show searchCatalog;
// v1.4.33 P0-4：OAuth 账号闭环——active token 优先于 Key 池发上游请求。
import 'oauth_exchange.dart' show OAuthTokenExchange;
import 'oauth_token_vault.dart' show oauthTokenVault;
import 'provider_spec.dart';
import 'research_kit.dart'
    show
        askUserCard,
        buildDeepSearchQueries,
        chartAsMarkdown,
        chunkDocument,
        consolidateMemories,
        DeepSearchPlanner,
        extractMemoryCandidates,
        formatCitations,
        mergeSearchRounds,
        providerConfigShareText;
// v1.4.33 P1-12：SearchOutcome 类型供可注入搜索执行器字段使用。
// v1.4.34 审计 O2：SearchProvider/resolveSearchProvider/JsEval 供 js 源
// 判定与 QuickJS 桥注入（js 源搜索走专用两段式路径）。
import 'search_providers.dart'
    show SearchOutcome, SearchProvider, resolveSearchProvider, JsEval;
import 'search_service.dart';
import 'skill_repo.dart';
// v1.4.33 P1-10：SKILL.md frontmatter 真消费（allowed-tools / 角色 / scripts）
import 'skill_guard.dart' show activeSkillGuard;
import 'skill_md.dart'
    show SkillDoc, parseSkillMd, parseSkillScripts, skillToolSchemas;
import 'store.dart';
import 'stream_journal.dart';
// v4 需求清单六章（第 102 批）：chat 模式三预设回答纯函数层
//（提示词构造 / JSON 解析 / 模式与触发门禁）。
import 'suggest_replies.dart';
// v3 审计 §7.5（第七十三批）：工具确认门（提问卡/授权卡挂起-回传）。
import 'tool_confirm_gate.dart';
// 审计 2026-11 §三.9：工作流引擎（batch3 已建引擎，本批接线为工具）。
import 'workflow_engine.dart';
import 'sub_agent.dart'
    show
        SubAgentSpec,
        buildDelegationMessages,
        isToolAllowed,
        mergeDelegationResult,
        parseSubAgentSpec,
        planDelegation,
        validateDelegation;
// v5 审计 P0-1 / P0-2 / P2-1：子代理子会话化——委派建子会话（parent=主会话
// id）+ 每轮消息落库（侧栏树从会话列表派生，运行记录不再内存级）。
import 'sub_agent_session.dart' as sas;
// v1.4.33 P1-8：子 Agent 多轮工具循环（零 IO 状态机原语）。
import 'sub_agent_loop.dart'
    show
        filterSubAgentTools,
        kSubAgentDefaultMaxRounds,
        shouldContinueSubAgentLoop,
        subAgentCallId,
        subAgentStopReason,
        subAgentToolCallMessage,
        subAgentToolResultMessage;
// v1.4.34 审计 B1：视觉 GUI 自动化代理循环（observe→decide→act 状态机）。
import 'phone_agent.dart'
    show
        kPhoneAgentTools,
        kPhoneAgentDefaultMaxRounds,
        phoneAgentPrompt,
        phoneAgentTools,
        parsePhoneAgentAction,
        shouldContinuePhoneLoop,
        phoneAgentStopReason,
        phoneAgentLogLine;
// v1.4.34 审计 D2：记忆自动巩固调度 + 实体/关系自动抽取建图（纯逻辑层）。
import 'memory_consolidator.dart'
    show
        consolidationConfig,
        shouldRunConsolidation,
        buildConsolidationTargets,
        consolidatorPrompt,
        parseConsolidatorResult,
        mergeIntoGraph;
import 'tool_pkg.dart' show validateToolPkg;
// v5 S-3：CLI 工具模式（Operit CliToolModeSupport 源码级移植）。
import 'cli_mode.dart'
    show
        cliModePromptIntro,
        cliPublicToolSchemas,
        cliToolModeEnabled,
        cliTopLevelRestrictionMessage,
        cliReservedProxyTargetMessage,
        cliProxyTargetUnavailableMessage,
        buildHiddenToolCatalog,
        searchHiddenToolCatalog,
        formatSearchResults,
        HiddenToolCatalogEntry,
        kCliReservedProxyTargets;
import 'soft_compress.dart';
import 'token_estimator.dart';
import 'tool_permissions.dart';
import 'tool_runtime.dart';
import 'transformers.dart';
import 'upstream_adapter.dart';
import 'web_scraper.dart';
// v1.4.30：并行对话的请求级状态隔离（Zone 优先读，回落 legacy 字段）。
import 'llm_context.dart' show currentLlmContext;

/// v1.4.30：并行对话时按 Zone 隔离 `bridge` 的 key。
/// `streamChat` 入口原本 `this.bridge = ...` 写实例字段，多流并发时后发请求
/// 会覆盖先发请求的桥接回调（工具调用被派发到错误的 WS 连接）。chat.dart 在
/// `runZoned` 时把本请求的 bridge 放进 zoneValues，`_bridgeTool` 优先读取。
/// 无 Zone 时行为与旧版逐字一致（G4「别修坏」）。
const Object kBridgeZoneKey = #agnBridge;

/// v1.4.1：安全取 config 嵌套 map——defaultConfig 的嵌套字面量推断为
/// Map<String, Object>，const {} 为 Map<dynamic, dynamic>，直接
/// `as Map<String, dynamic>` 在全新安装（未走 JSON round-trip）时必崩
/// （实测：上游失败: type '_Map<dynamic, dynamic>' is not a subtype...）。
Map<String, dynamic> _cfgMap(dynamic v) =>
    v is Map<String, dynamic> ? v : (v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{});

/// v1.4.23 MCP 动态工具注入点（契约 §3）。
/// 主 agent 收尾时把 McpManager.toolSchemas() 的返回值整体赋给本列表，
/// _toolSchemas() 会把它们追加到工具声明末尾；签名仅依赖
/// List<Map<String, dynamic>>，不 import / 不依赖 D（mcp_client.dart）的具体类型。
// MCP_HOOK
List<Map<String, dynamic>> mcpDynamicTools = <Map<String, dynamic>>[];
/// v1.4.23：MCP 工具调用回调（由 bootstrap 的 McpRegistry 注入）。
/// llm.dart 不 import mcp_client.dart，保持「工具循环」与具体 MCP 实现解耦；
/// 未注入时 _runTool 的 default 分支仍返回原有「未知工具」。
typedef McpToolInvoker = Future<Map<String, dynamic>> Function(
    String name, Map<String, dynamic> args);
McpToolInvoker? mcpToolInvoker;
// v5 P1-14：插件工具动态注册进 function calling。
// 仿 MCP_HOOK 契约：ApiV1428 安装/卸载插件时把包内工具 schema 整体赋给
// 本列表（_toolSchemas() 拼接在 mcpDynamicTools 之后），调用回调经
// pluginToolInvoker 注入；llm.dart 不 import 插件运行时具体实现（D），
// schema 仅依赖 List<Map<String, dynamic>>（与 mcpDynamicTools 同构）。
// PLUGIN_TOOL_HOOK
List<Map<String, dynamic>> pluginDynamicTools = <Map<String, dynamic>>[];
/// v5 P1-14：插件工具调用回调（{tool, args} → {success, output}）。
typedef PluginToolInvoker = Future<Map<String, dynamic>> Function(
    String name, Map<String, dynamic> args);
PluginToolInvoker? pluginToolInvoker;


class _NoMockOverrides extends HttpOverrides {
  // 不 override createHttpClient：基类默认返回未经 override 的真实 client
}

class LlmService {
  /// v1.4.33 P0-4：可选注入 OAuth token 交换器（默认使用全局内存态 vault）。
  /// 既有 `LlmService(store)` 调用逐字不变，注入仅用于离线集成测试真刷新。
  /// v3 审计 §7.5（第七十三批）：可选注入工具确认门（默认 30s 超时；
  /// 测试注入短时限防挂死，生产单例语义不变）。
  LlmService(this.store, {OAuthTokenExchange? oauthExchange,
      ToolConfirmGate? confirmGate})
      : _oauthExchange = oauthExchange,
        confirmGate = confirmGate ?? ToolConfirmGate();

  final Store store;
  final OAuthTokenExchange? _oauthExchange;
  /// v3 审计 §7.5（第七十三批）：工具确认门（提问卡/授权卡挂起-回传）。
  /// 默认配置 enabled:false 全关 → _runToolWrapped 零回归；REST
  /// POST /api/chat/confirm 经 ApiExtras 回传到本实例。
  final ToolConfirmGate confirmGate;

  // v1.4.30 · 并行对话（P2 A-4）：以下 6 个请求级可变状态原本是实例字段，
  // 后端 `unawaited(_handleChat(...))` 允许多流并发时会互相串（调试等级、
  // 环境快照、工作区绑定、终端就绪、终端模式、终端回显）。改为
  // 「私有 legacy 字段 + 同名 getter/setter」：getter 优先读
  // `currentLlmContext()`（chat.dart 经 runWithLlmContext 放进 Zone，async 链路
  // 自动传播），无 Zone 时回落 legacy → 单流旧行为逐字不变。
  // llm.dart 内部 30+ 处**读取点无需改动**（同名 getter 自动生效），
  // chat.dart 的赋值点走同名 setter 写 legacy，作为无 Zone 时的兜底。
  String _debugLevel = 'normal';
  /// v1.3.0：调试器等级；normal / shizuku / dhizuku / root（工具提权）。
  String get debugLevel => currentLlmContext()?.debugLevel ?? _debugLevel;
  set debugLevel(String v) => _debugLevel = v;

  Map<String, dynamic> _clientEnv = <String, dynamic>{};
  /// v1.4.0：前端环境快照（提示词变量 {{battery_level}} 等取值来源）。
  Map<String, dynamic> get clientEnv =>
      currentLlmContext()?.clientEnv ?? _clientEnv;
  set clientEnv(Map<String, dynamic> v) => _clientEnv = v;

  bool _workspaceBound = false;
  /// v1.4.0：前端工作区绑定状态（未绑定时禁用对应工具）。
  bool get workspaceBound =>
      currentLlmContext()?.workspaceBound ?? _workspaceBound;
  set workspaceBound(bool v) => _workspaceBound = v;

  bool _terminalReady = false;
  /// v1.4.0：终端就绪状态。
  bool get terminalReady =>
      currentLlmContext()?.terminalReady ?? _terminalReady;
  set terminalReady(bool v) => _terminalReady = v;

  /// v1.4.0：原生能力桥接（后端工具 → 前端 MethodChannel 执行）。chat.dart 注入。
  Future<Map<String, dynamic>> Function(String tool, Map<String, dynamic> args)?
      bridge;
  /// v1.4.8：终端回显（AI 执行命令/输出 → 前端终端页）。chat.dart 注入。
  void Function(String cmd, String output)? _terminalLogger;
  void Function(String cmd, String output)? get terminalLogger =>
      currentLlmContext()?.terminalLogger ?? _terminalLogger;
  set terminalLogger(void Function(String cmd, String output)? v) =>
      _terminalLogger = v;

  String _terminalMode = 'builtin';
  /// 终端模式：termux = 转发 Termux；builtin = 服务端进程内执行。
  String get terminalMode =>
      currentLlmContext()?.terminalMode ?? _terminalMode;
  set terminalMode(String v) => _terminalMode = v;

  /// v1.4.26 §3-A：工具执行统计与后台任务板（进程内单例，ApiAdvanced 读取）。
  /// 未配置 advanced 时统计照常累计、Hook 与沙箱为空 → 执行路径零回归。
  final ToolStats toolStats = ToolStats();
  final BackgroundTaskBoard taskBoard = BackgroundTaskBoard();
  /// v4 审计 P0（第九十批）：防起火装置——内存 OOM 事件队列。前端把
  /// Kotlin MemoryFireguard 的 fireguard_kill 事件经 REST 转发进来；
  /// 工具循环每轮 drain 注入（消费型，pendingNotifications 同语义）。
  final FireguardQueue fireguardQueue = FireguardQueue();

  /// v1.4.33 P1-12：仅供离线回归测试注入的搜索执行器 / LLM 规划器。
  /// 默认 null → 逐字走 performSearch / _callUpstreamOnce，生产行为零变化。
  /// v1.4.34 审计 O2：签名保持旧版（不带 jsEval/workspaceDir）——
  /// provider=js 时 webSearch 完全绕过 executor 直连 performSearchWithFallback
  /// （QuickJS 桥不经过注入点），既有注入闭包零影响。
  Future<SearchOutcome> Function({
    required String query,
    required Map<String, dynamic> searchCfg,
    int maxResults,
    void Function(String level, String msg)? log,
  })? searchExecutor;

  Future<String?> Function(List<Map<String, dynamic>> messages)?
      deepSearchPlanner;


  /// v1.4.0：有效工作区目录 = 用户绑定目录（外部存储）或默认内部 workspace
  String get workspaceDir {
    final bp =
        ((store.config['workspace'] ?? const {})['bind_path'] ?? '') as String;
    if (bp.isNotEmpty && Directory(bp).existsSync()) return bp;
    return '${store.dataDir}/workspace';
  }

  HttpClient? _client;

  /// flutter_test 的 TestWidgetsFlutterBinding 会把全进程 HttpOverrides 换成
  /// _MockHttpOverrides（一切 HttpClient 返回 400）。App 内嵌本 server 的
  /// widget 测试需要真实调用上游 —— 这里用 zone-local 空 override 逃逸；
  /// 生产环境 HttpOverrides.current == null，零副作用。
  HttpClient get _http {
    if (_client != null) return _client!;
    final c = HttpOverrides.runZoned<HttpClient>(
      () => HttpClient()..connectionTimeout = const Duration(seconds: 8),
      createHttpClient: (ctx) => _NoMockOverrides().createHttpClient(ctx),
    );
    // v1.4.28 P2-1：HTTP 代理真实应用（含账号密码）。
    // 关键护栏（G4）：未显式配置代理时**绝不触碰** client 的 findProxy /
    // authenticateProxy，保持与 v1.4.27 完全一致的网络路径；只有配置存在
    // 且 enabled 时才设置回调。回调每次请求读取实时配置，改配置即时生效。
    _applyProxyIfConfigured(c);
    _client = c;
    return c;
  }

  /// 读取 v1.4.28 代理配置（落在 config.extras.v1428.proxy）。
  ProxyConfig? _proxyConfig() {
    final e = store.config['extras'];
    if (e is! Map) return null;
    final v = e['v1428'];
    if (v is! Map) return null;
    return parseProxyConfig(v['proxy']);
  }

  void _applyProxyIfConfigured(HttpClient client) {
    // 先看当前是否已配置：未配置直接返回，零回归（不覆盖环境默认代理）。
    final initial = _proxyConfig();
    if (initial == null || !initial.enabled) return;
    client.findProxy = (Uri url) {
      final cfg = _proxyConfig();
      if (cfg == null || !cfg.enabled) return 'DIRECT';
      if (shouldBypassProxy(cfg, url.host)) return 'DIRECT';
      final uri = proxyUri(cfg);
      if (uri == null) return 'DIRECT';
      // Dart findProxy 期望 'PROXY host:port'；proxyUri 返回
      // 'http://[user:pass@]host:port'，此处剥掉 scheme 与凭据。
      final u = Uri.parse(uri);
      return 'PROXY ${u.host}:${u.port}';
    };
    // HttpClient.authenticateProxy 的回调类型是 Future<bool> Function(...)。
    client.authenticateProxy =
        (String host, int port, String scheme, String? realm) async {
      final cfg = _proxyConfig();
      final auth = cfg == null ? null : basicAuthHeader(cfg);
      if (cfg == null || auth == null) return false;
      final u = Uri.parse(proxyUri(cfg) ?? '');
      if (u.userInfo.isEmpty) return false;
      final colon = u.userInfo.indexOf(':');
      final user = Uri.decodeComponent(
          colon < 0 ? u.userInfo : u.userInfo.substring(0, colon));
      final pass = Uri.decodeComponent(
          colon < 0 ? '' : u.userInfo.substring(colon + 1));
      client.addProxyCredentials(host, port, realm ?? 'Proxy',
          HttpClientBasicCredentials(user, pass));
      return true;
    };
  }

  /// v1.4.2 路由游标（路由游标推进语义）：路由成功 +1，
  /// 与排序键组合实现「轮换-跳过冷却-按策略排序」。
  int _routeCursor = 0;

  /// 选一个可用 Key（状态 available；同一提供商内轮换）。
  /// 冷却到期自动恢复可用（cdUntil 时间戳，ms epoch）。
  /// v1.4.2：完整路由策略引擎——config.gateway.strategy.sort 最多 3 个
  /// 排序键（A 成功率/B rpm/C tpm/D 首字延迟/K 综合可用度），游标轮换 +
  /// 稳定排序（空排序 = 旧按使用次数轮换，北向兼容）。
  Map<String, dynamic>? _pickKey(String prov) {
    _recoverCooling();
    var pool = store.keys
        .where((k) => k['status'] == 'available' && k['prov'] == prov)
        .toList();
    if (pool.isEmpty) {
      // 没有匹配提供商的 Key，退而求其次用任意可用 Key
      pool = store.keys.where((k) => k['status'] == 'available').toList();
      if (pool.isEmpty) {
        // v1.4.33 P0-4：Key 池为空但 OAuth 账号已绑定 active token 时，
        // 用「虚拟 Key」让主循环 / 后台任务仍可发请求；真正的 Authorization
        // 由 _effectiveApiKey() 取 vault，绝不写入 store.keys（不污染 Key 池）。
        // vault 默认空 → 本分支永不进入，既有 943 项测试逐字零影响。
        final hasActive = oauthTokenVault.validAccessToken(prov) != null;
        if (!hasActive && !oauthTokenVault.canRefresh(prov)) return null;
        return <String, dynamic>{
          'kid': 'oauth:$prov',
          'realKey': oauthTokenVault.validAccessToken(prov) ?? '',
          'prov': prov,
          'status': 'available',
          'req': 0,
          'ok': 0,
          'fail': 0,
          'rpm': 0,
          'tpm': 0,
          'tftt': 0,
        };
      }
    }
    final g = _cfgMap(store.config['gateway']);
    final st = _cfgMap(g['strategy']);
    final sorts = [
      for (final s in (st['sort'] as List? ?? const [])) s.toString()
    ].take(3).toList();
    // D1 游标轮换：先 rotate 再稳定排序
    final n = pool.length;
    final rotated = [for (var i = 0; i < n; i++) pool[(i + _routeCursor) % n]];
    final idxd = [for (var i = 0; i < rotated.length; i++) (i, rotated[i])];
    idxd.sort((a, b) {
      for (final s in sorts) {
        final c = _sortScore(s, a.$2).compareTo(_sortScore(s, b.$2));
        if (c != 0) return c;
      }
      return a.$1.compareTo(b.$1); // 索引兜底 = 稳定
    });
    final k = idxd.first.$2;
    k['req'] = (k['req'] as int) + 1; // 记录使用次数（轮换依据）
    store.markDirty();
    return k;
  }

  /// v3 报告 §7.3：OAuth 401 被动刷新（主循环调用）——vault 有 refresh token
  /// 时真刷新一次，成功 true / 失败 false（失败走 _coolKey 冷却路径）。
  Future<bool> _refreshVaultToken(String provider) async {
    final p = provider.trim();
    if (p.isEmpty) return false;
    final vault = oauthTokenVault;
    if (!vault.canRefresh(p)) return false;
    final params = vault.refreshParams(p);
    if (params == null) return false;
    try {
      final exchange = _oauthExchange ?? OAuthTokenExchange(vault: vault);
      final r = await exchange.refresh(
        tokenEndpoint: (params['token_endpoint'] ?? '').toString(),
        clientId: (params['client_id'] ?? '').toString(),
        refreshToken: (params['refresh_token'] ?? '').toString(),
        clientSecret: params['client_secret']?.toString(),
        provider: p,
      );
      if (r['ok'] != true) {
        store.log('warn', 'llm',
            'OAuth 401 被动刷新失败（${r['code'] ?? 'unknown'}）');
        return false;
      }
      store.log('info', 'llm', 'OAuth 401 被动刷新成功，重试请求');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// v3 修复批（第五十五批）：测试可见包装——验证 401 被动刷新的
  /// 「无凭据如实 false」语义（真实刷新路径由 mock HTTP 集成覆盖）。
  /// 测试可见包装（等价 @visibleForTesting 语义，纯注释避免新增依赖）
  Future<bool> refreshVaultTokenForTest(String provider) =>
      _refreshVaultToken(provider);

  /// v1.4.33 P0-4：OAuth 账号闭环——取本次上游请求实际使用的明文凭据。
  ///
  /// 优先级：vault 中未过期的 active token > 过期时真 refresh > Key 池 fallback。
  /// 铁律：明文只用于 buildUpstreamRequest 构造 Authorization header，
  /// 绝不进入 REST 响应 / 日志 / store；任何失败都如实回落，绝不弄坏可用 Key。
  /// vault 为空（默认）时逐字返回 fallback，既有全量测试零回归。
  Future<String> _effectiveApiKey(String provider, String fallback) async {
    final p = provider.trim();
    if (p.isEmpty) return fallback;
    final vault = oauthTokenVault;
    final active = vault.validAccessToken(p);
    if (active != null && active.isNotEmpty) return active;
    if (!vault.canRefresh(p)) return fallback;
    final params = vault.refreshParams(p);
    if (params == null) return fallback;
    try {
      final exchange = _oauthExchange ?? OAuthTokenExchange(vault: vault);
      final r = await exchange.refresh(
        tokenEndpoint: (params['token_endpoint'] ?? '').toString(),
        clientId: (params['client_id'] ?? '').toString(),
        refreshToken: (params['refresh_token'] ?? '').toString(),
        clientSecret: params['client_secret']?.toString(),
        provider: p,
      );
      if (r['ok'] != true) {
        // 只记 code，绝不记录上游错误体（可能夹带 token / secret）。
        store.log('warn', 'llm',
            'OAuth token 刷新失败（${r['code'] ?? 'unknown'}），回落 Key 池');
        return fallback;
      }
      return vault.validAccessToken(p) ?? fallback;
    } catch (_) {
      store.log('warn', 'llm', 'OAuth token 刷新异常，回落 Key 池');
      return fallback;
    }
  }

  /// 排序键分数（分数小者优先）。综合可用度排序键（A-K 子集）：
  /// A 成功率高优先 / B rpm 占用低优先 / C tpm 占用低优先 /
  /// D 首字延迟低优先 / K 综合可用度（平滑成功率×容量余量）高优先
  double _sortScore(String sortKey, Map<String, dynamic> k) {
    final ok = (k['ok'] ?? 0) as int;
    final fail = (k['fail'] ?? 0) as int;
    switch (sortKey) {
      case 'A':
        return (ok + fail == 0) ? 0 : -(ok / (ok + fail));
      case 'B':
        return ((k['rpm'] ?? 0) as num?)?.toDouble() ?? 0;
      case 'C':
        return ((k['tpm'] ?? 0) as num?)?.toDouble() ?? 0;
      case 'D':
        return ((k['tftt'] ?? 0) as num?)?.toDouble() ?? 1e9;
      case 'K':
        final sr = (ok + fail == 0) ? 0.8 : (ok + 2.0) / (ok + fail + 4.0);
        final util = ((k['util'] ?? 0) as num?)?.toDouble() ?? 0;
        return -(sr * (1 - util).clamp(0.05, 1.0));
      default:
        return 0;
    }
  }

  /// Key 成功记分（ok 计数 + 首字延迟滑动均值），供策略排序键 A/D/K
  void _noteKeyOk(String kid, int? tfttMs) {
    for (final k in store.keys) {
      if (k['kid'] != kid) continue;
      k['ok'] = ((k['ok'] ?? 0) as int) + 1;
      if (tfttMs != null && tfttMs > 0) {
        final prev = ((k['tftt'] ?? 0) as num?)?.toDouble() ?? 0;
        final cnt = ((k['tfttN'] ?? 0) as int?) ?? 0;
        k['tftt'] = (prev * cnt + tfttMs) / (cnt + 1);
        k['tfttN'] = cnt + 1;
      }
      store.markDirty();
      break;
    }
  }

  /// 冷却到期恢复：cdUntil <= now 的 cooling Key 回 available。
  /// v1.4.2：invalid（401/403/配额耗尽隔离）同样到期恢复（30s 后给重试机会）。
  void _recoverCooling() {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final k in store.keys) {
      if ((k['status'] == 'cooling' || k['status'] == 'invalid') &&
          (k['cdUntil'] as num?)?.toInt() != null &&
          (k['cdUntil'] as num).toInt() <= now) {
        k['status'] = 'available';
        k['cdUntil'] = null;
        k['lastErr'] = '';
        store.markDirty();
        store.log('info', 'key', 'Key ${k['kid']} 冷却/隔离到期，恢复可用');
      }
    }
  }

  /// 标记 Key 冷却。
  /// v1.4.2：冷却分类——
  /// · 401/403（或 body 鉴权错误）→ invalid 30s 隔离（v1.4.8 定稿）
  /// · 429 → Retry-After 头 → per-key cdDur → 全局 cooldown；body 含
  ///   quota/余额耗尽 → invalid 30s
  /// · 408 / 5xx → 5s 短冷却
  /// · 网络错误（无状态码）→ 5s
  /// · 其他 → 全局默认
  void _coolKey(Map<String, dynamic> key, String err,
      {int? statusCode, String? retryAfter, String body = ''}) {
    final g = _cfgMap(store.config['gateway']);
    final globalCd = ((g['cooldown'] ?? 30) as num).toInt();
    final lower = '$err $body'.toLowerCase();
    var status = 'cooling';
    int cd;
    if (statusCode == 401 ||
        statusCode == 403 ||
        lower.contains('invalid api key') ||
        lower.contains('unauthorized') ||
        lower.contains('authentication') ||
        lower.contains('api key not valid')) {
      status = 'invalid';
      cd = 30; // v1.4.8：30min → 30s（验收定稿：单 Key 用户隔离过久无法重试）
    } else if (statusCode == 429) {
      if (lower.contains('quota') ||
          lower.contains('余额') ||
          lower.contains('balance') ||
          lower.contains('欠费') ||
          lower.contains('exhausted')) {
        status = 'invalid';
        cd = 30;
      } else if (retryAfter != null && int.tryParse(retryAfter) != null) {
        cd = int.parse(retryAfter);
      } else {
        cd = ((key['cdDur'] ?? globalCd) as num).toInt();
      }
    } else if (statusCode == 408 || (statusCode != null && statusCode >= 500)) {
      cd = 5;
    } else if (statusCode == null) {
      cd = 5; // 网络错误/超时
    } else {
      cd = globalCd;
    }
    // v1.4.17：冷却时长统一钳制 1~3600 秒——per-key cdDur（Key 详情可编辑）
    // 旧实现无上限，曾被填成巨值导致「一冷却就冷却 21 亿秒」。
    cd = cd.clamp(1, 3600);
    key['status'] = status;
    key['cdDur'] = cd;
    key['cdUntil'] = DateTime.now().millisecondsSinceEpoch + cd * 1000;
    key['lastErr'] = err;
    key['fail'] = ((key['fail'] ?? 0) as int) + 1;
    store.markDirty();
  }

  /// 技能是否启用（调试器权限页真实控制；未登记的技能默认放行）
  bool _skillOn(String name) {
    final sk = store.skills.where((s) => s['name'] == name).firstOrNull;
    return sk == null || sk['enabled'] == true;
  }

  Map<String, dynamic>? _providerOf(String prov) {
    for (final p in store.providers) {
      if (p['name'] == prov) return p;
    }
    return store.providers.isNotEmpty ? store.providers.first : null;
  }

  /// v1.4.0：提示词变量替换（上游同款占位符，前端 env 快照提供动态值）
  /// v1.4.34 审计 J2：自定义变量——agent.custom_vars（Map<String, String>），
  /// 用户可配任意 {{key}}；内置变量优先（自定义不覆盖内置）。
  String resolveVars(String text, {String? model}) {
    final env = clientEnv;
    var out = text
        .replaceAll('{{cur_date}}', _now())
        .replaceAll('{{model_id}}', model ?? '')
        .replaceAll('{{model_name}}', model ?? '')
        .replaceAll('{{locale}}', (env['locale'] ?? 'zh-CN').toString())
        .replaceAll('{{timezone}}', (env['timezone'] ?? 'Asia/Shanghai').toString())
        .replaceAll('{{system_version}}', (env['system_version'] ?? '').toString())
        .replaceAll('{{device_info}}', (env['device_info'] ?? '').toString())
        .replaceAll('{{battery_level}}', (env['battery_level'] ?? '').toString())
        .replaceAll('{{nickname}}', (env['nickname'] ?? 'user').toString())
        .replaceAll('{{user}}', (env['nickname'] ?? 'user').toString())
        .replaceAll('{{char}}', (env['char'] ?? 'assistant').toString());
    // v1.4.34 J2：自定义变量（agent.custom_vars）——不覆盖内置（已替换的
    // 文本不会再出现内置占位符，自定义仅处理剩余 {{key}}）。
    final custom = _cfgMap(store.config['agent'])['custom_vars'];
    if (custom is Map) {
      custom.forEach((k, v) {
        final key = k.toString();
        if (key.isNotEmpty) {
          out = out.replaceAll('{{$key}}', v?.toString() ?? '');
        }
      });
    }
    return out;
  }

  /// 组装 system 提示词（v1.4.0 注入链，每段可开关）：
  /// UA 行 → 工具调用提示词 → 系统提示词 → 角色卡 → 用户人设 → 手动注入
  String buildSystem({Map<String, dynamic>? persona, bool search = false, String? userQuery, String? model, String? convId, bool lightning = false}) {
    final agent = _cfgMap(store.config['agent']);
    final pr = _cfgMap(store.config['prompts']);
    bool on(String k) => pr[k] != false;
    final parts = <String>[];
    // 0. 闪电模式（v5 审计 P1-2/P1-22）：父 agent 只做编排，活全部
    // 派给子代理——不开闪电时零注入（零回归）。
    if (lightning) {
      parts.add('【闪电模式】你处于闪电编排模式：只做任务拆解与派发，'
          '把全部实际工作分派给子代理（agent 工具）执行，自己不直接'
          '产出长内容；子代理结果返回后由你汇总收尾。');
    }
    // 1. UA（一句话，如 AGN2.0/mobile）
    if (on('ua_enabled') && (pr['ua_text'] ?? '').toString().isNotEmpty) {
      parts.add('[${pr['ua_text']}]');
    }
    // 2. 工具调用提示词（tools_enabled 开关）
    if (on('tools_enabled') && (agent['tools_enabled'] ?? true) == true) {
      parts.add(_toolsPrompt());
    }
    // 3. 系统提示词（设置内）
    if (on('system_enabled')) {
      final sys = (agent['system_prompt'] ?? '') as String;
      if (sys.isNotEmpty) parts.add(resolveVars(sys, model: model));
    }
    // 4. 角色卡提示词（角色卡扩展字段拼接）
    if (on('persona_enabled') && persona != null) {
      final pb = StringBuffer();
      final cs = (persona['character_setting'] ?? persona['prompt'] ?? '') as String;
      final adv = (persona['advanced_custom_prompt'] ?? '') as String;
      final desc = (persona['desc'] ?? '') as String;
      if (cs.isNotEmpty) pb.write('【角色设定】${resolveVars(cs, model: model)}\n');
      if (desc.isNotEmpty) pb.write('【角色简介】$desc\n');
      if (adv.isNotEmpty) pb.write('【附加引导】${resolveVars(adv, model: model)}');
      if (pb.isNotEmpty) parts.add('【角色卡：${persona['name']}】\n${pb.toString().trim()}');
    }
    // v1.4.25 §3-A8#60：Lorebook / 世界书——只把命中当前输入的条目注入，
    // 支持 Tavern V2 character_book 与前端保存的 tavern_card 快照。
    // v1.4.34 审计 N2（ST 注入位置 5 档）：条目级 position 分档注入——
    //   system_before / system_after（默认，历史行为）/ chat_top / chat_bottom
    //   / at_depth N（第 N 条消息后插入，role 可配 user/assistant/system）。
    // 未声明 position 的历史条目 → 全部走 system_after（零回归）。
    if (persona != null) {
      final lb = _lorebookHits(persona, userQuery ?? '');
      if (lb.systemBefore.isNotEmpty) {
        parts.insert(0, lb.systemBefore.join('\n'));
      }
      // system_after（默认档）：保持旧版标题头格式，历史条目输出逐字一致（零回归）。
      if (lb.systemAfter.isNotEmpty) {
        parts.add('【世界书 / Lorebook】以下是与当前输入相关的设定，请自然遵循：\n'
            '${lb.systemAfter.join('\n')}');
      }
      _pendingLorebookSystem = lb; // 消息组装阶段消费 chat_top/bottom/at_depth
    } else {
      _pendingLorebookSystem = null;
    }
    // 5. 用户人设提示词
    if (on('user_profile_enabled') &&
        (pr['user_profile_text'] ?? '').toString().isNotEmpty) {
      parts.add('【用户人设】${resolveVars(pr['user_profile_text'] as String, model: model)}');
    }
    // 6. 手动注入提示词（分类，逐条开关）
    if (on('inject_enabled')) {
      for (final inj in store.injects) {
        if (inj['enabled'] == false) continue;
        final c = (inj['content'] ?? '').toString();
        if (c.isEmpty) continue;
        parts.add('【注入：${inj['name']}】${resolveVars(c, model: model)}');
      }
    }
    // v4 目标系统（第 94 批）：会话级 active goal 注入——挂在手动注入之后，
    // 不破坏既有内容；无 goal / 非 active 态 → 空串，严格 no-op（零回归）。
    if (convId != null && convId.isNotEmpty) {
      final conv = store.convById(convId);
      if (conv != null) {
        final goalText = goalPrompt(conv);
        if (goalText.isNotEmpty) parts.add(goalText);
      }
    }
    // Waifu（v1.4.9：selfie 开关接通——此前设置页可开关但注入链从未读取）
    final g = _cfgMap(store.config['general']);
    if (g['waifu'] == true) {
      final w = _cfgMap(store.config['waifu']);
      parts.add('【Waifu 模式】用更亲密陪伴的语气回复。'
          '${(w['strip_punctuation'] == true) ? '少用标点。' : ''}'
          '${(w['emoticons'] == true) ? '按情绪自然插入颜文字（如 (≧ω≦)、QAQ)。' : ''}'
          '${(w['selfie'] == true) ? '用户要求照片/自拍时，用一段生动的文字描述你此刻的自拍（不出真实图片）。' : ''}'
          '${(w['appearance_desc'] ?? '').isNotEmpty ? '外观：${w['appearance_desc']}。' : ''}'
          '${(w['custom_prompt'] ?? '').isNotEmpty ? (w['custom_prompt'] as String) : ''}');
    }
    // v5 审计 P0-15：chat 模式行为约束注入——此前 chat 与 code 仅差渲染层
    //（「换皮」），LLM 侧行为完全一致。mode 经 convById 读（goal 注入同款
    // 范式，goalPrompt :685-690 见上方先例），chat 时注入纯对话行为约束；
    // code/dual/未声明不注入（严格 no-op 零回归）。
    if (convId != null && convId.isNotEmpty) {
      final conv = store.convById(convId);
      if (conv != null) {
        final m = readConversationMeta(conv)['mode'];
        if (m == 'chat') {
          parts.add('【会话模式：chat】本会话为纯聊天模式：'
              '以自然对话口吻回复，用流畅的口语化中文组织内容；'
              '非用户明确要求时不输出代码块、不调用工具、不做技术展开；'
              '回复保持轻量，与闲聊节奏一致。');
        }
      }
    }
    // 相关长期记忆注入（关键词命中，最多 5 条；memory 技能关闭时不注入）
    final mem = _skillOn('memory') ? relevantMemories(userQuery) : '';
    if (mem.isNotEmpty) {
      parts.add('【长期记忆】以下是与当前对话相关的记忆，请在合适时遵循：\n$mem');
    }
    if (search) {
      parts.add(_skillOn('web-search')
          ? '【联网搜索】已启用：回答前可参考搜索结果，并注明来源。'
          : '【联网搜索】用户请求了搜索，但搜索技能当前被禁用，请如实告知无法联网。');
    }
    // v1.4.24：本地 Skills 协议（SKILL.md + frontmatter + 渐进加载）。
    // 工作区 skills/<name>/SKILL.md 只把「名字 + 描述」索引注入 system，
    // 模型需要全文时调用 load_skill 工具按需取回，避免整段提示词包占满上下文。
    // 历史 store.skills 条目仍全文注入（升级前已开启的技能零回归）。
    // 不带任何「我是××」式角色自述，人设完全由角色卡/系统提示词控制。
    final loaded = SkillRepo.loadUserSkills(
      workspaceDir: workspaceDir,
      storeSkills: store.skills,
    );
    final fileSkills = loaded.where((s) => s.fromFile).toList();
    final index = SkillRepo.progressiveIndex(fileSkills);
    if (index.isNotEmpty) parts.add(index);
    final legacy = store.skills
        .where((s) =>
            s['enabled'] == true &&
            (s['prompt'] ?? '').toString().trim().isNotEmpty)
        .toList();
    if (legacy.isNotEmpty) {
      parts.add('【已启用技能（旧格式全文）】\n${legacy.map((s) => '«${s['name']}»'
          '${(s['desc'] ?? '').toString().isNotEmpty ? '（${s['desc']}）' : ''}\n'
          '${s['prompt']}').join('\n\n')}');
    }
    var base = parts.join('\n\n');
    // v1.4.27 P3：消费后台任务板的结束通知，注入下一轮对话。
    // 无待通知项时 renderPendingNotifications 返回空串 → 严格 no-op，
    // 历史 system 提示词逐字不变；通知只注入一次（pendingNotifications 消费型）。
    final pending = renderPendingNotifications(taskBoard.pendingNotifications());
    if (pending.isNotEmpty) base = '$base\n\n$pending';
    // v4 审计 P0（第九十批）：防起火装置——fireguard 事件兜底注入。
    // 工具循环内已实时注入（followUp system 消息）；此处兜底覆盖
    // 「无工具轮」与「生成完成后的下一轮」——内存熔断事件若发生在纯文本
    // 生成阶段（无工具调用），模型在下一轮对话仍能感知（drainNotice 消费型，
    // 与工具循环注入点互斥不重复：先到先消费）。
    final fireguardNote = fireguardQueue.drainNotice();
    if (fireguardNote.isNotEmpty) {
      base = '$base\n\n$fireguardNote';
    }
    // v1.4.26 §3-A2#23：提示词 transformer 链（config.advanced.transformers）。
    // 未配置 / 空链 → 严格 no-op，历史 system 提示词逐字不变。
    final rules = _transformerRules();
    if (rules.isEmpty) return base;
    return applyTransformers(
      base,
      rules,
      ctx: TransformContext(
        workspaceDir: workspaceBound ? workspaceDir : '',
        userName: _transformerVars()['user_name'] ?? 'user',
        charName: persona?['name']?.toString() ?? 'assistant',
        // v3 审计不完整#22（第六十七批）：RikkaHub 占位符 12 变量全集接线
        // transformers 模板链——值来自前端 clientEnv 快照 + 当前模型。
        deviceId: (clientEnv['device_id'] ?? '').toString(),
        deviceModel: (clientEnv['device_model'] ?? '').toString(),
        systemVersion: (clientEnv['system_version'] ?? '').toString(),
        locale: (clientEnv['locale'] ?? '').toString(),
        timezone: (clientEnv['timezone'] ?? '').toString(),
        batteryLevel: (clientEnv['battery_level'] ?? '').toString(),
        modelId: model ?? '',
        modelName: model ?? '',
        nickname: (clientEnv['nickname'] ?? 'user').toString(),
        vars: _transformerVars(),
      ),
    );
  }

  // ---------------- v1.4.26：高级设置读取（未配置时全部为空/放行） ----------------

  Map<String, dynamic> _advancedCfg() => _cfgMap(store.config['advanced']);

  List<Map<String, dynamic>> _advancedList(String key) {
    final a = store.config['advanced'];
    if (a is! Map || a[key] is! List) return const <Map<String, dynamic>>[];
    return (a[key] as List)
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  List<Map<String, dynamic>> _transformerRules() =>
      _advancedList('transformers');

  List<Map<String, dynamic>> _toolHooks() => _advancedList('tool_hooks');

  /// 客户端环境快照 → {{key}} 模板变量取值（值统一转字符串）。
  Map<String, String> _transformerVars() => <String, String>{
        for (final e in clientEnv.entries)
          if (e.value != null) e.key: e.value.toString(),
      };

  /// 沙箱白名单：只对「带路径参数」的工具生效；未配置 sandbox_roots 时放行。
  /// 工作区目录始终作为可信根，用户白名单为额外允许范围（并集，避免误伤）。
  bool _sandboxAllows(String name, Map<String, dynamic> args) {
    final a = store.config['advanced'];
    if (a is! Map || a['sandbox_roots'] is! List) return true;
    final roots = (a['sandbox_roots'] as List)
        .map((e) => e.toString())
        .where((s) => s.isNotEmpty)
        .toList();
    if (roots.isEmpty) return true;
    const pathKeys = <String>[
      'path', 'file', 'file_path', 'dir', 'directory',
      'source', 'destination', 'target', 'from', 'to',
    ];
    final candidates = <String>[];
    for (final k in pathKeys) {
      final v = args[k];
      if (v is String && v.isNotEmpty) candidates.add(v);
    }
    final multi = args['paths'];
    if (multi is List) {
      for (final v in multi) {
        if (v != null && v.toString().isNotEmpty) candidates.add(v.toString());
      }
    }
    if (candidates.isEmpty) return true;
    for (final p in candidates) {
      if (!isPathAllowed(workspaceDir, p, roots)) return false;
    }
    return true;
  }

/// v3 审计 §7.5（第七十三批）：工具确认门判定 + 挂起等待。
  ///
  /// 返回 null = 放行（未启用 / 未命中名单 / 会话级 allow_always 已覆盖），
  /// 调用方继续原执行链；返回非 null Map = 工具结果（拒绝/超时，如实说明，
  /// 不伪造成功），调用方直接短路返回。
  ///
  /// - 名单来源：`config.extras.tool_confirm = {enabled, tools: [...]}`
  ///   （默认 enabled:false 全关——零回归保证）。
  /// - 命中且未放行 → `confirmGate.create(...)` 登记 + 经 [onEvent] 发
  ///   `confirm_request` 事件（前端授权卡气泡），再 await REST 回传
  ///   （POST /api/chat/confirm）或超时（默认 30s，超时=拒绝）。
  /// - `allow_always` → 写入会话级记忆（convId × tool），同会话后续直接放行。
  /// - convId 取自 Zone 上下文（chat.dart 注入；无 Zone 时按空串记账，
  ///   allow_always 记忆仍生效于空会话键，不影响既有行为）。
  Future<Map<String, dynamic>?> _maybeConfirmTool(
      String name, Map<String, dynamic> args,
      void Function(Map<String, dynamic>)? onEvent) async {
    final extras = _cfgMap(store.config['extras']);
    final tc = _cfgMap(extras['tool_confirm']);
    if (tc['enabled'] != true) return null; // 默认关 → 零回归
    final tools = (tc['tools'] as List?)
            ?.map((e) => e.toString())
            .where((s) => s.isNotEmpty)
            .toSet() ??
        const <String>{};
    if (tools.isEmpty || !tools.contains(name)) return null;
    final convId = currentLlmContext()?.convId ?? '';
    if (convId.isNotEmpty && confirmGate.sessionAllows(convId, name)) {
      return null; // 会话级 allow_always 已覆盖 → 直接放行
    }
    // 登记挂起 + 发 confirm_request 事件（前端授权卡气泡）。
    final wait = confirmGate.create(ConfirmPending(
      id: confirmGate.idGen(),
      tool: name,
      args: args,
      convId: convId,
    ));
    onEvent?.call(wait.eventPayload());
    store.log('info', 'confirm_gate',
        '工具「$name」等待用户确认（conv=$convId id=${wait.pending.id}）');
    final outcome = await wait.awaitDecision();
    switch (outcome.decision) {
      case ConfirmDecision.allowAlways:
        if (convId.isNotEmpty) confirmGate.allowAlways(convId, name);
        store.log('info', 'confirm_gate',
            '用户允许工具「$name」本任务不再询问（conv=$convId）');
        return null; // 放行
      case ConfirmDecision.allow:
        store.log('info', 'confirm_gate', '用户允许执行工具「$name」');
        return null; // 放行
      case ConfirmDecision.deny:
        if (outcome.timedOut) {
          store.log('warn', 'confirm_gate',
              '工具「$name」确认超时（${confirmGate.timeout.inSeconds}s）→ 按拒绝处理');
          return <String, dynamic>{
            'success': false,
            'output': '工具「$name」确认超时'
                '（${confirmGate.timeout.inSeconds} 秒内未收到答复），已按拒绝处理，'
                '本次未执行。请向用户说明后按用户指示继续。',
          };
        }
        store.log('info', 'confirm_gate', '用户拒绝执行工具「$name」');
        return <String, dynamic>{
          'success': false,
          'output': '用户拒绝了本次「$name」工具执行。请勿重复尝试相同操作。',
        };
    }
  }

  /// 工具执行统一包装：pre Hook 改参 → 沙箱校验 → 真实执行 → 统计/任务板
  /// → post Hook 改输出。全部配置缺省时等价于直接调用 _runTool。
  /// v3 审计 §7.5（第七十三批）：开头插入工具确认门——命中
  /// config.extras.tool_confirm.tools 名单且 enabled 时挂起等待
  /// confirm_request 事件的 REST 回传（超时=拒绝，如实落库不伪造）。
  /// 默认 enabled:false → 门完全关闭，既有行为零回归。
  Future<Map<String, dynamic>> _runToolWrapped(
      String name, Map<String, dynamic> args,
      {void Function(Map<String, dynamic>)? onEvent}) async {
    // —— 确认门（§7.5）：名单命中且未被会话级 allow_always 覆盖 → 挂起 ——
    final gateResult = await _maybeConfirmTool(name, args, onEvent);
    if (gateResult != null) return gateResult;
    final hooks = _toolHooks();
    final effective = hooks.isEmpty ? args : applyPreHooks(name, args, hooks);
    if (!_sandboxAllows(name, effective)) {
      return <String, dynamic>{
        'success': false,
        'output': '工具「$name」的路径不在沙箱白名单内'
            '（设置 → 高级设置 → 工具运行时 可调整）。请勿重复尝试该路径。',
      };
    }
    final sw = Stopwatch()..start();
    final task = taskBoard.start(name);
    var r = <String, dynamic>{'success': false, 'output': ''};
    try {
      r = await _runTool(name, effective);
    } catch (e) {
      r = <String, dynamic>{'success': false, 'output': '工具执行异常：$e'};
    }
    sw.stop();
    final ok = r['success'] == true;
    toolStats.record(name, success: ok, durationMs: sw.elapsedMilliseconds);
    // v5 S-6：per-tool 计数落库（年报 tools 段数据源；内存 toolStats 之外）。
    store.addToolUsage(name, success: ok);
    taskBoard.finish(task.id, ok ? 'done' : 'failed',
        (r['output'] ?? '').toString());
    if (hooks.isEmpty) return r;
    final original = (r['output'] ?? '').toString();
    final filtered = applyPostHooks(name, original, hooks);
    if (filtered == original) return r;
    return <String, dynamic>{...r, 'output': filtered};
  }

  /// v1.4.0：工具调用提示词（随工具清单生成，模型据此选择工具）
  String _toolsPrompt() {
    final caps = <String>[];
    if (terminalReady) {
      caps.add('- terminal/execute_shell：在工作区执行 shell 命令'
          '${debugLevel == 'root' ? '（root 提权可用）' : ''}');
    } else {
      caps.add('- （终端未配置，终端类工具不可用；请提示用户先在设置中配置终端）');
    }
    if (workspaceBound) {
      caps.add('- 文件工具：read_file/write_file/edit_file/list_files/find_files/'
          'grep_search/create_file/delete_file/move_file/copy_file/make_directory/'
          'file_exists/file_info/zip_files/unzip_files（作用于绑定的工作区）');
    } else {
      caps.add('- （未绑定工作区，文件类工具不可用；请提示用户先绑定工作区）');
    }
    caps.add('- calculate：数学表达式计算');
    caps.add('- http_request：发起 HTTP 请求（GET/POST/PUT/DELETE）');
    caps.add('- 记忆：save_memory（重要信息随时落库）/ query_memory / delete_memory');
    caps.add('- 角色卡：list_character_cards / get_character_card / set_active_character_card');
    caps.add('- 会话：list_chats / get_chat_messages / create_new_chat / update_chat_title');
    caps.add('- 设备（经 App 桥接）：device_info / battery_status / clipboard_read / '
        'clipboard_write / show_toast / notify / press_key / open_app / list_installed_apps');
    caps.add('- 文档与检索：parse_document（解析 PDF/DOCX/PPTX/EPUB 附件）/ '
        'ocr_image（视觉模型转录图片文字）/ message_search（会话全文搜索）/ '
        'translate_text（翻译文本）。');
    caps.add('- 动作结束或用户要求停止时，不要滥用工具。');
    // v5 S-3：CLI 工具模式提示段（Operit buildCliModePrompt 同源文案）。
    // 模式关闭时零注入（历史行为零回归）。
    if (cliToolModeEnabled(_cfgMap(store.config['agent']))) {
      caps.insert(0, cliModePromptIntro());
    }
    return '【工具调用】你可以调用以下工具完成任务：\n${caps.join('\n')}';
  }

  /// v1.4.23：记忆检索接线到 memory_rank.dart 的纯函数
  /// （关键词加权 + 小同义词归一 + 时间衰减），取 top5。
  /// 审计 2026-11 §二.2：Skill scripts 受控执行。
/// 前置条件（全部满足才执行，任一不满足如实拒绝）：
///   1) 已通过 load_skill 加载技能（activeSkillGuard.doc != null）；
///   2) 脚本名在 SKILL.md frontmatter scripts 声明内；
///   3) 脚本是技能目录 scripts/ 下的 .sh 文件（路径穿越拒绝）；
///   4) 终端技能未被禁用（terminalReady 同口径）。
/// 执行：sh <script>（工作目录 = 技能目录，超时 20s，输出截断 8000 字）。
/// 成功时翻转 scripts_executed 状态（load_skill 端 status 同步可见）。
Future<Map<String, dynamic>> _runSkillScript(Map<String, dynamic> args) async {
  final doc = activeSkillGuard.doc;
  if (doc == null || !activeSkillGuard.isActive) {
    return <String, dynamic>{
      'success': false,
      'output': '未加载任何技能。请先 load_skill 加载声明了 scripts 的技能。',
    };
  }
  final name = (args['name'] ?? '').toString().trim();
  if (name.isEmpty) {
    return <String, dynamic>{'success': false, 'output': '缺少脚本名 name'};
  }
  // 路径安全：拒绝任何路径分隔符（只允许纯文件名）
  if (name.contains('/') || name.contains(r'\') || name.contains('..')) {
    return <String, dynamic>{
      'success': false,
      'output': '脚本名只允许纯文件名（禁止路径分隔符与 ..）',
    };
  }
  if (!name.toLowerCase().endsWith('.sh')) {
    return <String, dynamic>{
      'success': false,
      'output': '仅允许执行 .sh 脚本（当前安全边界，JS/WASM 需 QuickJS 真机）',
    };
  }
  final declared = parseSkillScripts(doc);
  if (!declared.contains(name)) {
    return <String, dynamic>{
      'success': false,
      'output': '脚本「$name」未在技能「${doc.name}」的 SKILL.md scripts 声明中，'
          '拒绝执行（声明列表：${declared.isEmpty ? '(空)' : declared.join(', ')}）',
    };
  }
  if (!terminalReady) return _needTerminal();
  final skillDir = File(doc.sourcePath).parent.path;
  final scriptPath = '$skillDir/scripts/$name';
  final f = File(scriptPath);
  if (!f.existsSync()) {
    return <String, dynamic>{
      'success': false,
      'output': '脚本文件不存在：$scriptPath',
    };
  }
  final extra = (args['args'] ?? '').toString().trim();
  try {
    final r = await Process.run(
      'sh',
      extra.isEmpty ? [scriptPath] : [scriptPath, ...extra.split(' ')],
      workingDirectory: skillDir,
    ).timeout(const Duration(seconds: 20));
    activeSkillGuard.markScriptExecuted();
    final out = '${r.stdout}${r.stderr}'.trim();
    final clipped = out.length > 8000 ? '${out.substring(0, 8000)}…（截断）' : out;
    store.log('info', 'skill_script', '执行 ${doc.name}/scripts/$name exit=${r.exitCode}');
    return <String, dynamic>{
      'success': r.exitCode == 0,
      'output': clipped.isEmpty ? '（脚本无输出，exit=${r.exitCode}）' : clipped,
      'exit': r.exitCode,
      'skill': doc.name,
      'script': name,
    };
  } on TimeoutException {
    return <String, dynamic>{
      'success': false,
      'output': '脚本执行超过 20 秒已终止',
      'exit': 124,
    };
  } catch (e) {
    return <String, dynamic>{
      'success': false,
      'output': '脚本执行异常：$e',
    };
  }
}

/// 审计 2026-11 §三.9 接线：run_workflow 工具实现。
/// 步骤执行器复用 _runTool（完整工具链可用，含 MCP 桥接与门控）；
/// 单步 max 步数 16（防失控长链）；结果整体回传（截断由 _clipResult 统一）。
Future<Map<String, dynamic>> _runWorkflow(Map<String, dynamic> args) async {
  // v1.4.34 审计 E1：workflow_id 引用持久化定义（store.workflows，
  // /api/workflows CRUD 管理）。优先于 name+steps 临时定义。
  final wfId = (args['workflow_id'] ?? '').toString().trim();
  if (wfId.isNotEmpty) {
    final stored = store.workflows
        .where((w) => (w['id'] ?? '') == wfId)
        .firstOrNull;
    if (stored == null) {
      return <String, dynamic>{
        'success': false,
        'output': '工作流不存在：$wfId（可先经 /api/workflows 保存）',
      };
    }
    final r = await runWorkflow(WorkflowDef.fromJson(stored), _runTool);
    return <String, dynamic>{
      'success': r.ok,
      'output': jsonEncode(r.toJson()),
    };
  }
  final name = (args['name'] ?? '').toString().trim();
  final rawSteps = args['steps'];
  if (name.isEmpty) {
    return <String, dynamic>{'success': false, 'output': '缺少工作流名 name'};
  }
  if (rawSteps is! List || rawSteps.isEmpty) {
    return <String, dynamic>{
      'success': false,
      'output': '缺少 steps（步骤列表，至少一步）',
    };
  }
  if (rawSteps.length > 16) {
    return <String, dynamic>{
      'success': false,
      'output': '步骤数超上限（${rawSteps.length} > 16），拒绝执行防失控',
    };
  }
  final steps = <Map<String, dynamic>>[];
  for (final s in rawSteps) {
    if (s is Map) steps.add(Map<String, dynamic>.from(s));
  }
  if (steps.length != rawSteps.length) {
    return <String, dynamic>{
      'success': false,
      'output': 'steps 含非对象项，格式错误',
    };
  }
  final onFail = (args['on_fail'] ?? 'stop').toString() == 'continue'
      ? 'continue'
      : 'stop';
  final def = WorkflowDef(
    id: 'wf_$name',
    name: name,
    steps: steps,
    onFail: onFail,
  );
  final r = await runWorkflow(def, _runTool);
  return <String, dynamic>{
    'success': r.ok,
    'output': jsonEncode(r.toJson()),
  };
}

String relevantMemories(String? query) {
    if (query == null || query.trim().isEmpty || store.memories.isEmpty) return '';
    final entries = <MemoryEntry>[
      for (final m in store.memories)
        MemoryEntry(
          content: (m['content'] ?? '').toString(),
          title: (m['title'] ?? '').toString(),
          tags: _memoryTags(m),
          timestampMs: _memoryTimeMs(m),
        ),
    ];
    final ranked = rankMemories(entries, query, topN: 5);
    return <String>[for (final r in ranked) '- ${r.entry.content}'].join('\n');
  }

  /// 记忆标签（兼容 List 字段或逗号/空格分隔字符串；缺失则空）。
  List<String> _memoryTags(Map<String, dynamic> m) {
    final t = m['tags'];
    if (t is List) return t.map((e) => e.toString()).toList();
    if (t is String && t.isNotEmpty) {
      return t.split(RegExp(r'[\s,，]+')).where((e) => e.isNotEmpty).toList();
    }
    return const <String>[];
  }

  /// 记忆时间：支持 ms 时间戳 / ISO / 'yyyy-MM-dd HH:mm' 格式字符串。
  int? _memoryTimeMs(Map<String, dynamic> m) {
    final t = m['time'] ?? m['ts'] ?? m['createdAt'] ?? m['created_at'];
    if (t is num) return t.toInt();
    if (t is String && t.isNotEmpty) {
      final iso = t.contains('T') ? t : t.replaceAll(' ', 'T');
      return DateTime.tryParse(iso)?.millisecondsSinceEpoch;
    }
    return null;
  }

  /// v3 审计不完整#8（第七十一批）：读取渲染服务配置
  /// （config.extras.render_service：provider / api_key / endpoint / free_prefix）。
  /// 未配置时返回空 Map → 付费通道不发请求，仅走免费兜底层，行为如实。
  Map<String, dynamic> _renderServiceCfg() {
    final e = store.config['extras'];
    if (e is! Map) return const <String, dynamic>{};
    final rc = e['render_service'];
    if (rc is Map<String, dynamic>) return rc;
    if (rc is Map) return Map<String, dynamic>.from(rc);
    return const <String, dynamic>{};
  }

  /// v1.4.24 / v1.4.33 P1-12：联网搜索委托 search_service.performSearch
  /// （12 家 provider，含 9 家 API 型 + 失败可见）；本层只负责技能门控、
  /// 配置读取与失败事件回传。searchExecutor 可注入仅供离线回归，默认逐字
  /// 走 performSearch。
  /// 审计 2026-11 §二.8 + bug #4：默认改走 performSearchWithFallback 降级链
  /// （未配置 fallback_providers 时链内直接转发原 performSearch，零回归）。
  Future<String> webSearch(String query,
      {void Function(Map<String, dynamic>)? onEvent}) async {
    if (!_skillOn('web-search')) {
      store.log('warn', 'search', '搜索技能已禁用，跳过联网搜索');
      return '';
    }
    final sc = _cfgMap(store.config['search']);
    final failVisible = (sc['fail_visible'] ?? true) == true;
    final maxResults =
        (int.tryParse((sc['max_results'] ?? 5).toString()) ?? 5)
            .clamp(1, 20)
            .toInt();
    // v1.4.33 P1-12：可注入执行器（离线测试用）；未注入时走 fallback 链。
    // v1.4.34 审计 O2：provider=js 时把 QuickJS 桥注入执行器（经
    // `_bridgeTool('js_eval')` → 前端 agn/quickjs.evalOneShot）。jsEval
    // 桥不可用时如实失败，绝不回落到其他 provider 伪造结果。
    // 兼容性：既有测试注入的 searchExecutor 闭包不带 jsEval/workspaceDir
    // 可选参（旧签名），因此 js 源时完全绕过 executor 直连 fallback 链，
    // 非 js 源时调用保持旧签名逐字零回归。
    final isJs =
        resolveSearchProvider(sc['provider']) == SearchProvider.js;
    final SearchOutcome outcome;
    if (isJs) {
      final jsEval = _jsEvalBridge();
      outcome = await performSearchWithFallback(
        query: query,
        searchCfg: sc,
        maxResults: maxResults,
        jsEval: jsEval,
        workspaceDir: workspaceDir,
      );
    } else {
      final executor = searchExecutor ?? performSearchWithFallback;
      outcome = await executor(
        query: query,
        searchCfg: sc,
        maxResults: maxResults,
      );
    }
    if (outcome.ok) {
      store.log('info', 'search',
          '搜索「$query」→ ${outcome.hits.length} 条结果');
      return outcome.toVisibleText();
    }
    // 失败绝不静默吞掉：记日志 + 按 search.fail_visible 把原因作为可见文本/status 回传。
    store.log('warn', 'search', '搜索失败: ${outcome.error}');
    final visible = outcome.toVisibleText();
    if (failVisible && visible.isNotEmpty) {
      onEvent?.call(<String, dynamic>{
        'type': 'status',
        'state': 'search_failed',
        'message': visible,
      });
    }
    return visible;
  }
  /// v1.4.34 审计 O2：QuickJS eval 桥——`_bridgeTool('js_eval')` → 前端
  /// agn/quickjs.evalOneShot → `{'ok': true, 'result': '...'}`。
  /// 非 js provider 时本桥不会被调用（performSearch 只在 js 分支消费）；
  /// 桥不可用（前端未连 WS）时返回 null → js 源如实报错。
  JsEval? _jsEvalBridge() {
    final zoned = Zone.current[kBridgeZoneKey];
    final b = zoned is Future<Map<String, dynamic>> Function(
            String, Map<String, dynamic>)
        ? zoned
        : bridge;
    if (b == null) return null;
    return (String code) async {
      final r = await _bridgeTool('js_eval', <String, dynamic>{'code': code});
      final ok = r['success'] == true;
      if (!ok) return null;
      final out = r['output'];
      if (out is String && out.isNotEmpty) {
        // 前端桥返回 jsonEncode({ok:true, result:'...'})，解开取 result。
        try {
          final decoded = jsonDecode(out);
          if (decoded is Map && decoded['ok'] == true) {
            return decoded['result']?.toString();
          }
        } catch (_) {}
        return out;
      }
      return null;
    };
  }
  // -----------------------------------------------------------------------
  // v3 审计报告不完整#3（第七十批）：js_eval 桥接参数透传。
  // 后端 _runTool 把模型侧 js_eval 调用经 _bridgeTool 下发前端
  // （agn/quickjs.evalOneShot）。「sandbox 参数」在 llm.dart 的
  // _runTool bridged 表分发时逐字透传（args 原样转发，无特殊处理，
  // 见 bridged 表注释）；「workspace 工作区根」在前端
  // device_tool_router._platformCall 兜底注入（quickjsWorkspaceDir
  // 静态字段）。本节方法供离线回归与前端联调注入测试使用。
  // -----------------------------------------------------------------------
  // -----------------------------------------------------------------------
  // v3 审计报告 7.2（第七十八批）：插件执行桥（公开）。
  // api_v1428._pluginInvoke 经本方法下发 QuickJS 沙箱脚本；不绕过
  // _bridgeTool 的 Zone 感知（并行流）与离线如实失败语义。
  // -----------------------------------------------------------------------
  /// js_eval 桥公开版（插件运行时 / REST 工具测试器用）：返回
  /// `_bridgeTool` 原始形态 {success, output}（output 为字符串）。
  Future<Map<String, dynamic>> bridgeToolPublic(
      String tool, Map<String, dynamic> args) {
    return _bridgeTool(tool, args);
  }

  /// js_eval 桥接参数构造器（离线测试可断言的纯函数）：
  /// sandbox='tools' 时透传 sandbox + workspace（工作区根目录）；
  /// 其他值不透传（保持 pure 零回归）。
  Map<String, dynamic> jsEvalBridgeArgsForTest(
      String code, String sandbox, {String workspace = ''}) {
    if (sandbox == 'tools') {
      return <String, dynamic>{
        'code': code,
        'sandbox': 'tools',
        if (workspace.isNotEmpty) 'workspace': workspace,
      };
    }
    return <String, dynamic>{'code': code};
  }

  /// 流式对话：优先真实 LLM，失败按 config.gateway.max_retry 换 Key 重试，
  /// 全部失败回退演示。[isCancelled] 非空且返回 true 时中断（用户点了停止）。
  /// v1.4.0：IP 限流自动检测——第一个 key 429 后，下一个 key 若在 3s 内也 429，
  /// 判定按 IP 限流，该提供商全部 Key 进入冷却不再发请求。
  Future<void> streamChat({
    required String convId,
    required String content,
    required String model,
    String? effort,
    bool search = false,
    // v5 审计 P1-2/P1-22：闪电模式——父 agent 只做编排，活全部派给
    // 子代理（buildSystem 注入「只编排不执行」指令段）。
    bool lightning = false,
    // v5 审计 P1-20：WebUI 流式开关——请求级覆盖 general.stream。
    bool? streamOverride,
    Map<String, dynamic>? persona,
    List<String> attachments = const [],
    bool Function()? isCancelled,
    required void Function(Map<String, dynamic>) onEvent,
    Future<Map<String, dynamic>> Function(String tool, Map<String, dynamic> args)?
        bridge,
    // v1.4.5：重发/重新生成标记——原 user 消息仍在会话中，跳过落库
    // （旧实现会把同一句话再落一条，表现为"重发后消息变两条"）
    bool skipUserTurn = false,
  }) async {
    this.bridge = bridge ?? this.bridge;
    // v1.4.34 审计 R5：流式 Journal——进程被杀（退出 App/系统回收/崩溃）时
    // 半成品只在内存，`appendAssistantTurn` 只在 _finish 才写 store →
    // 重进后正在生成的内容全丢（重新生成场景下旧回复已归档为分支 = 双重
    // 丢失）。此处开 journal：事件增量落 JSONL，启动时恢复为带
    // `interrupted: true` 的半成品消息（stream_journal.dart）。包装层只记录
    // 事件、透传原回调，IO 失败静默降级（保险层不反噬生成主链路）。
    // journal 在 convId 落定后 begin（见下）；此前事件直接透传。
    StreamJournal? journal;
    final origOnEvent = onEvent;
    void emitWithJournal(Map<String, dynamic> ev) {
      final j = journal;
      if (j != null) {
        switch (ev['type']) {
          case 'text_chunk':
          case 'reasoning':
          case 'tool_call':
          case 'tool_result':
            j.append(ev['type'] as String, ev);
        }
        // 终态单点收口：done / error 后流已结束（含取消落库、上游失败
        // partial 落库、_finish 成功落库三条路径，终态事件都必发）。
        // close 删 journal——进程死于此后的任何点，恢复逻辑无残留可救。
        if (ev['type'] == 'done' || ev['type'] == 'error') {
          j.close();
        }
      }
      origOnEvent(ev);
    }

    // 参数重绑定：函数体内所有 onEvent(...)（含传给 _streamFromProvider /
    // 工具循环的回调引用）自动经过记录层，零侵入既有调用点。
    onEvent = emitWithJournal;

    // v1.2.5：前端首条消息的 conversation_id 为空 → 由后端负责建会话，并
    // 在 done 事件回传真实 id。此前前端拿不到新会话 id，done 后无法重取
    // （表现为消息不刷新、工具调用卡片被"吞掉"）。
    if (convId.isEmpty) {
      convId = (store.createConversation('')['id'] ?? '') as String;
    }
    // v1.4.34 审计 L8：长文本粘贴自动转文件（阈值 agent.paste_to_file_chars，
    // 默认 0 = 关闭；>0 时 content 超阈值 → 落 workspace/paste/ 文件 + 正文替换
    // 为摘要引用 + 附件名加入 attachments，模型仍可读全文）。
    if (!skipUserTurn && content.length > 0) {
      final agent0 = _cfgMap(store.config['agent']);
      final threshold =
          ((agent0['paste_to_file_chars'] ?? 0) as num).toInt();
      if (threshold > 0 && content.length > threshold) {
        try {
          final pasteDir = Directory('$workspaceDir/paste');
          if (!pasteDir.existsSync()) pasteDir.createSync(recursive: true);
          final ts = DateTime.now().millisecondsSinceEpoch;
          final fileName = 'paste-$ts.txt';
          File('${pasteDir.path}/$fileName').writeAsStringSync(content);
          attachments = [...attachments, fileName];
          content = '[用户粘贴了 ${content.length} 字的长文本，已存为附件 '
              '$fileName（模型可通过附件读取全文）]';
          store.log('info', 'llm', '长文本粘贴转文件：$fileName'
              '（${content.length} 字超阈值 $threshold）');
        } catch (_) {
          // 转文件失败 → 原文直发（不因磁盘问题丢用户输入）
        }
      }
    }
    // v1.4.2：用户消息在请求开始即落库（幂等）；v1.4.5：重发时跳过
    if (!skipUserTurn) {
      store.appendUserTurn(convId, content, attachments: attachments);
    }
    // R5 journal 落定：convId 已解析、用户消息已落库——此后开始增量记录
    // （此前 status/done 等事件不落盘不影响恢复：恢复重建的只是半成品正文）。
    journal = StreamJournal.begin(store.dataDir, convId, model, content,
        attachments: attachments);
    if (isCancelled != null && isCancelled()) {
      onEvent({'type': 'done', 'content': '', 'cancelled': true,
        'conversation_id': convId});
      return;
    }
    // 1. 搜索上下文（真实）
    var searchCtx = '';
    if (search) {
      onEvent({'type': 'status', 'state': 'searching', 'message': '正在联网搜索…'});
      searchCtx = await webSearch(content, onEvent: onEvent);
    }
    // 2. 路由 Key + 提供商（失败换 Key 重试，次数取 config.gateway.max_retry）
    final modelInfo = store.models
        .where((m) => m['id'] == model)
        .map(_cfgMap)
        .firstOrNull;
    // v1.4.15：模型禁用真实生效（设置 → 模型设置 的开关）——
    // 目录内 on==false 的模型直接报错，不再路由（此前后端不消费 on 字段）
    if (modelInfo != null && modelInfo['on'] == false) {
      onEvent({
        'type': 'error',
        'message': '模型「$model」已被禁用。请在 设置 → 模型设置 中重新启用，'
            '或更换其他模型继续对话。',
      });
      return;
    }
    // v1.4.5：无提供商/无模型目录时不再硬编码"网关"（验收：提示文案
    // 不应显示不存在的提供商）——提供商列表为空时用空串，错误文案随之分流
    final provName = (modelInfo?['prov'] ??
            (store.providers.isNotEmpty
                ? store.providers.first['name']
                : ''))
        as String;
    final g = _cfgMap(store.config['gateway']);
    final maxRetry = ((g['max_retry'] ?? 3) as num).toInt().clamp(1, 10);
    final ipDetect = (g['ip_detect'] ?? true) == true;
    final tried = <String>{};
    Object? lastErr;
    var netAttempt = 0; // 网络类失败重试计数（不换 Key）
    DateTime? first429At; // v1.4.0：IP 限流检测锚点
    var holdWaited = 0; // v1.4.17：无可用 Key 等待秒数（状态条展示）
    var totalRetries = 0; // v1.4.19：重试总次数（状态条「已重试 x 次」）
    // v1.4.17：失败时已生成内容累积（跨 Key 轮换各轮追加，与前端显示一致），
    // 最终报错前落库——「消息生成失败 AI 已生成的内容被吞」修复
    String? failThinking;
    final failParts = <Map<String, dynamic>>[];
    // v1.4.18：统一失败落库——**所有**中断路径（上游全失败 / IP 限流判定 /
    // 等待超时等）在发 error 前都把已生成的流式内容落库，正文从 failParts
    // 的 text 块提取（旧 failText += 跨 Key 重试会重复累积 prevText）。
    void persistFailure() {
      if (failParts.isEmpty) return;
      final text = [
        for (final p in failParts)
          if ((p['kind'] ?? '') == 'text') ((p['text'] ?? '') as String),
      ].join();
      store.appendAssistantTurn(convId, text,
          thinking: (failThinking ?? '').isNotEmpty ? failThinking : null,
          usage: {
            'prompt_tokens': content.length + 18,
            'completion_tokens': text.length,
            'total_tokens': content.length + text.length + 18,
            'failed': true,
          },
          parts: failParts);
    }

    for (var attempt = 0; attempt < maxRetry; attempt++) {
      if (isCancelled != null && isCancelled()) {
        onEvent({'type': 'done', 'content': '', 'cancelled': true,
          'conversation_id': convId});
        return;
      }
      // v1.4.0：该提供商被判定按 IP 限流 → 全部 Key 同步冷却。
      // v1.4.19：不再中断报错——冷却结束自动重试、一直重试（直到成功/取消），
      // 状态条实时显示剩余秒与已重试次数（验收反馈）
      if (store.isIpLimited(provName)) {
        String ipMsg() {
          final u2 = store.ipLimitedUntil[provName] ?? 0;
          final r = store.isIpLimited(provName)
              ? ((u2 - DateTime.now().millisecondsSinceEpoch) / 1000)
                  .ceil()
                  .clamp(0, 3600)
              : 0;
          return '「$provName」IP 限流冷却中，${r}s 后自动重试'
              '（已重试 $totalRetries 次）';
        }

        onEvent({'type': 'status', 'state': 'waiting', 'message': ipMsg()});
        while (store.isIpLimited(provName)) {
          await Future<void>.delayed(const Duration(seconds: 2));
          if (isCancelled != null && isCancelled()) {
            onEvent({'type': 'done', 'content': '', 'cancelled': true,
              'conversation_id': convId});
            return;
          }
          onEvent({'type': 'status', 'state': 'waiting', 'message': ipMsg()});
        }
        attempt--; // IP 冷却重试不消耗 Key 轮换额度
        totalRetries++;
        continue;
      }
      var key = _pickKeyUntried(provName, tried);
      // v1.4.17：全部 Key 冷却中 → 按 hold 等待恢复。
      // hold 语义升级：-1=不等待直接报错；0=一直等到有 Key 恢复；N>0=最长等 N 秒。
      // 旧默认 120 且上限 600s——验收反馈要求「没有可用 Key 就一直等待+重试，
      // 不要中断，一有可用的 Key 就开始请求（可在设置里调）；网络异常再中断」。
      if (key == null) {
        final hold = ((g['hold'] ?? 0) as num).toInt();
        // 最近一次失败是网络异常（连接失败/超时）→ 不等待，直接走报错中断
        final netFail = lastErr != null && _isNetworkError(lastErr);
        if (hold >= 0 && _hasCoolingKeys() && !netFail) {
          final deadline = hold > 0
              ? DateTime.now().add(Duration(seconds: hold))
              : null; // 0 = 无 deadline（一直等）
          store.log('info', 'llm',
              '全部 Key 冷却中，等待恢复（${hold == 0 ? '一直等' : '最长 ${hold}s'}）');
          while (true) {
            onEvent({
              'type': 'status',
              'state': 'waiting',
              'message': '所有 Key 冷却中，等待恢复…'
                  '（已等待 ${holdWaited}s，已重试 $totalRetries 次）',
            });
            await Future<void>.delayed(const Duration(seconds: 2));
            holdWaited += 2;
            if (isCancelled != null && isCancelled()) {
              onEvent({'type': 'done', 'content': '', 'cancelled': true});
              return;
            }
            _recoverCooling();
            if (_pickKeyUntried(provName, tried) != null) {
              // v1.4.17：一有可用 Key → 清空已试记录，重新获得完整轮换机会
              //（旧实现恢复的 Key 若已试过会立即 break 报错，等于白等）
              // v1.4.18：等待成功后必须把 key 重新赋值——旧写法只检查不赋值，
              // 落到下方 if (key == null) break 直接报错，等待全部白等（实测）
              tried.clear();
              attempt = -1; // for 循环 ++ 后从 0 重新计数
              key = _pickKeyUntried(provName, tried);
              store.log('info', 'llm', 'Key 冷却恢复，重新开始请求');
              break;
            }
            if (deadline != null && !DateTime.now().isBefore(deadline)) break;
          }
        }
      }
      if (key == null) break;
      tried.add(key['kid'] as String);
      final prov = _providerOf(provName);
      try {
        await _streamFromProvider(
          base: (prov?['base'] ?? '') as String,
          apiKey: (key['realKey'] ?? '') as String,
          kid: (key['kid'] ?? '') as String,
          model: model,
          effort: effort,
          convId: convId,
          content: content,
          searchCtx: searchCtx,
          persona: persona,
          lightning: lightning,
          streamOverride: streamOverride,
          attachments: attachments,
          isCancelled: isCancelled,
          onEvent: onEvent,
        );
        // v1.4.2：路由成功 → 游标推进（路由游标语义）
        _routeCursor++;
        // v5 P1-10：目标续轮引擎——本轮成功后判定是否自动续轮。
        // 判据（goal.dart shouldDriveNextRound）：goal active + 未达上限 +
        // 末条消息为 assistant。流程：rounds+1 落库 → status 事件告知
        // 前端续轮开始（状态条切回 generating）→ appendUserTurn 注入续轮
        // 提示 → 递归 streamChat 驱动下一轮。cancel 优先（用户刚按停止
        // 不续轮）；递归调用防御性 catch——内层异常不外溢进本层 attempt
        // 循环（否则被 on _Cancelled 等分支捕获会对已落库内容重复落库）。
        if (isCancelled == null || !isCancelled()) {
          final goalConv = store.convById(convId);
          final goal = goalConv == null ? null : getGoal(goalConv);
          final roundsNow = goalConv == null ? 0 : goalRoundCount(goalConv);
          final maxRounds =
              goalConv == null ? maxRoundDefault : goalMaxRounds(goalConv);
          final msgs = goalConv == null
              ? const <Map<String, dynamic>>[]
              : ((goalConv['messages'] as List?) ?? const [])
                  .whereType<Map<String, dynamic>>()
                  .toList();
          if (shouldDriveNextRound(
              goal: goal, rounds: roundsNow, maxRounds: maxRounds, messages: msgs)) {
            final nextRound = roundsNow + 1;
            final prompt = goalRoundPrompt(goal, round: nextRound);
            // rounds 落库（goal_state 双镜像，_write 同款口径）
            final idx = store.conversations
                .indexWhere((c) => (c['id'] ?? '') == convId);
            if (idx >= 0) {
              store.conversations[idx] =
                  bumpGoalRounds(store.conversations[idx]);
              store.markDirty();
            }
            onEvent({
              'type': 'status',
              'state': 'generating',
              'message': '目标续轮（第 $nextRound/$maxRounds 轮）…',
            });
            store.appendUserTurn(convId, prompt);
            // 递归驱动下一轮：skipUserTurn=true（user 提示已手动落库，防止
            // appendUserTurn 幂等检查误判吞掉续轮提示）
            try {
              await streamChat(
                convId: convId,
                content: prompt,
                model: model,
                effort: effort,
                search: false,
                persona: persona,
                attachments: attachments,
                isCancelled: isCancelled,
                onEvent: onEvent,
                bridge: bridge,
                skipUserTurn: true,
              );
            } catch (e) {
              store.log('warn', 'llm', '目标续轮失败：$e');
              onEvent({'type': 'error', 'message': '目标续轮失败：$e'});
            }
          }
        }
        return;
      } on _Cancelled catch (c) {
        // v1.2.2：停止生成也要保留已生成的部分内容（落库 + 推给前端）。
        // v1.4.2：① 落库走 appendAssistantTurn（用户消息已在请求开始落库）；
        // ② done 只发一次且带 cancelled（旧实现 _finish 发 done（无 cancelled）
        // + 这里再发一个 cancelled done —— 前端提示两遍「已停止生成」）；
        // ③ 已执行的工具调用一并落库（旧实现取消丢工具卡片）。
        final partial = c.partial;
        // v1.4.18：思考中取消（正文未开始）也要落库保留思考内容——
        // 旧条件 partial 非空才落库，思考被整段吞掉（实测）
        if (partial.isNotEmpty ||
            (c.toolCalls?.isNotEmpty ?? false) ||
            (c.thinking?.isNotEmpty ?? false) ||
            (c.parts?.isNotEmpty ?? false)) {
          final u = {
            'prompt_tokens': content.length + 18,
            'completion_tokens': partial.length,
            'total_tokens': content.length + partial.length + 18,
          };
          await _finish(convId, content, partial, c.thinking, u, onEvent,
              attachments: attachments, toolCalls: c.toolCalls,
              cancelled: true, parts: c.parts, model: model,
              // v3 审计不完整#13（第六十九批）：取消路径同样记 provider。
              provider: provName);
        } else {
          // 部分内容与工具都为空：只通知取消（用户消息已落库，不再整条被吞）
          onEvent({
            'type': 'done', 'content': '', 'cancelled': true,
            'conversation_id': convId,
          });
        }
        return;
      } catch (e) {
        lastErr = e;
        // v3 报告 §7.3：401 自动刷新接线（withChatGptAuthRetry 被动重试语义
        // 的主循环版）——OAuth 虚拟 Key（kid 以 oauth: 开头）遇 401 时，
        // 先主动刷新 vault token 再原地重试一次（不消耗 Key 轮换额度）；
        // 刷新失败才走 _coolKey 冷却。明文 token 只在 vault/请求头流转，
        // 绝不进日志/事件/REST。
        final s401 = e.toString();
        if (key['kid'] is String &&
            (key['kid'] as String).startsWith('oauth:') &&
            (s401.contains('HTTP 401') || s401.contains('401'))) {
          final prov401 = (key['kid'] as String).substring(6);
          final fresh = await _refreshVaultToken(prov401);
          if (fresh == true) {
            totalRetries++;
            attempt--; // 刷新成功重试不消耗 Key 轮换额度
            onEvent({
              'type': 'status',
              'state': 'retrying',
              'message': 'OAuth token 已刷新，重试中（已重试 $totalRetries 次）',
            });
            continue;
          }
        }
        // v1.4.17：失败异常携带的已生成内容累积（各轮追加，与前端显示一致）
        if (e is _UpstreamError) {
          if (e.thinking != null && e.thinking!.isNotEmpty) {
            failThinking = (failThinking ?? '') + e.thinking!;
          }
          failParts.addAll(e.parts);
        }
        store.log('warn', 'llm',
            '上游调用失败（$model@$provName key=${key['kid']}，第 ${attempt + 1}/$maxRetry 次）: $e');
        // v1.4.0：IP 限流检测——本 key 429 记锚点，下一个 key 3s 内也 429 →
        // 判定按 IP 限制（单 key 限流换 key 就能绕开；换 key 还 429 说明是 IP）
        final s = e.toString();
        if (ipDetect && (s.contains('HTTP 429') || s.contains('429'))) {
          final now = DateTime.now();
          if (first429At != null &&
              now.difference(first429At).inSeconds <= 3) {
            final cd = ((g['cooldown'] ?? 30) as num).toInt().clamp(1, 3600);
            store.markIpLimited(provName, cd);
            // v1.4.19：不再中断报错——标记 IP 冷却后 continue，循环开头
            // isIpLimited 分支会等待冷却结束并自动重试（一直重试直到成功/取消）
            totalRetries++;
            attempt--; // IP 限流重试不消耗 Key 轮换额度
            onEvent({
              'type': 'status',
              'state': 'retrying',
              'message': '「$provName」按 IP 限流（3s 内两个 Key 先后 rpm），'
                  '全部 Key 冷却 ${cd}s 后自动重试（已重试 $totalRetries 次）',
            });
            continue;
          }
          first429At ??= now;
        }
        // v1.2.1：网络类失败（连接/超时/5xx）先原地重试，红色「重试中[i/5]」
        if (_isNetworkError(e) && netAttempt < _maxNetRetry) {
          netAttempt++;
          totalRetries++;
          onEvent({
            'type': 'status',
            'state': 'retrying',
            'message': '重试中[$netAttempt/$_maxNetRetry]（已重试 $totalRetries 次）',
            'retry': {'i': netAttempt, 'total': _maxNetRetry, 'kind': 'net'},
          });
          await Future<void>.delayed(const Duration(milliseconds: 600));
          attempt--; // 网络重试不消耗 Key 轮换额度
          continue;
        }
        // v1.4.2：冷却分类——从错误文本解析状态码与 Retry-After
        final es = e.toString();
        final scm = RegExp(r'HTTP (\d{3})').firstMatch(es);
        final ra = RegExp(r'[Rr]etry-[Aa]fter["\s:]+(\d+)').firstMatch(es)?.group(1);
        _coolKey(key, '上游失败: $e',
            statusCode: scm != null ? int.parse(scm.group(1)!) : null,
            retryAfter: ra);
        // v1.4.2：换 Key 轮换统计（客户端无感的上游失败，按提供商计数）
        store.addRotation(provName);
        // v1.2.1：把重试进度推给前端（Key 冷却轮换 = 黄色「重试中…[i/n]」）
        if (attempt + 1 < maxRetry) {
          totalRetries++;
          onEvent({
            'type': 'status',
            'state': 'retrying',
            'message': '重试中…[${attempt + 1}/$maxRetry]'
                '（已试 ${tried.length}/${_keyCount(provName)} 个 Key，'
                '已重试 $totalRetries 次）',
            'retry': {
              'i': attempt + 1,
              'total': maxRetry,
              'kind': 'key',
              'tried': tried.length,
              'keys': _keyCount(provName),
            },
          });
        }
      }
    }
    if (lastErr != null) {
      // 上游全部失败（含 Key 冷却耗尽）→ 明确报错，不再回退演示流。
      // 诚实失败优于假回复：用户需要知道上游不可用，而不是收到编造的回答。
      // v1.4.8：Key 数按**实际尝试过的不同 Key** 统计（旧文案用 maxRetry——
      // 只配 1 个 Key 也提示"3 个 Key"，验收反馈）。
      store.log('warn', 'llm', '上游调用失败 → 返回错误（不回退演示流）');
      final keyPart = tried.length <= 1 ? '' : '（已尝试 ${tried.length} 个 Key）';
      // v1.4.17：失败前已生成的流式内容先落库——修复「消息生成失败时
      // AI 已生成的内容被吞掉」（多次验收反馈）。前端收到 error 后整会话
      // 重取，落库的 partial 消息随之固化显示，红框错误提示附在其后。
      // v1.4.18：统一走 persistFailure（正文从 failParts 提取，不再用
      // 跨 Key 重复累积的 failText）；等待超时等 lastErr==null 的中断
      // 路径也各有落库。
      persistFailure();
      onEvent({
        'type': 'error',
        'message': '上游调用失败$keyPart：$lastErr\n'
            '${failParts.isNotEmpty ? '已保留 AI 已生成的内容；' : ''}'
            '请检查 API Key 与提供商 base 地址，或稍后重试。',
      });
      return;
    }

    // 无任何可用 Key → 明确报错
    // v1.4.5：没有任何提供商时不显示提供商名（验收：此时不该出现
    // "网关"及「」符号）
    onEvent({
      'type': 'error',
      'message': provName.isEmpty
          ? '未配置可用 Key：请先到「API Key」页添加提供商与 Key 后再对话。'
          : '未配置可用 Key：请到「API Key」页为提供商「$provName」添加 Key 后再对话。',
    });
  }

  /// 是否存在冷却中的 Key
  bool _hasCoolingKeys() =>
      store.keys.any((k) => k['status'] == 'cooling');

  /// 选一个未尝试过的可用 Key
  Map<String, dynamic>? _pickKeyUntried(String prov, Set<String> tried) {
    final k = _pickKey(prov);
    if (k == null) return null;
    if (tried.contains(k['kid'] as String)) {
      // 换下一个可用 Key（按使用次数轮换）
      _recoverCooling();
      final pool = store.keys
          .where((e) =>
              e['status'] == 'available' &&
              !tried.contains(e['kid'] as String))
          .toList()
        ..sort((a, b) => (a['req'] as int).compareTo(b['req'] as int));
      if (pool.isEmpty) return null;
      final next = pool.first;
      next['req'] = (next['req'] as int) + 1;
      store.markDirty();
      return next;
    }
    return k;
  }

  Future<void> _streamFromProvider({
    required String base,
    required String apiKey,
    required String kid,
    required String model,
    required String? effort,
    required String convId,
    required String content,
    required String searchCtx,
    required Map<String, dynamic>? persona,
    // v5 审计 P1-2/P1-22：闪电模式（buildSystem 注入编排指令段）
    bool lightning = false,
    // v5 审计 P1-20：WebUI 流式开关——请求级覆盖 general.stream。
    bool? streamOverride,
    List<String> attachments = const [],
    bool Function()? isCancelled,
    required void Function(Map<String, dynamic>) onEvent,
    // 工具调用第二轮：上游要求的 follow-up 消息（assistant tool_calls + tool 结果）
    List<Map<String, dynamic>>? followUpMessages,
    List<Map<String, dynamic>>? toolCallsSoFar,
    int round = 0,
    // v1.4.2：前轮已生成的文本（取消时 partial 需跨轮累积）
    String prevText = '',
    // v1.4.12：有序内容块（thinking/text/tool 按时间序），跨轮累积、
    // 落库与 done 事件携带——前端按序渲染，多个思考/工具块不再互相覆盖
    List<Map<String, dynamic>>? partsSoFar,
  }) async {
    final parts = partsSoFar ?? <Map<String, dynamic>>[];
    onEvent({'type': 'status', 'state': 'generating', 'message': '正在生成回复...'});
    final t0 = DateTime.now(); // 首 token 计时起点
    int? ttftMs;
    final agent = _cfgMap(store.config['agent']);
    final modelInfo = store.models
        .where((m) => m['id'] == model)
        .map(_cfgMap)
        .firstOrNull;
    // 工具调用开关：agent.tools_enabled（默认开；上游不支持时自动降级为普通对话）
    // v1.4.23：最大工具轮数由 agent.tool_rounds 配置（缺省 4）。
    final maxToolRounds =
        ((agent['tool_rounds'] ?? defaultToolRounds) as num).toInt().clamp(1, 20);
    final toolsEnabled =
        (agent['tools_enabled'] ?? true) == true && round < maxToolRounds;
    // v1.4.34 审计 J1：预取 user_input_prompt 作用域正则（无则空表，
    // 下方替换严格 no-op，历史行为零回归）。
    final userInputRules = _outputRegexRules()
        .where((r) => (r['placement'] ?? 'ai_output').toString() ==
            'user_input_prompt')
        .toList();
    // 组消息：system + 历史（按预算裁剪）+ 本条（含搜索结果）
    // v1.4.0：上下文预算每模型自配（models[].ctx，不给全局选项）；
    // v4 第 103 批：双引擎分档——软压缩（LLM 智能摘要，默认 50%）+
    // 硬压缩（既有截断式，默认 80%）；两档均受 auto_compress.enabled 控制。
    final sfCfg = resolveSoftCompressConfig(agent);
    final compress = sfCfg.enabled;
    final modelCtx = ((modelInfo?['ctx'] ?? 32768) as num).toInt();
    // 硬压缩预算仍按既有 threshold_pct 计算（截断逻辑不变）。
    final maxCtx = compress
        ? (modelCtx * sfCfg.hardRatio).toInt()
        : 1 << 40;
    final imgTurns = ((agent['image_history_turns'] ?? 5) as num).toInt();
    final medTurns = ((agent['media_history_turns'] ?? 3) as num).toInt();
    // v1.4.23：真 token 估算 + 摘要压缩（超长历史不再 break 丢弃更早历史）。
    final estimator = estimatorFor((agent['ctx_estimator'] ?? 'auto').toString());
    final history = <Map<String, dynamic>>[];
    final conv = store.convById(convId);
    if ((conv?['messages'] as List?) != null) {
      final allChrono = (conv!['messages'] as List)
          .cast<Map<String, dynamic>>()
          .toList();
      // ── 双档判定（只在压缩开关打开时评估）──
      // 用「不含已有摘要消息」的真实对话部分估算 token，避免摘要自身
      // 反复抬高比例造成自激。
      final split = splitHistoryForSoftCompress(allChrono,
          keepRecentTurns: sfCfg.keepRecentTurns);
      final convoOnly = <Map<String, dynamic>>[
        ...split.older,
        ...split.recent,
      ];
      final histTokens = estimateHistoryTokens(convoOnly, estimate: estimator);
      final tier = compressionTierFor(
        historyTokens: histTokens,
        modelCtx: modelCtx,
        enabled: compress,
        softPct: sfCfg.softPct,
        hardPct: sfCfg.hardPct,
      );
      var softSummary = split.previousSummary;
      if (tier == CompressionTier.soft || tier == CompressionTier.hard) {
        // 软压缩档：先试 LLM 智能摘要（失败不阻塞，降级硬压缩）；
        // 硬压缩档：保持既有截断式硬压缩（截断逻辑一行未改）。
        if (tier == CompressionTier.soft) {
          final ok = await _runSoftCompress(
              convId, convoOnly, sfCfg, agent, onEvent);
          if (ok) {
            softSummary = store.latestSummaryMessage(convId);
          }
        } else if (split.hasOlder) {
          // 硬压缩档也尝试一次摘要（有更早历史且尚未有摘要时），
          // 成功则后续轮次可继续复用；失败仍旧走下面既有截断逻辑。
          if (softSummary == null) {
            final ok = await _runSoftCompress(
                convId, split.older, sfCfg, agent, onEvent);
            if (ok) softSummary = store.latestSummaryMessage(convId);
          }
        }
        store.log('info', 'compress',
            '压缩档位=${tier.name}（历史 ${histTokens}t / 上下文 ${modelCtx}t，'
            '软 ${sfCfg.softPct.toStringAsFixed(0)}% / 硬 ${sfCfg.hardPct.toStringAsFixed(0)}%）');
      }
      // 硬压缩：既有逻辑照旧（软压缩失败时它就是降级方案）。
      final comp = compressHistoryMessages(
          tier == CompressionTier.none ? allChrono : convoOnly,
          maxTokens: maxCtx, estimate: estimator);
      // 图片/媒体附件按轮数过滤（从最新往前数第 N 轮），仅作用于保留原文的消息。
      final recentMsgs = <Map<String, dynamic>>[];
      var turn = 0;
      for (var i = comp.recent.length - 1; i >= 0; i--) {
        final m = comp.recent[i];
        final c = (m['content'] ?? '') as String;
        if (m['role'] == 'user') {
          turn++;
          final stored = ((m['attachments'] as List?) ?? const [])
              .map((e) => e.toString())
              .where((name) =>
                  File('$workspaceDir/uploads/$name').existsSync())
              .toList();
          final keep = stored.where((name) {
            final ext = name.split('.').last.toLowerCase();
            final isImg = ['png', 'jpg', 'jpeg', 'webp', 'gif'].contains(ext);
            return turn <= (isImg ? imgTurns : medTurns);
          }).toList();
          recentMsgs.insert(0, {
            'role': 'user',
            'content': c,
            if (keep.isNotEmpty) 'attachments': keep,
          });
        } else {
          recentMsgs.insert(0, {'role': m['role'], 'content': c});
        }
      }
      // 软压缩摘要（LLM 四段摘要，落库 type='summary'）优先；没有时
      // 回落到既有截断摘要（comp.summary）。两者互斥，不会重复注入。
      final injectedSummary = softSummary != null
          ? '$kSoftCompressSummaryHeader\n'
              '${(softSummary['content'] ?? '').toString()}'
          : (comp.hasSummary ? comp.summary : '');
      history.addAll(<Map<String, dynamic>>[
        if (injectedSummary.isNotEmpty)
          {'role': 'system', 'content': injectedSummary},
        ...recentMsgs,
      ]);
    }
    // v1.4.34 审计 J1：user_input_prompt 作用域的正则规则——用户输入发给模型前
    // 替换（仅影响请求，不改落库原文与历史，语义对齐 SillyTavern RegexScript）。
    if (userInputRules.isNotEmpty) {
      content = _applyOutputFilters(content, userInputRules,
          placement: 'user_input_prompt');
    }
    // v1.4.34 审计 N2：世界书 chat_top / chat_bottom / at_depth 三档注入。
    // 语义对齐 SillyTavern：以 [历史消息 + 当前用户输入] 为 chat 基准序列——
    //   chat_top  → chat 序列头（摘要与历史之前）；
    //   chat_bottom → chat 序列尾（当前输入之后、followUp 之前）；
    //   at_depth d → 从 chat 末尾数第 d 条消息之后（d=0 即最末端），
    //     role 可配 user/assistant/system（默认 system）；超界夹逼到头。
    // 未命中任何分档条目时 msgs 结构与旧版逐字一致（零回归）。
    final sysPrompt =
        buildSystem(persona: persona, userQuery: content, model: model, convId: convId, lightning: lightning);
    final lb = _pendingLorebookSystem;
    _pendingLorebookSystem = null; // 单次消费，防跨请求泄漏
    final chat = <Map<String, dynamic>>[
      ...history.map((h) => h['attachments'] == null
          ? {'role': h['role'], 'content': h['content']}
          : {
              'role': h['role'],
              'content': _userContent(h['content'] as String, '',
                  (h['attachments'] as List).map((e) => e.toString()).toList(),
                  modelInfo: modelInfo)
            }),
      {'role': 'user', 'content': _userContent(content, searchCtx, attachments, modelInfo: modelInfo)},
];
    // at_depth：插入点索引 = chat.length - depth（同点按条目序排列）。
    final depthMap = <int, List<Map<String, dynamic>>>{};
    for (final d in (lb?.atDepth ?? const <Map<String, dynamic>>[])) {
      final idx = chat.length - ((d['depth'] as num?) ?? 0).toInt();
      depthMap
          .putIfAbsent(idx < 0 ? 0 : idx, () => <Map<String, dynamic>>[])
          .add({
        'role': (d['role'] ?? 'system').toString(),
        'content': (d['content'] ?? '').toString(),
      });
    }
    final chatOut = <Map<String, dynamic>>[];
    for (var i = 0; i <= chat.length; i++) {
      if (depthMap.containsKey(i)) chatOut.addAll(depthMap[i]!);
      if (i < chat.length) chatOut.add(chat[i]);
    }
    final msgs = <Map<String, dynamic>>[
      if (sysPrompt.isNotEmpty) {'role': 'system', 'content': sysPrompt},
      ...(lb?.chatTop ?? const <String>[])
          .map((c) => {'role': 'system', 'content': c}),
      ...chatOut,
      ...(lb?.chatBottom ?? const <String>[])
          .map((c) => {'role': 'system', 'content': c}),
      ...?followUpMessages,
    ];

    // 流式开关：general.stream（设置页「流式输出」）真实控制请求模式；
    // v5 审计 P1-20：WebUI 参数页 streamToggle 请求级覆盖优先。
    final g = _cfgMap(store.config['general']);
    final streamEnabled = streamOverride ?? (g['stream'] != false);
    // v1.4.25 §6 P1④：Provider 抽象层——按 provider 配置选择原生上游协议
    // （OpenAI Chat / Responses / Anthropic Messages / Google Gemini），
    // 自定义 HTTP 头与请求体覆盖一并透传。OpenAI 特有参数只在该协议下注入。
    final provName = (modelInfo?['prov'] ??
            (store.providers.isNotEmpty
                ? store.providers.first['name']
                : ''))
        .toString();
    final prov = _providerOf(provName);
    final protocol = resolveProtocol(prov?['protocol']);
    final Map<String, String>? customHeaders = prov?['headers'] is Map
        ? (prov!['headers'] as Map)
            .map((k, v) => MapEntry(k.toString(), v.toString()))
        : null;
    final Map<String, dynamic>? userOverrides = prov?['body_overrides'] is Map
        ? Map<String, dynamic>.from(prov!['body_overrides'] as Map)
        : null;
    final builtinOverrides = <String, dynamic>{
      if (protocol == UpstreamProtocol.openaiChat) ...{
        'top_p': agent['top_p'] ?? 0.9,
        // v3 报告 7.4（第七十二批）：思考档位——模型级 thinking_level 优先，
        // 会话 effort（用户当轮切换）其次；均为 off 时不发送（既有行为）。
        // 读取走 model_config 纯函数（旧数据无字段 → 'off'，零破坏）。
        // v5 审计 P2-34：effort 归一收敛到 effectiveEffort（见下方
        // protocolOptions），openaiChat 继续走 builtinOverrides 既有键位。
        if (effort != null && effort != 'off')
          'reasoning_effort': effort
        else if (modelThinkingLevel(modelInfo) != 'off')
          'reasoning_effort': modelThinkingLevel(modelInfo),
        if (streamEnabled)
          'stream_options': <String, dynamic>{'include_usage': true},
      },
      // v1.4.34 审计 M6：厂商内置工具开关——见下方 buildUpstreamRequest
      // 的 serverTools / serverToolOptions 参数（不走 bodyOverrides：
      // List 类型 override 会整体覆盖 function tools，必须追加）。
    };
    // v5 审计 P2-34：effort 多协议映射——此前仅 openaiChat 注入
    // reasoning_effort，Responses / Anthropic / Gemini 三协议下切档位
    // 完全无效（假开关）。现在档位统一经 effortProtocolOptions 映射到
    // 各协议官方推理键，经 protocolOptions 传入 buildUpstreamRequest：
    //   Responses → reasoning.effort
    //   Anthropic → thinking {type:'enabled', budget_tokens:N}
    //   Gemini    → generationConfig.thinkingConfig.thinkingBudget
    // openaiChat 保持既有 reasoning_effort 路径（避免双写）。
    final effectiveEffort = (effort != null && effort != 'off')
        ? effort
        : modelThinkingLevel(modelInfo);
    final effortOpts = effortProtocolOptions(
      protocol: protocol,
      effort: effectiveEffort == 'off' ? null : effectiveEffort,
    );
    final spec = buildUpstreamRequest(
      protocol: protocol,
      base: base,
      apiKey: await _effectiveApiKey(provName, apiKey),
      model: model,
      messages: msgs,
      stream: streamEnabled,
      temperature: ((agent['temperature'] ?? 0.7) as num).toDouble(),
      maxTokens: (() {
        // v3 报告 7.4（第七十二批）：模型级 max_output 优先于全局
        // agent.max_tokens（旧模型无字段 → 全局值，行为零变化）。
        final mo = modelInfo?['max_output'];
        if (mo is num && mo.toInt() >= 1) return mo.toInt();
        return ((agent['max_tokens'] ?? 8192) as num).toInt();
      })(),
      tools: toolsEnabled ? _toolSchemas() : null,
      // v1.4.34 审计 M6：厂商内置工具——server-side 声明追加（不覆盖
      // function tools）+ request 级选项键。未配置 → 空，零回归。
      serverTools: _serverToolDeclarations(prov),
      serverToolOptions: _serverToolOptions(prov),
      customHeaders: customHeaders,
      // v5 审计 P2-34：effort 档位多协议映射（见上方 effortProtocolOptions）。
      protocolOptions: effortOpts.isEmpty ? null : effortOpts,
      bodyOverrides: <String, dynamic>{
        ...builtinOverrides,
        ...?userOverrides,
      },
    );
    final req = await _http.openUrl(spec.method, spec.uri);
    spec.headers.forEach((k, v) => req.headers.set(k, v));
    req.add(utf8.encode(spec.body));
    final res = await req.close().timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      final err = await res.transform(utf8.decoder).join();
      // v1.4.0：错误消息保留完整上游响应（截断到 800 字，够定位问题）
      // v1.4.17：携带前轮已生成内容（多轮工具场景 round>0 时 prevText 非空）
      throw _UpstreamError('HTTP ${res.statusCode}: '
          '${err.length > 800 ? '${err.substring(0, 800)}…' : err}',
          partial: prevText, parts: parts);
    }

    if (!streamEnabled) {
      // 非流式：一次性读完整响应体，拆出 reasoning/content/usage 后按同一事件协议推送
      final raw = await res.transform(utf8.decoder).join();
      if (isCancelled != null && isCancelled()) {
        throw const _Cancelled();
      }
      final j = jsonDecode(raw) as Map<String, dynamic>;
      // v1.4.25：四种上游协议统一解码（content / reasoning / usage）
      final decoded = decodeNonStreamResponse(protocol, j);
      final rc = (decoded['reasoning'] ?? '') as String;
      if (rc.isNotEmpty) {
        ttftMs ??= DateTime.now().difference(t0).inMilliseconds;
        onEvent({'type': 'reasoning', 'content': rc});
      }
      final c = (decoded['content'] ?? '') as String;
      if (c.isNotEmpty) {
        ttftMs ??= DateTime.now().difference(t0).inMilliseconds;
        onEvent({'type': 'text_chunk', 'content': c});
      }
      if (c.isEmpty) {
        throw _UpstreamError('上游返回空内容', partial: prevText, parts: parts);
      }
      final rawUsage = decoded['usage'];
      // 审计 2026-11 bug #1：非流式同样摄入即归一化（同流式路径）。
      final u = normalizeUsage(
        rawUsage is Map ? Map<String, dynamic>.from(rawUsage) : null,
        promptText: content,
        completionText: c,
      );
      // v1.4.9：非流式同样注入计时（用时/首 token/速度）
      final durMs = DateTime.now().difference(t0).inMilliseconds;
      u['duration_ms'] = durMs < 1 ? 1 : durMs;
      if (ttftMs != null && ttftMs > 0) {
        u['time_to_first_token_ms'] = ttftMs;
      }
      final compTokens = ((u['completion_tokens'] ?? c.length) as num).toInt();
      if (compTokens > 0 && durMs > 0) {
        u['tokens_per_second'] =
            (compTokens * 1000 / durMs * 10).roundToDouble() / 10;
      }
      await _finish(convId, content, c, rc.isNotEmpty ? rc : null, u,
          onEvent,
          attachments: attachments, thinkingMs: ttftMs,
          // v1.4.12：非流式无时序细节，正文单块
          parts: [
            {'kind': 'text', 'text': c}
          ],
          model: model,
          // v3 审计不完整#13（第六十九批）：透传 provider 供逐次用量记录。
          provider: provName);
      final k0 = store.keys.where((k) => k['kid'] == kid).firstOrNull;
      if (k0 != null) {
        k0['lastErr'] = '';
        if (k0['status'] == 'cooling') {
          k0['status'] = 'available';
          k0['cdUntil'] = null;
        }
        // v1.4.2：非流式成功同样记分
        _noteKeyOk(kid, ttftMs);
        store.markDirty();
      }
      return;
    }

    // SSE 解析 → 事件
    final thinkingBuf = StringBuffer();
    final replyBuf = StringBuffer();
    // v1.4.13：每个思考块独立计时（用户要求「已思考 x 秒」逐块显示，
    // 而不是整轮共用 thinkingMs）。思考被正文/工具打断时结算该块用时，
    // 写入 parts 的 'ms' 字段随 done 落库，历史消息也能逐块显示时长。
    DateTime? thinkingBlockStart;
    void closeThinking() {
      final s = thinkingBlockStart;
      if (s == null) return;
      thinkingBlockStart = null;
      final ms = DateTime.now().difference(s).inMilliseconds;
      for (var k = parts.length - 1; k >= 0; k--) {
        if (parts[k]['kind'] == 'thinking') {
          parts[k]['ms'] = ms < 1 ? 1 : ms;
          break;
        }
      }
    }
    // tool_calls 增量累积：index → {id, name, arguments}
    final toolBuf = <int, Map<String, dynamic>>{};
    Map<String, dynamic>? usage;
    // v5 审计 P2-25：本轮 outcome（'done' / 'max_tokens' / 'interrupted'）。
    // 声明在 try 外——SSE 循环里捕捉，try-catch 结束后结算时引用。
    var finishReason = 'done';
    // v1.4.0：取消轮询——上游长时间不吐 token 时也能在 400ms 内响应停止
    // （此前 await for 阻塞在等待下一行，停止后要等上游下一个 chunk 才生效）
    Timer? cancelWatch;
    if (isCancelled != null) {
      cancelWatch = Timer.periodic(const Duration(milliseconds: 400), (t) {
        if (isCancelled()) {
          t.cancel();
          try {
            res.detachSocket().then((s) => s.destroy());
          } catch (_) {}
        }
      });
    }
    try {
      // v1.4.8：是否收到正常结束标记——上游"语速过快"时可能中途断流
      // （EOF 但没有 [DONE]），旧实现把半截内容当正常完成落库（表现为
      // 回复静默截断）。现在补上"上游连接提前结束"的标注。
      var sawDone = false;
      await for (final line in adaptSseLines(
          res.transform(utf8.decoder).transform(const LineSplitter()),
          protocol)) {
        if (isCancelled != null && isCancelled()) break;
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data == '[DONE]') {
        sawDone = true;
        break;
      }
      try {
        final j = jsonDecode(data) as Map<String, dynamic>;
        // 审计 2026-11 bug #1：摄入即归一化（原样 Map.from 会让 Anthropic 风格
        // input/output_tokens、字符串/null 字段一路漏到 _finish 的 `as int` 崩溃）。
        if (j['usage'] != null) {
          usage = normalizeUsage(
            j['usage'] is Map ? Map<String, dynamic>.from(j['usage']) : null,
            promptText: content,
            completionText: replyBuf.toString(),
          );
        }
        final choices = (j['choices'] as List?) ?? const [];
        // v5 审计 P2-25：捕捉 finish_reason='length'（max-tokens 截断）——
        // OpenAI 系协议在流式 chunk 里带 finish_reason；截断与正常完成此前
        // 同走 done，用户不知道「完成」其实是「被截断」。
        final fr = choices.isNotEmpty && choices.first is Map
            ? (choices.first as Map)['finish_reason']
            : null;
        if (fr is String && fr == 'length') {
          finishReason = 'length';
        }
        if (choices.isEmpty) continue;
        final delta = _cfgMap(choices.first['delta']);
        final rc = delta['reasoning_content'];
        if (rc is String && rc.isNotEmpty) {
          thinkingBlockStart ??= DateTime.now();
          thinkingBuf.write(rc);
          _partsAppend(parts, 'thinking', rc);
          ttftMs ??= DateTime.now().difference(t0).inMilliseconds;
          onEvent({'type': 'reasoning', 'content': rc});
        }
        final c = delta['content'];
        if (c is String && c.isNotEmpty) {
          closeThinking(); // 思考段结束 → 定格该块用时
          replyBuf.write(c);
          _partsAppend(parts, 'text', c);
          ttftMs ??= DateTime.now().difference(t0).inMilliseconds;
          onEvent({'type': 'text_chunk', 'content': c});
        }
        // v1.2.0：工具调用增量（OpenAI delta.tool_calls）
        final tcs = delta['tool_calls'];
        if (tcs is List) {
          for (final tc in tcs) {
            if (tc is! Map) continue;
            final idx = (tc['index'] as num?)?.toInt() ?? 0;
            final e = toolBuf.putIfAbsent(
                idx, () => {'id': '', 'name': '', 'arguments': ''});
            if (tc['id'] != null) e['id'] = tc['id'].toString();
            final fn = tc['function'];
            if (fn is Map) {
              if (fn['name'] != null) e['name'] = fn['name'].toString();
              final args = fn['arguments'];
              if (args != null) {
                e['arguments'] = (e['arguments'] as String) + args.toString();
              }
            }
          }
        }
      } catch (e) {
        // v1.4.8：单行解析失败不再静默——记日志（截断问题可归因），
        // 其余 chunk 照常处理
        store.log('warn', 'llm',
            'SSE 单行解析失败已跳过（长度 ${data.length}）: $e');
      }
      }
      closeThinking(); // 结算末段思考（整轮只有思考 / 末尾仍是思考时）
      // v1.4.8：上游断流（EOF 未收到 [DONE]）——已生成内容照常落库保留，
      // 但明确标注"内容可能不完整"，不再假装正常完成
      if (!sawDone) {
        store.log('warn', 'llm', '上游 SSE 连接提前结束（未收到 [DONE]）');
        // v5 审计 P2-25：断流 → outcome='interrupted'（done 事件带三态，
        // 前端据此在通知/气泡文案里区分「完成」与「截断/中断」）。
        finishReason = 'interrupted';
        if (replyBuf.isNotEmpty) {
          const note = '\n\n> ⚠️ 上游连接提前结束，以上内容可能不完整。';
          replyBuf.write(note);
          _partsAppend(parts, 'text', note);
        }
      }
    } catch (e) {
      // 取消轮询 detachSocket 会令 SSE 流报错断开——这是预期路径；
      // 非取消状态下的真网络错误带 partial 上抛（换 Key 重试；
      // 最终失败时已生成内容随 _UpstreamError 落库保留——v1.4.17）
      if (isCancelled == null || !isCancelled()) {
        throw _UpstreamError(
            e is _UpstreamError ? e.message : e.toString(),
            partial: '$prevText${replyBuf.toString()}',
            thinking: thinkingBuf.isEmpty ? null : thinkingBuf.toString(),
            parts: parts);
      }
    } finally {
      cancelWatch?.cancel();
    }
    // v1.4.0：循环结束后若已取消（或取消轮询中断了流），带 partial 走取消路径
    if (isCancelled != null && isCancelled()) {
      throw _Cancelled(
        // v1.4.2：partial 跨轮累积（prevText=前轮已生成文本），否则多轮工具
        // 调用场景取消时前端显示的内容会被重取覆盖变少（实测"内容被吞"）
        partial: '$prevText${replyBuf.toString()}',
        thinking: thinkingBuf.isEmpty ? null : thinkingBuf.toString(),
        toolCalls: (toolCallsSoFar == null || toolCallsSoFar.isEmpty)
            ? null
            : toolCallsSoFar,
        parts: parts,
      );
    }

    // —— 工具调用（v1.4.23：并行执行 + 结果按原顺序回填），再取最终回答 ——
    if (toolBuf.isNotEmpty && (isCancelled == null || !isCancelled())) {
      final calls = toolBuf.entries.toList()
        ..sort((a, b) => a.key.compareTo(b.key));
      // 先按原顺序组装调用元数据（at 沿用跨轮累计口径）。
      final at = prevText.length + replyBuf.length;
      final metas = <Map<String, dynamic>>[
        for (final e in calls)
          <String, dynamic>{
            'id': e.value['id'],
            'name': (e.value['name'] ?? '') as String,
            'arguments': _parseArgs((e.value['arguments'] ?? '') as String),
            'at': at,
          },
      ];
      // 同一轮多个 tool_call 用 Future.wait 并行执行，结果按原顺序收集。
      final results = await runToolsInOrder<Map<String, dynamic>,
          Map<String, dynamic>>(
        metas,
        // v1.4.26：统一包装层（pre/post Hook、沙箱白名单、统计、后台任务板）。
        // 未配置 advanced 时 _runToolWrapped 等价于直接 _runTool，零回归。
        // v3 审计 §7.5（第七十三批）：onEvent 透传——确认门挂起时发
        // confirm_request 事件（前端授权卡气泡）。
        (m) => _runToolWrapped(
            m['name'] as String,
            (m['arguments'] as Map).cast<String, dynamic>(),
            onEvent: onEvent),
      );
      // 纯函数编排：先依序 emit 全部 tool_call，再依序 emit 全部 tool_result，
      // parts 有序块结构与 tool_call→tool_result 事件顺序保持不变。
      final plan = planParallelToolRound(metas, results);
      for (final ev in plan.events) {
        onEvent(ev);
      }
      parts.addAll(plan.parts);
      final executed = plan.executed;
      final followUp = <Map<String, dynamic>>[
        {
          'role': 'assistant',
          'content': replyBuf.isEmpty ? null : replyBuf.toString(),
          'tool_calls': [
            for (final e in calls)
              {
                'id': e.value['id'],
                'type': 'function',
                'function': {
                  'name': e.value['name'],
                  'arguments': e.value['arguments'],
                },
              }
          ],
        },
        ...plan.followUp,
      ];
      // v4 审计 P0（第九十批）：防起火装置——内存 OOM 事件注入（模型可见）。
      // 工具循环每轮收尾时 drain fireguardQueue：原生层熔断杀了后台任务 →
      // 前端转发 REST 落队 → 此处注入一条 system 消息，模型据此调整策略
      //（换小批次/换路径/放弃该步骤）。空队列严格 no-op（drain 空列表 →
      // 空串），历史零回归；绝不杀会话、不动生成流状态。
      final fireguardNote = fireguardQueue.drainNotice();
      if (fireguardNote.isNotEmpty) {
        followUp.add(<String, dynamic>{
          'role': 'system',
          'content': fireguardNote,
        });
        onEvent(<String, dynamic>{
          'type': 'status',
          'state': 'fireguard',
          'message': fireguardNote,
        });
      }
      // 第二轮：带工具结果再问一次上游（流式）
      return _streamFromProvider(
        base: base,
        apiKey: apiKey,
        kid: kid,
        model: model,
        effort: effort,
        convId: convId,
        content: content,
        searchCtx: searchCtx,
        persona: persona,
        lightning: lightning,
        streamOverride: streamOverride,
        attachments: attachments,
        isCancelled: isCancelled,
        onEvent: onEvent,
        followUpMessages: followUp,
        toolCallsSoFar: [
          ...?toolCallsSoFar,
          ...executed,
        ],
        round: round + 1,
        // v1.4.2：跨轮累积文本（取消 partial 用）
        prevText: '$prevText${replyBuf.toString()}',
        partsSoFar: parts,
      );
    }

    var reply = replyBuf.toString();
    // 取消时保留已生成的部分内容
    if (reply.isEmpty && (isCancelled == null || !isCancelled())) {
      throw _UpstreamError(
          '上游返回空内容',
          partial: prevText,
          thinking: thinkingBuf.isEmpty ? null : thinkingBuf.toString(),
          parts: parts);
    }
    // 尾部一次性补齐（避免超大块没推完）
    final thinking = thinkingBuf.isEmpty ? null : thinkingBuf.toString();
    // 审计 2026-11 bug #1：流式整轮无 usage 时兜底同样走 normalizeUsage
    // （字符估算 + estimated 如实标注），与网关口径一致，不再写字面量冒充实测。
    final u = usage ??
        normalizeUsage(null, promptText: content, completionText: reply);
    // v1.4.9：生成计时注入（落库 + done 事件带给前端——每条消息显示
    // 用时与 token 速度）。上游 usage 里已有 total/首 token 时以实测覆盖。
    final durMs = DateTime.now().difference(t0).inMilliseconds;
    u['duration_ms'] = durMs < 1 ? 1 : durMs;
    if (ttftMs != null && ttftMs > 0) {
      u['time_to_first_token_ms'] = ttftMs;
    }
    final compTokens = ((u['completion_tokens'] ?? reply.length) as num).toInt();
    if (compTokens > 0 && durMs > 0) {
      u['tokens_per_second'] =
          (compTokens * 1000 / durMs * 10).roundToDouble() / 10;
    }
    // v1.4.13：落库正文必须是**跨轮累积全文**——旧实现只传本轮 replyBuf，
    // 多轮工具调用时前几轮正文被丢弃（验收反馈「完成时会吞掉一些东西」）。
    final fullReply = '$prevText$reply';
    // v5 审计 P2-25：'length' → max_tokens（done 事件 outcome 三态）。
    final outcome = finishReason == 'length' ? 'max_tokens' : finishReason;
    await _finish(convId, content, fullReply, thinking, u, onEvent,
        attachments: attachments,
thinkingMs: ttftMs,
        toolCalls: toolCallsSoFar,
        parts: parts,
        model: model,
// v3 审计不完整#13（第六十九批）：透传 provider 供逐次用量记录。
        provider: provName,
        outcome: outcome);
    // Key 状态刷新：成功 → 已用统计
    final k = store.keys.where((k) => k['kid'] == kid).firstOrNull;
    if (k != null) {
      k['lastErr'] = '';
      if (k['status'] == 'cooling') {
        k['status'] = 'available';
        k['cdUntil'] = null;
      }
      // v1.4.2：成功记分（策略排序键 A/D/K 依赖）
      _noteKeyOk(kid, ttftMs);
      store.markDirty();
    }
  }

  /// v1.4.24 §4-3：图片附件 base64 进程内缓存（key = path|size|mtime），
  /// 避免多轮对话每轮重编码大图；文件变更（大小/修改时间）自动失效。
  final Map<String, String> _imageB64Cache = <String, String>{};

  /// v1.4.24 §4-3：按文件魔数判定图片 MIME，不再靠扩展名猜（旧实现
  /// 遇到不规范扩展名会被上游拒收，且非图片伪装成图片扩展名会误注入）。
  /// 返回 null 表示不是受支持的图片格式（走文本附件注入）。
  String? _imageMime(File f) {
    try {
      final r = f.openSync();
      final b = r.readSync(12);
      r.closeSync();
      bool has(List<int> sig) {
        if (b.length < sig.length) return false;
        for (var i = 0; i < sig.length; i++) {
          if (b[i] != sig[i]) return false;
        }
        return true;
      }

      if (has(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
        return 'image/png';
      }
      if (has(const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
      if (has(const [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
      if (b.length >= 12 &&
          String.fromCharCodes(b.sublist(0, 4)) == 'RIFF' &&
          String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') {
        return 'image/webp';
      }
      if (has(const [0x42, 0x4D])) return 'image/bmp';
      return null;
    } catch (_) {
      return null;
    }
  }

  String _cachedB64(File f) {
    final st = f.statSync();
    final key = '${f.path}|${st.size}|${st.modified.millisecondsSinceEpoch}';
    final hit = _imageB64Cache[key];
    if (hit != null) return hit;
    final v = base64Encode(f.readAsBytesSync());
    if (_imageB64Cache.length > 32) _imageB64Cache.clear();
    _imageB64Cache[key] = v;
    return v;
  }

  /// 用户消息内容：文本注入 + 图片走 OpenAI vision parts。
  /// v5 审计 P1-21：modelInfo 声明不支持图片（input_types 不含 image
  /// 且旧 vision 开关未开）时，图片不再硬塞 vision parts——降级为文本
  /// 说明（附件名 + 如实提示），既不静默丢弃也不伪造图片理解。
  dynamic _userContent(String content, String searchCtx, List<String> attachments,
      {Map<String, dynamic>? modelInfo}) {
    final textBuf = StringBuffer();
    if (searchCtx.isNotEmpty) textBuf.write('【搜索结果】\n$searchCtx\n\n');
    textBuf.write(content);
    final images = <File>[];
    final texts = <String>[];
    // v5 审计 P1-21：模型不支持图片时图片降级为文本说明（附件名 +
    // 如实提示），不硬塞 vision parts（上游会报错或静默丢图）。
    final bool visionOk = modelInfo == null || modelSupportsImage(modelInfo);
    for (final a in attachments) {
      final f = File('$workspaceDir/uploads/$a');
      if (!f.existsSync()) continue;
      if (_imageMime(f) != null && visionOk) {
        images.add(f);
      } else if (_imageMime(f) != null && !visionOk) {
        texts.add('【附件：$a（图片）】当前模型未声明支持图片输入'
            '（input_types 不含 image），图片内容未发送。');
      } else if (isDocumentFile(a)) {
        // v1.4.25 §3-A2#16：PDF/DOCX/PPTX/EPUB 等走真实正文抽取，
        // 不再把二进制当字符串塞进上下文（解析失败也不假装成功）。
        final doc = parseDocument(a, f.readAsBytesSync(), maxChars: 20000);
        texts.add(doc.toVisibleText());
      } else {
        final c = f.readAsStringSync();
        texts.add(summarizeAttachment(a, c));
      }
    }
    for (final t in texts) {
      textBuf.write('\n\n$t');
    }
    if (images.isEmpty) return textBuf.toString();
    // OpenAI vision 格式
    return [
      {'type': 'text', 'text': textBuf.toString()},
      for (final f in images)
        {
          'type': 'image_url',
          'image_url': {
            'url': 'data:${_imageMime(f) ?? 'image/png'};base64,'
                '${_cachedB64(f)}',
          },
        },
    ];
  }

  /// 一次性文本补全（非流式）：总结/标题等功能模型任务专用。
  /// 无可用 Key 或调用失败返回 null，调用方回退本地启发式。
  Future<String?> _llmText(String prompt, String model,
      {int maxTokens = 256, double temperature = 0.3}) async {
    final modelInfo = store.models
        .where((m) => m['id'] == model)
        .map(_cfgMap)
        .firstOrNull;
    // v1.4.15：禁用模型不用于总结/标题等后台任务（回退本地启发式）
    if (modelInfo != null && modelInfo['on'] == false) return null;
    // v1.4.5：同 streamChat——无提供商时不硬编码"网关"
    final provName = (modelInfo?['prov'] ??
            (store.providers.isNotEmpty
                ? store.providers.first['name']
                : ''))
        as String;
    final key = provName.isEmpty ? null : _pickKey(provName);
    if (key == null) return null;
    final base = (_providerOf(provName)?['base'] ?? '') as String;
    if (base.isEmpty) return null;
    try {
      // v1.4.25：后台文本任务也走同一 Provider 抽象层（总结/标题不硬编码端点）
      final protocol = resolveProtocol(_providerOf(provName)?['protocol']);
      final spec = buildUpstreamRequest(
        protocol: protocol,
        base: base,
        apiKey: await _effectiveApiKey(
            provName, (key['realKey'] ?? '').toString()),
        model: model,
        messages: [
          {'role': 'user', 'content': prompt}
        ],
        stream: false,
        temperature: temperature,
        maxTokens: maxTokens,
      );
      final req = await _http.openUrl(spec.method, spec.uri);
      spec.headers.forEach((k, v) => req.headers.set(k, v));
      req.add(utf8.encode(spec.body));
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return null;
      final j = jsonDecode(await res.transform(utf8.decoder).join());
      if (j is! Map) return null;
      final c = decodeNonStreamResponse(
          protocol, Map<String, dynamic>.from(j))['content'];
      return c is String && c.trim().isNotEmpty ? c.trim() : null;
    } catch (e) {
      store.log('warn', 'llm', '功能模型任务失败（$model）: $e');
      return null;
    }
  }

  // ───────────── v4 第 103 批：软压缩（LLM 智能摘要） ─────────────

  /// 解析软压缩要用的模型 id：compress_model > task_models.summary >
  /// title_model > 首个启用模型。返回 '' 表示无专用模型（走默认链）。
  String _resolveCompressModel(Map<String, dynamic> agent, SoftCompressConfig cfg) {
    if (cfg.compressModel.isNotEmpty) return cfg.compressModel;
    final taskModels = resolveTaskModels(
        _cfgMap(agent['task_models']),
        (agent['title_model'] ?? 'auto').toString());
    final summaryModel = (taskModels['summary'] ?? 'auto').toString();
    if (summaryModel.isNotEmpty && summaryModel != 'auto') return summaryModel;
    final titleModel = (taskModels['title'] ?? 'auto').toString();
    if (titleModel.isNotEmpty && titleModel != 'auto') return titleModel;
    return '';
  }

  /// 生成并落库一条软压缩摘要。
  ///
  /// [history] 为待摘要的较早历史（时间正序）。返回 true 表示摘要已成功落库；
  /// false 表示未生成（无模型可用 / 上游失败 / 输出为空 / LLM 输出解析不出内容），
  /// 调用方据此降级到硬压缩——**绝不伪造摘要**。
  Future<bool> _runSoftCompress(
    String convId,
    List<Map<String, dynamic>> history,
    SoftCompressConfig cfg,
    Map<String, dynamic> agent,
    void Function(Map<String, dynamic>)? onEvent,
  ) async {
    if (history.isEmpty) return false;
    final prompt = buildSoftCompressPrompt(history);
    if (prompt.isEmpty) return false;
    final model = _resolveCompressModel(agent, cfg);
    String? out;
    try {
      out = model.isEmpty
          ? await _llmTextNoModel(prompt,
              maxTokens: cfg.maxTokens, temperature: 0.2)
          : await _llmText(prompt, model,
              maxTokens: cfg.maxTokens, temperature: 0.2);
    } catch (e) {
      store.log('warn', 'compress', '软压缩模型调用失败，降级硬压缩: $e');
      return false;
    }
    if (out == null || out.trim().isEmpty) {
      store.log('warn', 'compress', '软压缩无输出，降级硬压缩（model=${model.isEmpty ? 'default' : model}）');
      return false;
    }
    final summary = parseSummary(out);
    if (summary.isEmpty) {
      store.log('warn', 'compress', '软压缩输出无法解析为摘要，降级硬压缩');
      return false;
    }
    final covered = <String>[
      for (final m in history)
        if ((m['id'] ?? '').toString().isNotEmpty) (m['id'] ?? '').toString(),
    ];
    final res = store.upsertSummaryMessage(
      convId,
      summary.normalizedText,
      parts: summary.structured ? summary.parts : null,
      structured: summary.structured,
      covered: covered,
      model: model.isEmpty ? '' : model,
      promptVersion: kSoftCompressPromptVersion,
    );
    if (res.id.isEmpty) return false;
    store.log(
      'info',
      'compress',
      '软压缩摘要已生成（${summary.structured ? '四段结构化' : '原文单段兜底'}，'
          '覆盖 ${covered.length} 条早期消息，model=${model.isEmpty ? 'default' : model}）',
    );
    onEvent?.call(<String, dynamic>{
      'type': 'summary',
      'conversation_id': convId,
      'message_id': res.id,
      'replaced_id': res.replacedId,
      'structured': summary.structured,
      'parts': summary.structured ? summary.parts : null,
      'content': summary.normalizedText,
      'covered': covered,
    });
    return true;
  }

  /// v1.4.25：模型能力注册表（从 config.extras.model_registry 恢复）。
  ModelRegistry _modelRegistry() {
    final e = store.config['extras'];
    if (e is Map && e['model_registry'] != null) {
      try {
        return ModelRegistry.fromJson(jsonEncode(e['model_registry']));
      } catch (_) {}
    }
    return ModelRegistry();
  }

  /// v1.4.30：供角色卡真上游生成等一次性结构化输出复用的公开包装。
  /// 只是转发到既有 `_callUpstreamOnce`，不改任何既有逻辑（G4 别修坏）；
  /// 无可用模型 / 提供商 / Key 或上游失败一律返回 null（绝不伪造结果）。
  Future<String?> completeOnce(List<Map<String, dynamic>> messages, int maxTokens,
          {double temperature = 0.2}) =>
      _callUpstreamOnce(messages, maxTokens, temperature: temperature);

  /// v1.4.33 P0-2/3/5：仅供回归测试断言「工具声明 + bridged 映射」真接线
  /// （私有方法包装，不改变任何生产行为）。
  List<Map<String, dynamic>> toolSchemasForTest() => _toolSchemas();
  Future<Map<String, dynamic>> runToolForTest(
          String name, Map<String, dynamic> args) =>
      _runTool(name, args);
  /// v1.4.34 审计 J1：仅供回归测试断言 RegexScript 语义
  /// （私有方法包装，不改变任何生产行为）。
  String applyOutputFiltersForTest(String text,
          {String placement = 'ai_output'}) =>
      _applyOutputFilters(text, _outputRegexRules(), placement: placement);

  /// 审计 2026-11 §二.11：同会话多模型对比（OpenAI playground 风格）。
  /// 同一 prompt 分别发给 [modelIds]（或全部启用模型，上限 4），
  /// 返回逐模型 {model, ok, content, error, durMs}。
  /// 各模型独立容错：单个失败不影响其他（失败如实带 error，绝不伪造）。
  Future<List<Map<String, dynamic>>> compareModels(
    String prompt,
    List<String> modelIds, {
    int maxTokens = 1024,
  }) async {
    final ids = modelIds.where((i) => i.trim().isNotEmpty).toSet().take(4);
    final chosen = ids.isNotEmpty ? ids : null;
    final out = <Map<String, dynamic>>[];
    for (final m in store.models) {
      if (m['on'] == false) continue;
      final id = (m['id'] ?? '').toString();
      if (id.isEmpty) continue;
      if (chosen != null && !chosen.contains(id)) continue;
      if (out.length >= 4) break;
      final t0 = DateTime.now();
      try {
        final content = await _callUpstreamOnce(
          <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': prompt},
          ],
          maxTokens,
          modelIdOverride: id,
        );
        out.add(<String, dynamic>{
          'model': id,
          'ok': content != null,
          'content': content ?? '',
          'duration_ms': DateTime.now().difference(t0).inMilliseconds,
          if (content == null) 'error': '上游不可用或返回空（Key/模型配置问题）',
        });
      } catch (e) {
        out.add(<String, dynamic>{
          'model': id,
          'ok': false,
          'content': '',
          'duration_ms': DateTime.now().difference(t0).inMilliseconds,
          'error': '执行异常: $e',
        });
      }
    }
    return out;
  }


  /// v1.4.25：一次性非流式上游调用（OCR / 翻译等后台任务共用）。
  /// [preferVision] = true 时只挑注册表判定为支持视觉的模型；
  /// 找不到模型 / 提供商 / Key 或上游失败一律返回 null（绝不伪造结果）。
  Future<String?> _callUpstreamOnce(List<Map<String, dynamic>> messages,
      int maxTokens,
      {double temperature = 0.2,
      bool preferVision = false,
      String? modelIdOverride}) async {
    String model = '';
    Map<String, dynamic>? chosen;
    final reg = _modelRegistry();
    for (final m in store.models) {
      if (m['on'] == false) continue;
      final id = (m['id'] ?? '').toString();
      if (id.isEmpty) continue;
      // 审计 2026-11 §二.11：modelOverride 非空时只选指定模型
      // （多模型对比用）；未传时保持原「选第一个启用模型」行为（零回归）。
      if (modelIdOverride != null && id != modelIdOverride) continue;
      if (preferVision && !reg.supportsVision(id)) continue;
      model = id;
      chosen = _cfgMap(m);
      break;
    }
    if (model.isEmpty) return null;
    final provName = (chosen?['prov'] ??
            (store.providers.isNotEmpty
                ? store.providers.first['name']
                : ''))
        .toString();
    if (provName.isEmpty) return null;
    final prov = _providerOf(provName);
    final base = (prov?['base'] ?? '').toString();
    if (base.isEmpty) return null;
    final key = _pickKey(provName);
    if (key == null) return null;
    final protocol = resolveProtocol(prov?['protocol']);
    final spec = buildUpstreamRequest(
      protocol: protocol,
      base: base,
      apiKey: await _effectiveApiKey(
          provName, (key['realKey'] ?? '').toString()),
      model: model,
      messages: messages,
      stream: false,
      temperature: temperature,
      maxTokens: maxTokens,
    );
    // v1.4.34 审计 M5：子 Agent 路径同走全局代理（与主路径 _http 一致）。
    final client = _http;
    try {
      final rq = await client
          .openUrl(spec.method, spec.uri)
          .timeout(const Duration(seconds: 15));
      spec.headers.forEach((k, v) => rq.headers.set(k, v));
      rq.add(utf8.encode(spec.body));
      final rs = await rq.close().timeout(const Duration(seconds: 60));
      final raw = await rs.transform(utf8.decoder).join();
      if (rs.statusCode != 200) {
        store.log('warn', 'llm',
            '后台上游任务 HTTP ${rs.statusCode}: ${raw.length > 160 ? raw.substring(0, 160) : raw}');
        return null;
      }
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      final c = decodeNonStreamResponse(
          protocol, Map<String, dynamic>.from(j))['content'];
      return c is String && c.trim().isNotEmpty ? c.trim() : null;
    } catch (e) {
      store.log('warn', 'llm', '后台上游任务失败: $e');
      return null;
    }
    // v1.4.34 M5：client 复用 _http 单例——不再逐次 close（连接池由单例管理）。
  }

  /// 该提供商下的 Key 总数（重试提示「已试 x/y」用）
  int _keyCount(String prov) =>
      store.keys.where((k) => k['prov'] == prov).length;

  /// 网络类失败：连接失败 / 超时 / 上游 5xx —— 可原地重试
  bool _isNetworkError(Object e) {
    final s = e.toString().toLowerCase();
    return e is SocketException ||
        e is TimeoutException ||
        s.contains('connection refused') ||
        s.contains('connection reset') ||
        s.contains('connection closed') ||
        s.contains('timed out') ||
        s.contains('timeout') ||
        s.contains('socketexception') ||
        s.contains('http 5') ||
        s.contains('bad gateway') ||
        s.contains('service unavailable') ||
        s.contains('gateway time');
  }

  /// 工具调用默认轮数（防止上游死循环）；实际轮数由 agent.tool_rounds 配置。
  static const int defaultToolRounds = 4;
  /// 网络类失败最多重试次数（红色提示 [i/5]）
  static const _maxNetRetry = 5;

  /// 工具声明（OpenAI function calling 协议）
  /// v1.4.0：默认工具全集（文件/终端/HTTP/计算/记忆/角色卡/会话/设备桥接）
  // MCP_HOOK：动态工具注入点见文件顶部 mcpDynamicTools（顶层列表），
  // 本方法返回末尾会把它拼接进来；签名仅依赖 List<Map<String,dynamic>>。
  /// v1.4.34 审计 M6：provider 级厂商内置工具开关。
  /// builtin_tools 配置（provider 对象的 Map 字段，{工具名: bool}）：
  ///   {'web_search': true}          → 各协议的联网搜索声明；
  ///   {'anthropic_web_search': true} → Anthropic server tool 专用；
  ///   {'google_search': true}       → Gemini googleSearch grounding 专用。
  /// 未配置 / 全 false → 两个方法都返回空（零回归，不加任何键）。
  ///
  /// server-side 工具声明数组（追加到各协议 tools，不覆盖 function 工具）。
  List<Map<String, dynamic>> _serverToolDeclarations(
      Map<String, dynamic>? prov) {
    if (prov == null) return const [];
    final bt = prov['builtin_tools'];
    if (bt is! Map || bt.isEmpty) return const [];
    final protocol = resolveProtocol(prov['protocol']);
    if (protocol == UpstreamProtocol.anthropicMessages) {
      if (bt['anthropic_web_search'] == true || bt['web_search'] == true) {
        return [
          {'type': 'web_search_20250305'},
        ];
      }
    } else if (protocol == UpstreamProtocol.googleGenerative) {
      if (bt['google_search'] == true || bt['web_search'] == true) {
        return [
          {'googleSearch': <String, dynamic>{}},
        ];
      }
    }
    return const [];
  }

  /// request 级工具选项（顶层键并入 body，如 web_search_options）。
  Map<String, dynamic> _serverToolOptions(Map<String, dynamic>? prov) {
    if (prov == null) return const {};
    final bt = prov['builtin_tools'];
    if (bt is! Map || bt.isEmpty) return const {};
    final protocol = resolveProtocol(prov['protocol']);
    final out = <String, dynamic>{};
    // OpenAI Chat：web_search_options（官方 Search 的 request 级开关）
    if (protocol == UpstreamProtocol.openaiChat && bt['web_search'] == true) {
      out['web_search_options'] = <String, dynamic>{};
    }
    return out;
  }
  List<Map<String, dynamic>> _toolSchemas() {
    // v5 S-3：完整声明抽取为 _toolSchemasFull()；本方法做 CLI 模式收窄
    // 门面（agent.cli_tool_mode = true → 只出 search/proxy 两个公共工具，
    // 其余全部转入隐藏目录）。缺省 false → 原样返回，零回归。
    final all = _toolSchemasFull();
    if (cliToolModeEnabled(_cfgMap(store.config['agent']))) {
      return cliPublicToolSchemas();
    }
    return all;
  }
  /// 完整工具声明（CLI 模式隐藏目录的数据源；不受 CLI 收窄影响）。
  List<Map<String, dynamic>> _toolSchemasFull() {
    Map<String, dynamic> fn(String name, String desc, Map<String, dynamic> props,
        {List<String>? req}) =>
        {
          'type': 'function',
          'function': {
            'name': name,
            'description': desc,
            'parameters': {
              'type': 'object',
              'properties': props,
              if (req != null) 'required': req,
            },
          },
        };
    final fileNote = '（相对工作区的路径）';
    return [
      // —— 文件系统（工作区沙箱）——
      fn('list_files', '列出目录内容', {
        'path': {'type': 'string', 'description': '目录路径，默认 .'}
      }),
      fn('read_file', '读取文本文件内容', {
        'path': {'type': 'string', 'description': '文件路径$fileNote'}
      }, req: ['path']),
      fn('read_file_part', '读取文件片段', {
        'path': {'type': 'string', 'description': '文件路径'},
        'offset': {'type': 'integer', 'description': '起始行（0 起）'},
        'length': {'type': 'integer', 'description': '读取行数，默认 200'},
      }, req: ['path']),
      fn('create_file', '新建文件（已存在则报错）', {
        'path': {'type': 'string'},
        'content': {'type': 'string'},
      }, req: ['path', 'content']),
      fn('write_file', '写入/覆盖文件', {
        'path': {'type': 'string'},
        'content': {'type': 'string'},
      }, req: ['path', 'content']),
      fn('edit_file', '精确替换文件内容片段', {
        'path': {'type': 'string'},
        'old_string': {'type': 'string'},
        'new_string': {'type': 'string'},
      }, req: ['path', 'old_string', 'new_string']),
      fn('delete_file', '删除文件或目录', {
        'path': {'type': 'string'}
      }, req: ['path']),
      fn('move_file', '移动/重命名', {
        'from': {'type': 'string'},
        'to': {'type': 'string'},
      }, req: ['from', 'to']),
      fn('copy_file', '复制文件', {
        'from': {'type': 'string'},
        'to': {'type': 'string'},
      }, req: ['from', 'to']),
      fn('make_directory', '创建目录', {
        'path': {'type': 'string'}
      }, req: ['path']),
      fn('file_exists', '检查文件/目录是否存在', {
        'path': {'type': 'string'}
      }, req: ['path']),
      fn('file_info', '文件元信息（大小/修改时间/类型）', {
        'path': {'type': 'string'}
      }, req: ['path']),
      fn('find_files', '按通配符查找文件', {
        'pattern': {'type': 'string', 'description': '如 *.dart'},
        'path': {'type': 'string', 'description': '起始目录，默认 .'},
      }, req: ['pattern']),
      fn('grep_search', '按正则搜索文件内容（含上下文行）', {
        'pattern': {'type': 'string'},
        'path': {'type': 'string', 'description': '起始目录，默认 .'},
        'context': {'type': 'integer', 'description': '上下文行数，默认 2'},
      }, req: ['pattern']),
      fn('zip_files', '打包文件为 zip', {
        'paths': {'type': 'array', 'items': {'type': 'string'}},
        'output': {'type': 'string'},
      }, req: ['paths', 'output']),
      fn('unzip_files', '解压 zip 到目录', {
        'file': {'type': 'string'},
        'dest': {'type': 'string'},
      }, req: ['file', 'dest']),
      fn('download_file', '下载 URL 到工作区', {
        'url': {'type': 'string'},
        'path': {'type': 'string', 'description': '保存路径'},
      }, req: ['url', 'path']),
      // —— 终端 ——
      fn('terminal', '在工作区执行 shell 命令（15 秒超时）', {
        'command': {'type': 'string'}
      }, req: ['command']),
      fn('execute_shell', '执行 shell 命令（可指定超时秒数）', {
        'command': {'type': 'string'},
        'timeout': {'type': 'integer', 'description': '默认 15 秒'},
      }, req: ['command']),
      // —— 通用 ——
      fn('calculate', '数学表达式计算（+-*/%^ 与函数）', {
        'expression': {'type': 'string'}
      }, req: ['expression']),
      fn('http_request', '发起 HTTP 请求', {
        'method': {'type': 'string', 'description': 'GET/POST/PUT/DELETE'},
        'url': {'type': 'string'},
        'headers': {'type': 'object'},
        'body': {'type': 'string'},
      }, req: ['url']),
      fn('sleep', '等待指定秒数（≤30）', {
        'seconds': {'type': 'number'}
      }, req: ['seconds']),
      // —— 记忆 ——
      fn('save_memory', '保存重要信息到长期记忆（用户偏好/事实/结论等，随时可用）', {
        'title': {'type': 'string', 'description': '简短标题'},
        'content': {'type': 'string'},
      }, req: ['content']),
      fn('query_memory', '按关键词检索长期记忆', {
        'query': {'type': 'string'}
      }, req: ['query']),
      fn('delete_memory', '删除一条记忆', {
        'id': {'type': 'string'}
      }, req: ['id']),
      // —— 角色卡 ——
      fn('list_character_cards', '列出全部角色卡', {}),
      fn('get_character_card', '查看角色卡详情', {
        'name': {'type': 'string'}
      }, req: ['name']),
      fn('set_active_character_card', '切换当前对话的角色卡', {
        'name': {'type': 'string'}
      }, req: ['name']),
      fn('clear_active_character_card', '清除角色卡（用 default）', {}),
      // —— 会话管理 ——
      fn('list_chats', '列出全部会话', {}),
      fn('find_chat', '按标题关键词查找会话', {
        'query': {'type': 'string'}
      }, req: ['query']),
      fn('get_chat_messages', '读取某会话的消息', {
        'conv_id': {'type': 'string'},
        'limit': {'type': 'integer', 'description': '默认 50'},
      }, req: ['conv_id']),
      fn('create_new_chat', '新建会话', {
        'title': {'type': 'string'}
      }),
      fn('update_chat_title', '修改会话标题', {
        'conv_id': {'type': 'string'},
        'title': {'type': 'string'},
      }, req: ['conv_id', 'title']),
      // —— 设备（经 App 原生桥接）——
      fn('device_info', '设备信息（品牌/型号/系统版本）', {}),
      fn('battery_status', '电池电量与充电状态', {}),
      fn('clipboard_read', '读取剪贴板文本', {}),
      fn('clipboard_write', '写入剪贴板文本', {
        'text': {'type': 'string'}
      }, req: ['text']),
      fn('show_toast', '在设备上弹出 Toast 提示', {
        'text': {'type': 'string'}
      }, req: ['text']),
      fn('notify', '发送系统通知', {
        'title': {'type': 'string'},
        'body': {'type': 'string'},
      }, req: ['title']),
      fn('press_key', '模拟按键（如 VOLUME_UP/HOME，需无障碍）', {
        'key': {'type': 'string'}
      }, req: ['key']),
      fn('open_app', '启动已安装应用', {
        'package': {'type': 'string', 'description': '包名或应用名'},
      }, req: ['package']),
      fn('list_installed_apps', '列出已安装应用', {}),
      fn('input_text', '向当前输入框注入文本（需无障碍）', {
        'text': {'type': 'string'}
      }, req: ['text']),
      fn('tap', '模拟点击屏幕坐标（需无障碍）', {
        'x': {'type': 'integer'},
        'y': {'type': 'integer'},
      }, req: ['x', 'y']),
      fn('swipe', '模拟滑动手势（需无障碍）', {
        'x1': {'type': 'integer'}, 'y1': {'type': 'integer'},
        'x2': {'type': 'integer'}, 'y2': {'type': 'integer'},
      }, req: ['x1', 'y1', 'x2', 'y2']),
      // v1.4.24 / v1.4.33 P1-10：本地 Skills 渐进加载 + 网页正文抓取（纯 Dart）。
      // load_skill 返回 SKILL.md 正文 + frontmatter（allowed-tools / roles /
      // scripts 声明）+ 裁剪后的真工具 schema，并在执行期按 allowed-tools
      // 真实裁剪；scripts/ 仅登记声明，真执行需 QuickJS JNI 与真机加载，
      // 恒标注 scripts_executed:false，绝不冒充完成。
      fn('load_skill', '按需加载某个本地技能：返回 SKILL.md 正文与 frontmatter '
          '（allowed-tools 工具白名单、roles 角色绑定、scripts 声明），并渐进注入 '
          '该技能允许的真实工具 schema。加载后，白名单外的工具会在执行期被如实 '
          '裁剪（返回未执行说明，不静默失败）。技能若声明了 roles，可传 role 做 '
          '角色绑定校验。', {
        'name': {'type': 'string', 'description': '技能名，见【可用本地技能（渐进加载）】索引'},
        'role': {'type': 'string', 'description': '可选：当前角色名；技能声明了 roles 时需匹配才允许加载'},
      }, req: ['name']),
      fn('unload_skill', '卸载当前已加载的技能，恢复完整主循环工具集（解除 allowed-tools 裁剪）。'
          '切换技能或不再需要某技能时调用。', {}),
      // 审计 2026-11 §二.2：Skill scripts 受控执行。仅允许执行当前已加载
      // 技能在 SKILL.md 声明的 scripts/ 白名单脚本（.sh），沙箱工作目录 +
      // 超时 + 输出截断；未加载技能 / 白名单外脚本 / 路径穿越一律如实拒绝。
      fn('run_skill_script', '执行当前已加载技能在 SKILL.md 中声明的本地脚本'
          '（scripts/ 白名单内）。沙箱执行：工作目录限定在该技能目录，超时 20 秒，'
          '输出截断 8000 字。脚本名必须是 frontmatter scripts 声明过、且确实存在于'
          '技能目录 scripts/ 下的 .sh 文件。', {
        'name': {'type': 'string', 'description': '脚本文件名（如 my-tool.sh），必须在已加载技能的 scripts 声明内'},
        'args': {'type': 'string', 'description': '可选：传给脚本的位置参数（空格分隔）'},
      }, req: ['name']),
      // 审计 2026-11 §三.9 接线：工作流引擎暴露为工具（agent 可编排工具链）。
      fn('run_workflow', '执行一个多步骤工作流。E2（第五十二批）支持 DAG 并行：'
          'step 可加 depends_on: [id1,id2] 声明依赖（空数组=第一层可与任意步并行；'
          '不写=隐式依赖前一步，顺序兼容），同层步骤并行执行逐层推进；'
          'max_concurrent 可限制层内并发（不传=整层并行）。'
          '后续步骤可用 r' r'${steps.<id>.output} / ${steps.<id>.result.<field>}'
          ' 引用前序结果；when 条件门控（steps.x.success == true 风格）；'
          'wf_extract 抽取节点（tool=wf_extract, args={from,field}）不调执行器，'
          '纯逻辑抽取前序字段；on_fail=stop|continue 控制失败中断。'
          '步骤的 tool 必须是当前可用的工具名。', {
        'name': {'type': 'string', 'description': '工作流名'},
        'steps': {
          'type': 'array',
          'description': '步骤列表：[{id, tool, args, when?, depends_on?}]',
          'items': {'type': 'object'},
        },
        'max_concurrent': {
          'type': 'integer',
          'description': '层内最大并发（可选；不传=整层并行）'
        },
        'on_fail': {'type': 'string', 'description': 'stop（默认）| continue'},
      }, req: ['name', 'steps']),
      fn('scrape_web', '抓取指定网页的正文文本（自动去除脚本/样式/导航），用于阅读搜索结果原文', {
        'url': {'type': 'string', 'description': 'http/https 网页地址'},
        'max_chars': {'type': 'integer', 'description': '最多返回字符数，默认 12000'},
        'rendered': {'type': 'boolean', 'description': '是否请求 JS 渲染抓取（默认 false 本地静态抽取）；'
            'true 时走渲染兜底链：已配置 render_service.api_key 走付费通道，失败或无 Key '
            '自动回退 Jina Reader 免费层（无 Key、有速率限制），全部失败如实返回未渲染'},
      }, req: ['url']),
      // —— v1.4.25：文档 / 视觉 / 检索 / 翻译 ——
      fn('parse_document', '解析工作区里的文档附件（PDF/DOCX/PPTX/EPUB/ODT/文本），'
          '返回抽取后的正文；扫描件 PDF 会明确提示无法抽取。', {
        'name': {'type': 'string', 'description': 'uploads 目录下的附件文件名'},
        'max_chars': {'type': 'integer', 'description': '最多返回字符数，默认 20000'},
      }, req: ['name']),
      fn('ocr_image', '用视觉模型转录图片中的文字（表格转 Markdown、保留排版）。'
          '需要已启用且支持视觉的模型与可用 Key。', {
        'name': {'type': 'string', 'description': 'uploads 目录下的图片文件名'},
        'instruction': {'type': 'string', 'description': '额外的转录要求，可留空'},
      }, req: ['name']),
      fn('message_search', '在所有会话历史里做全文搜索，返回命中的消息片段与所在会话', {
        'query': {'type': 'string', 'description': '搜索关键词'},
        'limit': {'type': 'integer', 'description': '最多返回条数，默认 10'},
      }, req: ['query']),
      fn('translate_text', '把给定文本翻译成目标语言（调用真实上游模型）', {
        'text': {'type': 'string'},
        'target': {'type': 'string', 'description': '目标语言，如 zh / en / ja'},
      }, req: ['text', 'target']),
      // v1.4.27 P3「假 ✅ 清零」：深度搜索 / 引用 / 记忆 / 图表 / AskUser 等
      // 13 个工具，此前只在 REST 端点可用，模型无法自主调用，现注册进主循环。
      ...advancedToolSchemas(),
      // v1.4.28 第 2 期：子 Agent 委派 / 记忆图谱 / 模型目录 / ToolPkg 校验 /
      // Rust QR / 渲染配置 6 个工具，真实能力由 _runV1428Tool 回调注入。
      ...v1428ToolSchemas(),
      // v1.4.34 审计 B1：视觉 GUI 自动化代理循环（observe→decide→act）。
      // 模型经此入口描述任务，内部循环复用 ui_*/screenshot 白名单工具。
      fn('phone_agent', '视觉 GUI 自动化代理：多步循环执行设备操作任务'
          '（截图观察→LLM 决策→点击/滑动/输入→循环直到完成）。'
          '需无障碍服务与（视觉观察时）截屏权限，未授权时如实失败。', {
        'task': {'type': 'string', 'description': '要完成的设备操作任务，如「打开设置→关于手机」'},
        'max_rounds': {'type': 'integer', 'description': '最大循环轮数（默认 10，上限 20）'},
      }, req: ['task']),
      // v1.4.34 审计 G1/G2：图像/视频生成（mediagen provider 真上游）。
      fn('generate_image', '生成图像：调用媒体生成供应商（OpenAI 兼容 '
          '/v1/images/generations）按提示词出图，返回 b64 图像或 URL。'
          '需配置 mediagen 供应商（base/mediagen_model/Key），未配置时如实失败。', {
        'prompt': {'type': 'string', 'description': '图像内容描述'},
        'model': {'type': 'string', 'description': '覆盖 provider 配置的模型 id（可选）'},
        'size': {'type': 'string', 'description': '如 1024x1024（可选）'},
        'n': {'type': 'integer', 'description': '出图数量（可选，默认 1）'},
      }, req: ['prompt']),
      fn('generate_video', '生成视频：向媒体生成供应商提交异步视频任务'
          '（提交 → task_id → 轮询状态 → 完成取 URL），MiniMax/Volcengine 风格。'
          '需配置 mediagen 供应商（video_endpoint/poll_endpoint/mediagen_model）。'
          '内置 60 次轮询上限（10 秒间隔），超限如实报失败。', {
        'prompt': {'type': 'string', 'description': '视频内容描述'},
        'model': {'type': 'string', 'description': '覆盖 provider 配置的模型 id（可选）'},
      }, req: ['prompt']),
      // v1.4.34 审计 B6：FFmpeg 音视频处理（运行时发现二进制 + 结构化 argv）。
      fn('media_ffmpeg', 'FFmpeg 音视频处理：探测媒体信息（probe）/提取音轨'
          '（extract_audio）/转码转换（convert）/截取封面帧（thumbnail）/'
          '拼接多段（concat）。结构化参数直传 argv（不走 shell 天然防注入），'
          '文件须为工作区相对路径。运行时自动发现 ffmpeg 二进制'
          '（config 覆盖 > PATH > Termux/proot 候选），未安装时如实报错'
          '并给出安装指引。', {
        'task': {'type': 'string', 'description': 'probe | extract_audio | convert | thumbnail | concat'},
        'input': {'type': 'string', 'description': '输入文件（工作区相对路径）'},
        'output': {'type': 'string', 'description': '输出文件（工作区相对路径）'},
        'inputs': {
          'type': 'array',
          'items': {'type': 'string'},
          'description': 'concat 多输入列表（≥2 个，工作区相对路径）',
        },
        'video_codec': {'type': 'string', 'description': '视频编码（如 libx264）'},
        'audio_codec': {'type': 'string', 'description': '音频编码（如 aac）'},
        'format': {'type': 'string', 'description': '容器格式（如 mp4）'},
        'scale': {'type': 'string', 'description': '缩放（如 1280:720）'},
        'ss': {'type': 'string', 'description': '起始时间（如 00:00:10 或秒数）'},
        'to': {'type': 'string', 'description': '结束时间'},
        'crf': {'type': 'string', 'description': '质量因子（如 23）'},
        'fps': {'type': 'string', 'description': '帧率（如 30）'},
        'time': {'type': 'string', 'description': 'thumbnail 截帧时间点（默认 1s）'},
      }, req: ['task']),
      // WebView 浏览器页接进 Agent 工具链。声明只负责「可达」，真执行由
      // _runTool() 经 WS bridge 下发；未授权/未开启时前端如实失败。
      ...deviceToolSchemas(),
      ...browserToolSchemas(),
      // MCP_HOOK：主 agent 注入的动态工具（mcpDynamicTools）在此拼接。
      ...mcpDynamicTools,
      // v5 P1-14：插件工具动态注册（PLUGIN_TOOL_HOOK；ApiV1428 安装
      // 插件时同步刷新 pluginDynamicTools，卸载时移除——与 mcpDynamicTools
      // 同构拼接，模型即可 function calling 调用插件工具）。
      ...pluginDynamicTools,
    ];
  }
  // ===================== v5 S-3：CLI 模式隐藏目录 =====================
  /// CLI 模式隐藏工具拦截的「proxy 转发中」豁免标记：proxy 工具转发
  /// 隐藏目标时，_runTool 的直调拦截必须放行（这是 proxy 的合法路径）。
  /// 同步单线程内 set/reset，代理链不支持嵌套 proxy（保留目标已挡）。
  bool _cliProxyForwarding = false;
  /// 隐藏工具目录缓存（CLI 模式 search/proxy 用）。
  ///
  /// 目录 = 当前完整工具声明（_toolSchemas，含 MCP 动态）去掉保留目标的
  /// 元数据视图。CLI 模式下每次重建（声明可能含 MCP 动态工具变化；目录
  /// 构建为纯元数据抽取，成本可忽略）；CLI 模式关闭时此方法仅在拦截
  /// 检查中带条件短路，不为空场景构建。
  List<HiddenToolCatalogEntry>? _cliCatalogCache;
  List<HiddenToolCatalogEntry> _cliHiddenCatalog() {
    final all = _toolSchemasFull();
    final cached = _cliCatalogCache;
    if (cached != null && cached.length == all.length - 2) {
      // 粗缓存：search/proxy 两个保留目标在完整声明里且不入目录
      // （package_proxy 不在内置声明里）；MCP 动态增减会改变 all 长度
      // → 自然失效重建。
      return cached;
    }
    final c = buildHiddenToolCatalog(all);
    _cliCatalogCache = c;
    return c;
  }

  /// v1.4.27：advanced 工具是否启用（默认启用；未配置时主循环仍可用，
  /// 因为这些都是纯函数/只读工具，不产生副作用）。
  static const Set<String> _advancedToolNames = <String>{
    'deep_research',
    'cite_text',
    'memory_candidates',
    'consolidate_memories',
    'chunk_document',
    'render_chart',
    // v1.4.34 审计 L9：图表显示卡片工具（chart_display）。
    'chart_display',
    'calendar_info',
    'ask_user_card',
    'share_provider_config',
    'project_template',
    'git_status_hint',
    'mode_injection',
    'time_info',
  };

  /// v4 审计批（第 108 批）：工具测试器可试跑的工具名（只读视图）。
  /// 与 [runToolForTester] 的分派口径完全一致——advanced + v1428 两个集合
  /// 的并集，不含任何有副作用的文件/终端/桥接工具。仅供 WebUI 引擎页
  /// 命令执行区列候选，不改变任何执行行为。
  static Set<String> get testerToolNames => <String>{
        ..._advancedToolNames,
        ...v1428ToolNames,
      };

  /// v1.4.33 P1-12：LLM 驱动多轮深度搜索（plan=llm 分支）。
  /// 复用 DeepSearchPlanner 纯逻辑状态机；命中完全来自 webSearch 执行器，
  /// 无命中如实返回，绝不伪造。LLM 规划失败回落确定性后缀并如实标注。
  Future<Map<String, dynamic>> _runDeepResearchLlm(
      String query, int rounds, Map<String, dynamic> args) async {
    final maxResults =
        (int.tryParse((args['max_results'] ?? 12).toString()) ?? 12)
            .clamp(1, 50);
    final Future<String?> Function(List<Map<String, dynamic>> messages)
        plannerFn = deepSearchPlanner ??
            (List<Map<String, dynamic>> msgs) async {
              try {
                return await _callUpstreamOnce(msgs, 256);
              } catch (_) {
                return null;
              }
            };
    final planner = DeepSearchPlanner(
      query: query,
      maxRounds: rounds,
      maxResults: maxResults,
      plan: plannerFn,
      search: (q) async => _hitsFromWebSearchText(await webSearch(q)),
    );
    final report = await planner.run();
    return <String, dynamic>{
      'success': report.hasHits,
      'output': report.toVisibleText(),
      '_deep_research': report.toJson(),
    };
  }

  /// 把 webSearch 可见文本按行拆成结构化命中（与确定性多轮分支同口径）。
  List<Map<String, dynamic>> _hitsFromWebSearchText(String text) {
    final hits = <Map<String, dynamic>>[];
    for (final line in const LineSplitter().convert(text)) {
      final t = line.trim();
      if (t.isEmpty || !t.startsWith('- ')) continue;
      final body = t.substring(2).trim();
      final m =
          RegExp(r'^(.*?)（(https?://[^）]+)）\s*$').firstMatch(body);
      if (m != null) {
        hits.add(<String, dynamic>{
          'title': m.group(1) ?? body,
          'url': m.group(2),
          'snippet': '',
        });
      } else {
        hits.add(<String, dynamic>{
          'title': body,
          'url': '',
          'snippet': '',
        });
      }
    }
    return hits;
  }

  /// v1.4.27：执行 advanced 工具。`deep_research` 走真实联网（复用
  /// webSearch，逐轮执行、失败如实列出原因），其余 12 个走纯函数层。
  Future<Map<String, dynamic>> _runAdvancedTool(
      String name, Map<String, dynamic> args) async {
    try {
      if (name == 'deep_research') {
        final query = (args['query'] ?? '').toString().trim();
        if (query.isEmpty) {
          return {'success': false, 'output': '错误：缺少参数「query」'};
        }
        final rounds =
            (int.tryParse((args['rounds'] ?? 3).toString()) ?? 3).clamp(1, 5);
        // v1.4.33 P1-12：plan=llm 走 LLM 驱动多轮规划器；默认分支逐字保留
        // 旧的确定性后缀多轮（G4 别修坏）。
        final planMode = (args['plan'] ?? '').toString().trim().toLowerCase();
        if (planMode == 'llm' || planMode == 'llm_planned') {
          return await _runDeepResearchLlm(query, rounds, args);
        }
        final queries = buildDeepSearchQueries(query, rounds: rounds);
        final allRounds = <List<Map<String, dynamic>>>[];
        final errors = <String>[];
        for (final q in queries) {
          final text = await webSearch(q);
          if (text.trim().isEmpty) continue;
          // webSearch 返回可见文本；按行拆成结构化命中，供去重与引用编号。
          final hits = <Map<String, dynamic>>[];
          for (final line in const LineSplitter().convert(text)) {
            final t = line.trim();
            if (t.isEmpty) continue;
            if (t.startsWith('- ')) {
              final body = t.substring(2).trim();
              final m = RegExp(r'^(.*?)（(https?://[^）]+)）\s*$').firstMatch(body);
              if (m != null) {
                hits.add(<String, dynamic>{
                  'title': m.group(1) ?? body,
                  'url': m.group(2),
                  'snippet': '',
                });
              } else {
                hits.add(<String, dynamic>{
                  'title': body,
                  'url': '',
                  'snippet': '',
                });
              }
            } else if (!t.startsWith('搜索失败') &&
                !t.startsWith('错误') &&
                !t.startsWith('未找到')) {
              errors.add(t);
            }
          }
          allRounds.add(hits);
        }
        final merged = mergeSearchRounds(allRounds,
            maxResults:
                (int.tryParse((args['max_results'] ?? 12).toString()) ?? 12)
                    .clamp(1, 50));
        final cites = formatCitations(merged);
        if (merged.isEmpty) {
          final note = errors.isEmpty
              ? '未配置搜索服务或本轮无命中'
              : errors.join(' / ');
          return <String, dynamic>{
            'success': false,
            'output': '深度搜索未获得可用命中：$note。'
                '生成了 ${queries.length} 条检索查询，但未伪造任何结果。',
          };
        }
        return <String, dynamic>{
          'success': true,
          'output': '深度搜索完成（${queries.length} 轮 / ${merged.length} 条命中）'
              '${errors.isEmpty ? '' : '\n部分轮次失败：${errors.join(" / ")}'}\n\n$cites',
        };
      }
      final out = runAdvancedTool(
        name,
        args,
        deepSearch: (q, r) => <Map<String, dynamic>>[
          for (final s in buildDeepSearchQueries(q, rounds: r))
            <String, dynamic>{'title': s, 'url': '', 'snippet': ''},
        ],
        mergeRounds: (rounds, max) =>
            mergeSearchRounds(rounds, maxResults: max),
        formatCites: formatCitations,
        chart: (type, data) => chartAsMarkdown(type, data),
        askUser: (q, opts) => askUserCard(q, opts),
        share: (cfg) => <String, dynamic>{
          'text': providerConfigShareText(cfg),
        },
        chunk: (text, cc, ov) =>
            chunkDocument(text, chunkChars: cc, overlap: ov),
        memoryCandidates: (conv, max) =>
            extractMemoryCandidates(conv, maxCandidates: max),
        consolidate: consolidateMemories,
      );
      final failed = out.startsWith('错误：');
      return <String, dynamic>{'success': !failed, 'output': out};
    } catch (e) {
      return <String, dynamic>{'success': false, 'output': '执行失败: $e'};
    }
  }

  // ==================== v1.4.28 第 2 期：主循环可自主调用 ====================

  /// 6 个 v1.4.28 工具的真实能力注入。所有回调都接到真实实现：
  /// delegate → delegateToSubAgent（真实上游）、qr → Rust agnQrMatrix、
  /// memoryGraph → Store 中的图谱、catalog → 内置目录、validatePkg → ToolPkg
  /// 校验、renderConfig → 落盘配置。绝不伪造结果。
  Future<String> _runV1428Tool(String name, Map<String, dynamic> args) =>
      runV1428Tool(
        name,
        args,
        delegate: (agentId, task, depth, chain, context) =>
            delegateToSubAgent(
                agentId: agentId,
                task: task,
                depth: depth,
                chain: chain,
                context: context),
        delegateParallel: (tasks) => delegateParallel(tasks: tasks),
        memoryGraph: _v1428GraphSnapshot,
        catalogSearch: (q) => searchCatalog(q),
        validatePkg: (m) => validateToolPkg(m),
        qr: (text, ecc) => agnQrMatrix(text, ecc: ecc),
        renderConfig: _v1428RenderConfig,
      );

  Map<String, dynamic> _v1428Extras() {
    final e = store.config['extras'];
    if (e is! Map) return <String, dynamic>{};
    final v = e['v1428'];
    return v is Map<String, dynamic> ? v : <String, dynamic>{};
  }

  Map<String, dynamic> _v1428GraphSnapshot() {
    final v = _v1428Extras()['memory_graph'];
    final g = v is Map<String, dynamic>
        ? MemoryGraph.fromJson(v)
        : MemoryGraph.fromMemories(store.memories);
    return <String, dynamic>{'graph': g.toJson(), 'stats': g.stats()};
  }

  Map<String, dynamic> _v1428RenderConfig() {
    final v = _v1428Extras()['render_config'];
    return v is Map<String, dynamic>
        ? <String, dynamic>{...v}
        : <String, dynamic>{
            'mermaid': true,
            'citation_highlight': true,
            'code_line_numbers': true,
            'thinking_expand_lines': 5,
          };
  }

  /// v1.4.33 P1-8：子 Agent 的单次非流式上游调用（带工具声明）。
  /// 与 _callUpstreamOnce 同口径选模型 / 提供商 / 凭据（含 OAuth vault 优先），
  /// 额外透传 tools 并解析 tool_calls；失败一律 ok:false，绝不伪造。
  Future<Map<String, dynamic>> _subAgentUpstreamOnce(
      List<Map<String, dynamic>> messages,
      List<Map<String, dynamic>>? tools,
      int maxTokens, {
      // v1.4.34 审计 R1：并行委派时绑定专属 Key（Map 形态：kid/realKey/
      // prov/status）。null = 旧版 _pickKey 轮换行为，零回归。
      Map<String, dynamic>? preferKey,
    }) async {
    String model = '';
    Map<String, dynamic>? chosen;
    for (final m in store.models) {
      if (m['on'] == false) continue;
      final id = (m['id'] ?? '').toString();
      if (id.isEmpty) continue;
      model = id;
      chosen = _cfgMap(m);
      break;
    }
    if (model.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': '无可用模型'};
    }
    final provName = (chosen?['prov'] ??
            (store.providers.isNotEmpty ? store.providers.first['name'] : ''))
        .toString();
    if (provName.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': '无可用提供商'};
    }
    final prov = _providerOf(provName);
    final base = (prov?['base'] ?? '').toString();
    if (base.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': '提供商未配置 base'};
    }
    final key = preferKey ?? _pickKey(provName);
    if (key == null) {
      return <String, dynamic>{'ok': false, 'error': '无可用 Key / OAuth token'};
    }
    final protocol = resolveProtocol(prov?['protocol']);
    final spec = buildUpstreamRequest(
      protocol: protocol,
      base: base,
      apiKey: await _effectiveApiKey(
          provName, (key['realKey'] ?? '').toString()),
      model: model,
      messages: messages,
      stream: false,
      temperature: 0.2,
      maxTokens: maxTokens,
      tools: tools,
    );
    // v1.4.34 审计 M5：工具补全路径同走全局代理（与主路径 _http 一致）。
    final client = _http;
    try {
      final rq = await client
          .openUrl(spec.method, spec.uri)
          .timeout(const Duration(seconds: 15));
      spec.headers.forEach((k, v) => rq.headers.set(k, v));
      rq.add(utf8.encode(spec.body));
      final rs = await rq.close().timeout(const Duration(seconds: 60));
      if (rs.statusCode != 200) {
        return <String, dynamic>{
          'ok': false,
          'error': '上游 HTTP ${rs.statusCode}',
        };
      }
      final j = jsonDecode(await rs.transform(utf8.decoder).join());
      if (j is! Map) {
        return <String, dynamic>{'ok': false, 'error': '上游响应不是 JSON 对象'};
      }
      final d = decodeNonStreamResponse(protocol, Map<String, dynamic>.from(j));
      final calls = d['tool_calls'];
      return <String, dynamic>{
        'ok': true,
        'content': (d['content'] ?? '').toString(),
        'tool_calls': calls is List
            ? calls
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
            : <Map<String, dynamic>>[],
      };
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': '子 Agent 上游异常：$e'};
    }
    // v1.4.34 M5：client 复用 _http 单例——不再逐次 close（连接池由单例管理）。
  }

  // ==================== v1.4.34 审计 R1：多-Key 子 Agent 并行调度 ====================

  /// R1：为 n 个并行子 Agent 均分可用 Key。
  ///
  /// 免费站点对每个 API key 单独限流（审计 R1 背景）——并行子 Agent 若全
  /// 打同一 Key 必触发限流。分配策略：
  /// 1. 取该提供商下 status=available 的 Key 池；
  /// 2. Round-Robin：第 i 个子 Agent 拿 pool[i % pool.length]——Key 数
  ///    足够时各持一 Key（互不重叠）；Key 不足时自动循环复用（R1 需求 ③：
  ///    允许部分 Key 重复使用），复用信息随返回值透出（keys_reused: true）。
  /// 3. 池空 → 空列表（调用方如实降级，不伪造 Key）。
  ///
  /// 返回长度恒等于 agentCount 的 Key 列表（元素为 store.keys 的直接引用，
  /// req 计数与限流状态由 _subAgentUpstreamOnce 的使用路径自然维护）。
  List<Map<String, dynamic>> _assignKeysForAgents(String prov, int agentCount) {
    if (agentCount <= 0) return <Map<String, dynamic>>[];
    _recoverCooling();
    final pool = store.keys
        .where((k) => k['status'] == 'available' && k['prov'] == prov)
        .toList();
    if (pool.isEmpty) {
      // 池空：返回空列表——调用方（delegateParallel）逐子项回落
      // _pickKey（含 OAuth 虚拟 Key），与既有单委派降级行为一致。
      return <Map<String, dynamic>>[];
    }
    // Round-Robin：i % pool.length。Key 多时不重叠，Key 少时循环复用。
    return [
      for (var i = 0; i < agentCount; i++) pool[i % pool.length],
    ];
  }

  /// R1：多-Key 并行委派——多个子 Agent 各持专属 Key 同时执行。
  ///
  /// 对标审计 R1：免费站每 Key 独立限流，需「并行子 Agent 各持不同 Key」
  /// 才能跑满速度。实现：
  /// 1. [tasks] 每项 {agent_id?, task, context?}——agent_id 缺省走
  ///    planDelegation 自动匹配（与单委派同源）；
  /// 2. `_assignKeysForAgents` 按子 Agent 数均分 Key（不足循环复用）；
  /// 3. `Future.wait` 并行执行 delegateToSubAgent（各自绑定 Key）；
  /// 4. 逐项归并：单 Agent 失败不影响其他（子项带 ok/error），整体
  ///    ok=有任一成功即 true，summary 如实标注失败数；
  /// 5. 并发上限 `v1428.sub_agent_parallel.maxConcurrent`（缺省 4，0=不限），
  ///    超出分批执行（同一批内各持不同 Key）。
  ///
  /// 全 IO 容错：上游异常逐项捕获（delegateToSubAgent 内部已 try），本层
  /// 只做调度与归并，绝不因单项失败整体伪造成功。
  Future<Map<String, dynamic>> delegateParallel({
    required List<Map<String, dynamic>> tasks,
    int depth = 0,
    List<String> chain = const <String>[],
    int maxDepth = 3,
    bool Function()? isCancelled,
  }) async {
    final started = DateTime.now().millisecondsSinceEpoch;
    // 1. 参数校验：空任务列表如实拒绝（不伪造"0 个成功"）。
    final clean = <Map<String, dynamic>>[];
    for (final t in tasks) {
      final taskText = (t['task'] ?? t['prompt'] ?? '').toString().trim();
      if (taskText.isEmpty) continue;
      clean.add(<String, dynamic>{
        'agent_id': (t['agent_id'] ?? t['agentId'] ?? t['id'] ?? '')
            .toString()
            .trim(),
        'task': taskText,
        'context': t['context']?.toString(),
      });
    }
    if (clean.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '任务列表为空或全部缺少 task 字段（不伪造结果）',
      };
    }
    // 2. 注册表非空校验（与单委派同源）。
    final specs = <SubAgentSpec>[];
    final raw = _v1428Extras()['sub_agents'];
    if (raw is List) {
      for (final m in raw) {
        final s = parseSubAgentSpec(m);
        if (s != null) specs.add(s);
      }
    }
    if (specs.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '尚未注册任何子 Agent（/api/agents 可新增）',
      };
    }
    // 3. 并发上限（v1428.sub_agent_parallel.maxConcurrent，缺省 4）。
    final pc = _cfgMap(_v1428Extras()['sub_agent_parallel']);
    var maxConc = ((pc['maxConcurrent'] ?? 4) as num?)?.toInt() ?? 4;
    if (maxConc < 0) maxConc = 0; // 0 = 不限
    // 4. 目标提供商（与 _subAgentUpstreamOnce 同源：首个可用模型 → prov）。
    String provName = '';
    for (final m in store.models) {
      if (m['on'] == false) continue;
      final id = (m['id'] ?? '').toString();
      if (id.isEmpty) continue;
      provName = (m['prov'] ??
              (store.providers.isNotEmpty
                  ? store.providers.first['name']
                  : ''))
          .toString();
      break;
    }
    // 5. 分批并行执行：批内各持不同 Key（Key 不足自动循环复用）。
    final results = <Map<String, dynamic>>[];
    final batches = <List<Map<String, dynamic>>>[];
    if (maxConc == 0) {
      batches.add(clean); // 不限并发：一批全上
    } else {
      for (var i = 0; i < clean.length; i += maxConc) {
        batches.add(clean.sublist(
            i, (i + maxConc) < clean.length ? i + maxConc : clean.length));
      }
    }
    var reused = false;
    for (final batch in batches) {
      if (isCancelled?.call() ?? false) {
        break; // 取消：保留已完成的，未跑的标 skipped_by_cancel
      }
      final keys = provName.isEmpty
          ? <Map<String, dynamic>>[]
          : _assignKeysForAgents(provName, batch.length);
      if (keys.isNotEmpty && keys.length < batch.length) reused = true;
      if (keys.isNotEmpty &&
          keys.toSet().length < keys.length) reused = true;
      // Key 池为空时 keys 全空 → 子项各自回落 _pickKey（含 OAuth 虚拟 Key），
      // 与既有单委派降级行为一致，不伪造 Key。
      final futures = <Future<Map<String, dynamic>>>[];
      for (var i = 0; i < batch.length; i++) {
        final k = keys.isEmpty ? null : keys[i];
        futures.add(delegateToSubAgent(
          agentId: batch[i]['agent_id'] as String,
          task: batch[i]['task'] as String,
          depth: depth,
          chain: chain,
          context: batch[i]['context'] as String?,
          maxDepth: maxDepth,
          isCancelled: isCancelled,
          preferKey: k,
        ));
      }
      final batchResults = await Future.wait(futures);
      results.addAll(batchResults.map((r) => Map<String, dynamic>.from(r)));
    }
    final cancelledEarly = (isCancelled?.call() ?? false) &&
        results.length < clean.length;
    // 6. 归并：单项失败不影响整体（子项带 ok/error），summary 如实。
    final okCount = results.where((r) => r['ok'] == true).length;
    final summaryBuf = StringBuffer();
    for (var i = 0; i < results.length; i++) {
      final r = results[i];
      final agentId = (r['agent_id'] ?? r['agent'] ?? 'agent$i').toString();
      final text = r['ok'] == true
          ? ((r['output'] ?? r['content'] ?? '') as dynamic).toString()
          : '失败：${r['error'] ?? '未知'}';
      summaryBuf.writeln('[$i] $agentId: $text');
    }
    return <String, dynamic>{
      'ok': okCount > 0,
      'summary': summaryBuf.toString(),
      'total': clean.length,
      'succeeded': okCount,
      'failed': results.length - okCount,
      if (results.length < clean.length)
        'skipped_by_cancel': clean.length - results.length,
      if (cancelledEarly) 'cancelled': true,
      'keys_reused': reused,
      'max_concurrent': maxConc,
      'depth': depth,
      'chain': <String>[...chain],
      'elapsed_ms': DateTime.now().millisecondsSinceEpoch - started,
      'results': results,
    };
  }
  // ==================== v1.4.34 审计 B1：视觉 GUI 自动化代理循环 ====================
  /// B1：observe → decide → act 多步设备操作代理（对标 Operit PhoneAgent）。
  ///
  /// 复用子 Agent 上游链路（_subAgentUpstreamOnce）+ 主循环真执行链路
  /// （_runTool bridge）：每轮把「上轮工具结果」灌回 messages 让模型决策
  /// 下一动作，直到模型输出 DONE / 达到轮数上限 / 取消。所有失败如实
  /// 返回，绝不伪造「已点击/已完成」。
  Future<Map<String, dynamic>> runPhoneAgent({
    required String task,
    int maxRounds = kPhoneAgentDefaultMaxRounds,
    bool Function()? isCancelled,
  }) async {
    final started = DateTime.now().millisecondsSinceEpoch;
    final rounds = maxRounds.clamp(1, 20);
    final tools = phoneAgentTools(_toolSchemas());
    if (tools.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '设备工具未注册（ui_*/screenshot 声明缺失）',
      };
    }
    // 每轮消息：system（循环协议）+ user（任务 + 上轮观察结果累积）。
    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': phoneAgentPrompt(task, maxRounds: rounds)},
      {'role': 'user', 'content': '任务：$task\n请开始第 1 轮观察。'},
    ];
    final trace = <String>[];
    var done = false;
    var doneText = '';
    var usedRounds = 0;
    var stopReason = 'unknown';
    for (var round = 0; round < rounds; round++) {
      usedRounds = round + 1;
      if (isCancelled?.call() ?? false) {
        stopReason = 'cancelled';
        break;
      }
      final resp = await _subAgentUpstreamOnce(messages, tools, 2048);
      if (resp['ok'] != true) {
        return <String, dynamic>{
          'ok': false,
          'error': 'Phone Agent 上游补全失败：${resp['error'] ?? '未知原因'}'
              '（已完成 ${usedRounds - 1} 轮，未伪造后续）',
          'rounds_used': usedRounds - 1,
          'trace': trace,
          'stop_reason': 'upstream_error',
        };
      }
      final action = parsePhoneAgentAction(resp['content'],
          toolCalls: (resp['tool_calls'] as List?)?.cast<Map<String, dynamic>>());
      done = action['done'] as bool;
      doneText = (action['done_text'] ?? '').toString();
      final thought = (action['thought'] ?? '').toString();
      final toolName = (action['tool_name'] ?? '').toString();
      if (done) {
        stopReason = 'done';
        break;
      }
      // 终止判定（轮数上限）
      if (!shouldContinuePhoneLoop(
          round: round, maxRounds: rounds, done: done)) {
        stopReason = phoneAgentStopReason(
            done: done, round: round, maxRounds: rounds);
        break;
      }
      if (toolName.isEmpty) {
        // 模型只输出了思考没给行动：把思考灌回，请求明确行动。
        messages.add(<String, dynamic>{
          'role': 'assistant',
          'content': thought,
        });
        messages.add(<String, dynamic>{
          'role': 'user',
          'content': '（第 ${round + 1} 轮只有思考没有行动。'
              '请调用一个工具，或输出 DONE: 汇报完成/失败。）',
        });
        trace.add('R$round △ 无行动（thought 已回灌）');
        continue;
      }
      if (!kPhoneAgentTools.contains(toolName)) {
        // 白名单外工具：如实拒绝并告知可用工具（不扩大权限）。
        messages.add(<String, dynamic>{
          'role': 'user',
          'content': '工具「$toolName」不在 Phone Agent 白名单内'
              '（可用：${kPhoneAgentTools.join(' / ')}）。请换用白名单工具。',
        });
        trace.add('R$round ✗ $toolName（白名单外，已拒绝）');
        continue;
      }
      // 真执行（复用主循环 _runTool bridge 链路）
      final r = await _runTool(toolName,
          Map<String, dynamic>.from(action['tool_args'] as Map));
      trace.add(phoneAgentLogLine(round, toolName, r, thought: thought));
      // 工具结果回灌（截断防超长——截图 base64 等大结果只保留摘要）
      var resultText = (r['output'] ?? '').toString();
      if (resultText.length > 4000) {
        resultText = '${resultText.substring(0, 4000)}…（已截断）';
      }
      messages.add(<String, dynamic>{
        'role': 'assistant',
        'content': null,
        'tool_calls': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'pa-$round',
            'type': 'function',
            'function': <String, dynamic>{
              'name': toolName,
              'arguments': jsonEncode(action['tool_args']),
            },
          },
        ],
      });
      messages.add(<String, dynamic>{
        'role': 'tool',
        'tool_call_id': 'pa-$round',
        'content': resultText,
      });
    }
    return <String, dynamic>{
      'ok': done,
      'done': done,
      'report': doneText,
      'task': task,
      'rounds_used': usedRounds,
      'stop_reason': done ? 'done' : (stopReason == 'unknown' ? 'max_rounds' : stopReason),
      'trace': trace,
      'elapsed_ms': DateTime.now().millisecondsSinceEpoch - started,
      if (!done)
        'error': done
            ? ''
            : 'Phone Agent 未在 $rounds 轮内完成任务'
              '（stop_reason=$stopReason，轨迹见 trace，未伪造完成）',
    };
  }
  // ==================== v1.4.34 审计 D2：记忆自动巩固调度 ====================
  /// D2：跑一轮记忆巩固（定时器或 REST 手动触发共用）。
  ///
  /// 流程：读配置（extras.v1428.memory_consolidation）→ 调度判定 →
  /// 选定活跃会话 → 切待巩固片段 → LLM 抽取实体/关系 → 容错解析 →
  /// 增量合并进 memory_graph → 更新 last_run/last_count → 落库。
  /// 每一步失败如实返回，绝不伪造「已巩固」。
  Future<Map<String, dynamic>> runMemoryConsolidation() async {
    final cfg = consolidationConfig(_v1428Extras());
    // 选巩固目标会话：配置指定 conversation_id 优先；否则取消息最多的会话
    final convId = (cfg['conversation_id'] ?? '').toString();
    Map<String, dynamic>? conv;
    if (convId.isNotEmpty) {
      conv = store.convById(convId);
    } else {
      for (final c in store.conversations) {
        final m = c['messages'];
        final n = m is List ? m.length : 0;
        final best = conv == null
            ? 0
            : ((conv['messages'] as List?) ?? const []).length;
        if (n > best) conv = c;
      }
    }
    if (conv == null) {
      return <String, dynamic>{
        'ok': false,
        'error': '无可巩固会话（库为空）',
      };
    }
    final messages = (conv['messages'] as List?) ?? const [];
    if (!shouldRunConsolidation(
        config: cfg, now: DateTime.now(), messageCount: messages.length)) {
      return <String, dynamic>{
        'ok': false,
        'error': '调度判定未通过（未启用 / 未到期 / 无新消息）',
        'config': cfg,
      };
    }
    // 切片段 + 拼对话文本
    final targets = buildConsolidationTargets(messages: messages, config: cfg);
    final sb = StringBuffer();
    for (final m in targets) {
      final role = (m['role'] ?? '').toString();
      final content = (m['content'] ?? m['thinking'] ?? '').toString();
      if (content.isEmpty) continue;
      sb.writeln('$role: $content');
    }
    final text = sb.toString();
    if (text.trim().isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '待巩固片段为空（无可抽取内容）',
      };
    }
    // LLM 抽取（复用真实上游链路）
    final out = await _callUpstreamOnce(
      [
        {'role': 'system', 'content': '你是严谨的信息抽取器，只输出 JSON。'},
        {
          'role': 'user',
          'content': consolidatorPrompt(
              text.length > 12000 ? '${text.substring(0, 12000)}…' : text),
        },
      ],
      2048,
      temperature: 0.1,
    );
    if (out == null || out.trim().isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '巩固上游调用失败（无可用模型/Key 或上游异常）',
      };
    }
    // 容错解析 + 增量合并
    final extraction = parseConsolidatorResult(out);
    if ((extraction['parse_error'] ?? '') != '') {
      return <String, dynamic>{
        'ok': false,
        'error': 'LLM 输出解析失败：${extraction['parse_error']}',
        'raw': out.length > 200 ? '${out.substring(0, 200)}…' : out,
      };
    }
    final e = _v1428Extras();
    final graph = (e['memory_graph'] is Map)
        ? Map<String, dynamic>.from(e['memory_graph'] as Map)
        : <String, dynamic>{'nodes': <dynamic>[], 'edges': <dynamic>[]};
    final stats = mergeIntoGraph(graph, extraction);
    // 更新配置：last_run / last_count
    final newCfg = Map<String, dynamic>.from(cfg);
    newCfg['last_run'] = DateTime.now().toIso8601String();
    newCfg['last_count'] = messages.length;
    newCfg['last_result'] = stats;
    e['memory_consolidation'] = newCfg;
    e['memory_graph'] = graph;
    store.config['extras'] = _mergeExtrasBack(e);
    store.markDirty();
    return <String, dynamic>{
      'ok': true,
      'conversation': (conv['id'] ?? '').toString(),
      'messages_seen': targets.length,
      'entities': (extraction['entities'] as List).length,
      'relations': (extraction['relations'] as List).length,
      'skipped': extraction['skipped'],
      'graph': stats,
    };
  }
  /// _v1428Extras 返回的是顶层 Map 的 live view；此辅助保证 extras 写回结构正确。
  Map<String, dynamic> _mergeExtrasBack(Map<String, dynamic> v1428) {
    final extras = store.config['extras'];
    if (extras is Map) {
      final m = Map<String, dynamic>.from(extras);
      m['v1428'] = v1428;
      return m;
    }
    return <String, dynamic>{'v1428': v1428};
  }
  /// v1.4.28 P2-3 / v1.4.33 P1-8：真实子 Agent 委派「多轮工具循环」。
  ///
  /// 流程：读注册表 → 选 Agent（显式 id 或 planDelegation 关键词匹配）→
  /// validateDelegation 防循环/深度 → buildDelegationMessages 隔离上下文 →
  /// filterSubAgentTools 裁剪工具集 → 循环「上游带 tools 请求 → 真执行
  /// _runTool（复用主循环工具集）→ tool 结果回灌 → 再问上游」→
  /// mergeDelegationResult 归并。
  ///
  /// 相比 v1.4.28 单次补全，本版具备：真工具集、多轮、depth+1 递归、
  /// chain 防环、取消、轮次上限、权限裁剪、执行日志。任何一步失败都如实
  /// 返回 ok:false，绝不伪造子 Agent 输出。
  /// v1.4.34 审计 R1：[preferKey] 并行委派时绑定专属 Key——每个子 Agent
  /// 固定用分配的 Key 跑完所有轮次（免费站每 Key 独立限流，并行子 Agent
  /// 各持一 Key 才能跑满不触发限流）。缺省 null 时行为与旧版逐字一致
  /// （_pickKey 轮换），零回归。
  Future<Map<String, dynamic>> delegateToSubAgent({
    required String agentId,
    required String task,
    required int depth,
    List<String> chain = const <String>[],
    String? context,
    int maxDepth = 3,
    bool Function()? isCancelled,
    // v1.4.34 审计 R1：并行委派时由 _assignKeysForAgents 分配的专属 Key
    //（kid/realKey/prov Map 形态，直接透传 _subAgentUpstreamOnce）。
    Map<String, dynamic>? preferKey,
    // v5 审计 P2-1：子代理内部多轮过程可见——onEvent 转发（sa_ 前缀区分
    // 外层 delegate 工具卡与子代理内部轮事件；null = 无监听零回归）。
    void Function(Map<String, dynamic> event)? onEvent,
  }) async {
    final started = DateTime.now().millisecondsSinceEpoch;
    // v5 审计 P0-1：子会话化——委派开始即建子会话（parent=主会话 id，
    // 经 Zone 读当前请求 convId；REST 直调/无 Zone 时 parent 留空），
    // 每轮对话与工具执行落库（对话历史可回看）。
    final parentConvId = currentLlmContext()?.convId ?? '';
    final subConv = sas.createSubAgentConversation(store,
        parentConvId: parentConvId, agentId: agentId, task: task, depth: depth);
    final subConvId = (subConv['id'] ?? '').toString();
    void subEvent(Map<String, dynamic> e) => onEvent?.call(e);
    final specs = <SubAgentSpec>[];
    final raw = _v1428Extras()['sub_agents'];
    if (raw is List) {
      for (final m in raw) {
        final s = parseSubAgentSpec(m);
        if (s != null) specs.add(s);
      }
    }
    if (specs.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '尚未注册任何子 Agent（/api/agents 可新增）',
      };
    }
    final chosenId = agentId.isNotEmpty ? agentId : (planDelegation(task, specs) ?? '');
    if (chosenId.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '没有匹配到可处理该任务的子 Agent（未随机挑选、未伪造）',
      };
    }
    final check = validateDelegation(
        parentId: chain.isEmpty ? 'main' : chain.last,
        childId: chosenId,
        depth: depth,
        maxDepth: maxDepth,
        chain: chain);
    if (check['ok'] != true) {
      return <String, dynamic>{'ok': false, 'error': '委派被拒绝：${check['reason']}'};
    }
    final spec = specs.firstWhere(
      (s) => s.id == chosenId,
      orElse: () => specs.first,
    );
    final allowed = spec.tools.where((t) => isToolAllowed(spec, t)).toList();
    final tools = filterSubAgentTools(_toolSchemas(), spec,
        allowDelegate: depth + 1 <= maxDepth && isToolAllowed(spec, 'delegate_agent'));
    final messages = buildDelegationMessages(
        task: task, spec: spec, context: context);
    final maxRounds =
        ((_cfgMap(store.config['agent'])['tool_rounds'] ?? kSubAgentDefaultMaxRounds) as num)
            .toInt()
            .clamp(1, 8);
    final executed = <String>[];
    var finalText = '';
    var stopReason = 'unknown';
    var usedRounds = 0;
    try {
      for (var round = 0; round < maxRounds; round++) {
        usedRounds = round + 1;
        final cancelled = isCancelled?.call() ?? false;
        if (cancelled) {
          stopReason = 'cancelled';
          sas.finishSubAgentConversation(store, subConvId,
              ok: false,
              rounds: usedRounds,
              elapsedMs: DateTime.now().millisecondsSinceEpoch - started,
              summary: '子 Agent 执行被取消');
          return <String, dynamic>{
            'ok': false,
            'error': '子 Agent 执行被取消',
            'cancelled': true,
            'depth': depth,
            'chain': <String>[...chain, chosenId],
            'loop_rounds': usedRounds,
            'executed_tools': executed,
          };
        }
        final resp = await _subAgentUpstreamOnce(messages, tools, 4096,
            preferKey: preferKey);
        // v5 审计 P0-1：子代理每轮上游回复落库（对话历史可回看）。
        sas.appendSubAgentTurn(store, subConvId,
            role: 'assistant',
            content: (resp['content'] ?? '').toString(),
            type: 'sub_round');
        // v5 审计 P2-1：每轮事件转发（含纯文本轮——单轮直答也有 sa_round
        // 供前端展示子代理活动心跳）。
        subEvent(<String, dynamic>{
          'type': 'sa_round',
          'sub_conv_id': subConvId,
          'round': round,
          'content': (resp['content'] ?? '').toString(),
          'tool_call_count': (resp['tool_calls'] as List?)?.length ?? 0,
        });
        if (resp['ok'] != true) {
          sas.finishSubAgentConversation(store, subConvId,
              ok: false,
              rounds: usedRounds,
              elapsedMs: DateTime.now().millisecondsSinceEpoch - started,
              summary: '上游补全失败：${resp['error'] ?? '未知原因'}');
          return <String, dynamic>{
            'ok': false,
            'error': '子 Agent 上游补全失败：${resp['error'] ?? '未知原因'}（未伪造结果）',
            'depth': depth,
            'chain': <String>[...chain, chosenId],
            'loop_rounds': usedRounds,
            'executed_tools': executed,
          };
        }
        final calls = resp['tool_calls'] as List;
        finalText = (resp['content'] ?? '').toString();
        if (!shouldContinueSubAgentLoop(
            round: round,
            maxRounds: maxRounds,
            toolCallCount: calls.length,
            cancelled: cancelled)) {
          stopReason = subAgentStopReason(
              cancelled: cancelled,
              toolCallCount: calls.length,
              round: round,
              maxRounds: maxRounds,
              content: finalText);
          if (calls.isNotEmpty) {
            // 达到轮次上限仍有未执行工具调用：如实标注，不假装已完成。
            sas.finishSubAgentConversation(store, subConvId,
                ok: false,
                rounds: usedRounds,
                elapsedMs: DateTime.now().millisecondsSinceEpoch - started,
                summary: '达到最大工具轮数 $maxRounds，仍有未处理工具调用');
            return <String, dynamic>{
              'ok': false,
              'error': '子 Agent 达到最大工具轮数 $maxRounds，仍有未处理工具调用',
              'depth': depth,
              'chain': <String>[...chain, chosenId],
              'loop_rounds': usedRounds,
              'executed_tools': executed,
              'stop_reason': stopReason,
            };
          }
          break;
        }
        final pending = <Map<String, dynamic>>[];
        final results = <Map<String, dynamic>>[];
        for (var i = 0; i < calls.length; i++) {
          final c = calls[i] as Map<String, dynamic>;
          final name = (c['name'] ?? '').toString();
          final args = c['args'] is Map
              ? Map<String, dynamic>.from(c['args'] as Map)
              : <String, dynamic>{};
          final id = subAgentCallId(round, i);
          pending.add(<String, dynamic>{'id': id, 'name': name, 'args': args});
          if (!isToolAllowed(spec, name)) {
            results.add(<String, dynamic>{
              'id': id,
              'content': '工具「$name」被子 Agent 权限裁剪，未执行',
            });
            continue;
          }
          if (name == 'delegate_agent') {
            // 真递归：depth+1、chain 追加当前 Agent、context 传本轮摘要。
            // R1：递归委派继承父 Agent 的专属 Key（同 Agent 树共享 Key
            // 限额，避免父子并发抢占不同 Key 造成超限）。
            // v5 审计 P2-1：内部轮事件转发（sa_ 前缀）。
            subEvent(<String, dynamic>{
              'type': 'sa_tool_call',
              'sub_conv_id': subConvId,
              'round': round,
              'name': name,
              'id': id,
            });
            final sub = await delegateToSubAgent(
              agentId: (args['agent_id'] ?? args['agentId'] ?? args['id'] ?? '')
                  .toString(),
              task: (args['task'] ?? args['prompt'] ?? '').toString(),
              depth: depth + 1,
              chain: <String>[...chain, chosenId],
              context: finalText.trim().isNotEmpty ? finalText : task,
              maxDepth: maxDepth,
              isCancelled: isCancelled,
              preferKey: preferKey,
              onEvent: onEvent,
            );
            executed.add('delegate_agent(depth=${depth + 1})');
            results.add(<String, dynamic>{
              'id': id,
              'content': jsonEncode(sub),
            });
            continue;
          }
          // 复用主循环工具集：与父 Agent 完全同一套真执行路径。
          // v5 审计 P2-1：内部轮事件转发（sa_ 前缀 + 子会话消息落库）。
          subEvent(<String, dynamic>{
            'type': 'sa_tool_call',
            'sub_conv_id': subConvId,
            'round': round,
            'name': name,
            'id': id,
          });
          final r = await _runTool(name, args);
          executed.add(name);
          sas.appendSubAgentTurn(store, subConvId,
              role: 'tool',
              content: '$name → ${(r['output'] ?? '').toString()}',
              type: 'sub_tool');
          subEvent(<String, dynamic>{
            'type': 'sa_tool_result',
            'sub_conv_id': subConvId,
            'round': round,
            'name': name,
            'id': id,
            'success': r['success'] == true,
            'output': (r['output'] ?? '').toString(),
          });
          results.add(<String, dynamic>{
            'id': id,
            'content': (r['output'] ?? '').toString(),
          });
        }
        messages.add(subAgentToolCallMessage(pending));
        for (final r in results) {
          messages.add(subAgentToolResultMessage(
              r['id'] as String, r['content'] as String));
        }
      }
      if (finalText.trim().isEmpty) {
        sas.finishSubAgentConversation(store, subConvId,
            ok: false,
            rounds: usedRounds,
            elapsedMs: DateTime.now().millisecondsSinceEpoch - started,
            summary: '子 Agent 未产出内容');
        return <String, dynamic>{
          'ok': false,
          'error': '子 Agent 未产出内容（未伪造结果）',
          'depth': depth,
          'chain': <String>[...chain, chosenId],
          'loop_rounds': usedRounds,
          'executed_tools': executed,
        };
      }
      final elapsed = DateTime.now().millisecondsSinceEpoch - started;
      sas.finishSubAgentConversation(store, subConvId,
          ok: true,
          rounds: usedRounds,
          elapsedMs: elapsed,
          summary: finalText);
      final merged = mergeDelegationResult(
        agentId: chosenId,
        task: task,
        ok: true,
        output: finalText,
        elapsedMs: elapsed,
      )..addAll(<String, dynamic>{
          'allowed_tools': allowed,
          'depth': depth,
          'chain': <String>[...chain, chosenId],
          'loop_rounds': usedRounds,
          'executed_tools': executed,
          'tools_available': tools.length,
          'stop_reason': stopReason,
          'mode': 'multi_round_tool_loop',
          // v5 审计 P0-1：子会话 id 随结果返回（前端侧栏树挂子会话用）。
          'sub_conv_id': subConvId,
        });
      return merged;
    } catch (e) {
      sas.finishSubAgentConversation(store, subConvId,
          ok: false,
          rounds: usedRounds,
          elapsedMs: DateTime.now().millisecondsSinceEpoch - started,
          summary: '子 Agent 执行异常：$e');
      return <String, dynamic>{'ok': false, 'error': '子 Agent 执行异常：$e'};
    }
  }

  /// v1.4.28 P2-12：工具测试器的公开真实执行入口。
  /// 只分派「纯函数/只读」工具（v1.4.27 的 13 个 advanced + v1.4.28 的 6 个），
  /// 明确拒绝有副作用的文件/终端/桥接工具——避免测试器误触发删除/执行。
  /// 供 ApiV1428 的 `/api/tools/run` 调用；失败如实返回，不伪造结果。
  Future<Map<String, dynamic>> runToolForTester(
      String name, Map<String, dynamic> args) async {
    try {
      if (_advancedToolNames.contains(name)) {
        return await _runAdvancedTool(name, args);
      }
      if (v1428ToolNames.contains(name)) {
        final out = await _runV1428Tool(name, args);
        return <String, dynamic>{
          'success': !out.startsWith('错误'),
          'output': out,
        };
      }
      return <String, dynamic>{
        'success': false,
        'output': '工具测试器仅支持纯函数/只读工具；「$name」有副作用或未注册，拒绝试跑',
      };
    } catch (e) {
      return <String, dynamic>{'success': false, 'output': '执行失败: $e'};
    }
  }

  /// v1.4.0：桥接工具执行（发前端 MethodChannel，等待 bridge_result）。
  /// v1.4.30：并行对话时优先取本请求 Zone 内的 bridge（见 kBridgeZoneKey），
  /// 避免多流并发时后发请求覆盖先发请求的桥接回调；无 Zone 时读实例字段，
  /// 旧单流行为不变。
  Future<Map<String, dynamic>> _bridgeTool(
      String tool, Map<String, dynamic> args) async {
    final zoned = Zone.current[kBridgeZoneKey];
    final b = zoned is Future<Map<String, dynamic>> Function(
            String, Map<String, dynamic>)
        ? zoned
        : bridge;
    if (b == null) {
      return {'success': false, 'output': '原生桥接不可用（前端未连接 WS）'};
    }
    return b(tool, args);
  }

  /// v1.4.0：zip 打包（archive 库，工作区内）
  Map<String, dynamic> _zipFiles(Map<String, dynamic> args) {
    try {
      final paths = (args['paths'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      final out = _safePath((args['output'] ?? 'archive.zip').toString());
      final encoder = ZipFileEncoder();
      encoder.create(out);
      var n = 0;
      for (final p in paths) {
        final t = _safePath(p);
        final e = FileSystemEntity.typeSync(t);
        if (e == FileSystemEntityType.directory) {
          encoder.addDirectory(Directory(t));
        } else if (e == FileSystemEntityType.file) {
          encoder.addFile(File(t));
        }
        n++;
      }
      encoder.close();
      return {'success': true, 'output': '已打包 $n 项 → $out'};
    } catch (e) {
      return {'success': false, 'output': '打包失败: $e'};
    }
  }

  /// v1.4.0：zip 解压（archive 库，工作区内）
  Map<String, dynamic> _unzipFiles(Map<String, dynamic> args) {
    try {
      final zip = File(_safePath((args['file'] ?? '').toString()));
      if (!zip.existsSync()) return {'success': false, 'output': 'zip 文件不存在'};
      final dest = _safePath((args['dest'] ?? 'unpacked').toString());
      Directory(dest).createSync(recursive: true);
      final arc = ZipDecoder().decodeBytes(zip.readAsBytesSync());
      extractArchiveToDiskSync(arc, dest);
      return {'success': true, 'output': '已解压 ${arc.length} 项 → $dest'};
    } catch (e) {
      return {'success': false, 'output': '解压失败: $e'};
    }
  }

  Map<String, dynamic> _parseArgs(String raw) {
    if (raw.trim().isEmpty) return const {};
    try {
      final d = jsonDecode(raw);
      if (d is Map) return Map<String, dynamic>.from(d);
    } catch (_) {}
    return {'raw': raw};
  }

  /// v1.4.0：工作区/终端前置校验的统一提示
  Map<String, dynamic> _needWorkspace() => {
        'success': false,
        'output': '未绑定工作区：请在聊天界面点输入框旁的工作区按钮绑定后重试。'
            '（未绑定工作区时 AI 不可调用工作区工具）'
      };
  Map<String, dynamic> _needTerminal() => {
        'success': false,
        'output': '终端未配置：请先到「设置 → 终端」选择 Termux 或下载内置终端。'
            '（终端未配置时 AI 不可调用终端工具）'
      };

  /// 执行工具（默认全集；沙箱：文件路径必须落在工作区内）
  /// v1.4.2：需要用户确认的写操作/危险工具清单
  static const _confirmTools = {
    'terminal', 'execute_shell', // 终端命令（可执行任意操作）
    'write_file', 'delete_file', 'move_file', 'copy_file', 'mkdir',
    'unzip_file', 'zip_files', // 文件系统写操作
    'open_app', 'press_key', 'input_text', 'tap', 'swipe', // 设备操控
    'notify', 'install_apk',
  };

  bool _needsConfirm(String tool) {
    final agent = _cfgMap(store.config['agent']);
    final cfg = agent['tool_permissions'];
    if (cfg == null) {
      // 未配置新策略 → 沿用 v1.4.24 旧行为（写操作集合 + 一次性弹窗）
      if (!_confirmTools.contains(tool)) return false;
      return (agent['tool_confirm'] ?? true) == true;
    }
    return ToolPermissionSet.fromConfig(cfg)
        .needsConfirm(tool, isWrite: isWriteTool(tool));
  }

  /// v1.4.25：deny 策略直接拒绝，不弹窗、不执行（回灌说明给模型）。
  bool _isToolDenied(String tool) {
    final agent = _cfgMap(store.config['agent']);
    final cfg = agent['tool_permissions'];
    if (cfg == null) return false;
    return ToolPermissionSet.fromConfig(cfg)
        .isDenied(tool, isWrite: isWriteTool(tool));
  }

  /// 本会话内用户已选「总是允许」的工具
  final Set<String> _confirmSession = {};
  bool _confirmAllowed(String tool) => _confirmSession.contains(tool);

  Future<Map<String, dynamic>> _runTool(
      String name, Map<String, dynamic> args) async {
    try {
      // ============ v5 S-3：CLI 模式隐藏工具拦截 ============
      // 声明层已收窄（_toolSchemas 只出 search/proxy），模型不该直接调到
      // 隐藏工具；直调时如实引导走 proxy，不冒充执行。proxy 转发路径
      // （_cliProxyForwarding）豁免——那是隐藏工具的合法入口。
      if (_cliProxyForwarding == false &&
          cliToolModeEnabled(_cfgMap(store.config['agent'])) &&
          !kCliReservedProxyTargets.contains(name) &&
          name != 'package_proxy' &&
          _cliHiddenCatalog().any((e) => e.targetToolName == name)) {
        return {
          'success': false,
          'output': cliTopLevelRestrictionMessage(name),
        };
      }
      // ============ v1.4.25：逐工具三档权限（deny 直接拒绝，不弹窗）============
      if (_isToolDenied(name)) {
        return {
          'success': false,
          'output': '工具「$name」已被权限策略禁止'
              '（设置 → 扩展功能 → 工具权限 中可改为允许 / 每次询问）。'
              '请勿重复尝试该工具。',
        };
      }
      // v1.4.33 P1-10：活跃 Skill 的 allowed-tools 执行期裁剪。
      // 默认未激活 → 返回 null，既有 900+ 工具行为逐字不变（G4 别修坏）。
      final skillDenial = activeSkillGuard.denial(name);
      if (skillDenial != null) return skillDenial;
      // ============ v1.4.11：内置扩展插件门控（Skills 页 → 插件 tab）============
      // 插件关闭时对应工具不执行（回灌说明给模型，不静默失败）。
      final pid = SkillRepo.pluginOfTool(name);
      if (pid != null && !SkillRepo.pluginEnabled(store, pid)) {
        return {
          'success': false,
          'output': '插件「${SkillRepo.nameOf(pid)}」当前未启用'
              '（设置 → Skills 和插件 → 插件 中开启后重试）。',
        };
      }
      // ============ v1.4.2：工具执行确认门控（工具执行确认门控）============
      // 写操作/危险工具在执行前经前端确认弹窗（允许/拒绝/本会话总是允许）；
      // 拒绝 → 工具结果为拒绝说明（回灌给模型），不执行。
      if (_needsConfirm(name) && !_confirmAllowed(name)) {
        final r = await _bridgeTool('tool_confirm', {
          'tool': name,
          'args': args,
        });
        if (r['success'] != true) {
          return {
            'success': false,
            'output': '用户拒绝了本次 ${name} 工具执行。请继续其他工作，'
                '不要重复尝试相同操作。',
          };
        }
        if ((r['output'] ?? '') == 'always') {
          _confirmSession.add(name); // 本会话内不再询问
        }
      }
      // —— 桥接类（前端 MethodChannel 执行）——
      const bridged = {
        'device_info': 'device_info',
        'battery_status': 'battery_status',
        'clipboard_read': 'clipboard_read',
        'clipboard_write': 'clipboard_write',
        'show_toast': 'show_toast',
        'notify': 'notify',
        'press_key': 'press_key',
        'open_app': 'open_app',
        'list_installed_apps': 'list_installed_apps',
        'input_text': 'input_text',
        'tap': 'tap',
        'swipe': 'swipe',
        // v1.4.33 P0-2/3：无障碍 / 截屏 / 悬浮窗 / QuickJS（新原生通道）。
        // 前端按工具名路由到对应 MethodChannel；a11y 失败时仅对
        // tap/swipe/press_key 回落既有 su 链路，绝不修坏旧设备工具。
        'ui_tree_dump': 'ui_tree_dump',
        'ui_click_text': 'ui_click_text',
        'ui_scroll': 'ui_scroll',
        'screenshot': 'screenshot',
        'overlay_show': 'overlay_show',
        'overlay_hide': 'overlay_hide',
        'overlay_update': 'overlay_update',
        'js_eval': 'js_eval',
        // v1.4.33 P0-5：浏览器 Agent（WebView 页面动作，经 /api/browser/* 校验）。
        'browser_navigate': 'browser_navigate',
        'browser_click': 'browser_click',
        'browser_scroll': 'browser_scroll',
        'browser_extract': 'browser_extract',
        'browser_screenshot': 'browser_screenshot',
        // v1.4.34 审计 B10：浏览器深度工具七件套。
        'browser_evaluate': 'browser_evaluate',
        'browser_type': 'browser_type',
        'browser_hover': 'browser_hover',
        'browser_drag': 'browser_drag',
        'browser_console': 'browser_console',
        'browser_network': 'browser_network',
        'browser_dialog': 'browser_dialog',
        // v3 审计报告不完整#2（第六十六批）：补 8 工具（fill_form/
        // select_option/file_upload/run_code/wait_for/resize/
        // network_requests/tabs），同样经浏览器 Agent 页面执行。
        'browser_fill_form': 'browser_fill_form',
        'browser_select_option': 'browser_select_option',
        'browser_file_upload': 'browser_file_upload',
        'browser_run_code': 'browser_run_code',
        'browser_wait_for': 'browser_wait_for',
        'browser_resize': 'browser_resize',
        'browser_network_requests': 'browser_network_requests',
        'browser_tabs': 'browser_tabs',
        // v1.4.34 第十九批：Android 信息通道（通知/应用使用/日历/精确闹钟/
        // 安全存储），前端按工具名路由到 agn/android_info 通道执行。
        'read_notifications': 'read_notifications',
        'app_usage': 'app_usage',
        'calendar_query': 'calendar_query',
        'calendar_create': 'calendar_create',
        'exact_alarm': 'exact_alarm',
        'secure_put': 'secure_put',
        'secure_get': 'secure_get',
        // v1.4.34 审计 I6（第四十三批）：系统设置读写 / 广播，前端按工具名
        // 路由到 agn/system.bridgeTool（MainActivity runBridgeTool）执行。
        'system_setting_put': 'system_setting_put',
        'system_setting_get': 'system_setting_get',
        'send_broadcast': 'send_broadcast',
        // v1.4.34 审计 M3（第四十五批）：后台 Shell 工具族，前端路由到
        // agn/system.bridgeTool（MainActivity.runBridgeTool）执行，
        // 由 BackgroundShellManager 管理进程 + AgnForegroundService 保活。
        'shell_background': 'shell_background',
        'shell_input': 'shell_input',
        'shell_output': 'shell_output',
        'shell_kill': 'shell_kill',
        // v1.4.34 审计 B12（第四十六批）：圈选识屏——悬浮圈选纯桥接
        // （agn/screen_pick 通道）；screen_ocr 是独立 case（先桥接拿截图，
        // 再走视觉模型 OCR），不在此分派。
        'screen_pick': 'screen_pick',
        // v1.4.34 审计 B5（第三十五批）：蓝牙 BLE 工具族，前端路由到
        // agn/ble 通道执行（Kotlin BleChannel）。
        'ble_scan': 'ble_scan',
        'ble_status': 'ble_status',
        'ble_connect': 'ble_connect',
        'ble_disconnect': 'ble_disconnect',
        'ble_discover': 'ble_discover',
        'ble_read': 'ble_read',
        'ble_write': 'ble_write',
        'ble_subscribe': 'ble_subscribe',
        'ble_unsubscribe': 'ble_unsubscribe',
        'ble_notifications': 'ble_notifications',
        // v3 审计报告（第六十二批）：音乐播放控制工具族，前端路由到
        // agn/system.bridgeTool（Kotlin MusicChannel，MediaSession）。
        'music_status': 'music_status',
        'music_play': 'music_play',
        'music_pause': 'music_pause',
        'music_seek': 'music_seek',
        'music_queue': 'music_queue',
        'music_volume': 'music_volume',
        // v3 审计报告 7.7（第七十五批）：A11yKeeper 无障碍自愈——
        // 查询/恢复无障碍服务绑定（status 查连接态；heal 经 Shizuku/su
        // 写 enabled_accessibility_services，remove 1 秒后 add 重绑）。
        'a11y_keep': 'a11y_keep',
        // v4 需求清单 12-A（第九十二批）：语音 ASR/TTS——前端路由到
        // agn/voice 通道（VoiceBridge.kt，系统引擎方案）执行。
        'speech_transcribe': 'speech_transcribe',
        'speech_speak': 'speech_speak',
        // v4 需求清单 12-D（第一百零七批）：通知工具——前端按工具名
        // 路由到 agn/system.bridgeTool（MainActivity runBridgeTool 的
        // notify_send case → NotifyBridge.send 四类通知 + 深链）执行。
        'notify_send': 'notify_send',
      };
      if (bridged.containsKey(name)) {
        return _clipResult(await _bridgeTool(bridged[name]!, args));
      }
      switch (name) {
        // ============ v5 S-3：CLI 工具模式（search/proxy 公共工具） ============
        case 'search':
          // CLI 模式专用工具：非 CLI 模式下声明不存在，模型不会调用；
          // 直调兜底返回引导，不冒充其它 search 语义。
          if (!cliToolModeEnabled(_cfgMap(store.config['agent']))) {
            return {
              'success': false,
              'output': cliProxyTargetUnavailableMessage('search'),
            };
          }
          final q = (args['query'] ?? '').toString().trim();
          if (q.isEmpty) return {'success': false, 'output': '缺少 query'};
          final lim = ((args['limit'] ?? 0) as num).toInt();
          final results = searchHiddenToolCatalog(
              _cliHiddenCatalog(), q,
              limit: lim <= 0 ? 8 : lim);
          return {'success': true, 'output': formatSearchResults(q, results)};
        case 'proxy':
          if (!cliToolModeEnabled(_cfgMap(store.config['agent']))) {
            return {
              'success': false,
              'output': cliProxyTargetUnavailableMessage('proxy'),
            };
          }
          final target = (args['tool_name'] ?? '').toString().trim();
          if (target.isEmpty) {
            return {
              'success': false,
              'output': cliProxyTargetUnavailableMessage('(empty)'),
            };
          }
          // 保留目标（search/proxy/package_proxy）拒绝二次代理。
          if (kCliReservedProxyTargets.contains(target)) {
            return {'success': false, 'output': cliReservedProxyTargetMessage(target)};
          }
          // 目标必须在隐藏目录内（目录 = 完整工具声明的真子集）。
          final catalog = _cliHiddenCatalog();
          if (!catalog.any((e) => e.targetToolName == target)) {
            return {'success': false, 'output': cliProxyTargetUnavailableMessage(target)};
          }
          final params = args['params'];
          final forward = params is Map<String, dynamic>
              ? Map<String, dynamic>.from(params)
              : (params is Map
                  ? Map<String, dynamic>.from(params)
                  : <String, dynamic>{});
          // 转发执行：复用完整门控链（确认门/Hook/沙箱/统计/任务板
          // 全保留——_runToolWrapped 才是带门控的正门，直接进 _runTool
          // 保持与 workflow 步骤执行器同口径）。_cliProxyForwarding 标记
          // 让 _runTool 的直调拦截放行（proxy 是隐藏工具的合法入口）。
          _cliProxyForwarding = true;
          try {
            return await _runTool(target, forward);
          } finally {
            _cliProxyForwarding = false;
          }
        // ============ 终端 ============
        case 'terminal':
        case 'execute_shell':
          if (!terminalReady) return _needTerminal();
          final cmd = (args['command'] ?? '').toString();
          if (cmd.isEmpty) return {'success': false, 'output': '缺少 command'};
          final t = ((args['timeout'] ?? 15) as num).toInt().clamp(1, 60);
          // v1.4.8：终端命令回显到前端终端页（此前 AI 跑的命令完全不可见）
          void logTerm(String output) {
            try {
              terminalLogger?.call(cmd, output);
            } catch (_) {}
          }

          // —— v1.4.24 P0-②：Termux 模式输出回传 ——
          // RUN_COMMAND 协议本身不回传 stdout，改为「命令输出重定向到共享
          // 文件 + 桥接轮询读回」：termux_exec 返回 token，随后反复调用
          // termux_read 直到 .done 出现（或超时），拿到真实输出与退出码。
          // 前置条件：Termux 执行过 termux-setup-storage、AGN 有存储读取权限；
          // 未满足时轮询会超时并给出明确说明，不再假装命令已成功。
          if (terminalMode == 'termux') {
            final r = await _bridgeTool('termux_exec', {'command': cmd});
            if (r['success'] != true) {
              final note = 'Termux 转发失败：${r['output'] ?? '未知原因'}'
                  '（检查 Termux 已安装且 allow-external-apps=true）';
              logTerm(note);
              return {'success': false, 'output': note};
            }
            final token = (r['output'] ?? '').toString();
            if (token.isEmpty) {
              final note = 'Termux 未返回输出令牌，无法读取命令结果';
              logTerm(note);
              return {'success': false, 'output': note};
            }
            final deadline = DateTime.now().add(Duration(seconds: t));
            var pending = true;
            var last = '';
            while (DateTime.now().isBefore(deadline)) {
              final read = await _bridgeTool('termux_read', {'token': token});
              final out = (read['output'] ?? '').toString();
              if (read['success'] != true) {
                final note = '读取 Termux 输出失败：$out';
                logTerm(note);
                return {'success': false, 'output': note};
              }
              if (out != '__PENDING__') {
                last = out;
                pending = false;
                break;
              }
              await Future<void>.delayed(const Duration(milliseconds: 350));
            }
            if (pending) {
              final note = 'Termux 命令在 ${t}s 内未回传输出。'
                  '请确认 Termux 已执行过 termux-setup-storage（允许写 /sdcard/Download）、'
                  'AGN 已授予存储读取权限，且命令本身能在 Termux 内结束。';
              logTerm(note);
              return {'success': false, 'output': note};
            }
            logTerm(last);
            return {
              'success': true,
              'output': last.isEmpty ? '（命令无输出）' : last,
            };
          }

          // —— 内置模式：服务端进程内执行（工作区沙箱）——
          ProcessResult r;
          var modeNote = '';
          // v1.3.0：按调试器等级提权。root → su -c（触发管理器授权弹窗）；
          // shizuku/dhizuku 的 binder 需 App 前台会话，服务端进程拿不到 →
          // 如实降级为普通权限并附注，不假装提权成功。
          if (debugLevel == 'root') {
            r = await Process.run('su', ['-c', cmd],
                    workingDirectory: workspaceDir)
                .timeout(Duration(seconds: t));
            modeNote = r.exitCode == 0 ? '（root 提权执行）' : '（root 提权失败，可能是管理器未授权）';
          } else {
            r = await Process.run('sh', ['-c', cmd],
                    workingDirectory: workspaceDir)
                .timeout(Duration(seconds: t));
            if (debugLevel == 'shizuku' || debugLevel == 'dhizuku') {
              modeNote = '（$debugLevel 模式：服务端进程无法使用其 binder，'
                  '本次以普通权限执行）';
            }
          }
          final out =
              '${r.stdout}${r.stderr}'.trim();
          logTerm(out.isEmpty
              ? '(无输出，exit=${r.exitCode})$modeNote'
              : '$out$modeNote');
          return {
            'success': r.exitCode == 0,
            'output': out.isEmpty
                ? '(无输出，exit=${r.exitCode})$modeNote'
                : _clip('$out$modeNote'),
          };
        // ============ 文件系统（工作区沙箱） ============
        case 'list_files':
        case 'list_dir':
          if (!workspaceBound) return _needWorkspace();
          final p = (args['path'] ?? '.').toString();
          final dir = Directory(_safePath(p));
          if (!dir.existsSync()) return {'success': false, 'output': '目录不存在'};
          final items = dir.listSync().map((e) {
            final n = e.path.split('/').last;
            return e is Directory ? '$n/' : n;
          }).toList()
            ..sort();
          return {'success': true, 'output': _clip(items.join('\n'))};
        case 'read_file':
          if (!workspaceBound) return _needWorkspace();
          final f = File(_safePath((args['path'] ?? '').toString()));
          if (!f.existsSync()) return {'success': false, 'output': '文件不存在'};
          return {'success': true, 'output': _clip(f.readAsStringSync())};
        case 'read_file_part':
          if (!workspaceBound) return _needWorkspace();
          final f = File(_safePath((args['path'] ?? '').toString()));
          if (!f.existsSync()) return {'success': false, 'output': '文件不存在'};
          final lines = f.readAsLinesSync();
          final off = ((args['offset'] ?? 0) as num).toInt().clamp(0, lines.length);
          final len = ((args['length'] ?? 200) as num).toInt().clamp(1, 2000);
          final end = (off + len).clamp(0, lines.length);
          return {
            'success': true,
            'output': _clip(
                '行 $off-${end - 1}/${lines.length}:\n${lines.sublist(off, end).join('\n')}'),
          };
        case 'create_file':
          if (!workspaceBound) return _needWorkspace();
          final f = File(_safePath((args['path'] ?? '').toString()));
          if (f.existsSync()) return {'success': false, 'output': '文件已存在（用 write_file/edit_file 覆盖）'};
          f.parent.createSync(recursive: true);
          f.writeAsStringSync((args['content'] ?? '').toString());
          return {'success': true, 'output': '已创建 ${f.path}'};
        case 'write_file':
          if (!workspaceBound) return _needWorkspace();
          final f = File(_safePath((args['path'] ?? '').toString()));
          f.parent.createSync(recursive: true);
          f.writeAsStringSync((args['content'] ?? '').toString());
          return {'success': true, 'output': '已写入 ${f.path}'};
        case 'apply_file':
          if (!workspaceBound) return _needWorkspace();
          final f = File(_safePath((args['path'] ?? '').toString()));
          f.parent.createSync(recursive: true);
          f.writeAsStringSync((args['content'] ?? '').toString());
          return {'success': true, 'output': '已应用变更到 ${f.path}'};
        case 'edit_file':
          if (!workspaceBound) return _needWorkspace();
          final f = File(_safePath((args['path'] ?? '').toString()));
          if (!f.existsSync()) return {'success': false, 'output': '文件不存在'};
          final src = f.readAsStringSync();
          final oldS = (args['old_string'] ?? '').toString();
          final newS = (args['new_string'] ?? '').toString();
          if (!src.contains(oldS)) {
            return {'success': false, 'output': 'old_string 未在文件中找到'};
          }
          f.writeAsStringSync(src.replaceFirst(oldS, newS));
          return {'success': true, 'output': '已替换（1 处）'};
        case 'delete_file':
          if (!workspaceBound) return _needWorkspace();
          final t = _safePath((args['path'] ?? '').toString());
          final e = FileSystemEntity.typeSync(t);
          if (e == FileSystemEntityType.notFound) {
            return {'success': false, 'output': '不存在'};
          }
          if (e == FileSystemEntityType.directory) {
            Directory(t).deleteSync(recursive: true);
          } else {
            File(t).deleteSync();
          }
          return {'success': true, 'output': '已删除 $t'};
        case 'move_file':
          if (!workspaceBound) return _needWorkspace();
          final from = _safePath((args['from'] ?? '').toString());
          final to = _safePath((args['to'] ?? '').toString());
          File(to).parent.createSync(recursive: true);
          if (FileSystemEntityType.directory == FileSystemEntity.typeSync(from)) { Directory(from).renameSync(to); } else { File(from).renameSync(to); }
          return {'success': true, 'output': '已移动到 $to'};
        case 'copy_file':
          if (!workspaceBound) return _needWorkspace();
          final from = _safePath((args['from'] ?? '').toString());
          final to = _safePath((args['to'] ?? '').toString());
          File(to).parent.createSync(recursive: true);
          File(from).copySync(to);
          return {'success': true, 'output': '已复制到 $to'};
        case 'make_directory':
          if (!workspaceBound) return _needWorkspace();
          final d = Directory(_safePath((args['path'] ?? '').toString()));
          d.createSync(recursive: true);
          return {'success': true, 'output': '已创建目录 ${d.path}'};
        case 'file_exists':
          if (!workspaceBound) return _needWorkspace();
          final t = FileSystemEntity.typeSync(_safePath((args['path'] ?? '').toString()));
          return {
            'success': true,
            'output': t == FileSystemEntityType.notFound
                ? 'false'
                : (t == FileSystemEntityType.directory ? 'true (目录)' : 'true (文件)'),
          };
        case 'file_info':
          if (!workspaceBound) return _needWorkspace();
          final e = FileSystemEntity.typeSync(_safePath((args['path'] ?? '').toString()));
          if (e == FileSystemEntityType.notFound) return {'success': false, 'output': '不存在'};
          final st = FileStat.statSync(_safePath((args['path'] ?? '').toString()));
          return {
            'success': true,
            'output': '类型: ${e == FileSystemEntityType.directory ? '目录' : '文件'}\n'
                '大小: ${st.size} 字节\n修改: ${st.modified}',
          };
        case 'find_files':
          if (!workspaceBound) return _needWorkspace();
          final pat = (args['pattern'] ?? '*').toString();
          final start = (args['path'] ?? '.').toString();
          final re = RegExp(
              '^${RegExp.escape(pat).replaceAll(RegExp(r'\\\*'), '.*').replaceAll(RegExp(r'\\\?'), '.')}\$');
          final found = <String>[];
          void walk(Directory d) {
            if (found.length > 200) return;
            for (final e in d.listSync(followLinks: false)) {
              final n = e.path.split('/').last;
              if (e is Directory) {
                if (n != '.git' && n != 'node_modules') walk(e);
              } else if (re.hasMatch(n)) {
                found.add(e.path.replaceFirst(_safePath(start), '.'));
              }
            }
          }
          final sd = Directory(_safePath(start));
          if (!sd.existsSync()) return {'success': false, 'output': '目录不存在'};
          walk(sd);
          return {
            'success': true,
            'output': _clip(found.isEmpty ? '(无匹配)' : found.join('\n')),
          };
        case 'grep_search':
        case 'grep_code':
        case 'grep_context':
          if (!workspaceBound) return _needWorkspace();
          final pat = (args['pattern'] ?? '').toString();
          if (pat.isEmpty) return {'success': false, 'output': '缺少 pattern'};
          final start = (args['path'] ?? '.').toString();
          final ctxN = ((args['context'] ?? 2) as num).toInt().clamp(0, 10);
          final re = RegExp(pat, caseSensitive: false);
          final hits = <String>[];
          void walk(Directory d) {
            if (hits.length > 100) return;
            for (final e in d.listSync(followLinks: false)) {
              if (hits.length > 100) return;
              if (e is Directory) {
                final n = e.path.split('/').last;
                if (n != '.git' && n != 'node_modules') walk(e);
              } else if (e.path.endsWith('.dart') ||
                  e.path.endsWith('.txt') ||
                  e.path.endsWith('.md') ||
                  e.path.endsWith('.json') ||
                  e.path.endsWith('.yaml') ||
                  e.path.endsWith('.xml') ||
                  e.path.endsWith('.kt') ||
                  e.path.endsWith('.java') ||
                  e.path.endsWith('.py') ||
                  e.path.endsWith('.js') ||
                  e.path.endsWith('.ts') ||
                  e.path.endsWith('.sh') ||
                  e.path.endsWith('.c') ||
                  e.path.endsWith('.cpp') ||
                  e.path.endsWith('.h')) {
                try {
                  final lines = File(e.path).readAsLinesSync();
                  for (var i = 0; i < lines.length; i++) {
                    if (re.hasMatch(lines[i])) {
                      hits.add('${e.path.replaceFirst(_safePath(start), ".")}:${i + 1}: ${lines[i].trim()}');
                      for (var j = 1; j <= ctxN; j++) {
                        if (i + j < lines.length) hits.add('  ${i + j + 1}: ${lines[i + j]}');
                      }
                      if (hits.length > 100) break;
                    }
                  }
                } catch (_) {}
              }
            }
          }
          final sd = Directory(_safePath(start));
          if (!sd.existsSync()) return {'success': false, 'output': '目录不存在'};
          walk(sd);
          return {
            'success': true,
            'output': _clip(hits.isEmpty ? '(无匹配)' : hits.join('\n')),
          };
        case 'zip_files':
          if (!workspaceBound) return _needWorkspace();
          return _zipFiles(args);
        case 'unzip_files':
          if (!workspaceBound) return _needWorkspace();
          return _unzipFiles(args);
        case 'download_file':
          if (!workspaceBound) return _needWorkspace();
          final url = (args['url'] ?? '').toString();
          if (url.isEmpty) return {'success': false, 'output': '缺少 url'};
          final dest = _safePath((args['path'] ?? 'download.bin').toString());
          try {
            final req = await _http.getUrl(Uri.parse(url));
            final res = await req.close().timeout(const Duration(seconds: 60));
            if (res.statusCode != 200) {
              return {'success': false, 'output': 'HTTP ${res.statusCode}'};
            }
            final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
            File(dest).parent.createSync(recursive: true);
            File(dest).writeAsBytesSync(bytes);
            return {'success': true, 'output': '已下载 ${bytes.length} 字节 → $dest'};
          } catch (e2) {
            return {'success': false, 'output': '下载失败: $e2'};
          }
        // ============ 通用 ============
        case 'calculate':
          final expr = (args['expression'] ?? '').toString();
          final v = _calc(expr);
          return v == null
              ? {'success': false, 'output': '无法计算: $expr'}
              : {'success': true, 'output': '$expr = $v'};
        case 'http_request':
          return _clipResult(await _httpRequest(args));
        case 'sleep':
          final s = ((args['seconds'] ?? 1) as num).toDouble().clamp(0.1, 30);
          await Future.delayed(Duration(milliseconds: (s * 1000).round()));
          return {'success': true, 'output': '已等待 $s 秒'};
        // ============ 记忆 ============
        case 'save_memory':
        case 'create_memory':
          final content = (args['content'] ?? '').toString();
          if (content.isEmpty) return {'success': false, 'output': '缺少 content'};
          final m = {
            'id': Ids.next('mem-'),
            'content': content,
            'title': (args['title'] ?? '').toString(),
            'time': _now(),
            'source': 'AI 自动保存',
          };
          store.memories.add(m);
          store.markDirty();
          return {'success': true, 'output': '已保存记忆（id=${m['id']}）'};
        case 'query_memory':
        case 'get_memory_by_title':
          final q = (args['query'] ?? args['title'] ?? '').toString();
          if (q.isEmpty) {
            return {
              'success': true,
              'output': _clip(store.memories
                  .map((m) => '[${m['id']}] ${m['content']}')
                  .join('\n')),
            };
          }
          final hits = store.memories
              .where((m) =>
                  (m['content'] as String).toLowerCase().contains(q.toLowerCase()) ||
                  (m['title'] ?? '').toString().toLowerCase().contains(q.toLowerCase()))
              .take(10)
              .map((m) => '[${m['id']}] ${m['content']}')
              .join('\n');
          return {'success': true, 'output': _clip(hits.isEmpty ? '(无匹配记忆)' : hits)};
        case 'delete_memory':
          final id = (args['id'] ?? '').toString();
          final before = store.memories.length;
          store.memories.removeWhere((m) => m['id'] == id);
          store.markDirty();
          return {
            'success': store.memories.length < before,
            'output': store.memories.length < before ? '已删除' : '未找到 id=$id',
          };
        case 'update_memory':
          final id = (args['id'] ?? '').toString();
          final m = store.memories.where((m) => m['id'] == id).firstOrNull;
          if (m == null) return {'success': false, 'output': '未找到 id=$id'};
          if (args['content'] != null) m['content'] = args['content'];
          store.markDirty();
          return {'success': true, 'output': '已更新'};
        // ============ 角色卡 ============
        case 'list_character_cards':
          return {
            'success': true,
            'output': _clip(store.personas
                .map((p) => '[${p['id']}] ${p['name']}${(p['desc'] ?? '').toString().isNotEmpty ? '：${p['desc']}' : ''}')
                .join('\n')),
          };
        case 'get_character_card':
          final n = (args['name'] ?? '').toString();
          final p = store.personas
              .where((p) => p['name'] == n)
              .firstOrNull;
          if (p == null) return {'success': false, 'output': '角色卡 $n 不存在'};
          return {'success': true, 'output': _clip(jsonEncode(p))};
        case 'set_active_character_card':
          final n = (args['name'] ?? '').toString();
          final p = store.personas.where((p) => p['name'] == n).firstOrNull;
          if (p == null) return {'success': false, 'output': '角色卡 $n 不存在'};
          // 通知前端切换（前端收到 switch_persona 事件更新本地状态）
          return {'success': true, 'output': '角色卡已切换为 ${p['name']}（下一条消息生效）', '_event': {'type': 'switch_persona', 'persona': p}};
        case 'clear_active_character_card':
          return {'success': true, 'output': '已清除角色卡（使用 default）', '_event': {'type': 'switch_persona', 'persona': null}};
        // ============ 会话 ============
        case 'list_chats':
          return {
            'success': true,
            'output': _clip(store.conversations
                .map((c) => '[${c['id']}] ${c['title']}（${(c['messages'] as List).length} 条消息）')
                .join('\n')),
          };
        case 'find_chat':
          final q = (args['query'] ?? '').toString().toLowerCase();
          final hits = store.conversations
              .where((c) => (c['title'] as String).toLowerCase().contains(q))
              .map((c) => '[${c['id']}] ${c['title']}')
              .join('\n');
          return {'success': true, 'output': _clip(hits.isEmpty ? '(无匹配)' : hits)};
        case 'get_chat_messages':
          final c = store.convById((args['conv_id'] ?? '').toString());
          if (c == null) return {'success': false, 'output': '会话不存在'};
          final limit = ((args['limit'] ?? 50) as num).toInt().clamp(1, 500);
          final msgs = (c['messages'] as List)
              .cast<Map<String, dynamic>>()
              .take(limit)
              .map((m) => '${m['role'] == 'user' ? '用户' : '助手'}: ${m['content']}')
              .join('\n---\n');
          return {'success': true, 'output': _clip(msgs.isEmpty ? '(空会话)' : msgs)};
        case 'create_new_chat':
          final t = (args['title'] ?? '新对话').toString();
          final c = store.createConversation(t);
          return {'success': true, 'output': '已创建会话 [${c['id']}] $t'};
        case 'update_chat_title':
          final c = store.convById((args['conv_id'] ?? '').toString());
          if (c == null) return {'success': false, 'output': '会话不存在'};
          c['title'] = (args['title'] ?? c['title']).toString();
          store.markDirty();
          return {'success': true, 'output': '标题已改为「${c['title']}」'};
        case 'switch_chat':
          final c = store.convById((args['conv_id'] ?? '').toString());
          if (c == null) return {'success': false, 'output': '会话不存在'};
          return {'success': true, 'output': '已切换到「${c['title']}」', '_event': {'type': 'switch_conv', 'conversation_id': c['id']}};
        // v1.4.24 / v1.4.33 P1-10：Skills 渐进加载 —— 不只返回正文，
        // 还返回真工具 schema + allowed-tools / 角色 / scripts 声明，
        // 并激活执行期裁剪门控。scripts 真执行需真机，如实标注未执行。
        case 'load_skill':
          final loaded = SkillRepo.loadUserSkills(
            workspaceDir: workspaceDir,
            storeSkills: store.skills,
          );
          final name = (args['name'] ?? '').toString();
          final body = SkillRepo.loadSkillBody(loaded, name);
          if (body == null) {
            return {
              'success': false,
              'output': '未找到技能「$name」。'
                  '可用技能见 system 中的【可用本地技能（渐进加载）】索引。',
            };
          }
          // 重新读原 SKILL.md 取 frontmatter（loadUserSkills 只保留正文）。
          SkillDoc? doc;
          LoadedSkill? hit;
          for (final s in loaded) {
            if (s.name.trim().toLowerCase() == name.trim().toLowerCase()) {
              hit = s;
              break;
            }
          }
          if (hit != null && hit.fromFile && hit.path.isNotEmpty) {
            try {
              doc = parseSkillMd(File(hit.path).readAsStringSync(),
                  sourcePath: hit.path);
            } catch (_) {}
          }
          if (doc == null) activeSkillGuard.clear();
          final role = (args['role'] ?? args['persona'] ?? '').toString().trim();
          final bound = doc == null
              ? <String, dynamic>{
                  'ok': true,
                  'bound': false,
                  'name': name,
                  'reason': '该技能无 SKILL.md frontmatter，未启用 allowed-tools 裁剪',
                }
              : activeSkillGuard.activate(doc, role: role.isEmpty ? null : role);
          if (bound['ok'] != true) {
            return {
              'success': false,
              'output': '技能「$name」加载被拒绝：${bound['reason']}',
            };
          }
          final schemas = doc == null
              ? <Map<String, dynamic>>[]
              : skillToolSchemas(doc, _toolSchemas());
          return {
            'success': true,
            'output': jsonEncode(<String, dynamic>{
              'name': name,
              'body': body,
              'frontmatter_available': doc != null,
              'active': bound['bound'] == true,
              'allowed_tools': bound['allowed_tools'] ?? <String>[],
              'roles': bound['roles'] ?? <String>[],
              'scripts': bound['scripts'] ?? <String>[],
              'scripts_executed': false,
              'tool_schemas': schemas,
              'role': bound['role'],
              'disclaimer': 'scripts/ 仅登记声明；真执行需 QuickJS JNI 与真机加载，'
                  '本版未执行、不冒充完成。allowed-tools 已在工具执行期真实裁剪。',
            }),
          };
        // v1.4.33 P1-10：卸载活跃 Skill，恢复完整主循环工具集。
        case 'unload_skill':
          final wasActive = activeSkillGuard.isActive;
          final prev = activeSkillGuard.status();
          activeSkillGuard.clear();
          return {
            'success': true,
            'output': jsonEncode(<String, dynamic>{
              'ok': true,
              'was_active': wasActive,
              'previous_skill': prev['name'],
              'restored_tools': '完整主循环工具集',
            }),
          };
        // 审计 2026-11 §二.2：Skill scripts 受控执行（沙箱 .sh）。
        case 'run_skill_script':
          return _clipResult(await _runSkillScript(args));
        // 审计 2026-11 §三.9 接线：工作流引擎暴露为工具（编排工具链）。
        case 'run_workflow':
          return _clipResult(await _runWorkflow(args));
        case 'scrape_web':
          final url = (args['url'] ?? '').toString();
          if (url.isEmpty) return {'success': false, 'output': '缺少 url'};
          final mc = (int.tryParse((args['max_chars'] ?? 12000).toString()) ??
                  12000)
              .clamp(500, 50000)
              .toInt();
          // v3 审计不完整#8（第七十一批）：rendered:true 走渲染兜底链——
          // 已配置 render_service.api_key 付费通道优先，失败/无 Key 回退
          // Jina Reader 免费层（无 Key、有速率限制），全部失败如实返回未渲染。
          // 默认（未传/false）仍走本地静态抽取，行为逐字与 v1.4.33 P1-12 一致。
          final wantRendered = args['rendered'] == true ||
              (args['rendered'] is String &&
                  (args['rendered'] as String).toLowerCase() == 'true');
          final ScrapeResult scraped;
          if (wantRendered) {
            final rc = _renderServiceCfg();
            scraped = await renderScrapeWebPage(
              url,
              maxChars: mc,
              provider: rc['provider']?.toString() ?? 'firecrawl',
              apiKey: rc['api_key']?.toString() ?? '',
              endpoint: rc['endpoint']?.toString() ?? '',
              freePrefix: rc['free_prefix']?.toString() ??
                  kDefaultFreeRenderPrefix,
              log: (level, msg) => store.log(level, 'render', msg),
            );
          } else {
            scraped = await scrapeWebPage(url, maxChars: mc);
          }
          // v1.4.33 P1-12：如实标注「本地静态抽取、未执行 JS 渲染」边界，
          // 绝不把本地抓取冒充服务端渲染结果。
          return {
            'success': scraped.ok,
            'output': scraped.ok
                ? '${scraped.toVisibleText()}\n${scraped.renderNote}'
                : scraped.toVisibleText(),
            '_render': <String, dynamic>{
              'rendered': scraped.rendered,
              'render_note': scraped.renderNote,
              'render_tier': scraped.renderTier,
            },
          };
        // ============ v1.4.25：文档 / 视觉 / 检索 / 翻译 ============
        case 'parse_document': {
          final raw = (args['name'] ?? '').toString();
          final name = raw.split('/').last;
          if (name.isEmpty) {
            return {'success': false, 'output': '缺少 name（附件文件名）'};
          }
          final f = File('$workspaceDir/uploads/$name');
          if (!f.existsSync()) {
            return {'success': false, 'output': '附件不存在: $name'};
          }
          final bytes = f.readAsBytesSync();
          final maxChars = ((args['max_chars'] ?? 20000) as num)
              .toInt()
              .clamp(500, 100000);
          final doc = parseDocument(name, bytes, maxChars: maxChars);
          // §3-A2#22：解析结果落本地缓存，避免同一附件每轮重读重解析。
          if (doc.ok) {
            try {
              AttachmentCache('$workspaceDir/cache')
                  .put('$name.txt', utf8.encode(doc.text));
            } catch (_) {}
          }
          final mime = guessMimeByMagic(bytes.take(12).toList());
          return {
            'success': doc.ok,
            'output': '${doc.toVisibleText()}\n（文件类型：$mime）',
          };
        }
        case 'ocr_image': {
          final raw = (args['name'] ?? '').toString();
          final name = raw.split('/').last;
          if (name.isEmpty) {
            return {'success': false, 'output': '缺少 name（图片文件名）'};
          }
          final f = File('$workspaceDir/uploads/$name');
          if (!f.existsSync()) {
            return {'success': false, 'output': '图片不存在: $name'};
          }
          final mime = _imageMime(f) ?? 'image/png';
          final instruction =
              (args['instruction'] ?? '逐字转录图中全部文字').toString();
          // 审计 2026-11 bug #5：PDF 走 ocr_image 时先做内嵌文本抽取——
          // 电子版 PDF（含 Tj/TJ 文本层）不需要视觉模型，直接可用；
          // 纯扫描件（无文本层）才落到视觉模型路径。
          if (name.toLowerCase().endsWith('.pdf')) {
            final doc = parseDocument(name, f.readAsBytesSync(),
                maxChars: 40000);
            if (doc.ok && doc.text.trim().isNotEmpty) {
              return {
                'success': true,
                'output': '【PDF 文本层抽取（无需 OCR）】\n${doc.text}',
              };
            }
            // 无文本层 → 继续走视觉模型 OCR（下方统一处理）。
          }
          final out = await _callUpstreamOnce([
            {
              'role': 'user',
              'content': [
                {'type': 'text', 'text': ocrImagePrompt(instruction)},
                {
                  'type': 'image_url',
                  'image_url': {
                    'url': 'data:$mime;base64,${_cachedB64(f)}',
                  },
                },
              ],
            }
          ], 4096, preferVision: true);
          if (out == null) {
            // 审计 2026-11 bug #5：无视觉模型时不再是一句模糊的失败——
            // 明确指引两条出路（启用视觉模型 / PDF 文本层抽取兜底），
            // 绝不伪造 OCR 结果（G7）。
            return {
              'success': false,
              'output': 'OCR 失败：当前未配置启用且支持视觉的模型（或可用 Key 用尽）。\n'
                  '出路：① 在「模型」设置中启用带视觉能力的模型并配置 Key；\n'
                  '② 若是电子版 PDF，其中文本层已可直接抽取（本工具对 .pdf 已自动优先走文本抽取）。',
            };
          }
          return {'success': true, 'output': '【OCR 转录结果】\n$out'};
        }
        // v1.4.34 审计 B12（第四十六批）：圈选识屏——区域截图 + 视觉模型 OCR。
        // 链路：桥接 screen_ocr（前端 router → agn/screen_capture.captureRegion）
        // 拿区域截图 base64 → 落 uploads → 复用视觉模型（preferVision）识别。
        case 'screen_ocr': {
          final b = bridge;
          if (b == null) {
            return {'success': false, 'output': 'screen_ocr 需要前端桥接（App 内可用）'};
          }
          final region = <String, dynamic>{
            'x': ((args['x'] is num) ? (args['x'] as num).toDouble() : 0.0),
            'y': ((args['y'] is num) ? (args['y'] as num).toDouble() : 0.0),
            'w': ((args['w'] is num) ? (args['w'] as num).toDouble() : 0.0),
            'h': ((args['h'] is num) ? (args['h'] as num).toDouble() : 0.0),
          };
          final cap = await b('screen_ocr', region);
          if (cap['success'] != true) {
            return {
              'success': false,
              'output': '区域截图失败：${cap['output'] ?? 'unknown'}',
            };
          }
          // 桥接结果 output 是 jsonEncode 的通道返回（{ok,b64,format,...}）。
          Map<String, dynamic> capMap;
          try {
            capMap = (jsonDecode((cap['output'] ?? '').toString())
                as Map<dynamic, dynamic>)
                .cast<String, dynamic>();
          } catch (_) {
            return {
              'success': false,
              'output': '区域截图返回格式异常：${cap['output']}',
            };
          }
          final b64 = (capMap['b64'] ?? '').toString();
          if (b64.isEmpty || capMap['ok'] != true) {
            return {
              'success': false,
              'output': '区域截图失败：${capMap['error'] ?? 'no_b64'}',
            };
          }
          // 落 uploads（screen_ocr_时间戳.png），复用 ocr_image 视觉链。
          final name = 'screen_ocr_${DateTime.now().millisecondsSinceEpoch}.png';
          final f = File('$workspaceDir/uploads/$name');
          try {
            f.createSync(recursive: true);
            f.writeAsBytesSync(base64Decode(b64));
          } catch (e) {
            return {'success': false, 'output': '截图落盘失败: $e'};
          }
          final instruction = (args['instruction'] ?? '').toString();
          final out = await _callUpstreamOnce([
            {
              'role': 'user',
              'content': [
                {'type': 'text', 'text': instruction.isEmpty ? '逐字转录图中全部文字' : instruction},
                {
                  'type': 'image_url',
                  'image_url': {
                    'url': 'data:image/png;base64,${_cachedB64(f)}',
                  },
                },
              ],
            }
          ], 4096, preferVision: true);
          if (out == null) {
            return {
              'success': false,
              'output': 'OCR 失败：当前未配置启用且支持视觉的模型（或可用 Key 用尽）。\n'
                  '出路：在「模型」设置中启用带视觉能力的模型并配置 Key。',
            };
          }
          return {
            'success': true,
            'output': '【圈选区域 OCR 转录结果】\n$out',
          };
        }
        // v1.4.34 审计 K3（第四十七批）：本地 OCR 引擎（MLKit）。
        // 链路：读 uploads → b64 → 桥接 ocr_local（agn/system.bridgeTool →
        // MlKitOcr 全链反射识别）→ 返回文本。零网络零 Key。
        case 'ocr_local': {
          final b = bridge;
          if (b == null) {
            return {'success': false, 'output': 'ocr_local 需要前端桥接（App 内可用）'};
          }
          final raw = (args['name'] ?? '').toString();
          final name = raw.split('/').last;
          if (name.isEmpty) {
            return {'success': false, 'output': '缺少 name（图片文件名）'};
          }
          final f = File('$workspaceDir/uploads/$name');
          if (!f.existsSync()) {
            return {'success': false, 'output': '图片不存在: $name'};
          }
          final b64 = base64Encode(f.readAsBytesSync());
          final r = await b('ocr_local', <String, dynamic>{'b64': b64});
          if (r['success'] != true) {
            return {
              'success': false,
              'output': '本地 OCR 失败：${r['output'] ?? 'unknown'}',
            };
          }
          return {
            'success': true,
            'output': '【本地 OCR 转录结果】\n${r['output']}',
          };
        }
        case 'message_search': {
          final q = (args['query'] ?? '').toString();
          if (q.trim().isEmpty) {
            return {'success': false, 'output': '缺少 query'};
          }
          final idx = MessageIndex();
          for (final c in store.conversations) {
            idx.indexConversation((c['id'] ?? '').toString(),
                (c['messages'] as List?) ?? const []);
          }
          final limit =
              ((args['limit'] ?? 10) as num).toInt().clamp(1, 50);
          final hits = idx.search(q, limit: limit);
          if (hits.isEmpty) {
            return {'success': true, 'output': '未找到匹配消息。'};
          }
          return {
            'success': true,
            'output': hits
                .map((h) =>
                    '[会话 ${h.conversationId} / 消息 ${h.messageId}] ${h.snippet}')
                .join('\n'),
          };
        }
        case 'translate_text': {
          final text = (args['text'] ?? '').toString();
          final target = (args['target'] ?? 'zh').toString();
          if (text.trim().isEmpty) {
            return {'success': false, 'output': '缺少 text'};
          }
          final out = await _callUpstreamOnce([
            {
              'role': 'user',
              'content': '把下面的内容翻译成$target。只输出译文，不要解释：\n\n$text',
            }
          ], 4096);
          if (out == null) {
            return {
              'success': false,
              'output': '翻译失败：无可用模型 / Key 或上游调用失败。',
            };
          }
          return {'success': true, 'output': out};
        }
        default:
          // v1.4.34 审计 B1：视觉 GUI 自动化代理循环（observe→decide→act）。
          if (name == 'phone_agent') {
            final task = (args['task'] ?? '').toString().trim();
            if (task.isEmpty) {
              return {'success': false, 'output': '缺少 task'};
            }
            final mr = ((args['max_rounds'] ?? kPhoneAgentDefaultMaxRounds)
                    as num)
                .toInt();
            final r = await runPhoneAgent(task: task, maxRounds: mr);
            return {
              'success': r['ok'] == true,
              'output': r['report'] is String && (r['report'] as String).isNotEmpty
                  ? r['report']
                  : jsonEncode(r),
              'phone_agent_result': r,
            };
          }
          // v1.4.34 审计 G1/G2：图像/视频生成（mediagen provider 真上游）。
          if (name == 'generate_image' || name == 'generate_video') {
            final prompt = (args['prompt'] ?? '').toString().trim();
            if (prompt.isEmpty) {
              return {'success': false, 'output': '缺少 prompt'};
            }
            final svc = MediaGenService(store);
            final r = name == 'generate_image'
                ? await svc.generateImage(
                    prompt: prompt,
                    model: args['model']?.toString(),
                    size: args['size']?.toString(),
                    n: args['n'] is num ? (args['n'] as num).toInt() : null,
                  )
                : await svc.generateVideo(
                    prompt: prompt,
                    model: args['model']?.toString(),
                  );
            return {
              'success': r['ok'] == true,
              'output': r['ok'] == true
                  ? (name == 'generate_image'
                      ? '图像生成成功：${(r['b64_images'] as List?)?.length ?? 0} 张 b64 + ${(r['urls'] as List?)?.length ?? 0} 个 URL（${r['provider']}/${r['model']}）'
                      : '视频生成成功：${(r['urls'] as List?)?.length ?? 0} 个 URL，轮询 ${(r['polls'] ?? 0)} 次（${r['provider']}/${r['model']}，task=${r['task_id']}）')
                  : (r['error'] ?? '媒体生成失败'),
              if (r['ok'] == true) 'mediagen_result': r,
            };
          }
          // v1.4.34 审计 B6：FFmpeg 音视频处理（运行时发现 + 结构化 argv）。
          if (name == 'media_ffmpeg') {
            final task = (args['task'] ?? '').toString().trim();
            if (task.isEmpty) {
              return {'success': false, 'output': '缺少 task'};
            }
            final svc = MediaFfmpegService(
              store,
              workspaceDir,
            );
            final r = await svc.run(
              task: task,
              input: args['input']?.toString(),
              output: args['output']?.toString(),
              videoCodec: args['video_codec']?.toString(),
              audioCodec: args['audio_codec']?.toString(),
              format: args['format']?.toString(),
              scale: args['scale']?.toString(),
              ss: args['ss']?.toString(),
              to: args['to']?.toString(),
              crf: args['crf']?.toString(),
              fps: args['fps']?.toString(),
              time: args['time']?.toString(),
              inputs: args['inputs'] is List
                  ? (args['inputs'] as List)
                      .map((e) => e.toString())
                      .toList()
                  : null,
            );
            return {
              'success': r['ok'] == true,
              'output': r['ok'] == true
                  ? '任务 ${r['task']} 成功（exit=0）：${r['output']}'
                  : (r['error'] ?? 'ffmpeg 任务失败'),
              if (r['ok'] == true) 'ffmpeg_result': r,
            };
          }
          // v1.4.27 P3：advanced 工具（13 个纯函数/只读工具 + 真实深度搜索）。
          if (_advancedToolNames.contains(name)) {
            return await _runAdvancedTool(name, args);
          }
          // v1.4.28 第 2 期：6 个工具接真实能力（上游委派 / Rust QR / 本地数据）。
          if (v1428ToolNames.contains(name)) {
            final out = await _runV1428Tool(name, args);
            return <String, dynamic>{
              'success': !out.startsWith('错误'),
              'output': out,
            };
          }
          // v1.4.23 MCP_HOOK：未知工具优先交给已注入的 MCP 调用回调。
          final invoker = mcpToolInvoker;
          if (invoker != null) return await invoker(name, args);
          // v5 P1-14：再交给插件工具回调（安装了含 tools 的插件时，
          // PLUGIN_TOOL_HOOK 注入的 invoker 按包内脚本执行链返回
          // {success, output}；未安装时保持原有「未知工具」语义）。
          final pluginInvoker = pluginToolInvoker;
          if (pluginInvoker != null) return await pluginInvoker(name, args);
          return {'success': false, 'output': '未知工具: $name'};
      }
    } catch (e) {
      return {'success': false, 'output': '执行失败: $e'};
    }
  }

  Map<String, dynamic> _clipResult(Map<String, dynamic> r) {
    final o = r['output'];
    if (o is String) r['output'] = _clip(o);
    return r;
  }

  /// HTTP 请求工具
  Future<Map<String, dynamic>> _httpRequest(Map<String, dynamic> args) async {
    final method = ((args['method'] ?? 'GET') as String).toUpperCase();
    final url = (args['url'] ?? '').toString();
    if (url.isEmpty) return {'success': false, 'output': '缺少 url'};
    try {
      final uri = Uri.parse(url);
      final req = await _http.openUrl(method, uri);
      for (final e in ((args['headers'] ?? const {}) as Map).entries) {
        req.headers.set(e.key.toString(), e.value.toString());
      }
      if (args['body'] != null && ['POST', 'PUT', 'PATCH'].contains(method)) {
        req.add(utf8.encode(args['body'].toString()));
      }
      final res = await req.close().timeout(const Duration(seconds: 30));
      final txt = await res.transform(utf8.decoder).join();
      return {
        'success': res.statusCode < 400,
        'output': 'HTTP ${res.statusCode}\n${txt.length > 4000 ? '${txt.substring(0, 4000)}…' : txt}',
      };
    } catch (e) {
      return {'success': false, 'output': '请求失败: $e'};
    }
  }

  /// 安全数学表达式计算（+ - * / % ^ 括号与常用函数）
  double? _calc(String expr) {
    var s = expr
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('×', '*').replaceAll('÷', '/')
        .replaceAll('π', '3.141592653589793').replaceAll('pi', '3.141592653589793')
        .replaceAll('e', '2.718281828459045');
    if (!RegExp(r'^[0-9+\-*/%^().a-z]+$').hasMatch(s)) return null;
    // 递归下降解析器（先声明后用的本地函数在 Dart 中不可引用，用 late 变量持有）
    late final double? Function() parseExpr;
    late final double? Function() parseTerm;
    late final double? Function() parsePow;
    late final double? Function() parseAtom;
    int pos = 0;
    parseExpr = () {
      double? v = parseTerm();
      while (pos < s.length && (s[pos] == '+' || s[pos] == '-')) {
        final op = s[pos++];
        final r = parseTerm();
        if (v == null || r == null) return null;
        v = op == '+' ? v + r : v - r;
      }
      return v;
    };
    parseTerm = () {
      double? v = parsePow();
      while (pos < s.length && (s[pos] == '*' || s[pos] == '/' || s[pos] == '%')) {
        final op = s[pos++];
        final r = parsePow();
        if (v == null || r == null) return null;
        v = op == '*' ? v * r : op == '/' ? (r == 0 ? null : v / r) : (r == 0 ? null : v % r);
      }
      return v;
    };
    parsePow = () {
      double? v = parseAtom();
      while (pos < s.length && s[pos] == '^') {
        pos++;
        final r = parseAtom();
        if (v == null || r == null) return null;
        v = math.pow(v, r).toDouble();
      }
      return v;
    };
    parseAtom = () {
      if (pos < s.length && s[pos] == '(') {
        pos++;
        final v = parseExpr();
        if (pos < s.length && s[pos] == ')') pos++;
        return v;
      }
      if (pos < s.length && (s[pos] == '-' || s[pos] == '+')) {
        final neg = s[pos++] == '-';
        final v = parseAtom();
        return v == null ? null : (neg ? -v : v);
      }
      final m = RegExp(r'^[0-9.]+').firstMatch(s.substring(pos));
      if (m == null) return null;
      pos += m.end;
      return double.tryParse(m.group(0)!);
    };
    final r = parseExpr();
    return (r != null && pos >= s.length) ? r : null;
  }

  /// 路径沙箱：解析后必须落在工作区内，防目录穿越
  String _safePath(String p) {
    final target = File('$workspaceDir/$p').absolute.path;
    final root = Directory(workspaceDir).absolute.path;
    if (!target.startsWith(root)) {
      throw Exception('路径越界（必须在工作区内）');
    }
    return target;
  }

  /// v1.4.23：工具输出分级（agent.tool_output_limit，默认 6000）——
  /// 短结果原样、超长保留头尾 + 中间省略标记（含被截断字符数），不一刀切。
  String _clip(String s) {
    final limit = ((_cfgMap(store.config['agent'])['tool_output_limit'] ?? 6000)
            as num)
        .toInt()
        .clamp(200, 1000000);
    return gradeToolOutput(s, limit);
  }

  /// v1.4.12：有序 parts 追加——同类连续块合并（思考流/正文流不断开），
  /// 不同类（思考→正文→工具→正文…）自然分块，保序渲染互不覆盖。
  void _partsAppend(
      List<Map<String, dynamic>> parts, String kind, String delta) {
    if (delta.isEmpty) return;
    final last = parts.isNotEmpty ? parts.last : null;
    if (last != null && last['kind'] == kind) {
      last['text'] = ((last['text'] ?? '') as String) + delta;
    } else {
      parts.add({'kind': kind, 'text': delta});
    }
  }

  Future<void> _finish(
      String convId,
      String content,
      String reply,
      String? thinking,
      Map<String, dynamic> usage,
      void Function(Map<String, dynamic>) onEvent,
      {List<String> attachments = const [],
      int? thinkingMs,
      List<Map<String, dynamic>>? toolCalls,
      // v1.4.12：有序内容块（thinking/text/tool 按时间序）
      List<Map<String, dynamic>>? parts,
      // v1.4.34 审计 A4：记录本次生成所用模型（per-model 成本报表）。
      String model = '',
      // v3 审计不完整#13（第六十九批）：记录本次生成所用提供商与会话标签
      //（provider 逐次用量记录；tag=convId，会话即调用来源）。
      String provider = '',
      bool cancelled = false,
      // v5 审计 P2-25：done 事件 outcome 三态——正常完成 done / max-tokens
      // 截断 max_tokens / 上游断流（未收到 [DONE]）interrupted。缺省 'done'
      // 与历史行为零差异；cancelled 路径不带（前端已单独处理）。
      String outcome = 'done'}) async {
    // v1.4.25 §3-A8#60：正则输出过滤（config.extras.regex_rules）。
    // 规则为空时是严格 no-op，历史行为零回归；正文与 done.parts 同步过滤，
    // 保证前端以 parts 重建消息时不会跳回未过滤版本。
    final rules = _outputRegexRules();
    // v1.4.26 §3-A2#24：渲染配置随 done 下发（Mermaid / 代码行号 /
    // 思考展开行数 / 字体缩放）。后端只透传归一化配置，不改写正文，零回归。
    final renderCfg = normalizeRenderConfig(_advancedCfg()['render_config']);
    final outReply = _applyOutputFilters(reply, rules);
    final outParts = parts
        ?.map((p) => p['kind'] == 'text' && p['text'] is String
            ? <String, dynamic>{
                ...p,
                'text': _applyOutputFilters(p['text'] as String, rules),
              }
            : p)
        .toList();
    // v1.4.2：只落库助手消息——用户消息已在 streamChat 开始时落库
    // （appendUserTurn）。旧 appendExchange 会重复添加用户消息。
    final msgId = store.appendAssistantTurn(convId, outReply,
        thinking: thinking,
        usage: usage,
        thinkingMs: thinkingMs,
        toolCalls: toolCalls,
        parts: outParts);
    // v1.4.34：审计 2026-11 bug #1 终点防御——上游任何畸形 usage 也不崩：
    // 字段缺失/字符串/null 一律回退 0，不再 `as int`（此前 OpenAI 兼容上游返回
    // Anthropic 风格 input/output_tokens 或缺字段时，流式完成后在此抛异常，
    // 落库中断）。摄入点已归一化，此处防御双保险。
    store.addUsage((usage['prompt_tokens'] as num?)?.toInt() ?? 0,
        (usage['completion_tokens'] as num?)?.toInt() ?? 0,
// v1.4.34 审计 A4：记录模型名，供按模型成本报表聚合。
        model: model,
// v3 审计不完整#13（第六十九批）：记录提供商 + 会话标签，供
// /api/usage/records 逐次查询与 per_provider 聚合。
        provider: provider, tag: convId);
    // v1.4.13：AI 通过 save_memory 工具写入记忆后，前端本地缓存需要刷新，
    // 否则「记忆库」页看不到新记忆 → 表现为「AI 保存记忆无效」。
    onEvent({'type': 'memory_changed'});
    onEvent({
      'type': 'done',
      'content': outReply,
      'message_id': msgId,
      'thinking': thinking,
      'usage': usage,
      'tool_calls': toolCalls ?? const [],
      // v1.4.12：done 带有序内容块，前端以此为准重建消息（与落库一致）
      if (outParts != null && outParts.isNotEmpty) 'parts': outParts,
      // v1.4.26：渲染配置下发（前端高级设置页可回填/预览）
      'render_config': renderCfg,
      // v1.4.27：Rust 核心层真实进入每轮业务路径——内容指纹（FNV-1a 64）
      // 供前端去重/缓存；引擎状态如实标注（.so 缺失时为 dart-fallback）。
      // 纯新增字段，不改写正文、parts 与 usage，历史契约零回归。
      'content_digest': AgnCore.instance.fnv1a64Hex(outReply),
      'rust_engine': AgnCore.instance.status()['engine'],
      'conversation_id': convId,
      // v1.4.2：取消路径的 done 带 cancelled（单一 done，前端只提示一次）
      if (cancelled) 'cancelled': true,
      // v5 审计 P2-25：outcome 三态（done 正常完成 / max_tokens 截断 /
      // interrupted 上游断流）。仅非 done 时下发——历史事件零变化，前端
      // 缺省按 done 处理。
      if (!cancelled && outcome != 'done') 'outcome': outcome,
    });
    await _autoTitle(convId, content);
    await _maybeAutoSummary(convId);
    // v1.4.34 审计 L5（上游同款实现）：建议追问——回复完成后生成 3 条
    // 建议问题，经 suggestions 事件下发（前端渲染一键插入）。
    // agent.suggestions.enabled !== true → 严格 no-op，零回归。
    // 生成失败 / 未配 Key → 静默跳过（不阻塞主流程，不伪造建议）。
    if (!cancelled && outReply.trim().isNotEmpty) {
      final sug = _cfgMap(store.config['agent'])['suggestions'];
      if (sug is Map && sug['enabled'] == true) {
        unawaited(_emitSuggestions(convId, outReply, onEvent)
            .catchError((_) {}));
      }
    }
    // v4 需求清单六章（第 102 批）：chat 模式三预设回答——回合结束（done
    // 已下发）后后台异步预思考「用户下一句可能说什么」，生成 3 条建议
    // 回复经 suggest_replies 事件下发。与上面的「建议追问」（L5，需显式
    // 开启、问的是问题）互补：本批给的是「用户视角的回复」。
    // **显式开启**（agent.suggest_replies.enabled == true，与 L5/自动总结
    // 同款先例——每回合多一次 LLM 调用是真实 token 成本，默认替用户花钱
    // 不妥）。不阻塞主流程：unawaited + 8s 超时；失败静默（增强体验非
    // 关键路径，绝不伪造建议）。
    if (!cancelled) {
      final conv = store.convById(convId);
      final convMode = conv?['mode']?.toString();
      if (shouldGenerateSuggestReplies(
        reply: outReply,
        mode: convMode,
        config: store.config['agent'],
        cancelled: cancelled,
      )) {
        unawaited(_emitSuggestReplies(convId, onEvent).catchError((_) {}));
      }
    }
  }

  /// v4 需求清单六章（第 102 批）：生成 chat 模式的 3 条预设回答。
  ///
  /// 复用 [_llmText]（标题/总结同款轻量一次性补全通道），模型取
  /// `task_models.title`（与标题生成同源，未配则回退默认模型链）；
  /// 8s 超时放弃；解析失败/无 Key/上游报错一律静默返回，不发空事件。
  /// 事件：`{type:'suggest_replies', conversation_id, items:[...]}`。
  Future<void> _emitSuggestReplies(
      String convId, void Function(Map<String, dynamic>) onEvent) async {
    final conv = store.convById(convId);
    if (conv == null) return;
    final recent = ((conv['messages'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
    final agent = _cfgMap(store.config['agent']);
    final taskModels = resolveTaskModels(
        _cfgMap(agent['task_models']),
        (agent['title_model'] ?? 'auto').toString());
    final suggestModel = (taskModels['title'] ?? 'auto').toString();

    final prompt = buildSuggestPrompt(recent);
    String? raw;
    try {
      raw = await (suggestModel == 'auto'
              ? _llmTextNoModel(prompt)
              : _llmText(prompt, suggestModel))
          .timeout(kSuggestTimeout);
    } catch (e) {
      // 超时/上游异常 → 静默放弃（不阻塞、不伪造）
      store.log('info', 'suggest', '建议回复生成放弃（$convId）：$e');
      return;
    }
    final items = parseSuggestReplies(raw);
    if (items.isEmpty) {
      // 如实记录「本轮没拿到可用建议」，前端不出 chip
      store.log('info', 'suggest', '建议回复为空（$convId，模型=$suggestModel）');
      return;
    }
    onEvent({
      'type': kSuggestEventType,
      'conversation_id': convId,
      'items': items,
    });
  }
  /// v1.4.34 审计 L5：生成 3 条建议追问（task_models.fast 专用模型，
  /// 失败静默——绝不伪造）。事件：{type:'suggestions', convId, items:[...]}。
  Future<void> _emitSuggestions(
      String convId, String reply, void Function(Map<String, dynamic>) onEvent) async {
    final agent = _cfgMap(store.config['agent']);
    final taskModels = resolveTaskModels(
        _cfgMap(agent['task_models']),
        (agent['title_model'] ?? 'auto').toString());
    final fastModel = (taskModels['fast'] ?? 'auto').toString();
    final model = fastModel == 'auto' ? '' : fastModel;
    final prompt = '以下是 AI 助手的回复：\n\n${reply.length > 2000 ? reply.substring(0, 2000) : reply}'
        '\n\n请生成 3 条用户可能想追问的问题（每条不超过 20 字）。'
        '只输出 3 行问题，不要编号、不要解释、不要引号。';
    try {
      final out = model.isEmpty
          ? await _llmTextNoModel(prompt)
          : await _llmText(prompt, model);
      final lines = (out ?? '')
          .split('\n')
          .map((l) => l.trim().replaceAll(RegExp(r'^[0-9]+[.、)\s]+'), ''))
          .where((l) => l.isNotEmpty && l.length <= 40)
          .take(3)
          .toList();
      if (lines.isEmpty) return;
      onEvent({
        'type': 'suggestions',
        'conversation_id': convId,
        'items': lines,
      });
    } catch (_) {
      // 建议 生成失败 → 静默（不阻塞、不伪造）
    }
  }

  /// v1.4.34 L5：走默认模型链（未配 fast 专用模型时）。
  Future<String?> _llmTextNoModel(String prompt,
      {int maxTokens = 256, double temperature = 0.3}) async {
    for (final m in store.models) {
      if (m['on'] != false) {
        return _llmText(prompt, (m['id'] ?? '').toString(),
            maxTokens: maxTokens, temperature: temperature);
      }
    }
    return null;
  }
  _LorebookHits? _pendingLorebookSystem;

  /// v1.4.25：从角色卡解析 Lorebook 命中条目（关键词 / constant），
  /// 只注入与当前用户输入相关的设定，最多 8 条 / 4000 字。
  /// v1.4.34 N2：条目级 position 分档（未声明 → system_after，历史行为零回归）。
  _LorebookHits _lorebookHits(Map<String, dynamic> persona, String userQuery) {
    final hits = _LorebookHits();
    dynamic raw = persona['character_book'] ?? persona['lorebook'];
    final tc = persona['tavern_card'];
    if (raw == null && tc is Map) {
      final data = tc['data'];
      raw = (data is Map ? data['character_book'] : null) ??
          tc['character_book'];
    }
    List<dynamic> entries;
    if (raw is Map && raw['entries'] is List) {
      entries = raw['entries'] as List;
    } else if (raw is List) {
      entries = raw;
    } else {
      return hits;
    }
    final q = userQuery.toLowerCase();
    var chars = 0;
    var count = 0;
    for (final e in entries) {
      if (e is! Map || e['enabled'] == false) continue;
      final keys = e['keys'];
      final keyList = keys is List
          ? keys.map((k) => k.toString().toLowerCase()).toList()
          : keys
              .toString()
              .split(',')
              .map((s) => s.trim().toLowerCase())
              .toList();
      final constant = e['constant'] == true;
      if (!constant && !keyList.any((k) => k.isNotEmpty && q.contains(k))) {
        continue;
      }
      final content = (e['content'] ?? '').toString();
      if (content.isEmpty) continue;
      if (chars + content.length > 4000) break;
      // v1.4.34 N2：position 分档（未声明 = system_after，历史行为）。
      final pos = (e['position'] ?? 'system_after').toString();
      switch (pos) {
        case 'system_before':
          hits.systemBefore.add(content);
          break;
        case 'chat_top':
          hits.chatTop.add(content);
          break;
        case 'chat_bottom':
          hits.chatBottom.add(content);
          break;
        case 'at_depth':
          hits.atDepth.add({
            'depth': ((e['depth'] ?? 0) as num).toInt(),
            'role': (e['role'] ?? 'system').toString(),
            'content': content,
          });
          break;
        case 'system_after':
        default:
          hits.systemAfter.add(content);
          break;
      }
      chars += content.length;
      if (++count >= 8) break;
    }
    return hits;
  }

  List<Map<String, dynamic>> _outputRegexRules() {
    final e = store.config['extras'];
    if (e is! Map || e['regex_rules'] is! List) {
      return const <Map<String, dynamic>>[];
    }
    return (e['regex_rules'] as List)
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  /// 顺序应用正则替换规则；非法正则跳过并记 warn，不抛。
  /// 支持 replacement 里的 $1..$9 反向引用。
  /// v1.4.34 审计 J1（SillyTavern RegexScript 语义）：
  /// - rule.type：findRegex（默认，历史行为）/ replaceRegex（带 replaceString）/
  ///   trimRegex（剥首尾空白）/ displayText（仅前端展示替换，不落库）；
  /// - rule.placement：ai_output（默认，历史行为）/ user_input_prompt（用户输入
  ///   发给模型前替换，不落库）。
  String _applyOutputFilters(
      String text, List<Map<String, dynamic>> rules,
      {String placement = 'ai_output'}) {
    if (rules.isEmpty) return text;
    var out = text;
    for (final r in rules) {
      if (r['enabled'] == false) continue;
      // v1.4.34 J1：placement 过滤——未声明（历史规则）视为 ai_output。
      final pl = (r['placement'] ?? 'ai_output').toString();
      if (pl != placement) continue;
      final type = (r['type'] ?? 'findRegex').toString();
      final pattern = (r['pattern'] ?? '').toString();
      if (pattern.isEmpty) continue;
      try {
        final flags = (r['flags'] ?? '').toString();
        final re = RegExp(pattern,
            caseSensitive: !flags.contains('i'),
            multiLine: flags.contains('m'));
        final dollar = String.fromCharCode(36);
        switch (type) {
          case 'trimRegex':
            out = out.replaceAllMapped(re, (m) => (m.group(0) ?? '').trim());
            break;
          case 'replaceRegex':
            final repl = (r['replaceString'] ?? r['replacement'] ?? '')
                .toString();
            out = out.replaceAllMapped(re, (m) {
              var s = repl;
              for (var i = 1; i <= 9 && i <= m.groupCount; i++) {
                s = s.replaceAll('$dollar$i', m.group(i) ?? '');
              }
              return s;
            });
            break;
          case 'displayText':
            // 仅展示层替换：落库正文不动（由前端渲染时可选应用），
            // 服务端此处与 findRegex 同效（历史兼容），区别在 UI 语义。
            out = out.replaceAllMapped(re, (m) {
              final repl = (r['replaceString'] ?? r['replacement'] ?? '')
                  .toString();
              var s = repl;
              for (var i = 1; i <= 9 && i <= m.groupCount; i++) {
                s = s.replaceAll('$dollar$i', m.group(i) ?? '');
              }
              return s;
            });
            break;
          case 'findRegex':
          default:
            final repl = (r['replacement'] ?? '').toString();
            out = out.replaceAllMapped(re, (m) {
              var s = repl;
              for (var i = 1; i <= 9 && i <= m.groupCount; i++) {
                s = s.replaceAll('$dollar$i', m.group(i) ?? '');
              }
              return s;
            });
            break;
        }
      } catch (_) {
        store.log('warn', 'llm', '跳过非法正则输出过滤规则: $pattern');
      }
    }
    return out;
  }

  /// 首条消息自动生成标题（设置真实生效）：
  /// agent.title_model = 'auto' 时用首条消息截断（本地启发式）；
  /// 指定模型时真实调用该模型生成 ≤12 字标题，失败回退截断。
  Future<void> _autoTitle(String convId, String userText) async {
    final agent = _cfgMap(store.config['agent']);
    // v1.4.25 §3-A1#7：分任务模型注册表（agent.task_models.title 优先）
    final taskModels = resolveTaskModels(
        _cfgMap(agent['task_models']),
        (agent['title_model'] ?? 'auto').toString());
    final titleModel = (taskModels['title'] ?? 'auto').toString();
    final conv = store.convById(convId);
    if (conv == null) return;
    final cur = (conv['title'] ?? '') as String;
    if (!cur.startsWith('新会话') || userText.trim().isEmpty) return;
    if (titleModel == 'auto') return; // store.appendExchange 已做截断兜底
    final t = await _llmText(
        '请为下面这条用户消息生成一个不超过12个字的对话标题，只输出标题本身，不要引号、不要解释：\n$userText',
        titleModel);
    final title = (t ?? '').replaceAll(RegExp(r'["“”\n]'), '').trim();
    if (title.isEmpty || title.length > 20) return;
    conv['title'] = title.length > 12 ? '${title.substring(0, 12)}…' : title;
    store.markDirty();
    store.log('info', 'title', '已用 $titleModel 生成标题：${conv['title']}');
  }

  /// 自动总结（设置真实生效）：达到 token/条数阈值时生成总结写入记忆库。
  /// agent.summary_model = 'auto' → 本地要点提取；指定模型 → 真实调用该
  /// 模型生成总结，失败回退要点提取。
  Future<void> _maybeAutoSummary(String convId) async {
    final agent = _cfgMap(store.config['agent']);
    final sum = _cfgMap(agent['summary']);
    if (sum['enabled'] != true) return;
    final conv = store.convById(convId);
    if (conv == null) return;
    final msgs = (conv['messages'] as List).cast<Map<String, dynamic>>();
    var totalChars = 0;
    for (final m in msgs) {
      totalChars += ((m['content'] ?? '') as String).length;
    }
    final tokenHit = totalChars ~/ 2 >= (sum['threshold'] ?? 20000);
    final countHit = sum['by_count'] == true &&
        msgs.length >= (sum['count_threshold'] ?? 30);
    if (!tokenHit && !countHit) return;
    final title = (agent['summary_title'] ?? '对话总结') as String;
    final summaryModel = (agent['summary_model'] ?? 'auto') as String;
    String body;
    if (summaryModel != 'auto') {
      final transcript = msgs
          .map((m) => '${m['role'] == 'user' ? '用户' : '助手'}：${m['content']}')
          .join('\n');
      final rules = (agent['summary_rules'] ?? '') as String;
      final generated = await _llmText(
          '请用中文将以下对话压缩为一份不超过200字的要点总结，直接输出总结内容'
          '${rules.isNotEmpty ? '。总结要求：$rules' : ''}：\n$transcript',
          summaryModel);
      body = generated ?? _extractPoints(msgs);
      if (generated != null) {
        store.log('info', 'summary', '已用 $summaryModel 生成会话总结');
      }
    } else {
      body = _extractPoints(msgs);
    }
    store.memories.add({
      'id': Ids.next('sum-'),
      'content': '[$title] 会话「${conv['title']}」（共 ${msgs.length} 条）：\n$body',
      'time': _now(),
      'source': '自动总结',
    });
    store.log('info', 'summary', '会话 $convId 触发自动总结（已写入记忆库）');
    store.markDirty();
  }

  /// 本地要点提取（summary_model=auto 或 LLM 失败时的兜底）
  String _extractPoints(List<Map<String, dynamic>> msgs) {
    final points = <String>[];
    for (var i = 0; i < msgs.length && points.length < 6; i += 2) {
      final c = (msgs[i]['content'] ?? '') as String;
      if (c.isEmpty) continue;
      points.add(c.length > 40 ? '${c.substring(0, 40)}…' : c);
    }
    return points.join('\n');
  }

  static String _now() {
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}

extension _First<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

/// 用户取消生成（WS 收到 cancel）；携带已生成的部分内容，
/// 取消时照常落库（用户要求：停止生成要保留已生成的东西）。
/// v1.4.2：partial 跨轮累积（多轮工具调用时=前轮文本+本轮部分）；
/// toolCalls=已执行完的工具（取消时一并落库，旧实现丢失）。
class _Cancelled implements Exception {
  final String partial;
  final String? thinking;
  final List<Map<String, dynamic>>? toolCalls;
  // v1.4.12：有序内容块（取消时同样保留时序）
  final List<Map<String, dynamic>>? parts;
  const _Cancelled(
      {this.partial = '', this.thinking, this.toolCalls, this.parts});
}

/// v1.4.17：上游失败（HTTP 错误/空内容/流中断），携带失败前已生成的
/// 部分内容——外层轮换重试耗尽后把 partial 落库，修复「消息生成失败
/// AI 已生成的内容被吞掉」。toString() 返回 message，保持外层
/// 状态码正则解析兼容。
class _UpstreamError implements Exception {
  final String message;
  final String partial;
  final String? thinking;
  final List<Map<String, dynamic>> parts;
  _UpstreamError(this.message,
      {this.partial = '', this.thinking, this.parts = const []});
  @override
  String toString() => message;
}

/// v1.4.34 审计 N2：世界书命中分档结果。
/// position：system_before/system_after/chat_top/chat_bottom/at_depth。
class _LorebookHits {
  final List<String> systemBefore = [];
  final List<String> systemAfter = [];
  final List<String> chatTop = [];
  final List<String> chatBottom = [];
  // at_depth：{depth, role, content}
  final List<Map<String, dynamic>> atDepth = [];
}

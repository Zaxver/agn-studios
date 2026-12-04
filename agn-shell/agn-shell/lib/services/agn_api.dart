/// AGN API client — v1.2.0 纯真实后端实现。
///
/// - 全部数据/聊天/终端/文件走 agn-server（REST + WS + JSON 持久化 + LLM 代理）。
/// - **没有任何本地模拟兜底**：后端未连接时方法抛 [BackendNotConnected]，
///   UI 显示明确错误（顶栏/设置页横幅 + 操作报错），绝不静默伪造数据。
/// - 「App 自带后端」= 进程内启动真实 agn-server（回环 11828，数据在文档目录）；
///   启动失败原因记录在 [embeddedError]，横幅可见，心跳定时器持续重试。
///
/// 注意：main_screen 对 stream 数据执行 `jsonDecode(data.toString())`，
/// 因此事件必须以 JSON 字符串推送。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:agn_server/bootstrap.dart' as server;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/agn_models.dart';
import '../l10n/app_strings.dart';

class _NoMockHttpOverrides extends HttpOverrides {
  // 不 override createHttpClient：基类默认返回未经 override 的真实 client
}

/// 后端未连接异常：所有数据/操作的诚实失败路径。
class BackendNotConnected implements Exception {
  final String detail;
  BackendNotConnected([this.detail = '']);
  @override
  String toString() => detail.isEmpty
      ? tr('后端未连接：请到「设置 → 后端」检查自带后端或远程地址')
      : trParams('后端未连接：{p0}', {'p0': detail});
}

class ImportResult {
  final bool ok;
  final int conversations;
  final int memories;
  final int personas;
  const ImportResult(
      {required this.ok,
      this.conversations = 0,
      this.memories = 0,
      this.personas = 0});
}

/// AGN API —— 与 agn-server 同协议的真实客户端。
class AgnApi {
  static AgnApi? _instance;

  /// flutter_test 的 TestWidgetsFlutterBinding 会把全局 HttpOverrides 换成
  /// _MockHttpOverrides（一切 HttpClient 返回 400）。v1.2.0 移除本地模拟后，
  /// UI 必须在 widget 测试里打真实 agn-server —— 用 zone-local 空 override
  /// 逃逸。生产环境 HttpOverrides.current == null，此包装零副作用。
  static final HttpOverrides _realHttpOverrides = _NoMockHttpOverrides();

  /// 真实 HttpClient（WS customClient 与 http 包共用，支持连接复用）
  static HttpClient _newRealHttpClient() =>
      _realHttpOverrides.createHttpClient(null);

  static T _bypassHttpMock<T>(T Function() body) => HttpOverrides.runZoned<T>(
      body,
      createHttpClient: (ctx) => _newRealHttpClient());

  /// 内嵌后端开关：main() 置 true 后，「App 自带后端」= 启动进程内真实
  /// agn-server（数据持久化在 App 文档目录）。false（测试环境）时由测试
  /// 自行 [configureRemote] 指向真实启动的 agn-server 实例。
  static bool embeddedEnabled = false;
  bool _embeddedStarting = false;
  DateTime? _embeddedStartAt; // 启动开始时刻（卡死保险依据）

  // ================= v1.4.6：前后端缝合（后端独立 isolate + 崩溃自愈） =================
  /// 后端跑在独立 isolate：与 UI 的错误域隔离——后端任何未捕获异常不再能
  /// 打崩整个 App（旧行为：后端炸 = 整个程序不可用）；isolate 退出后自动
  /// 重建（退避重启），UI 只短暂显示"重连中"。局域网广播（broadcast_lan
  /// → 监听 0.0.0.0）能力不变，由 isolate 内的 AgnServer 照常提供。
  Isolate? _backendIso;
  ReceivePort? _backendExitPort; // isolate 存活监视（onExit）
  SendPort? _backendCtrlPort; // 主 → 子：'stop' 优雅停止（先落盘）
  bool _backendDesired = false; // 期望后端运行（applyServerConfig/stopBackend 维护）
  int _restartAttempts = 0; // 崩溃自愈退避计数（成功后清零）

  /// v1.4.6：后端异常退出自动恢复中（UI 横幅/状态行显示）
  final ValueNotifier<bool> backendRestarting = ValueNotifier<bool>(false);

  /// 内嵌后端是否正在启动（UI 显示「自带后端启动中…」三态之一）
  bool get backendStarting => _embeddedStarting;

  factory AgnApi({String baseUrl = 'http://127.0.0.1:11828'}) =>
      _instance ??= AgnApi._(baseUrl);

  AgnApi._([this.baseUrl = 'http://127.0.0.1:11828']) {
    _loadPersistedConfig();
  }

  String baseUrl;

  /// 配置变更通知：设置页每次 patch 都会 bump（驱动主题/气泡/时间戳等实时生效）
  final ValueNotifier<int> configRevision = ValueNotifier<int>(0);

  /// v1.2.2：内嵌后端就绪通知。main() 启动时后端是**后台**拉起的（不阻塞
  /// 首帧），MainScreen 先挂载、首次 ping 会失败 → 若无此通知，用户要等
  /// 一个心跳周期才能自动连上（表现为"一直重连中，点重试才秒连"）。
  /// boot 完成即置 true，MainScreen 监听后自动重连。
  final ValueNotifier<bool> backendReady = ValueNotifier<bool>(false);

  // ===================== 后端连接（v1.2.0） =====================
  /// 非空时所有数据/聊天走真实 agn-server（REST + WS）。
  String? _remoteBase;
  WebSocketChannel? _remoteWs;
  bool get useRemote => _remoteBase != null;

  /// 当前连接地址（横幅/后端页状态行显示用）
  String? get remoteBase => _remoteBase;

  /// 内嵌后端启动失败原因（null = 无）。UI 横幅显示，绝不静默回退模拟。
  String? embeddedError;

  /// v1.4.0：内嵌后端数据目录（工作区/rootfs 在其下 workspace/ 子目录）
  String? dataDirPath;

  /// 连接状态描述（横幅/设置页用）
  /// v1.4.1：区分三态——启动中 / 已连接 / 失败原因；远程模式带完整地址。
  String get connectionDetail {
    if (backendStarting) return tr('自带后端启动中…');
    // v1.4.6：后端崩溃自愈中（isolate 已退出、退避重启进行时）
    if (backendRestarting.value) return tr('后端异常退出，自动恢复中…');
    if (useRemote) return trParams('已连接 {p0}', {'p0': _remoteBase});
    if (embeddedError != null) return trParams('内嵌后端启动失败：{p0}', {'p0': embeddedError});
    return tr('后端未连接（自带后端启动中或远程地址未配置）');
  }

  /// 由设置页调用：host+port → 启用远程；null → 断开。
  void configureRemote(String? host, int? port) {
    if (host == null || host.isEmpty || port == null || port == 0) {
      _remoteBase = null;
      try {
        _remoteWs?.sink.close();
      } catch (_) {}
      _remoteWs = null;
      return;
    }
    _remoteBase = 'http://$host:$port';
    embeddedError = null;
  }

  String get _remoteWsUrl => (_remoteBase ?? '')
      .replaceFirst('http', 'ws')
      .replaceFirst('https', 'wss');

  /// 连接超时（设置页「后端 → 连接超时」真实生效，秒）
  int get timeoutSeconds =>
      ((_config['server'] ?? const {}) as Map)['timeout'] as int? ?? 10;

  /// 心跳间隔（设置页「后端 → 心跳间隔」真实生效，秒）
  int get heartbeatSeconds =>
      ((_config['server'] ?? const {}) as Map)['heartbeat'] as int? ?? 15;

  /// 启动时自动连接后端（设置页开关；false = 启动不自动拉起，等手动连接）
  bool get autoConnect =>
      ((_config['server'] ?? const {}) as Map)['auto_connect'] as bool? ?? true;

  /// 所有数据方法的诚实守卫：未连接直接抛错，不伪造数据。
  void _ensure() {
    if (!useRemote) throw BackendNotConnected(embeddedError ?? '');
  }

  /// v1.3.0：公开的原始请求（调试器页的 rootfs 安装进度轮询等长任务用）。
  /// body 传 null 即 GET 语义；失败抛异常由调用方处理。
  Future<dynamic> httpRaw(String method, String path, [Object? body]) =>
      _http(method, path, body);

  /// v1.4.32: OAuth WebView token exchange uses this.
  Future<Map<String, dynamic>> httpPost(String path, {Map<String, dynamic>? body}) =>
      _http('POST', path, body) as Future<Map<String, dynamic>>;

  Future<dynamic> _http(String method, String path, [Object? body]) async {
    final base = _remoteBase!;
    final uri = Uri.parse('$base$path');
    final r = await _bypassHttpMock(() async {
      Future<http.Response> f;
      switch (method) {
        case 'POST':
          f = http.post(uri,
              body: jsonEncode(body ?? {}),
              headers: {'content-type': 'application/json'});
        case 'PUT':
          f = http.put(uri,
              body: jsonEncode(body ?? {}),
              headers: {'content-type': 'application/json'});
        case 'PATCH':
          f = http.patch(uri,
              body: jsonEncode(body ?? {}),
              headers: {'content-type': 'application/json'});
        case 'DELETE':
          f = http.delete(uri);
        default:
          f = http.get(uri);
      }
      return f.timeout(Duration(seconds: timeoutSeconds));
    });
    if (r.statusCode >= 400) {
      throw Exception('agn-server $method $path -> ${r.statusCode}');
    }
    return r.body.isEmpty ? null : jsonDecode(r.body);
  }

  // ===================== MCP 管理（v1.4.24） =====================
  // /api/mcp/* 端点：增删查 server、列出工具、手动调用、工具级启用配置。
  // 全部走 _ensure() + _http()，风格与上方数据方法一致；失败由调用方处理。

  /// GET /api/mcp/servers —— 返回已配置 server 的原始配置列表。
  /// 后端返回 `{servers: [...], ...}`，此处解包出 List。
  Future<List<dynamic>> mcpServers() async {
    _ensure();
    final d = await _http('GET', '/api/mcp/servers') as Map<String, dynamic>;
    return (d['servers'] as List?) ?? <dynamic>[];
  }

  /// POST /api/mcp/servers —— 添加 server，body 见后端契约。
  Future<Map<String, dynamic>> mcpAddServer(Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/mcp/servers', body)
        as Map<String, dynamic>;
    return d;
  }

  /// DELETE /api/mcp/servers/<name> —— 删除指定 server。
  Future<Map<String, dynamic>> mcpRemoveServer(String name) async {
    _ensure();
    final d = await _http(
            'DELETE', '/api/mcp/servers/${Uri.encodeComponent(name)}')
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/mcp/tools —— OpenAI function 形状的 MCP 工具 schema 列表。
  /// 后端返回 `{tools: [...], ...}`，此处解包出 List。
  Future<List<dynamic>> mcpTools() async {
    _ensure();
    final d = await _http('GET', '/api/mcp/tools') as Map<String, dynamic>;
    return (d['tools'] as List?) ?? <dynamic>[];
  }

  /// POST /api/mcp/call —— 手动调试工具调用。
  Future<Map<String, dynamic>> mcpCallTool(
      String name, Map<String, dynamic> arguments) async {
    _ensure();
    final d = await _http('POST', '/api/mcp/call', {
      'name': name,
      'arguments': arguments,
    }) as Map<String, dynamic>;
    return d;
  }

  /// GET /api/mcp/config —— 工具级启用配置，返回整个 map（含 disabled_tools）。
  Future<Map<String, dynamic>> mcpGetConfig() async {
    _ensure();
    final d = await _http('GET', '/api/mcp/config') as Map<String, dynamic>;
    return d;
  }

  /// POST /api/mcp/config —— 保存工具级启用配置。
  Future<Map<String, dynamic>> mcpSetConfig(Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/mcp/config', body)
        as Map<String, dynamic>;
    return d;
  }

  // ===================== v1.4.28 第 2/3 期新增端点 =====================
  // 全部走 _ensure() + _http()；失败抛异常由调用方处理，绝不伪造数据。
  // 对应后端 ApiV1428（lib/api_v1428.dart）。

  /// GET /api/qr/matrix —— Rust QR 真二维码矩阵；ok:false 时调用方如实降级为文本。
  Future<Map<String, dynamic>> qrMatrix(String text, {int ecc = 0}) async {
    _ensure();
    final q = Uri.encodeQueryComponent(text);
    final d = await _http('GET', '/api/qr/matrix?text=$q&ecc=$ecc')
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/agents —— 本地子 Agent 注册表。
  Future<Map<String, dynamic>> listSubAgents() async {
    _ensure();
    return await _http('GET', '/api/agents') as Map<String, dynamic>;
  }

  /// v5 审计 P0-2/P2-3：GET /api/agents/children?parent=<主会话id> ——
  /// 主会话的子代理子会话树（id/title/agent_id/status/rounds/elapsed_ms/depth）。
  Future<List<Map<String, dynamic>>> agentChildren(String parent) async {
    _ensure();
    final d = await _http('GET',
            '/api/agents/children?parent=${Uri.encodeQueryComponent(parent)}')
        as Map<String, dynamic>;
    final raw = (d['children'] as List?) ?? const [];
    return [
      for (final c in raw)
        if (c is Map) Map<String, dynamic>.from(c),
    ];
  }

  Future<Map<String, dynamic>> saveSubAgent(Map<String, dynamic> body) async {
    _ensure();
    return await _http('POST', '/api/agents', body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> deleteSubAgent(String id) async {
    _ensure();
    return await _http('DELETE', '/api/agents/${Uri.encodeComponent(id)}')
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> a2aAgentCard() async {
    _ensure();
    return await _http('GET', '/api/agents/card') as Map<String, dynamic>;
  }

  /// POST /api/agents/delegate —— 真实委派（走上游），失败如实返回 ok:false。
  Future<Map<String, dynamic>> delegateSubAgent(Map<String, dynamic> body) async {
    _ensure();
    return await _http('POST', '/api/agents/delegate', body)
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> memoryGraph() async {
    _ensure();
    return await _http('GET', '/api/memory/graph') as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> saveMemoryGraph(Map<String, dynamic> graph) async {
    _ensure();
    return await _http('POST', '/api/memory/graph', {'graph': graph})
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> listToolPkgs() async {
    _ensure();
    return await _http('GET', '/api/tool-pkgs') as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> validateToolPkg(Map<String, dynamic> manifest) async {
    _ensure();
    return await _http('POST', '/api/tool-pkgs/validate', {'manifest': manifest})
        as Map<String, dynamic>;
  }
  Future<Map<String, dynamic>> toolPkgInstallPlan(
      Map<String, dynamic> manifest) async {
    _ensure();
    return await _http('POST', '/api/tool-pkgs/install-plan',
            {'manifest': manifest})
        as Map<String, dynamic>;
  }
  /// v5 P1-13：卸载插件包（DELETE /api/tool-pkgs/<name>）。
  Future<Map<String, dynamic>> uninstallToolPkg(String name) async {
    _ensure();
    return await _http(
            'DELETE', '/api/tool-pkgs/${Uri.encodeComponent(name)}')
        as Map<String, dynamic>;
  }
  /// v5 P1-13：本地 AGNP manifest 直装（POST /api/tool-pkgs/install）。
  /// 安装前建议先 validate/install-plan 预览（既有客户端方法）。
  Future<Map<String, dynamic>> installToolPkg(Map<String, dynamic> manifest,
      {List<String> granted = const [], List<String> enabledTools = const []}) async {
    _ensure();
    return await _http('POST', '/api/tool-pkgs/install', <String, dynamic>{
      'manifest': manifest,
      'granted': granted,
      'enabled_tools': enabledTools,
    }) as Map<String, dynamic>;
  }
  /// v5 P0-11/P0-12：dsh 插件包 npm 安装（POST /api/tool-pkgs/install-dsh）。
  /// 八步链：registry 元数据 → tarball+integrity → 解包 → manifest 映射 →
  /// view 校验 → 脚本登记 → 安装；失败带 stage 如实返回。
  Future<Map<String, dynamic>> installDsh(String name, String version,
      {List<String> granted = const []}) async {
    _ensure();
    return await _http('POST', '/api/tool-pkgs/install-dsh', <String, dynamic>{
      'name': name,
      'version': version,
      'granted': granted,
    }) as Map<String, dynamic>;
  }
  /// v5 P1-27：插件消息菜单注册表（GET /api/plugins/msgmenu）。
  Future<Map<String, dynamic>> pluginMsgMenu() async {
    _ensure();
    return await _http('GET', '/api/plugins/msgmenu')
        as Map<String, dynamic>;
  }
  /// v5 P0-12：已安装 dsh 插件 view JSON（GET /api/plugins/<name>/views）。
  Future<Map<String, dynamic>> pluginViews(String name) async {
    _ensure();
    return await _http('GET', '/api/plugins/$name/views')
        as Map<String, dynamic>;
  }
  // —— v3 报告 7.2（第七十八批）：插件生态 AGNP v1 ——
  Future<Map<String, dynamic>> pluginSettingsGet(String name) async {
    _ensure();
    return await _http('GET', '/api/plugins/$name/settings')
        as Map<String, dynamic>;
  }
  Future<Map<String, dynamic>> pluginSettingsSet(
      String name, Map<String, dynamic> values) async {
    _ensure();
    return await _http('POST', '/api/plugins/$name/settings',
        {'values': values}) as Map<String, dynamic>;
  }
  Future<Map<String, dynamic>> pluginInvoke(
      String name, String tool, Map<String, dynamic> args) async {
    _ensure();
    return await _http('POST', '/api/plugins/$name/invoke',
        {'tool': tool, 'args': args}) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> getProxyConfigV28() async {
    _ensure();
    return await _http('GET', '/api/proxy/config') as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> setProxyConfigV28(
      Map<String, dynamic> config) async {
    _ensure();
    return await _http('POST', '/api/proxy/config', {'config': config})
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> modelCatalogV28(
      {String query = '', String provider = ''}) async {
    _ensure();
    final q = query.isEmpty ? '' : '&q=${Uri.encodeQueryComponent(query)}';
    final p = provider.isEmpty
        ? ''
        : '&provider=${Uri.encodeQueryComponent(provider)}';
    return await _http('GET', '/api/models/catalog?_=1$q$p')
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> translateHistoryV28({int limit = 50}) async {
    _ensure();
    return await _http('GET', '/api/translate/history?limit=$limit')
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> addTranslateHistoryV28(
      String text, String translated, String target) async {
    _ensure();
    return await _http('POST', '/api/translate/history', {
      'text': text,
      'translated': translated,
      'target': target,
    }) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> clearTranslateHistoryV28() async {
    _ensure();
    return await _http('DELETE', '/api/translate/history')
        as Map<String, dynamic>;
  }

  /// POST /api/tools/run —— 工具测试器真实试跑（P2-12 收口）。
  /// 返回 {ok, output, ...}；失败显示错误，不吞、不伪造。
  Future<Map<String, dynamic>> runToolV28(
      String tool, Map<String, dynamic> args) async {
    _ensure();
    return await _http('POST', '/api/tools/run', {
      'tool': tool,
      'args': args,
    }) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> getRenderConfigV28() async {
    _ensure();
    return await _http('GET', '/api/render/config') as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> setRenderConfigV28(
      Map<String, dynamic> config) async {
    _ensure();
    return await _http('POST', '/api/render/config', {'config': config})
        as Map<String, dynamic>;
  }

  // ============ v1.4.29：原生能力矩阵 + Rust 原语分派 ============

  /// GET /api/native/capabilities —— 诚实能力矩阵（18 项，无「已完成」状态）。
  Future<Map<String, dynamic>> nativeCapabilitiesV29(
      {String group = ''}) async {
    _ensure();
    final q = group.isEmpty ? '' : '?group=${Uri.encodeComponent(group)}';
    return await _http('GET', '/api/native/capabilities$q')
        as Map<String, dynamic>;
  }

  /// GET /api/native/summary —— 能力汇总（implemented_on_device 恒为 0）。
  Future<Map<String, dynamic>> nativeSummaryV29() async {
    _ensure();
    return await _http('GET', '/api/native/summary') as Map<String, dynamic>;
  }

  /// GET /api/native/health —— 矩阵诚实性 + Rust 原语一致性自检。
  Future<Map<String, dynamic>> nativeHealthV29() async {
    _ensure();
    return await _http('GET', '/api/native/health') as Map<String, dynamic>;
  }

  /// GET /api/native/ops —— Rust 侧已注册原语 op 列表（.so 缺失时 ok:false）。
  Future<Map<String, dynamic>> nativeOpsV29() async {
    _ensure();
    return await _http('GET', '/api/native/ops') as Map<String, dynamic>;
  }

  /// POST /api/native/dispatch —— 真实调用 Rust 原语（失败如实返回，不伪造）。
  Future<Map<String, dynamic>> nativeDispatchV29(
      String op, Map<String, dynamic> payload) async {
    _ensure();
    return await _http('POST', '/api/native/dispatch', <String, dynamic>{
      'op': op,
      'payload': payload,
    }) as Map<String, dynamic>;
  }

  /// POST /api/native/probe —— 把前端 Kotlin 真机探测结果交给后端归一化。
  Future<Map<String, dynamic>> nativeProbeV29(
      List<Map<String, dynamic>> probes) async {
    _ensure();
    return await _http('POST', '/api/native/probe', <String, dynamic>{
      'probes': probes,
    }) as Map<String, dynamic>;
  }

  // ============ v1.4.31：会话编排与创作能力 ============

  /// GET /api/parallel/summary —— 并行生成任务表汇总（含并发上限与各状态计数）。
  Future<Map<String, dynamic>> parallelSummaryV30() async {
    _ensure();
    return await _http('GET', '/api/parallel/summary') as Map<String, dynamic>;
  }

  /// GET /api/parallel/tasks —— 全部会话级生成任务快照。
  Future<Map<String, dynamic>> parallelTasksV30() async {
    _ensure();
    return await _http('GET', '/api/parallel/tasks') as Map<String, dynamic>;
  }

  /// POST /api/parallel/cancel —— 置指定会话为 cancelling（与 WS 停止双保险）。
  Future<Map<String, dynamic>> parallelCancelV30(String convId) async {
    _ensure();
    return await _http('POST', '/api/parallel/cancel', <String, dynamic>{
      'conversation_id': convId,
    }) as Map<String, dynamic>;
  }

  /// GET /api/parallel/config —— 当前并发上限与允许范围。
  Future<Map<String, dynamic>> parallelConfigV30() async {
    _ensure();
    return await _http('GET', '/api/parallel/config') as Map<String, dynamic>;
  }

  /// POST /api/parallel/config —— 热调整并发上限（1..8，越界后端如实拒绝）。
  Future<Map<String, dynamic>> setParallelConfigV30(int maxConcurrent) async {
    _ensure();
    return await _http('POST', '/api/parallel/config', <String, dynamic>{
      'max_concurrent': maxConcurrent,
    }) as Map<String, dynamic>;
  }

  /// GET /api/group/rooms —— 多角色群聊房间列表。
  Future<Map<String, dynamic>> groupRoomsV30() async {
    _ensure();
    return await _http('GET', '/api/group/rooms') as Map<String, dynamic>;
  }

  /// POST /api/group/rooms —— 新建群聊房间（members 需 id + name）。
  Future<Map<String, dynamic>> groupCreateV30(
      String id, List<Map<String, dynamic>> members,
      {String policy = 'roundRobin'}) async {
    _ensure();
    return await _http('POST', '/api/group/rooms', <String, dynamic>{
      'id': id,
      'members': members,
      'policy': policy,
    }) as Map<String, dynamic>;
  }

  /// GET /api/group/rooms/<id> —— 房间详情（含独立历史）。
  Future<Map<String, dynamic>> groupGetV30(String id) async {
    _ensure();
    return await _http('GET', '/api/group/rooms/${Uri.encodeComponent(id)}')
        as Map<String, dynamic>;
  }

  /// DELETE /api/group/rooms/<id> —— 删除房间。
  Future<Map<String, dynamic>> groupDeleteV30(String id) async {
    _ensure();
    return await _http('DELETE', '/api/group/rooms/${Uri.encodeComponent(id)}')
        as Map<String, dynamic>;
  }

  /// POST /api/group/rooms/<id>/turn —— 轮转 / @ 优先选下一位发言者。
  Future<Map<String, dynamic>> groupTurnV30(String id,
      {String lastText = '', int? seed}) async {
    _ensure();
    return await _http('POST',
        '/api/group/rooms/${Uri.encodeComponent(id)}/turn', <String, dynamic>{
      'last_text': lastText,
      if (seed != null) 'seed': seed,
    }) as Map<String, dynamic>;
  }

  /// POST /api/group/rooms/<id>/message —— 追加消息并回读独立历史。
  Future<Map<String, dynamic>> groupMessageV30(
      String id, Map<String, dynamic> msg) async {
    _ensure();
    return await _http(
        'POST', '/api/group/rooms/${Uri.encodeComponent(id)}/message', msg)
        as Map<String, dynamic>;
  }

  /// POST /api/group/mentions —— 提取文本里的 @ 提及（去重保序）。
  Future<Map<String, dynamic>> groupMentionsV30(String text) async {
    _ensure();
    return await _http('POST', '/api/group/mentions', <String, dynamic>{
      'text': text,
    }) as Map<String, dynamic>;
  }

  /// POST /api/card/prompt —— 角色卡结构化生成 prompt（本版不接真上游）。
  Future<Map<String, dynamic>> cardPromptV30(String idea,
      {String lang = 'zh'}) async {
    _ensure();
    return await _http('POST', '/api/card/prompt', <String, dynamic>{
      'idea': idea,
      'lang': lang,
    }) as Map<String, dynamic>;
  }

  /// POST /api/card/parse —— 解析模型输出为规范化角色卡。
  Future<Map<String, dynamic>> cardParseV30(String raw) async {
    _ensure();
    return await _http('POST', '/api/card/parse', <String, dynamic>{
      'raw': raw,
    }) as Map<String, dynamic>;
  }

  /// POST /api/card/validate —— 校验角色卡必填字段。
  Future<Map<String, dynamic>> cardValidateV30(
      Map<String, dynamic> card) async {
    _ensure();
    return await _http('POST', '/api/card/validate', <String, dynamic>{
      'card': card,
    }) as Map<String, dynamic>;
  }

  /// POST /api/code/diff —— Rust 代码 Diff 原语（.so 缺失时后端如实 503）。
  Future<Map<String, dynamic>> codeDiffV30(
      String op, Map<String, dynamic> payload) async {
    _ensure();
    return await _http('POST', '/api/code/diff', <String, dynamic>{
      'op': op,
      ...payload,
    }) as Map<String, dynamic>;
  }

  /// GET /api/v1430/render/config —— 渲染配置（前端 7 键真生效的数据源）。
  /// 独立路径，与 v1.4.28 的 GET /api/render/config 并存、零覆盖。
  Future<Map<String, dynamic>> renderConfigV30() async {
    _ensure();
    return await _http('GET', '/api/v1430/render/config') as Map<String, dynamic>;
  }

  /// GET /api/v1430/health —— 聚合自检（Rust 原语一致性 / 诚实矩阵 / 版本）。
  Future<Map<String, dynamic>> v1430HealthV30() async {
    _ensure();
    return await _http('GET', '/api/v1430/health') as Map<String, dynamic>;
  }

  /// 远程会话 JSON → Conversation（服务端 camelCase → 模型字段）
  /// v4 第 96 批：meta 子对象/顶层兼容字段归一进 model（folder/favorite/
  /// locked，读法与服务端 conversation_meta.dart 同构）。
  Conversation _convFromRemote(Map<String, dynamic> j) {
    final meta = j['meta'] is Map ? j['meta'] as Map : null;
    bool pickBool(String key) {
      dynamic v;
      if (meta != null && meta.containsKey(key)) {
        v = meta[key];
      } else if (j.containsKey(key)) {
        v = j[key];
      }
      if (v is bool) return v;
      if (v is num) return v != 0;
      if (v is String) {
        final s = v.toLowerCase().trim();
        if (s == 'true' || s == '1' || s == 'yes') return true;
        if (s == 'false' || s == '0' || s == 'no') return false;
      }
      return false;
    }

    String pickStr(String key) {
      if (meta != null && meta[key] != null) return meta[key].toString();
      return (j[key] ?? '').toString();
    }

    return Conversation(
      id: (j['id'] ?? '') as String,
      title: (j['title'] ?? '') as String,
      group: (j['group'] ?? '') as String,
      createdAt: (j['createdAt'] ?? '') as String,
      updatedAt: (j['updatedAt'] ?? '') as String,
      folder: pickStr('folder'),
      favorite: pickBool('favorite'),
      locked: pickBool('locked'),
      // v5 P2-6：归档态（meta.archived 优先、顶层兼容）。
      archived: pickBool('archived'),
// v4 第一百批：mode 归一（meta 优先、顶层兼容、非法/缺失 → code）。
      mode: normalizeConvMode(pickStr('mode')) ?? kDefaultConvMode,
      // v5 审计 P0-1/P0-2：子代理子会话字段（parent + meta.sub_agent）。
      parent: (j['parent'] ?? '').toString(),
      subAgentMeta: meta is Map && meta['sub_agent'] is Map
          ? Map<String, dynamic>.from(meta['sub_agent'] as Map)
          : null,
      messages: ((j['messages'] as List?) ?? [])
            .map((m) => ChatMessage.fromJson({
                  'id': m['id'],
                  'role': m['role'],
                  'content': m['content'],
                  'timestamp': m['timestamp'] ?? '',
                  'thinking': m['thinking'],
                  'thinking_ms': m['thinking_ms'],
                  'usage': m['usage'],
                  if (m['attachments'] != null) 'attachments': m['attachments'],
                  // v1.2.5：工具调用随消息落库——此前漏映射，导致生成中的
                  // 工具卡片在 done 后重取会话时被"吞掉"
                  if (m['tool_calls'] != null) 'tool_calls': m['tool_calls'],
                  // v1.4.0：分支快照随消息恢复（重启后分支仍可切换）
                  if (m['alts'] != null) 'alts': m['alts'],
                  if (m['branch_snapshots'] != null)
                    'branch_snapshots': m['branch_snapshots'],
                  // v5 P1-25：消息类型随映射保留（type='summary' 摘要卡片
                  // 此前在这一层被白名单丢弃——断链根因之一）
                  if (m['type'] != null) 'type': m['type'],
                }))
            .toList(),
    );
  }

  ApiKeyInfo _keyFromRemote(Map<String, dynamic> j) => ApiKeyInfo(
        kid: (j['kid'] ?? '') as String,
        dname: (j['dname'] ?? '') as String,
        realKey: (j['realKey'] ?? '') as String,
        prov: (j['prov'] ?? '') as String,
        status: (j['status'] ?? 'available') as String,
        cdDur: (j['cdDur'] ?? 60) as int,
        rpm: (j['rpm'] ?? 0) as int,
        tpm: (j['tpm'] ?? 0) as int,
        util: (j['util'] as num?)?.toDouble(),
        tftt: (j['tftt'] as num?)?.toInt(),
        tb: (j['tb'] as num?)?.toDouble() ?? 0,
        bb: (j['bb'] as num?)?.toDouble() ?? 0,
        req: (j['req'] ?? 0) as int,
        lastErr: (j['lastErr'] ?? '') as String,
        coolUntil: (j['cdUntil'] as num?)?.toInt() ?? 0,
      );

  /// 同步远程 Key 池到本地镜像（供网关 UI 渲染）
  Future<void> _syncRemoteKeys() async {
    if (!useRemote) return;
    try {
      final d = await _http('GET', '/api/keys') as Map<String, dynamic>;
      _recycled = (d['recycled'] as int?) ?? _recycled;
      _keys
        ..clear()
        ..addAll(((d['keys'] as List?) ?? const [])
            .map((k) => _keyFromRemote(Map<String, dynamic>.from(k)))
            .toList());
    } catch (_) {}
  }

  /// 远程 Key 池同步（公开包装，供 UI 手动刷新）
  Future<void> syncRemoteKeys() async => _syncRemoteKeys();

  // v5 P2-18：客户端主动发现——此前只有服务端被动 HTTP 发现（GET /agn.json
  // 挂在根级，无人扫就无人知），客户端没有任何「找到同网段 agn-server」的
  // 能力。这里补齐主动发现：对本机 Wi-Fi 网段 /24 做并发 /agn.json 探测，
  // 短超时（400ms）快速剔除不在线的主机。UDP/mDNS 无第三方包依赖在
  // Flutter 上需要原生插件（multicast 锁屏/省电差异大、Android Wi-Fi
  // 组播默认关），故选纯 Dart TCP 路线——http 包直连即可、零新增依赖。
  /// 扫描局域网内的 agn-server（本机 Wi-Fi 网段 /24，默认端口 11828）。
  /// 返回发现的 [{host, port, version}] 列表（按 host 排序）。
  /// [port] 显式指定端口（默认 11828）；[onProgress] 进度回调（已完成数）。
  Future<List<Map<String, dynamic>>> scanLanAgnServers(
      {int port = 11828, void Function(int done)? onProgress}) async {
    final results = <Map<String, dynamic>>[];
    // 本机 IP → 网段前缀（如 192.168.1.23 → '192.168.1.'）
    final ifaces = await NetworkInterface.list();
    String? prefix;
    for (final i in ifaces) {
      for (final addr in i.addresses) {
        final s = addr.address;
        // IPv4 且非回环（Wi-Fi/热点）；选第一个 /24 可推网段
        if (s.contains('.') && !s.startsWith('127.')) {
          final parts = s.split('.');
          if (parts.length == 4) {
            prefix = '${parts[0]}.${parts[1]}.${parts[2]}.';
            break;
          }
        }
      }
      if (prefix != null) break;
    }
    if (prefix == null) return results;
    var done = 0;
    // 1-254 并发探测（Future.wait 一次发满，每连接 400ms 超时）
    final probes = List.generate(254, (i) async {
      final host = '$prefix${i + 1}';
      try {
        final r = await http
            .get(Uri.parse('http://$host:$port/agn.json'))
            .timeout(const Duration(milliseconds: 400));
        if (r.statusCode == 200) {
          final j = jsonDecode(r.body);
          if (j is Map && j['service'] == 'agn-server') {
            return <String, dynamic>{
              'host': host,
              'port': (j['port'] ?? port) is int ? j['port'] : port,
              'version': (j['version'] ?? '').toString(),
            };
          }
        }
      } catch (_) {/* 不在线/非 AGN/超时——正常情况，静默 */}
      return null;
    }).map((f) async {
      final r = await f;
      done++;
      onProgress?.call(done);
      return r;
    });
    for (final r in await Future.wait(probes)) {
      if (r != null) results.add(r);
    }
    results.sort((a, b) => (a['host'] as String).compareTo(b['host'] as String));
    return results;
  }

  /// 根据 config.server 段应用后端模式（后端页保存后 / 启动时调用）：
  /// - start_local=true 且允许内嵌 → 启动进程内真实 agn-server（回环端口）
  /// - start_local=false → 连接外部设备上的 agn-server
  /// - 内嵌启动失败 → 记录 [embeddedError]（横幅可见），心跳定时器重试
  /// v1.2.0：改为 async（main 启动时可 await 内嵌就绪）；不再回退本地模拟。
  Future<void> applyServerConfig() async {
    // v1.4.34 修复：`?? {}` 的空 map 字面量推断为 Map<dynamic, dynamic>，
    // 强转 Map<String, dynamic> 在全新安装（_config['server'] 尚未写入）时必崩
    // （真机堆栈：OOBE _applyMode → patchConfig → applyServerConfig:680）。
    // 改为 is Map 容错转换（与 llm.dart _cfgMap 同构）。
    final cfg = _config['server'] is Map
        ? Map<String, dynamic>.from(_config['server'] as Map)
        : <String, dynamic>{};
    final startLocal = (cfg['start_local'] ?? true) as bool;
    // 广播范围：局域网 = 监听所有网卡（默认仅本机回环）
    final loopbackOnly = !((cfg['broadcast_lan'] ?? false) as bool);
    if (startLocal) {
      // 测试/非内嵌环境：连接目标由测试自行 configureRemote，不在此处理
      if (!embeddedEnabled) return;
      // v1.4.1：_embeddedStarting 卡死保险——若上次启动超过 12s 仍未返回
      // （如 platform channel 卡住），强制复位，否则后端开关永远无法再启。
      if (_embeddedStarting &&
          _embeddedStartAt != null &&
          DateTime.now().difference(_embeddedStartAt!) >
              const Duration(seconds: 12)) {
        _embeddedStarting = false;
      }
      if (_embeddedStarting) return;
      // v1.4.6（缝合）：就绪判据 = isolate 存活 + 地址已就位。子 isolate 的
      // AgnServer 静态状态主 isolate 不可见，不能再引用 server.AgnServer.running。
      if (_backendIso != null && _remoteBase != null) return; // 内嵌已就绪
      if (_backendIso == null && _remoteBase != null) {
        _remoteBase = null; // isolate 已死但地址残留（旧 bug 的残留态）
      }
      _embeddedStarting = true;
      _embeddedStartAt = DateTime.now();
      try {
        final docs = await _docFile('agn-data-placeholder');
        final dir = '${docs!.parent.path}/agn-data';
        dataDirPath = dir;
        // v1.4.0：广播端口可配置（server.broadcast_port，默认 11828）
        final port = (cfg['broadcast_port'] as num?)?.toInt() ?? 11828;
        _backendDesired = true;
        final bound = await _spawnBackendIsolate(
            dir: dir, port: port, loopbackOnly: loopbackOnly);
        _remoteBase = 'http://127.0.0.1:$bound';
        embeddedError = null;
        _restartAttempts = 0;
        backendRestarting.value = false;
        backendReady.value = true; // 就绪通知（MainScreen 自动重连）
        // v1.4.2：全量数据同步放后台——不再阻塞 backendReady（启动提速：
        // 旧实现 boot 串行等 6 路同步完成才放行主界面，实测多花 2-3 秒）
        unawaited(syncAllRemoteData());
      } catch (e) {
        // 内嵌启动失败：如实记录（横幅显示原因），设置页提供重试按钮。
        embeddedError = '$e';
        _remoteBase = null;
      } finally {
        _embeddedStarting = false;
        _embeddedStartAt = null;
      }
      return;
    }
    // v1.4.0：切到远程模式时停掉内嵌服务（释放端口，避免占用）
    await _killBackendIsolate();
    _backendDesired = false;
    final host = (cfg['remote_addr'] ?? '') as String;
    final port = (cfg['remote_port'] ?? 0) as int;
    if (!useRemote || _remoteBase != 'http://$host:$port') {
      configureRemote(host, port);
      // v1.4.2：远程数据同步同样后台化（不阻塞启动放行）
      if (useRemote) unawaited(syncAllRemoteData());
    }
  }

  /// v1.4.6：在独立 isolate 中拉起 agn-server，等待 ready 回传端口。
  /// isolate 崩溃（onExit）→ 若期望后端运行则按退避（1s×2^n，上限 30s）
  /// 自动重建——UI 无感恢复，这就是"后端炸了整个程序也能用"的保障。
  Future<int> _spawnBackendIsolate(
      {required String dir, required int port, required bool loopbackOnly}) {
    final readyPort = ReceivePort();
    final exitPort = ReceivePort();
    _backendExitPort = exitPort;
    final ready = Completer<int>();

    readyPort.listen((m) {
      final map = Map<String, dynamic>.from(m as Map);
      if (map['type'] == 'ctrl') {
        _backendCtrlPort = map['port'] as SendPort;
      } else if (map['type'] == 'error' && !ready.isCompleted) {
        ready.completeError(StateError((map['message'] ?? '') as String));
      } else if (map['type'] == 'ready' && !ready.isCompleted) {
        ready.complete((map['port'] as num).toInt());
      }
    });
    exitPort.listen((_) {
      // isolate 退出（崩溃 / stop 指令自毁）。清理并按需自愈重启。
      _backendIso = null;
      _backendCtrlPort = null;
      if (_backendDesired && !ready.isCompleted) {
        ready.completeError(StateError(tr('后端 isolate 在就绪前退出')));
        return;
      }
      if (_backendDesired) {
        // 崩溃自愈：退避重启（成功后 _restartAttempts 归零）
        _restartAttempts++;
        final delay = Duration(
            seconds: (1 << (_restartAttempts - 1)).clamp(1, 30));
        backendRestarting.value = true;
        backendReady.value = false;
        unawaited(Future.delayed(delay, () {
          if (_backendDesired && _backendIso == null) {
            unawaited(applyServerConfig());
          }
        }));
      }
    });

    return Isolate.spawn(
      _backendIsolateMain,
      _BackendBootMsg(
        dataDir: dir,
        port: port,
        loopbackOnly: loopbackOnly,
        reply: readyPort.sendPort,
      ),
      onExit: exitPort.sendPort,
    ).then((iso) {
      _backendIso = iso;
      return ready.future.timeout(const Duration(seconds: 12),
          onTimeout: () =>
              throw StateError(tr('后端 isolate 启动超时（12s 未就绪）')));
    });
  }

  /// v1.4.6：优雅停止内嵌 isolate（先发 stop 落盘，再 kill 兜底）
  Future<void> _killBackendIsolate() async {
    _backendDesired = false;
    backendRestarting.value = false;
    final ctrl = _backendCtrlPort;
    final iso = _backendIso;
    _backendIso = null;
    _backendCtrlPort = null;
    if (iso != null) {
      try {
        ctrl?.send('stop');
      } catch (_) {}
      // 给 800ms 优雅窗口（Store flush 最多 800ms 防抖 + AgnServer.stop）
      await Future<void>.delayed(const Duration(milliseconds: 800));
      iso.kill(priority: Isolate.beforeNextEvent);
    }
    _backendExitPort?.close();
    _backendExitPort = null;
  }

  /// v1.4.0：关闭内嵌后端（后端页开关 → 关）。停止服务 + 断连 + 通知 UI。
  Future<void> stopBackend() async {
    await _killBackendIsolate();
    _remoteBase = null;
    embeddedError = null;
    backendReady.value = false;
    try {
      _remoteWs?.sink.close();
    } catch (_) {}
    _remoteWs = null;
  }

  // ===================== 终端真实执行 / 工作区文件 =====================

  /// 终端执行命令：agn-server 沙箱 bash（cwd 由终端设置指定，服务端校验
  /// 必须落在沙箱内）。未连接抛 [BackendNotConnected]，执行失败返回错误文本。
  Future<String?> execCommand(String cmd, {String? cwd}) async {
    _ensure();
    try {
      final d = await _http('POST', '/api/terminal', {
        'cmd': cmd,
        if (cwd != null && cwd.trim().isNotEmpty) 'cwd': cwd.trim(),
      }) as Map<String, dynamic>;
      return (d['output'] ?? '') as String;
    } catch (e) {
      return trParams('执行失败: {p0}', {'p0': e});
    }
  }

  /// 工作区文件列表（未连接抛 [BackendNotConnected]）
  Future<List<Map<String, dynamic>>?> workspaceList(
      [String path = '.']) async {
    _ensure();
    final d = await _http(
            'GET', '/api/files?path=${Uri.encodeQueryComponent(path)}')
        as Map<String, dynamic>;
    return (d['entries'] as List)
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<String?> fileRead(String path) async {
    _ensure();
    final d = await _http(
            'GET', '/api/files/read?path=${Uri.encodeQueryComponent(path)}')
        as Map<String, dynamic>;
    return (d['content'] ?? '') as String;
  }

  Future<bool> fileWrite(String path, String content) async {
    _ensure();
    try {
      await _http('POST', '/api/files/write', {'path': path, 'content': content});
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> fileDelete(String path) async {
    _ensure();
    try {
      await _http('DELETE', '/api/files?path=${Uri.encodeQueryComponent(path)}');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 新建文件夹（POST /api/files/mkdir）
  Future<bool> fileMkdir(String path) async {
    _ensure();
    try {
      await _http('POST', '/api/files/mkdir', {'path': path});
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 重命名 / 移动（POST /api/files/rename）
  Future<bool> fileRename(String from, String to) async {
    _ensure();
    try {
      await _http('POST', '/api/files/rename', {'from': from, 'to': to});
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 导出整个工作区为 zip（GET /api/files/export），返回 zip 字节
  Future<List<int>?> workspaceExport() async {
    _ensure();
    try {
      final uri = Uri.parse('$_remoteBase/api/files/export');
      final r = await _bypassHttpMock(
              () => http.get(uri).timeout(const Duration(seconds: 60)));
      if (r.statusCode >= 400) return null;
      return r.bodyBytes;
    } catch (_) {
      return null;
    }
  }

  /// 真实上传附件到后端 workspace/uploads/。返回存储文件名（带时间戳前缀防冲突）。
  Future<String?> attachmentUpload(String name, List<int> bytes) async {
    _ensure();
    try {
      final stored = 'up-${DateTime.now().millisecondsSinceEpoch}-'
          '${name.replaceAll(RegExp(r'[^\w.\-\u4e00-\u9fa5]'), '_')}';
      final uri = Uri.parse(
          '$_remoteBase/api/files/upload?name=${Uri.encodeQueryComponent(stored)}');
      final r = await _bypassHttpMock(() => http
          .post(uri, body: bytes,
              headers: {'content-type': 'application/octet-stream'})
          .timeout(const Duration(seconds: 30)));
      if (r.statusCode >= 400) return null;
      return stored;
    } catch (_) {
      return null;
    }
  }

  /// v1.4.22：读取已发送附件的原始字节，供历史消息里的图片预览。
  /// 走与上传同一套 http 客户端（回环来源由后端鉴权豁免），
  /// 因此不需要在 Image.network 的 URL 里拼 token。
  Future<List<int>?> attachmentBytes(String storedName) async {
    _ensure();
    try {
      final uri = Uri.parse('$_remoteBase/api/files/raw?path=uploads/'
          '${Uri.encodeQueryComponent(storedName)}');
      final r = await _bypassHttpMock(
          () => http.get(uri).timeout(const Duration(seconds: 20)));
      if (r.statusCode >= 400) return null;
      return r.bodyBytes;
    } catch (_) {
      return null;
    }
  }

  /// 真实聊天 WS。未连接抛 [BackendNotConnected]。
  /// 每次返回**新**连接：main_screen 重连/重挂载时先关旧连接再取新，
  /// 复用已关闭的 channel 会抛 "Stream has already been listened to"。
  WebSocketChannel connectWs() {
    _ensure();
    final ws = IOWebSocketChannel.connect(
      '$_remoteWsUrl/ws',
      customClient: _newRealHttpClient(),
    );
    _remoteWs = ws; // cancel 转发始终指向最新连接
    return ws;
  }

  /// 远程聊天 socket（惰性创建；供 cancel 转发）
  WebSocketChannel remoteSocket() => connectWs();

  void invalidateRemoteSocket() {
    _remoteWs = null;
  }

  Duration timeout = const Duration(seconds: 5);

  static AgnApi get instance => _instance ??= AgnApi._();

  Map<String, dynamic> _config = {};

  // ===================== API Key 池（网关字段） =====================
  final List<ApiKeyInfo> _keys = [];
  int _recycled = 0;

  List<ApiKeyInfo> get apiKeys => List.unmodifiable(_keys);
  int get recycledCount => _recycled;

  /// 添加 Key（支持每行一个；行内 "名字 Key" 空格分隔）。真实持久化到服务端。
  Future<int> addApiKeys(String prov, String raw) async {
    _ensure();
    final d = await _http('POST', '/api/keys', {'prov': prov, 'raw': raw})
        as Map<String, dynamic>;
    await _syncRemoteKeys();
    return (d['added'] ?? 0) as int;
  }

  Future<void> deleteApiKey(String kid) async {
    _ensure();
    await _http('DELETE', '/api/keys/$kid');
    await _syncRemoteKeys();
  }

  /// 移动所有无效 Key 至回收站（真实落库）
  Future<int> recycleInvalidKeys() async {
    _ensure();
    final d = await _http('POST', '/api/keys/recycle') as Map<String, dynamic>;
    _recycled = (d['recycled'] ?? 0) as int;
    await _syncRemoteKeys();
    return _recycled;
  }

  Future<void> updateApiKey(String kid, {String? dname, String? realKey}) async {
    _ensure();
    await _http('PATCH', '/api/keys/$kid', {
      if (dname != null) 'dname': dname,
      if (realKey != null) 'realKey': realKey,
    });
    await _syncRemoteKeys();
  }

  /// v1.4.2：手动解除 Key 冷却/隔离（解除冷却端点）
  Future<void> releaseKeyCooldown(String kid) async {
    _ensure();
    try {
      await _http('DELETE', '/api/keys/$kid/cooldown', null);
    } catch (_) {}
    await _syncRemoteKeys();
  }

  /// v1.4.17：一键解除全部冷却/隔离（含 IP 限流），返回解除的 Key 数
  Future<int> clearAllCooldowns() async {
    _ensure();
    var n = 0;
    try {
      final r = await _http('POST', '/api/keys/cooldown-clear-all', null);
      n = (r['cleared'] as num?)?.toInt() ?? 0;
    } catch (_) {}
    await _syncRemoteKeys();
    return n;
  }

  /// 远程网关数据同步（提供商 + 模型目录，GET /api/providers | /api/models）
  Future<void> syncGateway() async {
    if (!useRemote) return;
    try {
      final p = await _http('GET', '/api/providers') as Map<String, dynamic>;
      providers
        ..clear()
        ..addAll(((p['providers'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList());
      final m = await _http('GET', '/api/models') as Map<String, dynamic>;
      models
        ..clear()
        ..addAll(((m['models'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList());
    } catch (_) {}
  }

  // —— 提供商 CRUD（真实持久化）——
  /// v5 审计 P0-10：内置供应商预设（17 家）下拉消费——此前 presets 端点
  /// 存在但三处建渠道入口全手填，预设零消费。失败返回空列表如实降级。
  Future<List<Map<String, dynamic>>> providerPresets() async {
    _ensure();
    try {
      final d = await _http('GET', '/api/providers/presets')
          as Map<String, dynamic>;
      final list = d['presets'] as List? ?? const [];
      return list
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<Map<String, dynamic>?> createProvider(
      String name, String base, String proto,
      {int rpmLimit = 60, int tpmLimit = 15000}) async {
    _ensure();
    try {
      final d = await _http('POST', '/api/providers', {
        'name': name,
        'base': base,
        'proto': proto,
        'rpmLimit': rpmLimit,
        'tpmLimit': tpmLimit,
      }) as Map<String, dynamic>;
      await syncGateway();
      return d;
    } catch (_) {
      return null;
    }
  }

  Future<bool> updateProvider(String id, Map<String, dynamic> patch) async {
    _ensure();
    try {
      await _http('PATCH', '/api/providers/$id', patch);
      await syncGateway();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> deleteProvider(String id) async {
    _ensure();
    try {
      await _http('DELETE', '/api/providers/$id');
      await syncGateway();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// v1.4.5：提供商余额（网关 quota 轮询）。服务端启动即探测并每
  /// 10 分钟自动刷新；[refresh]=true 时先触发一轮立即探测再读缓存。
  /// 返回 {balances: {provName: {...}}, probing: bool}；未连接返回空。
  Future<Map<String, dynamic>> fetchProviderBalances(
      {bool refresh = false}) async {
    _ensure();
    try {
      if (refresh) {
        await _http('POST', '/api/providers/balance/refresh');
      }
      final d = await _http('GET', '/api/providers/balance')
          as Map<String, dynamic>;
      return d;
    } catch (_) {
      return {'balances': <String, dynamic>{}, 'probing': false};
    }
  }

  /// 模型启停 / 编辑（PATCH /api/models/<id>）
  /// v1.2.3：id 可能含斜杠（如 deepseek-ai/DeepSeek-V3），必须编码，
  /// 否则路径被拆段 → 404 → 上层误报"后端未连接"
  Future<bool> updateModel(String id, Map<String, dynamic> patch) async {
    _ensure();
    try {
      await _http('PATCH', '/api/models/${Uri.encodeComponent(id)}', patch);
      await syncGateway();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 添加自定义模型（POST /api/models，v1.2.0）
  /// v3 报告 7.4（第七十二批）：模型级配置新字段（max_output / input_types /
  /// thinking_level，全部可选，缺席走后端缺省 → 零破坏旧调用方）。
  Future<bool> addModel(
      {required String id,
      required String prov,
      bool effort = false,
      bool vision = false,
      int ctx = 32768,
      int? maxOutput,
      List<String>? inputTypes,
      String? thinkingLevel}) async {
    _ensure();
    try {
      await _http('POST', '/api/models', {
        'id': id,
        'prov': prov,
        'effort': effort,
        'vision': vision,
        'ctx': ctx,
        if (maxOutput != null) 'max_output': maxOutput,
        if (inputTypes != null) 'input_types': inputTypes,
        if (thinkingLevel != null) 'thinking_level': thinkingLevel,
      });
      await syncGateway();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 删除模型（DELETE /api/models/<id>，v1.2.0）
  /// v1.2.3：id 含斜杠时必须编码（同 updateModel）
  Future<bool> deleteModel(String id) async {
    _ensure();
    try {
      await _http('DELETE', '/api/models/${Uri.encodeComponent(id)}');
      await syncGateway();
      return true;
    } catch (_) {
      return false;
    }
  }

  // ===================== 通用 =====================

  /// 生成取消：通知服务端中止 SSE 流
  /// v1.4.1：取消必须带会话 id——旧版发裸 {type:'cancel'}，后端置全局
  /// 取消标志且永不清理，停止一次后该端所有后续发送被立即取消（P0）。
  void cancelGeneration({String? conversationId}) {
    try {
      _remoteWs?.sink
          .add(jsonEncode({'type': 'cancel', 'conversation_id': conversationId}));
    } catch (_) {}
  }

  /// 后端就绪后同步全部远程数据（Key 池 / 提供商 / 模型 / 角色卡 / 记忆 / 注入 / 日志）
  Future<void> syncAllRemoteData() async {
    if (!useRemote) return;
    await Future.wait([
      _syncRemoteKeys(),
      syncGateway(),
      loadPersonas(),
      loadMemories(),
      loadInjects(),
      loadDebugLogs(),
    ]);
  }

  /// 真实健康检查（GET /api/health）；未配置后端地址 → false
  Future<bool> ping() async {
    if (!useRemote) return false;
    try {
      await _http('GET', '/api/health');
      return true;
    } catch (_) {
      return false;
    }
  }

  // ===================== 对话 =====================
  Future<List<Conversation>> getConversations() async {
    _ensure();
    final d = await _http('GET', '/api/conversations') as Map<String, dynamic>;
    unawaited(_syncRemoteKeys());
    return (d['conversations'] as List)
        .map((c) => _convFromRemote(Map<String, dynamic>.from(c)))
        .toList();
  }

  Future<Conversation> createConversation(String title) async {
    _ensure();
    final d = await _http('POST', '/api/conversations', {'title': title})
        as Map<String, dynamic>;
    return _convFromRemote(d);
  }

  /// v3 报告 B7（第六十一批）：REST 会话分叉——从指定消息（含）截断前缀
  /// fork 新会话。后端复制附件文件本体（删源附件 fork 引用不失效），
  /// 前端零旁路直连（此前 _branchFromMessage 逐条 appendMessage 旁路
  /// 丢附件引用 + 丢工具调用）。返回 fork 后的完整会话。
  Future<Conversation> forkConversation(
      String convId, String upToMsgId) async {
    _ensure();
    final d = await _http('POST', '/api/conversations/$convId/fork',
        {'up_to_msg_id': upToMsgId}) as Map<String, dynamic>;
    if (d['ok'] != true) {
      throw Exception('fork failed: ${d['error'] ?? 'unknown'}');
    }
    final forkedId = (d['forked_id'] ?? '') as String;
    return getConversation(forkedId);
  }

  Future<Conversation> getConversation(String id) async {
    _ensure();
    try {
      final d =
          await _http('GET', '/api/conversations/$id') as Map<String, dynamic>;
      return _convFromRemote(d);
    } catch (_) {
      throw Exception('Conversation not found');
    }
  }

  Future<void> deleteConversation(String id) async {
    _ensure();
    try {
      await _http('DELETE', '/api/conversations/$id');
    } catch (_) {}
  }

  Future<void> deleteMessage(String convId, String msgId) async {
    _ensure();
    try {
      await _http('DELETE', '/api/conversations/$convId/messages/$msgId');
    } catch (_) {}
  }

  /// 追加一条已有消息到会话（创建分支用；POST /messages）
  Future<void> appendMessage(String convId, ChatMessage msg) async {
    _ensure();
    try {
      await _http('POST', '/api/conversations/$convId/messages', {
        'role': msg.role,
        'content': msg.content,
        if (msg.thinking != null) 'thinking': msg.thinking,
        if (msg.usage != null)
          'usage': {
            'prompt_tokens': msg.usage!.promptTokens,
            'completion_tokens': msg.usage!.completionTokens,
            'total_tokens': msg.usage!.totalTokens,
          },
      });
    } catch (_) {}
  }

  Future<void> updateGroup(String convId, String group) async {
    _ensure();
    try {
      await _http('PATCH', '/api/conversations/$convId', {'group': group});
    } catch (_) {}
  }

  // —— 网关数据（服务端同步的镜像）——
  final List<Map<String, dynamic>> providers = [];
  final List<Map<String, dynamic>> models = [];
  final Map<String, dynamic> stats = {};
  final Map<String, dynamic> strategy = {};

  String providerName(String id) {
    for (final p in providers) {
      if (p['id'] == id) return p['name'] as String;
    }
    return id;
  }

  /// 模型显示名：提供商短名 / 模型名（如 商汤/gpt-5.2）
  String modelLabel(String modelId) {
    for (final m in models) {
      if (m['id'] == modelId) {
        final short = providerName(m['prov'] as String).split(' ').first;
        return '$short/$modelId';
      }
    }
    return modelId;
  }

  // ---------- 角色卡 ----------
  /// {id, name, avatar, color, desc, prompt, character_setting, opening_statement, ...}
  final List<Map<String, dynamic>> personas = [];

  /// 当前激活的角色卡名（聊天页输入框左下角显示）
  String activePersonaName = 'default';

  /// 从服务端加载角色卡（GET /api/personas）
  Future<void> loadPersonas() async {
    if (!useRemote) return;
    try {
      final d = await _http('GET', '/api/personas') as Map<String, dynamic>;
      personas
        ..clear()
        ..addAll(((d['personas'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList());
    } catch (_) {}
  }

  /// 新建角色卡（POST /api/personas 真实落库；v1.4.0 扩展字段）
  Future<Map<String, dynamic>?> addPersona(
      {required String name,
      String desc = '',
      String prompt = '',
      int color = 0xFFA5B4FC,
      String characterSetting = '',
      String openingStatement = '',
      String otherContentChat = '',
      String advancedCustomPrompt = '',
      String marks = '',
      List<String> tags = const []}) async {
    _ensure();
    try {
      final d = await _http('POST', '/api/personas', {
        'name': name,
        'desc': desc,
        'prompt': prompt,
        'color': color,
        'character_setting': characterSetting,
        'opening_statement': openingStatement,
        'other_content_chat': otherContentChat,
        'advanced_custom_prompt': advancedCustomPrompt,
        'marks': marks,
        'tags': tags,
      }) as Map<String, dynamic>;
      personas.add(Map<String, dynamic>.from(d));
      return d;
    } catch (_) {
      return null;
    }
  }

  /// 编辑角色卡（PATCH /api/personas/<id>）
  Future<bool> updatePersona(String id, Map<String, dynamic> patch) async {
    _ensure();
    try {
      await _http('PATCH', '/api/personas/$id', patch);
      await loadPersonas();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 删除角色卡（DELETE /api/personas/<id>）
  Future<bool> deletePersona(String id) async {
    _ensure();
    try {
      await _http('DELETE', '/api/personas/$id');
      personas.removeWhere((e) => e['id'] == id);
      return true;
    } catch (_) {
      return false;
    }
  }

  // ---------- 记忆库 ----------
  /// {id, content, time, source}
  final List<Map<String, dynamic>> memories = [];

  // ---------- v1.4.0：手动注入提示词分类 ----------
  /// {id, name, content, enabled}
  final List<Map<String, dynamic>> injects = [];

  Future<void> loadInjects() async {
    if (!useRemote) return;
    try {
      final d = await _http('GET', '/api/injects') as Map<String, dynamic>;
      injects
        ..clear()
        ..addAll(((d['injects'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList());
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> addInject(String name, String content,
      {bool enabled = true}) async {
    _ensure();
    try {
      final d = await _http('POST', '/api/injects',
          {'name': name, 'content': content, 'enabled': enabled})
          as Map<String, dynamic>;
      injects.add(Map<String, dynamic>.from(d));
      return d;
    } catch (_) {
      return null;
    }
  }

  Future<bool> updateInject(String id, Map<String, dynamic> patch) async {
    _ensure();
    try {
      await _http('PATCH', '/api/injects/$id', patch);
      await loadInjects();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> deleteInject(String id) async {
    _ensure();
    try {
      await _http('DELETE', '/api/injects/$id');
      injects.removeWhere((e) => e['id'] == id);
      return true;
    } catch (_) {
      return false;
    }
  }

  // ---------- v1.4.0：模型自动获取（OOBE/网关，带 apikey 拉上游 /models）----------
  Future<List<Map<String, dynamic>>> fetchUpstreamModels(
      String base, String key) async {
    _ensure();
    final d = await _http('POST', '/api/models/fetch',
        {'base': base, 'key': key}) as Map<String, dynamic>;
    if (d['error'] != null) throw Exception(d['error']);
    return ((d['models'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }
  /// v3 报告 7.4（第七十二批）：按提供商拉上游模型列表（POST /api/models/fetch
  /// {prov}）。后端从 provider 表取 base + 任一可用 Key；无 Key / 上游失败
  /// 如实抛错（不伪造）。用于模型编辑对话框的「获取模型」按钮。
  Future<List<Map<String, dynamic>>> fetchUpstreamModelsByProv(
      String prov) async {
    _ensure();
    final d = await _http('POST', '/api/models/fetch',
        {'prov': prov}) as Map<String, dynamic>;
    if (d['error'] != null) throw Exception(d['error']);
    return ((d['models'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }
  /// 模型级配置规范化（前端镜像 model_config.dart 纯函数；供编辑对话框校验）。
  /// max_output：1~1000000；input_types：text/image 子集（image 隐含 text）；
  /// thinking_level：off/low/medium/high。返回 null = 合法。
  static String? validateModelConfig({
    int? maxOutput,
    List<String>? inputTypes,
    String? thinkingLevel,
  }) {
    if (maxOutput != null && (maxOutput < 1 || maxOutput > 1000000)) {
      return '最大输出须在 1~1000000 之间';
    }
    if (inputTypes != null) {
      if (inputTypes.isEmpty) return '输入类型不能为空';
      for (final t in inputTypes) {
        if (t != 'text' && t != 'image') return '输入类型只支持文本/图片';
      }
    }
    if (thinkingLevel != null &&
        !['off', 'low', 'medium', 'high'].contains(thinkingLevel)) {
      return '思考档位只支持 关闭/低/中/高';
    }
    return null;
  }
  /// 新对话默认模型策略解析（镜像后端 resolveNewChatModel）：
  /// 'last' | '' → null（沿用上次）；'default:<id>' → 固定模型 id。
  static String? resolveNewChatModel(String? setting) {
    final s = (setting ?? '').trim();
    if (s == 'last' || s.isEmpty) return null;
    if (s.startsWith('default:')) {
      final id = s.substring(8).trim();
      return id.isEmpty ? null : id;
    }
    return null;
  }
  /// 新对话默认模型策略序列化。
  static String serializeNewChatModel(String mode, [String modelId = '']) {
    if (mode == 'default' && modelId.trim().isNotEmpty) {
      return 'default:${modelId.trim()}';
    }
    return 'last';
  }

  /// v1.4.0：消息落库（alts / branch_snapshots 持久化）
  Future<bool> persistMessage(
      String convId, String msgId, Map<String, dynamic> patch) async {
    _ensure();
    try {
      await _http('PATCH', '/api/conversations/$convId/messages/$msgId', patch);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 从服务端加载记忆（GET /api/memories）
  Future<void> loadMemories() async {
    if (!useRemote) return;
    try {
      final d = await _http('GET', '/api/memories') as Map<String, dynamic>;
      memories
        ..clear()
        ..addAll(((d['memories'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList());
    } catch (_) {}
  }

  /// 添加记忆（POST /api/memories 真实落库）
  Future<bool> addMemory(String content,
      {String source = '手动添加'}) async {
    _ensure();
    try {
      final d = await _http('POST', '/api/memories',
          {'content': content, 'source': source}) as Map<String, dynamic>;
      memories.add(Map<String, dynamic>.from(d));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 删除记忆（DELETE /api/memories/<id>）
  Future<bool> deleteMemory(String id) async {
    _ensure();
    try {
      await _http('DELETE', '/api/memories/$id');
    } catch (_) {
      return false;
    }
    memories.removeWhere((e) => e['id'] == id);
    return true;
  }

  // ---------- 调试器 ----------
  /// {time, level, tag, message}
  final List<Map<String, dynamic>> debugLogs = [];

  /// 该模型是否原生支持思考深度调节
  bool modelSupportsEffort(String modelId) {
    for (final m in models) {
      if (m['id'] == modelId) return m['effort'] == true;
    }
    return false;
  }

  /// 策略 dry-run：POST /api/strategy/dry-run 用真实 Key 池演算
  Future<List<Map<String, dynamic>>> strategyDryRun(String modelId) async {
    _ensure();
    final d = await _http('POST', '/api/strategy/dry-run', {'model': modelId})
        as Map<String, dynamic>;
    return ((d['candidates'] as List?) ?? const [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  /// 导出网关配置（提供商 / Key 池 / 模型目录 / 网关参数）为 JSON 字符串
  Future<String?> exportGatewayConfig() async {
    try {
      await _syncRemoteKeys(); // 确保 Key 池镜像最新
      final data = <String, dynamic>{
        'exported_at': DateTime.now().toIso8601String(),
        'providers': providers,
        'keys': _keys.map((k) => k.toJson()).toList(),
        'models': models,
        'gateway':
            (configSnapshot['gateway'] ?? <String, dynamic>{}) as Map<String, dynamic>,
      };
      return const JsonEncoder.withIndent('  ').convert(data);
    } catch (_) {
      return null;
    }
  }

  /// 导入网关配置 JSON（真实合并：提供商/Key/模型/网关参数写入后端）
  /// 返回成功导入的条目数；格式错误返回 -1
  /// [legacy] = 旧版导入：仅采纳提供商/Key/模型，保留当前全局设置（含冷却/鉴权）
  Future<int> importGatewayConfig(String jsonText, {bool legacy = false}) async {
    Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map<String, dynamic>) return -1;
      data = decoded;
    } catch (_) {
      return -1;
    }
    // v1.4.0：旧版 gateway.json 原格式自动识别——
    // 特征：顶层 default_cooldown_secs / max_attempts，或 providers[].base_url
    // + keys[].key。归一化成 AGN 格式（providers/keys/models/gateway）再导入。
    final isLegacyGatewayConfig = data['default_cooldown_secs'] != null ||
        (data['providers'] is List &&
            (data['providers'] as List).isNotEmpty &&
            (data['providers'] as List).first is Map &&
            ((data['providers'] as List).first as Map)['base_url'] != null);
    if (isLegacyGatewayConfig) {
      data = _normalizeAgConfig(data);
    }
    var imported = 0;
    // 提供商
    for (final p in (data['providers'] as List?) ?? const []) {
      if (p is! Map) continue;
      final m = Map<String, dynamic>.from(p);
      if (m['id'] != null && providers.any((e) => e['id'] == m['id'])) {
        if (await updateProvider(m['id'] as String, m)) imported++;
      } else if ((await createProvider(
              (m['name'] ?? tr('未命名')) as String,
              (m['base'] ?? '') as String,
              (m['proto'] ?? 'openai') as String,
              rpmLimit: (m['rpmLimit'] as num?)?.toInt() ?? 60,
              tpmLimit: (m['tpmLimit'] as num?)?.toInt() ?? 15000)) !=
          null) {
        imported++;
      }
    }
    // Key 池
    for (final k in (data['keys'] as List?) ?? const []) {
      if (k is! Map) continue;
      final m = Map<String, dynamic>.from(k);
      final key = (m['real_key'] ?? m['realKey'] ?? '') as String;
      if (key.isEmpty) continue;
      await addApiKeys((m['prov'] ?? tr('未知')) as String, key);
      imported++;
    }
    // 模型目录
    for (final m0 in (data['models'] as List?) ?? const []) {
      if (m0 is! Map) continue;
      final m = Map<String, dynamic>.from(m0);
      final id = (m['id'] ?? '') as String;
      if (id.isEmpty) continue;
      if (models.any((e) => e['id'] == id)) {
        if (await updateModel(id, m)) imported++;
      } else {
        if (await addModel(
            id: id,
            prov: (m['prov'] ?? tr('网关')) as String,
            effort: m['effort'] == true,
            ctx: (m['ctx'] as num?)?.toInt() ?? 32768)) {
          imported++;
        }
      }
    }
    // 网关参数（旧版导入跳过：保留当前全局设置）
    if (!legacy && data['gateway'] is Map) {
      await patchConfig(
          {'gateway': Map<String, dynamic>.from(data['gateway'] as Map)});
      imported++;
    }
    return imported;
  }

  /// 旧版 gateway.json → AGN 导入格式归一化。
  ///
  /// 旧版结构：providers[{name, base_url, protocol, keys[{key, display_name}],
  /// models[{id, enabled, context_length}], aliases}]，全局参数
  /// default_cooldown_secs / max_attempts / max_hold_secs。
  Map<String, dynamic> _normalizeAgConfig(Map<String, dynamic> sak) {
    final provs = <Map<String, dynamic>>[];
    final keys = <Map<String, dynamic>>[];
    final models = <Map<String, dynamic>>[];
    for (final p in (sak['providers'] as List?) ?? const []) {
      if (p is! Map) continue;
      final pm = Map<String, dynamic>.from(p);
      final name = (pm['name'] ?? tr('未命名')) as String;
      provs.add({
        'id': pm['id'] ?? name,
        'name': name,
        'base': pm['base_url'] ?? '',
        'proto': (pm['protocol'] ?? 'openai') as String,
      });
      for (final k in (pm['keys'] as List?) ?? const []) {
        if (k is! Map) continue;
        final km = Map<String, dynamic>.from(k);
        final key = (km['key'] ?? '') as String;
        if (key.isEmpty) continue;
        keys.add({'real_key': key, 'dname': km['display_name'] ?? '', 'prov': name});
      }
      for (final m in (pm['models'] as List?) ?? const []) {
        if (m is! Map) continue;
        final mm = Map<String, dynamic>.from(m);
        final id = (mm['id'] ?? '') as String;
        if (id.isEmpty) continue;
        models.add({
          'id': id,
          'prov': name,
          'on': mm['enabled'] != false,
          'ctx': (mm['context_length'] as num?)?.toInt() ?? 32768,
        });
      }
    }
    return {
      'providers': provs,
      'keys': keys,
      'models': models,
      'gateway': {
        if (sak['default_cooldown_secs'] != null)
          'cooldown': (sak['default_cooldown_secs'] as num).toInt(),
        if (sak['max_attempts'] != null)
          'max_retry': (sak['max_attempts'] as num).toInt(),
        if (sak['max_hold_secs'] != null)
          'hold': (sak['max_hold_secs'] as num).toInt(),
      },
    };
  }

  // ===================== 调试日志（远程真实日志） =====================
  /// GET /api/logs 拉取服务端真实运行日志
  Future<void> loadDebugLogs() async {
    if (!useRemote) return;
    try {
      final d = await _http('GET', '/api/logs') as Map<String, dynamic>;
      debugLogs
        ..clear()
        ..addAll(((d['logs'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList());
    } catch (_) {}
  }

  // ===================== 配置（即时保存，无需点击） =====================
  /// 常用配置段（后端 config 顶层分组）——启动早期/后端未达时补空段，
  /// 避免 UI 侧 `as Map<String, dynamic>` 在 const {} 上炸类型
  static const _configSections = [
    'general', 'agent', 'server', 'gateway', 'stats', 'terminal', 'waifu',
  ];

  /// v1.4.2：启动提速——直读内嵌后端持久化文件（agn-data/agn_data.json）的
  /// config 段（毫秒级），主题/语言/字号在 SplashGate 期间即时生效；
  /// 后端起来后再 getConfig() 以服务端为准覆盖。远程模式无本地文件则跳过。
  Future<void> loadCachedConfig() async {
    try {
      final docs = await _docFile('agn-data-placeholder');
      if (docs == null) return;
      final f = File('${docs.parent.path}/agn-data/agn_data.json');
      if (!f.existsSync()) return;
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final c = j['config'];
      if (c is Map && c.isNotEmpty) {
        _config = Map<String, dynamic>.from(c);
        configRevision.value++;
      }
    } catch (_) {/* 缓存读取失败不影响启动 */}
  }

  /// 当前配置快照（同步读取；UI 用于实时读取如上下文上限等）
  Map<String, dynamic> get configSnapshot {
    final out = Map<String, dynamic>.from(_config);
    for (final k in _configSections) {
      final v = out[k];
      out[k] = v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    }
    return out;
  }

  Future<Map<String, dynamic>> getConfig() async {
    _ensure();
    final d = await _http('GET', '/api/config') as Map<String, dynamic>;
    _config = d;
    unawaited(applyServerConfig());
    configRevision.value++;
    return Map.from(_config);
  }

  /// 局部更新配置并即时持久化（设置页每次点击即刻生效）。
  /// 返回 true=已同步到后端；false=后端未连接/写入失败（本地乐观合并，
  /// UI 即时反馈，重进设置页会以服务端为准）。
  Future<bool> patchConfig(Map<String, dynamic> patch) async {
    var ok = false;
    if (useRemote) {
      try {
        final d = await _http('PATCH', '/api/config', patch)
            as Map<String, dynamic>;
        _config = d;
        ok = true;
      } catch (_) {
        _mergeInto(_config, patch);
      }
    } else {
      _mergeInto(_config, patch);
    }
    unawaited(applyServerConfig());
    unawaited(_persistConfig());
    configRevision.value++; // 通知 UI（主题/外观实时生效）
    return ok;
  }

  Future<void> updateConfig(Map<String, dynamic> config) async {
    if (useRemote) {
      try {
        final d = await _http('PUT', '/api/config', config)
            as Map<String, dynamic>;
        _config = d;
      } catch (_) {
        _config = config;
      }
    } else {
      _config = config;
    }
    unawaited(applyServerConfig());
    unawaited(_persistConfig());
  }

  void _mergeInto(Map<String, dynamic> base, Map<String, dynamic> patch) {
    patch.forEach((key, value) {
      if (value is Map<String, dynamic> &&
          base[key] is Map<String, dynamic>) {
        _mergeInto(base[key] as Map<String, dynamic>, value);
      } else {
        base[key] = value;
      }
    });
  }

  static const _configFileName = 'agn_shell_settings.json';

  Future<File?> _docFile(String name) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/$name');
    } catch (_) {
      return null;
    }
  }

  /// v1.4.8：每对话工作区记忆文件（ConvWorkspaceStore 用，静态直调）
  static Future<File?> _docFileForConvWs() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/conv_ws.json');
    } catch (_) {
      return null;
    }
  }

  Future<File?> _configFile() => _docFile(_configFileName);

  Future<void> _loadPersistedConfig() async {
    try {
      final f = await _configFile();
      if (f == null || !f.existsSync()) return;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is Map<String, dynamic>) {
        _mergeInto(_config, decoded);
        // 启动恢复配置后应用后端模式（上次若选了远程后端则自动连接）
        if (autoConnect) unawaited(applyServerConfig());
      }
    } catch (_) {}
  }

  Future<void> _persistConfig() async {
    try {
      final f = await _configFile();
      if (f != null) {
        await f.writeAsString(jsonEncode(_config));
      }
    } catch (_) {}
  }

  // ===================== 输入草稿（跨启动恢复） =====================
  /// 聊天输入草稿：全屏输入与普通输入框共用一份，写入文件即时持久化。
  static const _draftFileName = 'agn_shell_draft.txt';
  String _draft = '';
  Future<void> _draftWriteChain = Future.value();

  Future<String> loadDraft() async {
    // 每次都读盘（无缓存）：聊天页重挂载（重启/恢复）都应拿到最新草稿；
    // 缓存位会让同进程内的第二次恢复拿到旧值（v1.2.0 修复）
    try {
      final f = await _docFile(_draftFileName);
      if (f != null && f.existsSync()) {
        _draft = await f.readAsString();
      }
    } catch (_) {}
    return _draft;
  }

  /// 保存草稿（写盘串行化，避免并发写同一文件；无 Timer，测试安全）
  void saveDraft(String text) {
    _draft = text;
    _draftWriteChain = _draftWriteChain.then((_) async {
      try {
        final f = await _docFile(_draftFileName);
        await f?.writeAsString(_draft);
      } catch (_) {}
    });
  }

  // ===================== 常用语（全屏输入浮窗用，跨启动持久化） =====================
  /// {id, content}
  final List<Map<String, dynamic>> snippets = [];
  bool _snippetsLoaded = false;
  Future<void> _snippetWriteChain = Future.value();
  static const _snippetsFileName = 'agn_shell_snippets.json';

  Future<void> ensureSnippetsLoaded() async {
    if (_snippetsLoaded) return;
    _snippetsLoaded = true;
    try {
      final f = await _docFile(_snippetsFileName);
      if (f != null && f.existsSync()) {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is List) {
          snippets
            ..clear()
            ..addAll(decoded.whereType<Map>().map(Map<String, dynamic>.from));
          return;
        }
      }
    } catch (_) {}
    if (snippets.isEmpty) {
      snippets.addAll([
        {'id': 's1', 'content': tr('请帮我检查这段代码的边界情况和潜在 bug')},
        {'id': 's2', 'content': tr('总结一下上面的内容，用要点列出')},
        {'id': 's3', 'content': tr('继续')},
      ]);
      persistSnippets();
    }
  }

  void persistSnippets() {
    _snippetWriteChain = _snippetWriteChain.then((_) async {
      try {
        final f = await _docFile(_snippetsFileName);
        await f?.writeAsString(jsonEncode(snippets));
      } catch (_) {}
    });
  }

  /// 判断会话是否为“新会话”（没有任何消息）
  bool isNewConversation(Conversation c) => c.messages.isEmpty;

  // ===================== 网关 =====================
  /// 网关数据（提供商 + Key 池 + 模型目录）= 服务端真实数据镜像
  Future<Map<String, dynamic>> getGateway() async {
    _ensure();
    await syncGateway();
    return {
      'providers': providers,
      'keys': _keys,
      'models': models,
      'recycled': _recycled,
      'auth': {'enabled': false, 'keys': <String>[]},
    };
  }

  /// Key 状态列表（GET /api/key-status 真实数据）
  Future<List<KeyStatusInfo>> getKeyStatus() async {
    _ensure();
    final d = await _http('GET', '/api/key-status') as Map<String, dynamic>;
    return ((d['status'] as List?) ?? const [])
        .map((e) => KeyStatusInfo(
              providerName: (e['prov'] ?? '') as String,
              keyId: (e['kid'] ?? '') as String,
              keyLabel: '',
              status: (e['status'] ?? 'unused') as String,
            ))
        .toList();
  }

  // ===================== 技能 =====================
  Future<List<SkillInfo>> getSkills() async {
    _ensure();
    final d = await _http('GET', '/api/skills') as Map<String, dynamic>;
    return (d['skills'] as List)
        .map((s) => SkillInfo(
              name: (s['name'] ?? '') as String,
              description:
                  ((s['description'] ?? s['desc']) ?? '') as String,
              version: (s['version'] ?? '1.0.0') as String,
              enabled: (s['enabled'] ?? true) as bool,
              source: (s['source'] ?? '') as String,
              prompt: (s['prompt'] ?? '') as String,
            ))
        .toList();
  }

  /// v1.4.11：内置技能仓库（GET /api/skill-repo）
  Future<List<SkillInfo>> getSkillRepo() async {
    _ensure();
    final d = await _http('GET', '/api/skill-repo') as Map<String, dynamic>;
    return (d['skills'] as List)
        .map((s) => SkillInfo(
              name: (s['name'] ?? '') as String,
              description: (s['desc'] ?? '') as String,
              version: '1.0.0',
              enabled: false,
              source: 'repo',
              prompt: (s['prompt'] ?? '') as String,
            ))
        .toList();
  }

  /// v1.4.11：安装技能（POST /api/skills upsert，默认关闭）
  Future<void> addSkill({
    required String name,
    required String desc,
    required String prompt,
    String source = 'file',
  }) async {
    _ensure();
    await _http('POST', '/api/skills',
        {'name': name, 'desc': desc, 'prompt': prompt, 'source': source});
  }

  /// v1.4.11：删除技能（DELETE /api/skills/<name>）
  Future<void> deleteSkill(String name) async {
    _ensure();
    await _http('DELETE', '/api/skills/$name', null);
  }
  /// 技能开关（PATCH /api/skills/<name> 真实持久化）
  Future<bool> toggleSkill(String name, bool enabled) async {
    _ensure();
    try {
      await _http('PATCH', '/api/skills/$name', {'enabled': enabled});
      return true;
    } catch (_) {
      return false;
    }
  }

  /// v1.4.34 审计 O1：技能三路导入（POST /api/skills/import）——
  /// github_url（GitHub 仓库 tar.gz） / zip_base64（本地 ZIP）/ markdown（单文本）。
  /// dryRun=true 时仅预览不入库；返回 {ok, imported, skills, saved}。
  Future<Map<String, dynamic>> importSkills({
    String? githubUrl,
    String? zipBase64,
    String? markdown,
    bool dryRun = false,
  }) async {
    _ensure();
    final body = <String, dynamic>{
      if (githubUrl != null) 'github_url': githubUrl,
      if (zipBase64 != null) 'zip_base64': zipBase64,
      if (markdown != null) 'markdown': markdown,
      'dry_run': dryRun,
    };
    final d = await _http('POST', '/api/skills/import', body);
    if (d is Map<String, dynamic>) return d;
    throw 'import 返回异常: $d';
  }


  // ===================== 内置插件（v1.4.11） =====================

  /// 内置扩展插件列表：[{id,name,desc,enabled}]
  Future<List<Map<String, dynamic>>> getPlugins() async {
    _ensure();
    final d = await _http('GET', '/api/plugins') as Map<String, dynamic>;
    return (d['plugins'] as List)
        .map((p) => Map<String, dynamic>.from(p as Map))
        .toList();
  }

  /// 插件开关（PATCH /api/plugins/<id>，持久化 config.plugins）
  Future<void> togglePlugin(String id, bool enabled) async {
    _ensure();
    await _http('PATCH', '/api/plugins/$id', {'enabled': enabled});
  }

  // ===================== 模型 =====================
  Future<List<ModelInfo>> getModels() async {
    _ensure();
    await syncGateway();
    return [
      for (final m in models)
        if (m['on'] != false) // 禁用的模型不出现在选择列表
          ModelInfo(
            id: m['id'] as String,
            provider: providerName(m['prov'] as String),
            contextLength: m['ctx'] as int? ?? 128000,
            // v5 审计 P1-21：图片支持按模型配置推导（input_types 含
            // 'image' 或旧 vision 开关），不再硬编码 true——纯文本模型
            // 发图会在上游报错或图被静默丢弃。
            supportsImages: ((m['input_types'] as List?)
                        ?.contains('image') ??
                    false) ||
                (m['vision'] == true),
          ),
    ];
  }

  // ===================== 消息收藏（v3 报告 B8：REST 已有、补前端）=====================
  /// 收藏列表（可按 conv_id / role 过滤）。
  Future<List<Map<String, dynamic>>> listMessageFavorites(
      {String? convId, String? role}) async {
    _ensure();
    final qs = <String>[
      if (convId != null && convId.isNotEmpty) 'conv_id=$convId',
      if (role != null && role.isNotEmpty) 'role=$role',
    ];
    final path =
        qs.isEmpty ? '/api/message-favorites' : '/api/message-favorites?${qs.join('&')}';
    final d = await _http('GET', path) as Map<String, dynamic>;
    final list = (d['favorites'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  /// v5 S-6：年度报告（GET /api/annual-report?year=YYYY）。
  /// 返回 null = 该年份尚未开始（后端 400）；失败抛异常如实上报。
  Future<Map<String, dynamic>?> fetchAnnualReport({int? year}) async {
    _ensure();
    final path = (year == null)
        ? '/api/annual-report'
        : '/api/annual-report?year=$year';
    final d = await _http('GET', path) as Map<String, dynamic>;
    final report = d['report'];
    if (report is Map) return Map<String, dynamic>.from(report);
    return null;
  }

  /// 收藏一条消息（幂等：同 conv+msg 已收藏返回 already=true）。
  /// 返回 (ok, already)——ok=false 表示会话/消息不存在（如实失败不伪造）。
  Future<({bool ok, bool already})> addMessageFavorite(
      String convId, String msgId, {String note = ''}) async {
    _ensure();
    try {
      final d = await _http('POST', '/api/message-favorites', {
        'conv_id': convId,
        'msg_id': msgId,
        if (note.isNotEmpty) 'note': note,
      }) as Map<String, dynamic>;
      return (ok: d['ok'] == true, already: d['already'] == true);
    } catch (_) {
      return (ok: false, already: false);
    }
  }

  /// 删除收藏（返回 false = 不存在）。
  Future<bool> deleteMessageFavorite(String favId) async {
    _ensure();
    try {
      final d = await _http('DELETE', '/api/message-favorites/$favId')
          as Map<String, dynamic>;
      return d['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// v5 P2-21：PATCH 收藏备注（原「删旧插新」hack 的正式替代）。
  Future<bool> patchMessageFavorite(String favId, String note) async {
    _ensure();
    try {
      final d = await _http('PATCH', '/api/message-favorites/$favId',
              {'note': note}) as Map<String, dynamic>;
      return d['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  // ===================== 统计 =====================
  Future<Map<String, dynamic>> getStats() async {
    _ensure();
    final d = await _http('GET', '/api/stats') as Map<String, dynamic>;
    final out = {
      'total_prompt_tokens': d['total_prompt_tokens'],
      'total_completion_tokens': d['total_completion_tokens'],
      'total_tokens': d['total_tokens'],
      'total_requests': d['total_requests'],
      'successful_requests': d['successful_requests'],
      'failed_requests': d['failed_requests'],
      'usage_log': (d['usage_log'] as List?) ?? const [],
    };
    _lastTotalTokens = (out['total_tokens'] as num?)?.toInt() ?? 0;
    return out;
  }

  // ---------- 会话级统计基线（stats.reset_on_new_chat 真实生效） ----------
  int _lastTotalTokens = 0;
  int _sessionBaselineTokens = 0;

  /// 新开会话时调用：开启「新会话清零当前会话统计」后，把当前累计值记为基线，
  /// 统计页的「本次会话」= 累计 − 基线；未开启则基线保持 0（自启动累计）。
  void noteNewSession() {
    final on = ((_config['stats'] ?? const {}) as Map)['reset_on_new_chat'] == true;
    if (on) _sessionBaselineTokens = _lastTotalTokens;
  }

  /// 本次会话 tokens（累计 − 基线，至少为 0）
  int get sessionTokens =>
      (_lastTotalTokens - _sessionBaselineTokens).clamp(0, 1 << 62);

  /// 清零统计（POST /api/stats/reset 真实生效）
  Future<bool> resetStats() async {
    _ensure();
    try {
      await _http('POST', '/api/stats/reset');
      return true;
    } catch (_) {
      return false;
    }
  }

  // ===================== 数据管理（数据页：导出/清空/恢复默认） =====================

  /// 清空所有对话（DELETE /api/conversations）
  Future<int> clearConversations() async {
    _ensure();
    try {
      final d =
          await _http('DELETE', '/api/conversations') as Map<String, dynamic>;
      return (d['cleared'] ?? 0) as int;
    } catch (_) {
      return 0;
    }
  }

  /// 恢复默认设置（POST /api/config/reset）
  Future<bool> resetConfig() async {
    _ensure();
    try {
      await _http('POST', '/api/config/reset');
      await getConfig();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 导出全部数据为 JSON（服务端真实数据）
  Future<Map<String, dynamic>> exportAllData() async {
    final cfg = await getConfig();
    return {
      'version': '1.2.0',
      'exported_at': DateTime.now().toIso8601String(),
      'config': cfg,
      'conversations': [
        for (final c in (await getConversations()))
          {
            'id': c.id,
            'title': c.title,
            'group': c.group,
            'createdAt': c.createdAt,
            'updatedAt': c.updatedAt,
            'messages': [
              for (final m in c.messages)
                {
                  'role': m.role,
                  'content': m.content,
                  if (m.thinking != null) 'thinking': m.thinking,
                  if (m.usage != null)
                    'usage': {
                      'prompt_tokens': m.usage!.promptTokens,
                      'completion_tokens': m.usage!.completionTokens,
                      'total_tokens': m.usage!.totalTokens,
                    },
                },
            ],
          },
      ],
      'personas': personas,
      'memories': memories,
    };
  }

  // ============ v4 审计批（第 104 批）：数据导出与导入（服务端端点） ============
  /// AGN 自有格式全量导出（GET /api/export）——返回 .agn.json 内容本体。
  /// 敏感凭据（API Key / vault / 云同步密码 / 网关令牌）由服务端过滤，
  /// 前端不做二次拼装，直接落盘即为完整导出文件。
  Future<Map<String, dynamic>> exportAgnData() async {
    _ensure();
    final d = await _http('GET', '/api/export');
    if (d is Map<String, dynamic>) return d;
    throw '导出返回异常: $d';
  }

  /// AGN 自有格式导入（POST /api/import）——body 为导出文件 JSON 本体。
  /// 会话按 id 去重（已存在 → skipped），事务式：任一校验失败零写入。
  Future<Map<String, dynamic>> importAgnData(Map<String, dynamic> data) async {
    _ensure();
    final d = await _http('POST', '/api/import', data);
    if (d is Map<String, dynamic>) return d;
    throw '导入返回异常: $d';
  }

  /// 导出为其他家格式（POST /api/export/target）。
  /// [format]：dshgo / operit / rikkahub（别名 dsh-go、rikka 由服务端归一）。
  /// [ids] 指定会话；[all]=true 导出全部。dshgo 返回 files 文本数组
  /// （单会话文件，多会话需逐个保存）。
  Future<Map<String, dynamic>> exportToTargetFormat({
    required String format,
    List<String>? ids,
    bool all = false,
  }) async {
    _ensure();
    final body = <String, dynamic>{
      'format': format,
      if (all) 'all': true,
      if (ids != null && ids.isNotEmpty) 'conversation_ids': ids,
    };
    final d = await _http('POST', '/api/export/target', body);
    if (d is Map<String, dynamic>) return d;
    throw '导出返回异常: $d';
  }

  /// DeepSeek 网页端单会话 JSON 导入（POST /api/import/deepseek）。
  /// [data] 为 chat_sessions/<uuid>.json 解析出的会话对象。
  Future<Map<String, dynamic>> importDeepSeekWeb(Map<String, dynamic> data) async {
    _ensure();
    final d = await _http('POST', '/api/import/deepseek', {'data': data});
    if (d is Map<String, dynamic>) return d;
    throw '导入返回异常: $d';
  }

  /// 导入备份数据。
  /// - config：整体覆盖（恢复设置的既有语义）
  /// - conversations / memories / personas：按 [mergePolicy] 真实合并
  ///   'skip'      跳过已存在项（对话按标题、记忆按内容、角色卡按名称匹配）
  ///   'overwrite' 用备份替换已存在项
  ///   'keep_both' 全部追加（可能产生重复）
  Future<ImportResult> importAllData(Map<String, dynamic> data,
      {String mergePolicy = 'skip'}) async {
    var convN = 0, memN = 0, perN = 0;
    try {
      if (data['config'] is Map) {
        await updateConfig(Map<String, dynamic>.from(data['config'] as Map));
      }
      // —— 对话（按标题判重） ——
      final existingConvs = await getConversations();
      for (final c in (data['conversations'] as List?) ?? const []) {
        final m = Map<String, dynamic>.from(c as Map);
        final title = (m['title'] ?? '') as String;
        final dup = existingConvs.where((e) => e.title == title).firstOrNull;
        if (dup != null && mergePolicy == 'skip') continue;
        if (dup != null && mergePolicy == 'overwrite') {
          await deleteConversation(dup.id);
        }
        final created =
            await createConversation(title.isEmpty ? tr('导入的对话') : title);
        for (final msg in (m['messages'] as List?) ?? const []) {
          final mm = Map<String, dynamic>.from(msg as Map);
          await appendRemoteMessage(
              created.id,
              mm['role'] as String? ?? 'user',
              mm['content'] as String? ?? '',
              thinking: mm['thinking'] as String?,
              usage: mm['usage'] is Map
                  ? Map<String, dynamic>.from(mm['usage'] as Map)
                  : null);
        }
        convN++;
      }
      // —— 记忆（按内容判重） ——
      for (final mem in (data['memories'] as List?) ?? const []) {
        final mm = Map<String, dynamic>.from(mem as Map);
        final content = (mm['content'] ?? '') as String;
        if (content.trim().isEmpty) continue;
        final dup = memories.where((e) => e['content'] == content).firstOrNull;
        if (dup != null && mergePolicy == 'skip') continue;
        if (dup != null && mergePolicy == 'overwrite') {
          await deleteMemory(dup['id'] as String);
        }
        await addMemory(content, source: (mm['source'] ?? tr('导入')) as String);
        memN++;
      }
      // —— 角色卡（按名称判重） ——
      for (final p in (data['personas'] as List?) ?? const []) {
        final pm = Map<String, dynamic>.from(p as Map);
        final name = (pm['name'] ?? '') as String;
        final dup = personas.where((e) => e['name'] == name).firstOrNull;
        if (dup != null && mergePolicy == 'skip') continue;
        if (dup != null && mergePolicy == 'overwrite') {
          await deletePersona(dup['id'] as String);
        }
        await addPersona(
          name: name,
          desc: (pm['desc'] ?? '') as String,
          prompt: (pm['prompt'] ?? '') as String,
          color: (pm['color'] as int?) ?? 0xFFA5B4FC,
        );
        perN++;
      }
      return ImportResult(
          ok: true,
          conversations: convN,
          memories: memN,
          personas: perN);
    } catch (_) {
      return const ImportResult(ok: false);
    }
  }

  /// 远程追加一条消息（导入用）
  Future<void> appendRemoteMessage(String convId, String role, String content,
      {String? thinking, Map<String, dynamic>? usage}) async {
    _ensure();
    try {
      await _http('POST', '/api/conversations/$convId/messages', {
        'role': role,
        'content': content,
        if (thinking != null) 'thinking': thinking,
        if (usage != null) 'usage': usage,
      });
    } catch (_) {}
  }

  /// 清空记忆库（DELETE /api/memories）
  Future<int> clearMemories() async {
    _ensure();
    try {
      final d = await _http('DELETE', '/api/memories') as Map<String, dynamic>;
      memories.clear();
      return (d['cleared'] ?? 0) as int;
    } catch (_) {
      return 0;
    }
  }

  /// 清空调试日志（POST /api/logs/clear）
  Future<bool> clearDebugLogs() async {
    _ensure();
    try {
      await _http('POST', '/api/logs/clear');
      debugLogs.clear();
      return true;
    } catch (_) {
      return false;
    }
  }

  // ===================== 网关设置（冷却/重试/路由/鉴权） =====================

  /// IP 限流状态（提供商名 → 解除 epoch 秒）。GET /api/gateway 的 ip_limited；
  /// 网关自动检测：同源 Key 短窗内接连 429 → 按公网 IP 限流（全提供商同冷）
  final Map<String, int> ipLimited = {};

  /// IP 限流全局剩余秒数（0 = 未限流；取所有提供商中最大剩余）
  /// v1.4.19：修复单位错位——旧实现用「毫秒 until − 秒 now」算出巨值
  ///（实测横幅显示「2147483639 秒后自动恢复」而明细行实时计算已为 0）
  int get ipLimitedLeft {
    if (ipLimited.isEmpty) return 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    var maxLeft = 0;
    for (final until in ipLimited.values) {
      final left = ((until - now) ~/ 1000).clamp(0, 1 << 31);
      if (left > maxLeft) maxLeft = left;
    }
    return maxLeft;
  }

  /// 读取网关设置（GET /api/gateway；失败回退 config.gateway 镜像）
  /// 顺带解析 ip_limited 到 [ipLimited]
  Future<Map<String, dynamic>> getGatewaySettings() async {
    if (useRemote) {
      try {
        final g = await _http('GET', '/api/gateway') as Map<String, dynamic>;
        ipLimited
          ..clear()
          ..addAll(((g['ip_limited'] as Map?) ?? const {})
              .map((k, v) => MapEntry(k as String, (v as num).toInt())));
        return g;
      } catch (_) {}
    }
    return Map<String, dynamic>.from(
        (_config['gateway'] ?? <String, dynamic>{}) as Map<String, dynamic>);
  }

  /// 保存网关设置（PATCH /api/gateway）
  Future<bool> patchGatewaySettings(Map<String, dynamic> patch) async {
    if (useRemote) {
      try {
        await _http('PATCH', '/api/gateway', patch);
        return true;
      } catch (_) {
        return false;
      }
    }
    _patchConfigLocalGateway(patch);
    return true;
  }

  /// 未连接时网关设置先并入本地配置镜像（连接后随 config 同步）——乐观更新
  void _patchConfigLocalGateway(Map<String, dynamic> patch) {
    _mergeInto(_config, {'gateway': patch});
    unawaited(_persistConfig());
  }

  // ===================== v1.4.25 扩展功能 REST 增量 =====================
  // 以下端点由主 agent 在 agn-server 侧实现；全部走 _ensure() + _http()，
  // 风格与 v1.4.24 的 MCP 方法一致。统一解包规则：后端返回 {xxx:[...]} 时
  // 取对应 List、返回 {text:String} 时取字符串、其余返回整张 Map；失败一律
  // 让异常冒泡，由 ExtrasScreen 负责渲染错误，不在此吞掉。

  /// GET /api/tool-permissions —— 工具权限策略配置。
  Future<Map<String, dynamic>> getToolPermissions() async {
    _ensure();
    final d = await _http('GET', '/api/tool-permissions')
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/tool-permissions —— 保存工具权限策略。
  Future<Map<String, dynamic>> setToolPermissions(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/tool-permissions', body)
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/messages/search?q=<>&conv=<> —— 消息全文搜索，
  /// 后端返回 {hits:[...]}，此处解包出 List。
  Future<List<dynamic>> searchMessages(String query, {String? convId}) async {
    _ensure();
    final q = Uri.encodeComponent(query);
    var conv = '';
    if (convId != null) {
      conv = '&conv=${Uri.encodeComponent(convId)}';
    }
    final d = await _http('GET', '/api/messages/search?q=$q$conv')
        as Map<String, dynamic>;
    return (d['hits'] as List?) ?? <dynamic>[];
  }

  /// PATCH /api/conversations/<id>/meta —— 更新会话收藏/锁定/文件夹等元数据。
  Future<Map<String, dynamic>> updateConversationMeta(
      String id, Map<String, dynamic> patch) async {
    _ensure();
    final d = await _http(
            'PATCH', '/api/conversations/${Uri.encodeComponent(id)}/meta', patch)
        as Map<String, dynamic>;
    return d;
  }
  // v4 目标系统（第 94 批）：会话级 goal（active/done/cleared 三态）。
  /// POST /api/conversations/<id>/goal {text} —— 设定目标（active）。
  Future<Map<String, dynamic>> setGoal(String convId, String text) async {
    _ensure();
    final d = await _http('POST',
        '/api/conversations/${Uri.encodeComponent(convId)}/goal', {'text': text})
        as Map<String, dynamic>;
    return d;
  }
  /// GET /api/conversations/<id>/goal —— 查询目标 {status,text,updated_at}。
  Future<Map<String, dynamic>> getGoal(String convId) async {
    _ensure();
    final d = await _http(
        'GET', '/api/conversations/${Uri.encodeComponent(convId)}/goal')
        as Map<String, dynamic>;
    return d;
  }
  /// PATCH /api/conversations/<id>/goal {status:'done'} —— 完成目标。
  Future<Map<String, dynamic>> completeGoal(String convId) async {
    _ensure();
    final d = await _http('PATCH',
        '/api/conversations/${Uri.encodeComponent(convId)}/goal', {'status': 'done'})
        as Map<String, dynamic>;
    return d;
  }
  /// v5 P1-10：PATCH /api/conversations/<id>/goal {status} —— 五态迁移。
  /// status ∈ active/paused/blocked/done（服务端白名单校验，非法 400/409）。
  Future<Map<String, dynamic>> transitionGoal(
      String convId, String status) async {
    _ensure();
    final d = await _http('PATCH',
        '/api/conversations/${Uri.encodeComponent(convId)}/goal',
        {'status': status}) as Map<String, dynamic>;
    return d;
  }
  /// DELETE /api/conversations/<id>/goal —— 清除目标。
  Future<Map<String, dynamic>> clearGoal(String convId) async {
    _ensure();
    final d = await _http(
        'DELETE', '/api/conversations/${Uri.encodeComponent(convId)}/goal')
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/conversations/bulk —— 批量操作
  /// {ids:[], action:'move'|'favorite'|'lock'|'archive', folder, value}。
  Future<Map<String, dynamic>> bulkConversations(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/conversations/bulk', body)
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/translate —— {text, target, source}，返回 {text:...} 的字符串。
  Future<String> translateText(String text, String targetLang,
      {String? sourceLang}) async {
    _ensure();
    final d = await _http('POST', '/api/translate', {
      'text': text,
      'target': targetLang,
      'source': sourceLang,
    }) as Map<String, dynamic>;
    return (d['text'] ?? '').toString();
  }

  /// GET /api/sync/config —— 云同步配置。
  Future<Map<String, dynamic>> getSyncConfig() async {
    _ensure();
    final d = await _http('GET', '/api/sync/config') as Map<String, dynamic>;
    return d;
  }

  /// POST /api/sync/config —— 保存云同步配置。
  Future<Map<String, dynamic>> setSyncConfig(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/sync/config', body)
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/sync/run —— 立即执行一次备份/同步。
  Future<Map<String, dynamic>> triggerSyncNow() async {
    _ensure();
    final d = await _http('POST', '/api/sync/run') as Map<String, dynamic>;
    return d;
  }

  /// GET /api/triggers —— 后端返回 {triggers:[...]}，此处解包出 List。
  Future<List<dynamic>> getTriggers() async {
    _ensure();
    final d = await _http('GET', '/api/triggers') as Map<String, dynamic>;
    return (d['triggers'] as List?) ?? <dynamic>[];
  }

  /// POST /api/triggers —— 新增定时触发。
  Future<Map<String, dynamic>> saveTrigger(Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/triggers', body)
        as Map<String, dynamic>;
    return d;
  }

  /// DELETE /api/triggers/<id> —— 删除定时触发，id 走 Uri.encodeComponent。
  Future<Map<String, dynamic>> deleteTrigger(String id) async {
    _ensure();
    final d = await _http('DELETE', '/api/triggers/${Uri.encodeComponent(id)}')
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/quick-phrases —— 常用语配置，返回整张 Map（含 items）。
  Future<Map<String, dynamic>> getQuickPhrases() async {
    _ensure();
    final d = await _http('GET', '/api/quick-phrases') as Map<String, dynamic>;
    return d;
  }
  /// POST /api/quick-phrases —— 保存常用语配置。
  Future<Map<String, dynamic>> setQuickPhrases(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/quick-phrases', body)
        as Map<String, dynamic>;
    return d;
  }
  // ===================== v1.4.34 审计 v3 #14（第六十五批）：快捷消息助手绑定 =====================
  /// 快捷消息表（服务端对象模型：{id, content}），打开聊天快捷消息
  /// 面板 / 角色卡编辑绑定区时远程拉取并缓存（_ensure 保证已连接后端）。
  final List<Map<String, dynamic>> quickMessages = [];
  Future<void> loadQuickMessages() async {
    _ensure();
    final d = await getQuickPhrases();
    quickMessages
      ..clear()
      ..addAll(((d['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m)));
  }
  /// 解析当前助手绑定：personas.quickMessageIds（弱引用 id 列表）→
  /// 服务端快捷消息对象列表。逐条对照：
  ///   - 命中 id → 按绑定顺序产出 {id, content}；
  ///   - ghost id（短语已被删/后建）→ 如实过滤，unknown 计数（绝不冒充成功）；
  ///   - 无字段/空列表（旧数据）→ 空列表，零绑定面板照常展示全部快捷消息。
  static Map<String, dynamic> resolveBoundQuickMessages(
      Map<String, dynamic>? persona,
      List<Map<String, dynamic>> allQuickMessages) {
    final boundIds = (persona == null ? null : persona['quickMessageIds'])
            is List
        ? (persona!['quickMessageIds'] as List)
            .map((e) => e.toString())
            .toList()
        : <String>[];
    final byId = <String, Map<String, dynamic>>{};
    for (final m in allQuickMessages) {
      final id = (m['id'] ?? '').toString();
      if (id.isNotEmpty) byId[id] = m;
    }
    final resolved = <Map<String, dynamic>>[];
    var unknown = 0;
    for (final id in boundIds) {
      final hit = byId[id];
      if (hit == null) {
        unknown++; // ghost 绑定如实计数（不静默、不 404）
      } else {
        resolved.add(hit);
      }
    }
    return <String, dynamic>{
      'bound': boundIds,
      'resolved': resolved,
      'unknown': unknown,
    };
  }

  // ===================== v1.4.26 高级设置 REST 增量 =====================
  // 以下端点由主 agent 在 agn-server 侧实现；全部走 _ensure() + _http()，
  // 风格与 v1.4.25 扩展功能方法一致。统一解包规则：后端返回 {xxx:[...]} 时
  // 取对应 List（仅 getBackgroundTasks），其余返回整张 Map；失败一律让异常
  // 冒泡，由 AdvancedScreen 负责渲染错误，绝不在此吞掉或伪造数据。

  /// GET /api/advanced/config —— 聚合配置
  /// {ok, transformers, render_config, tool_runtime, memory_spaces}。
  Future<Map<String, dynamic>> getAdvancedConfig() async {
    _ensure();
    final d = await _http('GET', '/api/advanced/config')
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/advanced/transformers —— Transformer 规则链。
  Future<Map<String, dynamic>> getTransformers() async {
    _ensure();
    final d = await _http('GET', '/api/advanced/transformers')
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/advanced/transformers —— 保存 Transformer 规则链。
  Future<Map<String, dynamic>> setTransformers(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/advanced/transformers', body)
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/advanced/render-config —— 渲染配置。
  Future<Map<String, dynamic>> getRenderConfig() async {
    _ensure();
    final d = await _http('GET', '/api/advanced/render-config')
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/advanced/render-config —— 保存渲染配置。
  Future<Map<String, dynamic>> setRenderConfig(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/advanced/render-config', body)
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/advanced/tool-runtime —— 工具运行时配置。
  Future<Map<String, dynamic>> getToolRuntime() async {
    _ensure();
    final d = await _http('GET', '/api/advanced/tool-runtime')
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/advanced/tool-runtime —— 保存工具运行时配置。
  Future<Map<String, dynamic>> setToolRuntime(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/advanced/tool-runtime', body)
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/advanced/tool-stats —— 工具调用统计 {ok, stats:[...]}。
  Future<Map<String, dynamic>> getToolStats() async {
    _ensure();
    final d = await _http('GET', '/api/advanced/tool-stats')
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/advanced/tasks —— 后台任务 {ok, tasks:[...]}，此处解包出 List。
  Future<List<dynamic>> getBackgroundTasks() async {
    _ensure();
    final d = await _http('GET', '/api/advanced/tasks') as Map<String, dynamic>;
    return (d['tasks'] as List?) ?? <dynamic>[];
  }

  /// POST /api/advanced/tasks —— 新增后台任务 {ok, task:{...}}。
  Future<Map<String, dynamic>> addBackgroundTask(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/advanced/tasks', body)
        as Map<String, dynamic>;
    return d;
  }

  /// DELETE /api/advanced/tasks/<id> —— 删除后台任务，id 走 encodeComponent。
  Future<Map<String, dynamic>> deleteBackgroundTask(String id) async {
    _ensure();
    final d = await _http(
            'DELETE', '/api/advanced/tasks/${Uri.encodeComponent(id)}')
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/advanced/research —— 深度搜索 {ok, queries, hits, citations}。
  Future<Map<String, dynamic>> runDeepResearch(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/advanced/research', body)
        as Map<String, dynamic>;
    return d;
  }

  /// GET /api/advanced/memory/spaces —— 记忆空间 {ok, spaces:[...]}。
  Future<Map<String, dynamic>> getMemorySpaces() async {
    _ensure();
    final d = await _http('GET', '/api/advanced/memory/spaces')
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/advanced/memory/spaces —— 保存记忆空间配置。
  Future<Map<String, dynamic>> setMemorySpaces(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/advanced/memory/spaces', body)
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/advanced/memory/consolidate —— 整合记忆 {ok, memories:[...]}。
  Future<Map<String, dynamic>> consolidateMemories(
      Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/advanced/memory/consolidate', body)
        as Map<String, dynamic>;
    return d;
  }

  /// POST /api/advanced/assist —— 辅助工具 {ok, kind, result}。
  Future<Map<String, dynamic>> runAssist(Map<String, dynamic> body) async {
    _ensure();
    final d = await _http('POST', '/api/advanced/assist', body)
        as Map<String, dynamic>;
    return d;
  }
}

// ================= v1.4.6：内嵌后端 isolate 入口 =================

/// 子 isolate 启动参数（Isolate.spawn 要求顶层可传输对象）
class _BackendBootMsg {
  final String dataDir;
  final int port;
  final bool loopbackOnly;
  final SendPort reply;
  const _BackendBootMsg({
    required this.dataDir,
    required this.port,
    required this.loopbackOnly,
    required this.reply,
  });
}

/// 内嵌后端 isolate 入口（顶层函数）。
/// - 启动 AgnServer（局域网广播能力随 loopbackOnly 配置照常生效）
/// - ready 后回传实际端口；监听 'stop' 指令做优雅停止（flush 落盘 + 关服务）
/// - 未捕获异常留在本 isolate（errorsAreFatal）→ onExit → 主 isolate 自愈重启，
///   与 UI 的错误域完全隔离——这就是"后端炸了整个程序也不挂"的实现。
void _backendIsolateMain(_BackendBootMsg msg) {
  final ctrl = ReceivePort();
  msg.reply.send({'type': 'ctrl', 'port': ctrl.sendPort});
  server.AgnServer.start(
          dataDir: msg.dataDir,
          port: msg.port,
          loopbackOnly: msg.loopbackOnly)
      .then((bound) {
    msg.reply.send({'type': 'ready', 'port': bound});
  }).catchError((Object e) {
    msg.reply.send({'type': 'error', 'message': '$e'});
    Isolate.current.kill();
  });
  ctrl.listen((m) {
    if (m == 'stop') {
      // 优雅停止：先落盘（AgnServer.stop 内置 flush）再自毁
      server.AgnServer.stop().whenComplete(() => Isolate.current.kill());
    }
  });
}

/// v1.4.8：AI 工具执行的终端回显总线。
/// 后端 terminal/execute_shell 工具执行（terminal_log WS 事件）与
/// Termux 转发命令由这里统一推给终端页显示（"AI 在终端执行的东西
/// 在终端页能看到"——此前 AI 跑的命令终端页完全不可见）。
class TerminalLogBus {
  TerminalLogBus._();

  /// 最近 100 条 {cmd, output}；终端页未打开时暂存，打开后回放。
  static final ValueNotifier<List<Map<String, String>>> events =
      ValueNotifier<List<Map<String, String>>>([]);

  static void push(String cmd, String output) {
    final list = [...events.value, {'cmd': cmd, 'output': output}];
    events.value = list.length > 100 ? list.sublist(list.length - 100) : list;
  }

  /// 终端页打开时取走全部暂存（避免重复显示）
  static List<Map<String, String>> drain() {
    final l = events.value;
    events.value = [];
    return l;
  }
}

// ============ v1.4.8：每对话工作区绑定记忆 ============

/// 每个对话独立记住自己的工作区绑定 {convId: {name, path}}；
/// 切换对话时恢复该对话的绑定，无记录则视为未绑定（工作区页提示新建）。
class ConvWorkspaceStore {
  ConvWorkspaceStore._();

  static Map<String, Map<String, String>>? _cache;
  static File? _file;

  static Future<Map<String, Map<String, String>>> load() async {
    if (_cache != null) return _cache!;
    try {
      final docs = await AgnApi._docFileForConvWs();
      _file = docs;
      if (docs != null && docs.existsSync()) {
        final j = jsonDecode(docs.readAsStringSync()) as Map<String, dynamic>;
        _cache = {
          for (final e in j.entries)
            if (e.value is Map)
              e.key: {
                for (final f in (e.value as Map).entries)
                  '${f.key}': '${f.value}',
              },
        };
      }
    } catch (_) {}
    _cache ??= {};
    return _cache!;
  }

  static Future<void> save(String convId, Map<String, String>? ws) async {
    final m = await load();
    if (ws == null || ws.isEmpty) {
      m.remove(convId);
    } else {
      m[convId] = ws;
    }
    try {
      final docs = _file ?? await AgnApi._docFileForConvWs();
      _file = docs;
      docs?.writeAsStringSync(jsonEncode(m));
    } catch (_) {}
  }
}

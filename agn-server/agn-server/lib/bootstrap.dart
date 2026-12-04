/// AGN Server —— 启动引导（独立进程与 App 内嵌共用）
///
/// - `start()`：绑定 HTTP 服务并返回实际端口
///   - 独立运行：bin/server.dart（0.0.0.0 对外）
///   - App 内嵌：AgnApi 自举（仅 127.0.0.1 回环，数据在 App 文档目录）
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as io;
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart';

import 'package:agn_server/agn_ffi.dart';
import 'package:agn_server/api.dart';
import 'package:agn_server/api_advanced.dart';
import 'package:agn_server/api_engine.dart';
import 'package:agn_server/api_extras.dart';
import 'package:agn_server/api_v1428.dart';
import 'package:agn_server/api_v1429.dart';
import 'package:agn_server/api_v1430.dart';
import 'package:agn_server/api_v1431.dart';
import 'package:agn_server/api_v1432.dart';
import 'package:agn_server/cloud_sync.dart';
import 'package:agn_server/chat.dart';
import 'package:agn_server/gateway.dart';
import 'package:agn_server/exec.dart';
import 'package:agn_server/mcp_api.dart';
import 'package:agn_server/native_capabilities.dart'
    show deviceImplementationLedger;
import 'package:agn_server/store.dart';
import 'package:agn_server/stream_journal.dart';
import 'package:agn_server/web_ui_v2.dart';
import 'a2a_api.dart';
import 'version.dart';

class AgnServer {
  static HttpServer? _instance;
  // v1.4.6：持有 store 引用——stop() 时强制落盘。内嵌模式（App isolate）
  // 停止即销毁 isolate，Store 的 800ms 防抖 Timer 随之死亡，未落盘数据会丢。
  static Store? _store;
  // v1.4.23：MCP 注册表引用（stop() 时 dispose 关子进程）
  static McpRegistry? _lastMcp;
  // v1.4.25：定时触发检查（每分钟扫描 config.extras.triggers，命中写收件箱）
  static Timer? _triggerTimer;
  // v1.4.34 审计 D2：记忆自动巩固调度（每分钟检查 extras.v1428.
  // memory_consolidation 到期，真实执行 chat.llm.runMemoryConsolidation）。
  static Timer? _consolidationTimer;
  // v1.4.27：局域网状态（供 /api/lan/status 与 /agn.json 供局域网设备发现）
  static String _boundHost = '';
  static bool _boundLoopback = false;
  static int _boundPort = 0;
  static List<String> _lanUrls = const <String>[];
  static Map<String, dynamic> _lanSelfCheck = <String, dynamic>{
    'ok': false,
    'note': '尚未执行',
  };

  static bool get running => _instance != null;
  static int get port => _instance?.port ?? 0;
  /// v5 P1-25：测试用 store 访问器（进程内直接落 summary 消息，
  /// 驱动前端渲染链路回归；生产代码不使用）。
  static Store? get storeForTest => _store;

  /// 启动（已运行则直接返回现有端口）
  static Future<int> start({
    required String dataDir,
    int port = 11828,
    String? webuiDir,
    bool loopbackOnly = false,
  }) async {
    if (_instance != null) return _instance!.port;

    // v1.4.27：Rust 核心层状态只记录日志，加载失败绝不阻断启动（纯 Dart 降级）。
    try {
      final r = AgnCore.instance.status();
      stdout.writeln('[agn-core] engine=${r['engine']} '
          'available=${r['available']} abi=${r['abi']} '
          'fallback=${r['fallback_active']}'
          '${r['load_error'] != null ? ' (${r['load_error']})' : ''}');
    } catch (_) {
      // 极端环境下连 FFI 初始化都失败：忽略，业务层全量纯 Dart 回退
    }

    final store = Store(dataDir)..seed();
    // v1.4.34 审计 R5：流式 Journal 启动恢复——上次进程死亡时残留的
    // stream_journal/*.jsonl 里有已落盘的流式增量（text_chunk/reasoning/
    // tool_call/tool_result），据此重建半成品 assistant 消息（带
    // interrupted: true），退出 App/系统回收/崩溃后重进不再吞对话内容。
    // 全 IO 容错：恢复失败仅记日志，绝不阻断启动。
    try {
      final recovered = recoverInterruptedStreams(store);
      final n = (recovered['recovered'] as num?)?.toInt() ?? 0;
      if (n > 0) {
        stdout.writeln(
            '[R5] 已恢复 $n 条中断流式半成品消息（见 stream_journal 恢复日志）');
      }
    } catch (_) {}
    _store = store;
    final api = Api(store);
    final chat = ChatService(store);
    final workspaceDir = '$dataDir/workspace';
    Directory(workspaceDir).createSync(recursive: true);
    // 首次工作区欢迎文件
    final readme = File('$workspaceDir/README.md');
    if (!readme.existsSync()) {
      readme.writeAsStringSync(
          '# AGN Workspace\n\nAGN Studios 工作区（由 AGN Server 管理）。\n');
    }

    // v1.4.23 第 3 期：MCP 客户端注册表（stdio / SSE）。init() 从 config
    // 恢复已配置 server 并把工具 schema / 调用回调注入 llm 的工具循环。
    final mcp = McpRegistry(store);
    _lastMcp = mcp;
    await mcp.init();

    final root = Router();
    // v1.4.25：扩展 REST（权限 / FTS / 翻译 / 同步 / 定时 / 预设 / 文档解析），
    // 精确路由注册在 /api/ 通配 mount 之前，避免被吞掉。
    // v3 审计 §7.5（第七十三批）：注入 chat.llm（工具确认门 /api/chat/confirm
    // 回传需与挂起侧同一 LlmService.confirmGate 实例）。
    ApiExtras(store, workspaceDir: workspaceDir, llm: chat.llm)
        .register(root);
    // v1.4.26：高级设置 REST（transformer / 渲染 / 工具运行时 / 统计 / 任务板 /
    // 深度搜索 / 记忆 / 辅助工具）。同样注册在 /api/ 通配 mount 之前。
    // chat.llm 为同进程单例，统计与任务板与真实工具循环共享。
    ApiAdvanced(store, llm: chat.llm, workspaceDir: workspaceDir).register(root);
    // v1.4.28：第 2 期 Agent 能力 + 第 3 期收尾 REST（子 Agent / A2A / 记忆图谱 /
    // ToolPkg / HTTP 代理 / models.dev 目录 / Rust QR / 翻译历史 / 消息队列 /
    // 渲染配置 / 工具测试器）。chat.llm 注入以复用真实上游委派与主循环工具。
    ApiV1428(store, llm: chat.llm, workspaceDir: workspaceDir).register(root);
    // v1.4.29：第 1 期原生能力平台通道骨架 + Rust 重能力渐进（诚实能力矩阵 +
    // 统一 C ABI 原语分派 + 平台通道探测归一化）。系统级真执行需真机授权，
    // 本版一律不冒充完成；`.so` 缺失时原语如实降级报错。
    ApiV1429().register(root);
    // v1.4.30：第 3 期第 1 批「会话编排与创作能力」——并行对话任务表（复用
    // chat 的进程单例 registry，REST 可观测 / 取消 / 热调上限）、多角色群聊、
    // 角色卡结构化生成、代码 Diff（Rust 原语）、渲染配置前端真生效数据源。
    // 系统级真执行 / OAuth / SSH / 浏览器 Agent / JS 引擎仍需真机或后续期，
    // 本版一律不冒充完成（G7）。
    ApiV1430(store, registry: chat.registry, llm: chat.llm).register(root);
    // v4 审计批（第 108 批）：WebUI「引擎」页数据面——引擎参数读写
    // （白名单 + 范围严格校验，落库走 store.config 点路径深合并，与
    // PATCH /api/config 同一真源）+ Agent 循环状态（并行任务表 + 会话表
    // 纯推导）+ 可试跑工具名。命令执行复用第 77 批 POST /api/tools/run。
    ApiEngine(store, registry: chat.registry).register(root);
    // v1.4.30：第 3 期第 2 批「软件侧收口」——OAuth2 账号态 / SSH-SFTP 工作区 /
    // 浏览器 Agent 数据层 / 角色卡真上游生成 / Material 3 取色算法 / Rust JS 子集
    // 搜索原语。全部为无需真机、可离线完整验证的软件能力；真授权页 UI /
    // WebView 渲染 / QuickJS-JNI / 壁纸动态取色仍如实留待设备（G7）。
    // v1.4.32 口径修正：真 SSH 传输与 token 端点真交换无需真机，已下挂 ApiV1432。
    ApiV1431(llm: chat.llm).register(root);
    // v1.4.32：真实 SSH/SFTP 传输（dartssh2，纯 Dart；后端跑在 linux-x64 AOT，
    // 无需 Android 真机）。端点统一在 /api/v1432/ 下，与 v1.4.31 数据层隔离，
    // 无服务端 / 认证失败一律如实失败，绝不伪造已连接。
    ApiV1432().register(root);
    // v1.4.27：Rust 核心层状态/基准 + 局域网状态（精确路由须在 /api/ 通配 mount 前）
    root.get('/api/rust', _rustStatus);
    root.post('/api/rust/bench', _rustBench);
    root.get('/api/lan/status', (Request req) => _lanStatus(store));
    // v1.4.27：局域网设备发现端点（根级，不经 /api/ 鉴权前缀，返回服务元信息）
    root.get('/agn.json', (Request req) => _agnDiscovery(store));
    // v1.4.25 §3-A9#72：定时触发（纯 Dart Timer + 收件箱落库）
    _triggerTimer?.cancel();
    _triggerTimer = Timer.periodic(
        const Duration(minutes: 1), (_) => _runTriggers(store));
    // v1.4.34 审计 D2：记忆自动巩固调度（默认关；用户在
    // /api/memory/consolidation/config 开启后每分钟检查到期）。
    // 实际执行复用 chat.llm.runMemoryConsolidation（真实上游抽取 + 图谱落库）。
    _consolidationTimer?.cancel();
    _consolidationTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      try {
        unawaited(chat.llm.runMemoryConsolidation().then((r) {
          // 只在出错时记日志（正常「调度判定未通过」每分钟都会发生，不刷屏）
          if (r['ok'] != true) {
            final err = (r['error'] ?? '').toString();
            if (!err.contains('调度判定未通过') && !err.contains('无可巩固')) {
              store.log('warn', 'consolidation', '记忆巩固失败: $err');
            }
          } else {
            store.log('info', 'consolidation',
                '记忆巩固完成：${r['entities']} 实体 / ${r['relations']} 关系');
          }
        }).catchError((e) {
          store.log('warn', 'consolidation', '记忆巩固异常: $e');
        }));
      } catch (e) {
        store.log('warn', 'consolidation', '记忆巩固启动异常: $e');
      }
    });
    // v1.4.34 审计 D2：记忆巩固 REST 端点（配置读写 + 手动触发）。
    shelf.Response _cJson(Map<String, dynamic> m) =>
        shelf.Response.ok(jsonEncode(m),
            headers: {'content-type': 'application/json; charset=utf-8'});
    root.get('/api/memory/consolidation/config',
        (Request req) => _cJson(consolidationConfigOf(store)));
    root.post('/api/memory/consolidation/config',
        (Request req) async {
      final body = await _readJsonBody(req);
      final cfg = body['config'] is Map
          ? Map<String, dynamic>.from(body['config'] as Map)
          : body;
      // 白名单字段合并（不放大权限：只接受已定义的调度字段）
      final cur = consolidationConfigOf(store);
      final merged = Map<String, dynamic>.from(cur);
      for (final k in [
        'enabled',
        'interval_minutes',
        'conversation_id',
        'last_run',
        'last_count',
      ]) {
        if (cfg.containsKey(k)) merged[k] = cfg[k];
      }
      setConsolidationConfig(store, merged);
      return _cJson(<String, dynamic>{'ok': true, 'config': merged});
    });
    root.post('/api/memory/consolidation/run', (Request req) async {
      final r = await chat.llm.runMemoryConsolidation();
      return _cJson(Map<String, dynamic>.from(r));
    });
    // MCP 管理端点注册在 /api/ 通配 mount 之前，确保精确匹配（受鉴权/CORS 统一覆盖）
    root.get('/api/mcp/servers', mcp.listServers);
    root.post('/api/mcp/servers', mcp.addServer);
    root.delete('/api/mcp/servers/<name>', mcp.removeServer);
    root.get('/api/mcp/tools', mcp.listTools);
    root.post('/api/mcp/call', mcp.callTool);
    // v1.4.24：工具级启用配置（按 server / 按工具启用，App MCP 配置页消费）
    root.get('/api/mcp/config', mcp.getConfig);
    root.post('/api/mcp/config', mcp.setConfig);
    // v1.4.25：MCP resources / prompts（分页 cursor + 自动重连）
    root.get('/api/mcp/resources', mcp.listResources);
    root.post('/api/mcp/resources/read', mcp.readResource);
    root.get('/api/mcp/prompts', mcp.listPrompts);
    root.post('/api/mcp/prompts/get', mcp.getPrompt);
    // 审计 2026-11 §二.1：MCP 方法子集补全——logging/setLevel 与
    // completion/complete 经 callRaw 真转发到已连接 server；
    // sampling/createMessage、elicitation、roots/list、
    // resources/subscribe 为服务端能力方向（AGN 是 client，不是 server），
    // 此处如实声明不支持而不是伪造（G7）。
    root.post('/api/mcp/logging', (Request req) async {
      final body = await _readJsonBody(req);
      final server = (body['server'] ?? '').toString();
      final level = (body['level'] ?? '').toString();
      if (server.isEmpty || level.isEmpty) {
        return shelf.Response.ok(
            jsonEncode(<String, dynamic>{
              'ok': false,
              'error': '缺少 server 或 level（debug/info/notice/warning/err/critical/alert/emergency）',
            }),
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      final resp = await mcp.callRaw(
          server, 'logging/setLevel', <String, dynamic>{'level': level});
      return shelf.Response.ok(jsonEncode(<String, dynamic>{'ok': resp['error'] == null, 'resp': resp}),
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    root.post('/api/mcp/completion', (Request req) async {
      final body = await _readJsonBody(req);
      final server = (body['server'] ?? '').toString();
      final ref = body['ref'];
      final argument = body['argument'];
      if (server.isEmpty || ref is! Map || argument is! Map) {
        return shelf.Response.ok(
            jsonEncode(<String, dynamic>{
              'ok': false,
              'error': '缺少 server / ref / argument',
            }),
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      final resp = await mcp.callRaw(server, 'completion/complete',
          <String, dynamic>{'ref': ref, 'argument': argument});
      return shelf.Response.ok(jsonEncode(<String, dynamic>{'ok': resp['error'] == null, 'resp': resp}),
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    root.mount('/api/', api.router.call);
    root.mount('/api/', ExecService(store, workspaceDir).router.call);
    root.mount('/ws', chat.handler.call);
    // v1.4.4：对外网关 API——OpenAI 兼容 + Anthropic 协议互译，
    // 局域网设备（/ 其他客户端）经本 Key 池路由访问上游
    root.mount('/v1/', GatewayApi(store).router.call);
    // 审计 2026-11 §三.13：A2A 标准协议（Agent 卡发现 + JSON-RPC message/send）。
    // 根级路径（/.well-known/agent-card.json + /a2a），与 /api/ /v1/ 平级，
    // 复用全局鉴权中间件（auth_enabled 未开启时局域网可匿名发现与调用）。
    A2aApi(chat.llm).register(root);

    // 内置迷你 WebUI（无需静态目录，浏览器直接访问 http://host:port/）
    if (webuiDir == null || !Directory(webuiDir).existsSync()) {
      root.get('/', (Request req) => shelf.Response.ok(_miniWebUi,
          headers: {'content-type': 'text/html; charset=utf-8'}));
    }
    // 可选：静态 WebUI
    if (webuiDir != null && Directory(webuiDir).existsSync()) {
      root.get('/<path|.*>', (Request req) async {
        final p = req.params['path'] ?? '';
        final f = File('$webuiDir/${p.isEmpty ? 'index.html' : p}');
        if (!f.existsSync()) return shelf.Response.notFound('not found');
        final ext = f.path.split('.').last;
        final mime = switch (ext) {
          'html' => 'text/html; charset=utf-8',
          'js' => 'application/javascript',
          'css' => 'text/css',
          'json' => 'application/json',
          'png' => 'image/png',
          'svg' => 'image/svg+xml',
          _ => 'application/octet-stream',
        };
        return shelf.Response.ok(f.readAsBytesSync(),
            headers: {'content-type': mime});
      });
    }
    root.all('/<path|.*>', (Request req) {
      // v1.4.1：未知路由返回标准 404 JSON（旧为纯文本 unknown route）
      return shelf.Response.notFound(
          jsonEncode({
            'error': {'code': 'not_found', 'path': req.url.path},
          }),
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

    final handler = const shelf.Pipeline()
        .addMiddleware(corsMiddleware)
        .addMiddleware(authMiddleware(store))
        .addMiddleware(shelf.logRequests(logger: (_, __) {}))
        .addHandler(root.call);

    var bindPort = port;
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        _instance = await io.serve(
          handler,
          loopbackOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
          bindPort,
        );
        final actual = _instance!.port; // port=0（测试）时返回真实分配端口
        _boundHost = loopbackOnly
            ? InternetAddress.loopbackIPv4.address
            : InternetAddress.anyIPv4.address;
        _boundLoopback = loopbackOnly;
        _boundPort = actual;
        store.log('info', 'boot',
            'AGN Server v${agnSoftwareVersion} 已启动: port=$actual host=$_boundHost '
            'loopback=$loopbackOnly');
        // 审计 2026-11 §二.13：能力矩阵自动回填——v1.4.34-dev 真机已验证
        // QuickJS 加载 / ToolPkg 生命周期 / a11y 服务（cf47b1b 设备测试报告），
        // 但 matrix 的 implemented_on_device 始终为 0（「做了但矩阵显示 0」）。
        // 此处以 manual_device_test 来源登记真机验证事实（进程内存态，
        // 不改静态矩阵 status，与 ledger 契约一致）。
        _seedDeviceEvidence(store);
        // v1.4.21 P0：对外监听但没开鉴权 → 明确告警（不改变行为，避免
        // 破坏 v1.4.4 验收过的「OOBE 完成即可局域网访问」体验）。
        if (!loopbackOnly && store.gatewayConfig['auth_enabled'] != true) {
          store.log('warn', 'boot',
              '服务正监听所有网卡但未开启网关鉴权：局域网设备可访问 /api 与 /v1。'
              '建议在网关设置中开启鉴权并配置访问令牌。');
        }
        // v1.4.27 P0-3：广播局域网「真实可用」。
        // 枚举本机 IPv4 是毫秒级本地操作，同步完成；HTTP 自检放后台执行，
        // 绝不让网络探测拖慢冷启动或让「打不开」的历史故障复现。
        _lanUrls = await _detectLanUrls(actual, loopbackOnly);
        _lanSelfCheck = <String, dynamic>{'ok': false, 'note': '自检进行中'};
        unawaited(_probeLan(store));
        return actual;
      } on SocketException catch (e) {
        if (e.osError?.errorCode == 98 || e.osError?.errorCode == 13) {
          bindPort++; // 端口占用 → 顺延
          continue;
        }
        // 回环不可用（部分 ROM/沙箱环境）→ 自动回退监听所有网卡，
        // 否则「App 自带后端」永远连不上（表现为默认连接失败）
        if (loopbackOnly) {
          store.log('warn', 'boot', '回环绑定失败($e)，回退监听所有网卡');
          loopbackOnly = false;
          continue;
        }
        rethrow;
      } on ArgumentError catch (e) {
        if (loopbackOnly) {
          store.log('warn', 'boot', '回环地址不可用($e)，回退监听所有网卡');
          loopbackOnly = false;
          continue;
        }
        rethrow;
      }
    }
    throw StateError('无法绑定端口（$port 起 20 个端口均被占用）');
  }

  // ==================== v1.4.27 · Rust 核心层 / 广播局域网 ====================

  static shelf.Response _jsonResponse(Map<String, dynamic> body,
          [int status = 200]) =>
      shelf.Response(status,
          body: jsonEncode(body),
          headers: {'content-type': 'application/json; charset=utf-8'});

  /// `GET /api/rust` —— 引擎状态、ABI、能力清单与降级原因（如实暴露，不粉饰）。
  static shelf.Response _rustStatus(Request req) => _jsonResponse(
      <String, dynamic>{
        'ok': true,
        'version': agnSoftwareVersion,
        'core': AgnCore.instance.status(),
        'health': AgnCore.instance.health(),
      });

  /// `POST /api/rust/bench` —— 微基准，供性能护栏对比。
  static Future<shelf.Response> _rustBench(Request req) async {
    try {
      final j = jsonDecode(await req.readAsString());
      final name = (j is Map ? j['name'] : null) as String? ?? 'token';
      final rawIters = (j is Map && j['iters'] is num)
          ? (j['iters'] as num).toInt()
          : 1000;
      final iters = rawIters.clamp(1, 2000000);
      final micros = AgnCore.instance.bench(name, iters);
      return _jsonResponse(<String, dynamic>{
        'ok': true,
        'name': name,
        'iters': iters,
        'micros': micros,
        'available': AgnCore.instance.available,
      });
    } catch (e) {
      return _jsonResponse(<String, dynamic>{'ok': false, 'error': '$e'}, 400);
    }
  }

  /// `GET /api/lan/status` —— 绑定地址、鉴权状态、可访问 URL 列表、自检结果。
  static shelf.Response _lanStatus(Store store) {
    final authEnabled = store.gatewayConfig['auth_enabled'] == true;
    return _jsonResponse(<String, dynamic>{
      'ok': true,
      'listening': _instance != null,
      'host': _boundHost,
      'port': _boundPort,
      'loopback_only': _boundLoopback,
      'auth_enabled': authEnabled,
      'urls': _lanUrls,
      'self_check': _lanSelfCheck,
      'rust_core': AgnCore.instance.status(),
      'warning': (!_boundLoopback && !authEnabled)
          ? '监听所有网卡但未开启鉴权：局域网设备可访问 /api 与 /v1。'
              '建议开启鉴权并配置访问令牌；/agn.json 与 /api/health 保持免鉴权以便发现。'
          : null,
    });
  }

  /// `GET /agn.json` —— 局域网设备发现（根级，不经 /api/ 鉴权前缀）。
  /// 只返回服务元信息，不含任何密钥或会话数据。
  static shelf.Response _agnDiscovery(Store store) =>
      _jsonResponse(<String, dynamic>{
        'service': 'agn-server',
        'version': agnSoftwareVersion,
        'port': _boundPort,
        'host': _boundHost,
        'loopback_only': _boundLoopback,
        'auth_required': store.gatewayConfig['auth_enabled'] == true,
        'urls': _lanUrls,
        'endpoints': const <String>[
          '/api/health',
          '/api/lan/status',
          '/agn.json',
          '/api/conversations',
          '/ws',
          '/v1/chat/completions',
        ],
        'capabilities': const <String>[
          'chat',
          'gateway',
          'mcp',
          'files',
          'advanced',
          'rust_core',
        ],
        'rust_engine': AgnCore.instance.status()['engine'],
      });
  /// 审计 2026-11 §二.13：真机验证事实自动登记（详见调用处注释）。
  /// 只登记确有测试记录的能力；每条带证据出处，可经
  /// /api/native/evidence/revoke 撤销（契约不变）。
  static void _seedDeviceEvidence(Store store) {
    const entries = <String, String>{
      'js_runtime':
          'v1.4.34-dev 真机日志：libquickjs.so pre-loaded + '
          'libagn_quickjs_jni.so loaded（cf47b1b）',
      'a11y_automation':
          'v1.4.34-dev 真机绑定：AgnAccessibilityService capabilities=33 '
          '（cf47b1b）',
    };
    for (final e in entries.entries) {
      deviceImplementationLedger.record(e.key,
          source: 'manual_device_test', detail: e.value);
    }
  }
  /// 枚举本机可用于局域网访问的 IPv4 地址；失败一律回退到回环地址。
  static Future<List<String>> _detectLanUrls(
      int port, bool loopbackOnly) async {
    final urls = <String>['http://${InternetAddress.loopbackIPv4.address}:$port'];
    if (loopbackOnly) return urls;
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      ).timeout(const Duration(seconds: 1));
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          if (addr.isLoopback || addr.address.startsWith('127.')) continue;
          final u = 'http://${addr.address}:$port';
          if (!urls.contains(u)) urls.add(u);
        }
      }
    } catch (_) {
      // 网卡枚举失败不影响启动，仅保留回环地址
    }
    return urls;
  }

  /// 后台自检：回环 + 每个局域网地址各打一次 /api/health（该端点免鉴权）。
  /// 全程带超时、吞掉所有异常、只写状态与日志，绝不抛到启动链路。
  static Future<void> _probeLan(Store store) async {
    final result = <String, dynamic>{
      'ok': false,
      'checked_at': DateTime.now().toUtc().toIso8601String(),
    };
    try {
      final loopback = await _probeUrl(
          'http://${InternetAddress.loopbackIPv4.address}:$_boundPort/api/health');
      result['loopback'] = loopback;
      final lan = <Map<String, dynamic>>[];
      for (final u in _lanUrls) {
        if (u.contains('127.0.0.1')) continue;
        lan.add(await _probeUrl('$u/api/health'));
      }
      result['lan'] = lan;
      result['ok'] = loopback['ok'] == true && lan.every((e) => e['ok'] == true);
      if (!_boundLoopback && lan.isEmpty) {
        result['note'] = '未发现可用局域网 IPv4 地址（仅回环可用）';
      }
    } catch (e) {
      result['error'] = '自检异常: $e';
    }
    _lanSelfCheck = result;
    try {
      store.log(result['ok'] == true ? 'info' : 'warn', 'lan',
          '局域网自检 ${result['ok'] == true ? '通过' : '未完全通过'}: '
          '${jsonEncode(result)}');
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> _probeUrl(String url) async {
    final sw = Stopwatch()..start();
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 2));
      final resp = await req.close().timeout(const Duration(seconds: 2));
      final body = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 2));
      sw.stop();
      return <String, dynamic>{
        'url': url,
        'ok': resp.statusCode == 200 && body.contains('"ok"'),
        'status': resp.statusCode,
        'latency_ms': sw.elapsedMilliseconds,
      };
    } catch (e) {
      sw.stop();
      return <String, dynamic>{
        'url': url,
        'ok': false,
        'error': e.toString(),
        'latency_ms': sw.elapsedMilliseconds,
      };
    } finally {
      client?.close(force: true);
    }
  }

  /// 每分钟检查一次定时触发；命中后写 `config.extras.inbox`（最多 100 条）
  /// 并重算下次触发时刻。once 型触发后自动置 enabled=false。
  /// 如实标注：通知落在后端收件箱，App 顶部通知入口可读取，不依赖前台服务。
  static void _runTriggers(Store store) {
    try {
      final e = store.config['extras'];
      if (e is! Map) return;
      final list = e['triggers'];
      if (list is! List) return;
      final now = DateTime.now().toUtc();
      var changed = false;
      for (final item in list) {
        if (item is! Map || item['enabled'] == false) continue;
        final raw = item['next_run'];
        DateTime? next;
        if (raw is String) next = DateTime.tryParse(raw);
        if (next == null || next.isAfter(now)) continue;
        final inbox = List<dynamic>.from((e['inbox'] as List?) ?? const []);
        inbox.insert(0, <String, dynamic>{
          'id': 'ntf-${DateTime.now().millisecondsSinceEpoch}',
          'at': now.toIso8601String(),
          'title': (item['title'] ?? item['name'] ?? '定时触发').toString(),
          'body': (item['body'] ?? item['message'] ?? '定时任务已触发').toString(),
          'trigger_id': (item['id'] ?? '').toString(),
          'read': false,
        });
        while (inbox.length > 100) {
          inbox.removeLast();
        }
        e['inbox'] = inbox;
        try {
          final upcoming = nextTriggers(
              Map<String, dynamic>.from(item), now, count: 1);
          item['next_run'] =
              upcoming.isEmpty ? null : upcoming.first.toIso8601String();
          if (upcoming.isEmpty) item['enabled'] = false;
        } catch (_) {
          item['enabled'] = false;
        }
        item['last_run'] = now.toIso8601String();
        changed = true;
      }
      if (changed) store.markDirty();
    } catch (err) {
      store.log('warn', 'extras', '定时触发检查失败: $err');
    }
  }

  static Future<void> stop() async {
    // v1.4.23：先关闭 MCP 子进程/连接，避免服务停了进程还在
    _triggerTimer?.cancel();
    _triggerTimer = null;
    try {
      await _lastMcp?.dispose();
    } catch (_) {}
    // v1.4.6：先落盘再关服务（isolate 停止后防抖 Timer 不会再跑）
    try {
      _store?.flush();
    } catch (_) {}
    await _instance?.close(force: true);
    _instance = null;
    _store = null;
  }
}

/// v1.4.21 P0：CORS 收紧。旧实现无条件返回 `access-control-allow-origin: *`，
/// 任意第三方网页都能跨域读取 /api/config、/api/keys（明文 Key）、
/// /api/conversations。现在只对**同源 / 本地来源**回显 CORS 头；其它来源
/// 不带 ACAO，浏览器直接阻断跨域读取。App（原生）不带 Origin，不受影响。
shelf.Middleware get corsMiddleware => (inner) => (req) async {
      final res = await inner(req);
      final origin = req.headers['origin'];
      if (origin == null || !_originAllowed(req, origin)) return res;
      return res.change(headers: {
        'access-control-allow-origin': origin,
        'access-control-allow-methods': 'GET,POST,PUT,PATCH,DELETE,OPTIONS',
        'access-control-allow-headers':
            'content-type,x-agn-token,authorization',
        'vary': 'Origin',
      });
    };

bool _originAllowed(shelf.Request req, String origin) {
  Uri u;
  try {
    u = Uri.parse(origin);
  } catch (_) {
    return false;
  }
  final host = u.host.toLowerCase();
  // 本地开发 / 迷你 WebUI（localhost、127.0.0.1、[::1]）
  if (host == 'localhost' || host == '127.0.0.1' || host == '::1') return true;
  // 同源（origin 的 host 与请求 Host 一致）——同源请求本身也无需 CORS
  final reqHost = req.headers['host']?.split(':').first.toLowerCase();
  return reqHost != null && host == reqHost;
}

/// 是否来自本机回环（App 内嵌后端、本地 curl / 测试）。
/// shelf_io 会在 request.context 注入 dart:io HttpConnectionInfo（shelf 1.4.3）。
bool _isLoopback(shelf.Request req) {
  final info = req.context['shelf.io.connection_info'];
  return info is HttpConnectionInfo && info.remoteAddress.isLoopback;
}

/// 令牌三种传参：x-agn-token 头 / Authorization: Bearer / ?token=（WS/浏览器）
String? _providedToken(shelf.Request req) {
  final h = req.headers['x-agn-token'];
  if (h != null && h.isNotEmpty) return h;
  final auth = req.headers['authorization'];
  if (auth != null && auth.toLowerCase().startsWith('bearer ')) {
    return auth.substring(7).trim();
  }
  return req.url.queryParameters['token'];
}

/// v1.4.21 P0：鉴权覆盖 /api/*（除 health）、/v1/* 对外网关、/ws 聊天。
/// 旧实现只判断 `path.startsWith('api/')`，`/v1/*` 与 `/ws` 完全绕过 →
/// 局域网任意设备可无密钥调用网关消耗 Key 额度、连 WS 发起聊天。
/// · **回环豁免**：App 内嵌后端与本地调试自动放行（前端无需带 token，零回归）；
/// · 非回环（局域网/远程）必须提供 token，三处传参任选其一。
shelf.Middleware authMiddleware(Store store) => (inner) => (req) async {
      final g = store.gatewayConfig;
      final expected = (g['auth_token'] as String?) ?? '';
      if (g['auth_enabled'] != true || expected.isEmpty) return inner(req);
      if (req.method == 'OPTIONS') return inner(req); // CORS 预检放行
      final path = req.url.path;
      final protected =
          (path.startsWith('api/') && path != 'api/health') ||
              path.startsWith('v1/') ||
              path == 'ws' ||
              path.startsWith('ws/');
      if (!protected) return inner(req);
      if (_isLoopback(req)) return inner(req);
      if (_providedToken(req) != expected) {
        return shelf.Response(401,
            body: jsonEncode({
              'error': {
                'code': 'unauthorized',
                'message': '未授权：请在 x-agn-token / '
                    'Authorization: Bearer / ?token= 提供访问令牌'
              }
            }),
            headers: {'content-type': 'application/json; charset=utf-8'});
      }
      return inner(req);
    };


// ============ 内置迷你 WebUI（会话列表 + 聊天，直连 REST/WS） ============
// v1.4.27 P0-4：WebUI 完整可用版（会话列表/流式/设置/错误可见，走真实 REST+WS）。
// 旧迷你版 HTML 已移除，统一由 web_ui_v2.dart 提供；此处保留别名以零改动 root.get('/')。
// 审计 2026-11 bug #8/#9：模板内 __AGN_VERSION__ 占位符在此运行时替换为
// agnSoftwareVersion（单一真源），杜绝页脚版本与 /api/health 漂移。
final String _miniWebUi =
    miniWebUiV2.replaceAll('__AGN_VERSION__', agnSoftwareVersion);

/// 审计 2026-11 §二.1：MCP logging/completion 端点的请求体读取。
/// 畸形/非 JSON 一律返回空 Map（端点自行校验并如实报错，绝不抛 5xx）。
Future<Map<String, dynamic>> _readJsonBody(Request req) async {
  try {
    final raw = await req.readAsString();
    if (raw.trim().isEmpty) return <String, dynamic>{};
    final j = jsonDecode(raw);
    return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
  } catch (_) {
    return <String, dynamic>{};
  }
}
/// v1.4.34 审计 D2：读记忆巩固配置（extras.v1428.memory_consolidation）。
Map<String, dynamic> consolidationConfigOf(Store store) {
  final e = store.config['extras'];
  if (e is! Map) return <String, dynamic>{};
  final v = e['v1428'];
  if (v is! Map) return <String, dynamic>{};
  final c = v['memory_consolidation'];
  return c is Map<String, dynamic>
      ? Map<String, dynamic>.from(c)
      : <String, dynamic>{};
}
/// v1.4.34 审计 D2：写记忆巩固配置（就地更新 + markDirty 落库）。
void setConsolidationConfig(Store store, Map<String, dynamic> cfg) {
  final extras = store.config['extras'];
  final e = extras is Map ? Map<String, dynamic>.from(extras) : <String, dynamic>{};
  final v1428 = e['v1428'] is Map
      ? Map<String, dynamic>.from(e['v1428'] as Map)
      : <String, dynamic>{};
  v1428['memory_consolidation'] = cfg;
  e['v1428'] = v1428;
  store.config['extras'] = e;
  store.markDirty();
}

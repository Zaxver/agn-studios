/// AGN Server —— MCP 管理 REST 端点 + llm 工具循环注入（v1.4.23 第 3 期）
///
/// 职责：
///  - 持有 [McpManager]（stdio / SSE 两种传输，见 mcp_client.dart / mcp_transport.dart）；
///  - 把聚合出的 tools schema 与调用回调注入 llm.dart 的顶层变量
///    （mcpDynamicTools / mcpToolInvoker），使 function calling 循环能真正调用 MCP 工具；
///  - 提供 `/api/mcp/*` 管理端点：增删查 server、列出工具、手动调用工具；
///  - server 配置持久化到 `store.config['mcp']['servers']`，启动时自动恢复；
///  - v1.4.24：工具级启用配置（disabled_tools），按工具过滤注入的 schema。
///
/// 依赖方向：本文件 → llm.dart / mcp_client.dart / store.dart；
/// llm.dart 不 import 本文件，避免循环依赖。鉴权与 CORS 由 bootstrap 的
/// authMiddleware / corsMiddleware 统一覆盖（`/api/mcp/*` 自动受保护，回环豁免）。
library;

import 'dart:convert';

import 'package:shelf/shelf.dart';

import 'llm.dart' as llm;
import 'mcp_client.dart';
import 'mcp_extensions.dart';
import 'store.dart';

class McpRegistry {
  McpRegistry(this.store)
      : _manager = McpManager(
          logger: (s) => store.log('info', 'mcp', s),
        );

  final Store store;
  final McpManager _manager;

  /// 已配置 server 的原始配置（用于列出与持久化），按 name 索引。
  final Map<String, Map<String, dynamic>> _configs = {};

  /// v1.4.24：被用户禁用的 MCP 工具名（schema 里的完整 function.name）。
  final Set<String> _disabledTools = <String>{};

  /// 启动初始化：先注入空 schema（保证 llm 工具循环不因未注入而报错），
  /// 再从 config 恢复历史 server，最后刷新 schema。单个 server 恢复失败
  /// 只记 warn 并跳过，绝不影响主服务启动。
  Future<void> init() async {
    _inject();
    final mcpCfg = store.config['mcp'];
    if (mcpCfg is Map && mcpCfg['disabled_tools'] is List) {
      _disabledTools
        ..clear()
        ..addAll((mcpCfg['disabled_tools'] as List).map((e) => e.toString()));
    }
    final saved = (mcpCfg is Map) ? mcpCfg['servers'] : null;
    if (saved is List) {
      for (final item in saved) {
        if (item is! Map) continue;
        try {
          final cfg = _configFrom(item);
          await _manager.addServer(cfg);
          _configs[cfg.name] = Map<String, dynamic>.from(item);
        } catch (e) {
          store.log('warn', 'mcp',
              '恢复 MCP server「${item['name'] ?? '?'}」失败（已跳过）: $e');
        }
      }
    }
    _inject();
  }

  /// 注入到 llm.dart：动态工具 schema 列表 + 调用回调。
  /// 每次 add/remove/配置变更后必须重新调用，保证 `_toolSchemas()` 拿到最新列表。
  /// v1.4.24：按 disabled_tools 过滤，被禁用的工具不再暴露给模型。
  void _inject() {
    llm.mcpDynamicTools = _manager.toolSchemas().where((s) {
      final f = s['function'];
      final name = f is Map ? (f['name'] ?? '').toString() : '';
      return !_disabledTools.contains(name);
    }).toList();
    llm.mcpToolInvoker = _manager.callTool;
  }

  /// 关闭所有 MCP 子进程/连接，并注销 llm 注入（stop() 时调用）。
  Future<void> dispose() async {
    await _manager.dispose();
    llm.mcpDynamicTools = <Map<String, dynamic>>[];
    llm.mcpToolInvoker = null;
  }

  int get toolCount => _manager.toolSchemas().length;

  /// 审计 2026-11 §二.1：通用 JSON-RPC 转发（logging/setLevel、
  /// completion/complete 等非工具方法直通已连接 server）。
  Future<Map<String, dynamic>> callRaw(
          String server, String method, Map<String, dynamic> params) =>
      _manager.callRaw(server, method, params);

  // ---------------- REST handlers（挂在 /api/mcp/*） ----------------

  /// GET /api/mcp/servers
  Response listServers(Request req) => _json({
        'servers': _configs.values.toList(),
        'tool_count': toolCount,
        'disabled_tools': _disabledTools.toList()..sort(),
      });

  /// POST /api/mcp/servers
  /// body: {name, transport, command?, args?, url?, headers?}
  Future<Response> addServer(Request req) async {
    Map<String, dynamic> body;
    try {
      body = _decode(await req.readAsString());
    } catch (_) {
      return _json({'error': '请求体不是合法 JSON'}, 400);
    }
    final name = (body['name'] ?? '').toString().trim();
    if (name.isEmpty) return _json({'error': 'name 不能为空'}, 400);
    try {
      final cfg = _configFrom(body);
      await _manager.addServer(cfg);
      _configs[name] = body;
      _persist();
      _inject();
      return _json({'ok': true, 'name': name, 'tool_count': toolCount});
    } catch (e) {
      // v1.4.24：stdio 在 Android 上不可用时，e 已含「请改用远程 SSE server」
      // 的明确说明，这里原样透出，前端可直接展示给用户。
      return _json({'error': '添加 MCP server 失败: $e'}, 502);
    }
  }

  /// DELETE /api/mcp/servers/<name>
  Future<Response> removeServer(Request req, String name) async {
    final key = Uri.decodeComponent(name);
    await _manager.removeServer(key);
    _configs.remove(key);
    _persist();
    _inject();
    return _json({'ok': true, 'name': key, 'tool_count': toolCount});
  }

  /// GET /api/mcp/tools
  Response listTools(Request req) =>
      _json({'tools': _manager.toolSchemas(), 'count': toolCount});

  /// POST /api/mcp/call —— body: {name, arguments?}，手动调试工具调用。
  Future<Response> callTool(Request req) async {
    Map<String, dynamic> body;
    try {
      body = _decode(await req.readAsString());
    } catch (_) {
      return _json({'error': '请求体不是合法 JSON'}, 400);
    }
    final name = (body['name'] ?? '').toString();
    if (name.isEmpty) return _json({'error': 'name 不能为空'}, 400);
    final args = body['arguments'];
    final result = await _manager.callTool(name,
        args is Map ? Map<String, dynamic>.from(args) : <String, dynamic>{});
    return _json(result);
  }

  /// v1.4.24：GET /api/mcp/config —— 读取工具级启用配置。
  Response getConfig(Request req) => _json({
        'disabled_tools': _disabledTools.toList()..sort(),
      });

  /// v1.4.24：POST /api/mcp/config —— body: {disabled_tools: [...]}。
  /// 只持久化「被禁用」的工具名；未列出的工具默认启用。
  Future<Response> setConfig(Request req) async {
    Map<String, dynamic> body;
    try {
      body = _decode(await req.readAsString());
    } catch (_) {
      return _json({'error': '请求体不是合法 JSON'}, 400);
    }
    final list = body['disabled_tools'];
    if (list is! List) {
      return _json({'error': 'disabled_tools 必须是数组'}, 400);
    }
    _disabledTools
      ..clear()
      ..addAll(list.map((e) => e.toString()));
    _persist();
    _inject();
    return _json({
      'ok': true,
      'disabled_tools': _disabledTools.toList()..sort(),
    });
  }

  // ---------------- v1.4.25：resources / prompts ----------------

  /// 按 nextCursor 分页拉取，最多 10 页，避免恶意 server 无限翻页。
  Future<List<Map<String, dynamic>>> _paged(
      String server,
      String method,
      List<Map<String, dynamic>> Function(Map<String, dynamic>) parse) async {
    final out = <Map<String, dynamic>>[];
    String? cursor;
    for (var page = 0; page < 10; page++) {
      final params = <String, dynamic>{};
      if (cursor != null && cursor.isNotEmpty) params['cursor'] = cursor;
      final resp = await _manager.callRaw(server, method, params);
      if (resp['error'] != null) break;
      for (final item in parse(resp)) {
        out.add(<String, dynamic>{...item, 'server': server});
      }
      cursor = nextCursor(resp);
      if (cursor == null || cursor.isEmpty) break;
    }
    return out;
  }

  Future<List<Map<String, dynamic>>> _fromServers(
      String? server,
      String method,
      List<Map<String, dynamic>> Function(Map<String, dynamic>) parse) async {
    final names = server == null || server.isEmpty
        ? _manager.serverNames
        : <String>[server];
    final out = <Map<String, dynamic>>[];
    for (final s in names) {
      out.addAll(await _paged(s, method, parse));
    }
    return out;
  }

  /// GET /api/mcp/resources?server=<name>（省略则聚合全部 server）
  Future<Response> listResources(Request req) async {
    final server = req.url.queryParameters['server'];
    final list = await _fromServers(
        server, 'resources/list', parseResourcesList);
    return _json({'resources': list, 'count': list.length});
  }

  /// POST /api/mcp/resources/read  body: {server, uri}
  Future<Response> readResource(Request req) async {
    final body = _safeBody(await req.readAsString());
    final server = (body['server'] ?? '').toString();
    final uri = (body['uri'] ?? '').toString();
    if (server.isEmpty || uri.isEmpty) {
      return _json({'error': 'server 与 uri 必填'}, 400);
    }
    final resp = await _manager.callRaw(server, 'resources/read',
        <String, dynamic>{'uri': uri});
    if (resp['error'] != null) {
      return _json({'ok': false, 'error': resp['error'].toString()}, 502);
    }
    return _json({'ok': true, 'contents': parseResourceRead(resp)});
  }

  /// GET /api/mcp/prompts?server=<name>
  Future<Response> listPrompts(Request req) async {
    final server = req.url.queryParameters['server'];
    final list = await _fromServers(server, 'prompts/list', parsePromptsList);
    return _json({'prompts': list, 'count': list.length});
  }

  /// POST /api/mcp/prompts/get  body: {server, name, arguments?}
  Future<Response> getPrompt(Request req) async {
    final body = _safeBody(await req.readAsString());
    final server = (body['server'] ?? '').toString();
    final name = (body['name'] ?? '').toString();
    if (server.isEmpty || name.isEmpty) {
      return _json({'error': 'server 与 name 必填'}, 400);
    }
    final params = <String, dynamic>{'name': name};
    if (body['arguments'] is Map) {
      params['arguments'] = Map<String, dynamic>.from(body['arguments'] as Map);
    }
    final resp = await _manager.callRaw(server, 'prompts/get', params);
    if (resp['error'] != null) {
      return _json({'ok': false, 'error': resp['error'].toString()}, 502);
    }
    return _json({'ok': true, ...parsePromptsGet(resp)});
  }

  Map<String, dynamic> _safeBody(String s) {
    try {
      final j = jsonDecode(s);
      return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  // ---------------- 内部 ----------------

  void _persist() {
    final m = store.config['mcp'] is Map
        ? Map<String, dynamic>.from(store.config['mcp'] as Map)
        : <String, dynamic>{};
    m['servers'] = _configs.values.toList();
    m['disabled_tools'] = _disabledTools.toList()..sort();
    store.config['mcp'] = m;
    store.markDirty();
  }

  McpServerConfig _configFrom(Map item) {
    final transport = (item['transport'] ?? 'stdio').toString();
    if (transport != 'stdio' && transport != 'sse') {
      throw ArgumentError('transport 必须是 stdio 或 sse');
    }
    return McpServerConfig(
      name: (item['name'] ?? '').toString(),
      transport: transport,
      command: item['command']?.toString(),
      args: item['args'] is List
          ? (item['args'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      url: item['url']?.toString(),
      headers: item['headers'] is Map
          ? (item['headers'] as Map)
              .map((k, v) => MapEntry(k.toString(), v.toString()))
          : const <String, String>{},
    );
  }

  Map<String, dynamic> _decode(String s) {
    final j = jsonDecode(s);
    if (j is! Map) throw const FormatException('expected object');
    return Map<String, dynamic>.from(j);
  }

  Response _json(Object? o, [int code = 200]) => Response(code,
      body: jsonEncode(o),
      headers: {'content-type': 'application/json; charset=utf-8'});
}

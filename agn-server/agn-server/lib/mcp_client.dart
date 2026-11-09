// v1.4.23 / Agent D：McpManager —— 多 server 管理、initialize 握手、
// tools/list 聚合为 OpenAI tools schema、callTool 按名路由、dispose 清理。
// 纯独立模块：不 import 任何现有业务文件（llm/store/api/gateway/bootstrap）。
import 'dart:convert';

import 'mcp_extensions.dart';
import 'mcp_protocol.dart';
import 'mcp_transport.dart';

// 让主 agent 只需 import mcp_client.dart 即可拿到 McpServerConfig + McpManager。
export 'mcp_transport.dart' show McpServerConfig;

class _ServerEntry {
  final McpServerConfig config;
  final McpTransport transport;
  final List<Map<String, dynamic>> tools;
  _ServerEntry(this.config, this.transport, this.tools);
}

class _ToolRoute {
  final String server;
  final String tool;
  const _ToolRoute(this.server, this.tool);
}

/// MCP 客户端管理器（契约 §3 签名固定）。
class McpManager {
  McpManager({
    this.timeout = const Duration(seconds: 30),
    this.logger,
    this.schemaPrefix = 'mcp_',
  });

  /// 单次请求超时（透传给 transport）。
  final Duration timeout;

  /// 可选日志回调（stderr / 断线 / 无匹配响应等）。
  final void Function(String)? logger;

  /// 暴露给 LLM 的工具名前缀，避免与内置工具重名。
  final String schemaPrefix;

  final Map<String, _ServerEntry> _servers = {};
  final Map<String, _ToolRoute> _routes = {};
  int _idSeq = 1;
  bool _disposed = false;

  int _newId() => _idSeq++;

  void _log(String s) => logger?.call(s);

  McpTransport _createTransport(McpServerConfig c) {
    switch (c.transport) {
      case 'stdio':
        return StdioMcpTransport(c, timeout: timeout, logger: logger);
      case 'sse':
        return SseMcpTransport(c, timeout: timeout, logger: logger);
      default:
        throw ArgumentError('不支持的 MCP transport: ${c.transport}');
    }
  }

  /// 添加 server：启动传输 → initialize 握手 → initialized 通知 → tools/list。
  /// 任一步失败则关闭已起的进程/连接并抛出，不残留半初始化状态。
  Future<void> addServer(McpServerConfig c) async {
    if (_disposed) throw StateError('McpManager 已 dispose');
    if (_servers.containsKey(c.name)) {
      await removeServer(c.name);
    }
    McpTransport? transport;
    try {
      transport = _createTransport(c);
      await transport.start();
      final initResp =
          await transport.send(McpProtocol.initialize(_newId()));
      McpProtocol.resultOf(initResp); // 握手 error → 抛
      await transport.send(McpProtocol.initializedNotification());
      final listResp = await transport.send(McpProtocol.toolsList(_newId()));
      final tools = McpProtocol.parseTools(McpProtocol.resultOf(listResp));
      _servers[c.name] = _ServerEntry(c, transport, tools);
      _rebuildRoutes();
      _log('[MCP] ${c.name} 就绪，${tools.length} 个工具');
    } catch (e) {
      await transport?.close();
      rethrow;
    }
  }

  /// 移除 server：关闭其传输并刷新 schema/路由。
  Future<void> removeServer(String name) async {
    final entry = _servers.remove(name);
    _rebuildRoutes();
    if (entry != null) await entry.transport.close();
  }

  /// 聚合所有 server 的 tools/list，转成 OpenAI function calling 形状。
  /// 工具名带 `${schemaPrefix}<server>__<tool>` 前缀，避免与内置工具冲突。
  List<Map<String, dynamic>> toolSchemas() {
    final out = <Map<String, dynamic>>[];
    for (final entry in _servers.values) {
      for (final t in entry.tools) {
        final raw = (t['name'] ?? '').toString();
        if (raw.isEmpty) continue;
        out.add(McpProtocol.toolToSchema(
          t,
          name: _exposed(entry.config.name, raw),
        ));
      }
    }
    return out;
  }

  /// 按工具名路由到对应 server 发起 tools/call。
  /// 返回 llm._runTool 兼容的 {'success', 'output', ...} 形状。
  Future<Map<String, dynamic>> callTool(
      String name, Map<String, dynamic> args) async {
    if (_disposed) {
      return {'success': false, 'output': 'McpManager 已 dispose'};
    }
    final route = _resolveRoute(name);
    if (route == null) {
      return {'success': false, 'output': '未知 MCP 工具: $name'};
    }
    final entry = _servers[route.server];
    if (entry == null) {
      return {'success': false, 'output': 'MCP server 不可用: ${route.server}'};
    }
    try {
      final resp = await entry.transport.send(
        McpProtocol.toolsCall(_newId(), route.tool, arguments: args),
      );
      final result = McpProtocol.resultOf(resp);
      return _normalizeCallResult(result);
    } catch (e) {
      return {'success': false, 'output': 'MCP 调用失败: $e'};
    }
  }

  /// v1.4.25：已连接 server 名列表（供 resources / prompts 聚合查询）。
  List<String> get serverNames => _servers.keys.toList()..sort();

  /// v1.4.25：通用 JSON-RPC 调用（resources/list、prompts/get 等非工具方法）。
  /// 失败按 [shouldReconnect] + [backoffMs] 重试一次；返回原始响应 Map，
  /// 失败时返回 {'error': '...'}，绝不抛到 REST 层。
  Future<Map<String, dynamic>> callRaw(
      String server, String method, Map<String, dynamic> params,
      {int maxRetries = 1}) async {
    if (_disposed) return {'error': 'McpManager 已 dispose'};
    final entry = _servers[server];
    if (entry == null) return {'error': 'MCP server 不可用: $server'};
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        final resp = await entry.transport.send(
            mcpRequest(method, params: params, id: _newId()));
        if (shouldReconnect(
                statusCode: 200,
                errorText: resp['error']?.toString()) &&
            attempt < maxRetries) {
          await Future<void>.delayed(
              Duration(milliseconds: backoffMs(attempt)));
          continue;
        }
        return resp;
      } catch (e) {
        if (shouldReconnect(errorText: e.toString()) &&
            attempt < maxRetries) {
          await Future<void>.delayed(
              Duration(milliseconds: backoffMs(attempt)));
          continue;
        }
        return {'error': 'MCP 请求失败: $e'};
      }
    }
    return {'error': 'MCP 请求失败（重试耗尽）'};
  }

  /// 关闭所有进程/连接，清空 schema/路由。幂等。
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final entries = _servers.values.toList();
    _servers.clear();
    _rebuildRoutes();
    for (final e in entries) {
      await e.transport.close();
    }
  }

  // ---------- 内部 ----------
  String _exposed(String server, String tool) =>
      '$schemaPrefix${_sanitize(server)}__${_sanitize(tool)}';

  String _sanitize(String s) =>
      s.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');

  void _rebuildRoutes() {
    _routes.clear();
    for (final entry in _servers.values) {
      for (final t in entry.tools) {
        final raw = (t['name'] ?? '').toString();
        if (raw.isEmpty) continue;
        _routes[_exposed(entry.config.name, raw)] =
            _ToolRoute(entry.config.name, raw);
      }
    }
  }

  _ToolRoute? _resolveRoute(String name) {
    final direct = _routes[name];
    if (direct != null) return direct;
    // 兜底：原始工具名唯一时也可直接调用（不含 server 前缀）。
    final matches = <_ToolRoute>[];
    for (final entry in _servers.values) {
      for (final t in entry.tools) {
        if ((t['name'] ?? '').toString() == name) {
          matches.add(_ToolRoute(entry.config.name, name));
        }
      }
    }
    return matches.length == 1 ? matches.first : null;
  }

  /// MCP tools/call 结果 → {'success', 'output', 'content', 'isError'}。
  Map<String, dynamic> _normalizeCallResult(dynamic result) {
    final map = result is Map
        ? Map<String, dynamic>.from(result)
        : <String, dynamic>{'content': result};
    final isError = map['isError'] == true;
    final content = map['content'];
    final buf = StringBuffer();
    if (content is List) {
      for (final part in content) {
        if (part is Map) {
          final m = Map<String, dynamic>.from(part);
          if (m['type'] == 'text') {
            buf.write(m['text'] ?? '');
          } else {
            buf.write(jsonEncode(m));
          }
        } else {
          buf.write(part);
        }
      }
    } else if (content != null) {
      buf.write(content);
    }
    return {
      'success': !isError,
      'output': buf.toString(),
      'content': content,
      'isError': isError,
    };
  }
}

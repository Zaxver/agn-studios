// v1.4.23 / Agent D：JSON-RPC 2.0 编解码 + MCP 报文构造 + 请求 id 匹配。
// 纯 Dart SDK、纯函数为主，无任何业务依赖，便于独立回归测试。
import 'dart:async';
import 'dart:convert';

/// JSON-RPC error 对象对应的异常，由 [McpProtocol.resultOf] 抛出。
class McpRpcException implements Exception {
  final int code;
  final String message;
  final dynamic data;
  const McpRpcException(this.code, this.message, {this.data});

  @override
  String toString() => 'McpRpcException($code): $message'
      '${data != null ? ' data=$data' : ''}';
}

/// JSON-RPC 2.0 / MCP 报文构造与解析（全部静态纯函数）。
class McpProtocol {
  McpProtocol._();

  static const String version = '2.0';

  // 标准错误码（JSON-RPC 2.0 spec）
  static const int parseError = -32700;
  static const int invalidRequest = -32600;
  static const int methodNotFound = -32601;
  static const int invalidParams = -32602;
  static const int internalError = -32603;

  // ---------- 基础报文 ----------
  static Map<String, dynamic> request(dynamic id, String method,
          {Map<String, dynamic>? params}) =>
      {
        'jsonrpc': version,
        'id': id,
        'method': method,
        if (params != null) 'params': params,
      };

  static Map<String, dynamic> notification(String method,
          {Map<String, dynamic>? params}) =>
      {
        'jsonrpc': version,
        'method': method,
        if (params != null) 'params': params,
      };

  static Map<String, dynamic> response(dynamic id, dynamic result) => {
        'jsonrpc': version,
        'id': id,
        'result': result,
      };

  static Map<String, dynamic> errorObject(int code, String message,
          {dynamic data}) =>
      {
        'code': code,
        'message': message,
        if (data != null) 'data': data,
      };

  static Map<String, dynamic> errorResponse(dynamic id, int code,
          String message,
          {dynamic data}) =>
      {
        'jsonrpc': version,
        'id': id,
        'error': errorObject(code, message, data: data),
      };

  // ---------- 编解码 ----------
  static String encode(Map<String, dynamic> message) => jsonEncode(message);

  static Map<String, dynamic> decode(String line) {
    final decoded = jsonDecode(line);
    if (decoded is! Map) {
      throw const FormatException('JSON-RPC 报文必须是 JSON 对象');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// 容错解码：非法/非对象行返回 null（stdio stdout 可能混入日志噪声）。
  static Map<String, dynamic>? tryDecode(String line) {
    try {
      return decode(line);
    } catch (_) {
      return null;
    }
  }

  // ---------- 报文分类 ----------
  static bool isResponse(Map<String, dynamic> m) =>
      m.containsKey('id') &&
      (m.containsKey('result') || m.containsKey('error'));

  static bool isRequest(Map<String, dynamic> m) =>
      m.containsKey('id') && m.containsKey('method');

  static bool isNotification(Map<String, dynamic> m) =>
      !m.containsKey('id') && m.containsKey('method');

  static bool isValid(Map<String, dynamic> m) => m['jsonrpc'] == version;

  /// id 统一为字符串键：兼容服务端把 num id 回成 String（或反之）。
  static String idKey(dynamic id) => id == null ? '' : id.toString();

  // ---------- MCP 方法 ----------
  static Map<String, dynamic> initialize(dynamic id,
          {String protocolVersion = '2024-11-05',
          String clientName = 'agn-server',
          String clientVersion = '1.4.23'}) =>
      request(id, 'initialize', params: {
        'protocolVersion': protocolVersion,
        'capabilities': <String, dynamic>{},
        'clientInfo': {'name': clientName, 'version': clientVersion},
      });

  static Map<String, dynamic> initializedNotification() =>
      notification('notifications/initialized');

  static Map<String, dynamic> toolsList(dynamic id) =>
      request(id, 'tools/list');

  static Map<String, dynamic> toolsCall(dynamic id, String name,
          {Map<String, dynamic> arguments = const <String, dynamic>{}}) =>
      request(id, 'tools/call', params: {
        'name': name,
        'arguments': arguments,
      });

  // ---------- 结果解析 ----------
  /// 取 result；若带 error 抛 [McpRpcException]；残缺响应抛 FormatException。
  static dynamic resultOf(Map<String, dynamic> response) {
    if (response.containsKey('error')) {
      final e = response['error'];
      final m = e is Map
          ? Map<String, dynamic>.from(e)
          : <String, dynamic>{};
      throw McpRpcException(
        (m['code'] as num?)?.toInt() ?? internalError,
        (m['message'] ?? 'JSON-RPC error').toString(),
        data: m['data'],
      );
    }
    if (!response.containsKey('result')) {
      throw const FormatException('JSON-RPC 响应缺少 result / error');
    }
    return response['result'];
  }

  /// 解析 tools/list 的 result.tools 为工具定义数组（容错）。
  static List<Map<String, dynamic>> parseTools(dynamic result) {
    if (result is! Map) return <Map<String, dynamic>>[];
    final tools = result['tools'];
    if (tools is! List) return <Map<String, dynamic>>[];
    return tools
        .whereType<Map>()
        .map((t) => Map<String, dynamic>.from(t))
        .toList();
  }

  /// MCP 工具定义 → OpenAI function calling schema（纯函数）。
  /// MCP 的 inputSchema 本身就是 JSON Schema（type: object），可直接作为
  /// parameters；缺字段时补默认 object，name 可由 [name] 覆盖（加前缀）。
  static Map<String, dynamic> toolToSchema(Map<String, dynamic> tool,
      {String? name}) {
    final input = tool['inputSchema'];
    final parameters = input is Map
        ? Map<String, dynamic>.from(input)
        : <String, dynamic>{};
    parameters.putIfAbsent('type', () => 'object');
    parameters.putIfAbsent('properties', () => <String, dynamic>{});
    return {
      'type': 'function',
      'function': {
        'name': name ?? (tool['name'] ?? '').toString(),
        'description': (tool['description'] ?? '').toString(),
        'parameters': parameters,
      },
    };
  }
}

/// 请求 id → 待响应 Completer 的多路复用器：把（可能并发/乱序的）response
/// 精确匹配回原请求。单 isolate 事件循环内使用。
class JsonRpcIdMux {
  int _seq = 1;
  final Map<String, Completer<Map<String, dynamic>>> _pending = {};

  /// 分配下一个请求 id（字符串），便于统一比较。
  String nextId() => (_seq++).toString();

  Future<Map<String, dynamic>> register(String id) {
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    return c.future;
  }

  /// 收到报文：是 response 且命中 pending 时完成之并返回 true。
  bool resolve(Map<String, dynamic> message) {
    if (!McpProtocol.isResponse(message)) return false;
    final c = _pending.remove(McpProtocol.idKey(message['id']));
    if (c == null || c.isCompleted) return false;
    c.complete(message);
    return true;
  }

  /// 移除某 pending（超时 / 写失败），不完成其 future（避免未处理错误）。
  void cancel(String id) => _pending.remove(id);

  /// 断线时让所有在途请求立即失败，避免永久挂起。
  void failAll(Object error, [StackTrace? stackTrace]) {
    final pending = _pending.values.toList();
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) c.completeError(error, stackTrace);
    }
  }

  int get pendingCount => _pending.length;
}

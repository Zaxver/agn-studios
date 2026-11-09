// v1.4.25 / 后端纯函数层：MCP resources / prompts / 分页 / streamable-http /
// 自动重连退避。全部解析函数对畸形输入返回空结果，绝不抛异常。
import 'dart:convert';

// ---------------------------------------------------------------------------
// 容错取值小工具：不假设任何字段存在或类型正确
// ---------------------------------------------------------------------------

dynamic _get(dynamic m, String key) => m is Map ? m[key] : null;

String _str(dynamic v) => v is String ? v : '';

List _list(dynamic v) => v is List ? v : const [];

/// 把任意 Map 安全转成 Map<String,dynamic>（跳过非 String 键，绝不抛）。
Map<String, dynamic> _safeMap(dynamic v) {
  final out = <String, dynamic>{};
  if (v is Map) {
    v.forEach((k, val) {
      if (k is String) out[k] = val;
    });
  }
  return out;
}

dynamic _result(dynamic j) => _get(j, 'result');

// ---------------------------------------------------------------------------
// JSON-RPC 报文构造
// ---------------------------------------------------------------------------

Map<String, dynamic> mcpRequest(String method,
        {dynamic params, int id = 1}) =>
    {
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      if (params != null) 'params': params,
    };

// ---------------------------------------------------------------------------
// resources
// ---------------------------------------------------------------------------

/// result.resources → 每项 {uri, name, description, mimeType}。
List<Map<String, dynamic>> parseResourcesList(Map<String, dynamic> j) {
  final list = _list(_get(_result(j), 'resources'));
  final out = <Map<String, dynamic>>[];
  for (final e in list) {
    if (e is! Map) continue;
    out.add({
      'uri': _str(_get(e, 'uri')),
      'name': _str(_get(e, 'name')),
      'description': _str(_get(e, 'description')),
      'mimeType': _str(_get(e, 'mimeType')),
    });
  }
  return out;
}

/// result.contents → 每项 {uri, mimeType, text, blob?}；text 缺省 ''。
List<Map<String, dynamic>> parseResourceRead(Map<String, dynamic> j) {
  final list = _list(_get(_result(j), 'contents'));
  final out = <Map<String, dynamic>>[];
  for (final e in list) {
    if (e is! Map) continue;
    final item = <String, dynamic>{
      'uri': _str(_get(e, 'uri')),
      'mimeType': _str(_get(e, 'mimeType')),
      'text': _str(_get(e, 'text')),
    };
    final blob = _get(e, 'blob');
    if (blob != null) item['blob'] = blob;
    out.add(item);
  }
  return out;
}

// ---------------------------------------------------------------------------
// prompts
// ---------------------------------------------------------------------------

/// result.prompts → 每项 {name, description, arguments}。
List<Map<String, dynamic>> parsePromptsList(Map<String, dynamic> j) {
  final list = _list(_get(_result(j), 'prompts'));
  final out = <Map<String, dynamic>>[];
  for (final e in list) {
    if (e is! Map) continue;
    out.add({
      'name': _str(_get(e, 'name')),
      'description': _str(_get(e, 'description')),
      'arguments': _list(_get(e, 'arguments')).toList(),
    });
  }
  return out;
}

/// result → {description, messages:[{role, content}]}。
/// content 兼容纯字符串与 {type:'text', text:'...'} 对象。
Map<String, dynamic> parsePromptsGet(Map<String, dynamic> j) {
  final r = _result(j);
  if (r is! Map) return <String, dynamic>{};
  final messages = <Map<String, dynamic>>[];
  for (final m in _list(_get(r, 'messages'))) {
    if (m is! Map) continue;
    final c = _get(m, 'content');
    String content;
    if (c is Map) {
      content = _str(_get(c, 'text'));
    } else if (c is String) {
      content = c;
    } else {
      content = '';
    }
    messages.add({
      'role': _str(_get(m, 'role')),
      'content': content,
    });
  }
  return {
    'description': _str(_get(r, 'description')),
    'messages': messages,
  };
}

// ---------------------------------------------------------------------------
// tools → OpenAI function schema
// ---------------------------------------------------------------------------

/// result.tools → {type:'function', function:{name, description, parameters}}。
List<Map<String, dynamic>> parseToolsList(Map<String, dynamic> j) {
  final list = _list(_get(_result(j), 'tools'));
  final out = <Map<String, dynamic>>[];
  for (final e in list) {
    if (e is! Map) continue;
    final schema = _get(e, 'inputSchema') ?? _get(e, 'parameters');
    out.add({
      'type': 'function',
      'function': {
        'name': _str(_get(e, 'name')),
        'description': _str(_get(e, 'description')),
        'parameters': schema is Map
            ? _safeMap(schema)
            : <String, dynamic>{
                'type': 'object',
                'properties': <String, dynamic>{}
              },
      },
    });
  }
  return out;
}

/// result.nextCursor 为字符串时返回，否则 null。
String? nextCursor(Map<String, dynamic> j) {
  final c = _get(_result(j), 'nextCursor');
  return c is String ? c : null;
}

// ---------------------------------------------------------------------------
// streamable-http 响应解析（SSE / 纯 JSON / 非法）
// ---------------------------------------------------------------------------

/// SSE 逐行取 data: 后 JSON；否则整段 jsonDecode。绝不抛异常。
Map<String, dynamic> parseStreamableHttpResponse(String body,
    {String contentType = ''}) {
  final trimmed = body.trimLeft();
  final isSse = contentType.toLowerCase().contains('text/event-stream') ||
      trimmed.startsWith('event:') ||
      trimmed.startsWith('data:');

  if (isSse) {
    final events = <Map<String, dynamic>>[];
    Map<String, dynamic>? jsonrpc;
    for (final line in const LineSplitter().convert(body)) {
      final t = line.trim();
      if (!t.startsWith('data:')) continue;
      final data = t.substring(5).trim();
      if (data.isEmpty || data == '[DONE]') continue;
      try {
        final dec = jsonDecode(data);
        if (dec is Map) {
          final m = _safeMap(dec);
          events.add(m);
          if (m.containsKey('result') || m.containsKey('error')) {
            jsonrpc = m;
          }
        }
      } catch (_) {
        // 跳过非法 data 行
      }
    }
    return {'events': events, 'jsonrpc': jsonrpc};
  }

  try {
    final dec = jsonDecode(body);
    if (dec is Map) {
      return {
        'events': <Map<String, dynamic>>[],
        'jsonrpc': _safeMap(dec),
      };
    }
  } catch (_) {
    // 落到空结果
  }
  return {'events': <Map<String, dynamic>>[], 'jsonrpc': null};
}

// ---------------------------------------------------------------------------
// 自动重连 / 指数退避
// ---------------------------------------------------------------------------

bool shouldReconnect({int statusCode = 200, String? errorText}) {
  const retryCodes = <int>{401, 403, 404, 429, 500, 502, 503, 504};
  if (retryCodes.contains(statusCode)) return true;
  if (errorText != null) {
    final s = errorText.toLowerCase();
    for (final needle in const [
      'closed',
      'connection',
      'timeout',
      'broken pipe',
      'eof'
    ]) {
      if (s.contains(needle)) return true;
    }
  }
  return false;
}

/// min(baseMs * 2^attempt, maxMs)，attempt 先 clamp 到 0..10。
int backoffMs(int attempt, {int baseMs = 300, int maxMs = 10000}) {
  final a = attempt.clamp(0, 10).toInt();
  final v = baseMs * (1 << a);
  return v < maxMs ? v : maxMs;
}

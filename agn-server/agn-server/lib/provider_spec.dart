/// v1.4.25：上游协议层（纯函数，无网络 / 无 IO）。
/// 统一 OpenAI Chat / OpenAI Responses / Anthropic Messages / Google Generative
/// 四种上游协议：请求构造、SSE 流事件解码、非流式响应解码。
/// 本文件只负责协议转换，主循环接线由调用方负责。
library;

import 'dart:convert';

/// 上游协议类型。
enum UpstreamProtocol {
  openaiChat,
  openaiResponses,
  anthropicMessages,
  googleGenerative,
}

/// 把字符串 / 动态值解析为 [UpstreamProtocol]，大小写不敏感、自动 trim，
/// 未知值一律回落 [UpstreamProtocol.openaiChat]（兼容历史硬编码行为）。
UpstreamProtocol resolveProtocol(dynamic v) {
  final s = (v is String ? v : '').trim().toLowerCase();
  switch (s) {
    case 'openai':
    case 'chat':
    case 'chat_completions':
    case 'openai_chat':
      return UpstreamProtocol.openaiChat;
    case 'responses':
    case 'openai_responses':
      return UpstreamProtocol.openaiResponses;
    case 'anthropic':
    case 'claude':
    case 'messages':
    case 'anthropic_messages':
      return UpstreamProtocol.anthropicMessages;
    case 'gemini':
    case 'google':
    case 'generative':
    case 'generative_ai':
    case 'google_generative':
      return UpstreamProtocol.googleGenerative;
    default:
      return UpstreamProtocol.openaiChat;
  }
}

/// [UpstreamProtocol] → 稳定的字符串标识（用于配置持久化 / 预设）。
String protocolName(UpstreamProtocol p) => switch (p) {
      UpstreamProtocol.openaiChat => 'openai_chat',
      UpstreamProtocol.openaiResponses => 'openai_responses',
      UpstreamProtocol.anthropicMessages => 'anthropic_messages',
      UpstreamProtocol.googleGenerative => 'google_generative',
    };

/// 构造好的上游 HTTP 请求描述（body 恒为合法 JSON 字符串）。
class UpstreamRequestSpec {
  final Uri uri;
  final String method;
  final Map<String, String> headers;
  final String body;

  const UpstreamRequestSpec({
    required this.uri,
    required this.method,
    required this.headers,
    required this.body,
  });
}

/// 按协议构造上游请求。
/// - [customHeaders] 最后覆盖同名头（大小写不敏感）。
/// - [bodyOverrides] 顶层键覆盖 / 深合并一层进 body。
UpstreamRequestSpec buildUpstreamRequest({
  required UpstreamProtocol protocol,
  required String base,
  required String apiKey,
  required String model,
  required List<Map<String, dynamic>> messages,
  required bool stream,
  double temperature = 0.7,
  int maxTokens = 8192,
  List<Map<String, dynamic>>? tools,
  Map<String, String>? customHeaders,
  Map<String, dynamic>? bodyOverrides,
}) {
  final trimmed = _trimBase(base);
  Uri uri = Uri.parse(trimmed);
  Map<String, String> headers = <String, String>{
    'content-type': 'application/json',
  };
  Map<String, dynamic> body = <String, dynamic>{
    'model': model,
    'stream': stream,
  };

  switch (protocol) {
    case UpstreamProtocol.openaiChat:
      uri = Uri.parse('$trimmed/chat/completions');
      headers = <String, String>{
        'content-type': 'application/json',
        'authorization': 'Bearer $apiKey',
      };
      body = <String, dynamic>{
        'model': model,
        'messages': messages,
        'stream': stream,
        'temperature': temperature,
        'max_tokens': maxTokens,
      };
      if (tools != null && tools.isNotEmpty) {
        body['tools'] = tools;
        body['tool_choice'] = 'auto';
      }
      if (stream) {
        body['stream_options'] = <String, dynamic>{'include_usage': true};
      }
      break;

    case UpstreamProtocol.openaiResponses:
      uri = Uri.parse('$trimmed/responses');
      headers = <String, String>{
        'content-type': 'application/json',
        'authorization': 'Bearer $apiKey',
      };
      final input = <Map<String, dynamic>>[];
      for (final m in messages) {
        final role = m['role']?.toString() ?? 'user';
        final textType = (role == 'assistant' || role == 'model')
            ? 'output_text'
            : 'input_text';
        input.add(<String, dynamic>{
          'role': role,
          'content': _responsesContent(m['content'], textType),
        });
      }
      body = <String, dynamic>{
        'model': model,
        'input': input,
        'stream': stream,
        'temperature': temperature,
        'max_output_tokens': maxTokens,
      };
      if (tools != null && tools.isNotEmpty) {
        body['tools'] = _responsesTools(tools);
      }
      break;

    case UpstreamProtocol.anthropicMessages:
      final anthBase = trimmed.endsWith('/v1') ? trimmed : '$trimmed/v1';
      uri = Uri.parse('$anthBase/messages');
      headers = <String, String>{
        'content-type': 'application/json',
        'x-api-key': apiKey,
        'anthropic-version': '2023-06-01',
      };
      final sysParts = <String>[];
      final anthMessages = <Map<String, dynamic>>[];
      for (final m in messages) {
        final role = m['role']?.toString() ?? 'user';
        if (role == 'system' || role == 'developer') {
          sysParts.add(_textOf(m['content']));
        } else if (role == 'user' || role == 'assistant') {
          anthMessages.add(<String, dynamic>{
            'role': role,
            'content': m['content'],
          });
        }
      }
      body = <String, dynamic>{
        'model': model,
        'messages': anthMessages,
        'stream': stream,
        'temperature': temperature,
        'max_tokens': maxTokens,
      };
      if (sysParts.isNotEmpty) body['system'] = sysParts.join('\n');
      if (tools != null && tools.isNotEmpty) {
        body['tools'] = _anthropicTools(tools);
      }
      break;

    case UpstreamProtocol.googleGenerative:
      final action = stream ? 'streamGenerateContent' : 'generateContent';
      final sb = StringBuffer(
          '$trimmed/v1beta/models/${Uri.encodeComponent(model)}:$action');
      if (stream) {
        sb.write('?alt=sse');
        if (apiKey.isNotEmpty) sb.write('&key=${Uri.encodeComponent(apiKey)}');
      } else if (apiKey.isNotEmpty) {
        sb.write('?key=${Uri.encodeComponent(apiKey)}');
      }
      uri = Uri.parse(sb.toString());
      headers = <String, String>{'content-type': 'application/json'};
      final contents = <Map<String, dynamic>>[];
      for (final m in messages) {
        final role = m['role']?.toString() ?? 'user';
        contents.add(<String, dynamic>{
          'role': (role == 'assistant' || role == 'model') ? 'model' : 'user',
          'parts': <Map<String, dynamic>>[
            <String, dynamic>{'text': _textOf(m['content'])}
          ],
        });
      }
      body = <String, dynamic>{
        'contents': contents,
        'generationConfig': <String, dynamic>{
          'temperature': temperature,
          'maxOutputTokens': maxTokens,
        },
      };
      break;
  }

  _applyBodyOverrides(body, bodyOverrides);
  _applyCustomHeaders(headers, customHeaders);

  return UpstreamRequestSpec(
    uri: uri,
    method: 'POST',
    headers: headers,
    body: jsonEncode(body),
  );
}

/// 单条上游流事件（前端事件协议的最小中间表示）。
class StreamEvent {
  /// 'text' | 'reasoning' | 'tool_call' | 'usage' | 'done' | 'error'
  final String kind;
  final String text;
  final String? toolName;
  final Map<String, dynamic>? toolArgs;
  final Map<String, dynamic>? usage;

  const StreamEvent({
    required this.kind,
    this.text = '',
    this.toolName,
    this.toolArgs,
    this.usage,
  });
}

/// 解析单条 SSE `data:` 后的内容（也容忍自带 `data:` 前缀），绝不抛异常：
/// `[DONE]` → done；空串 / 非 JSON → 空列表。
List<StreamEvent> decodeUpstreamChunk(UpstreamProtocol p, String sseData) {
  var s = sseData.trim();
  if (s.startsWith('data:')) s = s.substring(5).trim();
  if (s.isEmpty) return const <StreamEvent>[];
  if (s == '[DONE]') {
    return const <StreamEvent>[StreamEvent(kind: 'done')];
  }
  Map<String, dynamic> j;
  try {
    final decoded = jsonDecode(s);
    if (decoded is! Map) return const <StreamEvent>[];
    j = Map<String, dynamic>.from(decoded);
  } catch (_) {
    return const <StreamEvent>[];
  }
  try {
    switch (p) {
      case UpstreamProtocol.openaiChat:
        return _decodeOpenAIChat(j);
      case UpstreamProtocol.openaiResponses:
        return _decodeOpenAIResponses(j);
      case UpstreamProtocol.anthropicMessages:
        return _decodeAnthropic(j);
      case UpstreamProtocol.googleGenerative:
        return _decodeGoogle(j);
    }
  } catch (_) {
    return const <StreamEvent>[];
  }
}

/// 解码非流式响应，恒返回
/// `{content: String, reasoning: String, tool_calls: List<Map<String,dynamic>>,
///  usage: Map<String,dynamic>?}`，其中 tool_calls 每项 `{name, args}`。
/// 解析不到给空值，绝不抛异常。
Map<String, dynamic> decodeNonStreamResponse(
    UpstreamProtocol p, Map<String, dynamic> j) {
  String content = '';
  String reasoning = '';
  final toolCalls = <Map<String, dynamic>>[];
  Map<String, dynamic>? usage;
  try {
    switch (p) {
      case UpstreamProtocol.openaiChat:
        final choices = _asList(j['choices']);
        if (choices.isNotEmpty) {
          final msg = _asMap(_asMap(choices.first)?['message']);
          if (msg != null) {
            content = _textOf(msg['content']);
            final rc = msg['reasoning_content'] ?? msg['reasoning'];
            if (rc != null) reasoning = rc.toString();
            for (final tc in _asList(msg['tool_calls'])) {
              final fn = _asMap(_asMap(tc)?['function']);
              if (fn != null) {
                toolCalls.add(<String, dynamic>{
                  'name': fn['name']?.toString() ?? '',
                  'args': _decodeToolArgs(fn['arguments']?.toString() ?? ''),
                });
              }
            }
          }
        }
        usage = _usageOf(j['usage']);
        break;

      case UpstreamProtocol.openaiResponses:
        for (final item in _asList(j['output'])) {
          final it = _asMap(item);
          if (it == null) continue;
          final type = it['type']?.toString() ?? '';
          if (type == 'message') {
            for (final c in _asList(it['content'])) {
              final cm = _asMap(c);
              if (cm == null) continue;
              final ct = cm['type']?.toString() ?? '';
              if (ct == 'output_text' || ct == 'text') {
                content += (cm['text'] ?? '').toString();
              } else if (ct == 'reasoning_text' || ct == 'refusal') {
                reasoning += (cm['text'] ?? '').toString();
              }
            }
          } else if (type == 'function_call') {
            toolCalls.add(<String, dynamic>{
              'name': it['name']?.toString() ?? '',
              'args': _decodeToolArgs(it['arguments']?.toString() ?? ''),
            });
          } else if (type == 'reasoning') {
            for (final sm in _asList(it['summary'])) {
              final s = _asMap(sm);
              if (s != null) reasoning += (s['text'] ?? '').toString();
            }
          }
        }
        usage = _usageOf(j['usage']);
        break;

      case UpstreamProtocol.anthropicMessages:
        for (final c in _asList(j['content'])) {
          final cm = _asMap(c);
          if (cm == null) continue;
          final ct = cm['type']?.toString() ?? '';
          if (ct == 'text') {
            content += (cm['text'] ?? '').toString();
          } else if (ct == 'thinking') {
            reasoning += (cm['thinking'] ?? '').toString();
          } else if (ct == 'tool_use') {
            toolCalls.add(<String, dynamic>{
              'name': cm['name']?.toString() ?? '',
              'args': _asMap(cm['input']) ?? <String, dynamic>{},
            });
          }
        }
        usage = _usageOf(j['usage']);
        break;

      case UpstreamProtocol.googleGenerative:
        final candidates = _asList(j['candidates']);
        if (candidates.isNotEmpty) {
          final cm = _asMap(_asMap(candidates.first)?['content']);
          if (cm != null) {
            for (final part in _asList(cm['parts'])) {
              final pm = _asMap(part);
              if (pm == null) continue;
              final t = pm['text'];
              if (t != null) {
                if (pm['thought'] == true) {
                  reasoning += t.toString();
                } else {
                  content += t.toString();
                }
              }
              final fc = _asMap(pm['functionCall']);
              if (fc != null) {
                toolCalls.add(<String, dynamic>{
                  'name': fc['name']?.toString() ?? '',
                  'args': _asMap(fc['args']) ?? <String, dynamic>{},
                });
              }
            }
          }
        }
        usage = _usageOf(j['usageMetadata']);
        break;
    }
  } catch (_) {
    // 任何形状异常都回落空值，不抛。
  }
  return <String, dynamic>{
    'content': content,
    'reasoning': reasoning,
    'tool_calls': toolCalls,
    'usage': usage,
  };
}

// ───────────────────────── 私有辅助 ─────────────────────────

String _trimBase(String base) => base.replaceAll(RegExp(r'/+$'), '');

Map<String, dynamic>? _asMap(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : null;

List<dynamic> _asList(dynamic v) => v is List ? v : const <dynamic>[];

/// 把任意消息 content（String / vision parts List / null）稳健地转成纯文本。
String _textOf(dynamic content) {
  if (content == null) return '';
  if (content is String) return content;
  if (content is List) {
    final buf = StringBuffer();
    for (final p in content) {
      if (p is String) {
        buf.write(p);
      } else {
        final pm = _asMap(p);
        if (pm != null) buf.write((pm['text'] ?? '').toString());
      }
    }
    return buf.toString();
  }
  return content.toString();
}

/// OpenAI Responses 的 input content：String 或 vision parts 都稳健转换。
List<Map<String, dynamic>> _responsesContent(
    dynamic content, String textType) {
  if (content is String) {
    return <Map<String, dynamic>>[
      <String, dynamic>{'type': textType, 'text': content}
    ];
  }
  if (content is List) {
    final out = <Map<String, dynamic>>[];
    for (final p in content) {
      if (p is String) {
        out.add(<String, dynamic>{'type': textType, 'text': p});
        continue;
      }
      final pm = _asMap(p);
      if (pm == null) continue;
      final text = pm['text'];
      if (text != null) {
        out.add(<String, dynamic>{'type': textType, 'text': text.toString()});
      } else {
        final iu = pm['image_url'] ?? pm['imageUrl'];
        if (iu != null) {
          out.add(<String, dynamic>{
            'type': 'input_image',
            'image_url': _asMap(iu)?['url'] ?? iu,
          });
        }
      }
    }
    if (out.isEmpty) {
      out.add(<String, dynamic>{'type': textType, 'text': ''});
    }
    return out;
  }
  return <Map<String, dynamic>>[
    <String, dynamic>{'type': textType, 'text': content?.toString() ?? ''}
  ];
}

/// OpenAI Chat function schema → Responses 扁平 function 声明。
List<Map<String, dynamic>> _responsesTools(List<Map<String, dynamic>> tools) {
  final out = <Map<String, dynamic>>[];
  for (final t in tools) {
    final fn = _asMap(t['function']) ?? t;
    out.add(<String, dynamic>{
      'type': 'function',
      'name': fn['name']?.toString() ?? '',
      'description': fn['description']?.toString() ?? '',
      'parameters': _asMap(fn['parameters']) ??
          <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{},
          },
    });
  }
  return out;
}

/// OpenAI Chat function schema → Anthropic Messages 工具声明。
List<Map<String, dynamic>> _anthropicTools(List<Map<String, dynamic>> tools) {
  final out = <Map<String, dynamic>>[];
  for (final t in tools) {
    final fn = _asMap(t['function']) ?? t;
    out.add(<String, dynamic>{
      'name': fn['name']?.toString() ?? '',
      'description': fn['description']?.toString() ?? '',
      'input_schema': _asMap(fn['parameters']) ??
          <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{},
          },
    });
  }
  return out;
}

/// 工具增量参数：尽力 jsonDecode，失败把原文放 `{_raw: s}`。
Map<String, dynamic> _decodeToolArgs(String s) {
  if (s.isEmpty) return <String, dynamic>{};
  try {
    final d = jsonDecode(s);
    final m = _asMap(d);
    if (m != null) return m;
  } catch (_) {
    // 落到 _raw。
  }
  return <String, dynamic>{'_raw': s};
}

/// usage 归一化：统一成 prompt_tokens / completion_tokens / total_tokens。
Map<String, dynamic> _normalizeUsage(Map<dynamic, dynamic> raw) {
  int? pick(List<String> keys) {
    for (final k in keys) {
      final v = raw[k];
      if (v is num) return v.toInt();
    }
    return null;
  }

  final prompt = pick(<String>[
        'prompt_tokens',
        'input_tokens',
        'promptTokenCount',
      ]) ??
      0;
  final completion = pick(<String>[
        'completion_tokens',
        'output_tokens',
        'candidatesTokenCount',
        'completionTokenCount',
      ]) ??
      0;
  final total = pick(<String>['total_tokens', 'totalTokenCount']) ??
      (prompt + completion);
  return <String, dynamic>{
    'prompt_tokens': prompt,
    'completion_tokens': completion,
    'total_tokens': total,
  };
}

Map<String, dynamic>? _usageOf(dynamic v) {
  final m = _asMap(v);
  return m == null ? null : _normalizeUsage(m);
}

String _errMsg(Map<String, dynamic> j) {
  final e = j['error'];
  if (e is String) return e;
  final em = _asMap(e);
  if (em != null) return (em['message'] ?? '').toString();
  return (j['message'] ?? '').toString();
}

void _applyBodyOverrides(
    Map<String, dynamic> body, Map<String, dynamic>? overrides) {
  if (overrides == null) return;
  overrides.forEach((String k, dynamic v) {
    final cur = body[k];
    if (cur is Map && v is Map) {
      body[k] = <String, dynamic>{
        ...Map<String, dynamic>.from(cur),
        ...Map<String, dynamic>.from(v),
      };
    } else {
      body[k] = v;
    }
  });
}

void _applyCustomHeaders(
    Map<String, String> headers, Map<String, String>? custom) {
  if (custom == null) return;
  custom.forEach((String k, String v) {
    final dup = headers.keys
        .where((String h) => h.toLowerCase() == k.toLowerCase())
        .toList();
    for (final h in dup) {
      headers.remove(h);
    }
    headers[k] = v;
  });
}

// ───────────────────────── SSE 分协议解码 ─────────────────────────

List<StreamEvent> _decodeOpenAIChat(Map<String, dynamic> j) {
  final events = <StreamEvent>[];
  final choices = _asList(j['choices']);
  if (choices.isNotEmpty) {
    final delta = _asMap(_asMap(choices.first)?['delta']);
    if (delta != null) {
      final c = delta['content'];
      if (c is String && c.isNotEmpty) {
        events.add(StreamEvent(kind: 'text', text: c));
      }
      final reasoning = delta['reasoning_content'] ?? delta['reasoning'];
      if (reasoning is String && reasoning.isNotEmpty) {
        events.add(StreamEvent(kind: 'reasoning', text: reasoning));
      }
      for (final tc in _asList(delta['tool_calls'])) {
        final fn = _asMap(_asMap(tc)?['function']);
        if (fn != null) {
          events.add(StreamEvent(
            kind: 'tool_call',
            toolName: fn['name']?.toString() ?? '',
            toolArgs: _decodeToolArgs(fn['arguments']?.toString() ?? ''),
          ));
        }
      }
    }
  }
  final usage = _usageOf(j['usage']);
  if (usage != null) {
    events.add(StreamEvent(kind: 'usage', usage: usage));
  }
  return events;
}

List<StreamEvent> _decodeOpenAIResponses(Map<String, dynamic> j) {
  final events = <StreamEvent>[];
  final type = j['type']?.toString() ?? '';
  switch (type) {
    case 'response.output_text.delta':
      final d = j['delta'];
      if (d is String && d.isNotEmpty) {
        events.add(StreamEvent(kind: 'text', text: d));
      }
      break;
    case 'response.reasoning_text.delta':
    case 'response.reasoning_summary_text.delta':
      final d = j['delta'];
      if (d is String && d.isNotEmpty) {
        events.add(StreamEvent(kind: 'reasoning', text: d));
      }
      break;
    case 'response.function_call_arguments.delta':
      events.add(StreamEvent(
        kind: 'tool_call',
        toolName: (j['name'] ?? j['item_id'] ?? '').toString(),
        toolArgs: _decodeToolArgs(j['delta']?.toString() ?? ''),
      ));
      break;
    case 'response.completed':
      final resp = _asMap(j['response']);
      final usage = resp == null ? null : _usageOf(resp['usage']);
      if (usage != null) {
        events.add(StreamEvent(kind: 'usage', usage: usage));
      }
      break;
    case 'error':
      events.add(StreamEvent(kind: 'error', text: _errMsg(j)));
      break;
  }
  if (type != 'response.completed') {
    final topUsage = _usageOf(j['usage']);
    if (topUsage != null) {
      events.add(StreamEvent(kind: 'usage', usage: topUsage));
    }
  }
  return events;
}

List<StreamEvent> _decodeAnthropic(Map<String, dynamic> j) {
  final events = <StreamEvent>[];
  final type = j['type']?.toString() ?? '';
  switch (type) {
    case 'content_block_delta':
      final d = _asMap(j['delta']);
      if (d != null) {
        final dt = d['type']?.toString() ?? '';
        if (dt == 'text_delta') {
          final t = d['text'];
          if (t is String && t.isNotEmpty) {
            events.add(StreamEvent(kind: 'text', text: t));
          }
        } else if (dt == 'thinking_delta') {
          final t = d['thinking'];
          if (t is String && t.isNotEmpty) {
            events.add(StreamEvent(kind: 'reasoning', text: t));
          }
        } else if (dt == 'input_json_delta') {
          events.add(StreamEvent(
            kind: 'tool_call',
            toolName: (j['name'] ?? '').toString(),
            toolArgs: _decodeToolArgs(d['partial_json']?.toString() ?? ''),
          ));
        }
      }
      break;
    case 'message_delta':
      final usage = _usageOf(j['usage']);
      if (usage != null) {
        events.add(StreamEvent(kind: 'usage', usage: usage));
      }
      break;
    case 'message_stop':
      events.add(const StreamEvent(kind: 'done'));
      break;
    case 'error':
      events.add(StreamEvent(kind: 'error', text: _errMsg(j)));
      break;
  }
  return events;
}

List<StreamEvent> _decodeGoogle(Map<String, dynamic> j) {
  final events = <StreamEvent>[];
  final candidates = _asList(j['candidates']);
  if (candidates.isNotEmpty) {
    final content = _asMap(_asMap(candidates.first)?['content']);
    if (content != null) {
      for (final part in _asList(content['parts'])) {
        final pm = _asMap(part);
        if (pm == null) continue;
        final t = pm['text'];
        if (t is String && t.isNotEmpty) {
          events.add(StreamEvent(
            kind: pm['thought'] == true ? 'reasoning' : 'text',
            text: t,
          ));
        }
        final fc = _asMap(pm['functionCall']);
        if (fc != null) {
          events.add(StreamEvent(
            kind: 'tool_call',
            toolName: fc['name']?.toString() ?? '',
            toolArgs: _asMap(fc['args']) ?? <String, dynamic>{},
          ));
        }
      }
    }
  }
  final usage = _usageOf(j['usageMetadata']);
  if (usage != null) {
    events.add(StreamEvent(kind: 'usage', usage: usage));
  }
  if (j['error'] != null) {
    events.add(StreamEvent(kind: 'error', text: _errMsg(j)));
  }
  return events;
}

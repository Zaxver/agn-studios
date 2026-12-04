/// v1.4.25：上游协议层（纯函数，无网络 / 无 IO）。
/// 统一 OpenAI Chat / OpenAI Responses / Anthropic Messages / Google Generative
/// 四种上游协议：请求构造、SSE 流事件解码、非流式响应解码。
/// 本文件只负责协议转换，主循环接线由调用方负责。
library;

import 'dart:convert';
// v1.4.34 审计 A1：Claude prompt caching TTL 档位（5m/1h）归一化。
import 'account_auth.dart' show resolveClaudeCacheControl;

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
  // v1.4.33 P1-7：可选协议增强项（不影响任何既有调用方）：
  //   previous_response_id → Responses 多轮续接
  //   anthropic_thinking   → Anthropic extended thinking 配置（Map）
  //   cache_control        → Anthropic system prompt 缓存标记（Map）
  Map<String, dynamic>? protocolOptions,
  // v1.4.34 审计 M6：厂商内置（server-side）工具声明——按协议原样追加：
  //   openaiChat: web_search_options 等 request 级键直接并入 body；
  //   anthropic:  tools 数组追加 {type:'web_search_20250305'} 等声明；
  //   google:     tools 数组追加 {googleSearch:{}} 等 grounding 声明。
  // null / 空 → 零变化（既有调用方不受影响）。
  List<Map<String, dynamic>>? serverTools,
  Map<String, dynamic>? serverToolOptions,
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
      // v1.4.34 审计 M6：request 级内置工具选项（如 web_search_options）
      if (serverToolOptions != null && serverToolOptions.isNotEmpty) {
        body.addAll(serverToolOptions);
      }
      // serverTools 声明（openai_chat 无此协议级数组语义，作为 tools 追加）
      if (serverTools != null && serverTools.isNotEmpty) {
        final cur = (body['tools'] as List?) ?? const [];
        body['tools'] = [...cur, ...serverTools];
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
      if (hasToolRound(messages)) {
        // v1.4.33 P1-7：多轮工具调用 → Responses 原生 function_call /
        // function_call_output 项（此前把 role:'tool' 当 input_text 塞进 input，
        // 上游无法把结果与调用配对，多轮工具链直接断）。
        for (final m in messages) {
          final role = m['role']?.toString() ?? 'user';
          if (role == 'tool' && m['tool_call_id'] != null) {
            input.add(<String, dynamic>{
              'type': 'function_call_output',
              'call_id': m['tool_call_id'].toString(),
              'output': _textOf(m['content']),
            });
            continue;
          }
          final calls = _toolCallsOf(m);
          final textType = (role == 'assistant' || role == 'model')
              ? 'output_text'
              : 'input_text';
          if (calls.isNotEmpty) {
            // 审计 2026-11 bug #3：assistant 同一消息可同时带 content（文本/
            // 图片）与 tool_calls，此前 continue 直接丢弃 content —— 图片静默
            // 消失。先把有实质内容的消息项发出，再发 function_call 项，与
            // Responses 输入模型一致（普通对话路径 _responsesContent 保留，
            // 此处对齐）。content 为 null/空串时不额外产生空项（零回归）。
            final contentParts = _responsesContent(m['content'], textType);
            final hasSubstance = contentParts.any((p) =>
                (p['text'] != null && p['text'].toString().isNotEmpty) ||
                p['type'] == 'input_image');
            if (hasSubstance) {
              input.add(<String, dynamic>{
                'role': 'assistant',
                'content': contentParts,
              });
            }
            for (final c in calls) {
              input.add(<String, dynamic>{
                'type': 'function_call',
                'call_id': c['id'] as String,
                'name': c['name'] as String,
                'arguments': _argsToString(c['arguments']),
              });
            }
            continue;
          }
          input.add(<String, dynamic>{
            'role': role,
            'content': _responsesContent(m['content'], textType),
          });
        }
      } else {
        // 普通对话：逐字保持 v1.4.25 旧行为。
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
      // v1.4.34 审计 M6：Responses 协议 request 级工具选项（如 web_search）。
      if (serverToolOptions != null && serverToolOptions.isNotEmpty) {
        body.addAll(serverToolOptions);
      }
      final prevId = protocolOptions?['previous_response_id'];
      if (prevId is String && prevId.isNotEmpty) {
        body['previous_response_id'] = prevId;
      }
      // v5 审计 P2-34：effort 档位（六档）→ 顶层 reasoning.effort
      // （Responses API 官方推理参数键）。经 protocolOptions.openai_responses_effort
      // 注入；用户显式 reasoning（bodyOverrides 深合并）优先。
      final respEffort = protocolOptions?['openai_responses_effort'];
      if (respEffort is String && respEffort.isNotEmpty) {
        final cur = body['reasoning'];
        final merged = cur is Map
            ? <String, dynamic>{...Map<String, dynamic>.from(cur)}
            : <String, dynamic>{};
        merged['effort'] = respEffort;
        body['reasoning'] = merged;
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
      if (hasToolRound(messages)) {
        // v1.4.33 P1-7：assistant.tool_calls → tool_use blocks，
        // role:'tool' → tool_result blocks（并入紧随其后的 user turn）。
        // 连续多条 tool 结果合并为一个 user 消息，符合 Anthropic 交替轮次要求。
        List<Map<String, dynamic>>? pendingToolResults;
        void flushToolResults() {
          final pending = pendingToolResults;
          if (pending != null && pending.isNotEmpty) {
            anthMessages.add(<String, dynamic>{
              'role': 'user',
              'content': pending,
            });
          }
          pendingToolResults = null;
        }

        for (final m in messages) {
          final role = m['role']?.toString() ?? 'user';
          if (role == 'system' || role == 'developer') {
            sysParts.add(_textOf(m['content']));
            continue;
          }
          if (role == 'tool') {
            pendingToolResults ??= <Map<String, dynamic>>[];
            pendingToolResults!.add(<String, dynamic>{
              'type': 'tool_result',
              'tool_use_id': (m['tool_call_id'] ?? '').toString(),
              'content': _textOf(m['content']),
            });
            continue;
          }
          if (role == 'user' || role == 'assistant') {
            flushToolResults();
            final blocks = _anthropicBlocks(m['content']);
            final calls = _toolCallsOf(m);
            for (final c in calls) {
              blocks.add(<String, dynamic>{
                'type': 'tool_use',
                'id': c['id'] as String,
                'name': c['name'] as String,
                'input': _argsToMap(c['arguments']),
              });
            }
            if (blocks.isEmpty) {
              blocks.add(<String, dynamic>{'type': 'text', 'text': ''});
            }
            anthMessages.add(<String, dynamic>{'role': role, 'content': blocks});
          }
        }
        flushToolResults();
      } else {
        // 普通对话：逐字保持 v1.4.25 旧行为（system 抽取、tool 剥离、
        // content 原样透传），不影响既有测试与常规聊天。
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
      // v1.4.34 审计 M6：server tools（web_search_20250305 等）追加到 tools 数组
      if (serverTools != null && serverTools.isNotEmpty) {
        final cur = (body['tools'] as List?) ?? const [];
        body['tools'] = [...cur, ...serverTools];
      }
      final thinking = protocolOptions?['anthropic_thinking'];
      if (thinking is Map) {
        body['thinking'] = Map<String, dynamic>.from(thinking);
      }
      // v5 审计 P2-34：effort 档位（v5 P2-35 六档）经 protocolOptions 注入——
      // 用户会话 effort / 模型级 thinking_level 非 off 时，把 effortProtocolOptions
      // 产出的 {type:'enabled', budget_tokens:N} 写进 thinking。
      // 注意优先级：显式 anthropic_thinking（用户/账号直连协议选项）优先，
      // effort 档位仅作补充（已存在 thinking 键时不覆盖）。
      if (body['thinking'] == null) {
        final effortThinking = protocolOptions?['effort_thinking'];
        if (effortThinking is Map) {
          body['thinking'] = Map<String, dynamic>.from(effortThinking);
        }
      }
      final cacheControlRaw = protocolOptions?['cache_control'];
      // v1.4.34 审计 A1：TTL 档位支持——'5m'/'1h' 字符串或
      // {ttl: '5m'} 简写经 resolveClaudeCacheControl 归一化为完整
      // {type: ephemeral, ttl: ...}；已是完整 Map 则原样使用。
      final cacheControl = cacheControlRaw is Map && cacheControlRaw['type'] != null
          ? cacheControlRaw
          : resolveClaudeCacheControl(cacheControlRaw);
      if (cacheControl is Map) {
        if (sysParts.isNotEmpty) {
          // Anthropic 只对 block 形式的 system 支持 cache_control。
          body['system'] = <Map<String, dynamic>>[
            <String, dynamic>{
              'type': 'text',
              'text': sysParts.join('\n'),
              'cache_control': Map<String, dynamic>.from(cacheControl),
            },
          ];
        } else if (anthMessages.isNotEmpty) {
          // 审计 2026-11 bug #2：此前消息无 system 段时 cache_control 被静默
          // 丢弃。Anthropic prompt caching 语义：cache_control 标记在哪个内容
          // 块，该块及之前的全部前缀入缓存。无 system 时把标记应用到最后一
          // 条消息的最后一个内容块（工具轮下通常是末尾 tool_result 块，正是
          // 长上下文缓存的推荐锚点）。深拷贝消息，不污染调用方数据。
          final lastIdx = anthMessages.length - 1;
          final last = anthMessages[lastIdx];
          final content = last['content'];
          if (content is String) {
            anthMessages[lastIdx] = <String, dynamic>{
              'role': last['role'],
              'content': <Map<String, dynamic>>[
                <String, dynamic>{
                  'type': 'text',
                  'text': content,
                  'cache_control': Map<String, dynamic>.from(cacheControl),
                },
              ],
            };
          } else if (content is List && content.isNotEmpty) {
            final blocks = content
                .map((b) => b is Map ? Map<String, dynamic>.from(b) : b)
                .toList();
            if (blocks.last is Map) {
              blocks[blocks.length - 1] = <String, dynamic>{
                ...blocks.last as Map<String, dynamic>,
                'cache_control': Map<String, dynamic>.from(cacheControl),
              };
              anthMessages[lastIdx] = <String, dynamic>{
                'role': last['role'],
                'content': blocks,
              };
            }
          }
        }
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
      final sysParts = <String>[];
      if (hasToolRound(messages)) {
        // v1.4.33 P1-7：system 抽到 systemInstruction；assistant.tool_calls →
        // functionCall parts；role:'tool' → functionResponse parts；
        // image_url → inlineData。否则 Gemini 模型既不会发起工具调用，
        // 也收不到工具结果，多轮工具链完全断。
        for (final m in messages) {
          final role = m['role']?.toString() ?? 'user';
          if (role == 'system' || role == 'developer') {
            sysParts.add(_textOf(m['content']));
            continue;
          }
          final parts = <Map<String, dynamic>>[];
          if (role == 'tool') {
            parts.add(<String, dynamic>{
              'functionResponse': <String, dynamic>{
                'name': (m['name'] ?? m['tool_call_id'] ?? '').toString(),
                'response': <String, dynamic>{
                  'output': _textOf(m['content']),
                },
              },
            });
          } else {
            parts.addAll(_googleParts(m['content']));
            for (final c in _toolCallsOf(m)) {
              parts.add(<String, dynamic>{
                'functionCall': <String, dynamic>{
                  'name': c['name'] as String,
                  'args': _argsToMap(c['arguments']),
                },
              });
            }
          }
          if (parts.isEmpty) {
            parts.add(<String, dynamic>{'text': ''});
          }
          contents.add(<String, dynamic>{
            'role': (role == 'assistant' || role == 'model') ? 'model' : 'user',
            'parts': parts,
          });
        }
      } else {
        // 普通对话：逐字保持 v1.4.25 旧行为。
        for (final m in messages) {
          final role = m['role']?.toString() ?? 'user';
          contents.add(<String, dynamic>{
            'role': (role == 'assistant' || role == 'model') ? 'model' : 'user',
            'parts': <Map<String, dynamic>>[
              <String, dynamic>{'text': _textOf(m['content'])}
            ],
          });
        }
      }
      body = <String, dynamic>{
        'contents': contents,
        'generationConfig': <String, dynamic>{
          'temperature': temperature,
          'maxOutputTokens': maxTokens,
        },
      };
      if (sysParts.isNotEmpty) {
        body['systemInstruction'] = <String, dynamic>{
          'parts': <Map<String, dynamic>>[
            <String, dynamic>{'text': sysParts.join('\n')},
          ],
        };
      }
      // 无条件补齐 tools：此前整个 Gemini case 没有 body['tools']，
      // 模型永远不会发起 functionCall。
      if (tools != null && tools.isNotEmpty) {
        body['tools'] = <Map<String, dynamic>>[
          <String, dynamic>{'functionDeclarations': _googleTools(tools)},
        ];
      }
      // v5 审计 P2-34：effort 档位（六档）→ generationConfig.thinkingConfig.thinkingBudget
      // （Gemini 3 / thinkingBudget 模型）。经 protocolOptions.gemini_thinking_budget
      // 注入；用户显式 thinkingConfig（bodyOverrides 深合并）优先于档位缺省。
      final geminiBudget = protocolOptions?['gemini_thinking_budget'];
      if (geminiBudget is int && geminiBudget > 0) {
        final gc = (body['generationConfig'] as Map<String, dynamic>? ?? const {})
            as Map;
        final cur = gc['thinkingConfig'];
        final merged = cur is Map
            ? <String, dynamic>{...Map<String, dynamic>.from(cur)}
            : <String, dynamic>{};
        merged['thinkingBudget'] = geminiBudget;
        body['generationConfig'] = <String, dynamic>{...gc, 'thinkingConfig': merged};
      }
      // v1.4.34 审计 M6：Gemini server tools（googleSearch 等）追加到 tools 数组
      if (serverTools != null && serverTools.isNotEmpty) {
        final cur = (body['tools'] as List?) ?? const [];
        body['tools'] = [...cur, ...serverTools];
      }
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
/// v5 审计 P2-34：思考档位（effort / 模型级 thinking_level）多协议映射。
///
/// 接线前：builtinOverrides 仅在 openaiChat 协议注入 reasoning_effort，
/// 其余三协议（Responses / Anthropic / Gemini）下用户切档位完全无效——
/// 档位只改 UI 不改请求（假开关语义）。
///
/// 接线后（纯函数，无 IO；调用方按协议取键）：
/// - openaiChat     → 顶层 reasoning_effort（既有行为，经 builtinOverrides）
/// - openaiResponses→ 顶层 reasoning.effort（Responses API 官方键）
/// - anthropic      → protocolOptions.anthropic_thinking（既有消费位
///                    provider_spec.dart:321-323）：
///                      off  → {type:'off'}（显式关思考，不省略键）
///                      low  → {type:'enabled', budget_tokens:1024}
///                      medium→ {type:'enabled', budget_tokens:2048}
///                      high → {type:'enabled', budget_tokens:8192}
///                      xhigh→ {type:'enabled', budget_tokens:16384}
///                      max  → {type:'enabled', budget_tokens:32768}
///                    预算值对照 RikkaHub Reasoning.kt（1000/2000/8000/
///                    16000/32000 量级取 2 的幂，档间差恒 ≥2×）。
/// - gemini         → generationConfig.thinkingConfig.thinkingBudget
///                    （0=关；512/1024/2048/4096/8192 对应六档，
///                    与滑条 kEffortLevels 六档一一对应）。
///
/// 输入 'off' / null / 未知值 → 返回空 Map（调用方零注入，零回归）。
/// 输出 Map 直接并入 protocolOptions（与既有 anthropic_thinking /
/// cache_control 键合并，不覆盖用户显式配置）。
Map<String, dynamic> effortProtocolOptions({
  required UpstreamProtocol protocol,
  String? effort,
}) {
  if (effort == null || effort == 'off' || effort.isEmpty) return const {};
  const anthropicBudget = <String, int>{
    'low': 1024,
    'medium': 2048,
    'high': 8192,
    'xhigh': 16384,
    'max': 32768,
  };
  const geminiBudget = <String, int>{
    'low': 512,
    'medium': 1024,
    'high': 2048,
    'xhigh': 4096,
    'max': 8192,
  };
  switch (protocol) {
    case UpstreamProtocol.openaiChat:
      // openaiChat 走 builtinOverrides 既有 reasoning_effort 注入，
      // 不经 protocolOptions（避免双写）。
      return const {};
    case UpstreamProtocol.openaiResponses:
      // 未知档位不注入（与 anthropic/gemini 一致：任何非法输入零注入）。
      const responsesKnown = ['low', 'medium', 'high', 'xhigh', 'max'];
      if (!responsesKnown.contains(effort)) return const {};
      return <String, dynamic>{
        'openai_responses_effort': effort,
      };
    case UpstreamProtocol.anthropicMessages:
      final b = anthropicBudget[effort];
      if (b == null) return const {};
      return <String, dynamic>{
        'anthropic_thinking': <String, dynamic>{
          'type': 'enabled',
          'budget_tokens': b,
        },
      };
    case UpstreamProtocol.googleGenerative:
      final b = geminiBudget[effort];
      if (b == null) return const {};
      return <String, dynamic>{
        'gemini_thinking_budget': b,
      };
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

// ─────────── v1.4.33 P1-7：多轮工具结果映射（按消息内容分流） ───────────
//
// 主循环工具轮的消息形状（见 llm.dart:1486 / token_estimator.dart:278）：
//   {'role':'assistant', 'content':..., 'tool_calls':[
//      {'id':..., 'type':'function', 'function':{'name':..., 'arguments': Map}}]}
//   {'role':'tool', 'tool_call_id':..., 'content': 'result'}
// 内部模型是 OpenAI Chat 风格。v1.4.25 之前只有 OpenAI Chat 原生可用，
// Responses / Anthropic / Gemini 会把 role:'tool' 丢弃或塞错位置，导致
// 切成这三种协议后「多轮工具调用直接断链」。
//
// 设计约束（G4 别修坏）：仅当 messages 里确实存在工具轮结构时才启用新映射；
// 普通对话（大量既有测试与常规聊天）逐字保持 v1.4.25 旧行为，断言不变。

/// 是否存在真实工具轮（assistant 带 tool_calls，或 tool 消息带 tool_call_id）。
bool hasToolRound(List<Map<String, dynamic>> messages) {
  for (final m in messages) {
    final tc = m['tool_calls'];
    if (tc is List && tc.isNotEmpty) return true;
    if (m['role']?.toString() == 'tool' && m['tool_call_id'] != null) {
      return true;
    }
  }
  return false;
}

/// 把 OpenAI function.arguments（可能是 Map 或 JSON 字符串）稳健地转成字符串。
String _argsToString(dynamic a) {
  if (a == null) return '{}';
  if (a is String) return a;
  try {
    return jsonEncode(a);
  } catch (_) {
    return '{}';
  }
}

/// 把 OpenAI function.arguments 稳健地转成 Map（Gemini args / Anthropic input）。
Map<String, dynamic> _argsToMap(dynamic a) {
  if (a is Map) return Map<String, dynamic>.from(a);
  if (a is String) {
    final m = _decodeToolArgs(a);
    m.remove('_raw');
    return m;
  }
  return <String, dynamic>{};
}

/// 从 assistant 的 tool_calls 里取出归一化的 function 描述列表。
List<Map<String, dynamic>> _toolCallsOf(Map<String, dynamic> m) {
  final tc = m['tool_calls'];
  if (tc is! List) return const <Map<String, dynamic>>[];
  final out = <Map<String, dynamic>>[];
  for (final raw in tc) {
    final t = _asMap(raw);
    if (t == null) continue;
    final fn = _asMap(t['function']) ?? t;
    out.add(<String, dynamic>{
      'id': (t['id'] ?? '').toString(),
      'name': fn['name']?.toString() ?? '',
      'arguments': fn['arguments'],
    });
  }
  return out;
}

/// Anthropic content：把 OpenAI 的 text / image_url 转成 Anthropic blocks，
/// 绝不把 OpenAI 的 image_url 数组原样透传（会导致 400）。
List<Map<String, dynamic>> _anthropicBlocks(dynamic content) {
  final out = <Map<String, dynamic>>[];
  if (content is String) {
    if (content.isNotEmpty) out.add(<String, dynamic>{'type': 'text', 'text': content});
    return out;
  }
  if (content is List) {
    for (final p in content) {
      if (p is String) {
        out.add(<String, dynamic>{'type': 'text', 'text': p});
        continue;
      }
      final pm = _asMap(p);
      if (pm == null) continue;
      if (pm['text'] != null) {
        out.add(<String, dynamic>{'type': 'text', 'text': pm['text'].toString()});
        continue;
      }
      final iu = pm['image_url'] ?? pm['imageUrl'];
      if (iu != null) {
        final url = (_asMap(iu)?['url'] ?? iu).toString();
        final src = _anthropicImageSource(url);
        if (src != null) {
          out.add(<String, dynamic>{'type': 'image', 'source': src});
        }
      }
    }
    return out;
  }
  if (content != null) {
    out.add(<String, dynamic>{'type': 'text', 'text': content.toString()});
  }
  return out;
}

/// data:image/...;base64,xxx → base64 source；http(s) → url source；否则 null。
Map<String, dynamic>? _anthropicImageSource(String url) {
  final m = RegExp(r'^data:(image/[A-Za-z0-9.+-]+);base64,(.+)$').firstMatch(url);
  if (m != null) {
    return <String, dynamic>{
      'type': 'base64',
      'media_type': m.group(1),
      'data': m.group(2),
    };
  }
  if (url.startsWith('http://') || url.startsWith('https://')) {
    return <String, dynamic>{'type': 'url', 'url': url};
  }
  return null;
}

/// Gemini parts：text → {text}，image_url(data base64) → {inlineData}。
List<Map<String, dynamic>> _googleParts(dynamic content) {
  final out = <Map<String, dynamic>>[];
  if (content is String) {
    if (content.isNotEmpty) out.add(<String, dynamic>{'text': content});
    return out;
  }
  if (content is List) {
    for (final p in content) {
      if (p is String) {
        out.add(<String, dynamic>{'text': p});
        continue;
      }
      final pm = _asMap(p);
      if (pm == null) continue;
      if (pm['text'] != null) {
        out.add(<String, dynamic>{'text': pm['text'].toString()});
        continue;
      }
      final iu = pm['image_url'] ?? pm['imageUrl'];
      if (iu != null) {
        final url = (_asMap(iu)?['url'] ?? iu).toString();
        final m = RegExp(r'^data:(image/[A-Za-z0-9.+-]+);base64,(.+)$')
            .firstMatch(url);
        if (m != null) {
          out.add(<String, dynamic>{
            'inlineData': <String, dynamic>{
              'mimeType': m.group(1),
              'data': m.group(2),
            },
          });
        }
      }
    }
    return out;
  }
  if (content != null) {
    out.add(<String, dynamic>{'text': content.toString()});
  }
  return out;
}

/// OpenAI function schema → Gemini functionDeclarations。
List<Map<String, dynamic>> _googleTools(List<Map<String, dynamic>> tools) {
  final out = <Map<String, dynamic>>[];
  for (final t in tools) {
    final fn = _asMap(t['function']) ?? t;
    out.add(<String, dynamic>{
      'name': fn['name']?.toString() ?? '',
      'description': fn['description']?.toString() ?? '',
      'parameters': _asMap(fn['parameters']) ??
          <String, dynamic>{'type': 'object', 'properties': <String, dynamic>{}},
    });
  }
  return out;
}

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

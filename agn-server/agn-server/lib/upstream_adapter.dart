/// v1.4.25：非 OpenAI-chat 协议的 SSE 事件 → OpenAI delta 行适配器。
///
/// llm.dart 现有的 SSE 解析循环只认 `choices[0].delta.{content,reasoning_content,
/// tool_calls}` 与顶层 `usage`。为了接入 Responses / Anthropic / Gemini 原生上游
/// 而又不重写整条解析链路，这里把 [decodeUpstreamChunk] 产出的事件翻译成
/// 等价的 OpenAI 风格 `data: {...}` 行，原循环零改动即可复用。
library;

import 'dart:convert';

import 'provider_spec.dart';

/// 把上游 SSE 行流适配成 OpenAI Chat Completions 风格的行流。
/// OpenAI chat 协议原样透传；其它协议逐事件翻译。任何解析异常都跳过该行，
/// 绝不把异常抛进主循环（失败内容保留由 llm.dart 既有逻辑负责）。
Stream<String> adaptSseLines(
    Stream<String> lines, UpstreamProtocol protocol) async* {
  if (protocol == UpstreamProtocol.openaiChat) {
    yield* lines;
    return;
  }
  var toolIndex = 0;
  await for (final line in lines) {
    if (!line.startsWith('data:')) {
      // event: / id: / retry: 等行透传（主循环会跳过非 data: 行）
      yield line;
      continue;
    }
    final data = line.substring(5).trim();
    if (data == '[DONE]') {
      yield 'data: [DONE]';
      continue;
    }
    final List<StreamEvent> events;
    try {
      events = decodeUpstreamChunk(protocol, data);
    } catch (_) {
      continue;
    }
    for (final ev in events) {
      switch (ev.kind) {
        case 'text':
          if (ev.text.isNotEmpty) {
            yield 'data: ${jsonEncode(<String, dynamic>{
                  'choices': [
                    {
                      'delta': <String, dynamic>{'content': ev.text}
                    }
                  ]
                })}';
          }
          break;
        case 'reasoning':
          if (ev.text.isNotEmpty) {
            yield 'data: ${jsonEncode(<String, dynamic>{
                  'choices': [
                    {
                      'delta': <String, dynamic>{
                        'reasoning_content': ev.text
                      }
                    }
                  ]
                })}';
          }
          break;
        case 'tool_call':
          final args = ev.toolArgs;
          final argStr = args == null
              ? ''
              : (args.containsKey('_raw')
                  ? args['_raw'].toString()
                  : jsonEncode(args));
          final hasName = ev.toolName != null && ev.toolName!.isNotEmpty;
          final int idx;
          if (hasName) {
            idx = toolIndex++;
          } else {
            idx = toolIndex == 0 ? 0 : toolIndex - 1;
          }
          final fn = <String, dynamic>{
            if (hasName) 'name': ev.toolName,
            if (argStr.isNotEmpty) 'arguments': argStr,
          };
          yield 'data: ${jsonEncode(<String, dynamic>{
                'choices': [
                  {
                    'delta': <String, dynamic>{
                      'tool_calls': [
                        <String, dynamic>{
                          'index': idx,
                          if (hasName) 'id': 'call_$idx',
                          'type': 'function',
                          'function': fn,
                        }
                      ]
                    }
                  }
                ]
              })}';
          break;
        case 'usage':
          if (ev.usage != null) {
            yield 'data: ${jsonEncode(<String, dynamic>{
                  'usage': ev.usage,
                  'choices': <dynamic>[],
                })}';
          }
          break;
        case 'done':
          yield 'data: [DONE]';
          break;
        case 'error':
          // 主循环对 choices 为空的 chunk 会 continue；把错误写成 usage 行之外
          // 的可见形式由 llm.dart 的断流标注兜底，这里只保证不抛。
          yield 'data: ${jsonEncode(<String, dynamic>{
                'error': <String, dynamic>{'message': ev.text},
                'choices': <dynamic>[],
              })}';
          break;
      }
    }
  }
}

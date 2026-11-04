/// AGN —— 本地假 OpenAI 提供商（冒烟测试用）
///
/// 用途：在没有真实大模型 Key 的情况下，验证「App → agn-server → 上游」
/// 全链路（含流式输出与工具调用）是否真的打通。
///
/// 运行：dart run tools/fake_provider.dart [port]   （默认 8888）
/// 在 App 里：API Key 页 → 添加提供商「本地假上游」，base 填
///            http://<本机局域网IP>:8888/v1（手机不可填 127.0.0.1）
///            然后添加下面 5 个 Key 中的任意几个即可。
///
/// 预置 Key（全部被信任）：
///   sk-fake-0001 … sk-fake-0005
/// 未知 Key 返回 401，可用于验证 Key 轮换 / 冷却 / 回退。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _keys = {
  'sk-fake-0001',
  'sk-fake-0002',
  'sk-fake-0003',
  'sk-fake-0004',
  'sk-fake-0005',
};

Future<void> main(List<String> args) async {
  final port = int.tryParse(args.isNotEmpty ? args[0] : '') ?? 8888;
  final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
  print('AGN 假上游已启动: http://<本机IP>:$port/v1');
  print('  接口: POST /v1/chat/completions   GET /v1/models');
  print('  受信任 Key: ${_keys.join(', ')}');

  await for (final req in server) {
    try {
      await _handle(req);
    } catch (e, st) {
      // 单请求出错不影响后续：进程必须活着（真上游同样不该因此退出）
      print('请求处理出错: $e\n$st');
      try {
        req.response
          ..statusCode = 500
          ..headers.contentType = ContentType.json
          ..add(utf8.encode(jsonEncode({'error': '$e'})))
          ..close();
      } catch (_) {}
    }
  }
}

/// 写 SSE 数据行（显式 UTF-8，避免 latin1 编码中文崩溃）
void _sse(HttpResponse r, Map<String, dynamic> payload) {
  r.add(utf8.encode('data: ${jsonEncode(payload)}\n\n'));
}

Future<void> _handle(HttpRequest req) async {
  final path = req.uri.path;
  if (path.endsWith('/models')) {
    req.response
      ..headers.contentType = ContentType.json
      ..add(utf8.encode(jsonEncode({
        'object': 'list',
        'data': [
          {'id': 'fake-gpt', 'object': 'model', 'owned_by': 'agn-local'},
        ],
      })))
      ..close();
    return;
  }
  if (!path.endsWith('/chat/completions')) {
    req.response
      ..statusCode = 404
      ..headers.contentType = ContentType.json
      ..add(utf8.encode(jsonEncode({'error': 'not found'})))
      ..close();
    return;
  }

  final auth = req.headers.value('authorization') ?? '';
  final key = auth.startsWith('Bearer ') ? auth.substring(7).trim() : '';
  if (!_keys.contains(key)) {
    req.response
      ..statusCode = 401
      ..headers.contentType = ContentType.json
      ..add(utf8.encode(jsonEncode({
        'error': {'message': 'invalid api key: $key'}
      })))
      ..close();
    return;
  }

  final raw = await utf8.decoder.bind(req).join();
  final body = jsonDecode(raw) as Map<String, dynamic>;
  final msgs = (body['messages'] as List?) ?? const [];
  final lastContent = msgs.isEmpty
      ? ''
      : ((msgs.last as Map)['content'] ?? '').toString();
  final hasTools = (body['tools'] as List?)?.isNotEmpty == true;
  final alreadyTooled = msgs.any((m) => (m as Map)['role'] == 'tool');
  final stream = body['stream'] == true;

  // —— 第一轮：需要工具 → 返回 tool_calls（增量 arguments）——
  if (hasTools && !alreadyTooled && _needsTool(lastContent)) {
    final cmd = RegExp(r'(ls|cat|echo|pwd|文件|目录)').hasMatch(lastContent)
        ? 'ls -la'
        : 'echo "Hello from AGN fake provider"';
    if (stream) {
      req.response.headers
          .set('content-type', 'text/event-stream; charset=utf-8');
      _sse(req.response, {
        'choices': [
          {
            'index': 0,
            'delta': {
              'role': 'assistant',
              'tool_calls': [
                {
                  'index': 0,
                  'id': 'call-1',
                  'type': 'function',
                  'function': {'name': 'terminal', 'arguments': ''},
                },
              ],
            },
          }
        ],
      });
      await req.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final args = jsonEncode({'command': cmd});
      for (var i = 0; i < args.length; i += 12) {
        final end = i + 12 > args.length ? args.length : i + 12;
        _sse(req.response, {
          'choices': [
            {
              'index': 0,
              'delta': {
                'tool_calls': [
                  {'index': 0, 'function': {'arguments': args.substring(i, end)}},
                ],
              },
            }
          ],
        });
        await req.response.flush();
      }
      req.response.add(utf8.encode('data: [DONE]\n\n'));
    } else {
      req.response
        ..headers.contentType = ContentType.json
        ..add(utf8.encode(jsonEncode({
          'choices': [
            {
              'index': 0,
              'message': {
                'role': 'assistant',
                'content': null,
                'tool_calls': [
                  {
                    'id': 'call-1',
                    'type': 'function',
                    'function': {
                      'name': 'terminal',
                      'arguments': jsonEncode({'command': cmd}),
                    },
                  },
                ],
              },
              'finish_reason': 'tool_calls',
            }
          ],
        })));
    }
    await req.response.close();
    return;
  }

  // —— 最终轮：流式输出文本 ——
  final reply = alreadyTooled
      ? '工具已执行完毕，这是基于工具输出给出的最终回答 ✓'
      : '这是本地假上游（$key）返回的流式回复 ✓';

  if (stream) {
    req.response.headers
        .set('content-type', 'text/event-stream; charset=utf-8');
    for (var i = 0; i < reply.length; i += 6) {
      final end = i + 6 > reply.length ? reply.length : i + 6;
      _sse(req.response, {
        'choices': [
          {'index': 0, 'delta': {'content': reply.substring(i, end)}}
        ],
      });
      await req.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    _sse(req.response, {
      'choices': [
        {'index': 0, 'delta': {}}
      ],
      'usage': {
        'prompt_tokens': 24,
        'completion_tokens': reply.length,
        'total_tokens': reply.length + 24,
      },
    });
    req.response.add(utf8.encode('data: [DONE]\n\n'));
  } else {
    req.response
      ..headers.contentType = ContentType.json
      ..add(utf8.encode(jsonEncode({
        'choices': [
          {
            'index': 0,
            'message': {'role': 'assistant', 'content': reply},
            'finish_reason': 'stop',
          }
        ],
        'usage': {
          'prompt_tokens': 24,
          'completion_tokens': reply.length,
          'total_tokens': reply.length + 24,
        },
      })));
  }
  await req.response.close();
}

bool _needsTool(String q) {
  final s = q.toLowerCase();
  return s.contains('工具') ||
      s.contains('命令') ||
      s.contains('目录') ||
      s.contains('文件') ||
      s.contains('ls') ||
      s.contains('cat') ||
      s.contains('tool');
}

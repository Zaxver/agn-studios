// v1.4.34 · 审计 2026-11 bug #2/#3 回归：Anthropic cache_control 与
// Responses 工具轮多模态内容保留。
//
// 断点（深度功能审计报告 §四.2 / §四.3）：
//   bug #2：provider_spec.dart cache_control 仅在 sysParts 非空时写入，
//           消息无 system 段时缓存标记被静默丢弃（与 Anthropic prompt
//           caching 语义不符）。
//   bug #3：Responses 工具轮分支遇 assistant.tool_calls 直接 continue，
//           同一消息的 content（文本/图片）被静默丢弃（图片消失）。
//
// 本测试验证：
//   1) bug #2：无 system 时 cache_control 应用到末条消息末块
//      （长上下文缓存推荐锚点），有 system 时行为不变（零回归）；
//   2) bug #3：assistant 同消息携带 content + tool_calls 时
//      先发 assistant content 项再发 function_call 项，图片不丢；
//   3) content 为 null / 空串时不产生空 content 项（零回归）。
library;

import 'dart:convert';

import 'package:agn_server/provider_spec.dart';
import 'package:test/test.dart';

Map<String, dynamic> _body(UpstreamRequestSpec s) =>
    Map<String, dynamic>.from(jsonDecode(s.body) as Map);

const Map<String, dynamic> kFnSchema = <String, dynamic>{
  'type': 'function',
  'function': <String, dynamic>{
    'name': 'read_file',
    'description': '读取文件',
    'parameters': <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'path': <String, dynamic>{'type': 'string'},
      },
    },
  },
};

/// 无 system 段的一轮工具对话：user 提问 → assistant 调用 → tool 结果。
List<Map<String, dynamic>> _toolRoundNoSystem() => <Map<String, dynamic>>[
      <String, dynamic>{'role': 'user', 'content': '读一下 a.txt'},
      <String, dynamic>{
        'role': 'assistant',
        'content': null,
        'tool_calls': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'call_1',
            'type': 'function',
            'function': <String, dynamic>{
              'name': 'read_file',
              'arguments': <String, dynamic>{'path': 'a.txt'},
            },
          },
        ],
      },
      <String, dynamic>{
        'role': 'tool',
        'tool_call_id': 'call_1',
        'content': '文件内容：hello',
      },
    ];

void main() {
  group('bug #2：Anthropic cache_control 无 system 时不再静默丢弃', () {
    test('D1 工具轮无 system：cache_control 落到末条消息末块', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-x',
        messages: _toolRoundNoSystem(),
        stream: false,
        tools: <Map<String, dynamic>>[kFnSchema],
        protocolOptions: <String, dynamic>{
          'cache_control': <String, dynamic>{'type': 'ephemeral'},
        },
      );
      final b = _body(s);
      expect(b['system'], isNull, reason: '无 system 消息时不应伪造 system');
      final ms = b['messages'] as List<dynamic>;
      expect(ms, isNotEmpty);
      final last = Map<String, dynamic>.from(ms.last as Map);
      final blocks = (last['content'] as List<dynamic>).cast<Map<String, dynamic>>();
      final lastBlock = blocks.last;
      expect(lastBlock['type'], 'tool_result', reason: '末块应为 tool_result');
      expect((lastBlock['cache_control'] as Map)['type'], 'ephemeral');
    });

    test('D2 有 system（普通对话）时行为不变，零回归', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-x',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'system', 'content': '你是助手'},
          <String, dynamic>{'role': 'user', 'content': '你好'},
        ],
        stream: false,
        protocolOptions: <String, dynamic>{
          'cache_control': <String, dynamic>{'type': 'ephemeral'},
        },
      );
      final b = _body(s);
      // 既有行为：system 块带 cache_control
      expect((b['system'] as List).first['cache_control']['type'], 'ephemeral');
      // 用户消息不受影响
      final ms = b['messages'] as List<dynamic>;
      final blocks = (ms.first as Map)['content'];
      if (blocks is List) {
        expect((blocks.last as Map)['cache_control'], isNull);
      } else {
        expect(blocks, '你好');
      }
    });

    test('D3 无 system 且末条消息 content 为字符串：块化 + 缓存标记', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-x',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': '你好'},
        ],
        stream: false,
        protocolOptions: <String, dynamic>{
          'cache_control': <String, dynamic>{'type': 'ephemeral'},
        },
      );
      final b = _body(s);
      final ms = b['messages'] as List<dynamic>;
      final last = Map<String, dynamic>.from(ms.last as Map);
      final blocks = (last['content'] as List<dynamic>).cast<Map<String, dynamic>>();
      expect(blocks.single['type'], 'text');
      expect(blocks.single['text'], '你好');
      expect((blocks.single['cache_control'] as Map)['type'], 'ephemeral');
    });
  });

  group('bug #3：Responses 工具轮 assistant content 不再丢弃', () {
    test('D4 同消息文本 + tool_calls：先 content 项后 function_call 项', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiResponses,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': '看一下这张图再读文件'},
          <String, dynamic>{
            'role': 'assistant',
            'content': <Map<String, dynamic>>[
              <String, dynamic>{'type': 'text', 'text': '我先看图'},
              <String, dynamic>{
                'type': 'image_url',
                'image_url': <String, dynamic>{
                  'url': 'data:image/png;base64,QUJD',
                },
              },
            ],
            'tool_calls': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'call_1',
                'type': 'function',
                'function': <String, dynamic>{
                  'name': 'read_file',
                  'arguments': <String, dynamic>{'path': 'a.txt'},
                },
              },
            ],
          },
          <String, dynamic>{
            'role': 'tool',
            'tool_call_id': 'call_1',
            'content': '文件内容：hello',
          },
        ],
        stream: false,
        tools: <Map<String, dynamic>>[kFnSchema],
      );
      final input = _body(s)['input'] as List<dynamic>;
      // assistant content 项在 function_call 之前
      final contentIdx = input.indexWhere((e) =>
          (e as Map)['role'] == 'assistant' && (e['content'] as List).isNotEmpty);
      final fcIdx = input.indexWhere((e) => (e as Map)['type'] == 'function_call');
      expect(contentIdx, greaterThanOrEqualTo(0), reason: 'assistant content 项应存在');
      expect(fcIdx, greaterThan(contentIdx), reason: 'content 项应在 function_call 之前');
      // 图片不丢：input_image 保留在 assistant content 中
      final contentItem = input[contentIdx] as Map;
      final parts = (contentItem['content'] as List).cast<Map<String, dynamic>>();
      expect(parts.any((p) => p['type'] == 'input_image'), isTrue,
          reason: '修复前图片被 continue 静默丢弃');
      expect(parts.any((p) => p['type'] == 'output_text'), isTrue);
    });

    test('D5 content 为 null：不产生空 content 项（零回归）', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiResponses,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _toolRoundNoSystem(),
        stream: false,
        tools: <Map<String, dynamic>>[kFnSchema],
      );
      final input = _body(s)['input'] as List<dynamic>;
      // content 为 null 的 assistant.tool_calls 消息只产生 function_call 项，
      // 不产生只有空文本的 assistant content 项
      final emptyContentItems = input.where((e) {
        final m = e as Map;
        if (m['role'] != 'assistant') return false;
        final c = m['content'] as List?;
        if (c == null) return true;
        return c.every((p) =>
            (p as Map)['text'] != null &&
            (p['text'] as String).isEmpty);
      }).length;
      expect(emptyContentItems, 0,
          reason: 'content 为 null 时不应产生空 content 项');
      // function_call 配对结构仍在
      expect(
          input.any((e) => (e as Map)['type'] == 'function_call'), isTrue);
      expect(
          input.any((e) => (e as Map)['type'] == 'function_call_output'), isTrue);
    });
  });
}

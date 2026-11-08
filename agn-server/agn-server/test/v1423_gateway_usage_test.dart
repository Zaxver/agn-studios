// v1.4.23 P1-5 回归：网关 usage 真实回填 / 字符数估算兜底 / 流式累计 / embeddings 501 文案。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/gateway.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

/// 仅用 systemTemp 目录实例化 Store（不落 data/、用完即删）。
GatewayApi _gw() {
  final dir = Directory.systemTemp.createTempSync('agn-v1423-gw');
  addTearDown(() => dir.deleteSync(recursive: true));
  return GatewayApi(Store(dir.path));
}

void main() {
  group('normalizeUsage：协议字段映射', () {
    test('OpenAI usage 映射（prompt_tokens/completion_tokens）', () {
      final u = normalizeUsage(<String, dynamic>{
        'prompt_tokens': 120,
        'completion_tokens': 34,
        'total_tokens': 154,
      });
      expect(u['input_tokens'], 120);
      expect(u['output_tokens'], 34);
      expect(u['prompt_tokens'], 120);
      expect(u['completion_tokens'], 34);
      expect(u['total_tokens'], 154);
      expect(u['estimated'], isFalse);
    });

    test('Anthropic usage 映射（input_tokens/output_tokens）', () {
      final u = normalizeUsage(<String, dynamic>{
        'input_tokens': 9,
        'output_tokens': 21,
      });
      expect(u['input_tokens'], 9);
      expect(u['output_tokens'], 21);
      expect(u['prompt_tokens'], 9);
      expect(u['completion_tokens'], 21);
      expect(u['estimated'], isFalse);
    });

    test('缺失 usage → 字符数估算兜底并如实标注 estimated', () {
      final u = normalizeUsage(null,
          promptText: '你好世界' * 20,
          completionText: '这是一段较长的回复文本' * 10);
      expect(u['input_tokens'], greaterThan(0));
      expect(u['output_tokens'], greaterThan(0));
      expect(u['estimated'], isTrue);
      expect(u['estimate_note'], contains('估算'));
      // 两套字段数值一致（与 OpenAI 侧对齐）
      expect(u['prompt_tokens'], u['input_tokens']);
      expect(u['completion_tokens'], u['output_tokens']);
    });

    test('部分字段缺失 → 只估算缺失的一侧', () {
      final u = normalizeUsage(
        <String, dynamic>{'prompt_tokens': 50},
        completionText: 'abcdefgh' * 8,
      );
      expect(u['input_tokens'], 50);
      expect(u['output_tokens'], greaterThan(0));
      expect(u['estimated'], isTrue);
    });

    test('estimateTokens 约 4 字符/token', () {
      expect(estimateTokens(''), 0);
      expect(estimateTokens('abcd'), 1);
      expect(estimateTokens('abcdefgh'), 2);
      expect(estimateTokens('abc'), 1);
    });
  });

  group('toAnthropicUsage 投影', () {
    test('真实值无 estimated 标注；估算值带标注', () {
      final real = toAnthropicUsage(normalizeUsage(<String, dynamic>{
        'prompt_tokens': 3,
        'completion_tokens': 4,
      }));
      expect(real['input_tokens'], 3);
      expect(real['output_tokens'], 4);
      expect(real.containsKey('estimated'), isFalse);

      final est = toAnthropicUsage(normalizeUsage(null,
          promptText: 'abcd', completionText: 'abcdefgh'));
      expect(est['estimated'], isTrue);
    });
  });

  group('mergeStreamUsage：流式累计', () {
    test('逐块累计 + 末尾 include_usage 完整值 → 真实值（取最大）', () {
      final u = mergeStreamUsage(<Map<String, dynamic>?>[
        <String, dynamic>{'prompt_tokens': 10, 'completion_tokens': 1},
        null,
        <String, dynamic>{'prompt_tokens': 10, 'completion_tokens': 5},
        <String, dynamic>{
          'prompt_tokens': 10,
          'completion_tokens': 42,
          'total_tokens': 52,
        },
      ], promptText: 'ignored', completionText: 'ignored');
      expect(u['input_tokens'], 10);
      expect(u['output_tokens'], 42);
      expect(u['estimated'], isFalse);
    });

    test('无任何 usage chunk → 文本估算兜底', () {
      final u = mergeStreamUsage(<Map<String, dynamic>?>[null, null],
          promptText: '用户问题' * 10,
          completionText: '模型回答' * 10);
      expect(u['input_tokens'], greaterThan(0));
      expect(u['output_tokens'], greaterThan(0));
      expect(u['estimated'], isTrue);
    });

    test('Anthropic 风格增量 usage 也能累计', () {
      final u = mergeStreamUsage(<Map<String, dynamic>?>[
        <String, dynamic>{'input_tokens': 7, 'output_tokens': 2},
        <String, dynamic>{'input_tokens': 7, 'output_tokens': 11},
      ]);
      expect(u['input_tokens'], 7);
      expect(u['output_tokens'], 11);
      expect(u['estimated'], isFalse);
    });
  });

  group('openaiToAnthropic 接线', () {
    test('非流式：上游真实 usage 映射到 input/output_tokens', () {
      final out = _gw().openaiToAnthropic(<String, dynamic>{
        'id': 'c1',
        'choices': [
          <String, dynamic>{
            'finish_reason': 'stop',
            'message': <String, dynamic>{'content': 'hi'},
          }
        ],
        'usage': <String, dynamic>{
          'prompt_tokens': 11,
          'completion_tokens': 7,
        },
      }, 'gpt-x', <String, dynamic>{
        'messages': [
          <String, dynamic>{'role': 'user', 'content': 'q'},
        ],
      });
      expect(out['usage']['input_tokens'], 11);
      expect(out['usage']['output_tokens'], 7);
      expect(out['usage']['estimated'], isNull);
    });

    test('非流式：上游缺 usage → 估算兜底（不再是写死 0）', () {
      final out = _gw().openaiToAnthropic(<String, dynamic>{
        'id': 'c1',
        'choices': [
          <String, dynamic>{
            'finish_reason': 'stop',
            'message': <String, dynamic>{'content': '一段回复内容' * 10},
          }
        ],
        // 无 usage
      }, 'gpt-x', <String, dynamic>{
        'messages': [
          <String, dynamic>{'role': 'user', 'content': '这是一段提问' * 10},
        ],
      });
      expect(out['usage']['input_tokens'], greaterThan(0));
      expect(out['usage']['output_tokens'], greaterThan(0));
      expect(out['usage']['estimated'], isTrue);
    });
  });

  group('embeddings 501 文案', () {
    test('POST /v1/embeddings 保持 501 且文案明确', () async {
      final req = shelf.Request('POST',
          Uri.parse('http://localhost/embeddings'),
          body: jsonEncode(<String, dynamic>{
            'model': 'x',
            'input': 'hi',
          }));
      final res = await _gw().router(req);
      expect(res.statusCode, 501);
      final body = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(body['error']['type'], 'not_implemented');
      expect(body['error']['message'], embeddingsNotSupportedMessage);
      expect(body['error']['message'], contains('embeddings'));
      expect(body['error']['message'], contains('暂不支持'));
      expect(body['error']['message'], contains('OpenAI'));
    });
  });
}

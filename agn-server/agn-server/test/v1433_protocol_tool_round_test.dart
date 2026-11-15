// v1.4.33 · P1-7：四协议「多轮工具调用」断链修复的回归测试。
//
// 背景：内部消息模型是 OpenAI Chat 风格（assistant.tool_calls + role:'tool'）。
// v1.4.25 之前只有 OpenAI Chat 原生闭环；Responses / Anthropic / Gemini 会
// 把工具调用或结果丢弃 / 塞错位置，切成这三种协议后多轮工具调用直接断链。
//
// 本测试验证：
//   1) hasToolRound() 恰在真实工具轮时为 true，普通对话为 false；
//   2) 普通对话逐字保持 v1.4.25 行为（零回归）；
//   3) 工具轮下四协议都产出协议原生的「调用 + 结果」配对结构；
//   4) Gemini 无条件补 tools（此前整个 case 没有 tools）；
//   5) 多模态 image_url 在 Anthropic / Gemini 正确转换，不再透传 OpenAI 形状。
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

/// 真实的一轮工具对话：user 提问 → assistant 发起调用 → 工具结果回灌。
List<Map<String, dynamic>> _toolRound() => <Map<String, dynamic>>[
      <String, dynamic>{'role': 'system', 'content': '你是助手'},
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

List<Map<String, dynamic>> _plain() => <Map<String, dynamic>>[
      <String, dynamic>{'role': 'system', 'content': '你是助手'},
      <String, dynamic>{'role': 'user', 'content': '你好'},
      <String, dynamic>{'role': 'assistant', 'content': '你好！'},
    ];

void main() {
  group('hasToolRound 分流判定', () {
    test('真实工具轮为 true', () {
      expect(hasToolRound(_toolRound()), isTrue);
    });
    test('普通对话 / 空 / 孤立 tool 文本为 false', () {
      expect(hasToolRound(_plain()), isFalse);
      expect(hasToolRound(<Map<String, dynamic>>[]), isFalse);
      // 没有 tool_call_id 的孤立 tool 消息不算工具轮，保持旧行为。
      expect(hasToolRound(<Map<String, dynamic>>[
        <String, dynamic>{'role': 'tool', 'content': '工具结果'},
      ]), isFalse);
    });
  });

  group('OpenAI Chat：原生闭环（基线，不改）', () {
    test('工具轮 messages 原样透传，含 tool_calls 与 role:tool', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiChat,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _toolRound(),
        stream: false,
        tools: <Map<String, dynamic>>[kFnSchema],
      );
      final ms = _body(s)['messages'] as List<dynamic>;
      expect(ms.length, 4);
      expect((ms[2] as Map)['tool_calls'], isA<List<dynamic>>());
      expect((ms[3] as Map)['role'], 'tool');
      expect((ms[3] as Map)['tool_call_id'], 'call_1');
    });
  });

  group('OpenAI Responses：function_call + function_call_output', () {
    test('工具轮产出配对项，不再把 tool 结果当 input_text', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiResponses,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _toolRound(),
        stream: false,
        tools: <Map<String, dynamic>>[kFnSchema],
      );
      final input = _body(s)['input'] as List<dynamic>;
      final types = input.map((e) => (e as Map)['type']?.toString()).toList();
      final fcIdx = input.indexWhere((e) => (e as Map)['type'] == 'function_call');
      final fcoIdx =
          input.indexWhere((e) => (e as Map)['type'] == 'function_call_output');
      expect(fcIdx, greaterThanOrEqualTo(0), reason: '缺 function_call: $types');
      expect(fcoIdx, greaterThan(fcIdx), reason: '结果项必须在调用项之后');
      final fc = Map<String, dynamic>.from(input[fcIdx] as Map);
      expect(fc['call_id'], 'call_1');
      expect(fc['name'], 'read_file');
      expect(jsonDecode(fc['arguments'] as String),
          <String, dynamic>{'path': 'a.txt'});
      final fco = Map<String, dynamic>.from(input[fcoIdx] as Map);
      expect(fco['call_id'], 'call_1');
      expect(fco['output'], '文件内容：hello');
    });

    test('previous_response_id 透传', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiResponses,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _plain(),
        stream: false,
        protocolOptions: <String, dynamic>{'previous_response_id': 'resp_42'},
      );
      expect(_body(s)['previous_response_id'], 'resp_42');
    });

    test('普通对话零回归：input 仍是 role/content 结构', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiResponses,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _plain(),
        stream: false,
      );
      final input = _body(s)['input'] as List<dynamic>;
      expect(input.length, 3);
      expect((input.first as Map)['role'], 'system');
    });
  });

  group('Anthropic：tool_use + tool_result blocks', () {
    test('工具轮：assistant 有 tool_use，紧随 user 有 tool_result', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-3-5-sonnet-latest',
        messages: _toolRound(),
        stream: false,
        tools: <Map<String, dynamic>>[kFnSchema],
      );
      final b = _body(s);
      expect(b['system'], '你是助手');
      final ms = b['messages'] as List<dynamic>;
      // user(提问) → assistant(tool_use) → user(tool_result)
      expect(ms.length, 3);
      final assistant = Map<String, dynamic>.from(ms[1] as Map);
      expect(assistant['role'], 'assistant');
      final aBlocks = assistant['content'] as List<dynamic>;
      final toolUse = aBlocks
          .map((e) => Map<String, dynamic>.from(e as Map))
          .firstWhere((e) => e['type'] == 'tool_use');
      expect(toolUse['id'], 'call_1');
      expect(toolUse['name'], 'read_file');
      expect(toolUse['input'], <String, dynamic>{'path': 'a.txt'});
      final resultMsg = Map<String, dynamic>.from(ms[2] as Map);
      expect(resultMsg['role'], 'user');
      final rBlock = Map<String, dynamic>.from(
          (resultMsg['content'] as List<dynamic>).first as Map);
      expect(rBlock['type'], 'tool_result');
      expect(rBlock['tool_use_id'], 'call_1');
    });

    test('连续多条 tool 结果合并为一个 user turn', () {
      final msgs = <Map<String, dynamic>>[
        <String, dynamic>{'role': 'assistant', 'tool_calls': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'c1',
            'function': <String, dynamic>{
              'name': 'a',
              'arguments': <String, dynamic>{}
            }
          },
          <String, dynamic>{
            'id': 'c2',
            'function': <String, dynamic>{
              'name': 'b',
              'arguments': <String, dynamic>{}
            }
          },
        ]},
        <String, dynamic>{'role': 'tool', 'tool_call_id': 'c1', 'content': 'r1'},
        <String, dynamic>{'role': 'tool', 'tool_call_id': 'c2', 'content': 'r2'},
      ];
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-x',
        messages: msgs,
        stream: false,
      );
      final out = _body(s)['messages'] as List<dynamic>;
      expect(out.length, 2);
      final results = (Map<String, dynamic>.from(out[1] as Map)['content']
          as List<dynamic>);
      expect(results.length, 2);
    });

    test('多模态：image_url(data) → Anthropic image block', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-x',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'assistant',
            'tool_calls': <Map<String, dynamic>>[
              <String, dynamic>{'id': 'c', 'function': <String, dynamic>{
                'name': 'look', 'arguments': <String, dynamic>{}}},
            ],
          },
          <String, dynamic>{
            'role': 'user',
            'content': <Map<String, dynamic>>[
              <String, dynamic>{'type': 'text', 'text': '看图'},
              <String, dynamic>{
                'type': 'image_url',
                'image_url': <String, dynamic>{
                  'url': 'data:image/png;base64,AAAA',
                },
              },
            ],
          },
        ],
        stream: false,
      );
      final out = _body(s)['messages'] as List<dynamic>;
      final blocks = (Map<String, dynamic>.from(out.last as Map)['content']
          as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      expect(blocks.any((b) => b['type'] == 'image'), isTrue);
      final img = blocks.firstWhere((b) => b['type'] == 'image');
      expect((img['source'] as Map)['type'], 'base64');
      expect((img['source'] as Map)['media_type'], 'image/png');
    });

    test('thinking / cache_control 协议增强项', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-x',
        messages: _plain(),
        stream: false,
        protocolOptions: <String, dynamic>{
          'anthropic_thinking': <String, dynamic>{
            'type': 'enabled',
            'budget_tokens': 1024,
          },
          'cache_control': <String, dynamic>{'type': 'ephemeral'},
        },
      );
      final b = _body(s);
      expect((b['thinking'] as Map)['type'], 'enabled');
      expect((b['system'] as List).first['cache_control']['type'], 'ephemeral');
    });

    test('普通对话零回归：system 抽字符串、tool 剥离、content 原样', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-x',
        messages: <Map<String, dynamic>>[
          ..._plain(),
          <String, dynamic>{'role': 'tool', 'content': '孤立结果'},
        ],
        stream: false,
      );
      final b = _body(s);
      expect(b['system'], '你是助手');
      final ms = b['messages'] as List<dynamic>;
      expect(ms.length, 2);
      expect(ms.map((e) => (e as Map)['role']).toList(),
          orderedEquals(<String>['user', 'assistant']));
    });
  });

  group('Google Gemini：tools + functionCall + functionResponse', () {
    test('无条件补 tools.functionDeclarations（此前整个 case 没有 tools）', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.googleGenerative,
        base: 'https://generativelanguage.googleapis.com',
        apiKey: 'KEY',
        model: 'gemini-1.5-pro',
        messages: _plain(),
        stream: false,
        tools: <Map<String, dynamic>>[kFnSchema],
      );
      final b = _body(s);
      expect(b['tools'], isA<List<dynamic>>());
      final decl = Map<String, dynamic>.from(
          (Map<String, dynamic>.from(
                  (b['tools'] as List<dynamic>).first as Map)[
              'functionDeclarations'] as List<dynamic>)
              .first as Map);
      expect(decl['name'], 'read_file');
      expect(decl['parameters'], isA<Map<dynamic, dynamic>>());
    });

    test('工具轮：functionCall + functionResponse + systemInstruction', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.googleGenerative,
        base: 'https://generativelanguage.googleapis.com',
        apiKey: 'KEY',
        model: 'gemini-1.5-pro',
        messages: _toolRound(),
        stream: false,
        tools: <Map<String, dynamic>>[kFnSchema],
      );
      final b = _body(s);
      expect((b['systemInstruction'] as Map)['parts'], isA<List<dynamic>>());
      final contents = b['contents'] as List<dynamic>;
      // system 抽走后剩 user / assistant(functionCall) / user(functionResponse)
      expect(contents.length, 3);
      final fcParts = (Map<String, dynamic>.from(contents[1] as Map)['parts']
              as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final fc = fcParts.firstWhere((p) => p.containsKey('functionCall'));
      expect((fc['functionCall'] as Map)['name'], 'read_file');
      expect((fc['functionCall'] as Map)['args'],
          <String, dynamic>{'path': 'a.txt'});
      final frParts = (Map<String, dynamic>.from(contents[2] as Map)['parts']
              as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      expect(frParts.first.containsKey('functionResponse'), isTrue);
    });

    test('多模态：image_url(data) → inlineData part', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.googleGenerative,
        base: 'https://generativelanguage.googleapis.com',
        apiKey: 'KEY',
        model: 'gemini-1.5-pro',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'assistant',
            'tool_calls': <Map<String, dynamic>>[
              <String, dynamic>{'id': 'c', 'function': <String, dynamic>{
                'name': 'look', 'arguments': <String, dynamic>{}}},
            ],
          },
          <String, dynamic>{
            'role': 'user',
            'content': <Map<String, dynamic>>[
              <String, dynamic>{
                'type': 'image_url',
                'image_url': <String, dynamic>{
                  'url': 'data:image/jpeg;base64,BBBB',
                },
              },
            ],
          },
        ],
        stream: false,
      );
      final contents = _body(s)['contents'] as List<dynamic>;
      final parts = (Map<String, dynamic>.from(contents.last as Map)['parts']
              as List<dynamic>)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final inline = parts.firstWhere((p) => p.containsKey('inlineData'));
      expect((inline['inlineData'] as Map)['mimeType'], 'image/jpeg');
    });

    test('普通对话零回归：contents 仍 3 条且无 tools/systemInstruction', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.googleGenerative,
        base: 'https://generativelanguage.googleapis.com',
        apiKey: 'KEY',
        model: 'gemini-1.5-pro',
        messages: _plain(),
        stream: false,
      );
      final b = _body(s);
      expect((b['contents'] as List).length, 3);
      expect(b.containsKey('tools'), isFalse);
      expect(b.containsKey('systemInstruction'), isFalse);
    });
  });

  group('任意输入不抛异常', () {
    test('空 messages / null content 四种协议都能构造合法 JSON', () {
      for (final p in UpstreamProtocol.values) {
        final s = buildUpstreamRequest(
          protocol: p,
          base: 'https://x.example/v1',
          apiKey: 'k',
          model: 'm',
          messages: <Map<String, dynamic>>[],
          stream: false,
          tools: <Map<String, dynamic>>[kFnSchema],
        );
        expect(_body(s), isA<Map<String, dynamic>>(), reason: '$p');
      }
    });
  });
}

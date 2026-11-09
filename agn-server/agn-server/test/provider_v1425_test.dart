/// v1.4.25：上游协议层 + 模型能力注册表回归测试（纯函数，无网络）。
/// 只 import 本轮新建的两个纯函数文件，不依赖主循环大文件。
library;

import 'dart:convert';

import 'package:agn_server/model_registry.dart';
import 'package:agn_server/provider_spec.dart';
import 'package:test/test.dart';

List<Map<String, dynamic>> _msgs() => <Map<String, dynamic>>[
      <String, dynamic>{'role': 'system', 'content': '你是助手'},
      <String, dynamic>{'role': 'user', 'content': '你好'},
      <String, dynamic>{'role': 'assistant', 'content': '收到'},
    ];

List<Map<String, dynamic>> _tools() => <Map<String, dynamic>>[
      <String, dynamic>{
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
      },
    ];

Map<String, dynamic> _body(UpstreamRequestSpec s) =>
    Map<String, dynamic>.from(jsonDecode(s.body) as Map);

StreamEvent? _first(List<StreamEvent> es, String kind) {
  for (final e in es) {
    if (e.kind == kind) return e;
  }
  return null;
}

Map<String, dynamic> _j(Map<String, dynamic> m) => m;

void main() {
  // ───────────── 1) resolveProtocol / protocolName ─────────────
  group('resolveProtocol', () {
    test('全部别名识别（含大小写 / trim）', () {
      for (final a in <String>['openai', 'chat', 'chat_completions']) {
        expect(resolveProtocol(a), UpstreamProtocol.openaiChat, reason: a);
      }
      expect(resolveProtocol('responses'), UpstreamProtocol.openaiResponses);
      for (final a in <String>['anthropic', 'claude', 'messages']) {
        expect(resolveProtocol(a), UpstreamProtocol.anthropicMessages,
            reason: a);
      }
      for (final a in <String>[
        'gemini',
        'google',
        'generative',
        'generative_ai'
      ]) {
        expect(resolveProtocol(a), UpstreamProtocol.googleGenerative,
            reason: a);
      }
      expect(resolveProtocol('  GeMiNi  '), UpstreamProtocol.googleGenerative);
      expect(resolveProtocol('CLAUDE'), UpstreamProtocol.anthropicMessages);
      expect(
          resolveProtocol(' RESPONSES '), UpstreamProtocol.openaiResponses);
      expect(resolveProtocol('Chat_Completions'),
          UpstreamProtocol.openaiChat);
    });

    test('未知 / 空 / null / 非字符串回落 openaiChat', () {
      expect(resolveProtocol(null), UpstreamProtocol.openaiChat);
      expect(resolveProtocol(''), UpstreamProtocol.openaiChat);
      expect(resolveProtocol('   '), UpstreamProtocol.openaiChat);
      expect(resolveProtocol('weird'), UpstreamProtocol.openaiChat);
      expect(resolveProtocol('openai_v2'), UpstreamProtocol.openaiChat);
      expect(resolveProtocol(123), UpstreamProtocol.openaiChat);
    });
  });

  group('protocolName', () {
    test('覆盖全部 4 个值且与 resolveProtocol 可往返', () {
      expect(protocolName(UpstreamProtocol.openaiChat), 'openai_chat');
      expect(
          protocolName(UpstreamProtocol.openaiResponses), 'openai_responses');
      expect(protocolName(UpstreamProtocol.anthropicMessages),
          'anthropic_messages');
      expect(
          protocolName(UpstreamProtocol.googleGenerative), 'google_generative');
      for (final p in UpstreamProtocol.values) {
        expect(protocolName(p), isNotEmpty);
        expect(resolveProtocol(protocolName(p)), p,
            reason: '${protocolName(p)} 应可往返');
      }
    });
  });

  // ───────────── 2) buildUpstreamRequest：4 协议 uri/method/headers/body ─────────────
  group('buildUpstreamRequest', () {
    test('openaiChat：POST /chat/completions + Bearer + body 含 model/messages',
        () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiChat,
        base: 'https://api.openai.com/v1/',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _msgs(),
        stream: false,
      );
      expect(s.method, 'POST');
      expect(s.uri.path, '/v1/chat/completions');
      expect(s.headers['authorization'], 'Bearer sk-1');
      expect(s.headers['content-type'], 'application/json');
      final b = _body(s);
      expect(b['model'], 'gpt-4o');
      expect(b['messages'], isA<List<dynamic>>());
      expect((b['messages'] as List<dynamic>).length, 3);
      expect(b['stream'], false);
      expect(b['temperature'], 0.7);
      expect(b['max_tokens'], 8192);
    });

    test('openaiChat：tools → tool_choice:auto；stream → stream_options', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiChat,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _msgs(),
        stream: true,
        tools: _tools(),
      );
      final b = _body(s);
      expect(b['tool_choice'], 'auto');
      expect(b['tools'], isA<List<dynamic>>());
      expect((b['tools'] as List<dynamic>).length, 1);
      expect(b['stream_options'], isA<Map<dynamic, dynamic>>());
      expect((b['stream_options'] as Map)['include_usage'], true);
    });

    test('openaiResponses：POST /responses + Bearer + input/max_output_tokens',
        () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiResponses,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _msgs(),
        stream: false,
        maxTokens: 4096,
      );
      expect(s.uri.path, '/v1/responses');
      expect(s.headers['authorization'], 'Bearer sk-1');
      final b = _body(s);
      expect(b['model'], 'gpt-4o');
      expect(b['input'], isA<List<dynamic>>());
      final input = b['input'] as List<dynamic>;
      expect(input.length, 3);
      final first = Map<String, dynamic>.from(input.first as Map);
      expect(first['content'], isA<List<dynamic>>());
      final part = Map<String, dynamic>.from(
          (first['content'] as List<dynamic>).first as Map);
      expect(part['type'], 'input_text');
      expect(part['text'], '你是助手');
      expect(b['max_output_tokens'], 4096);
    });

    test('openaiResponses：tools 扁平化 + assistant 用 output_text', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiResponses,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'assistant', 'content': '答'},
        ],
        stream: false,
        tools: _tools(),
      );
      final b = _body(s);
      final tools = b['tools'] as List<dynamic>;
      final t = Map<String, dynamic>.from(tools.first as Map);
      expect(t['type'], 'function');
      expect(t['name'], 'read_file');
      expect(t['description'], '读取文件');
      expect(t['parameters'], isA<Map<dynamic, dynamic>>());
      final input = b['input'] as List<dynamic>;
      final part = Map<String, dynamic>.from(
          (Map<String, dynamic>.from(input.first as Map)['content']
                  as List<dynamic>)
              .first as Map);
      expect(part['type'], 'output_text');
    });

    test('openaiResponses：messages content 为 List(vision) 时稳健转换', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiResponses,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'content': <Map<String, dynamic>>[
              <String, dynamic>{'type': 'text', 'text': '看图'},
              <String, dynamic>{
                'type': 'image_url',
                'image_url': <String, dynamic>{'url': 'http://x/a.png'},
              },
            ],
          },
        ],
        stream: false,
      );
      final input = _body(s)['input'] as List<dynamic>;
      final content =
          Map<String, dynamic>.from(input.first as Map)['content'] as List<dynamic>;
      expect(content.length, 2);
      expect(Map<String, dynamic>.from(content[0] as Map)['type'],
          'input_text');
      expect(
          Map<String, dynamic>.from(content[0] as Map)['text'], '看图');
      expect(Map<String, dynamic>.from(content[1] as Map)['type'],
          'input_image');
    });

    test('anthropicMessages：POST /v1/messages + x-api-key + system 抽取', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-3-5-sonnet-latest',
        messages: <Map<String, dynamic>>[
          ..._msgs(),
          <String, dynamic>{'role': 'tool', 'content': '工具结果'},
        ],
        stream: false,
      );
      expect(s.method, 'POST');
      expect(s.uri.path, '/v1/messages');
      expect(s.headers['x-api-key'], 'ak-1');
      expect(s.headers['anthropic-version'], '2023-06-01');
      expect(s.headers['content-type'], 'application/json');
      final b = _body(s);
      expect(b['model'], 'claude-3-5-sonnet-latest');
      expect(b['system'], '你是助手');
      final ms = b['messages'] as List<dynamic>;
      expect(ms.length, 2); // 只保留 user/assistant，system 与 tool 被剥离
      expect(
          ms.map((dynamic m) => (m as Map)['role']).toList(),
          orderedEquals(<String>['user', 'assistant']));
      expect(b['max_tokens'], 8192);
    });

    test('anthropicMessages：base 已含 /v1(含尾斜杠) 不重复拼接', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com/v1/',
        apiKey: 'ak-1',
        model: 'claude-3-5-sonnet-latest',
        messages: _msgs(),
        stream: false,
      );
      expect(s.uri.path, '/v1/messages');
      expect(s.uri.path, isNot(contains('/v1/v1/')));
    });

    test('anthropicMessages：tools → input_schema', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.anthropicMessages,
        base: 'https://api.anthropic.com',
        apiKey: 'ak-1',
        model: 'claude-3-5-sonnet-latest',
        messages: _msgs(),
        stream: false,
        tools: _tools(),
      );
      final t = Map<String, dynamic>.from(
          (_body(s)['tools'] as List<dynamic>).first as Map);
      expect(t['name'], 'read_file');
      expect(t['input_schema'], isA<Map<dynamic, dynamic>>());
      expect(Map<String, dynamic>.from(t['input_schema'] as Map)['type'],
          'object');
    });

    test('googleGenerative：POST /v1beta/models/<model>:generateContent + key',
        () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.googleGenerative,
        base: 'https://generativelanguage.googleapis.com',
        apiKey: 'KEY',
        model: 'gemini-1.5-pro',
        messages: _msgs(),
        stream: false,
        maxTokens: 2048,
      );
      expect(s.method, 'POST');
      expect(s.uri.path, contains('/v1beta/models/'));
      expect(s.uri.path, contains('gemini-1.5-pro:generateContent'));
      expect(s.uri.queryParameters['key'], 'KEY');
      expect(s.headers['content-type'], 'application/json');
      final b = _body(s);
      expect(b['contents'], isA<List<dynamic>>());
      expect((b['contents'] as List<dynamic>).length, 3);
      final gen = Map<String, dynamic>.from(b['generationConfig'] as Map);
      expect(gen['maxOutputTokens'], 2048);
      expect(gen['temperature'], 0.7);
    });

    test('googleGenerative：stream 路径含 alt=sse 与 key；无 key 不加参数', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.googleGenerative,
        base: 'https://generativelanguage.googleapis.com/',
        apiKey: 'KEY',
        model: 'gemini-1.5-pro',
        messages: _msgs(),
        stream: true,
      );
      expect(s.uri.path, endsWith(':streamGenerateContent'));
      expect(s.uri.queryParameters['alt'], 'sse');
      expect(s.uri.queryParameters['key'], 'KEY');

      final noKey = buildUpstreamRequest(
        protocol: UpstreamProtocol.googleGenerative,
        base: 'https://generativelanguage.googleapis.com',
        apiKey: '',
        model: 'gemini-1.5-pro',
        messages: _msgs(),
        stream: false,
      );
      expect(noKey.uri.queryParameters.containsKey('key'), isFalse);
      expect(noKey.uri.query, isEmpty);
    });

    test('customHeaders 最后覆盖同名头并新增自定义头', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiChat,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _msgs(),
        stream: false,
        customHeaders: <String, String>{
          'authorization': 'Bearer OVERRIDE',
          'x-custom': 'v1',
        },
      );
      expect(s.headers['authorization'], 'Bearer OVERRIDE');
      expect(s.headers['x-custom'], 'v1');
    });

    test('customHeaders 大小写不同也能覆盖（不残留重复头）', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiChat,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _msgs(),
        stream: false,
        customHeaders: <String, String>{'Authorization': 'Bearer UPPER'},
      );
      expect(s.headers['Authorization'], 'Bearer UPPER');
      expect(s.headers.containsKey('authorization'), isFalse);
    });

    test('bodyOverrides 顶层键覆盖 / 新增生效', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.openaiChat,
        base: 'https://api.openai.com/v1',
        apiKey: 'sk-1',
        model: 'gpt-4o',
        messages: _msgs(),
        stream: false,
        bodyOverrides: <String, dynamic>{
          'temperature': 0.2,
          'top_p': 0.5,
        },
      );
      final b = _body(s);
      expect(b['temperature'], 0.2);
      expect(b['top_p'], 0.5);
      expect(b['model'], 'gpt-4o'); // 未覆盖的键保留
    });

    test('bodyOverrides 对嵌套 Map 深合并一层', () {
      final s = buildUpstreamRequest(
        protocol: UpstreamProtocol.googleGenerative,
        base: 'https://generativelanguage.googleapis.com',
        apiKey: 'KEY',
        model: 'gemini-1.5-pro',
        messages: _msgs(),
        stream: false,
        bodyOverrides: <String, dynamic>{
          'generationConfig': <String, dynamic>{
            'maxOutputTokens': 100,
            'topP': 0.9,
          },
        },
      );
      final gen = Map<String, dynamic>.from(
          _body(s)['generationConfig'] as Map);
      expect(gen['maxOutputTokens'], 100);
      expect(gen['topP'], 0.9);
      expect(gen['temperature'], 0.7); // 原字段保留
    });

    test('任何协议 body 恒为合法 JSON 字符串', () {
      for (final p in UpstreamProtocol.values) {
        final s = buildUpstreamRequest(
          protocol: p,
          base: 'https://example.com/v1',
          apiKey: 'K',
          model: 'm',
          messages: _msgs(),
          stream: false,
        );
        expect(() => jsonDecode(s.body), returnsNormally, reason: p.name);
        expect(s.method, 'POST');
      }
    });
  });

  // ───────────── 3) decodeUpstreamChunk：SSE 流解码 ─────────────
  group('decodeUpstreamChunk', () {
    test('openaiChat：text/reasoning/tool_call/usage 全部解出且归一化', () {
      final es = decodeUpstreamChunk(
        UpstreamProtocol.openaiChat,
        jsonEncode(_j(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'delta': <String, dynamic>{
                'content': '你好',
                'reasoning_content': '想一下',
                'tool_calls': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'function': <String, dynamic>{
                      'name': 'read_file',
                      'arguments': '{"path":"a"}',
                    },
                  },
                ],
              },
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': 10,
            'completion_tokens': 5,
            'total_tokens': 15,
          },
        })),
      );
      expect(es.map((StreamEvent e) => e.kind),
          containsAll(<String>['text', 'reasoning', 'tool_call', 'usage']));
      expect(_first(es, 'text')!.text, '你好');
      expect(_first(es, 'reasoning')!.text, '想一下');
      expect(_first(es, 'tool_call')!.toolName, 'read_file');
      expect(_first(es, 'tool_call')!.toolArgs!['path'], 'a');
      expect(_first(es, 'usage')!.usage, <String, dynamic>{
        'prompt_tokens': 10,
        'completion_tokens': 5,
        'total_tokens': 15,
      });
    });

    test('openaiChat：tool_calls arguments 非 JSON 放 _raw', () {
      final es = decodeUpstreamChunk(
        UpstreamProtocol.openaiChat,
        jsonEncode(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'delta': <String, dynamic>{
                'tool_calls': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'function': <String, dynamic>{
                      'name': 'f',
                      'arguments': '{"broken',
                    },
                  },
                ],
              },
            },
          ],
        }),
      );
      expect(_first(es, 'tool_call')!.toolArgs!['_raw'], '{"broken');
    });

    test('openaiResponses：text/reasoning/tool_call/usage/error 各事件', () {
      final text = decodeUpstreamChunk(
        UpstreamProtocol.openaiResponses,
        jsonEncode(<String, dynamic>{
          'type': 'response.output_text.delta',
          'delta': '内容',
        }),
      );
      expect(_first(text, 'text')!.text, '内容');

      final reasoning = decodeUpstreamChunk(
        UpstreamProtocol.openaiResponses,
        jsonEncode(<String, dynamic>{
          'type': 'response.reasoning_text.delta',
          'delta': '思考',
        }),
      );
      expect(_first(reasoning, 'reasoning')!.text, '思考');

      final tool = decodeUpstreamChunk(
        UpstreamProtocol.openaiResponses,
        jsonEncode(<String, dynamic>{
          'type': 'response.function_call_arguments.delta',
          'name': 'read_file',
          'delta': '{"path":"b"}',
        }),
      );
      expect(_first(tool, 'tool_call')!.toolName, 'read_file');
      expect(_first(tool, 'tool_call')!.toolArgs!['path'], 'b');

      final usage = decodeUpstreamChunk(
        UpstreamProtocol.openaiResponses,
        jsonEncode(<String, dynamic>{
          'type': 'response.completed',
          'response': <String, dynamic>{
            'usage': <String, dynamic>{
              'input_tokens': 8,
              'output_tokens': 4,
              'total_tokens': 12,
            },
          },
        }),
      );
      expect(_first(usage, 'usage')!.usage, <String, dynamic>{
        'prompt_tokens': 8,
        'completion_tokens': 4,
        'total_tokens': 12,
      });

      final err = decodeUpstreamChunk(
        UpstreamProtocol.openaiResponses,
        jsonEncode(<String, dynamic>{'type': 'error', 'message': 'boom'}),
      );
      expect(_first(err, 'error')!.text, 'boom');
    });

    test('anthropicMessages：text/reasoning/tool_call/usage/done', () {
      String dec(String type, Map<String, dynamic> extra) =>
          jsonEncode(<String, dynamic>{'type': type, ...extra});

      final text = decodeUpstreamChunk(
        UpstreamProtocol.anthropicMessages,
        dec('content_block_delta', <String, dynamic>{
          'delta': <String, dynamic>{'type': 'text_delta', 'text': '安'},
        }),
      );
      expect(_first(text, 'text')!.text, '安');

      final reasoning = decodeUpstreamChunk(
        UpstreamProtocol.anthropicMessages,
        dec('content_block_delta', <String, dynamic>{
          'delta': <String, dynamic>{
            'type': 'thinking_delta',
            'thinking': '嗯',
          },
        }),
      );
      expect(_first(reasoning, 'reasoning')!.text, '嗯');

      final tool = decodeUpstreamChunk(
        UpstreamProtocol.anthropicMessages,
        dec('content_block_delta', <String, dynamic>{
          'delta': <String, dynamic>{
            'type': 'input_json_delta',
            'partial_json': '{"x":1}',
          },
        }),
      );
      expect(_first(tool, 'tool_call')!.toolArgs!['x'], 1);

      final usage = decodeUpstreamChunk(
        UpstreamProtocol.anthropicMessages,
        dec('message_delta', <String, dynamic>{
          'usage': <String, dynamic>{
            'input_tokens': 3,
            'output_tokens': 7,
          },
        }),
      );
      expect(_first(usage, 'usage')!.usage, <String, dynamic>{
        'prompt_tokens': 3,
        'completion_tokens': 7,
        'total_tokens': 10,
      });

      final done = decodeUpstreamChunk(
        UpstreamProtocol.anthropicMessages,
        dec('message_stop', <String, dynamic>{}),
      );
      expect(_first(done, 'done'), isNotNull);
    });

    test('googleGenerative：text/reasoning/tool_call/usage', () {
      final text = decodeUpstreamChunk(
        UpstreamProtocol.googleGenerative,
        jsonEncode(<String, dynamic>{
          'candidates': <Map<String, dynamic>>[
            <String, dynamic>{
              'content': <String, dynamic>{
                'parts': <Map<String, dynamic>>[
                  <String, dynamic>{'text': '谷'},
                ],
              },
            },
          ],
        }),
      );
      expect(_first(text, 'text')!.text, '谷');

      final reasoning = decodeUpstreamChunk(
        UpstreamProtocol.googleGenerative,
        jsonEncode(<String, dynamic>{
          'candidates': <Map<String, dynamic>>[
            <String, dynamic>{
              'content': <String, dynamic>{
                'parts': <Map<String, dynamic>>[
                  <String, dynamic>{'text': '想', 'thought': true},
                ],
              },
            },
          ],
        }),
      );
      expect(_first(reasoning, 'reasoning')!.text, '想');

      final tool = decodeUpstreamChunk(
        UpstreamProtocol.googleGenerative,
        jsonEncode(<String, dynamic>{
          'candidates': <Map<String, dynamic>>[
            <String, dynamic>{
              'content': <String, dynamic>{
                'parts': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'functionCall': <String, dynamic>{
                      'name': 'calc',
                      'args': <String, dynamic>{'expr': '1+1'},
                    },
                  },
                ],
              },
            },
          ],
        }),
      );
      expect(_first(tool, 'tool_call')!.toolName, 'calc');
      expect(_first(tool, 'tool_call')!.toolArgs!['expr'], '1+1');

      final usage = decodeUpstreamChunk(
        UpstreamProtocol.googleGenerative,
        jsonEncode(<String, dynamic>{
          'usageMetadata': <String, dynamic>{
            'promptTokenCount': 6,
            'candidatesTokenCount': 9,
            'totalTokenCount': 15,
          },
        }),
      );
      expect(_first(usage, 'usage')!.usage, <String, dynamic>{
        'prompt_tokens': 6,
        'completion_tokens': 9,
        'total_tokens': 15,
      });
    });

    test('[DONE]（含 data: 前缀）对 4 协议都返回 done', () {
      for (final p in UpstreamProtocol.values) {
        for (final raw in <String>['[DONE]', 'data: [DONE]', 'data:[DONE]']) {
          final es = decodeUpstreamChunk(p, raw);
          expect(es.length, 1, reason: '${p.name} / $raw');
          expect(es.first.kind, 'done', reason: '${p.name} / $raw');
        }
      }
    });

    test('空串 / 非 JSON / 数组 / 无关对象不抛且返回空或稳健', () {
      for (final p in UpstreamProtocol.values) {
        expect(decodeUpstreamChunk(p, ''), isEmpty, reason: p.name);
        expect(decodeUpstreamChunk(p, '   '), isEmpty, reason: p.name);
        expect(decodeUpstreamChunk(p, 'not json'), isEmpty, reason: p.name);
        expect(decodeUpstreamChunk(p, '[1,2,3]'), isEmpty, reason: p.name);
        expect(decodeUpstreamChunk(p, 'null'), isEmpty, reason: p.name);
        expect(decodeUpstreamChunk(p, '{}'), isEmpty, reason: p.name);
      }
    });
  });

  // ───────────── 4) decodeNonStreamResponse ─────────────
  group('decodeNonStreamResponse', () {
    test('openaiChat：content/reasoning/tool_calls/usage', () {
      final r = decodeNonStreamResponse(
        UpstreamProtocol.openaiChat,
        <String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'message': <String, dynamic>{
                'content': '答案',
                'reasoning_content': '推理',
                'tool_calls': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'function': <String, dynamic>{
                      'name': 'read_file',
                      'arguments': '{"path":"p"}',
                    },
                  },
                ],
              },
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': 10,
            'completion_tokens': 5,
            'total_tokens': 15,
          },
        },
      );
      expect(r['content'], '答案');
      expect(r['reasoning'], '推理');
      final tcs = r['tool_calls'] as List<dynamic>;
      expect(tcs.length, 1);
      expect(Map<String, dynamic>.from(tcs.first as Map)['name'], 'read_file');
      expect(Map<String, dynamic>.from(
          Map<String, dynamic>.from(tcs.first as Map)['args'] as Map)['path'],
          'p');
      expect(Map<String, dynamic>.from(r['usage'] as Map)['total_tokens'], 15);
    });

    test('openaiResponses：output_text + function_call + usage', () {
      final r = decodeNonStreamResponse(
        UpstreamProtocol.openaiResponses,
        <String, dynamic>{
          'output': <Map<String, dynamic>>[
            <String, dynamic>{
              'type': 'message',
              'content': <Map<String, dynamic>>[
                <String, dynamic>{'type': 'output_text', 'text': '回'},
              ],
            },
            <String, dynamic>{
              'type': 'function_call',
              'name': 'calc',
              'arguments': '{"expr":"2+2"}',
            },
          ],
          'usage': <String, dynamic>{
            'input_tokens': 7,
            'output_tokens': 3,
            'total_tokens': 10,
          },
        },
      );
      expect(r['content'], '回');
      final tcs = r['tool_calls'] as List<dynamic>;
      expect(Map<String, dynamic>.from(tcs.first as Map)['name'], 'calc');
      expect(Map<String, dynamic>.from(
          Map<String, dynamic>.from(tcs.first as Map)['args'] as Map)['expr'],
          '2+2');
      expect(Map<String, dynamic>.from(r['usage'] as Map)['total_tokens'], 10);
    });

    test('anthropicMessages：text blocks + tool_use + usage', () {
      final r = decodeNonStreamResponse(
        UpstreamProtocol.anthropicMessages,
        <String, dynamic>{
          'content': <Map<String, dynamic>>[
            <String, dynamic>{'type': 'text', 'text': '安'},
            <String, dynamic>{
              'type': 'tool_use',
              'name': 'read_file',
              'input': <String, dynamic>{'path': 'q'},
            },
          ],
          'usage': <String, dynamic>{
            'input_tokens': 4,
            'output_tokens': 6,
          },
        },
      );
      expect(r['content'], '安');
      final tcs = r['tool_calls'] as List<dynamic>;
      expect(Map<String, dynamic>.from(tcs.first as Map)['name'], 'read_file');
      expect(Map<String, dynamic>.from(
          Map<String, dynamic>.from(tcs.first as Map)['args'] as Map)['path'],
          'q');
      expect(Map<String, dynamic>.from(r['usage'] as Map)['total_tokens'], 10);
    });

    test('googleGenerative：parts.text + functionCall + usageMetadata', () {
      final r = decodeNonStreamResponse(
        UpstreamProtocol.googleGenerative,
        <String, dynamic>{
          'candidates': <Map<String, dynamic>>[
            <String, dynamic>{
              'content': <String, dynamic>{
                'parts': <Map<String, dynamic>>[
                  <String, dynamic>{'text': '谷'},
                  <String, dynamic>{
                    'functionCall': <String, dynamic>{
                      'name': 'calc',
                      'args': <String, dynamic>{'expr': '3+3'},
                    },
                  },
                ],
              },
            },
          ],
          'usageMetadata': <String, dynamic>{
            'promptTokenCount': 5,
            'candidatesTokenCount': 7,
          },
        },
      );
      expect(r['content'], '谷');
      final tcs = r['tool_calls'] as List<dynamic>;
      expect(Map<String, dynamic>.from(tcs.first as Map)['name'], 'calc');
      expect(Map<String, dynamic>.from(r['usage'] as Map)['total_tokens'], 12);
    });

    test('空 / 坏形状一律给空值且不抛', () {
      for (final p in UpstreamProtocol.values) {
        final r = decodeNonStreamResponse(p, <String, dynamic>{});
        expect(r['content'], '', reason: p.name);
        expect(r['reasoning'], '', reason: p.name);
        expect(r['tool_calls'], isA<List<dynamic>>(), reason: p.name);
        expect((r['tool_calls'] as List<dynamic>), isEmpty, reason: p.name);
        expect(r['usage'], isNull, reason: p.name);
      }
    });
  });

  // ───────────── 5) ModelCapability / ModelRegistry ─────────────
  group('ModelCapability', () {
    test('toJson/fromJson 往返完整字段', () {
      const c = ModelCapability(
        id: 'gpt-4o',
        modalities: <String>['text', 'image'],
        contextWindow: 128000,
        tools: true,
        vision: true,
        inputPrice: 2.5,
        outputPrice: 10.0,
      );
      final j = c.toJson();
      expect(j['id'], 'gpt-4o');
      expect(j['contextWindow'], 128000);
      expect(j['vision'], true);
      expect(j['inputPrice'], 2.5);
      final back = ModelCapability.fromJson(j);
      expect(back.id, 'gpt-4o');
      expect(back.modalities, orderedEquals(<String>['text', 'image']));
      expect(back.contextWindow, 128000);
      expect(back.tools, true);
      expect(back.vision, true);
      expect(back.inputPrice, 2.5);
      expect(back.outputPrice, 10.0);
    });

    test('fromJson 缺字段用默认值且不抛', () {
      final c = ModelCapability.fromJson(<String, dynamic>{'id': 'x'});
      expect(c.id, 'x');
      expect(c.modalities, orderedEquals(<String>['text']));
      expect(c.contextWindow, 8192);
      expect(c.tools, true);
      expect(c.vision, false);
      expect(c.inputPrice, isNull);
    });
  });

  group('ModelRegistry', () {
    test('upsert/lookup/size/contextWindow/supportsTools', () {
      final r = ModelRegistry();
      r.upsert(const ModelCapability(
          id: 'm1', contextWindow: 128000, tools: false));
      r.upsert(const ModelCapability(id: 'm2', vision: true));
      expect(r.size, 2);
      expect(r.lookup('m1')!.contextWindow, 128000);
      expect(r.lookup('nope'), isNull);
      expect(r.contextWindow('m1'), 128000);
      expect(r.contextWindow('nope'), 8192);
      expect(r.contextWindow('nope', fallback: 4096), 4096);
      expect(r.supportsTools('m1'), false); // 命中用 tools
      expect(r.supportsTools('nope'), true); // 未命中默认 true
    });

    test('supportsVision 命中注册表优先于字符串猜测', () {
      final r = ModelRegistry(<ModelCapability>[
        const ModelCapability(id: 'my-vision-model', vision: false),
        const ModelCapability(id: 'plain', vision: true),
      ]);
      // id 含 'vision' 本会被猜成 true，但命中注册表应返回 false
      expect(r.supportsVision('my-vision-model'), false);
      expect(r.supportsVision('plain'), true);
    });

    test('supportsVision 未命中时按 id 字符串猜测', () {
      final r = ModelRegistry();
      expect(r.supportsVision('gpt-4o'), true);
      expect(r.supportsVision('gpt-4o-mini'), true);
      expect(r.supportsVision('claude-3-5-sonnet'), true);
      expect(r.supportsVision('gemini-1.5-pro'), true);
      expect(r.supportsVision('llava-13b'), true);
      expect(r.supportsVision('qwen-vl-max'), true);
      expect(r.supportsVision('gpt-3.5-turbo'), false);
      expect(r.supportsVision('deepseek-chat'), false);
    });

    test('toJson/fromJson 往返；非法 JSON 返回空注册表', () {
      final r = ModelRegistry(<ModelCapability>[
        const ModelCapability(id: 'a', vision: true, contextWindow: 32000),
        const ModelCapability(id: 'b', tools: false, inputPrice: 1.5),
      ]);
      final back = ModelRegistry.fromJson(r.toJson());
      expect(back.size, 2);
      expect(back.supportsVision('a'), true);
      expect(back.contextWindow('a'), 32000);
      expect(back.supportsTools('b'), false);
      expect(back.lookup('b')!.inputPrice, 1.5);

      expect(ModelRegistry.fromJson('{not json').size, 0);
      expect(ModelRegistry.fromJson('[]').size, 0);
      expect(ModelRegistry.fromJson('{"models":"x"}').size, 0);
      expect(ModelRegistry.fromJson('').size, 0);
    });

    test('fromModelsDev 解析 models.dev 风格并容错', () {
      final j = jsonEncode(<String, dynamic>{
        'openai': <String, dynamic>{
          'models': <String, dynamic>{
            'gpt-4o': <String, dynamic>{
              'id': 'gpt-4o',
              'tool_call': true,
              'attachment': true,
              'limit': <String, dynamic>{'context': 128000, 'output': 16384},
              'modalities': <String, dynamic>{
                'input': <String>['text', 'image'],
                'output': <String>['text'],
              },
              'cost': <String, dynamic>{'input': 2.5, 'output': 10},
            },
          },
        },
        'anthropic': <String, dynamic>{
          'models': <String, dynamic>{
            'claude-x': <String, dynamic>{
              'limit': <String, dynamic>{'context': 200000},
              'tool_call': false,
              'cost': <String, dynamic>{'input': 3, 'output': 15},
            },
          },
        },
      });
      final r = ModelRegistry.fromModelsDev(j);
      expect(r.size, 2);
      final g = r.lookup('gpt-4o')!;
      expect(g.vision, true);
      expect(g.tools, true);
      expect(g.contextWindow, 128000);
      expect(g.modalities, contains('image'));
      expect(g.inputPrice, 2.5);
      expect(g.outputPrice, 10.0);
      final c = r.lookup('claude-x')!;
      expect(c.tools, false);
      expect(c.vision, false);
      expect(c.contextWindow, 200000);

      expect(ModelRegistry.fromModelsDev('{bad').size, 0);
      expect(ModelRegistry.fromModelsDev('{"p":{}}').size, 0);
      expect(ModelRegistry.fromModelsDev('{"p":{"models":{"m":123}}}').size, 0);
    });
  });

  // ───────────── 6) resolveTaskModels / presets / 连接测试 ─────────────
  group('resolveTaskModels', () {
    test('空值 / 缺键一律回落 defaultModel，非空值保留', () {
      final r = resolveTaskModels(<String, dynamic>{
        'fast': '',
        'memory': null,
        'ocr': '   ',
        'translate': 'tr-model',
      }, 'def');
      expect(r['fast'], 'def');
      expect(r['memory'], 'def');
      expect(r['ocr'], 'def');
      expect(r['translate'], 'tr-model');
      expect(r['ui'], 'def');
      expect(r['title'], 'def');
      expect(r['summary'], 'def');
      expect(r.length, 7);
    });

    test('全空 cfg 返回全 defaultModel', () {
      final r = resolveTaskModels(<String, dynamic>{}, 'DEFAULT');
      for (final v in r.values) {
        expect(v, 'DEFAULT');
      }
    });
  });

  group('builtinProviderPresets', () {
    test('≥10 家且字段完整、protocol 合法', () {
      expect(builtinProviderPresets.length, greaterThanOrEqualTo(10));
      final names = <String>{
        for (final p in UpstreamProtocol.values) protocolName(p),
      };
      for (final p in builtinProviderPresets) {
        expect(p.name, isNotEmpty);
        expect(p.base, startsWith('http'));
        expect(p.protocol, isIn(names), reason: p.name);
        expect(p.models, isNotEmpty, reason: p.name);
        final j = p.toJson();
        expect(j.keys,
            containsAll(<String>['name', 'base', 'protocol', 'models']));
      }
      final protocolSet = <String>{
        for (final p in builtinProviderPresets) p.protocol,
      };
      expect(protocolSet.length, greaterThanOrEqualTo(3));
    });
  });

  group('buildConnectionTestSpec', () {
    test('openaiChat：GET /models + Bearer；不真的发网络', () {
      final s = buildConnectionTestSpec(
          'https://api.openai.com/v1/', 'K', UpstreamProtocol.openaiChat);
      expect(s['method'], 'GET');
      expect(s['uri'].toString(), contains('/models'));
      expect((s['headers'] as Map)['authorization'], 'Bearer K');
      expect(s['body'], '');
    });

    test('anthropic：x-api-key + anthropic-version；google：key 参数', () {
      final a = buildConnectionTestSpec('https://api.anthropic.com', 'AK',
          UpstreamProtocol.anthropicMessages);
      expect((a['headers'] as Map)['x-api-key'], 'AK');
      expect((a['headers'] as Map)['anthropic-version'], '2023-06-01');

      final g = buildConnectionTestSpec(
          'https://generativelanguage.googleapis.com',
          'GK',
          UpstreamProtocol.googleGenerative);
      expect(g['uri'].toString(), contains('v1beta/models'));
      expect(g['uri'].toString(), contains('key=GK'));

      final noKey = buildConnectionTestSpec(
          'https://generativelanguage.googleapis.com',
          '',
          UpstreamProtocol.googleGenerative);
      expect(noKey['uri'].toString(), isNot(contains('key=')));
    });
  });
}

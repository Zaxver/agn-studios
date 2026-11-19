// v1.4.34 · 审计 2026-11 bug #1 回归：主聊天路径 usage 归一化。
//
// 断点（深度功能审计报告 §四.1）：
//   llm.dart 流式 `usage = Map.from(j['usage'])` 原样透传 → _finish 里
//   `usage['prompt_tokens'] as int` 崩溃。触发条件任一：
//   ① OpenAI 兼容上游返回 Anthropic 风格 input/output_tokens；
//   ② usage 字段缺失 / null / 字符串。
//   网关路径有 normalizeUsage 兼容两套字段，但主聊天路径未复用（架构不一致）。
//
// 本测试自包含真实 HTTP 往返（不依赖外网/真机），验证：
//   1) 流式 Anthropic 风格 usage → 落库/统计双字段兼容、绝不崩溃；
//   2) 流式 usage 缺失 → 字符估算兜底 + estimated 如实标注（不伪造 0）；
//   3) 流式 usage 畸形（字符串/null）→ 估算兜底不崩；
//   4) 非流式 Anthropic 风格 usage → 同样归一化落库；
//   5) 常规 OpenAI 风格 usage → 数值保持真实，零回归。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String base;
  // 由测试用例临时注入的流式响应行
  List<String> sseLines = const [];
  Map<String, dynamic> nonStreamBody = const {};

  setUp(() async {
    sseLines = const [];
    nonStreamBody = const {};
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}/v1';
    server.listen((HttpRequest req) async {
      await utf8.decoder.bind(req).join();
      req.response.statusCode = 200;
      if (sseLines.isNotEmpty) {
        req.response.headers.contentType = ContentType.parse(
            'text/event-stream; charset=utf-8');
        req.response.write(sseLines.join('\n\n'));
        req.response.write('\n\n');
      } else {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(nonStreamBody));
      }
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  Store seedStore({bool stream = true}) {
    final dir = Directory.systemTemp.createTempSync('agn-v1434-usage-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    s.providers.add(<String, dynamic>{
      'name': 'P1',
      'base': base,
      'protocol': 'openai_chat',
    });
    s.models.add(<String, dynamic>{
      'id': 'm1',
      'prov': 'P1',
      'on': true,
      'ctx': 4096,
    });
    s.keys.add(<String, dynamic>{
      'kid': 'k1',
      'realKey': 'KEY_FOR_TEST',
      'prov': 'P1',
      'status': 'available',
      'req': 0,
      'ok': 0,
      'fail': 0,
      'rpm': 0,
      'tpm': 0,
      'tftt': 0,
    });
    if (!stream) {
      // 流式开关在 general.stream（llm.dart:1298 读取段），非 gateway
      final general =
          Map<String, dynamic>.from(s.config['general'] as Map? ?? const {});
      general['stream'] = false;
      s.config['general'] = general;
    }
    return s;
  }

  Future<Map<String, dynamic>> runChat(Store s, String text) async {
    final llm = LlmService(s);
    final conv = s.createConversation('');
    final events = <Map<String, dynamic>>[];
    await llm.streamChat(
      convId: conv['id'] as String,
      content: text,
      model: 'm1',
      onEvent: events.add,
    );
    return {
      'events': events,
      'done': events.lastWhere((e) => e['type'] == 'done',
          orElse: () => const <String, dynamic>{}),
    };
  }

  test('B1 流式 Anthropic 风格 usage（input/output_tokens）不崩且双字段落库',
      () async {
    sseLines = const [
      'data: {"choices":[{"delta":{"content":"你好"}}]}',
      'data: {"choices":[],"usage":{"input_tokens":7,"output_tokens":3}}',
      'data: [DONE]',
    ];
    final s = seedStore();
    final out = await runChat(s, '问个问题');
    final done = out['done'] as Map<String, dynamic>;
    // 修复前：usage 原样透传 input/output_tokens → _finish `as int` 抛
    // "type 'Null' is not a subtype of type 'int'"，落库/统计中断。
    expect(done['type'], 'done', reason: '流式完成后必须收到 done 而非异常中断');
    final usage = done['usage'] as Map<String, dynamic>;
    expect(usage['prompt_tokens'], 7, reason: 'input_tokens 应互译为 prompt_tokens');
    expect(usage['completion_tokens'], 3);
    expect(usage['input_tokens'], 7, reason: '原 Anthropic 字段应保留');
    // 统计落库正常（修复前在此崩溃）
    expect(s.stats['total_prompt_tokens'], greaterThanOrEqualTo(7));
    expect(s.stats['total_completion_tokens'], greaterThanOrEqualTo(3));
    // 会话消息落库 usage 同样归一化
    final conv = s.conversations.first;
    final last = (conv['messages'] as List).last as Map<String, dynamic>;
    expect((last['usage'] as Map)['prompt_tokens'], 7);
  });

  test('B2 流式无 usage → 字符估算兜底 + estimated 如实标注（不伪造 0）',
      () async {
    sseLines = const [
      'data: {"choices":[{"delta":{"content":"估算回复"}}]}',
      'data: [DONE]',
    ];
    final s = seedStore();
    final out = await runChat(s, '估算问题');
    final done = out['done'] as Map<String, dynamic>;
    final usage = done['usage'] as Map<String, dynamic>;
    expect(usage['estimated'], isTrue);
    expect(usage['prompt_tokens'], greaterThan(0));
    expect(usage['completion_tokens'], greaterThan(0));
    expect(usage['total_tokens'],
        usage['prompt_tokens'] + usage['completion_tokens']);
    // 未提供真实值也不写死 0
    expect(s.stats['total_prompt_tokens'], greaterThan(0));
  });

  test('B3 流式 usage 畸形（字符串）→ 估算兜底不崩', () async {
    sseLines = const [
      'data: {"choices":[{"delta":{"content":"畸形响应回复"}}]}',
      'data: {"choices":[],"usage":"not-a-map"}',
      'data: [DONE]',
    ];
    final s = seedStore();
    final out = await runChat(s, '畸形测试');
    final done = out['done'] as Map<String, dynamic>;
    expect(done['type'], 'done', reason: '畸形 usage 也不应中断落库');
    final usage = done['usage'] as Map<String, dynamic>;
    expect(usage['prompt_tokens'], greaterThan(0));
    expect(usage['estimated'], isTrue);
  });

  test('B4 非流式 Anthropic 风格 usage → 归一化落库（stream=false 路径）',
      () async {
    nonStreamBody = <String, dynamic>{
      'choices': <Map<String, dynamic>>[
        <String, dynamic>{
          'index': 0,
          'message': <String, dynamic>{'role': 'assistant', 'content': '非流式回复'},
          'finish_reason': 'stop',
        }
      ],
      'usage': <String, dynamic>{'input_tokens': 11, 'output_tokens': 5},
    };
    final s = seedStore(stream: false);
    final out = await runChat(s, '非流式问题');
    final done = out['done'] as Map<String, dynamic>;
    expect(done['type'], 'done');
    final usage = done['usage'] as Map<String, dynamic>;
    expect(usage['prompt_tokens'], 11, reason: 'input_tokens 应互译');
    expect(usage['completion_tokens'], 5);
    expect(s.stats['total_prompt_tokens'], greaterThanOrEqualTo(11));
  });

  test('B5 常规 OpenAI 风格 usage → 真实数值保留，零回归', () async {
    sseLines = const [
      'data: {"choices":[{"delta":{"content":"常规回复"}}]}',
      'data: {"choices":[],"usage":{"prompt_tokens":21,"completion_tokens":9,"total_tokens":30}}',
      'data: [DONE]',
    ];
    final s = seedStore();
    final out = await runChat(s, '常规测试');
    final done = out['done'] as Map<String, dynamic>;
    final usage = done['usage'] as Map<String, dynamic>;
    expect(usage['prompt_tokens'], 21);
    expect(usage['completion_tokens'], 9);
    expect(usage['estimated'], isFalse,
        reason: '上游给了真实值就不应有 estimated=true 标注');
    expect(s.stats['total_prompt_tokens'], greaterThanOrEqualTo(21));
  });
}

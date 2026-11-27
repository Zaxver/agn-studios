// v3 审计报告 §7.5（第七十三批）：工具确认门（提问卡/授权卡）回归测试。
//
// 覆盖：
//   T1) 未启用（默认 enabled:false）→ 工具直接执行，无确认事件零回归；
//   T2) 命中名单 → confirm_request 事件（id/tool/args/conversation_id/
//       timeout_sec）+ REST 回传 allow → 工具真执行；
//   T3) 短时限注入 + 不回传 → 超时=拒绝，拒绝结果如实回灌（不伪造成功）；
//       迟到回传 → 404；
//   T4) allow_always → 同会话二次调用不再发确认事件（直接放行执行）；
//       换会话记忆不串；
//   T5) decision 非法 → 400；越权 convId → 404；伪造 id → 404；
//       未注入 LlmService → 503。
//
// 全链路走真实 streamChat（mock 上游 SSE 真发 tool_calls，HttpServer.bind
// 自包含模式）；gate 经 LlmService 构造注入短时限（不真等 30s）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/llm_context.dart' show LlmRequestContext, runWithLlmContext;
import 'package:agn_server/store.dart';
import 'package:agn_server/tool_confirm_gate.dart'
    show ConfirmDecision, ConfirmPending, ToolConfirmGate;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String base;

  setUp(() async {
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}/v1';
  });
  tearDown(() async {
    await server.close(force: true);
  });

  /// mock 上游：第 1 轮发 tool_call（calculate 1+1），其后轮发最终回答。
  /// 每个用例自行 server.listen 覆盖处理逻辑。
  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-b73-confirm-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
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
    return s;
  }

  void enableGate(Store s, List<String> tools) {
    s.config['extras'] = <String, dynamic>{
      'tool_confirm': <String, dynamic>{'enabled': true, 'tools': tools},
    };
  }

  /// SSE 流内容：第一轮带 tool_call，之后每轮给最终回答。
  /// mockRound 跨 test 累积——每个用例调用本函数时重置为 0。
  int mockRound = 0;
  void mockUpstreamToolCall() {
    mockRound = 0;
    server.listen((HttpRequest req) async {
      await utf8.decoder.bind(req).join();
      mockRound++;
      req.response.statusCode = 200;
      req.response.headers.contentType =
          ContentType.parse('text/event-stream; charset=utf-8');
      final List<String> lines;
      if (mockRound == 1) {
        lines = [
          jsonEncode({
            'choices': [
              {
                'delta': {
                  'tool_calls': [
                    {
                      'index': 0,
                      'id': 'call_b73',
                      'function': {
                        'name': 'calculate',
                        'arguments': '{"expression":"1+1"}',
                      },
                    }
                  ]
                }
              },
            ],
          }),
          jsonEncode({
            'choices': [
              {'delta': {}}
            ],
            'usage': {'prompt_tokens': 5, 'completion_tokens': 2},
          }),
        ];
      } else {
        lines = [
          jsonEncode({
            'choices': [
              {'delta': {'content': '完成'}}
            ],
            'usage': {'prompt_tokens': 9, 'completion_tokens': 2},
          }),
        ];
      }
      for (final line in lines) {
        req.response.write('data: $line\n\n');
        await req.response.flush();
      }
      req.response.write('data: [DONE]\n\n');
      await req.response.close();
    });
  }

  /// 跑一轮 streamChat（生产 chat.dart 同构：Zone 内注入 convId——
  /// 确认门的会话归属读 currentLlmContext()）。
  Future<List<Map<String, dynamic>>> runChat(
      LlmService llm, String convId, String text,
      void Function(Map<String, dynamic>)? extra) async {
    final events = <Map<String, dynamic>>[];
    await runWithLlmContext(
      LlmRequestContext(convId: convId),
      () => llm.streamChat(
        convId: convId,
        content: text,
        model: 'm1',
        onEvent: (ev) {
          events.add(ev);
          extra?.call(ev);
        },
      ),
    );
    return events;
  }

  test('T1: 未启用（默认）→ 工具直接执行，无 confirm_request 事件', () async {
    final s = seedStore();
    final llm = LlmService(s);
    final convId = (s.createConversation('T1') as Map)['id'] as String;
    mockUpstreamToolCall();
    final events = await runChat(llm, convId, '算 1+1', null);
    expect(events.where((e) => e['type'] == 'confirm_request'), isEmpty,
        reason: '门未启用时绝不发确认事件（零回归）');
    final toolResults =
        events.where((e) => e['type'] == 'tool_result').toList();
    expect(toolResults, isNotEmpty);
    expect(toolResults.first['success'], isTrue, reason: 'calculate 应真执行');
    expect(llm.confirmGate.pendingCount, 0);
  });

  test('T2: 命中名单 → confirm_request 事件 + REST 回传 allow → 工具执行',
      () async {
    final s = seedStore();
    enableGate(s, ['calculate']);
    // 注入短时限（3s）：既覆盖超时语义又不拖慢测试。
    final llm = LlmService(s,
        confirmGate: ToolConfirmGate(timeout: const Duration(seconds: 3)));
    final convId = (s.createConversation('T2') as Map)['id'] as String;
    final router = shelf_router.Router();
    ApiExtras(s, llm: llm).register(router);
    mockUpstreamToolCall();
    final events = await runChat(llm, convId, '算 1+1', (ev) {
      if (ev['type'] == 'confirm_request') {
        // 异步 REST 回传 allow（不阻塞事件循环）。
        unawaited(() async {
          final req = shelf.Request(
              'POST', Uri.parse('http://localhost:11828/api/chat/confirm'),
              body: jsonEncode({
                'convId': convId,
                'id': ev['id'],
                'decision': 'allow',
              }),
              headers: {'content-type': 'application/json'});
          await router.call(req);
        }());
      }
    });
    final confirmEvents =
        events.where((e) => e['type'] == 'confirm_request').toList();
    expect(confirmEvents, hasLength(1), reason: '命中名单必须发一次确认事件');
    final ev = confirmEvents.first;
    expect(ev['tool'], 'calculate');
    expect((ev['args'] as Map)['expression'], '1+1');
    expect(ev['conversation_id'], convId);
    expect(ev['id'], isNotEmpty);
    expect(ev['timeout_sec'], 3);
    // allow 放行 → 工具真实执行。
    final toolResults =
        events.where((e) => e['type'] == 'tool_result').toList();
    expect(toolResults.first['success'], isTrue);
    expect(llm.confirmGate.pendingCount, 0);
  });

  test('T3: 超时 → 拒绝结果如实回灌（不伪造成功）；迟到回传 → 404', () async {
    final s = seedStore();
    enableGate(s, ['calculate']);
    // 注入 600ms 短时限：不回传，等超时。
    final llm = LlmService(s,
        confirmGate: ToolConfirmGate(timeout: const Duration(milliseconds: 600)));
    final convId = (s.createConversation('T3') as Map)['id'] as String;
    final router = shelf_router.Router();
    ApiExtras(s, llm: llm).register(router);
    mockUpstreamToolCall();
    final events = await runChat(llm, convId, '算 1+1', null);
    // 超时=拒绝：工具结果 success=false + 超时文案（绝不伪造成功）。
    final toolResults =
        events.where((e) => e['type'] == 'tool_result').toList();
    expect(toolResults, isNotEmpty);
    expect(toolResults.first['success'], isFalse,
        reason: '超时=拒绝，绝不伪造成功');
    expect((toolResults.first['output'] as String).contains('超时'), isTrue);
    expect(llm.confirmGate.pendingCount, 0, reason: '超时后无死条目');
    // 落库：工具结果在 parts/tool_calls 里带拒绝语义（回灌上游的是同一结果）。
    final done =
        events.lastWhere((e) => e['type'] == 'done', orElse: () => <String, dynamic>{});
    expect(done['type'], 'done');
    // 迟到回传（拿事件的 id）→ 404 如实告知。
    final confirmEv =
        events.firstWhere((e) => e['type'] == 'confirm_request');
    final req = shelf.Request('POST',
        Uri.parse('http://localhost:11828/api/chat/confirm'),
        body: jsonEncode(
            {'convId': convId, 'id': confirmEv['id'], 'decision': 'allow'}),
        headers: {'content-type': 'application/json'});
    final resp = await router.call(req);
    expect(resp.statusCode, 404, reason: '超时后的迟到回传必须如实拒绝');
  });

  test('T4: allow_always → 同会话二次不再确认；换会话记忆不串', () async {
    final s = seedStore();
    enableGate(s, ['calculate']);
    final llm = LlmService(s,
        confirmGate: ToolConfirmGate(timeout: const Duration(seconds: 3)));
    final convId = (s.createConversation('T4') as Map)['id'] as String;
    mockUpstreamToolCall();
    final events = await runChat(llm, convId, '算 1+1', (ev) {
      if (ev['type'] == 'confirm_request') {
        llm.confirmGate
            .resolve(ev['id'] as String, ConfirmDecision.allowAlways);
      }
    });
    expect(events.where((e) => e['type'] == 'confirm_request').length, 1);
    expect(llm.confirmGate.sessionAllows(convId, 'calculate'), isTrue,
        reason: 'allow_always 已写入会话级记忆');
    // 同会话二次调用：重置 mock 计数（下一轮 chat 再发一次 tool_call）。
    mockRound = 0;
    final events2 = await runChat(llm, convId, '再算一遍', null);
    expect(events2.where((e) => e['type'] == 'confirm_request'), isEmpty,
        reason: 'allow_always 后同会话不再发确认事件');
    final toolResults2 =
        events2.where((e) => e['type'] == 'tool_result').toList();
    expect(toolResults2.first['success'], isTrue,
        reason: '会话级放行后工具直接执行');
    // 换会话：记忆不串（重新确认）。
    final conv2Id = (s.createConversation('T4b') as Map)['id'] as String;
    expect(llm.confirmGate.sessionAllows(conv2Id, 'calculate'), isFalse);
  });

  test('T5: decision 非法 → 400；越权 convId → 404；伪造 id → 404；无 llm → 503',
      () async {
    final s = seedStore();
    enableGate(s, ['calculate']);
    final llm = LlmService(s);
    final router = shelf_router.Router();
    ApiExtras(s, llm: llm).register(router);
    Future<Map<String, dynamic>> call(Map<String, dynamic> body) async {
      final req = shelf.Request('POST',
          Uri.parse('http://localhost:11828/api/chat/confirm'),
          body: jsonEncode(body),
          headers: {'content-type': 'application/json'});
      final resp = await router.call(req);
      return {'status': resp.statusCode, 'json': jsonDecode(await resp.readAsString())};
    }

    // 挂起一个条目（会话 c-b73）——直接经 gate 注册（生产同一实例）。
    final wait = llm.confirmGate.create(ConfirmPending(
        id: 'b73-t5', tool: 'calculate', args: {}, convId: 'c-b73'));
    // 非法 decision → 400。
    expect((await call({'convId': 'c-b73', 'id': 'b73-t5', 'decision': 'yes'}))['status'], 400);
    // 越权 convId → 404。
    expect((await call({'convId': 'other', 'id': 'b73-t5', 'decision': 'deny'}))['status'], 404);
    // 正常回传 allow → 200。
    final r3 = await call({'convId': 'c-b73', 'id': 'b73-t5', 'decision': 'allow'});
    expect(r3['status'], 200);
    expect((r3['json'] as Map)['ok'], isTrue);
    final outcome = await wait.awaitDecision();
    expect(outcome.decision, ConfirmDecision.allow);
    // 已结束 id 迟到回传 → 404。
    expect((await call({'convId': 'c-b73', 'id': 'b73-t5', 'decision': 'deny'}))['status'], 404);
    // 伪造 id → 404。
    expect((await call({'convId': '', 'id': 'ghost', 'decision': 'deny'}))['status'], 404);
    // 未注入 llm 的 ApiExtras → 503。
    final router2 = shelf_router.Router();
    ApiExtras(s).register(router2);
    final req2 = shelf.Request('POST',
        Uri.parse('http://localhost:11828/api/chat/confirm'),
        body: jsonEncode({'id': 'x', 'decision': 'deny'}),
        headers: {'content-type': 'application/json'});
    final resp2 = await router2.call(req2);
    expect(resp2.statusCode, 503);
  });
}
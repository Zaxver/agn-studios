// v5 审计批：P2-34 reasoning_effort 多协议映射。
//
// 接线前：builtinOverrides 仅在 openaiChat 协议注入 reasoning_effort
// （llm.dart:1969-1980），主调用点根本不传 protocolOptions——其余三协议
// （Responses / Anthropic / Gemini）下用户切思考档位完全无效（假开关）。
//
// 接线后：
//   T1-T4 纯函数 effortProtocolOptions 映射断言（Responses/Anthropic/
//         Gemini 各协议键 + off/未知值零注入 + openaiChat 不经此路径）。
//   T5-T7 mock 上游捕获全链路：anthropic → thinking {type:'enabled',
//         budget_tokens:N}；gemini → generationConfig.thinkingConfig.
//         thinkingBudget；responses → reasoning.effort。
//   T8 零回归：effort off（默认）时三协议请求体无思考键。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/provider_spec.dart'
    show UpstreamProtocol, effortProtocolOptions;
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  group('P2-34 纯函数映射 effortProtocolOptions', () {
    test('T1 off / null / 未知 → 空 Map（零注入）', () {
      for (final p in UpstreamProtocol.values) {
        expect(effortProtocolOptions(protocol: p, effort: null), isEmpty);
        expect(effortProtocolOptions(protocol: p, effort: 'off'), isEmpty);
        expect(effortProtocolOptions(protocol: p, effort: ''), isEmpty);
        expect(effortProtocolOptions(protocol: p, effort: 'bogus'), isEmpty);
      }
    });

    test('T2 anthropic：六档 → budget_tokens（1024/2048/8192/16384/32768）', () {
      for (final e in [
        ['low', 1024],
        ['medium', 2048],
        ['high', 8192],
        ['xhigh', 16384],
        ['max', 32768],
      ]) {
        final out = effortProtocolOptions(
            protocol: UpstreamProtocol.anthropicMessages, effort: e[0] as String);
        expect(out['anthropic_thinking'],
            {'type': 'enabled', 'budget_tokens': e[1]});
      }
    });

    test('T3 gemini：六档 → thinkingBudget（512/1024/2048/4096/8192）', () {
      for (final e in [
        ['low', 512],
        ['medium', 1024],
        ['high', 2048],
        ['xhigh', 4096],
        ['max', 8192],
      ]) {
        final out = effortProtocolOptions(
            protocol: UpstreamProtocol.googleGenerative, effort: e[0] as String);
        expect(out['gemini_thinking_budget'], e[1]);
      }
    });

    test('T4 openaiChat 不经 protocolOptions（空 Map，避免与既有路径双写）', () {
      for (final e in ['low', 'medium', 'high', 'xhigh', 'max']) {
        expect(
            effortProtocolOptions(
                protocol: UpstreamProtocol.openaiChat, effort: e),
            isEmpty);
      }
    });
  });

  // —— 全链路 mock 上游（复用 lightning 测试 harness 模式）——
  group('P2-34 全链路 mock 上游', () {
    late Directory tmp;
    late Store store;
    late LlmService llm;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('agn-v5-p34-');
      store = Store(tmp.path)..seed();
      llm = LlmService(store);
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });

    // 按协议返回最小合法响应（decodeNonStreamResponse 各分支形状）。
    Map<String, dynamic> respOf(String protocol) {
      switch (protocol) {
        case 'gemini':
          return {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'ok'}
                  ],
                  'role': 'model'
                }
              }
            ]
          };
        case 'anthropic_messages':
          return {
            'content': [
              {'type': 'text', 'text': 'ok'}
            ]
          };
        case 'openai_responses':
          return {
            'output': [
              {
                'type': 'message',
                'content': [
                  {'type': 'output_text', 'text': 'ok'}
                ]
              }
            ]
          };
        default:
          return {
            'choices': [
              {
                'message': {'role': 'assistant', 'content': 'ok'}
              }
            ]
          };
      }
    }

    // 起 mock 上游 + 注入 provider/model/key + 关流式，返回捕获的请求体。
    // 每次 runChat 用唯一 provider 名（同一 store 内多协议并存互不干扰，
    // _providerOf 按名查找不会串台）。
    var callSeq = 0;
    Future<Map<String, dynamic>> runChat({
      required String protocol,
      required String effort,
    }) async {
      final pname = 'P${callSeq++}';
      final mid = 'm${callSeq}';
      final srv = await HttpServer.bind('127.0.0.1', 0);
      Map<String, dynamic>? captured;
      srv.listen((HttpRequest req) async {
        final body = jsonDecode(await utf8.decoder.bind(req).join())
            as Map<String, dynamic>;
        captured = body;
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(respOf(protocol)));
        await req.response.close();
      });
      addTearDown(() => srv.close(force: true));
      store.providers.add({
        'name': pname,
        'base': 'http://127.0.0.1:${srv.port}/v1',
        'protocol': protocol,
      });
      store.models.add({
        'id': mid,
        'prov': pname,
        'on': true,
        'ctx': 4096,
      });
      final general =
          Map<String, dynamic>.from(store.config['general'] as Map? ?? const {});
      general['stream'] = false;
      store.config['general'] = general;
      store.keys.add(<String, dynamic>{
        'kid': 'k$callSeq',
        'realKey': 'KEY_FOR_TEST',
        'prov': pname,
        'status': 'available',
        'req': 0,
        'ok': 0,
        'fail': 0,
        'rpm': 0,
        'tpm': 0,
        'tftt': 0,
      });
      final conv = store.createConversation('');
      await llm.streamChat(
        convId: conv['id'] as String,
        content: 'hi',
        model: mid,
        effort: effort,
        onEvent: (_) {},
      );
      expect(captured, isNotNull, reason: 'mock 上游应捕获到请求');
      return captured!;
    }

    test('T5 anthropic：effort=high → thinking budget_tokens 8192', () async {
      final body =
          await runChat(protocol: 'anthropic_messages', effort: 'high');
      expect(body['thinking'],
          {'type': 'enabled', 'budget_tokens': 8192},
          reason: 'anthropic 协议应注入 thinking {type, budget_tokens}');
    });

    test('T6 gemini：effort=medium → thinkingBudget 1024', () async {
      final body = await runChat(protocol: 'gemini', effort: 'medium');
      final gc = body['generationConfig'] as Map<String, dynamic>;
      expect(gc['thinkingConfig'], {'thinkingBudget': 1024},
          reason: 'gemini 应注入 generationConfig.thinkingConfig.thinkingBudget');
    });

    test('T7 responses：effort=xhigh → reasoning.effort', () async {
      final body = await runChat(protocol: 'openai_responses', effort: 'xhigh');
      expect(body['reasoning'], {'effort': 'xhigh'},
          reason: 'Responses 协议应注入 reasoning.effort');
    });

    test('T8 零回归：effort off（默认）时三协议请求体无思考键', () async {
      final a = await runChat(protocol: 'anthropic_messages', effort: 'off');
      expect(a.containsKey('thinking'), isFalse);
      final g = await runChat(protocol: 'gemini', effort: 'off');
      expect((g['generationConfig'] as Map?)?.containsKey('thinkingConfig'),
          isFalse);
      final r = await runChat(protocol: 'openai_responses', effort: 'off');
      expect(r.containsKey('reasoning'), isFalse);
    });
  });
}
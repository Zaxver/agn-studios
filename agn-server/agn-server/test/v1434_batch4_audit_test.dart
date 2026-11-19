// v1.4.34 · 审计 2026-11 §二.11 回归：同会话多模型对比。
//
// 断点（深度功能审计报告 §二.11）：OpenAI playground 风格的多模型对比缺位，
// 只能逐个手动切换模型重发同一 prompt。修复补：
//   1) LlmService.compareModels：同一 prompt 发给指定模型（或全部启用模型，
//      上限 4），逐模型独立容错，失败如实带 error（绝不伪造）；
//   2) _callUpstreamOnce 增加 modelIdOverride 零回归参数——未传时保持原
//      「选第一个启用模型」行为；
//   3) POST /api/advanced/compare 路由。
//
// 本测试自包含真实 HTTP 往返（不依赖外网/真机），验证：
//   L1) 多模型 mock：两个模型分别返回不同内容 → compareModels 逐模型返回
//       {model, ok, content, duration_ms}，命中各自模型的路由；
//   L2) 独立容错：上游对 m2 返回 500 → m2 {ok:false, error} 如实失败，
//       m1 不受影响（单模失败不炸整批）；
//   L3) modelIdOverride 零回归：未指定 override 时选第一个启用模型（原行为）；
//   L4) 关闭的模型跳过（on:false 不参与对比）；
//   L5) 上限 4：超过 4 个启用模型时只取前 4 个（防资源滥用）；
//   M1) POST /api/advanced/compare：缺 prompt → 400；
//   M2) POST /api/advanced/compare：llm 未初始化 → 503；
//   M3) POST /api/advanced/compare：正常调用 → {ok, prompt, results}。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api_advanced.dart' show ApiAdvanced;
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart' show Router;
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String base;
  // mock 上游：按请求体里的 model 字段分发不同响应
  final modelCalls = <String>[];
  Map<String, int> statusByModel = {};
  Map<String, String> contentByModel = {};

  setUp(() async {
    modelCalls.clear();
    statusByModel = {};
    contentByModel = {};
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}/v1';
    server.listen((HttpRequest req) async {
      final body = await utf8.decoder.bind(req).join();
      Map<String, dynamic> parsed = const {};
      try {
        parsed = jsonDecode(body) as Map<String, dynamic>;
      } catch (_) {}
      final model = (parsed['model'] ?? '').toString();
      modelCalls.add(model);
      final status = statusByModel[model] ?? 200;
      req.response.statusCode = status;
      req.response.headers.contentType = ContentType.json;
      if (status == 200) {
        final content = contentByModel[model] ?? 'content-for-$model';
        req.response.write(jsonEncode(<String, dynamic>{
          'id': 'chatcmpl-x',
          'object': 'chat.completion',
          'model': model,
          'choices': <dynamic>[
            <String, dynamic>{
              'index': 0,
              'message': <String, dynamic>{
                'role': 'assistant',
                'content': content,
              },
              'finish_reason': 'stop',
            }
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': 5,
            'completion_tokens': 3,
            'total_tokens': 8,
          },
        }));
      } else {
        req.response.write(jsonEncode(<String, dynamic>{
          'error': <String, dynamic>{'message': 'mock upstream error'},
        }));
      }
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  Store seedStore({int modelCount = 2}) {
    final dir = Directory.systemTemp.createTempSync('agn-v1434-batch4-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    s.providers.add(<String, dynamic>{
      'name': 'P1',
      'base': base,
      'protocol': 'openai_chat',
    });
    s.keys.add(<String, dynamic>{
      'kid': 'k1',
      'realKey': 'KEY_FOR_TEST',
      'prov': 'P1',
      'status': 'available',
      'req': 0,
      'ok': 0,
      'fail': 0,
    });
    for (var i = 1; i <= modelCount; i++) {
      s.models.add(<String, dynamic>{
        'id': 'm$i',
        'prov': 'P1',
        'on': true,
        'ctx': 4096,
      });
    }
    return s;
  }

  Router buildRouter(Store s, LlmService? llm) {
    final router = Router();
    ApiAdvanced(s, llm: llm, workspaceDir: Directory.systemTemp.path)
        .register(router);
    return router;
  }

  group('L. LlmService.compareModels（§二.11）', () {
    test('L1 多模型对比：逐模型返回内容与耗时', () async {
      final s = seedStore(modelCount: 2);
      contentByModel['m1'] = '答案来自模型一';
      contentByModel['m2'] = '答案来自模型二';
      final llm = LlmService(s);
      final out = await llm.compareModels('你好', const ['m1', 'm2']);
      expect(out, hasLength(2));
      expect(modelCalls.toSet(), {'m1', 'm2'});
      final byModel = {for (final r in out) r['model'] as String: r};
      expect(byModel['m1']!['ok'], true);
      expect(byModel['m1']!['content'], '答案来自模型一');
      expect(byModel['m2']!['ok'], true);
      expect(byModel['m2']!['content'], '答案来自模型二');
      for (final r in out) {
        expect(r['duration_ms'], isA<int>());
        expect(r['duration_ms'] as int, greaterThanOrEqualTo(0));
      }
    });

    test('L2 独立容错：单模型失败不影响其他', () async {
      final s = seedStore(modelCount: 2);
      statusByModel['m2'] = 500;
      contentByModel['m1'] = 'm1 还能正常回答';
      final llm = LlmService(s);
      final out = await llm.compareModels('你好', const ['m1', 'm2']);
      expect(out, hasLength(2));
      final byModel = {for (final r in out) r['model'] as String: r};
      expect(byModel['m1']!['ok'], true);
      expect(byModel['m1']!['content'], 'm1 还能正常回答');
      expect(byModel['m2']!['ok'], false);
      expect(byModel['m2']!['error'], isNotNull);
      expect(byModel['m2']!['content'], '');
    });

    test('L3 modelIdOverride 零回归：未指定时选第一个启用模型', () async {
      final s = seedStore(modelCount: 2);
      contentByModel['m1'] = 'first';
      final llm = LlmService(s);
      // completeOnce（OCR 等后台任务）不传 override → 仍选 m1（原行为）
      final content = await llm.completeOnce(
        <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'hi'},
        ],
        32,
      );
      expect(content, 'first');
      expect(modelCalls, ['m1']);
    });

    test('L4 关闭的模型跳过', () async {
      final s = seedStore(modelCount: 2);
      s.models[1]['on'] = false; // m2 关闭
      contentByModel['m1'] = 'only-m1';
      final llm = LlmService(s);
      final out = await llm.compareModels('你好', const []);
      expect(out, hasLength(1));
      expect(out.first['model'], 'm1');
      expect(out.first['ok'], true);
      expect(modelCalls, ['m1']);
    });

    test('L5 上限 4 个模型', () async {
      final s = seedStore(modelCount: 6);
      final llm = LlmService(s);
      final out = await llm.compareModels('你好', const []);
      expect(out, hasLength(4));
      expect(modelCalls, hasLength(4));
    });
  });

  group('M. POST /api/advanced/compare（§二.11 REST）', () {
    test('M1 缺 prompt → 400', () async {
      final s = seedStore(modelCount: 1);
      final router = buildRouter(s, null);
      final resp = await router.call(Request(
        'POST',
        Uri.parse('http://localhost/api/advanced/compare'),
        body: jsonEncode(<String, dynamic>{'models': ['m1']}),
        headers: <String, String>{'host': 'localhost:11828'},
      ));
      expect(resp.statusCode, 400);
      final body =
          jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      expect(body['error'], contains('prompt'));
    });

    test('M2 llm 未初始化 → 503', () async {
      final s = seedStore(modelCount: 1);
      final router = buildRouter(s, null);
      final resp = await router.call(Request(
        'POST',
        Uri.parse('http://localhost/api/advanced/compare'),
        body: jsonEncode(<String, dynamic>{'prompt': '你好'}),
        headers: <String, String>{'host': 'localhost:11828'},
      ));
      expect(resp.statusCode, 503);
    });

    test('M3 正常调用 → {ok, prompt, results}', () async {
      final s = seedStore(modelCount: 2);
      contentByModel['m1'] = 'A';
      contentByModel['m2'] = 'B';
      final llm = LlmService(s);
      final router = buildRouter(s, llm);
      final resp = await router.call(Request(
        'POST',
        Uri.parse('http://localhost/api/advanced/compare'),
        body: jsonEncode(<String, dynamic>{
          'prompt': '对比测试',
          'models': ['m1', 'm2'],
        }),
        headers: <String, String>{'host': 'localhost:11828'},
      ));
      expect(resp.statusCode, 200);
      final body =
          jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      expect(body['ok'], true);
      expect(body['prompt'], '对比测试');
      expect(body['results'], hasLength(2));
    });
  });
}
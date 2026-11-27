// v3 审计报告 7.4（第七十二批）：模型级配置 + /api/models/fetch 双入口。
//
// 验证（自包含，纯本地 + mock 上游，沿用 batch31 模式）：
//  T1) /api/models/fetch {prov} 成功：provider base + 任一可用 Key →
//      GET {base}/v1/models → {ok, models}（mock HttpServer 随机端口，
//      store.providers.first 的 base 指向 mock，校验 Authorization 头）
//  T2) 上游失败如实报错：mock 返回 500 → 502 + error（不伪造成功）
//  T3) 字段兼容：旧模型数据（无新字段）读取不崩、缺省值正确；
//      PATCH 不带新字段 → 零破坏；带新字段 → 落库规范值
//  T4) 非法输入 400：max_output 越界 / input_types 非法 / thinking_level 非法
//  T5) 无可用 Key / provider 不存在 → 如实报错
//  T6) 新对话默认模型策略：resolveNewChatModel / serializeNewChatModel 纯函数
@Timeout(Duration(seconds: 240))
library;

import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:agn_server/model_config.dart';
import 'package:agn_server/api.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;

void main() {
  // ---- 纯函数层 ----
  group('T. 纯函数（model_config.dart）', () {
    test('T3a 旧数据无新字段：缺省值正确且不崩', () {
      final old = <String, dynamic>{
        'id': 'legacy-model',
        'prov': '某厂商',
        'ctx': 131072,
        'vision': true,
      };
      expect(modelMaxOutput(old), 8192);
      expect(modelThinkingLevel(old), 'off');
      expect(modelInputTypes(old), ['text', 'image']); // vision=true 兼容
      expect(modelContextLength(old), 131072);
      // 完全空 map / null 也不崩
      expect(modelMaxOutput(<String, dynamic>{}), 8192);
      expect(modelMaxOutput(null), 8192);
      expect(modelThinkingLevel(null), 'off');
      expect(modelInputTypes(null), ['text']);
      expect(modelContextLength(null), 32768);
    });
    test('T3b 新字段读取：合法值 + 历史别名规范化', () {
      final m = <String, dynamic>{
        'max_output': 16384,
        'input_types': ['text', 'image'],
        'thinking_level': 'medium',
      };
      expect(modelMaxOutput(m), 16384);
      expect(modelInputTypes(m), ['text', 'image']);
      expect(modelThinkingLevel(m), 'medium');
      expect(modelSupportsImage(m), isTrue);
      // 别名
      expect(modelThinkingLevel({'thinking_level': 'none'}), 'off');
      expect(modelThinkingLevel({'thinking_level': 'MINIMAL'}), 'low');
      expect(modelThinkingLevel({'thinking_level': '垃圾值'}), 'off');
      // image 单独出现 → 自动补 text
      expect(modelInputTypes({'input_types': ['image']}), ['text', 'image']);
      // 纯文本
      expect(modelSupportsImage({'input_types': ['text']}), isFalse);
    });
    test('T4a normalizeModelConfigFields 非法输入', () {
      final (f1, e1) = normalizeModelConfigFields({'max_output': 0});
      expect(e1, isNotEmpty);
      final (f2, e2) = normalizeModelConfigFields({'max_output': 'abc'});
      expect(e2, isNotEmpty);
      final (f3, e3) =
          normalizeModelConfigFields({'input_types': ['audio']});
      expect(e3, isNotEmpty);
      final (f4, e4) = normalizeModelConfigFields({'thinking_level': 'extreme'});
      expect(e4, isNotEmpty);
      // 缺席字段不产出键（零破坏）
      final (f5, e5) = normalizeModelConfigFields({'id': 'x'});
      expect(e5, isEmpty);
      expect(f5, isEmpty);
    });
    test('T4b normalizeModelConfigFields 合法输入规范化', () {
      final (f, e) = normalizeModelConfigFields(<String, dynamic>{
        'max_output': 4096,
        'input_types': ['TEXT', 'image'],
        'thinking_level': 'HIGH',
      });
      expect(e, isEmpty);
      expect(f['max_output'], 4096);
      expect(f['input_types'], ['text', 'image']);
      expect(f['thinking_level'], 'high');
    });
    test('T6 新对话默认模型策略纯函数', () {
      expect(resolveNewChatModel('last'), isNull);
      expect(resolveNewChatModel(''), isNull);
      expect(resolveNewChatModel(null), isNull);
      expect(resolveNewChatModel('default:gpt-x'), 'gpt-x');
      expect(resolveNewChatModel('default:'), isNull);
      expect(resolveNewChatModel('乱写'), isNull);
      expect(serializeNewChatModel('last'), 'last');
      expect(serializeNewChatModel('default', 'm1'), 'default:m1');
      expect(serializeNewChatModel('default', '  '), 'last');
    });
  });

  // ---- REST 集成层（mock 上游）----
  group('I. REST 集成（mock 上游）', () {
    late Directory tmp;
    late Store store;
    late shelf_router.Router router;
    late HttpServer server;

    Future<Map<String, dynamic>> call(String path, String body) async {
      final req = shelf.Request(
          'POST', Uri.parse('http://x$path'),
          body: body);
      final res = await router.call(req);
      return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    }

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('agn-b72-');
      store = Store(tmp.path)..seed();
      store.providers.add(<String, dynamic>{
        'id': 'prov-1',
        'name': 'mock',
        'base': 'http://127.0.0.1:1',
        'proto': 'openai',
      });
      store.keys.add(<String, dynamic>{
        'kid': 'k1',
        'realKey': 'sk-test',
        'prov': 'mock',
        'status': 'available',
      });
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });

    test('T1 /api/models/fetch {prov} 成功（mock 上游 + 校验 Auth 头）', () async {
      server = await HttpServer.bind('127.0.0.1', 0);
      var seenAuth = '';
      var seenPath = '';
      server.listen((req) async {
        seenAuth = req.headers.value('authorization') ?? '';
        seenPath = req.uri.path;
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'data': [
            {'id': 'deepseek-chat'},
            {'id': 'deepseek-reasoner'},
            {'id': 'qwen-vl-plus'},
          ],
        }));
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        // Router 挂载 Api（与 bootstrap 同构：/api 前缀）
        final api = Api(store);
        router = shelf_router.Router();
        router.mount('/api', api.router.call);
        final r = await call('/api/models/fetch', '{"prov":"mock"}');
        expect(r['ok'], isTrue, reason: 'fetch 应成功');
        final models = (r['models'] as List)
            .map((e) => (e as Map)['id'])
            .toList();
        expect(models, contains('deepseek-chat'));
        expect(models, contains('deepseek-reasoner'));
        expect(seenAuth, 'Bearer sk-test', reason: '应携带可用 Key');
        expect(seenPath, '/v1/models', reason: 'OpenAI 兼容标准端点');
      } finally {
        await server.close();
      }
    });

    test('T2 上游失败如实报错（HTTP 500 → 502）', () async {
      server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        req.response.statusCode = 500;
        req.response.write('internal error');
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        final api = Api(store);
        router = shelf_router.Router();
        router.mount('/api', api.router.call);
        final r = await call('/api/models/fetch', '{"prov":"mock"}');
        expect(r['ok'], isNull);
        expect((r['error'] as String).contains('500'), isTrue,
            reason: '上游 500 应如实报错');
      } finally {
        await server.close();
      }
    });

    test('T5 provider 不存在 / 无可用 Key → 如实报错', () async {
      final api = Api(store);
      router = shelf_router.Router();
      router.mount('/api', api.router.call);
      final r1 = await call('/api/models/fetch', '{"prov":"不存在"}');
      expect((r1['error'] as String).contains('不存在'), isTrue);
      // Key 全冷却
      store.keys.first['status'] = 'cooling';
      final r2 = await call('/api/models/fetch', '{"prov":"mock"}');
      expect((r2['error'] as String).contains('无可用 Key'), isTrue);
    });

    test('T3c PATCH /models 旧数据零破坏 + 新字段落库', () async {
      // 先放一个旧形状模型（无新字段）
      store.models.add(<String, dynamic>{
        'id': 'legacy',
        'prov': 'mock',
        'ctx': 65536,
        'vision': true,
      });
      final api = Api(store);
      router = shelf_router.Router();
      router.mount('/api', api.router.call);
      // PATCH 不带新字段：原有键不动
      final req1 = shelf.Request(
          'PATCH', Uri.parse('http://x/api/models/legacy'),
          body: '{"on":true}');
      final res1 = await router.call(req1);
      final m1 = jsonDecode(await res1.readAsString()) as Map<String, dynamic>;
      expect(m1['ctx'], 65536);
      expect(m1['vision'], isTrue);
      expect(m1.containsKey('max_output'), isFalse,
          reason: '不带新字段的 PATCH 不产出新键（零破坏）');
      // PATCH 带新字段：落库规范值
      final req2 = shelf.Request(
          'PATCH', Uri.parse('http://x/api/models/legacy'),
          body: '{"max_output":16384,"input_types":["text","image"],'
              '"thinking_level":"medium"}');
      final res2 = await router.call(req2);
      final m2 = jsonDecode(await res2.readAsString()) as Map<String, dynamic>;
      expect(m2['max_output'], 16384);
      expect(m2['input_types'], ['text', 'image']);
      expect(m2['thinking_level'], 'medium');
      // 读取层读取
      final m = store.models.first;
      expect(modelMaxOutput(m), 16384);
      expect(modelInputTypes(m), ['text', 'image']);
      expect(modelThinkingLevel(m), 'medium');
    });

    test('T4c POST /models 非法新字段 → 400', () async {
      final api = Api(store);
      router = shelf_router.Router();
      router.mount('/api', api.router.call);
      final r1 = await call('/api/models',
          '{"id":"m1","prov":"mock","max_output":-5}');
      expect((r1['error'] as String).contains('max_output'), isTrue);
      expect(store.models, isEmpty, reason: '非法输入不应落库');
      final r2 = await call('/api/models',
          '{"id":"m1","prov":"mock","input_types":["audio"]}');
      expect((r2['error'] as String).contains('input_types'), isTrue);
      final r3 = await call('/api/models',
          '{"id":"m1","prov":"mock","thinking_level":"extreme"}');
      expect((r3['error'] as String).contains('thinking_level'), isTrue);
      // 合法新字段 → 201 + 落库
      final r4 = await call('/api/models',
          '{"id":"m1","prov":"mock","max_output":4096,'
          '"input_types":["text"],"thinking_level":"high"}');
      expect(store.models.first['max_output'], 4096);
      expect(store.models.first['thinking_level'], 'high');
    });
  });
}
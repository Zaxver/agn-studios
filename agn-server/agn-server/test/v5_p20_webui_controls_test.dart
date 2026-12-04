// v5 审计批：P1-20 WebUI 参数页三死控件接线。
//
// 接线前：/api/advanced/config 响应无 efforts / system_prompts / stream
// 键，web_ui_js.dart loadAdvancedConfig 的 pickList 永远取不到值——
// effortSelect / sysPromptSelect 下拉恒空、streamToggle 恒默认，三个
// 控件是「死」的；buildChatPayload 发了 p.effort / p.system_prompt /
// p.stream，但 chat.dart 也只读 effort，后两键被丢弃。
// 本批接线：
//   1) /api/advanced/config 响应补三键：efforts（六档）/ system_prompts
//      （store.personas 名称列表）/ stream（general.stream，缺省 true）；
//   2) chat.dart 读 req['system_prompt']（persona 名）→ 按名查
//      store.personas 注入角色卡，未命中如实落日志不伪造；
//   3) chat.dart 读 req['stream']（bool）→ streamChat(streamOverride:) →
//      _streamFromProvider 请求级覆盖 general.stream。
// 验证：REST 直接实例化 ApiAdvanced 调路由；生成链用本地 HttpServer
// mock 上游捕获请求体，不依赖外网。
library;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api_advanced.dart';
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  late LlmService llm;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v5-p20-');
    store = Store(tmp.path)..seed();
    llm = LlmService(store);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  group('P1-20 /api/advanced/config 三键', () {
    late shelf_router.Router router;
    setUp(() {
      router = shelf_router.Router();
      ApiAdvanced(store, llm: llm).register(router);
    });
    Future<Map<String, dynamic>> fetch() async {
      final res = await router(shelf.Request(
          'GET', Uri.parse('http://localhost:11828/api/advanced/config')));
      expect(res.statusCode, 200);
      return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    }
    test('efforts 六档齐全（off..max）', () async {
      final d = await fetch();
      expect(d['efforts'], isNotNull);
      expect((d['efforts'] as List).cast<String>(),
          ['off', 'low', 'medium', 'high', 'xhigh', 'max']);
    });
    test('system_prompts 含 personas 名称（seed 含 default）', () async {
      final d = await fetch();
      expect((d['system_prompts'] as List).cast<String>(),
          contains('default'));
    });
    test('stream 默认 true；general.stream=false → false', () async {
      final d1 = await fetch();
      expect(d1['stream'], isTrue);
      final g = Map<String, dynamic>.from(store.config['general'] as Map);
      g['stream'] = false;
      store.config['general'] = g;
      final d2 = await fetch();
      expect(d2['stream'], isFalse);
    });
  });

  group('P1-20 streamOverride / system_prompt 生成链', () {
    // 起 mock 上游 + 注入 provider/model/key，返回捕获的请求体列表。
    Future<List<Map<String, dynamic>>> runChat(
        {bool? stream, String? systemPrompt, String? reqStreamKey}) async {
      final srv = await HttpServer.bind('127.0.0.1', 0);
      final captured = <Map<String, dynamic>>[];
      await srv.listen((HttpRequest req) async {
        final body = jsonDecode(await utf8.decoder.bind(req).join())
            as Map<String, dynamic>;
        captured.add(body);
        req.response.statusCode = 200;
        final wantStream = body['stream'] == true;
        if (wantStream) {
          // 流式：SSE 格式（llm.dart 流式客户端逐行解析 data:）
          req.response.headers.contentType = ContentType.parse(
              'text/event-stream');
          req.response.write('data: '
              '{"choices":[{"delta":{"role":"assistant","content":"ok"}}]}\n\n');
          req.response.write('data: [DONE]\n\n');
        } else {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'choices': [
              {
                'message': {'role': 'assistant', 'content': 'ok'}
              }
            ]
          }));
        }
        await req.response.close();
      });
      addTearDown(() => srv.close(force: true));
      store.providers.add({
        'name': 'P1',
        'base': 'http://127.0.0.1:${srv.port}/v1',
        'protocol': 'openai_chat',
      });
      store.models.add({'id': 'm1', 'prov': 'P1', 'on': true, 'ctx': 4096});
      store.keys.add(<String, dynamic>{
        'kid': 'k1',
        'realKey': 'KEY_FOR_TEST',
        'prov': 'P1',
        'status': 'available',
        'req': 0, 'ok': 0, 'fail': 0, 'rpm': 0, 'tpm': 0, 'tftt': 0,
      });
      final conv = store.createConversation('');
      await llm.streamChat(
        convId: conv['id'] as String,
        content: 'hi',
        model: 'm1',
        streamOverride: stream,
        persona: systemPrompt == null
            ? null
            : store.personas
                .firstWhere((p) => p['name'] == systemPrompt),
        onEvent: (_) {},
      );
      return captured;
    }
    test('streamOverride: false → 上游收到 stream: false（非流式）', () async {
      final captured = await runChat(stream: false);
      expect(captured, isNotEmpty);
      expect(captured.first['stream'], isFalse);
    });
    test('streamOverride: true 在 general.stream=false 下仍走流式', () async {
      final g = Map<String, dynamic>.from(store.config['general'] as Map);
      g['stream'] = false;
      store.config['general'] = g;
      final captured = await runChat(stream: true);
      expect(captured, isNotEmpty);
      expect(captured.first['stream'], isTrue);
    });
    test('未传 override → 沿用 general.stream（默认 true）', () async {
      final captured = await runChat();
      expect(captured, isNotEmpty);
      expect(captured.first['stream'], isTrue);
    });
  });
}
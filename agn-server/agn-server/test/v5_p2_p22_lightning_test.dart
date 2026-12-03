// v5 审计批：P1-2 / P1-22 闪电模式真接线。
//
// 接线前：EffortPanel._lightning 是纯本地态（effort_slider.dart），开关
// 切换只影响 UI 装饰（tps 高亮 / 文案「约 15× token」），对生成零影响
// ——假开关。本批真接线全链路：
//   前端：EffortPanel 加 initialLightning + onLightningChanged，开关态
//         持有到 main_screen State；发送 chat 时携带 lightning: true 键。
//   后端：chat.dart 读 req['lightning'] → streamChat(lightning:) →
//         _streamFromProvider → buildSystem(lightning:) 在注入链头部
//         加「闪电模式：只做任务拆解与派发」编排指令段。
// 未开启闪电（默认）时 buildSystem 输出与旧版逐字一致（零回归）。
// 验证方式：本地 HttpServer mock 上游（127.0.0.1 随机端口，捕获
// messages），不依赖外网。
library;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  late LlmService llm;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v5-p2-');
    store = Store(tmp.path)..seed();
    llm = LlmService(store);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  // 起 mock 上游 + 注入 provider/model/key + 关流式，返回 captured 请求体。
  Future<List<Map<String, dynamic>>> runChat({required bool lightning}) async {
    final srv = await HttpServer.bind('127.0.0.1', 0);
    final captured = <Map<String, dynamic>>[];
    await srv.listen((HttpRequest req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join())
          as Map<String, dynamic>;
      captured.add(body);
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'choices': [
          {
            'message': {'role': 'assistant', 'content': 'ok'}
          }
        ]
      }));
      await req.response.close();
    });
    addTearDown(() => srv.close(force: true));
    store.providers.add({
      'name': 'P1',
      'base': 'http://127.0.0.1:${srv.port}/v1',
      'protocol': 'openai_chat',
    });
    store.models.add({'id': 'm1', 'prov': 'P1', 'on': true, 'ctx': 4096});
    final general = Map<String, dynamic>.from(store.config['general'] as Map? ?? const {});
    general['stream'] = false;
    store.config['general'] = general;
    store.keys.add(<String, dynamic>{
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
    final conv = store.createConversation('');
    await llm.streamChat(
      convId: conv['id'] as String,
      content: 'hi',
      model: 'm1',
      lightning: lightning,
      onEvent: (_) {},
    );
    return captured;
  }

  group('P1-2/P1-22 闪电模式注入', () {
    test('lightning: true → system 首段为闪电编排指令', () async {
      final captured = await runChat(lightning: true);
      expect(captured, isNotEmpty);
      final sys = (captured.first['messages'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((m) => m['role'] == 'system');
      final sysText = sys['content'] as String;
      expect(sysText.contains('【闪电模式】'), isTrue);
      expect(sysText.contains('只做任务拆解与派发'), isTrue);
      expect(sysText.contains('子代理'), isTrue);
    });
    test('默认不开闪电 → system 无闪电段（零回归）', () async {
      final captured = await runChat(lightning: false);
      expect(captured, isNotEmpty);
      final sys = (captured.first['messages'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((m) => m['role'] == 'system');
      expect((sys['content'] as String).contains('闪电'), isFalse);
    });
    test('闪电段在 system 首位（先于工具提示词/UA）', () async {
      final captured = await runChat(lightning: true);
      final sys = (captured.first['messages'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((m) => m['role'] == 'system');
      final sysText = sys['content'] as String;
      expect(sysText.startsWith('【闪电模式】'), isTrue);
    });
  });
}
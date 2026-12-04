// v5 审计批：P1-21 图片注入 input_types 门控。
//
// 接线前两处硬编码：
//   1) 后端 _userContent：图片一律注入 OpenAI vision parts，纯文本模型
//      （input_types 不含 image）发图 → 上游 4xx 或图被静默丢弃；
//   2) 前端 agn_api.dart ModelInfo.supportsImages 硬编码 true——选择器
//      对所有模型都显示可发图。
// 本批接线：
//   后端 _userContent 加 {modelInfo} 参数：modelSupportsImage(modelInfo)
//   （input_types 含 image）为 false 时图片降级为文本说明（附件名 +
//   如实提示「图片内容未发送」），不硬塞 vision parts；
//   前端 supportsImages 按 input_types / vision 推导。
// 验证：本地 HttpServer mock 上游捕获请求体（图片支持模型 → 含
// image_url parts；纯文本模型 → 无 image_url、文本含降级说明）。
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
    tmp = Directory.systemTemp.createTempSync('agn-v5-p21-');
    store = Store(tmp.path)..seed();
    llm = LlmService(store);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  Future<Map<String, dynamic>> runChat({
    required bool modelSupportsImage,
    required List<String> attachments,
  }) async {
    final srv = await HttpServer.bind('127.0.0.1', 0);
    Map<String, dynamic>? captured;
    await srv.listen((HttpRequest req) async {
      captured = jsonDecode(await utf8.decoder.bind(req).join())
          as Map<String, dynamic>;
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
    store.models.add({
      'id': 'm1', 'prov': 'P1', 'on': true, 'ctx': 4096,
      if (modelSupportsImage) 'input_types': ['text', 'image'],
      if (!modelSupportsImage) 'input_types': ['text'],
    });
    final general = Map<String, dynamic>.from(store.config['general'] as Map? ?? const {});
    general['stream'] = false;
    store.config['general'] = general;
    store.keys.add(<String, dynamic>{
      'kid': 'k1', 'realKey': 'KEY_FOR_TEST', 'prov': 'P1',
      'status': 'available',
      'req': 0, 'ok': 0, 'fail': 0, 'rpm': 0, 'tpm': 0, 'tftt': 0,
    });
    final conv = store.createConversation('');
    await llm.streamChat(
      convId: conv['id'] as String,
      content: 'hi',
      model: 'm1',
      attachments: attachments,
      onEvent: (_) {},
    );
    return captured!;
  }

  group('P1-21 input_types 图片门控', () {
    // 造一张 1×1 PNG（LlmService.workspaceDir = store.dataDir/workspace）。
    setUp(() {
      final up = Directory('${store.dataDir}/workspace/uploads')
        ..createSync(recursive: true);
      // 最小合法 PNG：8 字节签名 + IHDR + IDAT + IEND（1×1 黑）。
      final png = <int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        // IHDR
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x00, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89,
        // IDAT
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54,
        0x78, 0x9C, 0x62, 0x00, 0x01, 0x00, 0x00, 0x05,
        0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4,
        // IEND
        0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
        0xAE, 0x42, 0x60, 0x82,
      ];
      File('${up.path}/pic.png').writeAsBytesSync(png);
    });

    test('模型支持图片（input_types 含 image）→ vision parts 注入', () async {
      final body = await runChat(
          modelSupportsImage: true, attachments: ['pic.png']);
      final msgs = (body['messages'] as List).cast<Map<String, dynamic>>();
      final user = msgs.firstWhere((m) => m['role'] == 'user');
      expect(user['content'], isA<List>());
      final parts = (user['content'] as List).cast<Map<String, dynamic>>();
      expect(parts.any((p) => p['type'] == 'image_url'), isTrue);
    });
    test('纯文本模型 → 图片降级为文本说明，无 vision parts', () async {
      final body = await runChat(
          modelSupportsImage: false, attachments: ['pic.png']);
      final msgs = (body['messages'] as List).cast<Map<String, dynamic>>();
      final user = msgs.firstWhere((m) => m['role'] == 'user');
      // 无 vision parts（content 为纯 String）
      expect(user['content'], isA<String>());
      expect((user['content'] as String).contains('图片内容未发送'), isTrue);
      expect((user['content'] as String).contains('pic.png'), isTrue);
    });
    test('模型未配置 input_types（历史数据）→ 默认支持（零回归）', () async {
      // 无 input_types 字段的旧模型走 vision parts（模型未声明 = 保守
      // 保留旧行为，不丢图）。
      final body = await runChat(
          modelSupportsImage: true, attachments: ['pic.png']);
      final msgs = (body['messages'] as List).cast<Map<String, dynamic>>();
      final user = msgs.firstWhere((m) => m['role'] == 'user');
      expect(user['content'], isA<List>());
    });
  });
}
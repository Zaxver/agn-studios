// v1.4.34 · 审计 G1/G2：图像/视频生成 provider（第三十一批）。
//
// 验证（自包含，纯本地 + mock 上游）：
//  T1) buildImageGenRequest：完整参数 / size、n 可选省略；
//  T2) parseImageGenResponse：b64_json / binary_base64 双形态 / 无 data 空列表；
//  T3) parseImageGenUrls：url 形态 / 无 url 空列表；
//  T4) parseVideoTaskId：多键兼容（task_id/taskId/id/num）+ 嵌套 data + 无任务空；
//  T5) parseVideoTaskStatus：done/failed/running 三态 + 无状态字段时 URL 判定；
//  T6) parseVideoTaskUrls：顶层/嵌套/outputs 多形态 + 去重；
//  I1) generateImage 全流程 mock 上游（b64 返回，ok:true + provider/model）；
//  I2) generateImage 无 mediagen_model 配置 → 如实报错；
//  I3) generateImage 上游 500 → 如实报错；
//  I4) generateVideo 全流程 mock 上游（提交 → 2 次轮询 → done + urls）；
//  I5) generateVideo 上游任务 failed → 如实报错带 task_id；
import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:agn_server/media_generation.dart';
import 'package:agn_server/store.dart';

void main() {
  group('T. 纯函数层', () {
    test('T1 buildImageGenRequest 完整/省略参数', () {
      final full = buildImageGenRequest(
          prompt: '一只猫', model: 'gpt-image-1', size: '1024x1024', n: 2);
      expect(full['model'], 'gpt-image-1');
      expect(full['prompt'], '一只猫');
      expect(full['response_format'], 'b64_json');
      expect(full['size'], '1024x1024');
      expect(full['n'], 2);
      final minimal = buildImageGenRequest(prompt: 'p', model: 'm');
      expect(minimal.containsKey('size'), isFalse);
      expect(minimal.containsKey('n'), isFalse);
    });
    test('T2 parseImageGenResponse b64 双形态', () {
      final r = parseImageGenResponse(<String, dynamic>{
        'data': [
          {'b64_json': 'QUJD'},
          {'binary_base64': 'WERG'},
          {'url': 'https://x/img.png'},
          'bad',
          <String, dynamic>{},
        ],
      });
      expect(r, <String>['QUJD', 'WERG']);
      expect(parseImageGenResponse(<String, dynamic>{'data': 'x'}), isEmpty);
      expect(parseImageGenResponse(<String, dynamic>{}), isEmpty);
    });
    test('T3 parseImageGenUrls url 形态', () {
      final r = parseImageGenUrls(<String, dynamic>{
        'data': [
          {'url': 'https://x/1.png'},
          {'b64_json': 'QUJD'},
        ],
      });
      expect(r, <String>['https://x/1.png']);
      expect(
          parseImageGenUrls(<String, dynamic>{
            'data': [
              {'b64_json': 'x'}
            ]
          }),
          isEmpty);
    });
    test('T4 parseVideoTaskId 多键 + 嵌套 + 缺失', () {
      expect(
          parseVideoTaskId(<String, dynamic>{'task_id': 't1'}), 't1');
      expect(parseVideoTaskId(<String, dynamic>{'taskId': 't2'}), 't2');
      expect(parseVideoTaskId(<String, dynamic>{'id': 12345}), '12345');
      expect(
          parseVideoTaskId(<String, dynamic>{
            'data': {'task_id': 't3'}
          }),
          't3');
      expect(parseVideoTaskId(<String, dynamic>{}), isNull);
    });
    test('T5 parseVideoTaskStatus 三态 + 无状态推断', () {
      expect(
          parseVideoTaskStatus(<String, dynamic>{'status': 'Success'}),
          'done');
      expect(
          parseVideoTaskStatus(<String, dynamic>{'status': 'Queuing'}),
          'running');
      expect(
          parseVideoTaskStatus(<String, dynamic>{'status': 'Fail'}),
          'failed');
      expect(
          parseVideoTaskStatus(<String, dynamic>{
            'data': {'status': 'succeeded'}
          }),
          'done');
      // 无状态字段：有 URL 判 done，无 URL 判 running。
      expect(
          parseVideoTaskStatus(<String, dynamic>{
            'video_url': 'https://x/v.mp4'
          }),
          'done');
      expect(
          parseVideoTaskStatus(<String, dynamic>{'foo': 'bar'}), 'running');
    });
    test('T6 parseVideoTaskUrls 多形态 + 去重', () {
      final r = parseVideoTaskUrls(<String, dynamic>{
        'video_url': 'https://x/1.mp4',
        'data': {
          'url': 'https://x/1.mp4', // 去重
          'outputs': [
            {'url': 'https://x/2.mp4'},
            {'video_url': 'https://x/3.mp4'},
          ],
        },
      });
      expect(r, <String>[
        'https://x/1.mp4',
        'https://x/2.mp4',
        'https://x/3.mp4',
      ]);
      expect(parseVideoTaskUrls(<String, dynamic>{}), isEmpty);
    });
  });

  group('I. 集成（mock 上游）', () {
    late Directory tmp;
    late Store store;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('agn-g12-');
      store = Store(tmp.path)..seed();
      store.providers.add({
        'name': 'mock',
        'base': 'http://127.0.0.1:1',
        'protocol': 'openai',
        'mediagen': true,
        'mediagen_model': 'img-model',
      });
      store.keys.add({
        'kid': 'k1',
        'realKey': 'sk-test',
        'prov': 'mock',
        'status': 'available',
      });
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });
    test('I1 generateImage 全流程（b64 返回）', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      var seenAuth = '';
      server.listen((req) async {
        seenAuth = req.headers.value('authorization') ?? '';
        final body = jsonEncode(<String, dynamic>{
          'data': [
            {'b64_json': base64Encode('FAKE_PNG'.codeUnits)},
          ],
        });
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        final svc = MediaGenService(store);
        final r = await svc.generateImage(prompt: '一只猫在编程');
        expect(r['ok'], isTrue, reason: '全流程应成功');
        expect(r['provider'], 'mock');
        expect(r['model'], 'img-model');
        expect((r['b64_images'] as List).length, 1);
        expect(seenAuth, 'Bearer sk-test', reason: 'Authorization 头已带 Key');
      } finally {
        await server.close();
      }
    });
    test('I2 generateImage 未配置 mediagen_model → 如实报错', () async {
      store.providers.first['mediagen_model'] = '';
      final svc = MediaGenService(store);
      final r = await svc.generateImage(prompt: 'x');
      expect(r['ok'], isFalse);
      expect((r['error'] as String).contains('mediagen_model'), isTrue);
    });
    test('I3 generateImage 上游 500 → 如实报错', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        req.response.statusCode = 500;
        req.response.write('internal error');
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        final svc = MediaGenService(store);
        final r = await svc.generateImage(prompt: 'x');
        expect(r['ok'], isFalse);
        expect((r['error'] as String).contains('HTTP 500'), isTrue);
      } finally {
        await server.close();
      }
    });
    test('I4 generateVideo 全流程（提交 + 2 轮轮询 + done）', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      var pollCount = 0;
      final paths = <String>[];
      server.listen((req) async {
        paths.add(req.uri.path);
        String body;
        if (req.method == 'POST') {
          // 提交任务。
          body = jsonEncode(<String, dynamic>{'task_id': 'task-xyz'});
          req.response.statusCode = 200;
        } else {
          pollCount++;
          body = jsonEncode(pollCount >= 2
              ? <String, dynamic>{
                  'status': 'Success',
                  'video_url': 'https://cdn.example/v.mp4',
                }
              : <String, dynamic>{'status': 'Processing'});
          req.response.statusCode = 200;
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        final svc = MediaGenService(store);
        svc.pollInterval = const Duration(milliseconds: 10);
        final r = await svc.generateVideo(prompt: '猫在跑步');
        expect(r['ok'], isTrue, reason: '全流程应成功');
        expect(r['task_id'], 'task-xyz');
        expect(r['polls'], 2);
        expect((r['urls'] as List), <String>['https://cdn.example/v.mp4']);
        expect(paths.first, '/v1/videos');
        expect(paths.last, '/v1/videos/task-xyz', reason: '默认轮询端点拼接');
      } finally {
        await server.close();
      }
    });
    test('I5 generateVideo 上游任务 failed → 如实报错', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        String body;
        if (req.method == 'POST') {
          body = jsonEncode(<String, dynamic>{'task_id': 'task-2'});
          req.response.statusCode = 200;
        } else {
          body = jsonEncode(<String, dynamic>{'status': 'Fail'});
          req.response.statusCode = 200;
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        final svc = MediaGenService(store);
        svc.pollInterval = const Duration(milliseconds: 10);
        final r = await svc.generateVideo(prompt: 'x');
        expect(r['ok'], isFalse);
        expect(r['task_id'], 'task-2');
        expect((r['error'] as String).contains('失败'), isTrue);
      } finally {
        await server.close();
      }
    });
  });
}
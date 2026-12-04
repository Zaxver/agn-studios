// v5 P2-39：dshgo 导出 assets 段（用户消息附件图片 → 内容寻址资产）。
//
// 源码级对照 dsh-go conversation_share.dart：
//  - assetIdOf = SHA-256 前 9 字节 base64url（12 字符）；
//  - assets 段 {id: {type, data(base64), w?, h?}}，仅非空时落键；
//  - ImageRef {id, w?, h?, name?} 挂在 user entry images；
//  - mediaType 只认 image/{jpeg,png,webp,gif}；
//  - 每消息图片上限 4（_maxImagesPerMessage 对端一致）。
// 纯 Dart（package:test）+ Router 直调 REST。
library;
@Timeout(Duration(seconds: 240))
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/export_targets.dart';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/store.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

/// PNG 魔数 + 填充字节（mediaType 只看扩展名，字节不参与判定）。
List<int> pngBytes([int fill = 1]) =>
    [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] +
    List<int>.filled(32, fill);

/// JPEG 魔数。
List<int> jpegBytes = [0xFF, 0xD8, 0xFF, 0xE0] + List<int>.filled(16, 7);

/// 与实现同一算法的 id 对账（SHA-256 前 9 字节 b64url 无填充）。
String expectAssetId(List<int> bytes) =>
    base64Url.encode(crypto.sha256.convert(bytes).bytes.sublist(0, 9))
        .replaceAll('=', '');

/// 信封 text → envelope map。
Map<String, dynamic> envelope(String text) =>
    jsonDecode(text) as Map<String, dynamic>;

/// code → body（b64url 无填充 → 补 pad → raw inflate → json）。
Map<String, dynamic> bodyOf(String code) {
  var b64 = code.split('.')[0].replaceAll('-', '+').replaceAll('_', '/');
  while (b64.length % 4 != 0) {
    b64 += '=';
  }
  final raw = ZLibDecoder(raw: true).convert(base64Decode(b64));
  return jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
}

/// 构造带附件 user 消息的会话 map。
Map<String, dynamic> convWith(List<String> attachments) => {
      'id': 'c-p239',
      'title': 'P239 会话',
      'messages': [
        {
          'id': 'm1',
          'role': 'user',
          'content': '看这张图',
          'attachments': attachments,
          'timestamp': '2026-02-02T00:00:00.000',
        },
        {
          'id': 'm2',
          'role': 'assistant',
          'content': '收到',
          'timestamp': '2026-02-02T00:00:01.000',
        },
      ],
    };

/// 建临时 uploads 目录并写文件。
Directory upDir() {
  final d = Directory.systemTemp.createTempSync('agn-p239-up-')
    ..createSync(recursive: true);
  return d;
}

void main() {
  group('P2-39. dshgo 导出 assets 段（纯函数）', () {
    test('T1 真图片：assets 段 + id 内容寻址 + user entry images 引用', () {
      final up = upDir();
      addTearDown(() => up.deleteSync(recursive: true));
      final bytes = pngBytes(9);
      File('${up.path}/pic.png').writeAsBytesSync(bytes);
      final text = exportConversationToDshgo(convWith(['pic.png']),
          uploadsDir: up.path);
      expect(text, isNotNull);
      final env = envelope(text!);
      final id = expectAssetId(bytes);
      expect(env['assets'], isA<Map>());
      final asset = (env['assets'] as Map)[id] as Map;
      expect(asset['type'], 'image/png');
      expect(asset['data'], base64.encode(bytes));
      // body 内 user entry 的 images 引用与 assets 同 id
      final body = bodyOf(env['code'] as String);
      final entries = body['entries'] as List;
      final userEntry = entries.firstWhere((e) => e['type'] == 'user') as Map;
      final images = userEntry['images'] as List;
      expect(images, hasLength(1));
      expect((images.first as Map)['id'], id);
      expect((images.first as Map)['name'], 'pic.png');
    });

    test('T2 扩展名映射：jpeg/png/webp/gif 四型进，非图片如实丢', () {
      final up = upDir();
      addTearDown(() => up.deleteSync(recursive: true));
      File('${up.path}/a.jpg').writeAsBytesSync(jpegBytes);
      File('${up.path}/b.png').writeAsBytesSync(pngBytes(1));
      File('${up.path}/c.webp').writeAsBytesSync(pngBytes(2));
      File('${up.path}/d.gif').writeAsBytesSync(pngBytes(3));
      File('${up.path}/e.txt').writeAsBytesSync(utf8.encode('文本'));
      File('${up.path}/f.pdf').writeAsBytesSync(pngBytes(4));
      final text = exportConversationToDshgo(
          convWith(['a.jpg', 'b.png', 'c.webp', 'd.gif', 'e.txt', 'f.pdf']),
          uploadsDir: up.path);
      final env = envelope(text!);
      final assets = env['assets'] as Map;
      expect(assets.length, 4);
      expect(assets[expectAssetId(jpegBytes)]!['type'], 'image/jpeg');
      expect(assets[expectAssetId(pngBytes(2))]!['type'], 'image/webp');
      expect(assets[expectAssetId(pngBytes(3))]!['type'], 'image/gif');
      final body = bodyOf(env['code'] as String);
      final userEntry = (body['entries'] as List)
          .firstWhere((e) => e['type'] == 'user') as Map;
      expect(userEntry['images'] as List, hasLength(4));
      // e.txt / f.pdf 不进 images（非图片，对端不认）
      final names =
          (userEntry['images'] as List).map((i) => (i as Map)['name']);
      expect(names, isNot(contains('e.txt')));
      expect(names, isNot(contains('f.pdf')));
    });

    test('T3 文件缺失：如实丢，不伪造占位资产', () {
      final up = upDir();
      addTearDown(() => up.deleteSync(recursive: true));
      // 目录存在但文件不存在
      final text = exportConversationToDshgo(convWith(['gone.png']),
          uploadsDir: up.path);
      final env = envelope(text!);
      expect(env.containsKey('assets'), isFalse); // 空 assets 不落键
      final body = bodyOf(env['code'] as String);
      final userEntry = (body['entries'] as List)
          .firstWhere((e) => e['type'] == 'user') as Map;
      expect(userEntry.containsKey('images'), isFalse);
    });

    test('T4 每消息附件上限 4（与对端 _maxImagesPerMessage 一致）', () {
      final up = upDir();
      addTearDown(() => up.deleteSync(recursive: true));
      for (var i = 0; i < 5; i++) {
        File('${up.path}/p$i.png').writeAsBytesSync(pngBytes(10 + i));
      }
      final text = exportConversationToDshgo(
          convWith(['p0.png', 'p1.png', 'p2.png', 'p3.png', 'p4.png']),
          uploadsDir: up.path);
      final env = envelope(text!);
      expect((env['assets'] as Map).length, 4); // 第 5 个不进资产段
      final body = bodyOf(env['code'] as String);
      final userEntry = (body['entries'] as List)
          .firstWhere((e) => e['type'] == 'user') as Map;
      expect(userEntry['images'] as List, hasLength(4));
      expect((userEntry['images'] as List)
          .map((i) => (i as Map)['name']), isNot(contains('p4.png')));
    });

    test('T5 无附件：信封无 assets 键（与 kept.isEmpty 不落键一致）', () {
      final up = upDir();
      addTearDown(() => up.deleteSync(recursive: true));
      final text = exportConversationToDshgo(convWith([]),
          uploadsDir: up.path);
      expect(text, isNotNull);
      expect(envelope(text!).containsKey('assets'), isFalse);
    });

    test('T6 不传 uploadsDir：零回归（旧行为不变，不读文件不崩）', () {
      final text = exportConversationToDshgo(convWith(['pic.png']));
      expect(text, isNotNull);
      expect(envelope(text!).containsKey('assets'), isFalse);
    });

    test('T7 路径穿越剥离：只取文件名段，目录外不可达', () {
      final up = upDir();
      addTearDown(() => up.deleteSync(recursive: true));
      final bytes = pngBytes(21);
      File('${up.path}/real.png').writeAsBytesSync(bytes);
      // 外层目录的诱饵文件（若穿越未剥离会被读到）
      final decoy = Directory('${up.parent.path}/agn-p239-decoy')
        ..createSync();
      addTearDown(() => decoy.deleteSync(recursive: true));
      File('${decoy.path}/decoy.png').writeAsBytesSync(pngBytes(99));
      final text = exportConversationToDshgo(
          convWith(['a/b/real.png', '../agn-p239-decoy/decoy.png']),
          uploadsDir: up.path);
      final env = envelope(text!);
      final assets = env['assets'] as Map;
      // real.png 经 basename 剥离后命中；诱饵路径剥到 decoy.png 在
      // uploads 里不存在 → 如实丢
      expect(assets.length, 1);
      expect(assets.containsKey(expectAssetId(bytes)), isTrue);
      expect(assets.containsKey(expectAssetId(pngBytes(99))), isFalse);
    });

    test('T8 重复附件去重：同文件多消息，assets 段仅一份', () {
      final up = upDir();
      addTearDown(() => up.deleteSync(recursive: true));
      final bytes = pngBytes(31);
      File('${up.path}/dup.png').writeAsBytesSync(bytes);
      final conv = {
        'id': 'c-dup',
        'title': '去重',
        'messages': [
          {
            'role': 'user',
            'content': '一',
            'attachments': ['dup.png'],
            'timestamp': '2026-02-02T00:00:00.000',
          },
          {
            'role': 'assistant',
            'content': 'ok',
            'timestamp': '2026-02-02T00:00:01.000',
          },
          {
            'role': 'user',
            'content': '二',
            'attachments': ['dup.png'],
            'timestamp': '2026-02-02T00:00:02.000',
          },
        ],
      };
      final text = exportConversationToDshgo(conv, uploadsDir: up.path);
      final env = envelope(text!);
      expect((env['assets'] as Map).length, 1);
      final body = bodyOf(env['code'] as String);
      final users = (body['entries'] as List)
          .where((e) => e['type'] == 'user')
          .map((e) => e as Map)
          .toList();
      expect(users, hasLength(2));
      expect(users.every((u) => (u['images'] as List).isNotEmpty), isTrue);
    });
  });

  group('P2-39. REST：/api/export/target dshgo 走 workspace uploads', () {
    late Store store;
    late shelf_router.Router router;
    setUp(() {
      store = Store(Directory.systemTemp.createTempSync('agn-p239-rest-').path)
        ..seed();
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });
    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'},
      );
      final res = await router(req);
      final payload =
          jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      payload['#status'] = res.statusCode;
      return payload;
    }

    test('R1 workspace/uploads 图片随导出进 assets 段', () async {
      final conv = store.createConversation('REST 会话');
      // 工作区根显式绑定（_wsRoot：bind_path 优先）
      final wsRoot = Directory.systemTemp.createTempSync('agn-p239-ws-')
        ..createSync(recursive: true);
      addTearDown(() => wsRoot.deleteSync(recursive: true));
      Directory('${wsRoot.path}/uploads').createSync(recursive: true);
      final bytes = pngBytes(5);
      File('${wsRoot.path}/uploads/shot.png').writeAsBytesSync(bytes);
      store.config['workspace'] = {
        ...((store.config['workspace'] as Map?) ?? {}),
        'bind_path': wsRoot.path,
      };
      (conv['messages'] as List).addAll(<Map<String, dynamic>>[
        {
          'role': 'user',
          'content': '截图',
          'attachments': ['shot.png'],
          'timestamp': '2026-03-03T00:00:00.000',
        },
        {
          'role': 'assistant',
          'content': '好的',
          'timestamp': '2026-03-03T00:00:01.000',
        },
      ]);
      store.markDirty();
      final r = await call('POST', '/api/export/target',
          {'format': 'dshgo', 'all': true});
      expect(r['#status'], 200);
      expect(r['ok'], true);
      expect(r['exported'], 1);
      final env = envelope((r['files'] as List).first as String);
      final id = expectAssetId(bytes);
      expect((env['assets'] as Map)[id]!['type'], 'image/png');
      expect((env['assets'] as Map)[id]!['data'], base64.encode(bytes));
      final body = bodyOf(env['code'] as String);
      final userEntry = (body['entries'] as List)
          .firstWhere((e) => e['type'] == 'user') as Map;
      expect((userEntry['images'] as List).first['id'], id);
    });

    test('R2 无图片会话：REST 导出零回归（无 assets 键）', () async {
      final conv = store.createConversation('纯文本');
      (conv['messages'] as List).addAll(<Map<String, dynamic>>[
        {
          'role': 'user',
          'content': '纯文本消息',
          'timestamp': '2026-03-03T00:00:00.000',
        },
        {
          'role': 'assistant',
          'content': '回复',
          'timestamp': '2026-03-03T00:00:01.000',
        },
      ]);
      store.markDirty();
      final r = await call('POST', '/api/export/target',
          {'format': 'dshgo', 'all': true});
      expect(r['#status'], 200);
      expect(r['exported'], 1);
      expect(
          envelope((r['files'] as List).first as String)
              .containsKey('assets'),
          isFalse);
    });
  });
}

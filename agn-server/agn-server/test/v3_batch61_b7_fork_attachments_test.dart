// v3 报告 B7（第六十一批）：fork 复制附件文件本体。
//
// 背景：fork 原实现只复制附件引用（文件本体共享）——删原会话附件后
// fork 会话引用失效。本批对标 RikkaHub fork copyFile：fork 时把
// uploads/ 内的附件文件复制一份，消息内引用同步替换新名。
//
// 验证（自包含，本地真实文件/store 操作，不依赖外网）：
//   T1) fork 时附件本体复制：消息 attachments 指向新文件名，新文件
//       内容与源一致，源文件仍在（原会话不受影响）；
//   T2) 删原会话附件文件后，fork 会话附件仍可读（引用未失效）；
//   T3) 源文件不存在的引用如实保留 + missing_files 计数（不静默丢弃）；
//   T4) 附件名无 up- 前缀/多附件/截断范围外附件不复制；
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api.dart' show Api;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  late String uploadsPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-b61-fork-');
    store = Store(tmp.path)..seed();
    uploadsPath = '${tmp.path}/workspace/uploads';
    Directory(uploadsPath).createSync(recursive: true);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  Future<Map<String, dynamic>> postFork(String convId, String upTo) async {
    final router = Api(store).router;
    final req = shelf.Request(
      'POST',
      Uri.parse('http://localhost:11828/conversations/$convId/fork'),
      body: jsonEncode({'up_to_msg_id': upTo}),
      headers: {'content-type': 'application/json'},
    );
    final res = await router(req);
    expect(res.statusCode, 200);
    return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
  }

  group('B7: fork 复制附件文件本体', () {
    test('T1 附件本体复制：新引用 + 新文件 + 源文件保留', () async {
      // 源附件（模拟前端上传产物：up-<ts>-<名>）。
      final src = File('$uploadsPath/up-1000-规格书.png')..writeAsBytesSync([1, 2, 3, 4]);
      final conv = store.createConversation('');
      (store.convById(conv['id'] as String)!['messages'] as List).add({
        'id': 'm-b61-msg1',
        'role': 'user',
        'content': 'msg1',
        'attachments': ['up-1000-规格书.png'],
        'timestamp': DateTime.now().toIso8601String(),
      });
      (store.convById(conv['id'] as String)!['messages'] as List).add({
        'id': 'm-b61-msg2',
        'role': 'assistant',
        'content': 'msg2',
        'timestamp': DateTime.now().toIso8601String(),
      });

      final body = await postFork(conv['id'] as String, 'm-b61-msg1');

      expect(body['ok'], isTrue);
      expect(body['copied_files'], 1);
      expect(body['missing_files'], 0);
      final forked = store.convById(body['forked_id'] as String);
      final atts = ((forked!['messages'] as List).first as Map)['attachments'] as List;
      // 引用已换成新名（不再是原文件名）。
      expect(atts.first.toString().startsWith('up-'), isTrue);
      expect(atts.first, isNot('up-1000-规格书.png'));
      // 新文件本体存在且内容一致。
      final copied = File('$uploadsPath/${atts.first}');
      expect(copied.existsSync(), isTrue, reason: '新附件文件必须落盘');
      expect(copied.readAsBytesSync(), [1, 2, 3, 4]);
      // 源文件仍在（原会话不受影响）。
      expect(src.existsSync(), isTrue);
    });

    test('T2 源文件删除后 fork 引用不失效', () async {
      File('$uploadsPath/up-2000-img.png').writeAsBytesSync([9, 9]);
      final conv = store.createConversation('');
      (store.convById(conv['id'] as String)!['messages'] as List).add({
        'id': 'm-b61-t2',
        'role': 'user',
        'content': 'm',
        'attachments': ['up-2000-img.png'],
        'timestamp': DateTime.now().toIso8601String(),
      });
      final body = await postFork(conv['id'] as String, 'm-b61-t2');
      expect(body['copied_files'], 1);
      final forked = store.convById(body['forked_id'] as String);
      final newRef =
          ((forked!['messages'] as List).first as Map)['attachments'][0] as String;
      // 模拟删原会话附件（清理源文件）。
      File('$uploadsPath/up-2000-img.png').deleteSync();
      // fork 会话的附件仍可读（本体已复制）。
      expect(File('$uploadsPath/$newRef').existsSync(), isTrue,
          reason: 'B7 主诉：删源后 fork 引用不能失效');
      expect(File('$uploadsPath/$newRef').readAsBytesSync(), [9, 9]);
    });

    test('T3 源文件缺失：引用如实保留 + missing_files 计数', () async {
      final conv = store.createConversation('');
      (store.convById(conv['id'] as String)!['messages'] as List).add({
        'id': 'm-b61-t3',
        'role': 'user',
        'content': 'm',
        // 引用一个从未上传过的文件名。
        'attachments': ['up-3000-ghost.png'],
        'timestamp': DateTime.now().toIso8601String(),
      });
      final body = await postFork(conv['id'] as String, 'm-b61-t3');
      expect(body['copied_files'], 0);
      expect(body['missing_files'], 1, reason: '缺源必须如实计数（不静默丢弃）');
      final forked = store.convById(body['forked_id'] as String);
      final atts = ((forked!['messages'] as List).first as Map)['attachments'] as List;
      expect(atts.first, 'up-3000-ghost.png', reason: '引用保留原样');
    });

    test('T4 无 up- 前缀附件名 + 多附件 + 截断外不复制', () async {
      File('$uploadsPath/plain.txt').writeAsBytesSync([7]);
      File('$uploadsPath/up-4000-b.png').writeAsBytesSync([8]);
      final conv = store.createConversation('');
      (store.convById(conv['id'] as String)!['messages'] as List).add({
        'id': 'm-b61-t4a',
        'role': 'user',
        'content': 'keep',
        // 无 up- 前缀（历史/外部写入）：新名规则应保持 base 原样。
        'attachments': ['plain.txt'],
        'timestamp': DateTime.now().toIso8601String(),
      });
      (store.convById(conv['id'] as String)!['messages'] as List).add({
        'id': 'm-b61-t4b',
        'role': 'assistant',
        'content': 'cut-off',
        // 截断点之后的消息：附件不应被复制。
        'attachments': ['up-4000-b.png'],
        'timestamp': DateTime.now().toIso8601String(),
      });
      final body = await postFork(conv['id'] as String, 'm-b61-t4a');
      expect(body['kept_messages'], 1);
      expect(body['copied_files'], 1, reason: '仅截断前缀内的附件被复制');
      // 新名规则：无 up- 前缀 → up-<ts>-fork-plain.txt。
      final forked = store.convById(body['forked_id'] as String);
      final atts = ((forked!['messages'] as List).first as Map)['attachments'] as List;
      expect(atts.first.toString().contains('fork-plain.txt'), isTrue);
      expect(File('$uploadsPath/${atts.first}').existsSync(), isTrue);
      // 截断外附件文件未复制（目录里不存在 -fork- 后缀的 b.png）。
      final forks = Directory(uploadsPath)
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('fork-b.png'))
          .length;
      expect(forks, 0);
    });
  });
}

// v1.4.34 · 审计 2026-11 §二.9 回归：云同步双向闭环（列表 + 恢复）。
//
// 断点（深度功能审计报告 §二.9）：
//   cloud_sync.dart 有 GET 下载请求构造（:155-169）但无下载/恢复 REST 端点
//   （grep 零命中）——备份单向上云，数据只出不进，本地数据损坏时备份形同虚设。
//
// 本测试自包含真实 HTTP 往返（本地 mock WebDAV/S3 服务器），验证：
//   1) WebDAV/S3：GET /api/sync/backups 真调上游列目录并解析文件名；
//   2) dry_run=true 预检：解析备份 + 汇报各段条数，不动任何数据；
//   3) 恢复：数据段（conversations/memories/personas/skills/injects）真恢复落盘；
//   4) 恢复不动 config/keys/providers/models（运行配置与密钥安全）；
//   5) 畸形备份（非 agn-backup 格式/非 JSON/名字带路径穿越）→ 400/404，不动数据。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api_extras.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart' show Router;
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String base;
  final Map<String, List<int>> remoteFiles = <String, List<int>>{};

  setUp(() async {
    remoteFiles.clear();
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}/dav';
    server.listen((HttpRequest req) async {
      // 剥 /dav 前缀与 /backups（prefix）段，得到纯文件名
      var path = req.uri.path.replaceFirst('/dav', '');
      path = path.replaceFirst(RegExp('^/backups/'), '');
      if (req.method == 'PROPFIND' || (req.method == 'GET' && path.isEmpty)) {
        // WebDAV 列目录：返回 multistatus XML
        final buf = StringBuffer('<?xml version="1.0"?>'
            '<D:multistatus xmlns:D="DAV:">');
        for (final name in remoteFiles.keys) {
          buf.write('<D:response><D:href>/dav/$name</D:href></D:response>');
        }
        buf.write('</D:multistatus>');
        req.response.statusCode = 207;
        req.response.headers.contentType =
            ContentType.parse('application/xml; charset=utf-8');
        req.response.write(buf.toString());
        await req.response.close();
        return;
      }
      if (req.method == 'GET' && remoteFiles.containsKey(path)) {
        final bytes = remoteFiles[path.replaceFirst('/', '')]!;
        req.response.statusCode = 200;
        req.response.add(bytes);
        await req.response.close();
        return;
      }
      req.response.statusCode = 404;
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-v1434-restore-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    // 配置 WebDAV 目标
    final e = <String, dynamic>{
      'sync': <String, dynamic>{
        'kind': 'webdav',
        'url': base,
        'username': 'u',
        'password': 'p',
        'prefix': 'backups',
      },
    };
    s.config['extras'] = e;
    return s;
  }

  Future<Map<String, dynamic>> callApi(
      ApiExtras api, String method, String path,
      {Map<String, dynamic>? body}) async {
    final router = Router();
    api.register(router);
    final resp = await router.call(Request(
      method,
      Uri.parse('http://localhost$path'),
      body: body == null ? null : jsonEncode(body),
    ));
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  Map<String, dynamic> backupPayload({
    int convs = 2,
    int memories = 3,
    List<String> convTitles = const ['备份会话A', '备份会话B'],
  }) =>
      <String, dynamic>{
        'format': 'agn-backup',
        'version': '1.4.25',
        'exported_at': '2026-11-01T00:00:00Z',
        'conversations': <Map<String, dynamic>>[
          for (final t in convTitles)
            <String, dynamic>{
              'id': 'conv-$t',
              'title': t,
              'messages': <Map<String, dynamic>>[],
            },
        ],
        'memories': <Map<String, dynamic>>[
          for (var i = 0; i < memories; i++)
            <String, dynamic>{'id': 'mem-$i', 'title': '备忘$i'},
        ],
        'personas': <Map<String, dynamic>>[],
        'skills': <Map<String, dynamic>>[],
        'injects': <Map<String, dynamic>>[],
      };

  test('C1 WebDAV 列备份：PROPFIND → 解析文件名列表', () async {
    remoteFiles['agn-backup-20261101.json'] = utf8.encode('{}');
    remoteFiles['agn-backup-20261102.json'] = utf8.encode('{}');
    final s = seedStore();
    final api = ApiExtras(s);
    final r = await callApi(api, 'GET', '/api/sync/backups');
    expect(r['ok'], isTrue);
    expect(r['kind'], 'webdav');
    expect((r['backups'] as List), hasLength(2));
    expect((r['backups'] as List).toString(), contains('20261101'));
  });

  test('C2 dry_run 预检：汇报段条数且不动数据', () async {
    final payload = backupPayload();
    remoteFiles['bak.json'] = utf8.encode(jsonEncode(payload));
    final s = seedStore();
    // 先造一些本地数据，确认 dry_run 不动它
    s.conversations.add(<String, dynamic>{
      'id': 'local-conv',
      'title': '本地原会话',
      'messages': <Map<String, dynamic>>[],
    });
    final before = s.conversations.length;
    final api = ApiExtras(s);
    final r = await callApi(api, 'POST', '/api/sync/restore',
        body: <String, dynamic>{'name': 'bak.json', 'dry_run': true});
    expect(r['ok'], isTrue);
    expect(r['dry_run'], isTrue);
    expect((r['sections'] as Map)['conversations'], 2);
    expect((r['sections'] as Map)['memories'], 3);
    // dry_run 不动数据
    expect(s.conversations.length, before);
    expect(s.conversations.first['id'], 'local-conv');
  });

  test('C3 真恢复：数据段落盘且 config/keys 不动', () async {
    final payload = backupPayload();
    remoteFiles['bak.json'] = utf8.encode(jsonEncode(payload));
    final s = seedStore();
    // 本地已有配置与 Key（恢复不应动）
    s.providers.add(<String, dynamic>{'name': 'P_LOCAL', 'base': 'http://x'});
    s.models.add(<String, dynamic>{'id': 'm_local', 'prov': 'P_LOCAL', 'on': true});
    final keysBefore = s.keys.length;
    final provsBefore = s.providers.length;
    final api = ApiExtras(s);
    final r = await callApi(api, 'POST', '/api/sync/restore',
        body: <String, dynamic>{'name': 'bak.json'});
    expect(r['ok'], isTrue);
    expect(r['restored'], 'bak.json');
    // 数据段真恢复
    expect(s.conversations.length, 2);
    expect(s.conversations.first['title'], '备份会话A');
    expect(s.memories.length, 3);
    // config/keys/providers/models 未动
    expect(s.keys.length, keysBefore);
    expect(s.providers.length, provsBefore);
    expect(
        s.providers.where((p) => p['name'] == 'P_LOCAL').length, 1,
        reason: '恢复不得清空本地 providers');
    expect(s.models.where((m) => m['id'] == 'm_local').length, 1);
    // 落盘验证：重载后数据仍在
    final reborn = Store(s.dataDir)..load();
    expect(reborn.conversations.length, 2);
    expect(reborn.memories.length, 3);
  });

  test('C4 畸形备份：非 agn-backup 格式 → 400 不动数据', () async {
    remoteFiles['bad.json'] = utf8.encode(jsonEncode({'format': 'other'}));
    final s = seedStore();
    s.conversations.add(<String, dynamic>{
      'id': 'local',
      'title': '本地',
      'messages': <Map<String, dynamic>>[],
    });
    final api = ApiExtras(s);
    final r = await callApi(api, 'POST', '/api/sync/restore',
        body: <String, dynamic>{'name': 'bad.json'});
    expect(r['ok'], isFalse);
    expect(s.conversations.length, 1, reason: '畸形备份不得动数据');
    expect(s.conversations.first['id'], 'local');
  });

  test('C5 名字路径穿越 → 400；不存在 → 404', () async {
    final s = seedStore();
    final api = ApiExtras(s);
    final r1 = await callApi(api, 'POST', '/api/sync/restore',
        body: <String, dynamic>{'name': '../../etc/passwd'});
    expect(r1['ok'], isFalse);
    final r2 = await callApi(api, 'POST', '/api/sync/restore',
        body: <String, dynamic>{'name': 'ghost.json'});
    expect(r2['ok'], isFalse);
    expect(r2['error'].toString(), contains('不存在'));
  });

  test('C6 本地备份目录：列表 + 恢复走本地路径', () async {
    final dir = Directory.systemTemp.createTempSync('agn-v1434-localbak-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    s.config['extras'] = <String, dynamic>{
      'sync': <String, dynamic>{'kind': 'local'},
    };
    // 手动造一个本地备份文件
    final bakDir = Directory('${dir.path}/backups')..createSync(recursive: true);
    final payload = backupPayload(convTitles: <String>['本地备份会话']);
    File('${bakDir.path}/local-bak.json').writeAsStringSync(jsonEncode(payload));
    final api = ApiExtras(s, workspaceDir: dir.path);
    final list = await callApi(api, 'GET', '/api/sync/backups');
    expect(list['ok'], isTrue);
    expect(list['kind'], 'local');
    expect((list['backups'] as List), contains('local-bak.json'));
    final r = await callApi(api, 'POST', '/api/sync/restore',
        body: <String, dynamic>{'name': 'local-bak.json'});
    expect(r['ok'], isTrue);
    expect(s.conversations.first['title'], '本地备份会话');
  });
}
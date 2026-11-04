// v1.4.11 回归：Skills 三源加载 / 内置插件开关 API。
// 验证方式：真实 shelf Router + 临时 Store（随机端口 HTTP）。
// - POST /skills upsert 入库 + 默认关闭 + 同名覆盖；
// - GET /skill-repo 返回内置仓库（中性技能）；
// - PATCH /plugins/<id> 持久化 config.plugins，GET /plugins 反映开关；
// - DELETE /skills/<name> 删除。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf_io.dart' as io;
import 'package:test/test.dart';

void main() {
  late Store store;
  late HttpServer server;
  late String base;

  setUp(() async {
    final dir =
        Directory.systemTemp.createTempSync('agn-skills-plugins-test');
    addTearDown(() => dir.deleteSync(recursive: true));
    store = Store(dir.path)..seed();
    server = await io.serve(Api(store).router, '127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    base = 'http://127.0.0.1:${server.port}'; // Router 相对路径（/api 前缀在挂载层）
  });

  Future<Map<String, dynamic>> req(String method, String path,
      [Map<String, dynamic>? body]) async {
    final r = await HttpClient()
        .openUrl(method, Uri.parse('$base$path'))
      ..headers.contentType = ContentType.json;
    if (body != null) r.write(jsonEncode(body));
    final res = await r.close();
    final text = await res.transform(utf8.decoder).join();
    return jsonDecode(text) as Map<String, dynamic>;
  }

  test('POST /skills：加载入库、默认关闭、同名覆盖', () async {
    final a = await req('POST', '/skills', {
      'name': '测试技能',
      'desc': '用于回归',
      'prompt': '回答时全部用反问句。',
      'source': 'file',
    });
    expect(a['enabled'], false, reason: '加载后默认关闭（开启才生效）');
    expect(a['prompt'], '回答时全部用反问句。');

    // 同名覆盖（再次加载=更新）
    final b = await req('POST', '/skills', {
      'name': '测试技能',
      'desc': '更新版',
      'prompt': '新正文',
      'source': 'url',
    });
    expect(b['prompt'], '新正文');

    final list = await req('GET', '/skills');
    final mine = (list['skills'] as List)
        .cast<Map>()
        .where((s) => s['name'] == '测试技能')
        .toList();
    expect(mine.length, 1, reason: '同名 upsert 不产生重复条目');
    expect(mine.first['source'], 'url');
  });

  test('PATCH+DELETE /skills/<name>：开关与删除', () async {
    await req('POST', '/skills',
        {'name': '开关技能', 'desc': '', 'prompt': 'x', 'source': 'repo'});
    // 路径参数含中文 → 必须 percent-encoding（HttpClient 不自动编码）
    final enc = Uri.encodeComponent('开关技能');
    final on = await req('PATCH', '/skills/$enc', {'enabled': true});
    expect(on['enabled'], true);
    final del = await req('DELETE', '/skills/$enc');
    expect(del['removed'], 1);
    final del2 = await req('DELETE', '/skills/$enc');
    expect(del2['removed'], 0);
  });

  test('GET /skill-repo：内置仓库全为中性技能（无角色自述/无越狱内容）', () async {
    final repo = await req('GET', '/skill-repo');
    final items = (repo['skills'] as List).cast<Map>();
    expect(items, isNotEmpty);
    for (final s in items) {
      expect(s['name'], isNotEmpty);
      expect((s['prompt'] as String).isNotEmpty, isTrue);
      // 仓库技能不得包含"我是××"式角色自述或越狱类关键词
      final p = (s['prompt'] as String) + (s['name'] as String);
      expect(p.contains(RegExp(r'我是.{0,8}(助手|酱|姐|哥|娘)')), isFalse,
          reason: '仓库技能不得注入角色自述');
      expect(p.toLowerCase().contains('jailbreak'), isFalse);
    }
  });

  test('PATCH /plugins/<id>：开关持久化（GET /plugins 反映；未知 id 404）', () async {
    final list = await req('GET', '/plugins');
    final plugins = (list['plugins'] as List).cast<Map>();
    expect(plugins.length, greaterThanOrEqualTo(6));
    // 默认全开（与历史行为一致）
    expect(plugins.every((p) => p['enabled'] == true), isTrue);

    // 关闭 terminal 插件 → GET 反映 false
    final off = await req('PATCH', '/plugins/terminal', {'enabled': false});
    expect(off['enabled'], false);
    final list2 = await req('GET', '/plugins');
    final t = (list2['plugins'] as List)
        .cast<Map>()
        .firstWhere((p) => p['id'] == 'terminal');
    expect(t['enabled'], false);

    // 未知 id → 404
    final bad = await HttpClient()
        .openUrl('PATCH', Uri.parse('$base/plugins/no-such-plugin'))
      ..headers.contentType = ContentType.json;
    bad.write(jsonEncode({'enabled': false}));
    final res = await bad.close();
    expect(res.statusCode, 404);
  });
}

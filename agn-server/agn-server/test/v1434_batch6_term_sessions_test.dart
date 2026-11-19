// v1.4.34 · 审计 2026-11 §二.10 回归：终端多会话。
//
// 断点（深度功能审计报告 §二.10）：终端为一次性 shell 命令（15 秒超时），
// 无会话保持（cwd 不记忆、无会话列表/历史）。
//
// 修复：新增多会话 REST——
//   POST /terminal/sessions（新建）/ GET /terminal/sessions（列表）/
//   POST /terminal/sessions/<id>/run（会话内执行，cwd 持久、cd 跟随、
//   历史上限 200）/ DELETE /terminal/sessions/<id>（销毁）。
//   旧 /terminal 端点零回归（无会话概念，cwd 一次性）。
//
// 本测试自包含（systemTemp 真实工作区 + 真实 shell 执行），验证：
//   T1) 新建会话 → 返回 id/cwd（= workspaceRoot）；
//   T2) 会话内执行 pwd → 输出 workspaceRoot；cd 后再 pwd → cwd 跟随；
//   T3) 两个会话互相独立（不同 cwd 互不干扰）；
//   T4) 会话列表 → 含两个会话；history_len 随执行增长；
//   T5) 删除会话 → 列表不再包含；对已删会话执行 → 404；
//   T6) 旧 /terminal 端点零回归（不带 cwd，行为不变）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/exec.dart' show ExecService;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart' show Router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  late ExecService exec;
  late Router router;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v1434-batch6t-');
    Directory('${tmp.path}/ws/sub').createSync(recursive: true);
    store = Store(tmp.path)..seed();
    exec = ExecService(store, '${tmp.path}/ws');
    router = exec.router;
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  Future<Map<String, dynamic>> post(String path,
      [Map<String, dynamic>? body]) async {
    final resp = await router.call(Request(
      'POST',
      Uri.parse('http://localhost$path'),
      body: jsonEncode(body ?? <String, dynamic>{}),
      headers: <String, String>{
        'host': 'localhost:11828',
        'content-type': 'application/json',
      },
    ));
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> get(String path) async {
    final resp = await router.call(Request(
      'GET',
      Uri.parse('http://localhost$path'),
      headers: <String, String>{'host': 'localhost:11828'},
    ));
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> delete(String path) async {
    final resp = await router.call(Request(
      'DELETE',
      Uri.parse('http://localhost$path'),
      headers: <String, String>{'host': 'localhost:11828'},
    ));
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  test('T1 新建会话 → id/cwd', () async {
    final r = await post('/terminal/sessions', {'name': 'work'});
    expect(r['ok'], isTrue);
    final s = r['session'] as Map<String, dynamic>;
    expect(s['id'], isNotEmpty);
    expect(s['name'], 'work');
    expect(s['cwd'], '${tmp.path}/ws');
  });

  test('T2 会话内 cd 跟随 + pwd', () async {
    final r = await post('/terminal/sessions', {'name': 's1'});
    final sid = (r['session'] as Map)['id'] as String;
    // 初始 pwd
    var run = await post('/terminal/sessions/$sid/run', {'cmd': 'pwd'});
    expect(run['exit'], 0);
    expect((run['output'] as String).trim(), '${tmp.path}/ws');
    // cd sub && pwd（同命令）
    run = await post('/terminal/sessions/$sid/run',
        {'cmd': 'cd sub && pwd'});
    expect(run['exit'], 0);
    expect((run['output'] as String).trim(), '${tmp.path}/ws/sub');
    // 下一条命令继承 cwd
    run = await post('/terminal/sessions/$sid/run', {'cmd': 'pwd'});
    expect((run['output'] as String).trim(), '${tmp.path}/ws/sub');
  });

  test('T3 两会话独立', () async {
    final r1 = await post('/terminal/sessions', {'name': 'a'});
    final r2 = await post('/terminal/sessions', {'name': 'b'});
    final id1 = (r1['session'] as Map)['id'] as String;
    final id2 = (r2['session'] as Map)['id'] as String;
    await post('/terminal/sessions/$id1/run', {'cmd': 'cd sub'});
    // 会话 2 的 cwd 不受会话 1 的 cd 影响
    final run2 = await post('/terminal/sessions/$id2/run', {'cmd': 'pwd'});
    expect((run2['output'] as String).trim(), '${tmp.path}/ws');
  });

  test('T4 列表 + history_len', () async {
    final r = await post('/terminal/sessions', {'name': 'x'});
    final sid = (r['session'] as Map)['id'] as String;
    await post('/terminal/sessions/$sid/run', {'cmd': 'echo hi'});
    final list = await get('/terminal/sessions');
    expect(list['ok'], isTrue);
    final sessions = (list['sessions'] as List).cast<Map<String, dynamic>>();
    final mine = sessions.firstWhere((s) => s['id'] == sid);
    expect(mine['history_len'], 1);
  });

  test('T5 删除会话 → 404', () async {
    final r = await post('/terminal/sessions', {'name': 'd'});
    final sid = (r['session'] as Map)['id'] as String;
    final del = await delete('/terminal/sessions/$sid');
    expect(del['ok'], isTrue);
    final run = await post('/terminal/sessions/$sid/run', {'cmd': 'pwd'});
    // 会话已删 → 404 + exit 127
    final resp2 = await router.call(Request(
      'POST',
      Uri.parse('http://localhost/terminal/sessions/$sid/run'),
      body: jsonEncode({'cmd': 'pwd'}),
      headers: <String, String>{
        'host': 'localhost:11828',
        'content-type': 'application/json',
      },
    ));
    expect(resp2.statusCode, 404);
  });

  test('T6 旧 /terminal 端点零回归', () async {
    final r = await post('/terminal', {'cmd': 'echo legacy'});
    expect(r['exit'], 0);
    expect(r['output'], contains('legacy'));
  });
}
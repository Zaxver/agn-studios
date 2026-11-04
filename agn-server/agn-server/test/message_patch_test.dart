// v1.4.9 回归：PATCH /api/conversations/<id>/messages/<mid> 必须真正落库。
// 根因：① 旧实现只认 content/alts——前端重新生成/重发推上来的
//   branch_snapshots 被静默丢弃，done 后 _selectConv 重取会话，
//   ‹ › 版本切换器消失（实测反馈）；
// ② 旧实现改的是 Map 拷贝 mm，从不写回 c['messages']——存储根本没变。
// 验证方式：真实 shelf Router + 临时 Store（随机端口 HTTP）。
import 'dart:async';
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
        Directory.systemTemp.createTempSync('agn-patch-msg-test');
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

  test('PATCH messages：branch_snapshots 落库且写回存储（GET 可见）', () async {
    // 建会话 + 一条 user 消息
    final conv = await req('POST', '/conversations', {'title': 't'});
    final convId = conv['id'] as String;
    final msg = await req('POST', '/conversations/$convId/messages',
        {'role': 'user', 'content': 'hi'});
    final mid = msg['id'] as String;

    // PATCH branch_snapshots（前端 _confirmRegenerate / _selectConv 的推送形态）
    final branch = [
      {
        'id': 'm-archived',
        'role': 'assistant',
        'content': '旧回复',
        'timestamp': '2026-01-01 00:00:00',
      }
    ];
    final patched = await req('PATCH', '/conversations/$convId/messages/$mid',
        {'branch_snapshots': [branch]});
    expect(patched['branch_snapshots'], isNotNull, reason: 'PATCH 响应应回带字段');

    // 关键：GET 重取后仍在（旧实现丢字段/改拷贝 → 这里必挂）
    final got = await req('GET', '/conversations/$convId');
    final msgs = (got['messages'] as List).cast<Map>();
    final anchor = msgs.firstWhere((m) => m['id'] == mid);
    final snaps = anchor['branch_snapshots'] as List?;
    expect(snaps, isNotNull, reason: 'branch_snapshots 必须持久化（切换器根因）');
    expect(((snaps!.first as List).first as Map)['content'], '旧回复');
  });

  test('PATCH messages：usage 计时字段（duration_ms 等）同样落库', () async {
    final conv = await req('POST', '/conversations', {'title': 't2'});
    final convId = conv['id'] as String;
    final msg = await req('POST', '/conversations/$convId/messages',
        {'role': 'assistant', 'content': 'reply'});
    final mid = msg['id'] as String;
    await req('PATCH', '/conversations/$convId/messages/$mid', {
      'usage': {
        'prompt_tokens': 12,
        'completion_tokens': 34,
        'total_tokens': 46,
        'duration_ms': 1500,
        'time_to_first_token_ms': 420,
        'tokens_per_second': 22.7,
      }
    });
    final got = await req('GET', '/conversations/$convId');
    final m = ((got['messages'] as List)
        .cast<Map>()
        .firstWhere((m) => m['id'] == mid))['usage'] as Map;
    expect(m['duration_ms'], 1500);
    expect(m['time_to_first_token_ms'], 420);
    expect(m['tokens_per_second'], 22.7);
  });
}

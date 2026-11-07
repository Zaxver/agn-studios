// v1.4.13 回归：会话数据第一重要，丢失无法挽回。
//
// 对应用户真机验收反馈：
//  ① 「发送消息回复中和完成时候显示的内容不一样，似乎会重新渲染，并且会
//     吞掉一些东西。不要重新渲染，生成什么就是什么。」——done 事件不再让前端
//     重取整段会话，服务端必须一次性把完整内容（parts）落库；重启后一字不差。
//  ② 「仍然只创建单个思考，多个思考覆盖第一个」——多个 thinking / tool 块
//     按时间序全部保留，各自计时不被覆盖。
//  ③ 「ai保存记忆无效」——记忆写入必须落盘，服务端重启后仍可读（前端由
//     memory_changed 事件刷新本地缓存）。
//
// 验证方式：临时目录 + 真实 Store（flush → 全新 Store load 模拟进程重启）；
//          会话 / 记忆的 API 链路另用真实 shelf Router + HTTP 复核。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf_io.dart' as io;
import 'package:test/test.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('agn-v1413-integrity');
    addTearDown(() => dir.deleteSync(recursive: true));
  });

  /// 一轮完整回复的有序内容块，对应验收描述里的「工具调用和思考（6）」：
  /// 思考 → 工具 → 正文 → 思考 → 工具 → 正文。
  List<Map<String, dynamic>> sixParts() => [
        {'kind': 'thinking', 'text': '先确认时间', 'ms': 1000},
        {
          'kind': 'tool',
          'name': 'get_time',
          'arguments': <String, dynamic>{},
          'result': '10:00',
          'ok': true,
        },
        {'kind': 'text', 'text': '现在查询天气。'},
        {'kind': 'thinking', 'text': '再想一下怎么组织回答', 'ms': 60000},
        {
          'kind': 'tool',
          'name': 'get_weather',
          'arguments': <String, dynamic>{'city': '北京'},
          'result': '晴 26℃',
          'ok': false,
        },
        {'kind': 'text', 'text': '我来帮你查看。'},
      ];

  group('Store 层：done 落库即最终真相', () {
    test('appendAssistantTurn 返回 msgId，多段 parts 与计时完整落库，重启后一字不差',
        () {
      final store = Store(dir.path)..seed();
      final convId = store.createConversation('会话数据验收')['id'] as String;
      store.appendUserTurn(convId, '现在几点、天气如何？');

      final parts = sixParts();
      final usage = <String, dynamic>{
        'prompt_tokens': 12,
        'completion_tokens': 34,
        'total_tokens': 46,
        'duration_ms': 61000,
        'time_to_first_token_ms': 420,
        'tokens_per_second': 0.6,
      };
      final toolCalls = <Map<String, dynamic>>[
        {
          'name': 'get_time',
          'arguments': <String, dynamic>{},
          'result': '10:00',
          'ok': true,
        },
        {
          'name': 'get_weather',
          'arguments': <String, dynamic>{'city': '北京'},
          'result': '晴 26℃',
          'ok': false,
        },
      ];
      final msgId = store.appendAssistantTurn(
        convId,
        '现在查询天气。\n\n我来帮你查看。',
        thinkingMs: 1000,
        usage: usage,
        toolCalls: toolCalls,
        parts: parts,
      );

      // ① 返回 id，且与落库消息一致（done 前端据此对齐 id，不必重取会话）
      expect(msgId, isNotNull,
          reason: 'done.message_id 需要服务端返回真实落库 id');
      final before = (store.convById(convId)!['messages'] as List).cast<Map>();
      expect(before.length, 2);
      expect(before.last['id'], msgId);

      store.flush(); // 显式落盘，模拟进程退出

      // ② 全新 Store 从同一目录恢复（等价于 App / 服务端重启）
      final reborn = Store(dir.path)..seed();
      expect(reborn.conversations.length, 1);
      final msgs =
          (reborn.convById(convId)!['messages'] as List).cast<Map>();
      expect(msgs.length, 2, reason: '用户消息与助手消息都必须保留');
      expect(msgs.first['role'], 'user');
      expect(msgs.first['content'], '现在几点、天气如何？');
      expect(msgs.last['role'], 'assistant');
      expect(msgs.last['id'], msgId);
      expect(msgs.last['content'], '现在查询天气。\n\n我来帮你查看。',
          reason: '正文不能被重新渲染吞掉');

      // ③ 6 个有序块一个不少；两个思考块各自计时，不互相覆盖
      final got = (msgs.last['parts'] as List).cast<Map>();
      expect(got.length, 6, reason: '多思考/多工具必须按序全量保留');
      expect(got.map((p) => p['kind'] as String).toList(), <String>[
        'thinking',
        'tool',
        'text',
        'thinking',
        'tool',
        'text',
      ]);
      expect(got[0]['ms'], 1000);
      expect(got[3]['ms'], 60000,
          reason: '第二个思考块的计时不能被第一个覆盖');
      expect(got[1]['name'], 'get_time');
      expect(got[4]['name'], 'get_weather');
      expect(got[4]['ok'], false);
      expect(got[2]['text'], '现在查询天气。');
      expect(got[5]['text'], '我来帮你查看。');

      expect(msgs.last['thinking_ms'], 1000);
      expect((msgs.last['usage'] as Map)['duration_ms'], 61000);
      expect((msgs.last['tool_calls'] as List).length, 2);
    });
  });

  group('HTTP 层：重启后会话与记忆仍可读回', () {
    late Store store;
    late HttpServer server;

    Future<Map<String, dynamic>> req(HttpServer s, String method, String path,
        [Map<String, dynamic>? body]) async {
      final r = await HttpClient()
          .openUrl(method, Uri.parse('http://127.0.0.1:${s.port}$path'))
        ..headers.contentType = ContentType.json;
      if (body != null) r.write(jsonEncode(body));
      final res = await r.close();
      final text = await res.transform(utf8.decoder).join();
      return jsonDecode(text) as Map<String, dynamic>;
    }

    setUp(() async {
      store = Store(dir.path)..seed();
      server = await io.serve(Api(store).router, '127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
    });

    test('多轮会话 + 编辑重发分支 + AI 保存记忆：重启后一条不丢', () async {
      // 两轮对话（模拟 done 后不重取、直接继续下一轮）
      final conv = await req(server, 'POST', '/conversations', {'title': 't'});
      final convId = conv['id'] as String;
      final u1 = await req(server, 'POST', '/conversations/$convId/messages',
          {'role': 'user', 'content': '第一轮问题'});
      await req(server, 'POST', '/conversations/$convId/messages',
          {'role': 'assistant', 'content': '第一轮回复'});
      await req(server, 'POST', '/conversations/$convId/messages',
          {'role': 'user', 'content': '第二轮问题'});
      await req(server, 'POST', '/conversations/$convId/messages',
          {'role': 'assistant', 'content': '第二轮回复'});

      // 编辑重发分支（‹ › 版本切换器的数据）
      final branch = [
        {'id': 'm-old', 'role': 'assistant', 'content': '被替换的旧回复'},
      ];
      await req(server, 'PATCH',
          '/conversations/$convId/messages/${u1['id']}',
          {'branch_snapshots': [branch]});

      // AI 通过 save_memory 写入记忆
      await req(server, 'POST', '/memories', {
        'content': '用户偏好简洁回答',
        'title': '偏好',
        'source': 'AI 自动保存',
      });

      store.flush(); // 模拟进程退出前的落盘

      // 重启：用同一数据目录开全新 Store / Router（旧实例不再写入）
      final reborn = Store(dir.path)..seed();
      final server2 = await io.serve(Api(reborn).router, '127.0.0.1', 0);
      addTearDown(() => server2.close(force: true));

      final got = await req(server2, 'GET', '/conversations/$convId');
      final msgs = (got['messages'] as List).cast<Map>();
      expect(msgs.length, 4, reason: '两轮共 4 条消息，重取不能少任何一条');
      expect(msgs.map((m) => m['content'] as String).toList(), <String>[
        '第一轮问题',
        '第一轮回复',
        '第二轮问题',
        '第二轮回复',
      ]);
      final anchor = msgs.firstWhere((m) => m['id'] == u1['id']);
      expect(anchor['branch_snapshots'], isNotNull);
      final snaps = anchor['branch_snapshots'] as List;
      expect(((snaps.first as List).first as Map)['content'], '被替换的旧回复',
          reason: '编辑重发分支必须随会话一起持久化');

      final mem = await req(server2, 'GET', '/memories');
      final list = (mem['memories'] as List).cast<Map>();
      expect(list.length, 1,
          reason: 'AI 保存的记忆重启后仍在（前端据此刷新缓存）');
      expect(list.first['content'], '用户偏好简洁回答');
    });
  });
}

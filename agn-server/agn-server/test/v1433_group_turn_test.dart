// v1.4.33 · P1-9：群聊 /turn 真按 persona 生成发言回归。
//
// 断点（Latest-check.md §3.4）：v1.4.30 的 /turn 只选出发言者，不生成内容。
// 本测试验证：@ 点名优先 → 按 persona + 独立 history 组装消息 → 真调上游
// → 写回该成员独立 history；未注入 LlmService / generate:false / 上游失败
// 一律如实降级为「仅调度」，绝不伪造 AI 发言。
import 'dart:convert';
import 'package:agn_server/version.dart' show agnSoftwareVersion;
import 'dart:io';

import 'package:agn_server/api_v1430.dart';
import 'package:agn_server/group_chat.dart';
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/parallel_chat.dart' show ParallelChatRegistry;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart' show Router;
import 'package:test/test.dart';

void main() {
  group('A. 纯逻辑：@ 与发言消息构造', () {
    test('A1 mentionedSpeaker 与 policy 无关，名字/id 大小写不敏感', () {
      final room = GroupChatRoom(
        id: 'r',
        members: <GroupMember>[
          const GroupMember(id: 'm0', name: 'Alice'),
          const GroupMember(id: 'm1', name: '研究员', persona: '冷静严谨'),
        ],
        policy: TurnPolicy.roundRobin,
      );
      expect(room.mentionedSpeaker('@研究员 说说'), 'm1');
      expect(room.mentionedSpeaker('@M1 hi'), 'm1');
      expect(room.mentionedSpeaker('@alice hi'), 'm0');
      expect(room.mentionedSpeaker('无人点名'), isNull);
      expect(room.mentionedSpeaker(null), isNull);
    });

    test('A2 buildGroupTurnMessages 注入 persona / 独立历史 / 本轮消息', () {
      const speaker =
          GroupMember(id: 'm1', name: '研究员', persona: '冷静、严谨、少废话');
      final history = <Map<String, dynamic>>[
        <String, dynamic>{
          'member_id': 'm1',
          'role': 'assistant',
          'content': '上一轮我的结论',
        },
        <String, dynamic>{
          'member_id': 'm1',
          'role': 'user',
          'content': '补充材料',
        },
      ];
      final msgs = buildGroupTurnMessages(
        speaker: speaker,
        lastText: '@研究员 请分析',
        independentHistory: history,
        mentions: <String>['研究员'],
      );
      expect(msgs.first['role'], 'system');
      expect(msgs.first['content'].toString(), contains('【角色设定】冷静、严谨、少废话'));
      expect(msgs.first['content'].toString(), contains('不要替其他成员说话'));
      expect(msgs.first['content'].toString(), contains('@ 点名发言：研究员'));
      expect(msgs[1], <String, dynamic>{
        'role': 'assistant',
        'content': '上一轮我的结论',
      });
      expect(msgs[2], <String, dynamic>{
        'role': 'user',
        'content': '补充材料',
      });
      expect(msgs.last, <String, dynamic>{
        'role': 'user',
        'content': '@研究员 请分析',
      });
    });

    test('A3 独立历史按 maxHistory 截断、空内容跳过、无 persona 不加设定', () {
      const speaker = GroupMember(id: 'x', name: 'X');
      final history = <Map<String, dynamic>>[
        for (var i = 0; i < 20; i++)
          <String, dynamic>{
            'member_id': 'x',
            'role': 'user',
            'content': 'h$i',
          },
        <String, dynamic>{
          'member_id': 'x',
          'role': 'user',
          'content': '   ',
        },
      ];
      final msgs = buildGroupTurnMessages(
        speaker: speaker,
        lastText: '',
        independentHistory: history,
        maxHistory: 3,
      );
      // system + 最近 3 条中的 2 条有效（末条空内容被跳过）+ 无 lastText = 3 条
      expect(msgs.length, 3);
      expect(msgs[1]['content'], 'h18');
      expect(msgs[2]['content'], 'h19');
      expect(msgs.last['content'].toString(), isNot(contains('   ')));
      expect(msgs.first['content'].toString(), isNot(contains('【角色设定】')));
    });
  });

  group('B. REST /turn 真生成', () {
    late HttpServer upstream;
    late String base;
    final List<Map<String, dynamic>> upstreamBodies =
        <Map<String, dynamic>>[];

    setUp(() async {
      upstreamBodies.clear();
      upstream = await HttpServer.bind('127.0.0.1', 0);
      base = 'http://127.0.0.1:${upstream.port}/v1';
      upstream.listen((HttpRequest req) async {
        final raw = await utf8.decoder.bind(req).join();
        try {
          upstreamBodies.add(jsonDecode(raw) as Map<String, dynamic>);
        } catch (_) {}
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'message': <String, dynamic>{
                'role': 'assistant',
                'content': 'GROUP_REPLY_FROM_UPSTREAM',
              },
            }
          ],
        }));
        await req.response.close();
      });
    });

    tearDown(() async => upstream.close(force: true));

    Store seedStore({bool withModels = true}) {
      final dir = Directory.systemTemp.createTempSync('agn-v1433-group-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final s = Store(dir.path)..seed();
      s.providers.add(<String, dynamic>{
        'name': 'P1',
        'base': base,
        'protocol': 'openai_chat',
      });
      if (withModels) {
        s.models.add(<String, dynamic>{
          'id': 'm1',
          'prov': 'P1',
          'on': true,
          'ctx': 4096,
        });
      }
      s.keys.add(<String, dynamic>{
        'kid': 'k1',
        'realKey': 'KEY_PLAINTEXT',
        'prov': 'P1',
        'status': 'available',
        'req': 0,
        'ok': 0,
        'fail': 0,
      });
      return s;
    }

    Router routerFor(Store s, {bool withLlm = true}) {
      final router = Router();
      ApiV1430(s,
              registry: ParallelChatRegistry(),
              llm: withLlm ? LlmService(s) : null)
          .register(router);
      return router;
    }

    Future<Map<String, dynamic>> call(Router router, String method, String path,
        [Map<String, dynamic> body = const <String, dynamic>{}]) async {
      final resp = await router.call(Request(
        method,
        Uri.parse('http://localhost$path'),
        body: jsonEncode(body),
      ));
      return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
    }

    Future<void> createRoom(Router router) => call(
          router,
          'POST',
          '/api/group/rooms',
          <String, dynamic>{
            'id': 'r1',
            'members': <dynamic>[
              <String, dynamic>{
                'id': 'm0',
                'name': 'Alice',
                'persona': '活泼爱吐槽',
              },
              <String, dynamic>{
                'id': 'm1',
                'name': '研究员',
                'persona': '冷静、严谨、只讲证据',
              },
            ],
            'policy': 'round_robin',
          },
        ).then((_) {});

    test('B1 @ 点名 → 真调上游生成 → 写回独立 history', () async {
      final s = seedStore();
      final router = routerFor(s);
      await createRoom(router);
      final j = await call(router, 'POST', '/api/group/rooms/r1/turn',
          <String, dynamic>{'last_text': '@研究员 请分析这段代码'});
      expect(j['ok'], true);
      expect(j['next_speaker'], 'm1', reason: '@ 优先于 roundRobin');
      expect(j['mentions'], contains('研究员'));
      expect(j['generated'], true);
      expect(j['generated_text'], 'GROUP_REPLY_FROM_UPSTREAM');
      expect(j['upstream_called'], true);
      expect(j['history_total'], 1);
      final hist = j['independent_history'] as List;
      expect(hist.length, 1);
      expect((hist.single as Map)['member_id'], 'm1');
      expect((hist.single as Map)['generated'], true);
      // 上游请求真的带 persona 与角色名
      expect(upstreamBodies.length, 1);
      final msgs = upstreamBodies.single['messages'] as List;
      final sys = (msgs.first as Map)['content'].toString();
      expect(sys, contains('【角色设定】冷静、严谨、只讲证据'));
      expect(sys, contains('研究员'));
      expect((msgs.last as Map)['content'], '@研究员 请分析这段代码');
    });

    test('B2 generate:false → 逐字保留旧「仅调度」行为', () async {
      final s = seedStore();
      final router = routerFor(s);
      await createRoom(router);
      final j = await call(router, 'POST', '/api/group/rooms/r1/turn',
          <String, dynamic>{
            'last_text': '大家好',
            'generate': false,
          });
      expect(j['ok'], true);
      expect(j['generated'], false);
      expect(j['upstream_called'], false);
      expect(j['next_speaker'], isNotNull);
      expect(j['reason'], contains('generate:false'));
      expect(upstreamBodies, isEmpty);
      expect(j['note'], contains('轮转'));
    });

    test('B3 未注入 LlmService → 如实仅调度，不伪造发言', () async {
      final s = seedStore();
      final router = routerFor(s, withLlm: false);
      await createRoom(router);
      final j = await call(router, 'POST', '/api/group/rooms/r1/turn',
          <String, dynamic>{'last_text': '开始'});
      expect(j['generated'], false);
      expect(j['upstream_called'], false);
      expect(j['reason'], contains('未注入'));
      // 旧字段全部保留
      expect(j['version'], agnSoftwareVersion);
      expect(j['policy'], 'roundRobin');
      expect(j['mentions'], isA<List>());
    });

    test('B4 上游无可用模型 → generated:false 且如实给出原因', () async {
      final s = seedStore(withModels: false);
      final router = routerFor(s);
      await createRoom(router);
      final j = await call(router, 'POST', '/api/group/rooms/r1/turn',
          <String, dynamic>{'last_text': '@Alice 说点什么'});
      expect(j['ok'], true);
      expect(j['next_speaker'], 'm0');
      expect(j['generated'], false);
      expect(j['reason'], contains('未返回可用文本'));
      expect(j['generated_text'], isNull);
    });

    test('B5 生成后独立 history 按成员隔离，其它成员不串', () async {
      final s = seedStore();
      final router = routerFor(s);
      await createRoom(router);
      await call(router, 'POST', '/api/group/rooms/r1/turn',
          <String, dynamic>{'last_text': '@研究员 第一轮'});
      await call(router, 'POST', '/api/group/rooms/r1/message',
          <String, dynamic>{
            'role': 'user',
            'member_id': 'm0',
            'content': 'Alice 的插话',
          });
      final j = await call(router, 'POST', '/api/group/rooms/r1/turn',
          <String, dynamic>{'last_text': '@研究员 第二轮'});
      expect(j['generated'], true);
      final hist = j['independent_history'] as List;
      expect(hist.length, 2, reason: '只含 m1 的两条生成发言');
      for (final h in hist) {
        expect((h as Map)['member_id'], 'm1');
      }
      // 第二轮上游消息里含第一轮历史，不含 Alice 的插话
      final msgs = upstreamBodies.last['messages'] as List;
      final all = msgs.map((m) => (m as Map)['content'].toString()).join('\n');
      expect(all, contains('GROUP_REPLY_FROM_UPSTREAM'));
      expect(all, isNot(contains('Alice 的插话')));
    });
  });
}

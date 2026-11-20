// v1.4.34 · 审计 2026-11-20 v2 报告（AGN-Studios-三方功能对比与缺漏审计报告-v2.md）
// 第十二批（P1 三项）：L2 会话分叉 + L5 建议追问 + N2 世界书注入位置 5 档。
//
// 验证（自包含，本地真实文件/store 操作 + 本地 HTTP mock 上游，不依赖外网）：
//   L2) POST /conversations/<id>/fork：从指定消息截断前缀 fork 新会话、
//       原会话不动、幂等性（id 冲突概率为 0——ts 唯一）+ 404/400 边界；
//   N2) 世界书 5 档注入：system_before 插 parts 头、system_after 带旧版标题头
//       （零回归）、chat_top/chat_bottom/at_depth 在 chat 序列注入、
//       未声明 position 的条目 → system_after（历史行为零回归）；
//   L5) suggestions 开关关闭（默认）→ 严格 no-op，无 suggestions 事件；
//       开启 → 回复完成后触发一次 suggestions 事件（本地 mock 上游）。
library;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api.dart' show Api;
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  late LlmService llm;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v1434-batch12-');
    store = Store(tmp.path)..seed();
    llm = LlmService(store);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  // ---------- L2 会话分叉 ----------
  group('L2: 会话分叉 REST', () {
    late shelf_router.Router router;
    setUp(() {
      // 复用 api.dart 全量路由（含 fork）：直接实例化 Api 而非复制实现。
      router = Api(store).router;
    });
    test('fork 截断前缀 + 原会话不动 + 标题后缀', () async {
      final conv = store.createConversation('');
      (store.convById(conv['id'] as String)!['messages'] as List).add({'id': 'm-test-msg1-user', 'role': 'user', 'content': 'msg1', 'timestamp': DateTime.now().toIso8601String()});
      (store.convById(conv['id'] as String)!['messages'] as List).add({'id': 'm-test-msg2-assistant', 'role': 'assistant', 'content': 'msg2', 'timestamp': DateTime.now().toIso8601String()});
      (store.convById(conv['id'] as String)!['messages'] as List).add({'id': 'm-test-msg3-user', 'role': 'user', 'content': 'msg3', 'timestamp': DateTime.now().toIso8601String()});
      final msgs = (store.convById(conv['id'] as String)!['messages'] as List)
          .cast<Map<String, dynamic>>();
      final target = msgs[1]['id'] as String;
      final req = shelf.Request(
        'POST',
        Uri.parse('http://localhost:11828/conversations/${conv['id']}/fork'),
        body: jsonEncode({'up_to_msg_id': target}),
        headers: {'content-type': 'application/json'},
      );
      final res = await router(req);
      expect(res.statusCode, 200);
      final body = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(body['ok'], isTrue);
      final forkedId = body['forked_id'] as String;
      expect(forkedId, isNot(conv['id']));
      expect(body['kept_messages'], 2);
      expect(body['title'].toString().contains('（分叉）'), isTrue);
      final forked = store.convById(forkedId);
      expect(forked, isNotNull);
      expect((forked!['messages'] as List).length, 2);
      expect(((forked['messages'] as List).last as Map)['content'], 'msg2');
      // 原会话不动
      expect((conv['messages'] as List).length, 3);
      // 分叉会话不带 branch_snapshots 顶层残留
      expect(forked.containsKey('branch_snapshots'), isFalse);
    });
    test('fork 边界：404 会话 / 400 缺参 / 404 消息不存在', () async {
      final conv = store.createConversation('');
      (store.convById(conv['id'] as String)!['messages'] as List).add({'id': 'm-test-hello-user', 'role': 'user', 'content': 'hello', 'timestamp': DateTime.now().toIso8601String()});
      // 404 会话不存在
      final r1 = await router(shelf.Request(
          'POST', Uri.parse('http://localhost:11828/conversations/nope/fork'),
          body: jsonEncode({'up_to_msg_id': 'x'})));
      expect(r1.statusCode, 404);
      // 400 缺 up_to_msg_id
      final r2 = await router(shelf.Request(
          'POST', Uri.parse('http://localhost:11828/conversations/${conv['id']}/fork'),
          body: jsonEncode({})));
      expect(r2.statusCode, 400);
      // 404 消息不存在
      final r3 = await router(shelf.Request(
          'POST', Uri.parse('http://localhost:11828/conversations/${conv['id']}/fork'),
          body: jsonEncode({'up_to_msg_id': 'no-such-msg'})));
      expect(r3.statusCode, 404);
    });
  });

  // ---------- N2 世界书注入位置 5 档 ----------
  group('N2: 世界书 5 档注入', () {
    // 构造带 character_book 的 persona（模拟前端保存的角色卡结构）。
    Map<String, dynamic> personaWithBook(List<Map<String, dynamic>> entries) => {
          'name': 'Test',
          'character_book': {'entries': entries},
        };
    test('system_before 插 system 头 + system_after 带旧版标题头', () {
      final sys = llm.buildSystem(
        persona: personaWithBook([
          {
            'keys': ['alpha'],
            'content': 'RULE_A',
          },
          {
            'keys': ['alpha'],
            'content': 'RULE_B',
            'position': 'system_before',
          },
        ]),
        userQuery: 'alpha question',
      );
      // RULE_B 走 system_before → parts 最前
      expect(sys.indexOf('RULE_B') < sys.indexOf('RULE_A'), isTrue);
      // RULE_A（未声明 position）→ system_after 档，带旧版标题头
      expect(sys.contains('【世界书 / Lorebook】'), isTrue);
      expect(sys.contains('RULE_A'), isTrue);
    });
    test('chat 三档在消息序列注入（streamChat 全链路）', () async {
      // 本地 mock 上游：记录收到的 messages
      final srv = await HttpServer.bind('127.0.0.1', 0);
      List<Map<String, dynamic>>? capturedMsgs;
      await srv.listen((HttpRequest req) async {
        final body = jsonDecode(await utf8.decoder.bind(req).join())
            as Map<String, dynamic>;
        capturedMsgs = (body['messages'] as List)
            .cast<Map<String, dynamic>>()
            .toList();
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
      store.models.add({'id': 'm1', 'prov': 'P1', 'on': true, 'ctx': 4096});
      // 关流式：本地 mock 上游返回普通 JSON（streamChat 走非流式路径）
      final general = Map<String, dynamic>.from(store.config['general'] as Map? ?? const {});
      general['stream'] = false;
      store.config['general'] = general;
      store.keys.add(<String, dynamic>{
        'kid': 'k1',
        'realKey': 'KEY_FOR_TEST',
        'prov': 'P1',
        'status': 'available',
        'req': 0,
        'ok': 0,
        'fail': 0,
        'rpm': 0,
        'tpm': 0,
        'tftt': 0,
      });
      // chat_top / chat_bottom / at_depth=0 三档
      final conv = store.createConversation('');
      (store.convById(conv['id'] as String)!['messages'] as List).add({'id': 'm-test-u1-user', 'role': 'user', 'content': 'u1', 'timestamp': DateTime.now().toIso8601String()});
      (store.convById(conv['id'] as String)!['messages'] as List).add({'id': 'm-test-a1-assistant', 'role': 'assistant', 'content': 'a1', 'timestamp': DateTime.now().toIso8601String()});
      await llm.streamChat(
        convId: conv['id'] as String,
        content: 'trigger',
        model: 'm1',
        persona: personaWithBook([
          {
            'keys': ['trigger'],
            'content': 'TOP_RULE',
            'position': 'chat_top',
          },
          {
            'keys': ['trigger'],
            'content': 'BOTTOM_RULE',
            'position': 'chat_bottom',
          },
          {
            'keys': ['trigger'],
            'content': 'DEPTH_RULE',
            'position': 'at_depth',
            'depth': 1,
            'role': 'user',
          },
        ]),
        onEvent: (_) {},
      );
      expect(capturedMsgs, isNotNull);
      final roles = capturedMsgs!.map((m) => m['content'] as String).toList();
      // chat_top 条目作为独立 system 消息注入（不拼进主 system 提示）
      final standalone = capturedMsgs!
          .where((m) => (m['content'] as String) == 'TOP_RULE')
          .toList();
      expect(standalone, isNotEmpty,
          reason: 'chat_top 条目应作为独立消息存在');
      expect(standalone.first['role'], 'system');
      // msgs 序列：[system?] + [chat_top] + [hist u1,a1] + [at_depth@1] + [user] + [chat_bottom]
      expect(roles.contains('TOP_RULE'), isTrue);
      expect(roles.contains('BOTTOM_RULE'), isTrue);
      expect(roles.contains('DEPTH_RULE'), isTrue);
      // chat_top 在第一条 user 历史之前
      final topIdx = roles.indexOf('TOP_RULE');
      final u1Idx = roles.indexOf('u1');
      expect(topIdx < u1Idx, isTrue);
      // chat_bottom 在当前输入 trigger 之后
      final bottomIdx = roles.indexOf('BOTTOM_RULE');
      final curIdx = roles.indexWhere((c) => c.contains('trigger'));
      expect(bottomIdx > curIdx, isTrue);
      // at_depth=1：末尾第 1 条消息（当前输入 trigger）之后
      final depthIdx = roles.indexOf('DEPTH_RULE');
      expect(depthIdx > curIdx, isTrue);
      // at_depth role 尊重条目配置（user）
      final depthMsg = capturedMsgs!
          .firstWhere((m) => (m['content'] as String) == 'DEPTH_RULE');
      expect(depthMsg['role'], 'user');
      // _pendingLorebookSystem 单次消费防泄漏：二次调用无残留注入
      await llm.streamChat(
        convId: conv['id'] as String,
        content: 'trigger',
        model: 'm1',
        persona: null,
        onEvent: (_) {},
      );
      final roles2 = capturedMsgs!.map((m) => m['content'] as String).toList();
      expect(roles2.contains('TOP_RULE'), isFalse, reason: '二次请求不应有残留');
    });
    test('未声明 position 的条目 → system_after（历史行为零回归）', () {
      final sys = llm.buildSystem(
        persona: personaWithBook([
          {
            'keys': ['k'],
            'content': 'LEGACY_RULE',
          }
        ]),
        userQuery: 'k question',
      );
      // 旧版行为：以【世界书】标题头注入 system 段
      expect(sys.contains('【世界书 / Lorebook】'), isTrue);
      expect(sys.contains('LEGACY_RULE'), isTrue);
      // 不进 chat 序列（buildSystem 只管 system 部分）
      expect(sys.contains('chat_top'), isFalse);
    });
  });

  // ---------- L5 建议追问 ----------
  group('L5: 建议追问', () {
    test('默认关闭 → 严格 no-op，无 suggestions 事件', () async {
      final srv = await HttpServer.bind('127.0.0.1', 0);
      await srv.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'choices': [
            {
              'message': {'role': 'assistant', 'content': 'reply'}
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
      store.models.add({'id': 'm1', 'prov': 'P1', 'on': true, 'ctx': 4096});
      // 关流式：本地 mock 上游返回普通 JSON（streamChat 走非流式路径）
      final general = Map<String, dynamic>.from(store.config['general'] as Map? ?? const {});
      general['stream'] = false;
      store.config['general'] = general;
      store.keys.add(<String, dynamic>{'kid': 'k1', 'realKey': 'KEY_FOR_TEST', 'prov': 'P1', 'status': 'available', 'req': 0, 'ok': 0, 'fail': 0, 'rpm': 0, 'tpm': 0, 'tftt': 0});

      final conv = store.createConversation('');
      final events = <Map<String, dynamic>>[];
      await llm.streamChat(
        convId: conv['id'] as String,
        content: 'hello',
        model: 'm1',
        onEvent: events.add,
      );
      expect(
          events.where((e) => e['type'] == 'suggestions'), isEmpty,
          reason: 'suggestions.enabled 未配置 → 零回归，绝不触发');
    });
    test('开启 → 回复完成后触发 suggestions 事件（3 条以内）', () async {
      final srv = await HttpServer.bind('127.0.0.1', 0);
      var callCount = 0;
      await srv.listen((HttpRequest req) async {
        // 只读取请求体（不解析——第二次调用是建议生成请求）
        await utf8.decoder.bind(req).join();
        callCount++;
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        if (callCount == 1) {
          // 主回复
          req.response.write(jsonEncode({
            'choices': [
              {
                'message': {'role': 'assistant', 'content': 'answer'}
              }
            ]
          }));
        } else {
          // 建议生成请求：返回 3 行问题
          req.response.write(jsonEncode({
            'choices': [
              {
                'message': {'role': 'assistant', 'content': '1. 问题一\n2. 问题二\n3. 问题三'}
              }
            ]
          }));
        }
        await req.response.close();
      });
      addTearDown(() => srv.close(force: true));
      store.providers.add({
        'name': 'P1',
        'base': 'http://127.0.0.1:${srv.port}/v1',
        'protocol': 'openai_chat',
      });
      store.keys.add(<String, dynamic>{'kid': 'k1', 'realKey': 'KEY_FOR_TEST', 'prov': 'P1', 'status': 'available', 'req': 0, 'ok': 0, 'fail': 0, 'rpm': 0, 'tpm': 0, 'tftt': 0});

      store.models.add({'id': 'm1', 'prov': 'P1', 'on': true, 'ctx': 4096});
      // 关流式：本地 mock 上游返回普通 JSON（streamChat 走非流式路径）
      final general = Map<String, dynamic>.from(store.config['general'] as Map? ?? const {});
      general['stream'] = false;
      store.config['general'] = general;
      final agent = Map<String, dynamic>.from(store.config['agent'] as Map? ?? const {});
      agent['suggestions'] = {'enabled': true};
      store.config['agent'] = agent;
      final conv = store.createConversation('');
      final events = <Map<String, dynamic>>[];
      await llm.streamChat(
        convId: conv['id'] as String,
        content: 'hello',
        model: 'm1',
        onEvent: events.add,
      );
      // _emitSuggestions 是 unawaited 异步 → 等待一小段时间让事件落地
      var waited = 0;
      while (!events.any((e) => e['type'] == 'suggestions') && waited < 5000) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        waited += 50;
      }
      final sug = events.where((e) => e['type'] == 'suggestions').toList();
      expect(sug, isNotEmpty, reason: '开启后必须收到 suggestions 事件');
      final items = (sug.first['items'] as List).cast<String>();
      expect(items.length, 3);
      expect(items.first, '问题一', reason: '编号应被剥掉');
      expect(items.first.length, lessThanOrEqualTo(40));
    });
  });
}

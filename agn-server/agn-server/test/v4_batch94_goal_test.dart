// v1.4.34 · v4 需求清单（第 94 批）：目标系统（dsh /goal 移植，P1）。
//
// 验证（自包含，本地真实 store + shelf Router 直调，不依赖外网）：
//  T1) 状态机纯函数：未设定查询返回空 / setGoal → active / completeGoal →
//      done / clearGoal → cleared；非法迁移（未设定直接完成/清除、done 再
//      完成、cleared 再清除）如实抛 StateError；
//  T2) setGoal 输入校验：空文本 400（ArgumentError）；trim；不 mutate 原 conv；
//  T3) goalPrompt 注入纯函数：active 注入 / done 不注入 / 无 goal 不注入 /
//      cleared 不注入；注入文本逐字断言；meta 子 map 与顶层镜像双读；
//  T4) getGoalState：cleared 遗留直出 / 非法状态归一 none；
//  R1) REST 集成（Router 直调）：POST/GET/PATCH/DELETE 全链路 + 404（会话
//      不存在）+ 400（空文本 / 非法 status）+ 409（未设定清除、未设定完成、
//      done 再完成）；
//  R2) REST 持久化 round-trip：store flush 后重载，goal_state 完整保留
//      （meta 子 map 形态）。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/goal.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v4-batch94-');
    store = Store(tmp.path)..seed();
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  // ---------- T1/T2：状态机纯函数全迁移 ----------
  group('T1: goal 状态机纯函数', () {
    test('未设定：getGoal 空 / getGoalState none', () {
      final conv = <String, dynamic>{'id': 'c1'};
      expect(getGoal(conv), isNull);
      expect(getGoalState(conv)['status'], 'none');
      expect(goalPrompt(conv), '');
    });
    test('设定→完成→清除全迁移 + 顶层/meta 双镜像', () {
      var conv = <String, dynamic>{'id': 'c1'};
      conv = setGoal(conv, '  完成目标系统第 94 批  ');
      // trim 后 active
      expect(getGoalState(conv)['status'], 'active');
      expect(getGoalState(conv)['text'], '完成目标系统第 94 批');
      // 顶层 + meta 双镜像
      expect(conv['goal_state'], isA<Map>());
      expect((conv['goal_state'] as Map)['status'], 'active');
      expect(conv.containsKey('meta'), isFalse,
          reason: '无 meta 前置时顶层直接持有，不凭空造 meta');
      // 加 meta（模拟既有 meta 会话）再迁移
      conv = Map<String, dynamic>.from(conv)
        ..['meta'] = <String, dynamic>{'favorite': true};
      conv = completeGoal(conv);
      expect(getGoalState(conv)['status'], 'done');
      expect(getGoalState(conv)['text'], '完成目标系统第 94 批',
          reason: 'done 保留 text 供前端 done 态展示');
      expect((conv['meta'] as Map)['goal_state'], isA<Map>(),
          reason: '有 meta 时镜像写入 meta.goal_state');
      conv = clearGoal(conv);
      expect(getGoalState(conv)['status'], 'cleared');
      expect(getGoalState(conv)['text'], '',
          reason: 'cleared 清空 text（无目标残留）');
      // 清除后 getGoal 归 null（cleared 非展示态）
      expect(getGoal(conv), isNull);
      expect(goalPrompt(conv), '', reason: 'cleared 不注入');
    });
    test('非法迁移如实抛 StateError', () {
      var conv = <String, dynamic>{'id': 'c1'};
      expect(() => completeGoal(conv), throwsStateError,
          reason: '未设定直接完成');
      expect(() => clearGoal(conv), throwsStateError, reason: '未设定直接清除');
      conv = setGoal(conv, '目标A');
      conv = completeGoal(conv);
      expect(() => completeGoal(conv), throwsStateError, reason: 'done 再完成');
      conv = clearGoal(conv);
      expect(() => clearGoal(conv), throwsStateError, reason: 'cleared 再清除');
    });
    test('setGoal 不 mutate 原 conv（纯函数）', () {
      final conv = <String, dynamic>{'id': 'c1'};
      final next = setGoal(conv, '目标B');
      expect(conv.containsKey('goal_state'), isFalse,
          reason: '原 Map 未被修改');
      expect(next['goal_state'], isA<Map>());
      expect(next['id'], 'c1');
    });
    test('setGoal 空文本 400（ArgumentError）', () {
      final conv = <String, dynamic>{'id': 'c1'};
      expect(() => setGoal(conv, ''), throwsArgumentError);
      expect(() => setGoal(conv, '   '), throwsArgumentError,
          reason: '纯空白 trim 后也拒绝');
    });
  });

  // ---------- T3：goalPrompt 注入纯函数 ----------
  group('T3: goalPrompt system prompt 注入', () {
    test('active 态注入（文案逐字断言）', () {
      var conv = <String, dynamic>{'id': 'c1'};
      conv = setGoal(conv, '写完目标系统');
      expect(
        goalPrompt(conv),
        '【当前会话目标】写完目标系统（请围绕该目标推进工作，完成各步骤后向目标收敛）',
      );
    });
    test('done / cleared / 无 goal 均不注入', () {
      var conv = <String, dynamic>{'id': 'c1'};
      expect(goalPrompt(conv), '');
      conv = setGoal(conv, '目标C');
      conv = completeGoal(conv);
      expect(goalPrompt(conv), '', reason: 'done 不注入');
      conv = clearGoal(conv);
      expect(goalPrompt(conv), '', reason: 'cleared 不注入');
    });
    test('meta 子 map 双读（云同步/旧数据只有 meta.goal_state）', () {
      final conv = <String, dynamic>{
        'id': 'c1',
        'meta': {
          'goal_state': {'status': 'active', 'text': '来自 meta', 'updated_at': ''}
        }
      };
      expect(goalPrompt(conv), contains('来自 meta'));
      expect(getGoal(conv)?['text'], '来自 meta');
    });
  });

  // ---------- T4：getGoalState 归一化 ----------
  group('T4: getGoalState 边界归一', () {
    test('非法 status → none', () {
      final conv = <String, dynamic>{
        'goal_state': {'status': 'weird', 'text': 'x'}
      };
      expect(getGoalState(conv)['status'], 'none');
    });
    test('active 但空 text → none', () {
      final conv = <String, dynamic>{
        'goal_state': {'status': 'active', 'text': ''}
      };
      expect(getGoalState(conv)['status'], 'none');
    });
    test('cleared 遗留直出', () {
      final conv = <String, dynamic>{
        'goal_state': {'status': 'cleared', 'text': '', 'updated_at': 't'}
      };
      expect(getGoalState(conv)['status'], 'cleared');
    });
  });

  // ---------- R1/R2：REST 集成 ----------
  group('R: goal REST 端点（Router 直调）', () {
    late shelf_router.Router router;
    setUp(() {
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });
    Future<shelf.Response> callResp(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'},
      );
      return router(req);
    }
    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final res = await callResp(method, path, body);
      return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    }
    test('R1 POST→GET→PATCH→DELETE 全链路', () async {
      store.createConversation('demo');
      final id = (store.conversations.first['id'] ?? '').toString();
      // 未设定 GET → none
      expect((await call('GET', '/api/conversations/$id/goal'))['status'],
          'none');
      // POST 设定
      final set = await call(
          'POST', '/api/conversations/$id/goal', {'text': '目标 R1'});
      expect(set['status'], 'active');
      expect(set['text'], '目标 R1');
      // GET 查询
      expect((await call('GET', '/api/conversations/$id/goal'))['status'],
          'active');
      // PATCH 完成
      final done =
          await call('PATCH', '/api/conversations/$id/goal', {'status': 'done'});
      expect(done['status'], 'done');
      expect(done['text'], '目标 R1');
      // DELETE 清除
      final cleared = await call('DELETE', '/api/conversations/$id/goal');
      expect(cleared['status'], 'cleared');
      expect(cleared['text'], '');
      // 清除后 GET → cleared（遗留直出）
      expect(
          (await call('GET', '/api/conversations/$id/goal'))['status'],
          'cleared');
    });
    test('R1 错误码：404 / 400 / 409', () async {
      // 会话不存在 → 404
      expect((await callResp('GET', '/api/conversations/no-such/goal'))
          .statusCode, 404);
      expect((await callResp('POST', '/api/conversations/no-such/goal',
              {'text': 'x'}))
          .statusCode, 404);
      store.createConversation('demo2');
      final id = (store.conversations.first['id'] ?? '').toString();
      // 空文本 → 400
      expect(
          (await callResp('POST', '/api/conversations/$id/goal', {'text': ''}))
              .statusCode,
          400);
      // 非法 status → 400（v5 P1-10：'active' 已是合法迁移目标，用真非法值）
      expect(
          (await callResp('PATCH', '/api/conversations/$id/goal',
              {'status': 'running'}))
              .statusCode,
          400);
      // 未设定完成/清除 → 409
      expect(
          (await callResp('PATCH', '/api/conversations/$id/goal',
              {'status': 'done'}))
              .statusCode,
          409);
      expect(
          (await callResp('DELETE', '/api/conversations/$id/goal'))
              .statusCode,
          409);
      // 设定后 done 再完成 → 409
      await call('POST', '/api/conversations/$id/goal', {'text': '目标D'});
      await call('PATCH', '/api/conversations/$id/goal', {'status': 'done'});
      expect(
          (await callResp('PATCH', '/api/conversations/$id/goal',
              {'status': 'done'}))
              .statusCode,
          409);
    });
    test('R2 持久化 round-trip：flush 后重载 goal_state 保留', () async {
      store.createConversation('demo3');
      final id = (store.conversations.first['id'] ?? '').toString();
      await call('POST', '/api/conversations/$id/goal', {'text': '目标 R2'});
      store.markDirty();
      store.flush();
      // 重新加载同一 dataDir
      final s2 = Store(tmp.path)..seed();
      final conv = s2.conversations
          .firstWhere((c) => (c['id'] ?? '').toString() == id);
      final g = getGoalState(conv);
      expect(g['status'], 'active');
      expect(g['text'], '目标 R2');
    });
  });
}
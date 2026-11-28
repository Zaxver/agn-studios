// v4 审计 P0（第九十批）：防起火装置——内存 OOM 任务熔断测试（后端 Dart 侧）。
//
// F1：fireguardNotice 提示文案纯函数（含 taskId / 不含 taskId 两态）
// F2：renderFireguardNotices 多事件合并（单条/多条/全空 taskId）
// F3：FireguardQueue 消费型队列（drain 后清空、drainNotice 空队列 no-op）
// F4：fireguardKillOrder Dart 侧 killOrder 镜像（从大到小、过滤非 running）
// F5：REST /api/fireguard/report（入队 + 400 缺 taskId + 503 未注入 llm）
// F6：LlmService.fireguardQueue buildSystem 兜底注入（drainNotice 消费型）
// F7：事件注入先例链路回归（api_extras 既有端点不回归——external trigger
//     端点与 fireguard 端点共存）
library;
import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart';
import 'package:agn_server/api_extras.dart';
import 'package:agn_server/fireguard.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  Directory seedDir() {
    final dir = Directory.systemTemp.createTempSync('agn-fg90-');
    addTearDown(() => dir.deleteSync(recursive: true));
    return dir;
  }

  /// 先例模式（batch33）：Router().call + readAsString。
  Future<Map<String, dynamic>> callApi(ApiExtras api, String method,
      String path,
      {Map<String, dynamic>? body, int? expectStatus}) async {
    final router = Router();
    api.register(router);
    final resp = await router.call(shelf.Request(
      method,
      Uri.parse('http://localhost$path'),
      body: body == null ? null : jsonEncode(body),
    ));
    if (expectStatus != null) {
      expect(resp.statusCode, expectStatus);
    }
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }
  group('F1 fireguardNotice 提示文案（含/不含 taskId 两态）', () {
    test('含 taskId：文案点名任务号 + 调整策略引导', () {
      final s = fireguardNotice(
          FireguardEvent(taskId: 'bsh-1001', reason: 'memory'));
      expect(s.contains('bsh-1001'), isTrue, reason: 'taskId 必须出现');
      expect(s.contains('内存耗尽'), isTrue);
      expect(s.contains('已被终止'), isTrue);
      expect(s.contains('请调整策略'), isTrue,
          reason: '任务书口径：模型据此调整策略');
      expect(s.contains('换小批次'), isTrue);
    });
    test('不含 taskId：如实说「有后台任务」，不伪造任务号', () {
      final s = fireguardNotice(FireguardEvent(taskId: '', reason: 'memory'));
      expect(s.contains('内存耗尽'), isTrue);
      expect(s.contains('有后台任务已被系统终止'), isTrue);
      // 不出现伪造的任务号字样
      expect(s.contains('任务 bsh-'), isFalse);
      expect(s.contains('任务 null'), isFalse);
    });
  });

  group('F2 renderFireguardNotices 多事件合并', () {
    test('空列表 → 空串（严格 no-op）', () {
      expect(renderFireguardNotices(const []), '');
    });
    test('单条 → 与 fireguardNotice 一致', () {
      final evts = [FireguardEvent(taskId: 'bsh-7', reason: 'memory')];
      expect(renderFireguardNotices(evts), fireguardNotice(evts.first));
    });
    test('多条 → 合并点名（避免刷屏式多条注入）', () {
      final s = renderFireguardNotices([
        FireguardEvent(taskId: 'bsh-1', reason: 'memory'),
        FireguardEvent(taskId: 'bsh-2', reason: 'memory'),
      ]);
      expect(s.contains('bsh-1'), isTrue);
      expect(s.contains('bsh-2'), isTrue);
      expect(s.contains('、'), isTrue, reason: '多任务用顿号合并');
      expect(s.startsWith('【系统提示】'), isTrue);
    });
  });

  group('F3 FireguardQueue 消费型队列', () {
    test('report 入队 → drain 取走全部并清空', () {
      final q = FireguardQueue();
      expect(q.length, 0);
      q.report('bsh-a');
      q.report('bsh-b', reason: 'memory');
      expect(q.length, 2);
      final out = q.drain();
      expect(out.length, 2);
      expect(out.first.taskId, 'bsh-a');
      expect(q.length, 0, reason: 'drain 后清空（消费型，注入一次不重复）');
      expect(q.drain(), isEmpty, reason: '二次 drain 为空');
    });
    test('drainNotice：空队列返回空串', () {
      final q = FireguardQueue();
      expect(q.drainNotice(), '');
    });
    test('drainNotice：有事件 → 消费后清空', () {
      final q = FireguardQueue();
      q.report('bsh-x');
      final s = q.drainNotice();
      expect(s.contains('bsh-x'), isTrue);
      expect(q.drainNotice(), '', reason: '消费型：注入一次不重复');
    });
  });

  group('F4 fireguardKillOrder Dart 镜像（从大到小）', () {
    test('按 weight 从大到小排序', () {
      final ordered = fireguardKillOrder([
        {'id': 's1', 'running': true, 'weight': 100},
        {'id': 's2', 'running': true, 'weight': 900},
        {'id': 's3', 'running': true, 'weight': 300},
      ]);
      expect(ordered.map((t) => t['id']).toList(), ['s2', 's3', 's1'],
          reason: '先杀最大（Kotlin MemoryFireguard.killOrder 同口径）');
    });
    test('非 running 任务被过滤（已结束的不杀）', () {
      final ordered = fireguardKillOrder([
        {'id': 'dead', 'running': false, 'weight': 9999},
        {'id': 'alive', 'running': true, 'weight': 1},
      ]);
      expect(ordered.length, 1);
      expect(ordered.first['id'], 'alive');
    });
    test('weight 缺失按 0 兜底（不抛异常）', () {
      final ordered = fireguardKillOrder([
        {'id': 'noWeight', 'running': true},
        {'id': 'zero', 'running': true, 'weight': 0},
      ]);
      expect(ordered.length, 2);
    });
  });

  group('F5 REST /api/fireguard/report', () {
    test('入队成功（llm 注入时 queued=1）', () async {
      final dir = seedDir();
      final llm = LlmService(Store(dir.path)..seed());
      final api = ApiExtras(Store(dir.path), llm: llm);
      final j = await callApi(api, 'POST', '/api/fireguard/report',
          body: {'taskId': 'bsh-42'}, expectStatus: 200);
      expect(j['ok'], isTrue);
      expect(j['queued'], 1);
      expect(llm.fireguardQueue.length, 1);
    });

    test('taskId 缺失 → 如实 400（不伪造事件）', () async {
      final dir = seedDir();
      final llm = LlmService(Store(dir.path)..seed());
      final api = ApiExtras(Store(dir.path), llm: llm);
      final j = await callApi(api, 'POST', '/api/fireguard/report',
          body: {'reason': 'memory'}, expectStatus: 400);
      expect(j['ok'], isFalse);
      expect(llm.fireguardQueue.length, 0);
    });

    test('llm 未注入 → 如实 503（与 /api/chat/confirm 同语义）', () async {
      final dir = seedDir();
      final api = ApiExtras(Store(dir.path)..seed()); // 纯 store，不注入 llm
      final j = await callApi(api, 'POST', '/api/fireguard/report',
          body: {'taskId': 'bsh-1'}, expectStatus: 503);
      expect(j['ok'], isFalse);
      expect((j['error'] as String).contains('不可用'), isTrue);
    });
  });

  group('F6 buildSystem 兜底注入（消费型）', () {
    test('队列有事件 → buildSystem 注入后清空', () {
      final dir = seedDir();
      final llm = LlmService(Store(dir.path)..seed());
      llm.fireguardQueue.report('bsh-77');
      final sys = llm.buildSystem();
      expect(sys.contains('bsh-77'), isTrue,
          reason: '兜底注入：无工具轮/下一轮也能感知');
      expect(sys.contains('请调整策略'), isTrue);
      // 消费型：第二次 buildSystem 不再重复
      final sys2 = llm.buildSystem();
      expect(sys2.contains('bsh-77'), isFalse,
          reason: 'drainNotice 消费型，注入一次不重复');
    });
    test('空队列 → 历史 system 提示词逐字不变', () {
      final dir = seedDir();
      final llm = LlmService(Store(dir.path)..seed());
      final a = llm.buildSystem();
      final b = llm.buildSystem();
      expect(a, b, reason: 'fireguard 空队列严格 no-op（零回归）');
    });
  });

  group('F7 事件注入先例链路回归', () {
    test('external trigger 端点与 fireguard 端点共存不回归', () async {
      final dir = seedDir();
      final store = Store(dir.path)..seed();
      final llm = LlmService(store);
      final api = ApiExtras(store, llm: llm);
      // external trigger（既有 I1 批行为）：external source 入收件箱
      final r1 = await callApi(api, 'POST', '/api/triggers/external',
          body: {'source': 'external', 'title': 't', 'body': 'b'},
          expectStatus: 200);
      expect(r1['ok'], isTrue);
      // fireguard（本批）：入 fireguardQueue 而非收件箱（职责分离）
      final r2 = await callApi(api, 'POST', '/api/fireguard/report',
          body: {'taskId': 'bsh-9'}, expectStatus: 200);
      expect(r2['ok'], isTrue);
      expect(llm.fireguardQueue.length, 1);
      // 收件箱条目数不受 fireguard 影响（仍只有 external 一条）
      final inbox =
          (store.config['extras'] as Map)['inbox'] as List? ?? const [];
      expect(inbox.length, 1, reason: 'fireguard 不落收件箱（走专用队列）');
    });
  });
}
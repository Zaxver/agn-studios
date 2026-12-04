// v5 S-6：年度报告回归测试。
//
// 覆盖：年窗口 / 消息窗口过滤 / tokens 聚合 / 活跃按天 + 连续
// streak / 小时分桶 / 首条消息清理 / longestChat / 工具 Top N /
// creations 计数 / 契约段完整性 / REST 层接线（per_tool 落库 +
// GET /api/annual-report）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/annual_report.dart';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  // 固定时间轴（窗口求值以此为 now）。
  final now = DateTime(2026, 12, 31, 12, 0, 0);

  Map<String, dynamic> conv(String id, String title, String createdAt,
      List<Map<String, dynamic>> messages) {
    return <String, dynamic>{
      'id': id,
      'title': title,
      'createdAt': createdAt,
      'messages': messages,
    };
  }

  Map<String, dynamic> msg(String role, String content, String ts,
      {String type = '', Map<String, dynamic>? usage, int? thinkingMs}) {
    return <String, dynamic>{
      'id': 'm-$role-${ts.hashCode.abs()}',
      'role': role,
      'content': content,
      'timestamp': ts,
      'type': type,
      if (usage != null) 'usage': usage,
      if (thinkingMs != null) 'thinking_ms': thinkingMs,
    };
  }

  Map<String, dynamic> usage(String t, int p, int c,
      {String m = 'test-model'}) {
    return <String, dynamic>{'t': t, 'p': p, 'c': c, if (m.isNotEmpty) 'm': m};
  }

  List<Map<String, dynamic>> sampleConversations() => [
        conv('c1', '日常', '2026-01-02T08:00:00.000', [
          msg('user', '你好呀', '2026-01-02T08:00:00.000'),
          msg('assistant', '你好！', '2026-01-02T08:00:05.000',
              usage: {'total_tokens': 42}, thinkingMs: 1200),
          msg('user', '<attachment>file.txt</attachment>附件消息',
              '2026-01-02T08:00:10.000'),
        ]),
        conv('c2', '深夜项目', '2026-01-03T23:30:00.000', [
          msg('user', '帮我写代码', '2026-01-03T23:30:00.000'),
          msg('assistant', '好的', '2026-01-03T23:30:10.000',
              usage: {'total_tokens': 100}, thinkingMs: 800),
          msg('user', '继续', '2026-01-04T00:30:00.000'), // 跨天到 1/4
          msg('user', '再继续', '2026-01-04T01:00:00.000'), // 1/4 第二条
          msg('assistant', '摘要内容', '2026-01-04T01:00:05.000',
              type: 'summary'), // summary 消息
          msg('user', '窗口外消息', '2025-12-31T23:59:59.000'), // 窗口外
          msg('user', '窗口外消息', '2027-01-01T00:00:00.000'), // 窗口外
          msg('user', '', '2026-02-10T12:00:00.000'), // 空 content 消息
        ]),
        conv('c3', '窗口外会话', '2025-06-01T00:00:00.000', [
          msg('user', '去年消息', '2025-06-01T00:00:00.000'),
        ]),
      ];

  List<Map<String, dynamic>> sampleUsageLog() => [
        usage('2026-01-02T08:00:05.000', 100, 50),
        usage('2026-01-03T23:30:10.000', 200, 100),
        usage('2026-02-10T12:00:00.000', 10, 5, m: ''), // 无 m 键（空模型跳聚合）
        usage('2026-01-04T01:00:05.000', 30, 20, m: 'model-b'),
        usage('2025-12-31T23:59:00.000', 999, 999), // 窗口外
      ];

  Map<String, dynamic>? buildSample(
      {Map<String, dynamic> toolStats = const {}}) {
    return buildAnnualReport(
      year: 2026,
      conversations: sampleConversations(),
      usageLog: sampleUsageLog(),
      memoriesCount: 3,
      personasCount: 2,
      workflowsCount: 1,
      favoritesCount: 4,
      toolStats: toolStats,
      now: now,
    );
  }

  group('S-6 纯函数', () {
    test('T1 年窗口：年内截止 now、已过完截止次年 1/1、未开始返回 null', () {
      final w = annualReportWindowOf(2026, now);
      expect(w, isNotNull);
      expect(w!.start.year, 2026);
      expect(w.start.month, 1);
      expect(w.start.day, 1);
      expect(w.end.millisecondsSinceEpoch,
          lessThanOrEqualTo(now.millisecondsSinceEpoch));
      expect(w.end.year, 2026, reason: 'now 在年内 → end=now');

      // 年已过完 → end = 次年 1/1
      final wNext = annualReportWindowOf(2026, DateTime(2027, 6, 1));
      expect(wNext!.end, DateTime(2027, 1, 1));

      // 未开始 → null
      expect(annualReportWindowOf(2027, now), isNull);
      expect(annualReportWindowOf(2026, DateTime(2026, 1, 1)), isNull,
          reason: 'now=1/1 00:00 恰在窗口起点，isAfter 为 false → 未开始');
    });

    test('T2 窗口过滤与 messages 段（user/ai/chatsCreated/summaries）', () {
      final r = buildSample()!;
      final messages = r['messages'] as Map<String, dynamic>;
      // user：c1×2（你好呀/附件消息）+ c2×4（帮我写代码/继续/再继续/空消息）
      //（窗口外 2 条排除）
      expect(messages['user'], 6);
      // assistant：c1×1 + c2×2（普通 + summary）
      expect(messages['ai'], 3);
      expect(messages['chatsCreated'], 2,
          reason: 'c1/c2 创建于 2026，c3 是 2025');
      expect(messages['summaries'], 1);
      expect(messages['favorites'], 4);
      expect(messages['regenerations'], isNull, reason: 'AGN 无 regen 计数');
    });

    test('T3 tokens 段聚合（usageLog 窗口过滤 + byMonth + topModels）', () {
      final r = buildSample()!;
      final tokens = r['tokens'] as Map<String, dynamic>;
      // 窗口内 usage：01-02(150) + 01-03(300) + 02-10(15) + 01-04(50) = 515
      expect(tokens['total'], 515);
      expect(tokens['input'], 340);
      expect(tokens['output'], 175);
      expect(tokens['requests'], 4);
      expect((tokens['byMonth'] as List)[0], 500, reason: '1 月 150+300+50');
      expect((tokens['byMonth'] as List)[1], 15, reason: '2 月 15');
      final topModels = tokens['topModels'] as List;
      expect(topModels.length, 2,
          reason: 'test-model 450 + model-b 50（空模型跳聚合）');
      expect((topModels[0] as Map)['model'], 'test-model');
      expect((topModels[0] as Map)['tokens'], 450);
      expect((topModels[0] as Map)['requests'], 2);
      expect((topModels[1] as Map)['model'], 'model-b');
      expect(tokens['cachedInput'], isNull);
      expect((tokens['cost'] as Map)['known'], isNull);
      expect(
          (r['window'] as Map<String, dynamic>)['start']
              .toString()
              .startsWith('2026-01-01'),
          isTrue);
    });

    test('T4 activity 段（按天 messages+tokens 合并 + streak + busiestDay）', () {
      final r = buildSample()!;
      final activity = r['activity'] as Map<String, dynamic>;
      final days = activity['days'] as List;
      expect(days.length, 4, reason: '01-02/01-03/01-04/02-10 四个活跃日');
      expect((days[0] as Map)['date'], '2026-01-02');
      expect((days[0] as Map)['messages'], 2);
      expect((days[0] as Map)['tokens'], 150);
      expect((days[1] as Map)['date'], '2026-01-03');
      expect((days[1] as Map)['tokens'], 300);
      // user 消息按天：01-02 ×2、01-03 ×1、01-04 ×2、02-10 ×1
      expect((days[2] as Map)['messages'], 2, reason: '01-04 两条 user');
      expect((days[3] as Map)['date'], '2026-02-10');
      expect(activity['activeDays'], 4);
      final streak = activity['longestStreak'] as Map<String, dynamic>;
      expect(streak['days'], 3, reason: '01-02→01-04 连续三天');
      expect(streak['start'], '2026-01-02');
      expect(streak['end'], '2026-01-04');
      final busiest = activity['busiestDay'] as Map<String, dynamic>;
      expect(busiest['date'], '2026-01-02');
      expect(busiest['messages'], 2);
    });

    test('T5 hours 段（24 桶 + 深夜消息）', () {
      final r = buildSample()!;
      final hours = r['hours'] as Map<String, dynamic>;
      final byHour = hours['byHour'] as List;
      expect(byHour.length, 24);
      // 01-03 23:30 → 桶 23；01-04 00:30/01:00 → 桶 0/桶 1；
      // 01-02 08:00 ×2 → 桶 8；02-10 12:00 → 桶 12
      expect(byHour[23], 1);
      expect(byHour[0], 1);
      expect(byHour[1], 1);
      expect(byHour[8], 2);
      expect(byHour[12], 1);
      expect(hours['latestNight'], isNotNull, reason: '00:30 属深夜桶 0-4');
    });

    test('T6 firstMessage 段（首条用户消息 + 附件标记清理）', () {
      final r = buildSample()!;
      final first = r['firstMessage'] as Map<String, dynamic>;
      expect(first['text'], '你好呀');
      expect(first['chatTitle'], '日常');
      expect(first['at'].toString().startsWith('2026-01-02'), isTrue);
    });

    test('T7 longestChat 段（窗口内消息最多的会话）', () {
      final r = buildSample()!;
      final longestChat = r['longestChat'] as Map<String, dynamic>;
      expect(longestChat['title'], '深夜项目');
      expect(longestChat['messages'], 6,
          reason: 'c2 窗口内 6 条（3 user in 01 月 + 好的 + summary + 02-10 空消息）');
    });

    test('T8 tools 段（Top 5 + total）', () {
      final r = buildSample(toolStats: const <String, dynamic>{
        'read_file': 10,
        'write_file': 8,
        'terminal': 5,
        'browser': 3,
        'memory': 2,
        'search': 1,
      })!;
      final tools = r['tools'] as Map<String, dynamic>;
      expect(tools['total'], 29);
      final top = tools['top'] as List;
      expect(top.length, 5, reason: 'kAnnualReportTopTools = 5');
      expect((top[0] as Map)['name'], 'read_file');
      expect((top[0] as Map)['count'], 10);
      expect((top[4] as Map)['name'], 'memory');
      // aiWork 段顺带验证（思考时长累计）
      final aiWork = r['aiWork'] as Map<String, dynamic>;
      expect(aiWork['durationMs'], 2000, reason: '1200 + 800');
    });

    test('T9 creations 段与契约段完整性', () {
      final r = buildSample()!;
      final creations = r['creations'] as Map<String, dynamic>;
      expect(creations['memories'], 3);
      expect(creations['characterCards'], 2);
      expect(creations['workflows'], 1);
      for (final k in [
        'schemaVersion', 'year', 'generatedAt', 'window', 'install',
        'tokens', 'messages', 'activity', 'hours', 'firstMessage',
        'longestChat', 'topCharacter', 'aiWork', 'tools', 'creations',
      ]) {
        expect(r.containsKey(k), isTrue, reason: '契约段 $k 缺失');
      }
      expect(r['schemaVersion'], kAnnualReportSchemaVersion);
      expect(r['topCharacter'], isNull, reason: 'AGN personas 无使用计数');
    });
  });

  group('S-6 REST 接线', () {
    late Directory tmp;
    late Store store;
    late shelf_router.Router router;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('agn-v5-s6-');
      store = Store(tmp.path)..seed();
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });

    Future<Map<String, dynamic>> call(String method, String path) async {
      final req =
          shelf.Request(method, Uri.parse('http://localhost:11828$path'));
      final resp = await router.call(req);
      return {
        'status': resp.statusCode,
        'json': jsonDecode(await resp.readAsString()),
      };
    }

    test('I1 store.addToolUsage 按年分桶落库 + toolUsageOfYear 读取', () {
      store.addToolUsage('read_file');
      store.addToolUsage('read_file');
      store.addToolUsage('terminal', success: false);
      final year = DateTime.now().year;
      final toolCount = store.toolUsageOfYear(year);
      expect(toolCount['read_file'], 2);
      expect(toolCount['terminal'], 1, reason: '失败也计入调用次数');
      // per_tool 结构：failed 分桶另行标记
      final perTool = store.stats['per_tool'] as Map<String, dynamic>;
      expect((perTool[year.toString()] as Map)['read_file'], 2);
      expect((perTool['failed_$year'] as Map)['terminal'], 1);
      // 空读：无数据年份
      expect(store.toolUsageOfYear(1999), isEmpty);
    });

    test('I2 REST GET /api/annual-report（默认当年 + year 参数 + 400）', () async {
      // 造一条当年消息 + 工具调用
      final c = store.createConversation('年报测试');
      store.appendExchange(c['id'] as String, '你好', '你好！',
          usage: {'total_tokens': 42});
      store.addToolUsage('read_file');
      var r = await call('GET', '/api/annual-report');
      expect(r['status'], 200);
      var j = r['json'] as Map<String, dynamic>;
      expect(j['ok'], isTrue);
      final report = j['report'] as Map<String, dynamic>;
      expect(report['year'], DateTime.now().year);
      final messages = report['messages'] as Map<String, dynamic>;
      expect(messages['user'], 1);
      final tools = report['tools'] as Map<String, dynamic>;
      expect(tools['total'], 1);
      expect((tools['top'] as List).length, 1);
      // 工具计数只在当年桶：读过去年份 tools 段为空
      r = await call('GET', '/api/annual-report?year=2020');
      expect(r['status'], 200);
      j = r['json'] as Map<String, dynamic>;
      final past = j['report'] as Map<String, dynamic>;
      expect((past['messages'] as Map<String, dynamic>)['user'], 0,
          reason: '2020 无消息');
      expect((past['tools'] as Map<String, dynamic>)['total'], 0,
          reason: 'per_tool 按年分桶，2020 无数据');
      // 未来年份 400
      r = await call('GET', '/api/annual-report?year=2100');
      expect(r['status'], 400);
      // 非法参数 400
      r = await call('GET', '/api/annual-report?year=abc');
      expect(r['status'], 400);
    });
  });
}
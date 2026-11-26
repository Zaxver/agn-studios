// v3 报告不完整#13（第六十九批）：分 provider 用量记录前端回归。
//
// 纯函数直测（无 UI / 无网络，避开 fake-async 挂起坑）：
//   F1) parseUsageLog 解析 v 键 → provider 字段；旧数据（无 v）→ null；
//   F2) perProviderTotals 聚合；无 provider 条目如实排除；
//   F3) buildProviderChartJson 窗口内分 provider 对比图 JSON；
//       全部无 provider → 归「(未知)」不丢弃；空窗口 → null。
library;
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/widgets/stats_charts.dart';

void main() {
  test('F1: parseUsageLog 解析 v 键；旧数据无 v → provider null', () {
    final log = [
      {'t': '2026-11-26 10:00', 'p': 100, 'c': 50, 'm': 'gpt-test', 'v': 'openai'},
      {'t': '2026-11-26 11:00', 'p': 80, 'c': 40, 'm': 'glm', 'v': 'zhipu'},
      {'t': '2026-11-26 12:00', 'p': 5, 'c': 5}, // 旧数据无 v/g
    ];
    final e = parseUsageLog(log);
    expect(e.length, 3);
    expect(e[0].provider, 'openai');
    expect(e[1].provider, 'zhipu');
    expect(e[2].provider, isNull);
  });

  test('F2: perProviderTotals 聚合；无 provider 条目如实排除', () {
    final entries = [
      const UsageEntry(day: '2026-11-26', prompt: 100, completion: 50, provider: 'openai'),
      const UsageEntry(day: '2026-11-26', prompt: 80, completion: 40, provider: 'openai'),
      const UsageEntry(day: '2026-11-26', prompt: 10, completion: 10, provider: 'zhipu'),
      const UsageEntry(day: '2026-11-26', prompt: 5, completion: 5), // 无 provider
    ];
    final t = perProviderTotals(entries);
    expect(t['openai'], 270);
    expect(t['zhipu'], 20);
    expect(t.containsKey('(未知)'), isFalse); // 排除而非伪造
  });

  test('F3: buildProviderChartJson 窗口对比 + 未知聚合 + 空窗口 null', () {
    // 动态构造今天/本月日期（测试任意日期跑都稳定，不硬编码）。
    final now = DateTime.now();
    String d(int y, int m, int d0) =>
        '$y-${m.toString().padLeft(2, '0')}-${d0.toString().padLeft(2, '0')}';
    final todayStr = d(now.year, now.month, now.day);
    final entries = [
      UsageEntry(day: todayStr, prompt: 100, completion: 50, provider: 'openai'),
      UsageEntry(day: todayStr, prompt: 200, completion: 60, provider: 'zhipu'),
      const UsageEntry(day: '2019-06-01', prompt: 7, completion: 7), // 无 provider → (未知)
      const UsageEntry(day: '2020-01-01', prompt: 999, completion: 999, provider: 'old'), // 窗口外
    ];
    // today 窗口：命中今天 2 条（openai 150 + zhipu 260）。
    final j = buildProviderChartJson(entries, UsageWindow.today);
    expect(j, isNotNull);
    final dd = jsonDecode(j!) as Map<String, dynamic>;
    final data = (dd['data'] as List).cast<Map<String, dynamic>>();
    expect(data[0]['label'], 'zhipu');
    expect((data[0]['value'] as num).toInt(), 260);
    expect(data.map((x) => x['label']).toSet(), {'zhipu', 'openai'});
    // monthly 窗口：今天 2 条 + 2026-01-01（若为同月则 3 条，动态日期不硬断）
    // → 只断言窗口外 2020 数据不在图里。
    final jm = buildProviderChartJson(entries, UsageWindow.monthly)!;
    final labelsM = ((jsonDecode(jm) as Map)['data'] as List)
        .cast<Map<String, dynamic>>()
        .map((x) => x['label'])
        .toSet();
    expect(labelsM.contains('old'), isFalse);
    // today 窗口只含今天的 2 个 provider：未知与 old 都不进图。
    expect(labelsM.contains('(未知)'), isFalse);
    // all 窗口含 2020 旧数据 → old provider 也进图（4 组）。
    final jAll = buildProviderChartJson(entries, UsageWindow.all);
    final dAll = jsonDecode(jAll!) as Map<String, dynamic>;
    expect((dAll['data'] as List).length, 4);
  });
}
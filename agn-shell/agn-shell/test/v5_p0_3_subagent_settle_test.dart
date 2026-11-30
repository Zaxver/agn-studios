// v5 审计 P0-3：done 事件对账收尾回归。
// 此前断线/切会话时 tool_result 被 _evForHiddenConv 拦截，运行卡片
// 永久 spinner（done 是回合权威收口信号却只清 _pendingTools）。
//
// 验证：
//  T1) running → done 收尾（endedAtMs 落地，note 追加副文）；
//  T2) 已 done/failed 记录零改动（幂等）；
//  T3) 空列表 / 无 running → 原列表引用返回（无谓 allocations 零）；
//  T4) note 空串 → output 保持原值；
//  T5) main_screen 两个 done 分支均接线（源码级）。
library;

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/subagent_strip.dart';

void main() {
  SubAgentRun run(String id, {SubAgentRunStatus s = SubAgentRunStatus.running,
      String output = ''}) =>
      SubAgentRun(
        id: id,
        agentId: 'a1',
        task: 'do $id',
        status: s,
        startedAtMs: 1000,
        output: output,
      );

  test('T1: running 全部收尾 done + note 追加', () {
    final runs = [run('c1'), run('c2')];
    final out = settleRunningByDone(runs, nowMs: 2000, note: '回合已结束');
    expect(out.length, 2);
    for (final r in out) {
      expect(r.status, SubAgentRunStatus.done);
      expect(r.endedAtMs, 2000);
      expect(r.output.contains('回合已结束'), isTrue);
    }
  });

  test('T2: 已收尾记录幂等零改动', () {
    final runs = [
      run('c1', s: SubAgentRunStatus.done, output: 'ok'),
      run('c2', s: SubAgentRunStatus.failed, output: '错误：x'),
      run('c3'),
    ];
    final out = settleRunningByDone(runs, nowMs: 2000);
    expect(out[0].status, SubAgentRunStatus.done);
    expect(out[0].output, 'ok', reason: '已 done 的 output 不得被改');
    expect(out[1].status, SubAgentRunStatus.failed);
    expect(out[2].status, SubAgentRunStatus.done, reason: '仅 running 被收尾');
  });

  test('T3: 空列表与无 running → 原引用（零分配）', () {
    const empty = <SubAgentRun>[];
    expect(settleRunningByDone(empty, nowMs: 1), same(empty));
    final allDone = [run('c1', s: SubAgentRunStatus.done)];
    expect(settleRunningByDone(allDone, nowMs: 1), same(allDone));
  });

  test('T4: note 空串 output 保持原值', () {
    final runs = [run('c1', output: 'partial')];
    final out = settleRunningByDone(runs, nowMs: 2000);
    expect(out[0].output, 'partial');
    expect(out[0].status, SubAgentRunStatus.done);
  });

  test('T5: main_screen done 两分支接线（源码级）', () {
    final src = File('lib/screens/main_screen.dart').readAsStringSync();
    expect(src.contains('settleRunningByDone(_subAgentRuns'), isTrue,
        reason: 'done 分支必须对账收尾 running 子代理卡片');
    // 两处调用（隐藏会话分支 + 正常分支）。
    expect('settleRunningByDone(_subAgentRuns'.allMatches(src).length, 2);
    // 词条「回合已结束」已存在可复用（不新增 l10n）。
  });
}
// v5 子代理 + Patch 域批（前端）测试。
//
// 覆盖：
//  P1-1) delegate_parallel N 卡展开（callId#i）+ 单条 tool_result 统一收尾
//        （「[i] …」逐项解析 / 无逐项时整体同标）；单委派零回归；
//  P2-2) 条区保留窗逻辑（纯函数层：保留判定）；
//  P2-29) isResumingPatch 放宽（failed 断点也续跑）；
//  P0-2) hiddenInDrawer：group='子代理' 子会话从抽屉平铺隐藏；
//        Conversation.parent/subAgentMeta 解析 + isSubAgentConv；
//  P1-15) PatchRunScreen 事件驱动进度（onPollEvents 逐事件推进双进度条，
//        替代整体等待跳 100%）。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/models/agn_models.dart';
import 'package:agn_app/screens/patch_run_screen.dart';
import 'package:agn_app/services/conv_meta_ui.dart';
import 'package:agn_app/services/subagent_strip.dart';
import 'package:agn_app/services/patch_ui.dart';

void main() {
  group('P1-1: subAgentRunsFromToolCall / settleSubAgentRuns', () {
    test('T1: parallel tasks 数组 → N 卡（id=callId#i）', () {
      final runs = subAgentRunsFromToolCall(
        'call_p',
        'delegate_parallel',
        {
          'tasks': [
            {'agent_id': 'researcher', 'task': '查资料'},
            {'agent_id': 'writer', 'task': '写摘要'},
            {'agent_id': 'writer', 'task': '校对'},
          ],
        },
        nowMs: 1000,
      );
      expect(runs.length, 3);
      expect(runs[0].id, 'call_p#0');
      expect(runs[0].agentId, 'researcher');
      expect(runs[1].id, 'call_p#1');
      expect(runs[2].id, 'call_p#2');
      expect(runs.every((r) => r.status == SubAgentRunStatus.running), isTrue);
    });

    test('T2: parallel 空任务/非 Map 输入 → 空列表（不伪造空卡）', () {
      expect(
          subAgentRunsFromToolCall('c', 'delegate_parallel', {'tasks': []},
              nowMs: 1),
          isEmpty);
      expect(
          subAgentRunsFromToolCall('c', 'delegate_parallel', null, nowMs: 1),
          isEmpty);
      expect(
          subAgentRunsFromToolCall('c', 'other_tool', {'task': 'x'},
              nowMs: 1),
          isEmpty);
    });

    test('T3: 单委派 → 1 卡（id=callId，旧语义兼容）', () {
      final runs = subAgentRunsFromToolCall(
        'call_a',
        'delegate_agent',
        {'agent_id': 'researcher', 'task': '查一下'},
        nowMs: 1000,
      );
      expect(runs.length, 1);
      expect(runs.first.id, 'call_a');
      expect(runs.first.agentId, 'researcher');
      // 旧入口仍可用（首条直取）。
      final legacy = subAgentRunFromToolCall(
        'call_a',
        'delegate_agent',
        {'agent_id': 'researcher', 'task': '查一下'},
        nowMs: 1000,
      );
      expect(legacy?.id, 'call_a');
    });

    test('T4: 单条 tool_result 统一收尾 N 卡 +「[i] …」逐项分发', () {
      final runs = subAgentRunsFromToolCall(
        'call_p',
        'delegate_parallel',
        {
          'tasks': [
            {'agent_id': 'researcher', 'task': '查资料'},
            {'agent_id': 'writer', 'task': '写摘要'},
          ],
        },
        nowMs: 1000,
      );
      final settled = settleSubAgentRuns(
        runs,
        'call_p',
        success: true,
        output: '[0] researcher: 查到了 3 篇\n[1] 错误：writer 超时',
        nowMs: 2000,
      );
      expect(settled.length, 2);
      // #0 逐项 done + 输出分发。
      expect(settled[0].status, SubAgentRunStatus.done);
      expect(settled[0].output, contains('查到了 3 篇'));
      // #1 逐项失败。
      expect(settled[1].status, SubAgentRunStatus.failed);
      // 全部收尾时刻落地。
      expect(settled.every((r) => r.endedAtMs == 2000), isTrue);
    });

    test('T5: 无逐项解析时整体同标', () {
      final runs = subAgentRunsFromToolCall(
        'call_p',
        'delegate_parallel',
        {
          'tasks': [
            {'agent_id': 'a', 'task': 'x'},
            {'agent_id': 'b', 'task': 'y'},
          ],
        },
        nowMs: 1000,
      );
      final settled = settleSubAgentRuns(
        runs,
        'call_p',
        success: true,
        output: '子 Agent 完成任务（整体成功）',
        nowMs: 2000,
      );
      expect(settled.length, 2);
      expect(settled.every((r) => r.status == SubAgentRunStatus.done), isTrue);
      expect(settled.every((r) => r.output.contains('整体成功')), isTrue);
    });

    test('T6: 非子代理 callId → 空收尾（不影响他人）', () {
      final runs = subAgentRunsFromToolCall(
        'call_a',
        'delegate_agent',
        {'agent_id': 'a', 'task': 'x'},
        nowMs: 1000,
      );
      expect(
          settleSubAgentRuns(runs, 'other_call',
              success: true, output: 'ok', nowMs: 2),
          isEmpty);
    });

    test('T7: 单委派旧入口收尾零回归', () {
      final runs = subAgentRunsFromToolCall(
        'call_a',
        'delegate_agent',
        {'agent_id': 'a', 'task': 'x'},
        nowMs: 1000,
      );
      final settled = settleSubAgentRun(
        runs,
        'call_a',
        success: true,
        output: '完成',
        nowMs: 2000,
      );
      expect(settled?.status, SubAgentRunStatus.done);
      expect(settled?.output, '完成');
    });
  });

  group('P2-2: 条区保留窗（纯逻辑）', () {
    test('T1: 保留窗判定（生成中恒真；非生成中窗口内真/过期假）', () {
      final now = DateTime(2026, 1, 1, 12, 0, 0);
      // 生成中：无条件显示。
      expect(stripVisible(generating: true, holdUntil: null, now: now), isTrue);
      // 生成中且在窗口内。
      expect(
          stripVisible(
              generating: true, holdUntil: now.add(Duration(seconds: 2)), now: now),
          isTrue);
      // 生成结束，窗口内 → 仍显示。
      expect(
          stripVisible(
              generating: false, holdUntil: now.add(Duration(seconds: 1)), now: now),
          isTrue);
      // 生成结束，窗口过期 → 隐藏。
      expect(
          stripVisible(
              generating: false, holdUntil: now.subtract(Duration(seconds: 1)), now: now),
          isFalse);
      // 生成结束，无窗口 → 隐藏。
      expect(stripVisible(generating: false, holdUntil: null, now: now), isFalse);
    });
  });

  group('P2-29: isResumingPatch 放宽', () {
    test('T1: failed 断点也续跑（running/failed + step>0）', () {
      expect(isResumingPatch({'status': 'running', 'current_step': 2}), isTrue);
      expect(isResumingPatch({'status': 'failed', 'current_step': 2}), isTrue,
          reason: 'v5 P2-29：失败留断点，重启续跑从失败步续');
      // pending step=0 → 非续跑（首次执行）。
      expect(isResumingPatch({'status': 'pending', 'current_step': 0}), isFalse);
      // done/aborted/null → 不续跑。
      expect(isResumingPatch({'status': 'done', 'current_step': 5}), isFalse);
      expect(isResumingPatch({'status': 'aborted', 'current_step': 5}), isFalse);
      expect(isResumingPatch(null), isFalse);
    });
  });

  group('P0-2: 子会话隐藏 + 模型解析', () {
    test('T1: group=子代理 从抽屉隐藏', () {
      final hidden = ConvMetaUi.hiddenInDrawer({
        'id': 'sub-1',
        'group': '子代理',
      });
      expect(hidden, isTrue, reason: '子会话不平铺（树内派生展示）');
      // 普通会话不受影响。
      expect(ConvMetaUi.hiddenInDrawer({'id': 'c1', 'group': ''}), isFalse);
      expect(ConvMetaUi.hiddenInDrawer({'id': 'c2', 'group': '归档'}), isTrue);
    });

    test('T2: Conversation.fromJson 解析 parent + meta.sub_agent', () {
      final conv = Conversation.fromJson({
        'id': 'sub-123-abc',
        'title': '查资料',
        'group': '子代理',
        'parent': 'main-conv',
        'meta': {
          'sub_agent': {
            'agent_id': 'researcher',
            'depth': 0,
            'status': 'done',
            'rounds': 2,
          },
        },
        'messages': [
          {'id': 'm1', 'role': 'user', 'content': 'hi'},
        ],
      });
      expect(conv.parent, 'main-conv');
      expect(conv.isSubAgentConv, isTrue);
      expect(conv.subAgentMeta?['agent_id'], 'researcher');
      expect(conv.subAgentMeta?['status'], 'done');
      // 普通会话零回归。
      final plain = Conversation.fromJson({'id': 'c1', 'title': 't'});
      expect(plain.parent, '');
      expect(plain.subAgentMeta, isNull);
      expect(plain.isSubAgentConv, isFalse);
    });
  });

  group('P1-15: PatchRunScreen 事件驱动进度', () {
    // T1 采用纯函数断言：fire-and-forget 轮询协程持有 200ms Timer，
    // testWidgets fake-async 下 pending Timer 会挂起（已知坑，工作区规范）。
    // 进度链路拆为两层：Map → PatchRunEvent.fromMap → applyPatchEvent，
    // T2/T3 已覆盖 screen 集成面（完成横幅/无钩子旧路径）。
    test('T1: applyPatchEvent 逐事件推进总进度（无整体跳变）', () {
      final events = <Map<String, dynamic>>[
        {
          'phase': 'start',
          'step_index': 0,
          'total_steps': 3,
          'step_name': '第1步',
          'total_progress': 0.0,
        },
        {
          'phase': 'step',
          'step_index': 0,
          'total_steps': 3,
          'step_name': '第1步',
          'progress': 1.0,
          'total_progress': 1 / 3,
        },
        {
          'phase': 'step',
          'step_index': 1,
          'total_steps': 3,
          'step_name': '第2步',
          'progress': 1.0,
          'total_progress': 2 / 3,
        },
        {
          'phase': 'done',
          'step_index': 3,
          'total_steps': 3,
          'step_name': '',
          'total_progress': 1.0,
        },
      ];
      var view = const PatchProgressView();
      final snapshots = <double>[view.totalProgress];
      for (final e in events) {
        view = applyPatchEvent(view, PatchRunEvent.fromMap(e));
        snapshots.add(view.totalProgress);
      }
      // 0 → 0(start) → 1/3 → 2/3 → 1：单调递增、多级中间态（非一次跳变）。
      expect(snapshots.length, 5);
      expect(snapshots[0], 0.0);
      expect(snapshots[1], 0.0, reason: 'start 事件只标记起点，不虚报进度');
      expect(snapshots[2], closeTo(1 / 3, 1e-9));
      expect(snapshots[3], closeTo(2 / 3, 1e-9));
      expect(snapshots[4], 1.0);
      for (var i = 1; i < snapshots.length; i++) {
        expect(snapshots[i],
            greaterThanOrEqualTo(snapshots[i - 1] - 1e-9),
            reason: '总进度必须单调不减');
      }
      // 事件同时换算步级进度：done 事件步进度置 1。
      expect(view.stepProgress, 1.0);
      // rollback 事件不驱动进度（保持现值）。
      final rolled = applyPatchEvent(
          view, PatchRunEvent.fromMap({'phase': 'rollback'}));
      expect(rolled.totalProgress, 1.0);
      expect(rolled.stepProgress, 1.0);
    });

    testWidgets('T2: onRun 抛错 → 保留进度 + 提示（不谎报完成）', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: PatchRunScreen(
          state: const {},
          patchName: '包',
          patchId: 'demo',
          totalSteps: 2,
          stepNames: const ['a', 'b'],
          autoStart: true,
          onRun: () async => throw Exception('boom'),
          onFinished: () async {},
        ),
      ));
      await tester.pump();
      expect(find.text('执行出错'), findsOneWidget);
      expect(find.text('Patched'), findsNothing,
          reason: '失败不能进入完成横幅');
    });

    testWidgets('T3: 无钩子逐步推进（旧路径零回归）', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: PatchRunScreen(
          state: const {},
          patchName: '包',
          patchId: 'demo',
          totalSteps: 2,
          stepNames: const ['a', 'b'],
          autoStart: true,
          onFinished: () async {},
        ),
      ));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 400));
      // 最终进入完成横幅。
      expect(find.text('Patched'), findsOneWidget);
    });
  });
}

/// P2-2 保留窗判定纯函数（与 main_screen 条件表达式同构，可单测）。
bool stripVisible({
  required bool generating,
  required DateTime? holdUntil,
  required DateTime now,
}) {
  if (generating) return true;
  if (holdUntil == null) return false;
  return now.isBefore(holdUntil);
}
// v4 审计批（第 97 批）：子代理 UI 纯逻辑层测试。
//
// 覆盖：
// 1. 状态映射：running/done/failed → 图标语义 + 颜色语义（纯函数）
// 2. 卡片排序（按创建时间 startedAtMs）
// 3. 条区最大高度约束常量
// 4. 侧栏缩进层级计算纯函数
// 5. tool_call → SubAgentRun 提取（含 delegate_parallel tasks 数组归并）
// 6. tool_result 收尾（成功/失败/错误前缀文本）
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/services/subagent_strip.dart';

void main() {
  group('状态映射（图标语义）', () {
    test('running → spinner', () {
      expect(subAgentStatusIcon(SubAgentRunStatus.running), 'spinner');
    });
    test('done → check（✓）', () {
      expect(subAgentStatusIcon(SubAgentRunStatus.done), 'check');
    });
    test('failed → close（✗）', () {
      expect(subAgentStatusIcon(SubAgentRunStatus.failed), 'close');
    });
  });

  group('状态映射（颜色语义）', () {
    test('done → green（完成用绿）', () {
      expect(subAgentStatusColor(SubAgentRunStatus.done), 'green');
    });
    test('failed → red（失败用红）', () {
      expect(subAgentStatusColor(SubAgentRunStatus.failed), 'red');
    });
    test('running → null（运行中走主题色，调用方兜底）', () {
      expect(subAgentStatusColor(SubAgentRunStatus.running), isNull);
    });
  });

  group('卡片排序（按创建时间）', () {
    test('乱序输入 → startedAtMs 升序', () {
      final runs = <SubAgentRun>[
        SubAgentRun(
            id: 'c', agentId: 'a3', task: 't3', status: SubAgentRunStatus.running, startedAtMs: 300),
        SubAgentRun(
            id: 'a', agentId: 'a1', task: 't1', status: SubAgentRunStatus.done, startedAtMs: 100),
        SubAgentRun(
            id: 'b', agentId: 'a2', task: 't2', status: SubAgentRunStatus.failed, startedAtMs: 200),
      ];
      final sorted = sortSubAgentRuns(runs);
      expect(sorted.map((r) => r.id).toList(), ['a', 'b', 'c']);
    });
    test('同 startedAtMs → 按 id 稳定兜底（不抛异常）', () {
      final runs = <SubAgentRun>[
        SubAgentRun(
            id: 'z', agentId: '', task: 'x', status: SubAgentRunStatus.running, startedAtMs: 5),
        SubAgentRun(
            id: 'y', agentId: '', task: 'x', status: SubAgentRunStatus.running, startedAtMs: 5),
      ];
      final sorted = sortSubAgentRuns(runs);
      expect(sorted.map((r) => r.id).toList(), ['y', 'z']);
    });
    test('空列表 → 空列表', () {
      expect(sortSubAgentRuns(const <SubAgentRun>[]), isEmpty);
    });
  });

  group('条区最大高度约束常量', () {
    test('单卡高度为正', () {
      expect(kSubAgentCardH, greaterThan(0));
    });
    test('条区最大高度 ≥ 单卡高度（至少能显示一张卡）', () {
      expect(kSubAgentStripMaxH, greaterThanOrEqualTo(kSubAgentCardH));
    });
    test('条区最大高度按 ~4.5 卡设计（200 = 44×4 + 24 边距）', () {
      expect(kSubAgentStripMaxH, 200.0);
      expect(kSubAgentCardH, 44.0);
    });
  });

  group('侧栏缩进层级计算', () {
    test('depth 0 → 0（主会话不缩进）', () {
      expect(subAgentIndent(0), 0.0);
    });
    test('depth 1 → 20（子代理挂主会话下）', () {
      expect(subAgentIndent(1), 20.0);
    });
    test('深度线性（每层 20）', () {
      expect(subAgentIndent(3), 60.0);
    });
  });

  group('tool_call → SubAgentRun 提取', () {
    test('delegate_agent 提取 task/agent_id', () {
      final run = subAgentRunFromToolCall(
        'call-1',
        'delegate_agent',
        {'task': '查资料', 'agent_id': 'researcher'},
        nowMs: 1000,
      );
      expect(run, isNotNull);
      expect(run!.task, '查资料');
      expect(run.agentId, 'researcher');
      expect(run.status, SubAgentRunStatus.running);
      expect(run.startedAtMs, 1000);
      expect(run.output, '');
    });
    test('非委派工具 → null（不伪造卡片）', () {
      final run = subAgentRunFromToolCall(
        'call-2',
        'web_search',
        {'query': 'x'},
        nowMs: 1000,
      );
      expect(run, isNull);
    });
    test('delegate_agent 缺 task → null', () {
      expect(
        subAgentRunFromToolCall('call-3', 'delegate_agent', {'agent_id': 'a'},
            nowMs: 1000),
        isNull,
      );
      expect(
        subAgentRunFromToolCall('call-3b', 'delegate_agent', null, nowMs: 1000),
        isNull,
      );
    });
    test('delegate_parallel tasks 数组 → N 卡（v5 P1-1 每任务一卡）', () {
      final runs = subAgentRunsFromToolCall(
        'call-4',
        'delegate_parallel',
        {
          'tasks': [
            {'agent_id': 'r1', 'task': '检索甲'},
            {'agent_id': 'r2', 'task': '检索乙'},
            {'task': '无 id 任务'},
            {'agent_id': 'bad'}, // 无 task：跳过
          ]
        },
        nowMs: 2000,
      );
      expect(runs.length, 3, reason: '3 个有效任务 → 3 卡');
      expect(runs[0].id, 'call-4#0');
      expect(runs[0].agentId, 'r1');
      expect(runs[0].task, '检索甲');
      expect(runs[1].id, 'call-4#1');
      expect(runs[1].agentId, 'r2');
      expect(runs[2].id, 'call-4#2', reason: '索引为 tasks 原始下标');
      expect(runs[2].agentId, '');
      expect(runs[2].task, '无 id 任务');
    });
    test('delegate_parallel 全部无 task → null（旧入口零回归）', () {
      expect(
        subAgentRunFromToolCall('call-5', 'delegate_parallel', {
          'tasks': [
            {'agent_id': 'x'},
          ]
        }, nowMs: 1),
        isNull,
      );
    });
  });
  group('tool_result 收尾', () {
    test('success:true → done + 输出全文保留', () {
      final runs = <SubAgentRun>[
        SubAgentRun(
            id: 'c1', agentId: 'a', task: 't', status: SubAgentRunStatus.running, startedAtMs: 100),
      ];
      final settled = settleSubAgentRun(
        runs,
        'c1',
        success: true,
        output: '子 Agent a 完成任务（1200 ms）：\n结果文本',
        nowMs: 1300,
      );
      expect(settled, isNotNull);
      expect(settled!.status, SubAgentRunStatus.done);
      expect(settled.output, contains('完成任务'));
      expect(settled.endedAtMs, 1300);
      // 原列表不被就地改写（settleSubAgentRun 返回新记录）
      expect(runs[0].status, SubAgentRunStatus.running);
    });
    test('success:false → failed', () {
      final runs = <SubAgentRun>[
        SubAgentRun(
            id: 'c2', agentId: 'a', task: 't', status: SubAgentRunStatus.running, startedAtMs: 100),
      ];
      final settled = settleSubAgentRun(
        runs,
        'c2',
        success: false,
        output: '错误：子 Agent 委派失败：上游不可用',
        nowMs: 200,
      );
      expect(settled!.status, SubAgentRunStatus.failed);
    });
    test('success:true 但输出以「错误：」开头 → failed（后端失败约定）', () {
      final runs = <SubAgentRun>[
        SubAgentRun(
            id: 'c3', agentId: 'a', task: 't', status: SubAgentRunStatus.running, startedAtMs: 100),
      ];
      final settled = settleSubAgentRun(
        runs,
        'c3',
        success: true,
        output: '错误：并行委派失败：全部任务失败',
        nowMs: 200,
      );
      expect(settled!.status, SubAgentRunStatus.failed);
    });
    test('未知 callId → null（非子代理工具如实忽略）', () {
      final runs = <SubAgentRun>[
        SubAgentRun(
            id: 'c4', agentId: 'a', task: 't', status: SubAgentRunStatus.running, startedAtMs: 100),
      ];
      expect(
        settleSubAgentRun(runs, 'not-exist',
            success: true, output: 'x', nowMs: 200),
        isNull,
      );
    });
  });

  group('进度文本', () {
    test('未收尾：运行时长（now - startedAtMs）', () {
      final run = SubAgentRun(
          id: 'x', agentId: '', task: 't', status: SubAgentRunStatus.running, startedAtMs: 0);
      expect(subAgentProgressText(run, 500), '500 ms');
    });
    test('收尾：总用时（endedAtMs - startedAtMs）', () {
      final run = SubAgentRun(
          id: 'x',
          agentId: '',
          task: 't',
          status: SubAgentRunStatus.done,
          startedAtMs: 0,
          endedAtMs: 1500);
      expect(subAgentProgressText(run, 999999), '1.5 s');
    });
    test('时间倒挂（now < startedAtMs）→ 空串不伪造', () {
      final run = SubAgentRun(
          id: 'x', agentId: '', task: 't', status: SubAgentRunStatus.running, startedAtMs: 100);
      expect(subAgentProgressText(run, 50), '');
    });
  });

  group('角色名提取（/api/agents 注册表项）', () {
    test('name 优先', () {
      expect(subAgentDisplayName({'id': 'i1', 'name': '研究员'}), '研究员');
    });
    test('name 空回退 id', () {
      expect(subAgentDisplayName({'id': 'i2', 'name': ''}), 'i2');
      expect(subAgentDisplayName({'id': 'i3'}), 'i3');
    });
    test('全空 → 未命名', () {
      expect(subAgentDisplayName({}), '未命名');
    });
    test('name 是空白串 → 回退 id', () {
      expect(subAgentDisplayName({'id': 'i4', 'name': '  '}), 'i4');
    });
  });

  group('委派工具判定', () {
    test('delegate_agent / delegate_parallel → true', () {
      expect(isSubAgentDelegateTool('delegate_agent'), isTrue);
      expect(isSubAgentDelegateTool('delegate_parallel'), isTrue);
    });
    test('其他工具 → false', () {
      expect(isSubAgentDelegateTool('web_search'), isFalse);
      expect(isSubAgentDelegateTool(''), isFalse);
    });
  });
}
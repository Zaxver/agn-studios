// v1.4.34 审计 E2 部分（第五十二批）：DAG 并行调度 + wf_extract 抽取节点测试。
//
// E2A：未声明 depends_on -> 隐式顺序依赖（既有语义零回归）
// E2B：显式 depends_on=[] -> 同层并行（时间证据）
// E2C：depends_on=[a,b] -> 汇聚节点
// E2D：依赖环 / 未知依赖 / 重复 id -> 构造期如实报错，步骤零执行
// E2E：wf_extract 抽取节点（不调执行器 + 下游引用其 value）
// E2F：max_concurrent 分批（层内并发受控）
// E2G：结果按定义顺序返回（并行执行不乱序）
library;

import 'package:agn_server/workflow_engine.dart';
import 'package:test/test.dart';

void main() {
  test('E2A 未声明 depends_on -> 隐式顺序（零回归）', () async {
    final def = WorkflowDef.fromJson(<String, dynamic>{
      'id': 'wf-e2a',
      'name': '顺序兼容',
      'steps': <Map<String, dynamic>>[
        <String, dynamic>{'id': 'a', 'tool': 'echo', 'args': {'v': '1'}},
        <String, dynamic>{'id': 'b', 'tool': 'echo', 'args': {'v': '2'}},
        <String, dynamic>{'id': 'c', 'tool': 'echo', 'args': {'v': '3'}},
      ],
    });
    final order = <String>[];
    final run = await runWorkflow(def, (tool, args) async {
      order.add(args['v'].toString());
      return <String, dynamic>{'success': true, 'output': args['v']};
    });
    expect(run.ok, isTrue);
    expect(order, ['1', '2', '3'], reason: '未声明依赖必须保持顺序执行');
    expect(run.steps.map((s) => s.stepId).toList(), ['a', 'b', 'c']);
  });

  test('E2B 显式 depends_on=[] -> 同层并行（时间证据）', () async {
    final def = WorkflowDef.fromJson(<String, dynamic>{
      'id': 'wf-e2b',
      'name': '并行测试',
      'steps': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'p1',
          'tool': 'sleep',
          'depends_on': <String>[],
          'args': {'ms': 200},
        },
        <String, dynamic>{
          'id': 'p2',
          'tool': 'sleep',
          'depends_on': <String>[],
          'args': {'ms': 200},
        },
        <String, dynamic>{
          'id': 'p3',
          'tool': 'sleep',
          'depends_on': <String>[],
          'args': {'ms': 200},
        },
      ],
    });
    final run = await runWorkflow(def, (tool, args) async {
      await Future<void>.delayed(
          Duration(milliseconds: (args['ms'] as num).toInt()));
      return <String, dynamic>{'success': true, 'output': 'done'};
    });
    expect(run.ok, isTrue);
    expect(run.totalMs < 600, isTrue,
        reason: '并行层 3x200ms 应远小于 600ms 串行');
  });

  test('E2C depends_on=[a,b] -> 汇聚节点', () async {
    final def = WorkflowDef.fromJson(<String, dynamic>{
      'id': 'wf-e2c',
      'name': '汇聚测试',
      'steps': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'a',
          'tool': 'echo',
          'depends_on': <String>[],
          'args': {'v': 'A'},
        },
        <String, dynamic>{
          'id': 'b',
          'tool': 'echo',
          'depends_on': <String>[],
          'args': {'v': 'B'},
        },
        <String, dynamic>{
          'id': 'join',
          'tool': 'echo',
          'depends_on': <String>['a', 'b'],
          'args': {
            'a': r'' + r'${steps.a.output}',
            'b': r'' + r'${steps.b.output}',
          },
        },
      ],
    });
    final run = await runWorkflow(def, (tool, args) async {
      if (args.containsKey('v')) {
        return <String, dynamic>{'success': true, 'output': args['v']};
      }
      final a = (args['a'] ?? '').toString();
      final b = (args['b'] ?? '').toString();
      return <String, dynamic>{'success': true, 'output': a + b};
    });
    expect(run.ok, isTrue);
    expect(run.steps, hasLength(3));
    final join = run.steps.firstWhere((s) => s.stepId == 'join');
    expect(join.result['output'], 'AB',
        reason: '汇聚节点应看到两个并行前序的输出');
  });

  test('E2D 环 / 未知依赖 / 重复 id -> 构造期如实报错', () async {
    final cycle = WorkflowDef.fromJson(<String, dynamic>{
      'id': 'wf-cycle',
      'name': '环',
      'steps': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'x',
          'tool': 'echo',
          'depends_on': <String>['y'],
        },
        <String, dynamic>{
          'id': 'y',
          'tool': 'echo',
          'depends_on': <String>['x'],
        },
      ],
    });
    var executed = false;
    final r1 = await runWorkflow(cycle, (tool, args) async {
      executed = true;
      return <String, dynamic>{'success': true};
    });
    expect(r1.ok, isFalse);
    expect(executed, isFalse, reason: '环必须零执行');
    expect(r1.steps[0].error, contains('依赖环'));

    final unknown = WorkflowDef.fromJson(<String, dynamic>{
      'id': 'wf-unknown',
      'name': '未知',
      'steps': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'x',
          'tool': 'echo',
          'depends_on': <String>['ghost'],
        },
      ],
    });
    final r2 = await runWorkflow(unknown, (tool, args) async {
      return <String, dynamic>{'success': true};
    });
    expect(r2.ok, isFalse);
    expect(r2.steps[0].error, contains('未知依赖'));

    final dup = WorkflowDef.fromJson(<String, dynamic>{
      'id': 'wf-dup',
      'name': '重复',
      'steps': <Map<String, dynamic>>[
        <String, dynamic>{'id': 'x', 'tool': 'echo'},
        <String, dynamic>{'id': 'x', 'tool': 'echo'},
      ],
    });
    final r3 = await runWorkflow(dup, (tool, args) async {
      return <String, dynamic>{'success': true};
    });
    expect(r3.ok, isFalse);
    expect(r3.steps[0].error, contains('重复'));
  });

  test('E2E wf_extract 抽取节点（不调执行器 + 下游引用）', () async {
    final def = WorkflowDef.fromJson(<String, dynamic>{
      'id': 'wf-e2e',
      'name': '抽取测试',
      'steps': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'src',
          'tool': 'query',
          'depends_on': <String>[],
          'args': {},
        },
        <String, dynamic>{
          'id': 'ext',
          'tool': 'wf_extract',
          'depends_on': <String>['src'],
          'args': {'from': 'src', 'field': 'count'},
        },
        <String, dynamic>{
          'id': 'use',
          'tool': 'echo',
          'depends_on': <String>['ext'],
          'args': {'msg': r'' + r'${steps.ext.result.value}'},
        },
      ],
    });
    var executorCalls = 0;
    final run = await runWorkflow(def, (tool, args) async {
      executorCalls++;
      if (tool == 'query') {
        return <String, dynamic>{'success': true, 'count': '42'};
      }
      return <String, dynamic>{'success': true, 'output': args['msg']};
    });
    expect(run.ok, isTrue);
    expect(executorCalls, 2,
        reason: 'wf_extract 不调执行器（只 query + echo 两步真调）');
    final ext = run.steps.firstWhere((s) => s.stepId == 'ext');
    expect(ext.result['value'], '42');
    expect(ext.result['output'], '42');
    final use = run.steps.firstWhere((s) => s.stepId == 'use');
    expect(use.result['output'], '42', reason: '下游应引用抽取值');
  });

  test('E2F max_concurrent 分批（层内并发受控）', () async {
    final def = WorkflowDef.fromJson(<String, dynamic>{
      'id': 'wf-e2f',
      'name': '限流测试',
      'max_concurrent': 1,
      'steps': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'c1',
          'tool': 'sleep',
          'depends_on': <String>[],
          'args': {'ms': 100},
        },
        <String, dynamic>{
          'id': 'c2',
          'tool': 'sleep',
          'depends_on': <String>[],
          'args': {'ms': 100},
        },
        <String, dynamic>{
          'id': 'c3',
          'tool': 'sleep',
          'depends_on': <String>[],
          'args': {'ms': 100},
        },
      ],
    });
    var running = 0;
    var peak = 0;
    final run = await runWorkflow(def, (tool, args) async {
      running++;
      peak = peak > running ? peak : running;
      await Future<void>.delayed(
          Duration(milliseconds: (args['ms'] as num).toInt()));
      running--;
      return <String, dynamic>{'success': true};
    });
    expect(run.ok, isTrue);
    expect(peak, 1, reason: 'max_concurrent=1 时层内必须串行（峰值并发 1）');
  });

  test('E2G 结果按定义顺序返回（并行执行不乱序）', () async {
    final def = WorkflowDef.fromJson(<String, dynamic>{
      'id': 'wf-e2g',
      'name': '顺序稳定',
      'steps': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'slow',
          'tool': 'sleep',
          'depends_on': <String>[],
          'args': {'ms': 150},
        },
        <String, dynamic>{
          'id': 'fast',
          'tool': 'sleep',
          'depends_on': <String>[],
          'args': {'ms': 20},
        },
      ],
    });
    final run = await runWorkflow(def, (tool, args) async {
      await Future<void>.delayed(
          Duration(milliseconds: (args['ms'] as num).toInt()));
      return <String, dynamic>{'success': true};
    });
    expect(run.steps.map((s) => s.stepId).toList(), ['slow', 'fast'],
        reason: '结果列表必须按定义顺序（slow 先定义但后完成）');
  });
}

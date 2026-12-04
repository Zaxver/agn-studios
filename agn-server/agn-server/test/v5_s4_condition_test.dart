// v5 S-4：条件表达式求值器回归测试。
//
// 覆盖：字面量/标识符/字符串转义/数组/in/一元!/二元组合/优先级/括号/
// 异常宽松失败/空表达式恒 true，以及 workflow when 门控接线（表达式级）。
library;

import 'package:test/test.dart';
import 'package:agn_server/condition_evaluator.dart';
import 'package:agn_server/workflow_engine.dart';

void main() {
  const caps = <String, Object?>{
    'platform.name': 'android',
    'platform.android': true,
    'platform.windows': false,
    'android.permission_level': 'root',
    'android.shizuku_available': true,
    'count': 3,
  };

  group('S-4 求值器纯函数', () {
    test('T1: 标识符 + == 比较（bool/字符串/数字）', () {
      expect(evaluateCondition('platform.android', caps), isTrue);
      expect(evaluateCondition('platform.windows', caps), isFalse);
      expect(
          evaluateCondition("platform.name == 'android'", caps), isTrue);
      expect(evaluateCondition("platform.name == 'windows'", caps), isFalse);
      expect(evaluateCondition('count == 3', caps), isTrue);
      expect(evaluateCondition('count == 4', caps), isFalse);
      expect(evaluateCondition('count > 2', caps), isTrue);
      expect(evaluateCondition('count >= 3', caps), isTrue);
      expect(evaluateCondition('count < 3', caps), isFalse);
      expect(evaluateCondition('count <= 3', caps), isTrue);
    });

    test('T2: && / || / ! 组合 + 优先级 + 括号', () {
      expect(evaluateCondition('platform.android && platform.windows', caps),
          isFalse);
      expect(
          evaluateCondition('platform.android || platform.windows', caps),
          isTrue);
      expect(evaluateCondition('!platform.windows', caps), isTrue);
      expect(evaluateCondition('!platform.android', caps), isFalse);
      // && 优先于 ||：a || b && c = a || (b && c)
      expect(
          evaluateCondition(
              'platform.windows || platform.android && count == 3', caps),
          isTrue);
      // 括号改变分组
      expect(
          evaluateCondition(
              '(platform.windows || platform.android) && count == 4', caps),
          isFalse);
    });

    test('T3: in 数组 + 数组字面量 + 空数组', () {
      expect(
          evaluateCondition("platform.name in ['android', 'ios']", caps),
          isTrue);
      expect(
          evaluateCondition("platform.name in ['windows', 'ios']", caps),
          isFalse);
      expect(evaluateCondition("count in [1, 2, 3]", caps), isTrue);
      expect(evaluateCondition("count in []", caps), isFalse);
      // in 右侧非数组 → false（宽松）
      expect(evaluateCondition("count in 3", caps), isFalse);
    });

    test('T4: null 字面量 + 缺名标识符 → Null', () {
      expect(evaluateCondition('missing_key == null', caps), isTrue);
      expect(evaluateCondition('missing_key != null', caps), isFalse);
      expect(evaluateCondition('missing_key', caps), isFalse, // Null 为假
          reason: '缺名标识符求值为 Null，isTruthy=false');
    });

    test('T5: 字符串转义（\\n \\t 引号）+ 未闭合宽松失败', () {
      // \n 转义：'a\nb' == 'a<换行>b'
      expect(evaluateCondition("r'a\\nb'", caps), isFalse, reason: '非空字符串为真');
      expect(evaluateCondition("'a\\nb' == 'a\nb'", caps), isTrue);
      expect(evaluateCondition("'a\\tb' == 'a\tb'", caps), isTrue);
      expect(evaluateCondition("'it\\'s' == 'it\\'s'", caps), isTrue);
      // 未闭合字符串 → 异常 → false
      expect(evaluateCondition("'unclosed", caps), isFalse);
      expect(evaluateCondition('"unclosed', caps), isFalse);
    });

    test('T6: 异常宽松失败（非法字符/语法错/不支持的类型比较）', () {
      expect(evaluateCondition('1 @ 2', caps), isFalse);
      expect(evaluateCondition('count ==', caps), isFalse);
      expect(evaluateCondition('(count == 3', caps), isFalse);
      // 注：尾部多余 ')' 与 Operit 行为一致——parseExpression 成功即真，
      // 不强制 EOF（Kotlin 版同口径）。
      expect(evaluateCondition('null > 1', caps), isFalse, // Null 比较抛错→false
          reason: 'Null compareTo 抛错，宽松失败');
      expect(evaluateCondition("'a' > 1", caps), isFalse, // Str 与 Num 比较抛错
          reason: 'Str compareTo 非 Str 抛错，宽松失败');
    });

    test('T7: 空表达式恒 true + 空白表达式恒 true', () {
      expect(evaluateCondition('', caps), isTrue);
      expect(evaluateCondition('   ', caps), isTrue);
    });

    test('T8: capabilities 快照模式（Operit buildConditionCapabilitiesSnapshot 风格）',
        () {
      const snapshot = <String, Object?>{
        'platform.name': 'android',
        'platform.android': true,
        'ui.virtual_display': false,
        'android.permission_level': 'admin',
        'android.shizuku_available': true,
      };
      expect(
          evaluateCondition(
              "platform.android && android.permission_level in ['admin', 'root']",
              snapshot),
          isTrue);
      expect(
          evaluateCondition(
              'ui.virtual_display && android.shizuku_available', snapshot),
          isFalse);
    });
  });

  group('S-4 workflow when 接线', () {
    // workflow_engine 的 when 门控升级验证：表达式级 when 语法可用。
    // wf_extract 为纯逻辑抽取步（不调执行器），context 传入变量。
    WorkflowDef defOf(String whenB) => WorkflowDef(
          id: 's4-cond',
          name: 's4 条件步',
          steps: [
            {
              'id': 'a',
              'tool': 'stub_tool',
              'args': {'x': 1},
            },
            {
              'id': 'b',
              'tool': 'stub_tool',
              'args': {'y': 2},
              if (whenB.isNotEmpty) 'when': whenB,
            },
          ],
        );
    Future<WorkflowRunResult> run(WorkflowDef def) => runWorkflow(
          def,
          (name, args) async => <String, dynamic>{
                'success': true,
                'output': 'stub',
              },
          context: <String, dynamic>{'x': '1', 'y': '2'},
        );
    test('I1: when 表达式为真 → 执行（done/success）', () async {
      final r = await run(defOf('steps.a.success == true'));
      final b = r.steps.firstWhere((s) => s.stepId == 'b');
      expect(b.result['skipped'], isNot(true),
          reason: 'when=steps.a.success==true 为真 → b 应执行（非 skipped）');
      expect(b.success, isTrue);
    });

    test('I2: when 表达式为假 → 跳过（记 skipped）', () async {
      final r = await run(defOf('steps.a.success == false'));
      final b = r.steps.firstWhere((s) => s.stepId == 'b');
      expect(b.result['skipped'], isTrue);
      expect(b.success, isTrue, reason: 'skipped 不算失败（既有语义）');
    });

    test('I3: 表达式级 when（&&/!/in/数字比较新语法）', () async {
      // && 组合：a 成功 且 context 值在数组里 → 执行
      final r1 = await run(defOf("steps.a.success == true && 'y' in ['y', 'z']"));
      expect(r1.steps.firstWhere((s) => s.stepId == 'b').result['skipped'],
          isNot(true));
      // ! 非：a 成功取反 → 跳过
      final r2 = await run(defOf('!steps.a.success'));
      expect(r2.steps.firstWhere((s) => s.stepId == 'b').result['skipped'],
          isTrue);
      // 旧语法回归（无 when → 无条件执行）
      final r3 = await run(defOf(''));
      expect(r3.steps.firstWhere((s) => s.stepId == 'b').result['skipped'],
          isNot(true));
    });
  });
}
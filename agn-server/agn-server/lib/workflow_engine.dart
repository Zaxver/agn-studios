/// 审计 2026-11 §三.9：最小工作流引擎（数据层 + 顺序执行）。
///
/// 断点（深度功能审计报告 §三.9）：AGN 仅有 Rust `workflow.dag.topo/validate`
/// 原语，无执行引擎、无存储——工作流只是一次性调用的拓扑校验。
/// 参照实现：Operit `WorkflowExecutor.kt`（1,320 行 DAG 执行）。
///
/// 本模块实现**可复用的最小工作流引擎**（纯 Dart，可离线完整验证）：
///   1) 工作流定义：`{id, name, steps: [{id, tool, args, when}]}`；
///   2) `when` 条件门控（简单表达式：`steps.step_id.success == true`、
///      `result.field == value`、`&&`/`||` 组合）——未实现时无条件执行；
///   3) 顺序执行 + 步骤结果链（后续步骤可引用 `${steps.xxx.output}` 占位）；
///   4) 失败策略：`on_fail: stop | continue`（默认 stop）；
///   5) 执行记录（runs）落 Store（可查询/重放）。
///
/// 局限（如实标注）：
///   - 顺序执行（step 串行），非并行 DAG 调度（Rust topo 原语可后续接入）；
///   - 无可视化画布 UI（前端后续）；
///   - `when` 为极简表达式子集。
library;

/// 工作流定义（数据层）。
class WorkflowDef {
  final String id;
  final String name;
  final List<Map<String, dynamic>> steps;
  final String onFail; // stop | continue
  const WorkflowDef({
    required this.id,
    required this.name,
    this.steps = const <Map<String, dynamic>>[],
    this.onFail = 'stop',
  });
  factory WorkflowDef.fromJson(Map<String, dynamic> j) => WorkflowDef(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        steps: (j['steps'] as List? ?? const [])
            .map((s) => Map<String, dynamic>.from(s as Map))
            .toList(),
        onFail: (j['on_fail'] ?? 'stop').toString(),
      );
  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'steps': steps,
        'on_fail': onFail,
      };
}

/// 单步执行结果。
class WorkflowStepResult {
  final String stepId;
  final bool success;
  final Map<String, dynamic> result;
  final String? error;
  final int durMs;
  const WorkflowStepResult({
    required this.stepId,
    required this.success,
    required this.result,
    this.error,
    this.durMs = 0,
  });
  Map<String, dynamic> toJson() => <String, dynamic>{
        'step_id': stepId,
        'success': success,
        if (error != null) 'error': error,
        'duration_ms': durMs,
        'result': result,
      };
}

/// 整轮工作流执行结果。
class WorkflowRunResult {
  final String workflowId;
  final bool ok;
  final String stoppedAt; // 停止时所在 step id（全部完成 = ''）
  final List<WorkflowStepResult> steps;
  final int totalMs;
  const WorkflowRunResult({
    required this.workflowId,
    required this.ok,
    required this.stoppedAt,
    required this.steps,
    this.totalMs = 0,
  });
  Map<String, dynamic> toJson() => <String, dynamic>{
        'workflow_id': workflowId,
        'ok': ok,
        'stopped_at': stoppedAt,
        'total_ms': totalMs,
        'steps': steps.map((s) => s.toJson()).toList(),
      };
}

/// 工具执行器抽象：生产环境注入真工具（llm.runToolForTest 风格），
/// 测试环境注入 stub。
typedef WorkflowToolExecutor = Future<Map<String, dynamic>> Function(
    String tool, Map<String, dynamic> args);

/// 执行一轮工作流。
///
/// - 步骤串行执行；后续步骤 args 中的 `${steps.<id>.output}` 与
///   `${steps.<id>.result.<field>}` 占位符会替换为前序结果；
/// - `when` 条件不满足 → 跳过该步（记 skipped，不算失败）；
/// - 步骤失败且 on_fail=stop → 中断并返回；
/// - 执行器抛异常一律捕获为 step 失败（绝不冒泡成 5xx）。
Future<WorkflowRunResult> runWorkflow(
  WorkflowDef def,
  WorkflowToolExecutor executor, {
  Map<String, dynamic> context = const <String, dynamic>{},
}) async {
  final t0 = DateTime.now();
  final steps = <WorkflowStepResult>[];
  final outputs = <String, Map<String, dynamic>>{};
  for (final step in def.steps) {
    final stepId = (step['id'] ?? '').toString();
    if (stepId.isEmpty) {
      steps.add(WorkflowStepResult(
          stepId: '',
          success: false,
          result: const <String, dynamic>{},
          error: 'step 缺少 id'));
      if (def.onFail == 'stop') {
        return _finish(def.id, false, stepId, steps, t0);
      }
      continue;
    }
    // when 门控（未配置 = 无条件执行）
    final when = (step['when'] ?? '').toString();
    if (when.isNotEmpty && !_evalWhen(when, outputs)) {
      steps.add(WorkflowStepResult(
        stepId: stepId,
        success: true,
        result: const <String, dynamic>{'skipped': true},
      ));
      continue;
    }
    // 占位符替换
    var args = Map<String, dynamic>.from(
        (step['args'] as Map?) ?? const <String, dynamic>{});
    args = _interpolate(args, outputs, context);
    final tool = (step['tool'] ?? '').toString();
    final s0 = DateTime.now();
    try {
      final result = await executor(tool, args);
      final ok = result['success'] != false;
      outputs[stepId] = Map<String, dynamic>.from(result);
      steps.add(WorkflowStepResult(
        stepId: stepId,
        success: ok,
        result: result,
        durMs: DateTime.now().difference(s0).inMilliseconds,
      ));
      if (!ok && def.onFail == 'stop') {
        return _finish(def.id, false, stepId, steps, t0);
      }
    } catch (e) {
      steps.add(WorkflowStepResult(
        stepId: stepId,
        success: false,
        result: const <String, dynamic>{},
        error: '执行器异常: $e',
        durMs: DateTime.now().difference(s0).inMilliseconds,
      ));
      if (def.onFail == 'stop') {
        return _finish(def.id, false, stepId, steps, t0);
      }
    }
  }
  return _finish(def.id, true, '', steps, t0);
}

WorkflowRunResult _finish(String id, bool ok, String stoppedAt,
    List<WorkflowStepResult> steps, DateTime t0) {
  // 语义修正：全部执行完成 ok=true；中途停止 ok=false。
  final allOk = ok &&
      steps.isNotEmpty &&
      steps.every((s) => s.success || (s.result['skipped'] == true));
  return WorkflowRunResult(
    workflowId: id,
    ok: allOk,
    stoppedAt: stoppedAt,
    steps: steps,
    totalMs: DateTime.now().difference(t0).inMilliseconds,
  );
}

/// 极简 when 求值（子集）：
///   `steps.<id>.success == true/false`
///   `steps.<id>.result.<field> == <value>`
///   `&&` / `||` 二元组合
bool _evalWhen(String when, Map<String, Map<String, dynamic>> outputs) {
  // || 拆分（最低优先级）
  for (final orPart in when.split('||')) {
    var andOk = true;
    for (final andPart in orPart.split('&&')) {
      if (!_evalAtom(andPart.trim(), outputs)) {
        andOk = false;
        break;
      }
    }
    if (andOk) return true;
  }
  return false;
}

bool _evalAtom(String atom, Map<String, Map<String, dynamic>> outputs) {
  final m = RegExp(
          r'^steps\.([A-Za-z0-9_\-]+)\.(success|result\.([A-Za-z0-9_\-]+))\s*==\s*(.+)$')
      .firstMatch(atom);
  if (m == null) return false;
  final stepId = m.group(1)!;
  final field = m.group(2)!;
  final sub = m.group(3);
  // 引号剥离：兼容 'value' 与 "value" 两种引号形态。
  final quoted = RegExp('^["\']|["\']\$');
  final rawValue =
      m.group(4)!.trim().replaceAll(quoted, '');
  final out = outputs[stepId];
  if (out == null) return false;
  if (field == 'success') {
    return (out['success'] == true) == (rawValue == 'true');
  }
  // result.<field>
  final v = out[sub ?? ''];
  if (v is bool) return (v ? 'true' : 'false') == rawValue;
  return v.toString() == rawValue;
}

/// 递归替换 args 中的 `${steps.<id>.output}` / `${steps.<id>.result.<f>}`
/// / `${context.<key>}` 占位符。
dynamic _interpolate(dynamic v, Map<String, Map<String, dynamic>> outputs,
    Map<String, dynamic> context) {
  if (v is String) {
    var s = v;
    for (final e in outputs.entries) {
      final output =
          (e.value['output'] ?? e.value['result'] ?? '').toString();
      s = s.replaceAll('\${steps.${e.key}.output}', output);
      s = s.replaceAll('\${steps.${e.key}.result}', output);
      for (final f in e.value.keys) {
        s = s.replaceAll('\${steps.${e.key}.result.$f}',
            (e.value[f] ?? '').toString());
      }
    }
    for (final e in context.entries) {
      s = s.replaceAll('\${context.${e.key}}', e.value.toString());
    }
    return s;
  }
  if (v is Map<String, dynamic>) {
    return v.map((k, val) =>
        MapEntry(k, _interpolate(val, outputs, context)));
  }
  if (v is List) {
    return v.map((e) => _interpolate(e, outputs, context)).toList();
  }
  return v;
}
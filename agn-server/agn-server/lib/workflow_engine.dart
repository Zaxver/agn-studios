/// 审计 2026-11 §三.9：最小工作流引擎（数据层 + 顺序执行）。
///
/// 断点（深度功能审计报告 §三.9）：AGN 仅有 Rust `workflow.dag.topo/validate`
/// 原语，无执行引擎、无存储——工作流只是一次性调用的拓扑校验。
/// 参照实现：上游工作流 DAG 执行器（1,320 行参考）。
///
/// 本模块实现**可复用的最小工作流引擎**（纯 Dart，可离线完整验证）：
///   1) 工作流定义：`{id, name, steps: [{id, tool, args, when}]}`；
///   2) `when` 条件门控（简单表达式：`steps.step_id.success == true`、
///      `result.field == value`、`&&`/`||` 组合）——未实现时无条件执行；
///   3) 顺序执行 + 步骤结果链（后续步骤可引用 `${steps.xxx.output}` 占位）；
///   4) 失败策略：`on_fail: stop | continue`（默认 stop）；
///   5) 执行记录（runs）落 Store（可查询/重放）。
///
/// v1.4.34 审计 E2 部分（第五十二批）：DAG 并行调度 + wf_extract 抽取节点。
///   - step 可选 `depends_on: ['id1','id2']` 显式依赖（空数组 = 第一层）；
///     未声明 → 隐式依赖前一个 step（与既有顺序语义完全兼容，零回归）；
///   - Kahn 拓扑分层 → 同层并行（Future.wait）→ 逐层推进；
///   - `max_concurrent`（可选）限制层内并发分批；
///   - 环 / 未知依赖 / 重复 id：构造阶段如实报错，绝不静默执行；
///   - `wf_extract` 抽取节点：`{id, tool: 'wf_extract', args: {from, field}}`
///     纯逻辑节点（不调执行器），抽取前序结果字段供下游 `${steps.x.result.value}` 引用。
///
/// 局限（如实标注）：
///   - 无可视化画布 UI（前端后续）；
///   - `when` 为极简表达式子集。
library;

/// 工作流定义（数据层）。
class WorkflowDef {
  final String id;
  final String name;
  final List<Map<String, dynamic>> steps;
  final String onFail; // stop | continue
  /// E2（第五十二批）：层内最大并发（null = 不限，全层并行）。
  final int? maxConcurrent;
  const WorkflowDef({
    required this.id,
    required this.name,
    this.steps = const <Map<String, dynamic>>[],
    this.onFail = 'stop',
    this.maxConcurrent,
  });
  factory WorkflowDef.fromJson(Map<String, dynamic> j) => WorkflowDef(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        steps: (j['steps'] as List? ?? const [])
            .map((s) => Map<String, dynamic>.from(s as Map))
            .toList(),
        onFail: (j['on_fail'] ?? 'stop').toString(),
        maxConcurrent: (j['max_concurrent'] as num?)?.toInt(),
      );
  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'steps': steps,
        'on_fail': onFail,
        if (maxConcurrent != null) 'max_concurrent': maxConcurrent,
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
class _DagPlan {
  final String? error;
  final List<List<int>> layers;
  const _DagPlan({this.error, this.layers = const <List<int>>[]});
}

/// E2（第五十二批）：depends_on -> Kahn 拓扑分层。
/// - 显式 `depends_on: []`（空数组 = 第一层，可与任意步并行）；
/// - 未声明 -> 隐式依赖前一个 step（既有顺序语义完全兼容，零回归）；
/// - 环 / 未知依赖 / 自依赖 / 重复 id：error 如实返回（步骤零执行）。
_DagPlan _planLayers(List<Map<String, dynamic>> steps) {
  final n = steps.length;
  final idx = <String, int>{};
  for (var i = 0; i < n; i++) {
    final sid = (steps[i]['id'] ?? '').toString();
    if (sid.isEmpty) continue; // 空 id：执行层记录失败（兼容既有语义）
    if (idx.containsKey(sid)) return _DagPlan(error: '重复 step id：$sid');
    idx[sid] = i;
  }
  final deps = List<List<int>>.generate(n, (_) => <int>[]);
  for (var i = 0; i < n; i++) {
    final raw = steps[i]['depends_on'];
    if (raw is List) {
      final sid = (steps[i]['id'] ?? '').toString();
      if (sid.isEmpty) {
        return _DagPlan(error: 'depends_on 声明需要非空 step id（第 ${i + 1} 步缺 id）');
      }
      if (raw.isEmpty) continue; // 显式空数组 = 第一层（不隐式依赖前一步）
      for (final d in raw) {
        final di = idx[d.toString().trim()];
        if (di == null) {
          return _DagPlan(error: '未知依赖：${d.toString()}（step $sid 的 depends_on）');
        }
        if (di == i) {
          return _DagPlan(error: '自依赖：step $sid 不能依赖自己');
        }
        deps[i].add(di);
      }
    } else if (i > 0) {
      deps[i].add(i - 1); // 未声明 -> 隐式依赖前一步（顺序兼容）
    }
  }
  // Kahn 分层
  final indeg = List<int>.generate(n, (i) => deps[i].length);
  final rdeps = List<List<int>>.generate(n, (_) => <int>[]);
  for (var i = 0; i < n; i++) {
    for (final d in deps[i]) {
      rdeps[d].add(i);
    }
  }
  final done = List<bool>.filled(n, false);
  final layers = <List<int>>[];
  var processed = 0;
  while (processed < n) {
    final layer = <int>[
      for (var i = 0; i < n; i++)
        if (!done[i] && indeg[i] == 0) i
    ];
    if (layer.isEmpty) {
      final rest = <String>[
        for (var i = 0; i < n; i++)
          if (!done[i]) (steps[i]['id'] ?? '').toString()
      ];
      return _DagPlan(error: '检测到依赖环（涉及：${rest.join('、')}）');
    }
    layers.add(layer);
    for (final i in layer) {
      done[i] = true;
      processed++;
    }
    for (final i in layer) {
      for (final j in rdeps[i]) {
        indeg[j]--;
      }
    }
  }
  return _DagPlan(layers: layers);
}

class _StepOut {
  final WorkflowStepResult step;
  final String sid; // outputs 键（空 = 不写 outputs）
  final Map<String, dynamic>? out;
  const _StepOut(this.step, this.sid, this.out);
}

/// 单步执行（含 when 门控 / 占位符 / wf_extract / 异常捕获）。
Future<_StepOut> _execStep(
    Map<String, dynamic> step,
    Map<String, Map<String, dynamic>> outputs,
    Map<String, dynamic> context,
    WorkflowToolExecutor executor) async {
  final stepId = (step['id'] ?? '').toString();
  if (stepId.isEmpty) {
    return _StepOut(
        WorkflowStepResult(
            stepId: '',
            success: false,
            result: const <String, dynamic>{},
            error: 'step 缺少 id'),
        '',
        null);
  }
  final when = (step['when'] ?? '').toString();
  if (when.isNotEmpty && !_evalWhen(when, outputs)) {
    return _StepOut(
        WorkflowStepResult(
            stepId: stepId,
            success: true,
            result: const <String, dynamic>{'skipped': true}),
        stepId,
        null);
  }
  var args = Map<String, dynamic>.from(
      (step['args'] as Map?) ?? const <String, dynamic>{});
  args = _interpolate(args, outputs, context);
  final tool = (step['tool'] ?? '').toString();
  // E2（第五十二批）：wf_extract 抽取节点——纯逻辑，不调执行器。
  if (tool == 'wf_extract') {
    final from = (args['from'] ?? '').toString().trim();
    final field = (args['field'] ?? '').toString().trim();
    if (from.isEmpty || field.isEmpty) {
      return _StepOut(
          WorkflowStepResult(
              stepId: stepId,
              success: false,
              result: const <String, dynamic>{},
              error: 'wf_extract 缺少 from / field'),
          stepId,
          null);
    }
    final src = outputs[from];
    if (src == null) {
      return _StepOut(
          WorkflowStepResult(
              stepId: stepId,
              success: false,
              result: const <String, dynamic>{},
              error: 'wf_extract 来源不存在：$from（未执行或被跳过）'),
          stepId,
          null);
    }
    final value = (src[field] ?? '').toString();
    final out = <String, dynamic>{
      'success': true,
      'value': value,
      'output': value,
    };
    return _StepOut(
        WorkflowStepResult(stepId: stepId, success: true, result: out),
        stepId,
        out);
  }
  final s0 = DateTime.now();
  try {
    final result = await executor(tool, args);
    final ok = result['success'] != false;
    return _StepOut(
        WorkflowStepResult(
            stepId: stepId,
            success: ok,
            result: result,
            durMs: DateTime.now().difference(s0).inMilliseconds),
        stepId,
        Map<String, dynamic>.from(result));
  } catch (e) {
    return _StepOut(
        WorkflowStepResult(
            stepId: stepId,
            success: false,
            result: const <String, dynamic>{},
            error: '执行器异常: $e',
            durMs: DateTime.now().difference(s0).inMilliseconds),
        stepId,
        null);
  }
}

/// 执行一轮工作流（E2：DAG 分层并行调度）。
///
/// - `depends_on` 显式声明依赖：同层步骤并行（Future.wait），
///   逐层推进；未声明 = 隐式依赖前一步（顺序语义完全兼容）；
/// - `max_concurrent` 限制层内并发分批（null = 整层一次并行）；
/// - 后续步骤 args 中的 `\${steps.<id>.output}` 与
///   `\${steps.<id>.result.<field>}` 占位符替换为前序结果；
/// - `when` 条件不满足 -> 跳过该步（记 skipped，不算失败）；
/// - 步骤失败且 on_fail=stop -> 中断（同批已启动步骤结果诚实保留，
///   后续层不执行）；
/// - 执行器抛异常一律捕获为 step 失败（绝不冒泡成 5xx）。
Future<WorkflowRunResult> runWorkflow(
  WorkflowDef def,
  WorkflowToolExecutor executor, {
  Map<String, dynamic> context = const <String, dynamic>{},
}) async {
  final t0 = DateTime.now();
  final plan = _planLayers(def.steps);
  if (plan.error != null) {
    // 构造失败（环/未知依赖/重复 id）：步骤零执行，如实报错。
    return WorkflowRunResult(
      workflowId: def.id,
      ok: false,
      stoppedAt: '',
      steps: [
        WorkflowStepResult(
          stepId: '',
          success: false,
          result: const <String, dynamic>{},
          error: plan.error,
        ),
      ],
      totalMs: DateTime.now().difference(t0).inMilliseconds,
    );
  }
  final n = def.steps.length;
  final slots = List<WorkflowStepResult?>.filled(n, null);
  final outputs = <String, Map<String, dynamic>>{};
  var stopped = false;
  var stoppedAt = '';
  for (final layer in plan.layers) {
    if (stopped) break;
    final batches = <List<int>>[];
    final mc = def.maxConcurrent;
    if (mc == null || mc < 1) {
      batches.add(layer);
    } else {
      for (var i = 0; i < layer.length; i += mc) {
        batches.add(layer.sublist(
            i, (i + mc).clamp(0, layer.length)));
      }
    }
    for (final batch in batches) {
      if (stopped) break;
      final rs = await Future.wait(
          batch.map((i) => _execStep(def.steps[i], outputs, context, executor)));
      for (var k = 0; k < batch.length; k++) {
        slots[batch[k]] = rs[k].step;
        if (rs[k].out != null) outputs[rs[k].sid] = rs[k].out!;
      }
      for (var k = 0; k < batch.length; k++) {
        if (!rs[k].step.success && def.onFail == 'stop') {
          stopped = true;
          stoppedAt = rs[k].step.stepId;
          break;
        }
      }
    }
  }
  final steps = slots.whereType<WorkflowStepResult>().toList();
  return _finish(def.id, !stopped, stoppedAt, steps, t0);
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
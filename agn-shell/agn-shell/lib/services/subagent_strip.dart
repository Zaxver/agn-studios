// v4 审计批（第 97 批）：子代理 UI 纯逻辑层。
//
// 数据链事实（如实，不伪造）：
//  - GET /api/agents（前端封装 AgnApi.listSubAgents）返回的是**静态注册表**
//    （SubAgentSpec：id/name/description/system/tools/…），不含任何运行时
//    状态字段，也没有 parent/conversation 关联字段——后端 sub_agent.dart
//    本就是纯配置解析层（真实递归执行在 llm.dart delegateToSubAgent）。
//  - 主循环 delegate_agent / delegate_parallel 走标准 tool_call →
//    tool_result WS 事件（llm.dart 主工具循环），运行时进度对前端**真实可见**。
//  - 因此本层把 tool_call/tool_result 事件流归并为「子代理运行记录」
//    （SubAgentRun）：tool_call = 开跑（running），tool_result = 收尾
//    （done ✓ / failed ✗），输出文本来自 tool_result.output。
library;

/// 子代理条单卡片的最大高度（逻辑像素）。
/// 与聊天框上方待发送附件条同风格：卡片高度受限、超出纵向滚动。
const double kSubAgentCardH = 44.0;

/// 子代理条纵向滚动的最大高度（约 4.5 张卡 + 边距，对齐待发送附件条
/// 「最多显示 5 条其余滚动」的先例）。
const double kSubAgentStripMaxH = 200.0;

/// 子代理运行状态。running=运行中（spinner）/ done=完成（✓）/ failed=失败（✗）。
enum SubAgentRunStatus { running, done, failed }

/// 单个子代理运行记录（条区卡片 + 侧栏子会话项 + 详情页共用的数据形态）。
class SubAgentRun {
  final String id; // 唯一 id（工具调用 id）
  final String agentId; // 目标子 Agent id（自动匹配时可能为空串）
  final String task; // 委派任务（摘要一行显示）
  final SubAgentRunStatus status;
  final String output; // tool_result 的输出全文（未收尾为空）
  final int startedAtMs; // 开始时刻（排序键）
  final int? endedAtMs; // 收尾时刻（null = 未收尾）

  const SubAgentRun({
    required this.id,
    required this.agentId,
    required this.task,
    required this.status,
    this.output = '',
    required this.startedAtMs,
    this.endedAtMs,
  });

  SubAgentRun copyWith({
    SubAgentRunStatus? status,
    String? output,
    int? endedAtMs,
  }) =>
      SubAgentRun(
        id: id,
        agentId: agentId,
        task: task,
        status: status ?? this.status,
        output: output ?? this.output,
        startedAtMs: startedAtMs,
        endedAtMs: endedAtMs ?? this.endedAtMs,
      );
}

/// 判定工具名是否为子代理委派工具（主循环事件过滤入口）。
bool isSubAgentDelegateTool(String name) =>
    name == 'delegate_agent' || name == 'delegate_parallel';

/// 从 tool_call 事件构造子代理运行记录。
///
/// [arguments] 为工具参数（delegate_agent: task/agent_id/context；
/// delegate_parallel: tasks 数组）。无法提取出任何任务文本时返回 null
/// （异常输入如实拒绝，不伪造空卡片）。
///
/// v5 审计 P1-1：delegate_parallel 按 tasks 数组**每任务一卡**展开
/// （此前 tasks 拼接成单卡摘要「A；B；C」，N 个子代理的并行执行在条区
/// 只见一张卡，单个子代理成败不可见）。返回 List：parallel 返回 N 条
/// （id=callId#i），单委派返回 1 条（id=callId，兼容旧语义）。
List<SubAgentRun> subAgentRunsFromToolCall(
  String callId,
  String toolName,
  dynamic arguments, {
  required int nowMs,
}) {
  if (!isSubAgentDelegateTool(toolName)) return const [];
  String task = '';
  String agentId = '';
  final out = <SubAgentRun>[];
  if (arguments is Map) {
    if (toolName == 'delegate_parallel') {
      // 并行委派：tasks 数组逐项一卡（[{agent_id?, task}, ...]）。
      final tasks = arguments['tasks'];
      if (tasks is List) {
        for (var i = 0; i < tasks.length; i++) {
          final t = tasks[i];
          if (t is! Map) continue;
          final tid = (t['agent_id'] ?? t['agentId'] ?? '').toString();
          final ttask = (t['task'] ?? t['prompt'] ?? '').toString();
          if (ttask.trim().isEmpty) continue;
          out.add(SubAgentRun(
            id: '$callId#$i',
            agentId: tid,
            task: ttask,
            status: SubAgentRunStatus.running,
            startedAtMs: nowMs,
          ));
        }
      }
      return out;
    }
    task = (arguments['task'] ?? arguments['prompt'] ?? '').toString();
    agentId = (arguments['agent_id'] ?? arguments['agentId'] ?? '')
        .toString();
  }
  if (task.trim().isEmpty) return const [];
  out.add(SubAgentRun(
    id: callId,
    agentId: agentId,
    task: task,
    status: SubAgentRunStatus.running,
    startedAtMs: nowMs,
  ));
  return out;
}

/// 旧签名兼容入口（单委派语义；delegate_parallel 请用
/// [subAgentRunsFromToolCall] 取 N 卡）。
SubAgentRun? subAgentRunFromToolCall(
  String callId,
  String toolName,
  dynamic arguments, {
  required int nowMs,
}) {
  final runs = subAgentRunsFromToolCall(callId, toolName, arguments,
      nowMs: nowMs);
  // 单委派（或旧调用点）返回首条；parallel N 卡场景由调用方改用 List 版。
  return runs.isNotEmpty && runs.first.id == callId ? runs.first : null;
}

/// 用 tool_result 事件收尾运行记录。
///
/// 输出文本按后端真实格式解析：delegate 工具的结果是文本
/// （成功「子 Agent X 完成任务…」/ 失败「错误：…」），不是 JSON——
/// 因此 [output] 原样保存，失败判定优先看 [success]，其次看文本
/// 是否以「错误：」开头（后端 runV1428Tool 的失败约定）。
///
/// v5 审计 P1-1：delegate_parallel 的 N 卡（id=callId#i）由单条
/// tool_result（id=callId）统一收尾——返回**全部**前缀匹配的已收尾记录
/// （此前单条语义只能收第一张卡，其余 N-1 张永久 spinner）。整体输出
/// 按行解析「[i] agentId: 文本」逐项分发（后端 delegateParallel
/// summaryBuf 逐项格式）；无法逐项解析时整体成功/失败同标全部。
List<SubAgentRun> settleSubAgentRuns(
  List<SubAgentRun> runs,
  String callId, {
  required bool success,
  required String output,
  required int nowMs,
}) {
  // 精确匹配（单委派）优先；无精确匹配再前缀展开（parallel N 卡）。
  final exact = runs.where((r) => r.id == callId).toList();
  var targets = exact;
  if (exact.isEmpty) {
    final prefix = '$callId#';
    targets = runs.where((r) => r.id.startsWith(prefix)).toList();
    if (targets.isEmpty) return const [];
  }
  final overallOk = success && !output.trimLeft().startsWith('错误：');
  // 逐项解析「[i] agentId: 文本」行（后端 parallel summaryBuf 格式）。
  final perIndex = <int, bool>{};
  final perIndexText = <int, String>{};
  for (final line in output.split('\n')) {
    final m = RegExp(r'^\[(\d+)\]\s*(.+)$').firstMatch(line.trim());
    if (m == null) continue;
    final idx = int.tryParse(m.group(1)!);
    if (idx == null) continue;
    final rest = m.group(2)!;
    perIndexText[idx] = rest;
    perIndex[idx] = !rest.trimLeft().startsWith('错误：');
  }
  final out = <SubAgentRun>[];
  for (final r in targets) {
    final i = r.id.startsWith('$callId#')
        ? (int.tryParse(r.id.substring(callId.length + 1)) ?? -1)
        : -1;
    final itemOk = i >= 0 && perIndex.containsKey(i)
        ? (perIndex[i] == true && (overallOk || true))
        : overallOk;
    final itemText = i >= 0 && perIndexText.containsKey(i)
        ? perIndexText[i]!
        : output;
    out.add(r.copyWith(
      status: itemOk ? SubAgentRunStatus.done : SubAgentRunStatus.failed,
      output: itemText,
      endedAtMs: nowMs,
    ));
  }
  return out;
}

/// 旧签名兼容入口（单委派语义；parallel N 卡请用 [settleSubAgentRuns]）。
SubAgentRun? settleSubAgentRun(
  List<SubAgentRun> runs,
  String callId, {
  required bool success,
  required String output,
  required int nowMs,
}) {
  final settled = settleSubAgentRuns(runs, callId,
      success: success, output: output, nowMs: nowMs);
  return settled.isNotEmpty && settled.first.id == callId
      ? settled.first
      : null;
}

/// v5 审计 P0-3：done 事件对账收尾——断线/切会话时 tool_result 被
/// _evForHiddenConv 拦截，运行卡片永久停在 spinner。done 事件是回合
/// 的权威收口信号：把仍处 running 的记录全部收尾。
///
/// success 无从得知（done 事件不区分单工具成败）→ 如实标 done 而非
/// 瞎猜 failed；[note] 是卡片副文（如「回合已结束」），空串则不加。
/// 已 done/failed 的记录零改动（幂等）。
List<SubAgentRun> settleRunningByDone(
  List<SubAgentRun> runs, {
  required int nowMs,
  String note = '',
}) {
  var changed = false;
  final out = <SubAgentRun>[];
  for (final r in runs) {
    if (r.status == SubAgentRunStatus.running) {
      changed = true;
      out.add(r.copyWith(
        status: SubAgentRunStatus.done,
        output: note.isEmpty ? r.output : (r.output.isEmpty ? note : '${r.output}\n$note'),
        endedAtMs: nowMs,
      ));
    } else {
      out.add(r);
    }
  }
  return changed ? out : runs;
}

/// 卡片排序（升序按开始时刻；同刻按 id 稳定兜底）。
/// 侧栏子会话项与条区卡片共用同一顺序（创建时间序）。
List<SubAgentRun> sortSubAgentRuns(List<SubAgentRun> runs) {
  final list = List.of(runs);
  list.sort((a, b) {
    final c = a.startedAtMs.compareTo(b.startedAtMs);
    if (c != 0) return c;
    return a.id.compareTo(b.id);
  });
  return list;
}

/// 状态 → 语义色名（'green'=完成 / 'red'=失败 / null=运行中走主题色）。
/// 返回语义字符串而非 Color，保持本层零 Flutter 依赖可单测；调用方按名
/// 映射（green → StatusColors.green，red → StatusColors.red，null →
/// Brand.primary）。
String? subAgentStatusColor(SubAgentRunStatus status) {
  switch (status) {
    case SubAgentRunStatus.done:
      return 'green';
    case SubAgentRunStatus.failed:
      return 'red';
    case SubAgentRunStatus.running:
      return null; // 运行中走主题色（Brand.primary，随设置页主题）
  }
}

/// 状态 → 图标语义名（spinner=转圈 / check=✓ / close=✗）。
/// 用语义字符串而非 IconData，保持本层零 Flutter 依赖可单测。
String subAgentStatusIcon(SubAgentRunStatus status) {
  switch (status) {
    case SubAgentRunStatus.running:
      return 'spinner';
    case SubAgentRunStatus.done:
      return 'check';
    case SubAgentRunStatus.failed:
      return 'close';
  }
}

/// 详情页「进度」行文本：运行中显示运行时长，收尾后显示总用时（毫秒）。
/// 未收尾且 [nowMs] 与开始时刻相同 → 返回空串（未知进度不伪造）。
String subAgentProgressText(SubAgentRun run, int nowMs) {
  final end = run.endedAtMs ?? nowMs;
  final ms = end - run.startedAtMs;
  if (ms < 0) return '';
  if (ms < 1000) return '$ms ms';
  return '${(ms / 1000).toStringAsFixed(1)} s';
}

/// /api/agents 注册表项（SubAgentSpec）中提取角色名：name 为空回退 id，
/// 全空回退「未命名」。
String subAgentDisplayName(Map<String, dynamic> spec) =>
    (spec['name'] ?? '').toString().trim().isNotEmpty
        ? spec['name'].toString().trim()
        : ((spec['id'] ?? '').toString().trim().isNotEmpty
            ? spec['id'].toString().trim()
            : '未命名');

/// 侧栏会话树缩进（depth 层 × 每层 20 逻辑像素）。
/// 子代理挂主会话下为 depth=1；后端 listSubAgents 无 parent/conversation
/// 关联字段（静态注册表），本批树深度恒为 1（当前会话的子代理）。
double subAgentIndent(int depth) => depth * 20.0;

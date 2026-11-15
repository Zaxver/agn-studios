// v1.4.33 · P1-8：子 Agent 多轮工具循环（纯逻辑状态机）。
//
// 断点（Latest-check.md §3.3）：v1.4.28 的 delegateToSubAgent 只是
// `_callUpstreamOnce(messages, 4096)` 一次补全——没有工具集、没有第二轮、
// 没有 depth 传递、没有取消。子 Agent 无法真正「做事」。
//
// 本文件提供零 IO 的状态机原语：工具声明裁剪（复用 sub_agent.isToolAllowed）、
// OpenAI Chat tool_calls / tool 结果消息构造、循环终止判定、确定性 call id。
// 真实上游调用与工具执行由 llm.dart 接线（复用主循环 _runTool）。
library;

import 'dart:convert';

import 'sub_agent.dart' show SubAgentSpec, isToolAllowed;

/// 子 Agent 默认最大工具轮数（防无限循环硬兜底）。
const int kSubAgentDefaultMaxRounds = 4;

/// 从主循环工具声明中裁出该子 Agent 真正可用的子集。
///
/// 规则（全部为「收缩」，绝不放大权限）：
///  - spec.permissions 白名单 / 排除规则（isToolAllowed）；
///  - spec.tools 非空时进一步限制到声明集合；
///  - `delegate_agent` 默认移除（防隐式递归），仅 allowDelegate=true 时保留；
///  - 未知 / 空 name 的声明一律剔除。
List<Map<String, dynamic>> filterSubAgentTools(
  List<Map<String, dynamic>> schemas,
  SubAgentSpec spec, {
  bool allowDelegate = false,
}) {
  final declared = spec.tools.map((t) => t.trim()).toSet();
  final out = <Map<String, dynamic>>[];
  for (final s in schemas) {
    final fn = s['function'];
    if (fn is! Map) continue;
    final name = (fn['name'] ?? '').toString().trim();
    if (name.isEmpty) continue;
    if (!isToolAllowed(spec, name)) continue;
    if (declared.isNotEmpty && !declared.contains(name)) continue;
    if (name == 'delegate_agent' && !allowDelegate) continue;
    out.add(Map<String, dynamic>.from(s));
  }
  return out;
}

/// 子 Agent 本轮工具调用 → assistant(tool_calls) 消息。
/// [calls] 每项需含 id / name / args（Map），顺序与结果消息严格对应。
Map<String, dynamic> subAgentToolCallMessage(
        List<Map<String, dynamic>> calls) =>
    <String, dynamic>{
      'role': 'assistant',
      'content': null,
      'tool_calls': <Map<String, dynamic>>[
        for (final c in calls)
          <String, dynamic>{
            'id': (c['id'] ?? '').toString(),
            'type': 'function',
            'function': <String, dynamic>{
              'name': (c['name'] ?? '').toString(),
              'arguments': jsonEncode(
                  c['args'] is Map ? c['args'] : <String, dynamic>{}),
            },
          },
      ],
    };

/// 单条工具结果 → role:'tool' 消息（OpenAI Chat 工具结果回灌约定）。
Map<String, dynamic> subAgentToolResultMessage(
        String callId, String content) =>
    <String, dynamic>{
      'role': 'tool',
      'tool_call_id': callId,
      'content': content,
    };

/// 确定性 call id（同一轮内按序号，跨轮按 round，便于日志/测试断言）。
String subAgentCallId(int round, int index) => 'sa_${round}_$index';

/// 是否继续下一轮：取消 / 无工具调用 / 达到轮次上限即终止。
bool shouldContinueSubAgentLoop({
  required int round,
  required int maxRounds,
  required int toolCallCount,
  required bool cancelled,
}) =>
    !cancelled && toolCallCount > 0 && round + 1 < maxRounds;

/// 子 Agent 循环终止原因（如实回灌，不伪造成功）。
String subAgentStopReason({
  required bool cancelled,
  required int toolCallCount,
  required int round,
  required int maxRounds,
  required String content,
}) {
  if (cancelled) return 'cancelled';
  if (toolCallCount == 0) {
    return content.trim().isEmpty ? 'empty_output' : 'final_text';
  }
  if (round + 1 >= maxRounds) return 'max_rounds';
  return 'continue';
}

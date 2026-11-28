// v4 审计批（第 97 批）：子代理详情 bottom sheet。
//
// 展示字段（全部来自真实数据链，无伪造）：
//  - 角色：listSubAgents 注册表（SubAgentSpec）按 agentId 匹配的 name/
//    description/system/tools；注册表查不到（agent_id 留空自动匹配 /
//    并行委派多目标）时如实显示运行记录自身的 agentId/task。
//  - 任务描述：tool_call 事件 arguments.task / tasks 摘要。
//  - 所用工具：spec.tools（注册表白名单）；查不到时显示后端 tool_result
//    输出里可辨识的执行记录文本。
//  - 进度：subAgentProgressText（运行中=运行时长，收尾=总用时）。
//  - 输出全文：tool_result.output（滚动区）。
library;

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../services/agn_theme.dart';
import '../services/subagent_strip.dart';

/// 弹出子代理详情。
///
/// [spec] 为 listSubAgents 注册表里匹配到的 SubAgentSpec（Map 形态），
/// 可为 null（自动匹配/多目标时无法精确对应）——为 null 时如实显示
/// 「未匹配到注册表条目」，绝不编造角色信息。
Future<void> showSubAgentDetailSheet(
  BuildContext context, {
  required SubAgentRun run,
  Map<String, dynamic>? spec,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppC.sheet,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) {
      final maxH = MediaQuery.of(ctx).size.height * 0.7;
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _grab(),
              _title(ctx, run, spec),
              _sectionLabel(tr('任务描述')),
              _body(run.task),
              _sectionLabel(tr('角色')),
              _body(spec == null
                  ? run.agentId.isEmpty
                      ? tr('自动匹配（无显式 agent_id）')
                      : trParams('目标子代理 {p0}', {'p0': run.agentId})
                  : subAgentDisplayName(spec)),
              if (spec != null &&
                  (spec['description'] ?? '')
                      .toString()
                      .trim()
                      .isNotEmpty) ...[
                _sectionLabel(tr('角色简介')),
                _body(spec['description'].toString()),
              ],
              _sectionLabel(tr('所用工具')),
              _body(_toolsText(spec, run)),
              _sectionLabel(tr('进度')),
              _body(subAgentProgressText(
                  run, DateTime.now().millisecondsSinceEpoch)),
              _sectionLabel(tr('输出')),
              if (run.output.isEmpty)
                _body(tr('暂无输出（运行中或未返回）'))
              else
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 300),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppC.field,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppC.border, width: 0.7),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      run.output,
                      style: TextStyle(
                          fontSize: 12, color: AppC.fg, height: 1.5),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

Widget _grab() => Center(
      child: Container(
        width: 36,
        height: 4,
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: AppC.border,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );

Widget _title(BuildContext ctx, SubAgentRun run, Map<String, dynamic>? spec) {
  final iconColor = _statusColor(ctx, run.status);
  return Row(
    children: [
      _statusIcon(run, iconColor),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          spec != null ? subAgentDisplayName(spec) : tr('子代理详情'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              fontSize: 15, fontWeight: FontWeight.w700, color: AppC.fg),
        ),
      ),
    ],
  );
}

Widget _statusIcon(SubAgentRun run, Color iconColor) {
  final icon = subAgentStatusIcon(run.status);
  if (icon == 'spinner') {
    return const SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(strokeWidth: 2),
    );
  }
  return Icon(icon == 'check' ? Icons.check_circle : Icons.cancel,
      size: 18, color: iconColor);
}

Widget _sectionLabel(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(0, 14, 0, 5),
      child: Text(s,
          style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: AppC.fgSoft)),
    );

Widget _body(String s) => Text(s,
    style: TextStyle(fontSize: 13, color: AppC.fg, height: 1.55));

String _toolsText(Map<String, dynamic>? spec, SubAgentRun run) {
  if (spec != null) {
    final tools = spec['tools'];
    if (tools is List && tools.isNotEmpty) {
      return tools.map((t) => t.toString()).join('、');
    }
    return tr('注册表未声明工具白名单（默认按权限规则裁剪）');
  }
  return tr('自动匹配目标，工具以委派执行结果为准');
}

/// 状态色：语义色名 → 具体色（绿/红/主题色）。
Color _statusColor(BuildContext context, SubAgentRunStatus status) {
  final name = subAgentStatusColor(status);
  if (name == 'green') return StatusColors.green;
  if (name == 'red') return StatusColors.red;
  return Theme.of(context).colorScheme.primary;
}
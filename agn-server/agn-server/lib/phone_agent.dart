// v1.4.34 · 审计 B1：视觉 GUI 自动化代理循环（纯逻辑状态机）。
//
// 对标 Operit PhoneAgent：observe → decide → act 多步循环 + 截图理解。
// AGN 已有 ui_* 原子工具（tap/swipe/ui_tree_dump/ui_click_text/ui_scroll/
// screenshot/press_key/input_text，全部经 WS bridge 真机执行），本文件补
// 「专用多步代理 + 元素列表语义化」：
//   · phoneAgentPrompt：任务 + 循环协议（每轮观察→决策→行动→汇报）；
//   · phoneAgentTools：裁剪到设备工具白名单（最小权限，不放大）；
//   · parsePhoneAgentAction：模型回复 → {thought, tool_calls}（容错：JSON
//     块提取 / tool_call 行式 / 纯文本=任务完成汇报）；
//   · shouldContinuePhoneLoop / phoneAgentStopReason：循环终止判定
//     （DONE 行 / 轮数上限 / 取消 / 上游失败——全部如实，绝不伪造）；
//   · phoneAgentLogLine：逐步日志行（执行轨迹可追溯）。
//
// 真实上游调用与工具执行由 llm.dart 接线（复用 _subAgentUpstreamOnce +
// _runTool bridge 链路）。零 IO / 零网络，可离线完整验证。
library;
import 'dart:convert' show jsonDecode;

/// Phone Agent 可用工具白名单（ui_* + 设备输入 + 截图观察）。
///
/// 只含观察与交互动作，不含 delegate_agent（不隐式递归）、不含终端与
/// 文件写入（最小权限原则）。
const Set<String> kPhoneAgentTools = <String>{
  // 观察
  'screenshot',        // MediaProjection 截屏（视觉理解入口）
  'ui_tree_dump',      // 无障碍扁平控件树（结构理解）
  // 输入
  'tap', 'swipe', 'press_key', 'input_text', 'ui_click_text', 'ui_scroll',
  // 反馈
  'show_toast',        // 屏上提示（任务完成时告知用户）
};

/// Phone Agent 默认最大循环轮数（observe→decide→act 各算一轮）。
const int kPhoneAgentDefaultMaxRounds = 10;

/// 生成 Phone Agent 系统提示词（每轮循环协议）。
String phoneAgentPrompt(String task, {int maxRounds = kPhoneAgentDefaultMaxRounds}) {
  return '你是设备 GUI 自动化代理。目标：$task\n'
      '\n'
      '每轮严格按以下协议执行：\n'
      '1. 观察：调用 screenshot（视觉）或 ui_tree_dump（结构）了解当前屏幕；\n'
      '2. 思考：把「当前看到什么 → 下一步做什么 → 为什么」写进 thought；\n'
      '3. 行动：调用一个交互工具（tap / swipe / input_text / ui_click_text /\n'
      '   ui_scroll / press_key）执行动作；\n'
      '4. 汇报：任务完成时，不再调用工具，直接输出一行：\n'
      '   DONE: <任务结果汇报>\n'
      '\n'
      '规则：\n'
      '- 每轮最多调用一个观察工具 + 一个交互工具（或只调用其一）；\n'
      '- 屏幕内容与预期不符时如实汇报，不要假设操作成功；\n'
      '- 找不到目标元素时滚动或换观察方式，连续两轮无进展应汇报 DONE: 失败原因；\n'
      '- 上限 $maxRounds 轮，请高效行动，不要重复观察同一屏幕。';
}

/// Phone Agent 工具声明裁剪（从主循环 schema 白名单化）。
List<Map<String, dynamic>> phoneAgentTools(
    List<Map<String, dynamic>> schemas) {
  final out = <Map<String, dynamic>>[];
  for (final s in schemas) {
    final fn = s['function'];
    if (fn is! Map) continue;
    final name = (fn['name'] ?? '').toString().trim();
    if (!kPhoneAgentTools.contains(name)) continue;
    out.add(Map<String, dynamic>.from(s));
  }
  return out;
}

/// 解析模型一轮回复 → {thought, tool_name, tool_args, done, done_text}。
///
/// 容错三种形态（按优先级）：
///  ① tool_call 标准结构（OpenAI choices.tool_calls，主链路直接喂进来）；
///  ② 文本内嵌 JSON 块（```json {...}``` 或裸 {...}，字段 tool/tool_name +
///     args/parameters）；
///  ③ DONE: xxx → 任务完成；纯文本无工具 → 视为完成汇报。
Map<String, dynamic> parsePhoneAgentAction(dynamic respContent,
    {List<Map<String, dynamic>>? toolCalls}) {
  // ① 标准工具调用（上游支持 tool_calls 时优先）
  if (toolCalls != null && toolCalls.isNotEmpty) {
    final c = toolCalls.first;
    final name = (c['name'] ?? c['function']?['name'] ?? '').toString();
    var args = c['args'] ?? c['arguments'];
    if (args is String) {
      try {
        args = jsonDecode(args);
      } catch (_) {
        args = <String, dynamic>{};
      }
    }
    return <String, dynamic>{
      'thought': '',
      'tool_name': name,
      'tool_args': args is Map ? Map<String, dynamic>.from(args) : <String, dynamic>{},
      'done': false,
      'done_text': '',
    };
  }
  final content = (respContent ?? '').toString().trim();
  if (content.isEmpty) {
    return <String, dynamic>{
      'thought': '',
      'tool_name': '',
      'tool_args': <String, dynamic>{},
      'done': false,
      'done_text': '',
    };
  }
  // ② JSON 块提取（```json ... ``` 或首个 {...} 平衡块）
  final jsonBlock = _extractJsonBlock(content);
  if (jsonBlock != null) {
    final name = (jsonBlock['tool'] ?? jsonBlock['tool_name'] ?? '')
        .toString()
        .trim();
    if (name.isNotEmpty && kPhoneAgentTools.contains(name)) {
      var args = jsonBlock['args'] ?? jsonBlock['parameters'] ?? jsonBlock['arguments'];
      if (args is String) {
        try {
          args = jsonDecode(args);
        } catch (_) {
          args = <String, dynamic>{};
        }
      }
      return <String, dynamic>{
        'thought': (jsonBlock['thought'] ?? '').toString(),
        'tool_name': name,
        'tool_args': args is Map ? Map<String, dynamic>.from(args) : <String, dynamic>{},
        'done': false,
        'done_text': '',
      };
    }
  }
  // ③ DONE: 汇报 → 完成
  final doneMatch = RegExp(r'DONE:\s*(.+)', dotAll: true).firstMatch(content);
  if (doneMatch != null) {
    return <String, dynamic>{
      'thought': content,
      'tool_name': '',
      'tool_args': <String, dynamic>{},
      'done': true,
      'done_text': doneMatch.group(1)!.trim(),
    };
  }
  // ④ 纯文本无工具无 DONE → 视为中间思考（记录 thought，不行动）
  return <String, dynamic>{
    'thought': content,
    'tool_name': '',
    'tool_args': <String, dynamic>{},
    'done': false,
    'done_text': '',
  };
}

/// 循环终止判定：返回 true = 继续（还有行动或未完成）。
///
/// 终止条件（全部如实）：
///  - done（模型输出 DONE:）
///  - 轮数达上限
///  - 取消
bool shouldContinuePhoneLoop({
  required int round,
  required int maxRounds,
  required bool done,
  bool cancelled = false,
}) {
  if (cancelled) return false;
  if (done) return false;
  return round < maxRounds - 1;
}

/// 终止原因（如实标注，不伪造）。
String phoneAgentStopReason({
  required bool done,
  required int round,
  required int maxRounds,
  bool cancelled = false,
}) {
  if (cancelled) return 'cancelled';
  if (done) return 'done';
  if (round >= maxRounds - 1) return 'max_rounds';
  return 'unknown';
}

/// 单步日志行（执行轨迹可追溯）。
String phoneAgentLogLine(int round, String toolName, dynamic result,
    {String thought = ''}) {
  final ok = result is Map && result['success'] == true;
  final out = result is Map ? (result['output'] ?? '') : '$result';
  final outShort = out.toString().length > 80
      ? '${out.toString().substring(0, 80)}…'
      : out.toString();
  final t = thought.isEmpty ? '' : ' | $thought';
  return 'R$round ${ok ? '✓' : '✗'} $toolName: $outShort$t';
}

/// 从文本提取首个平衡 JSON 对象块（容错 ```json 包裹）。
Map<String, dynamic>? _extractJsonBlock(String s) {
  var text = s;
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
  if (fence != null) text = fence.group(1)!;
  final start = text.indexOf('{');
  if (start < 0) return null;
  var depth = 0;
  var inStr = false;
  var esc = false;
  for (var i = start; i < text.length; i++) {
    final ch = text[i];
    if (esc) {
      esc = false;
      continue;
    }
    if (ch == r'\\' && inStr) {
      esc = true;
      continue;
    }
    if (ch == '"') inStr = !inStr;
    if (inStr) continue;
    if (ch == '{') depth++;
    if (ch == '}') {
      depth--;
      if (depth == 0) {
        final candidate = text.substring(start, i + 1);
        try {
          final j = jsonDecode(candidate);
          if (j is Map) return Map<String, dynamic>.from(j);
        } catch (_) {}
        return null; // 首个平衡块解析失败即放弃（不猜）
      }
    }
  }
  return null;
}

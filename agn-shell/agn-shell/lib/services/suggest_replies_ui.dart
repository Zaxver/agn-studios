// v4 需求清单六章（第 102 批）：chat 模式「三预设回答」前端纯逻辑层。
//
// 数据链事实（如实，不伪造）：
//  - 后端在回合结束（done 已下发）后异步预思考，经 WS 下发
//    `{type:'suggest_replies', conversation_id, items:[...]}`。
//  - 建议是**增强体验**，不是关键路径：事件可能永不到达（无 Key / 超时 /
//    上游报错 / 解析失败 / 非 chat 模式），前端必须能长期「零 chip」运行。
//  - 因此本层只做三件纯事：事件 → chip 列表（含会话归属判定）、
//    点击行为决策（填入输入框而非直接发送）、清除时机判定。
library;

/// 单条建议的最大字数（与后端 kSuggestMaxItemChars 对齐，双保险截断）。
const int kSuggestChipMaxChars = 20;

/// 最多展示的 chip 数（规格：3 个）。
const int kSuggestChipMaxCount = 3;

/// 后端下发的事件类型。
const String kSuggestRepliesEventType = 'suggest_replies';

/// 从 WS 事件解析出建议条目。
///
/// 容错（对应测试断言）：
/// - `items` 缺失 / 非 List → 空列表（不伪造 chip）。
/// - 非字符串元素丢弃；空白串丢弃。
/// - 元素去首尾引号与连续空白，超过 [kSuggestChipMaxChars] 按 runes 截断。
/// - 去重保序，最多 [kSuggestChipMaxCount] 条。
List<String> parseSuggestChips(Map<String, dynamic> event) {
  final raw = event['items'];
  if (raw is! List) return const <String>[];
  final out = <String>[];
  final seen = <String>{};
  for (final item in raw) {
    if (item is! String) continue;
    var s = item.replaceAll(RegExp(r'\s+'), ' ').trim();
    s = s.replaceFirst(RegExp(r'^["“”\x27‘’]+'), '');
    s = s.replaceFirst(RegExp(r'["“”\x27‘’]+$'), '');
    s = s.trim();
    if (s.isEmpty) continue;
    if (s.runes.length > kSuggestChipMaxChars) {
      s = String.fromCharCodes(s.runes.take(kSuggestChipMaxChars));
    }
    if (s.isEmpty) continue;
    if (!seen.add(s)) continue;
    out.add(s);
    if (out.length >= kSuggestChipMaxCount) break;
  }
  return out;
}

/// 事件是否属于当前查看的会话。
///
/// 与既有 `_evForHiddenConv` 同语义：事件不带 conversation_id（旧后端）或
/// 当前无会话 → 视为属于当前（不拦）；两者都有且不等 → 不属于。
bool suggestEventForConv(Map<String, dynamic> event, String? currentConvId) {
  final evConv = (event['conversation_id'] ?? '').toString();
  if (evConv.isEmpty) return true;
  if (currentConvId == null || currentConvId.isEmpty) return true;
  return evConv == currentConvId;
}

/// 收到 suggest_replies 事件后，是否应更新 chip 区。
///
/// 额外门禁：生成中（`sending`）不挂 chip —— 用户正在等主回复，提前冒出
/// 建议会抢注意力；等 done 后事件再来即可（后端本就在 done 之后发）。
/// code 模式（[codeMode]）整块不出 chip（规格：code 模式不显示）。
bool shouldShowSuggestChips({
  required List<String> chips,
  required bool codeMode,
  bool sending = false,
}) {
  if (codeMode) return false;
  if (sending) return false;
  return chips.isNotEmpty;
}

/// 点击 chip 的行为决策：**填入输入框，不直接发送**。
///
/// 为什么不是直接发送（本批决策，需在验收说明中交代）：
/// - 建议由模型预测，质量不可能 100%；直接发送等于替用户表态，
///   一旦偏题就要额外「撤回/重新生成」，代价远高于多按一下发送键。
/// - 先入输入框让用户可再编辑（补附件、改措辞），保留人的最终控制权。
/// - 与既有交互一致：语音 ASR / 快捷消息 / 草稿恢复都是「填入不发送」。
///
/// 输入框行为：应与用户手动输入等价——
/// - 输入框为空 → 直接填入建议；
/// - 输入框已有内容 → 追加换行后再填，绝不覆盖用户正在写的东西。
String composeInputAfterChipTap(String currentInput, String chip) {
  final cur = currentInput;
  final s = chip.trim();
  if (s.isEmpty) return cur;
  if (cur.trim().isEmpty) return s;
  if (cur.endsWith('\n')) return '$cur$s';
  return '$cur\n$s';
}

/// 清除时机判定：以下任一发生 → 清空 chip 区（避免残留误导）。
///
/// - 用户发送了新消息（[sending] 变 true 时清，chip 使命已完成）；
/// - 切换会话（[convChanged]）；
/// - 用户手动改动了输入框（[inputDirty]，已经自己动手就不需要建议）；
/// - 进入 code 模式（[codeMode]）。
///
/// 参数用显式布尔而非内部状态，便于纯函数单测与调用点自证。
bool shouldClearSuggestChips({
  bool sending = false,
  bool convChanged = false,
  bool inputDirty = false,
  bool codeMode = false,
}) {
  return sending || convChanged || inputDirty || codeMode;
}
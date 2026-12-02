/// v4 审计批（第 101 批）：chat 模式 UI 纯函数层。
///
/// 需求来源：v4 需求清单第六章（chat 模式界面，P1）+ 13-H#10
/// （CURSOR / BUBBLE 双样式并入第六章）。
///
/// chat 模式的定义（与 waifu 相似但不同）：
/// - AI 回复强制气泡、用户发送也强制气泡（微信 / QQ 风格左右分列）；
/// - 默认不展示思考过程（设置项 `chat_show_thinking` 默认 false 可开）；
/// - 工具调用卡折叠为单行「已使用工具 N 次」灰字，点击展开原卡。
///
/// 设计边界：
/// - 本文件**无 Flutter 依赖**（纯 Dart），便于纯 test() 直测；配色 / 圆角
///   等视觉常量留在 main_screen.dart 渲染层。
/// - 会话 mode 字段由第 100 批提供（`Conversation.mode` / `meta.mode`）；
///   本批按接口假设防御读取：字段缺失 / 非法值一律回落 [ChatRenderMode.code]
///   （即现有渲染形态零变化）。
library;

/// 会话渲染模式三态。
enum ChatRenderMode {
  /// chat：AI + 用户全部强制气泡，思考与工具卡默认隐藏。
  chat,

  /// code：现有形态（用户右侧浅色气泡、AI 撑满屏宽）——零变化。
  code,

  /// dual：现状形态 + 一句可切换提示条。
  dual,
}

/// 会话 mode 原始字符串 → 渲染模式（防御式归一）。
///
/// 已知取值：'chat' / 'code' / 'dual'（大小写与首尾空白容错）；
/// 空值、null、未知字符串（含第 100 批未落地时读到的空串）→ [ChatRenderMode.code]，
/// 保证旧会话与新前端渲染零变化。
ChatRenderMode normalizeChatMode(String? raw) {
  final s = (raw ?? '').trim().toLowerCase();
  switch (s) {
    case 'chat':
      return ChatRenderMode.chat;
    case 'dual':
      return ChatRenderMode.dual;
    default:
      return ChatRenderMode.code;
  }
}

/// 模式渲染策略（[chatModeBubbleStyle] 的返回值）。
class ChatBubbleStyle {
  /// 归一后的模式
  final ChatRenderMode mode;

  /// 是否强制双气泡（用户右侧品牌色、AI 左侧浅色 + 首字圆标头像）
  final bool forcedBubble;

  /// 是否显示「可切换气泡样式」提示条（仅 dual）
  final bool showSwitchHint;

  /// 是否默认隐藏思考过程（仅 chat；实际显示仍以设置项为准）
  final bool hideThinkingDefault;

  const ChatBubbleStyle({
    required this.mode,
    required this.forcedBubble,
    required this.showSwitchHint,
    required this.hideThinkingDefault,
  });
}

/// 三态策略表：chat → 气泡强制 / code → 现状 / dual → 现状 + 提示条。
ChatBubbleStyle chatModeBubbleStyle(String? rawMode) {
  switch (normalizeChatMode(rawMode)) {
    case ChatRenderMode.chat:
      return const ChatBubbleStyle(
        mode: ChatRenderMode.chat,
        forcedBubble: true,
        showSwitchHint: false,
        hideThinkingDefault: true,
      );
    case ChatRenderMode.dual:
      return const ChatBubbleStyle(
        mode: ChatRenderMode.dual,
        forcedBubble: false,
        showSwitchHint: true,
        hideThinkingDefault: false,
      );
    case ChatRenderMode.code:
      return const ChatBubbleStyle(
        mode: ChatRenderMode.code,
        forcedBubble: false,
        showSwitchHint: false,
        hideThinkingDefault: false,
      );
  }
}

/// dual 模式的可切换提示条文案（chat 模式渲染下也用它做引导）。
/// v5 P2-16：原文案「气泡样式在『设置 → 主题和外观』里切换」误导——
/// 用户以为切了开关 dual 会变成 chat 那样的双气泡，实际开关只调用户
/// 气泡圆角。改为如实描述：消息按标准样式渲染 + 可调圆角。
const String dualSwitchHintText =
    '当前会话为 dual 模式：消息按标准样式渲染（用户气泡圆角可在「设置 → 主题和外观」调整，完整聊天气泡请在会话模式中选 chat）';

/// 设置键：chat 模式显示思考过程。缺省 false（不展示思考）。
const String kChatShowThinkingKey = 'chat_show_thinking';

/// 思考显示默认值（chat 模式默认隐藏思考过程）。
const bool kChatShowThinkingDefault = false;

/// 从 general 配置读 `chat_show_thinking`（容错 bool / num / 'true' 字符串，
/// 缺省回落 [kChatShowThinkingDefault]，绝不抛异常）。
bool readChatShowThinking(Map<String, dynamic>? general) {
  final v = general?[kChatShowThinkingKey];
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes' || s == 'on') return true;
    if (s == 'false' || s == '0' || s == 'no' || s == 'off') return false;
  }
  return kChatShowThinkingDefault;
}

/// 头像首字圆标文案。
///
/// - persona 名为空 / 全空白 → [fallback]（默认 'AGN'）；
/// - 名称超长（如「来自深渊的白发少女」）→ 只取前 [maxChars] 个字符；
/// - 拉丁字母统一转大写（'claude' → 'C'）；中日韩字符不受影响；
/// - 按 rune 截取，避免把代理对（emoji）劈成半个字符。
String avatarLabel(String? name,
    {String fallback = 'AGN', int maxChars = 1}) {
  final s = (name ?? '').trim();
  if (s.isEmpty) return fallback;
  final limit = maxChars < 1 ? 1 : maxChars;
  final runes = s.runes.toList();
  final take = runes.length <= limit ? runes : runes.sublist(0, limit);
  return String.fromCharCodes(take).toUpperCase();
}

/// 工具卡折叠文案：单行灰字「已使用工具 N 次」。
/// - N <= 0（含负值等异常入参）→ '未使用工具'
/// - N == 1 → '已使用工具 1 次'
/// - N > 1 → '已使用工具 N 次'
String toolUsageLabel(int count) {
  if (count <= 0) return '未使用工具';
  return '已使用工具 $count 次';
}

/// 消息时间戳的精简显示（chat 模式气泡内小字）。
/// 输入任意时间戳字符串：'HH:mm' 原样返回；ISO8601 取时分；
/// 其余长度 >= 16 时取 [11,16) 段；完全不认识则返回空串（不显示）。
String compactTimestamp(String? raw) {
  final t = (raw ?? '').trim();
  if (t.isEmpty) return '';
  if (RegExp(r'^\d{1,2}:\d{2}$').hasMatch(t)) return t;
  final dt = DateTime.tryParse(t);
  if (dt != null) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
  if (t.length >= 16) return t.substring(11, 16);
  return '';
}

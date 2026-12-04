/// v4 审计批（第 106 批）：应用被杀后恢复会话——中断检测 + 启动目的地
/// + 上次会话 id 本地记录。纯服务层（无 Flutter UI 依赖），可纯 Dart 测试。
///
/// 设计边界（与既有实现对齐）：
/// - 中断判定复用后端 stream_journal 恢复出的 `interrupted: true` 标记
///   （v1.4.34 审计 R5，ChatMessage.interrupted / toPersistJson 往返保留），
///   以及「最后一条 user 无 assistant 收尾」这一更朴素的形态——被杀时机
///   不同，落库形态也不同：
///     ① 消息已 append（user 已落库）但 assistant 还没开始/没落库
///        → 最后一条是 user；
///     ② 流式增量已写 journal、assistant 半成品已恢复落库
///        → 最后一条 assistant 带 interrupted: true；
///     ③ 工具循环中（assistant(tool_calls) 已落库、tool 结果已回）
///        → 最后一条是 tool（或其后无 assistant 收尾的 assistant）。
///   三种都视为「生成中被中断」，续发目标统一是**该轮的用户消息**。
/// - 启动目的地（`general.startup_destination`）与续发弹窗完全独立：
///   前者决定进哪个会话，后者只在检测到中断时询问是否重发。
/// - last_conv_id 落本地偏好文件（与 PinnedConvs / 草稿文件同目录同模式，
///   静态缓存 + 尽力持久化，失败静默），测试用 [ResumeStore.docDirProvider]
///   注入临时目录。
library;

import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

/// 中断判定结果。
class ResumeInterrupt {
  /// 是否为「生成中被中断」（最后一条消息处于未完成生成形态）。
  final bool interrupted;

  /// 判定依据：'pending_user'（最后一条是 user）/
  /// 'interrupted_assistant'（assistant 带 interrupted 或工具循环中断）/
  /// ''（正常完成）。
  final String reason;

  /// 续发锚点：需重发的 user 消息在传入列表中的下标（-1 = 无锚点）。
  final int anchorIndex;

  /// 续发锚点的文本（= 该 user 消息内容；空串 = 无锚点，UI 不应弹窗）。
  final String anchorText;

  const ResumeInterrupt({
    required this.interrupted,
    this.reason = '',
    this.anchorIndex = -1,
    this.anchorText = '',
  });

  /// 正常完成（无中断）。
  static const ResumeInterrupt none = ResumeInterrupt(interrupted: false);

  @override
  String toString() => 'ResumeInterrupt(interrupted: $interrupted, '
      'reason: $reason, anchorIndex: $anchorIndex)';
}

/// 被杀恢复相关的纯函数集合。
class ResumeUi {
  ResumeUi._();

  /// 启动目的地档位：首页（现有默认行为——进最近会话）。
  static const String home = 'home';

  /// 启动目的地档位：上次会话（last_conv_id 指向的会话）。
  static const String lastSession = 'last';

  /// 设置值归一化：只认精确的 'last'（写入方也是字面量，不做大小写放宽，
  /// 免得 'LAST'/'Last' 这类非本程序写入的值产生歧义）；其余（含 null/
  /// 空/乱写）一律回落 'home'。
  static String normalizeStartup(String? value) {
    final s = (value ?? '').trim();
    return s == lastSession ? lastSession : home;
  }

  /// 消息 role 归一（容错 null / 非字符串）。
  static String _roleOf(Map<String, dynamic> m) =>
      (m['role'] ?? '').toString();

  /// 最后一条 user 消息下标（在 [0, end) 区间内查找；无则 -1）。
  static int lastUserIndex(List<Map<String, dynamic>> messages, [int? end]) {
    final stop = (end ?? messages.length).clamp(0, messages.length);
    for (var i = stop - 1; i >= 0; i--) {
      if (_roleOf(messages[i]) == 'user') return i;
    }
    return -1;
  }

  /// 中断判定：消息列表 → 是否处于「生成中被中断」形态 + 续发锚点。
  ///
  /// 判定顺序：
  ///   1. 空列表 → 正常（没什么可续的）。
  ///   2. 从末尾跳过 tool 消息，得到最后一条非 tool 消息：
  ///      - 全是 tool（无 user/assistant）→ 有 user 则按 pending_user 中断；
  ///        连 user 都没有 → 正常。
  ///      - role == 'user' → 中断（pending_user，锚点即该消息）；
  ///      - role == 'assistant' → 带 `interrupted: true`，或其后面跟过
  ///        tool 消息（工具循环未收尾）→ 中断（interrupted_assistant，
  ///        锚点 = 该 assistant 之前最近的 user）；
  ///        否则 → 正常完成。
  ///      - 其它 role → 正常（不臆测）。
  ///   3. 中断但找不到任何 user 锚点 → 回落正常（宁可零打扰，也不弹
  ///      一个「继续发送」按下去什么都不会发生的空弹窗）。
  static ResumeInterrupt detectInterrupt(List<Map<String, dynamic>> messages) {
    if (messages.isEmpty) return ResumeInterrupt.none;

    var i = messages.length - 1;
    var sawTool = false;
    while (i >= 0 && _roleOf(messages[i]) == 'tool') {
      sawTool = true;
      i--;
    }

    if (i < 0) {
      // 只有 tool 消息：无 assistant 收尾，但也没有 user 可重发
      final u = lastUserIndex(messages);
      if (u < 0) return ResumeInterrupt.none;
      return ResumeInterrupt(
        interrupted: true,
        reason: 'pending_user',
        anchorIndex: u,
        anchorText: (messages[u]['content'] ?? '').toString(),
      );
    }

    final role = _roleOf(messages[i]);

    if (role == 'user') {
      return ResumeInterrupt(
        interrupted: true,
        reason: 'pending_user',
        anchorIndex: i,
        anchorText: (messages[i]['content'] ?? '').toString(),
      );
    }

    if (role == 'assistant') {
      final flagged = messages[i]['interrupted'] == true;
      if (flagged || sawTool) {
        final u = lastUserIndex(messages, i);
        if (u < 0) return ResumeInterrupt.none;
        return ResumeInterrupt(
          interrupted: true,
          reason: 'interrupted_assistant',
          anchorIndex: u,
          anchorText: (messages[u]['content'] ?? '').toString(),
        );
      }
      return ResumeInterrupt.none;
    }

    return ResumeInterrupt.none;
  }

  /// 启动目的地判定：设置档位 + 上次会话 id + 现有会话 id 列表
  /// → 启动后应打开的会话 id（'' = 没有可用会话）。
  ///
  /// - 'last' 且 lastConvId 非空且仍存在于列表 → lastConvId；
  /// - 其余情况（含 'home'、last_conv_id 缺失/已删除）→ 列表首个（最近会话）；
  /// - 列表为空 → ''（由调用方保持新建态）。
  static String resolveStartupConv(
      String? setting, String? lastConvId, List<String> convIds) {
    if (convIds.isEmpty) return '';
    if (normalizeStartup(setting) == lastSession) {
      final id = (lastConvId ?? '').trim();
      if (id.isNotEmpty && convIds.contains(id)) return id;
    }
    return convIds.first;
  }
}

/// 上次会话 id 本地记录（agn_shell_settings.json 同目录独立文件，
/// 模式对齐 PinnedConvs / 草稿文件：静态缓存 + 尽力持久化，失败静默）。
class ResumeStore {
  ResumeStore._();
  static const String _fileName = 'agn_shell_resume.json';
  /// 静态缓存：null = 尚未读盘。
  static String? _cache;
  /// v5 审计 P2-37：上次使用模型 id 缓存（null = 尚未读盘）。
  static String? _lastModelCache;
  /// v5 P2-17：续发弹窗「不再询问」缓存（null = 尚未读盘）。
  static bool? _noPromptCache;
  static File? _file;

  /// 注入式文档目录获取（测试用）；null = 走 path_provider。
  static String? Function()? docDirProvider;

  static Future<File?> _docFile() async {
    try {
      if (docDirProvider != null) {
        final dir = docDirProvider!();
        return dir == null ? null : File('$dir/$_fileName');
      }
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/$_fileName');
    } catch (_) {
      return null;
    }
  }

  /// 读取上次会话 id（无记录/损坏 → ''）。
  static Future<String> loadLastConvId() async {
    await _ensureLoaded();
    return _cache ?? '';
  }
  /// 记录上次会话 id（切会话时更新；空串 = 清除记录）。
  /// v5 审计 P2-37：写入改为合并持久化（_persist 保留 last_model_id，
  /// 旧实现整 map 覆盖会互相清零）。
  static Future<void> saveLastConvId(String id) async {
    final next = id.trim();
    if (_cache == next) return;
    _cache = next;
    await _persist();
  }
  /// v5 审计 P2-37：单文件两字段（last_conv_id / last_model_id）——
  /// 读合并（一次读盘填充两缓存）、写合并（保留对方字段）。
  static Future<void> _ensureLoaded() async {
    if (_cache != null && _lastModelCache != null) return;
    final f = _file ?? await _docFile();
    _file = f;
    try {
      if (f != null && f.existsSync()) {
        final j = jsonDecode(f.readAsStringSync());
        if (j is Map) {
          if (_cache == null && j['last_conv_id'] != null) {
            _cache = j['last_conv_id'].toString();
          }
          if (_lastModelCache == null && j['last_model_id'] != null) {
            _lastModelCache = j['last_model_id'].toString();
          }
        }
      }
    } catch (_) {}
    _cache ??= '';
    _lastModelCache ??= '';
  }
  static Future<void> _persist() async {
    try {
      final f = _file ?? await _docFile();
      _file = f;
      f?.writeAsStringSync(jsonEncode({
        'last_conv_id': _cache ?? '',
        'last_model_id': _lastModelCache ?? '',
      }));
    } catch (_) {}
  }
  /// v5 审计 P2-37：读取上次使用模型 id（'last' 策略的数据源；
  /// 无记录/损坏 → ''）。
  static Future<String> loadLastModelId() async {
    await _ensureLoaded();
    return _lastModelCache ?? '';
  }
  /// 记录上次使用模型 id（发送/切换模型时更新；空串 = 清除记录）。
  static Future<void> saveLastModelId(String id) async {
    final next = id.trim();
    if (_lastModelCache == next) return;
    _lastModelCache = next;
    await _persist();
  }
  /// v5 P2-17：续发弹窗「不再询问」——跨启动持久化（false = 每次都问）。
  /// 与 last_conv_id 同文件（agn_shell_resume.json），读缺省 false。
  static Future<bool> loadNoResumePrompt() async {
    if (_noPromptCache != null) return _noPromptCache!;
    final f = _file ?? await _docFile();
    _file = f;
    try {
      if (f != null && f.existsSync()) {
        final j = jsonDecode(f.readAsStringSync());
        if (j is Map && j['no_resume_prompt'] != null) {
          _noPromptCache = j['no_resume_prompt'] == true;
          return _noPromptCache!;
        }
      }
    } catch (_) {}
    _noPromptCache = false;
    return _noPromptCache!;
  }
  /// v5 P2-17：记录「不再询问」（true = 之后启动不再弹续发确认）。
  static Future<void> saveNoResumePrompt(bool v) async {
    if (_noPromptCache == v) return;
    _noPromptCache = v;
    try {
      final f = _file ?? await _docFile();
      _file = f;
      if (f != null && f.existsSync()) {
        final j = jsonDecode(f.readAsStringSync());
        final m = j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
        m['no_resume_prompt'] = v;
        f.writeAsStringSync(jsonEncode(m));
      } else {
        f?.writeAsStringSync(jsonEncode({'no_resume_prompt': v}));
      }
    } catch (_) {}
  }
  /// 测试用：清空静态缓存（同一进程内多次 round-trip 需要重新读盘）。
  static void debugResetCache() {
    _cache = null;
    _lastModelCache = null;
    _file = null;
    _noPromptCache = null;
  }
}

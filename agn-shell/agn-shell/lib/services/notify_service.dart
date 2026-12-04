/// v4 需求清单 12-D（第一百零七批）：通知 / 提醒系统 —— Dart 侧封装。
///
/// 分三层（外层只会「读结果」，判据全在可单测的纯函数里）：
///   1) 纯函数层（本文件前半）：四类通知标题/正文/深链构造、前台抑制判定、
///      提醒下次触发时刻计算、开关键归一化。全部无副作用、可离线单测。
///   2) 通道层（`NotifyChannel`）：`agn/notify` MethodChannel。
///      - send(kind,title,body,convId)：四类系统通知（Kotlin NotifyBridge）
///      - schedule/cancel/list：本地提醒（AlarmManager + SharedPreferences）
///      - permission()：通知权限 + 原生侧前台状态（只读）
///      插件缺失（测试/桌面）时 MissingPluginException 静默降级，绝不抛异常。
///   3) 语义层（`AgentNotify`）：把生成完成 / 出错 / 确认卡 / 反问
///      四种业务事件翻译成通知，并叠加用户开关（config.notify.*）。
///
/// 如实边界：
/// - 前台抑制双保险：Dart 侧 `shouldSuppress`（用 WidgetsBinding 生命周期）
///   先判一次，Kotlin 侧 onResume/onPause 的 isAppForeground 再判一次；
///   任一侧判定为前台即抑制，绝不在用户看着屏幕时弹横幅。
/// - 通知通道异常/权限未授予时如实返回 ok:false，绝不伪造「已发送」。
library;

import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;

// ============================================================================
// 一、纯函数层
// ============================================================================

/// 四类通知（对齐 dsh-go 语义）。
enum NotifyKind { done, error, confirm, question }

extension NotifyKindX on NotifyKind {
  /// 通道/配置键用的短名（Kotlin NotifyBridge.channelOf 认这四个值）。
  String get wire => switch (this) {
        NotifyKind.done => 'done',
        NotifyKind.error => 'error',
        NotifyKind.confirm => 'confirm',
        NotifyKind.question => 'question',
      };

  /// 设置页开关键（config.notify.<key>，默认 true）。
  String get settingKey => 'notify_$wire';

  /// 人类可读类别名（通知标题前缀 / 设置页文案）。
  String get label => switch (this) {
        NotifyKind.done => '生成完成',
        NotifyKind.error => '生成出错',
        NotifyKind.confirm => '等待确认',
        NotifyKind.question => '等待回答',
      };
}

/// 短名 → 枚举（未知值回落 done，绝不抛异常）。
NotifyKind parseNotifyKind(String? wire) {
  switch ((wire ?? '').trim().toLowerCase()) {
    case 'error':
      return NotifyKind.error;
    case 'confirm':
      return NotifyKind.confirm;
    case 'question':
      return NotifyKind.question;
    default:
      return NotifyKind.done;
  }
}

/// 一条待发通知的内容（纯数据，便于断言）。
class NotifyPayload {
  final NotifyKind kind;
  final String title;
  final String body;
  final String convId;

  const NotifyPayload({
    required this.kind,
    required this.title,
    required this.body,
    this.convId = '',
  });

  @override
  String toString() => 'NotifyPayload(${kind.wire}, $title, $body, $convId)';
}

/// 正文裁剪：[maxLen] 字符后加省略号；空白压成单空格（通知栏不换行）。
String trimNotifyBody(String text, {int maxLen = 120}) {
  final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (flat.isEmpty) return '';
  if (flat.length <= maxLen) return flat;
  return '${flat.substring(0, maxLen)}…';
}

/// 从 Markdown 回复里抽一句「预览」（通知正文用）：
/// 去代码块 / 标题井号 / 强调符号 / 列表标记 / 链接尾巴，取首个非空段落。
String notifyPreview(String markdown, {int maxLen = 100}) {
  var s = markdown;
  // 代码围栏整段删除（通知里贴代码没有意义）
  s = s.replaceAll(RegExp(r'```[\s\S]*?```', multiLine: true), ' ');
  // 行内代码保留内容、去反引号
  s = s.replaceAll('`', '');
  // 图片整条删除；链接保留文字
  s = s.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), ' ');
  s = s.replaceAllMapped(
      RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1) ?? '');
  // 标题井号 / 列表标记 / 引用符 / 强调符号
  s = s.replaceAll(RegExp(r'^\s{0,3}#{1,6}\s*', multiLine: true), '');
  s = s.replaceAll(RegExp(r'^\s{0,3}[-*+>]\s+', multiLine: true), '');
  s = s.replaceAll(RegExp(r'(\*\*|__|\*|_|~~)'), '');
  return trimNotifyBody(s, maxLen: maxLen);
}

/// 四类通知的内容构造（纯函数：同一个业务事件 → 稳定的标题/正文）。
///
/// - [convTitle]：会话标题（空则回落「AGN」），用于多会话并行时区分来源。
/// - [detail]：事件细节（错误信息 / 工具名 / 反问文本 / 回复正文）。
NotifyPayload buildNotifyPayload({
  required NotifyKind kind,
  String convTitle = '',
  String convId = '',
  String detail = '',
  int errorCount = 0,
  String titleOverride = '',
}) {
  final who = convTitle.trim().isEmpty ? 'AGN' : convTitle.trim();
  // v5 P2-25：titleOverride 非空时替换默认标题尾部文案（前缀「会话名 ·」保留）
  String t(String normal) =>
      titleOverride.isEmpty ? normal : '$who · $titleOverride';
  switch (kind) {
    case NotifyKind.done:
      return NotifyPayload(
        kind: kind,
        title: t('$who · 回复完成'),
        body: notifyPreview(detail).isEmpty ? '回复已生成，点击查看' : notifyPreview(detail),
        convId: convId,
      );
    case NotifyKind.error:
      final why = trimNotifyBody(detail, maxLen: 100);
      return NotifyPayload(
        kind: kind,
        title: '$who · 生成出错',
        body: why.isEmpty ? '生成失败，点击回到会话查看详情' : why,
        convId: convId,
      );
    case NotifyKind.confirm:
      final tool = trimNotifyBody(detail, maxLen: 40);
      return NotifyPayload(
        kind: kind,
        title: '$who · 等待你确认',
        body: tool.isEmpty ? '有操作等待授权，点击前往确认' : '待确认操作：$tool',
        convId: convId,
      );
    case NotifyKind.question:
      final q = trimNotifyBody(detail, maxLen: 100);
      return NotifyPayload(
        kind: kind,
        title: '$who · 等你回答',
        body: q.isEmpty ? 'AI 提了个问题，点击前往回答' : q,
        convId: convId,
      );
  }
}

/// 深链 URI（与 Kotlin AgnWidget / NotifyBridge 同款协议）。
/// 空 convId 返回空串（调用方据此不发 contentIntent）。
String conversationDeepLink(String convId) =>
    convId.trim().isEmpty ? '' : 'agn://conversation/${convId.trim()}';

/// 从深链 URI 反解会话 id（通知点击回归测试 / 调试用）。
String convIdFromDeepLink(String uri) {
  const prefix = 'agn://conversation/';
  if (!uri.startsWith(prefix)) return '';
  final id = uri.substring(prefix.length);
  if (id.isEmpty || id.contains('/')) return '';
  return id;
}

/// 应用当前是否在前台（AppLifecycleState 口径）。
///
/// `resumed` 之外一律视为「不在前台，可以弹通知」——这样即使 Flutter 尚未
/// 收到第一个生命周期事件（null），宁可发通知也不漏掉提醒（消息不丢失
/// 优先于少打扰）；Kotlin 侧 onResume/onPause 的同名判定做二次校验。
bool appInForeground(AppLifecycleState? state) {
  if (state == null) return false;
  return state == AppLifecycleState.resumed;
}

/// 前台抑制判定（纯函数，Dart 侧前置门）。
///
/// [suppressInForeground] = 用户设置「前台时静默」（默认 true）。
/// [force] = 提醒/用户主动要求（绕过抑制）。
bool shouldSuppressNotify({
  required bool suppressInForeground,
  required bool inForeground,
  bool force = false,
}) {
  if (force) return false;
  return suppressInForeground && inForeground;
}

/// 单类通知开关是否开启（config.notify.<key>，缺省 = 开启）。
bool notifyKindEnabled(Map<String, dynamic>? notifyCfg, NotifyKind kind) {
  if (notifyCfg == null) return true;
  final v = notifyCfg[kind.settingKey];
  if (v == null) return true; // 默认全开
  return v != false;
}

/// 设置页读取：通知配置归一化（缺项补默认 true，未知键丢弃）。
/// 输入可以是 config 的 `notify` 子表，也可以是整个 config（自动取子表）。
Map<String, dynamic> normalizeNotifyConfig(Map<String, dynamic>? cfg) {
  Map<String, dynamic>? src = cfg;
  if (src != null && src['notify'] is Map) {
    src = Map<String, dynamic>.from(src['notify'] as Map);
  }
  final out = <String, dynamic>{};
  for (final k in NotifyKind.values) {
    final v = src?[k.settingKey];
    out[k.settingKey] = v == null ? true : v != false;
  }
  // 前台抑制开关（设置页说明项；默认开启）
  final sup = src?['suppress_foreground'];
  out['suppress_foreground'] = sup == null ? true : sup != false;
  return out;
}

/// 提醒重复规则。
enum ReminderRepeat { once, daily }

extension ReminderRepeatX on ReminderRepeat {
  String get wire => this == ReminderRepeat.daily ? 'daily' : 'once';
  String get label => this == ReminderRepeat.daily ? '每天' : '一次';
}

ReminderRepeat parseReminderRepeat(String? wire) =>
    (wire ?? '').trim().toLowerCase() == 'daily'
        ? ReminderRepeat.daily
        : ReminderRepeat.once;

/// 提醒下次触发时刻（纯函数）。
///
/// - [repeat] = once：原样返回 [at]（已过期则返回 at 本身，由调用方决定
///   是否「立即触发」还是「提示用户改时间」——本函数不擅自改用户设定）。
/// - [repeat] = daily：以 [at] 的「时:分」为基准，从 [now] 起找下一个
///   严格大于 now 的同一时刻（今天未到 → 今天；已过 → 明天）。
DateTime nextReminderAt({
  required DateTime at,
  required DateTime now,
  required ReminderRepeat repeat,
}) {
  if (repeat == ReminderRepeat.once) return at;
  var next = DateTime(now.year, now.month, now.day, at.hour, at.minute);
  if (!next.isAfter(now)) {
    next = next.add(const Duration(days: 1));
  }
  return next;
}

/// 提醒是否已过期（once 型到点后不再排；UI 可标「已过期」）。
bool reminderExpired({
  required DateTime at,
  required DateTime now,
  required ReminderRepeat repeat,
}) {
  if (repeat == ReminderRepeat.daily) return false;
  return !at.isAfter(now);
}

/// 提醒 id 生成（时间戳 + 标题散列，本地唯一即可）。
String newReminderId({required DateTime at, String seed = ''}) {
  final base = 'r${at.millisecondsSinceEpoch}';
  if (seed.trim().isEmpty) return base;
  var h = 0;
  for (final c in seed.codeUnits) {
    h = (h * 31 + c) & 0x7FFFFFFF;
  }
  return '$base-$h';
}

/// 一条本地提醒（与 Kotlin 侧 SharedPreferences JSON 一一对应）。
class LocalReminder {
  final String id;
  final String title;
  final String body;
  final DateTime at;
  final ReminderRepeat repeat;

  const LocalReminder({
    required this.id,
    required this.title,
    required this.body,
    required this.at,
    required this.repeat,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'body': body,
        'at_ms': at.millisecondsSinceEpoch,
        'repeat': repeat.wire,
      };

  /// 容错解析（缺 id/时间非法的条目丢弃 → 返回 null，绝不抛异常）。
  static LocalReminder? tryParse(dynamic raw) {
    if (raw is! Map) return null;
    final id = (raw['id'] ?? '').toString().trim();
    final ms = (raw['at_ms'] is num)
        ? (raw['at_ms'] as num).toInt()
        : int.tryParse((raw['at_ms'] ?? '').toString()) ?? 0;
    if (id.isEmpty || ms <= 0) return null;
    return LocalReminder(
      id: id,
      title: (raw['title'] ?? '').toString(),
      body: (raw['body'] ?? '').toString(),
      at: DateTime.fromMillisecondsSinceEpoch(ms),
      repeat: parseReminderRepeat((raw['repeat'] ?? '').toString()),
    );
  }
}

/// 提醒列表排序：按触发时刻升序（过期 once 项排在末尾，一眼能看到没排上）。
List<LocalReminder> sortReminders(List<LocalReminder> items, DateTime now) {
  final list = List<LocalReminder>.of(items);
  list.sort((a, b) {
    final ae = reminderExpired(at: a.at, now: now, repeat: a.repeat);
    final be = reminderExpired(at: b.at, now: now, repeat: b.repeat);
    if (ae != be) return ae ? 1 : -1; // 未过期在前
    return a.at.compareTo(b.at);
  });
  return list;
}

// ============================================================================
// 二、通道层
// ============================================================================

/// `agn/notify` 通道封装（Kotlin NotifyBridge）。
/// 所有方法对 MissingPluginException / 任意异常静默降级为「不可用」结果。
class NotifyChannel {
  static const MethodChannel _ch = MethodChannel('agn/notify');

  /// 静态可注入调用（测试桩用；默认走真实通道）。
  static Future<Map<String, dynamic>> Function(
      String method, Map<String, dynamic> args)? callOverride;

  static Future<Map<String, dynamic>> _call(
      String method, Map<String, dynamic> args) async {
    final override = callOverride;
    if (override != null) {
      try {
        return await override(method, args);
      } catch (e) {
        return <String, dynamic>{'ok': false, 'error': e.toString()};
      }
    }
    try {
      final r = await _ch.invokeMethod<dynamic>(method, args);
      if (r is Map) return Map<String, dynamic>.from(r);
      if (r is bool) return <String, dynamic>{'ok': r};
      return <String, dynamic>{'ok': false, 'error': 'invalid_channel_result'};
    } on MissingPluginException {
      return <String, dynamic>{'ok': false, 'error': 'channel_unavailable'};
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': e.toString()};
    }
  }

  /// 查询通知权限 + 原生侧前台状态（只读，不弹任何框）。
  static Future<Map<String, dynamic>> permission() => _call('permission', {});

  /// 发一条通知。返回 {ok, kind, channel, suppressed?, needsPermission?}。
  static Future<Map<String, dynamic>> send({
    required NotifyKind kind,
    required String title,
    required String body,
    String convId = '',
    bool force = false,
  }) =>
      _call('send', <String, dynamic>{
        'kind': kind.wire,
        'title': title,
        'body': body,
        'conv_id': convId,
        'force': force,
      });

  /// 排一条本地提醒（同时写盘，重启后仍可见）。
  static Future<Map<String, dynamic>> schedule(LocalReminder r) =>
      _call('schedule', r.toJson());

  static Future<Map<String, dynamic>> cancel(String id) =>
      _call('cancel', <String, dynamic>{'id': id});

  /// 读提醒列表（Kotlin 侧 SharedPreferences）。
  static Future<List<LocalReminder>> list() async {
    final r = await _call('list', <String, dynamic>{});
    if (r['ok'] != true) return <LocalReminder>[];
    final items = r['items'];
    if (items is! List) return <LocalReminder>[];
    final out = <LocalReminder>[];
    for (final it in items) {
      final parsed = LocalReminder.tryParse(it);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }
}

// ============================================================================
// 三、语义层：业务事件 → 通知
// ============================================================================

/// 业务事件通知入口（main_screen / extras 页调用）。
///
/// 全部为 fire-and-forget（不 await、不抛异常），保证通知链任何失败都不会
/// 影响聊天主流程（与 FgServiceChannel 同口径）。
class AgentNotify {
  AgentNotify._();
  /// 用户「通知」设置快照（由 main_screen 从 config 同步；null = 默认全开）。
  static Map<String, dynamic>? settings;
  /// Flutter 生命周期状态（由 main_screen 的 didChangeAppLifecycleState 写入）。
  static AppLifecycleState? lifecycleState;
  /// v5 P1-6b：当前正在查看的会话 id（main_screen 切换会话时写入）。
  /// 前台细分路由（dsh-go viewed 判定）：事件属于当前会话 → 静默
  /// （用户正在看，无需提示）；属于其他会话 → 前台也提示（横幅/通知）。
  static String? currentConvId;
  /// v5 P1-6b：更新当前查看会话（null = 无会话/嵌入模式）。
  static void updateCurrentConvId(String? id) => currentConvId = id;
  /// v5 P1-6b：事件会话是否正在被查看（正在看 → 前台不提示）。
  static bool isViewedConv(String convId) =>
      convId.isNotEmpty && currentConvId == convId;

  /// 更新设置快照（main_screen 在 config 变更时调用）。
  static void updateSettings(Map<String, dynamic>? cfg) {
    settings = cfg == null ? null : normalizeNotifyConfig(cfg);
  }

  /// 当前是否该抑制（纯函数判定 + 用户开关）。
  ///
  /// v5 P1-6b：[viewedConvId] 非空且等于当前查看会话 → 不抑制（返回
  /// false）？不对——**正在看的会话**在 App 前台时用户看得到事件本身
  ///（气泡/卡片实时渲染），系统通知反而打扰 → suppressed 返回 true。
  /// 非当前会话的事件（B 会话在后台跑、用户在看 A）→ 前台也提示（不再
  /// 一刀切抑制），由调用方走应用内横幅或系统通知。
  static bool suppressed({bool force = false, String? viewedConvId}) {
    final cfg = settings;
    final suppress = cfg?['suppress_foreground'] != false;
    if (force) return false;
    // v5 P1-6b：正在看的会话 → 前台抑制（用户已实时看到事件本身）；
    // 后台 → 照常走用户开关（看不到内容时通知仍有意义）。
    if (viewedConvId != null && isViewedConv(viewedConvId)) {
      return shouldSuppressNotify(
        suppressInForeground: suppress,
        inForeground: appInForeground(lifecycleState),
        force: false,
      );
    }
    // v5 P1-6b：非当前会话 → 前台不再一刀切抑制（B 会话后台跑、用户在
    // 看 A → 横幅/通知提示仍有价值）。
    if (viewedConvId != null) {
      return false;
    }
    return shouldSuppressNotify(
      suppressInForeground: suppress,
      inForeground: appInForeground(lifecycleState),
      force: force,
    );
  }

  /// 发四类通知（受单类开关 + 前台抑制约束）。
  ///
  /// 返回 false = 未发送（开关关闭 / 前台抑制 / 通道不可用），调用方无需补偿。
  /// [titleOverride]：v5 P2-25——outcome 分流时覆盖默认标题（如「回复完成
  /// （长度上限截断）」），空串 = 不覆盖。
  static Future<bool> notify({
    required NotifyKind kind,
    String convTitle = '',
    String convId = '',
    String detail = '',
    bool force = false,
    String titleOverride = '',
  }) async {
    if (!notifyKindEnabled(settings, kind)) return false;
    if (suppressed(force: force, viewedConvId: convId)) return false;
    final p = buildNotifyPayload(
      kind: kind,
      convTitle: convTitle,
      convId: convId,
      detail: detail,
      titleOverride: titleOverride,
    );
    final r = await NotifyChannel.send(
      kind: kind,
      title: p.title,
      body: p.body,
      convId: p.convId,
      force: force,
    );
    return r['ok'] == true;
  }

  /// v5 P2-25：done 通知按 outcome 分流文案（服务端 done 事件带三态：
  /// 'done' 正常完成 / 'max_tokens' 截断 / 'interrupted' 上游断流）。
  /// 缺省 'done' —— 既有调用点（含提醒触发 reminderFire 走 sendRaw）零变化。
  static String doneOutcomeTitleSuffix(String outcome) {
    switch (outcome) {
      case 'max_tokens':
        return '回复完成（长度上限截断）';
      case 'interrupted':
        return '回复完成（连接中断，内容可能不完整）';
      default:
        return '回复完成';
    }
  }
  /// 生成完成 → done 通知（正文取回复首段预览）。
  /// [outcome]：v5 P2-25 服务端三态（done/max_tokens/interrupted），缺省 done。
  static Future<bool> generationDone({
    String convTitle = '',
    String convId = '',
    String reply = '',
    String outcome = 'done',
  }) {
    final titleSuffix = doneOutcomeTitleSuffix(outcome);
    if (outcome == 'done') {
      return notify(
        kind: NotifyKind.done,
        convTitle: convTitle,
        convId: convId,
        detail: reply,
      );
    }
    // max_tokens / interrupted：通知正文前缀标注（preview 仍给回复首段）
    return notify(
      kind: NotifyKind.done,
      convTitle: convTitle,
      convId: convId,
      detail: reply,
      titleOverride: titleSuffix,
    );
  }

  /// 生成出错 → error 通知。
  static Future<bool> generationError({
    String convTitle = '',
    String convId = '',
    String message = '',
  }) =>
      notify(
        kind: NotifyKind.error,
        convTitle: convTitle,
        convId: convId,
        detail: message,
      );

  /// 工具确认卡出现 → confirm 通知（[tool] 为待确认工具名）。
  static Future<bool> toolConfirm({
    String convTitle = '',
    String convId = '',
    String tool = '',
  }) =>
      notify(
        kind: NotifyKind.confirm,
        convTitle: convTitle,
        convId: convId,
        detail: tool,
        // 确认卡有超时（默认 30s），值班时必须能立刻看到——不受前台抑制，
        // 但用户仍可在设置里关掉 confirm 类（开关优先级高于 force 语义）。
        force: true,
      );

  /// AI 反问等待用户 → question 通知。
  static Future<bool> askUser({
    String convTitle = '',
    String convId = '',
    String question = '',
  }) =>
      notify(
        kind: NotifyKind.question,
        convTitle: convTitle,
        convId: convId,
        detail: question,
        force: true,
      );

  /// 本地提醒到点：直接用用户标题发一条通知（不套会话前缀）。
  /// 定时本身由 Kotlin AlarmManager 负责；这里只服务「立即提醒」场景。
  static Future<bool> reminderFire({
    required String title,
    required String body,
  }) =>
      sendRaw(
        kind: NotifyKind.done,
        title: title.trim().isEmpty ? 'AGN 提醒' : title,
        body: body,
      );

  /// 直接发一条自定义通知（提醒到点用，标题不套会话前缀）。
  static Future<bool> sendRaw({
    required NotifyKind kind,
    required String title,
    required String body,
    String convId = '',
    bool force = true,
  }) async {
    final r = await NotifyChannel.send(
      kind: kind,
      title: title,
      body: trimNotifyBody(body, maxLen: 200),
      convId: convId,
      force: force,
    );
    return r['ok'] == true;
  }
}

/// 从后端事件 data 里提取「会话标题」（多个可能字段名都兼容，空则空串）。
String convTitleOf(Map<String, dynamic> data, String fallback) {
  for (final k in const <String>['conv_title', 'conversation_title', 'title']) {
    final v = (data[k] ?? '').toString().trim();
    if (v.isNotEmpty) return v;
  }
  return fallback;
}

/// 提醒列表 → JSON（调试/测试断言用，与 Kotlin 存储格式同构）。
String remindersToJson(List<LocalReminder> items) =>
    jsonEncode(items.map((e) => e.toJson()).toList());

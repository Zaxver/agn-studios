/// v1.4.34 审计 M4：三方迁移导入器（Chatbox / CherryStudio / DeepSeek 官方 App）。
///
/// 断点（审计 v2 报告 §M.4）：AGN 无任何外部会话历史迁移能力——用户从
/// Chatbox / CherryStudio / DeepSeek 官方 App 导出的会话 JSON 无法搬进 AGN。
///
/// 与既有 `importer.dart`（宽松容错、逐条跳过、绝不抛异常）刻意分层：
/// 本模块是**严格校验**层——结构非法/关键字段缺失一律抛 [FormatException]
/// 并写明原因（哪个数组、第几项、哪个字段），让上层 REST 能如实 400 而不是
/// 「静默导入 0 条」；真正的落库（建会话 / 写消息 / 逐条错误收集）由调用方
/// （`api_v1428.dart` 的 POST /api/import/sessions）负责。
///
/// 上游导出格式（按真实导出文件字段核对）：
///  - Chatbox：`{sessions: [{id, topic, messages: [{role, content}]}]}`
///    （旧版导出把标题叫 `name`，一并兼容）；
///  - CherryStudio：`{chats: [...]}` 或 `{conversations: [...]}`，也可为
///    `{topics: [...]}`；每项标题字段 title / name / topic / topicName，
///    消息仍在 `messages[]`；
///  - DeepSeek 官方 App（SQLite 表导出）：`chat_sessions: [{id, title, ...}]`
///    + `chat_messages: [{session_id, role, content, ...}]` 两张平表，需按
///    `session_id` 分组还原会话。
///
/// 统一输出：`List<Map<String, dynamic>>`，每项 `{title, messages:
/// [{role, content}]}`（role 归一化为 user/assistant/system；正文原样保留，
/// 时间戳按导入时刻补齐——上游时间字段格式三家互不相同，不伪造精度）。
///
/// 纯 Dart、零 IO / 零网络依赖，可离线完整验证。
library;

/// 支持的显式格式名（`auto` 由 [detectFormat] 自动判定，不在本表内）。
const List<String> kMigrationFormats = <String>[
  'chatbox',
  'cherry_studio',
  'deepseek',
];

/// JSON 字符串形态的最大长度（8 MiB，防误把超大文件塞进请求体）。
const int kMaxImportJsonChars = 8 * 1024 * 1024;

/// AGN role 白名单归一（未知 role 归 `system`，绝不因为角色名不认识就丢内容）。
String normalizeImportRole(String role) {
  switch (role.trim().toLowerCase()) {
    case 'user':
    case 'human':
    case 'prompt':
      return 'user';
    case 'assistant':
    case 'ai':
    case 'model':
    case 'bot':
    case 'completion':
      return 'assistant';
    case 'system':
    case 'developer':
      return 'system';
    default:
      return 'system';
  }
}

/// 自动识别导出格式：`sessions` → chatbox；`chats`/`conversations`(可选
/// `topics`) → cherry_studio；`chat_sessions`/`chat_messages` → deepseek。
///
/// 识别不出 → [FormatException]（消息列出已探测的字段名与支持格式）。
String detectFormat(Map<dynamic, dynamic> data) {
  if (data['sessions'] is List) return 'chatbox';
  if (data['chats'] is List ||
      data['conversations'] is List ||
      data['topics'] is List) {
    return 'cherry_studio';
  }
  if (data['chat_sessions'] is List || data['chat_messages'] is List) {
    return 'deepseek';
  }
  final keys = data.keys.map((k) => k.toString()).take(12).join(', ');
  throw FormatException(
      '无法识别导出格式：顶层未找到 sessions / chats / conversations / '
      'chat_sessions 任一数组字段（实际顶层键: [$keys]；'
      '支持 chatbox / cherry_studio / deepseek）');
}

/// 按格式分发解析（`auto` 先经 [detectFormat] 判定，格式名大小写/下划线
/// 与连字符都不敏感：cherry_studio == cherrystudio == cherry-studio）。
List<Map<String, dynamic>> parseSessions(String format, Map<dynamic, dynamic> data) {
  final f = format.trim().toLowerCase().replaceAll('-', '_');
  switch (f) {
    case 'chatbox':
      return parseChatbox(data);
    case 'cherry_studio':
    case 'cherrystudio':
    case 'cherry':
      return parseCherryStudio(data);
    case 'deepseek':
      return parseDeepSeek(data);
    case 'auto':
      return parseSessions(detectFormat(data), data);
    default:
      throw FormatException(
          '不支持的导入格式: $format（支持 chatbox / cherry_studio / deepseek / auto）');
  }
}

// ==================== Chatbox ====================

/// Chatbox 导出：`sessions[]`，每项 `{id, topic, messages: [{role, content}]}`。
List<Map<String, dynamic>> parseChatbox(Map<dynamic, dynamic> data) {
  final raw = _requireList(data, 'sessions', 'chatbox');
  return _mapSessionList(
    raw,
    format: 'chatbox',
    listKey: 'sessions',
    titleKeys: const <String>['topic', 'name', 'title'],
  );
}

// ==================== CherryStudio ====================

/// CherryStudio 导出：`chats[]` / `conversations[]`（兼容 `topics[]`），
/// 每项 `title` / `name` + `messages[]`。
List<Map<String, dynamic>> parseCherryStudio(Map<dynamic, dynamic> data) {
  final field = data['chats'] is List
      ? 'chats'
      : (data['conversations'] is List
          ? 'conversations'
          : (data['topics'] is List ? 'topics' : ''));
  if (field.isEmpty) {
    throw FormatException(
        'cherry_studio：顶层缺少 chats / conversations 数组（topics 亦未提供；'
        '实际顶层键: [${data.keys.map((k) => k.toString()).take(12).join(', ')}]）');
  }
  return _mapSessionList(
    data[field] as List<dynamic>,
    format: 'cherry_studio',
    listKey: field,
    titleKeys: const <String>['title', 'name', 'topic', 'topicName'],
  );
}

// ==================== DeepSeek 官方 App（两表导出） ====================

/// DeepSeek 导出：`chat_sessions[]`（会话表）+ `chat_messages[]`（消息平表，
/// 带 `session_id`）。按 `session_id` 分组还原会话，会话顺序沿用
/// `chat_sessions` 顺序，组内消息顺序沿用 `chat_messages` 原顺序。
///
/// 找不到归属会话的 `session_id`（引用悬空）不会丢数据：单独收拢为一条
/// 「未关联会话（<session_id>）」条目，由上层如实计数。
List<Map<String, dynamic>> parseDeepSeek(Map<dynamic, dynamic> data) {
  final sessions = _requireList(data, 'chat_sessions', 'deepseek');
  final messages = _requireList(data, 'chat_messages', 'deepseek');

  final order = <String>[];
  final titles = <String, String>{};
  for (var i = 0; i < sessions.length; i++) {
    final s = sessions[i];
    if (s is! Map) {
      throw FormatException(
          'deepseek：chat_sessions[$i] 应为对象，实际为 ${_typeName(s)}');
    }
    final id = _firstText(s, const <String>['id', 'session_id', 'chat_session_id']);
    if (id.isEmpty) {
      throw FormatException('deepseek：chat_sessions[$i] 缺少 id / session_id 字段');
    }
    if (!titles.containsKey(id)) {
      order.add(id);
      titles[id] =
          _firstText(s, const <String>['title', 'name', 'topic', 'system_prompt']);
    }
  }

  final grouped = <String, List<Map<String, dynamic>>>{};
  for (var j = 0; j < messages.length; j++) {
    final m = messages[j];
    if (m is! Map) {
      throw FormatException(
          'deepseek：chat_messages[$j] 应为对象，实际为 ${_typeName(m)}');
    }
    final sid =
        _firstText(m, const <String>['session_id', 'chat_session_id', 'sessionId']);
    if (sid.isEmpty) {
      throw FormatException(
          'deepseek：chat_messages[$j] 缺少 session_id 字段（无法归属会话）');
    }
    grouped.putIfAbsent(sid, () => <Map<String, dynamic>>[]).add(
          _mapMessage(m, format: 'deepseek', listKey: 'chat_messages', index: j),
        );
  }

  final out = <Map<String, dynamic>>[];
  for (final id in order) {
    final title = titles[id] ?? '';
    out.add(<String, dynamic>{
      'title': title.isEmpty ? '导入会话' : title,
      'messages': grouped[id] ?? <Map<String, dynamic>>[],
    });
  }
  // 悬空 session_id（chat_sessions 里没有对应会话）→ 保留不丢
  for (final entry in grouped.entries) {
    if (titles.containsKey(entry.key)) continue;
    out.add(<String, dynamic>{
      'title': 'DeepSeek 未关联会话（${entry.key}）',
      'messages': entry.value,
    });
  }
  return out;
}

// ==================== 内部辅助 ====================

List<dynamic> _requireList(
    Map<dynamic, dynamic> data, String key, String format) {
  final v = data[key];
  if (v is! List) {
    throw FormatException(
        '$format：顶层缺少 $key 数组（实际 ${v == null ? '缺失' : '为 ${_typeName(v)}'}；'
        '顶层键: [${data.keys.map((k) => k.toString()).take(12).join(', ')}]）');
  }
  return v;
}

List<Map<String, dynamic>> _mapSessionList(
  List<dynamic> raw, {
  required String format,
  required String listKey,
  required List<String> titleKeys,
}) {
  final out = <Map<String, dynamic>>[];
  for (var i = 0; i < raw.length; i++) {
    final s = raw[i];
    if (s is! Map) {
      throw FormatException(
          '$format：$listKey[$i] 应为对象，实际为 ${_typeName(s)}');
    }
    final msgs = s['messages'];
    if (msgs is! List) {
      throw FormatException(
          '$format：$listKey[$i].messages 缺失或不是数组'
          '（实际 ${msgs == null ? '缺失' : '为 ${_typeName(msgs)}'}）');
    }
    final title = _firstText(s, titleKeys);
    final mapped = <Map<String, dynamic>>[];
    for (var j = 0; j < msgs.length; j++) {
      final m = msgs[j];
      if (m is! Map) {
        throw FormatException(
            '$format：$listKey[$i].messages[$j] 应为对象，实际为 ${_typeName(m)}');
      }
      mapped.add(_mapMessage(m,
          format: format, listKey: '$listKey[$i].messages', index: j));
    }
    out.add(<String, dynamic>{
      'title': title.isEmpty ? '导入会话 ${i + 1}' : title,
      'messages': mapped,
    });
  }
  return out;
}

Map<String, dynamic> _mapMessage(
  Map<dynamic, dynamic> m, {
  required String format,
  required String listKey,
  required int index,
}) {
  final role = m['role'];
  if (role is! String || role.trim().isEmpty) {
    throw FormatException(
        '$format：$listKey[$index].role 缺失或不是非空字符串'
        '（实际 ${role == null ? '缺失' : '为 ${_typeName(role)}'}）');
  }
  final content = m['content'];
  if (content is! String) {
    throw FormatException(
        '$format：$listKey[$index].content 缺失或不是字符串'
        '（实际 ${content == null ? '缺失' : '为 ${_typeName(content)}'}）');
  }
  return <String, dynamic>{
    'role': normalizeImportRole(role),
    'content': content,
  };
}

String _firstText(Map<dynamic, dynamic> m, List<String> keys) {
  for (final k in keys) {
    final v = m[k];
    if (v is String && v.trim().isNotEmpty) return v.trim();
    if (v is num) return '$v';
  }
  return '';
}

String _typeName(Object? v) => v == null ? 'null' : v.runtimeType.toString();

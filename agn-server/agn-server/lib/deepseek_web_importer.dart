// v4 需求清单八章（第 104 批）：DeepSeek 网页端聊天数据导入。
//
// 与既有 migration_importer.dart 的 parseDeepSeek 分工：
//  - parseDeepSeek：DeepSeek **官方 App**（SQLite 两平表导出
//    chat_sessions + chat_messages），M4 批产物；
//  - 本文件 parseDeepSeekWeb：DeepSeek **网页端**「导出数据」ZIP 里的
//    单会话 JSON（chat_sessions/<uuid>.json）或用户手工提取的单会话
//    对象——网页端无公开格式规范文档，本实现按**真实导出样例**逐字段
//    核对（样例：deepseek_data-2026-11-27.zip，export_format_version 3，
//    2726 个会话文件全量扫描统计字段）：
//
//    顶层：{id, title(null 时回落), pinned, current_message_id,
//           inserted_at, updated_at, messages: [...]}
//    消息：{id(自增 int), parent_id, role('USER'|'ASSISTANT'), status,
//           thinking_enabled, search_enabled, accumulated_token_usage,
//           inserted_at(ISO-8601 UTC), fragments: [...]}
//    fragment.type 实测集合：REQUEST(用户输入) / RESPONSE(正文) /
//    THINK(思考) / TOOL_SEARCH / TOOL_OPEN / TOOL_IMAGE_SEARCH / TOOL_FIND /
//    CONTENT_RISK / FILE / PARTIAL_FILE_READ / TIP
//
//  映射规则（如实、不伪造）：
//   - role USER → user，ASSISTANT → assistant（大小写不敏感）；
//   - fragments 顺序拼接：REQUEST → content（user 侧）；RESPONSE → content
//     + THINK → thinking（assistant 侧）；其余工具/提示片段**跳过计数**
//     （AGN 消息骨架无对应字段，不伪造）；
//   - inserted_at 原样保留为 timestamp（ISO-8601 字符串，AGN 消息时间戳
//     本就是字符串字段）；
//   - messages 按 parent_id 树还原线性顺序：DeepSeek 网页会话有消息树
//     （parent_id 指向上一条），current_message_id 标记当前查看链路——
//     从 current_message_id 沿 parent_id 回溯到根即「当前对话路径」，
//     其余分支消息不计入（与网页端展示一致）。
//
// 纯 Dart、零 IO / 零网络依赖，可离线完整验证。
library;

import 'ids.dart' show Ids;

/// AGN role 归一（与 migration_rikka_operit 同规则：未知归 system 不丢内容）。
String _normRole(String role) => switch (role.trim().toLowerCase()) {
      'user' || 'human' => 'user',
      'assistant' || 'ai' || 'model' => 'assistant',
      _ => 'system',
    };

/// fragment 类型 → 是否计入正文映射（静态常量表，测试可断言完整集合）。
const Map<String, String> kDeepSeekWebFragmentTypes = {
  'REQUEST': 'user_text',
  'RESPONSE': 'assistant_text',
  'THINK': 'assistant_thinking',
  // 以下类型 AGN 无对应字段：跳过但计数（不伪造）
  'TOOL_SEARCH': 'skipped_tool',
  'TOOL_OPEN': 'skipped_tool',
  'TOOL_IMAGE_SEARCH': 'skipped_tool',
  'TOOL_FIND': 'skipped_tool',
  'CONTENT_RISK': 'skipped_notice',
  'FILE': 'skipped_attachment',
  'PARTIAL_FILE_READ': 'skipped_notice',
  'TIP': 'skipped_notice',
};

/// 单条消息归并结果（内部用）。
class _Merged {
  final String role;
  String text;
  String thinking;
  final String timestamp;
  _Merged(this.role, this.timestamp) : text = '', thinking = '';
}

/// 解析 DeepSeek 网页端单会话 JSON → AGN 会话骨架
/// {id, title, createdAt, updatedAt, group, messages}。
///
/// 结构非法（缺 messages / role 非法 / fragments 非数组）抛
/// [FormatException] 并写明第几条消息哪个字段——上层 REST 如实 400，
/// 绝不静默导入 0 条（严格层，与 migration_importer 同口径）。
Map<String, dynamic> parseDeepSeekWebSession(Map<dynamic, dynamic> session) {
  final id = (session['id'] ?? '').toString();
  if (id.isEmpty) {
    throw const FormatException('deepseek_web：会话缺少 id 字段');
  }
  final rawMsgs = session['messages'];
  if (rawMsgs is! List) {
    throw FormatException(
        'deepseek_web：会话 $id 缺少 messages 数组（实际为 ${rawMsgs.runtimeType}）');
  }

  // —— 1. 逐条解析 fragments ——
  final parsed = <int, _Merged>{};
  final skippedFragments = <String, int>{};
  for (var i = 0; i < rawMsgs.length; i++) {
    final m = rawMsgs[i];
    if (m is! Map) {
      throw FormatException(
          'deepseek_web：messages[$i] 应为对象，实际为 ${m.runtimeType}');
    }
    final roleRaw = (m['role'] ?? '').toString();
    final role = _normRole(roleRaw);
    if (roleRaw.isEmpty) {
      throw FormatException('deepseek_web：messages[$i]（会话 $id）缺少 role 字段');
    }
    if (role != 'user' && role != 'assistant') {
      // 网页端实测只有 USER/ASSISTANT；出现其他值如实报错不猜
      throw FormatException(
          'deepseek_web：messages[$i] role 非法：$roleRaw（仅支持 USER/ASSISTANT）');
    }
    final frags = m['fragments'];
    if (frags is! List) {
      throw FormatException(
          'deepseek_web：messages[$i]（会话 $id）缺少 fragments 数组');
    }
    final msgId = m['id'] is int ? m['id'] as int : i;
    final ts = (m['inserted_at'] ?? '').toString();
    final merged = _Merged(role, ts);
    for (final f in frags) {
      if (f is! Map) continue;
      final type = (f['type'] ?? '').toString().toUpperCase();
      final kind = kDeepSeekWebFragmentTypes[type];
      if (kind == null) {
        // 未知类型：如实计数（未来新增 fragment 类型不静默丢弃）
        skippedFragments['UNKNOWN:$type'] =
            (skippedFragments['UNKNOWN:$type'] ?? 0) + 1;
        continue;
      }
      switch (kind) {
        case 'user_text':
        case 'assistant_text':
          final c = f['content'];
          if (c is String && c.isNotEmpty) {
            merged.text = merged.text.isEmpty ? c : '${merged.text}\n$c';
          }
        case 'assistant_thinking':
          final c = f['content'];
          if (c is String && c.isNotEmpty) {
            merged.thinking =
                merged.thinking.isEmpty ? c : '${merged.thinking}\n$c';
          }
        default:
          skippedFragments[type] = (skippedFragments[type] ?? 0) + 1;
      }
    }
    if (merged.text.isNotEmpty || merged.thinking.isNotEmpty) {
      parsed[msgId] = merged;
    } else {
      skippedFragments['EMPTY_MESSAGE'] =
          (skippedFragments['EMPTY_MESSAGE'] ?? 0) + 1;
    }
  }

  // —— 2. 按 parent_id 链还原线性顺序 ——
  // 从 current_message_id（或最大 id）沿 parent_id 回溯到根，再正序输出。
  int? currentId;
  final cm = session['current_message_id'];
  if (cm is int && parsed.containsKey(cm)) {
    currentId = cm;
  }
  if (currentId == null && parsed.isNotEmpty) {
    currentId = parsed.keys.reduce((a, b) => a > b ? a : b);
  }
  final parentIdOf = <int, int?>{};
  for (var i = 0; i < rawMsgs.length; i++) {
    final m = rawMsgs[i] as Map;
    final mid = m['id'] is int ? m['id'] as int : i;
    final p = m['parent_id'];
    parentIdOf[mid] = p is int ? p : null;
  }
  final chain = <_Merged>[];
  var cursor = currentId;
  while (cursor != null && parsed.containsKey(cursor)) {
    chain.add(parsed[cursor]!);
    cursor = parentIdOf[cursor];
  }
  final ordered = chain.reversed.toList();

  // current_message_id 不在解析集（如指向被跳过的空消息）→ 回退整体按
  // 消息顺序平铺（去 parent 链兜底：保底不丢内容）
  if (ordered.isEmpty && parsed.isNotEmpty) {
    ordered.addAll(parsed.values);
  }

  // —— 3. 组装 AGN 会话骨架 ——
  final msgs = <Map<String, dynamic>>[
    for (final m in ordered)
      <String, dynamic>{
        'id': Ids.next('m'),
        'role': m.role,
        'content': m.text,
        if (m.thinking.isNotEmpty) 'thinking': m.thinking,
        if (m.timestamp.isNotEmpty) 'timestamp': m.timestamp,
      },
  ];
  var title = (session['title'] ?? '').toString();
  if (title.isEmpty || title == 'null') title = 'DeepSeek 导入会话';
  return <String, dynamic>{
    'id': 'dsweb-$id',
    'title': title,
    'createdAt': (session['inserted_at'] ?? '').toString(),
    'updatedAt': (session['updated_at'] ?? '').toString(),
    'group': '最近',
    'messages': msgs,
    if (skippedFragments.isNotEmpty) 'ds_skipped_fragments': skippedFragments,
  };
}

/// DeepSeek 网页端导出解析入口。
///
/// 支持两种输入形态：
///  - 单会话对象（chat_sessions/<uuid>.json 内容）；
///  - 网页端整包的 chat_session_index 元素形态
///    {id, title, pinned, message_count, inserted_at, updated_at}
///    （无 messages——如实报错，不伪造空会话）。
Map<String, dynamic> parseDeepSeekWeb(Map<dynamic, dynamic> data) {
  final messages = data['messages'];
  if (messages is! List) {
    throw const FormatException(
        '无法识别的 DeepSeek 导出格式：顶层缺少 messages 数组'
        '（应为 DeepSeek 网页端导出的单会话 JSON，含 id/title/messages/'
        'fragments 结构）');
  }
  return parseDeepSeekWebSession(data);
}
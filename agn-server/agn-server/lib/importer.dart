/// v1.4.34 审计 M4：三方迁移导入器（RikkaHub sync/importer 对标）。
///
/// 断点：AGN 无任何外部数据导入能力——Chatbox / CherryStudio /
/// DeepSeek 官方 App 导出的会话 JSON 无法迁移进 AGN。
///
/// 本模块实现纯 Dart 字段映射器（无网络依赖，可离线完整验证）：
///   - importFromChatbox：Chatbox 导出格式（sessions[].messages[]，字段
///     id/role/content + createTime）；
///   - importFromCherryStudio：CherryStudio 导出（topics[].messages[]，
///     字段 topicId/messageId/role/content）；
///   - importFromDeepSeek：DeepSeek 官方 App 导出（chat_sessions[]，
///     chat_session_id + 系统提示词；消息带 role/content）。
///
/// 统一映射为 AGN conversations 骨架（{id, title, messages, createdAt,
/// updatedAt}），消息 {id, role, content, timestamp}；role 白名单
/// user/assistant/system（其余归为 system 不丢弃）；解析失败逐条跳过
/// 并计数（不中断整批导入）；空导入 → 明确返回 0（不伪造成功）。
library;

Map<String, dynamic> _convSkeleton(String id, String title) => {
      'id': id,
      'title': title,
      'createdAt': DateTime.now().toIso8601String(),
      'updatedAt': DateTime.now().toIso8601String(),
      'messages': <Map<String, dynamic>>[],
    };

Map<String, dynamic> _msg(
    String id, String role, String content, dynamic ts) {
  final normalizedRole = switch (role) {
    'user' || 'assistant' || 'system' => role,
    'ai' || 'model' || 'bot' => 'assistant',
    'human' => 'user',
    _ => 'system', // 未知 role 归 system（不丢弃内容）
  };
  return {
    'id': id,
    'role': normalizedRole,
    'content': content,
    if (ts is num) 'timestamp': ts.toInt(),
    if (ts is String && ts.isNotEmpty) 'timestamp': ts,
  };
}

/// 导入结果（绝不抛异常；逐条容错）。
class ImportResult {
  final int imported;
  final int skipped;
  final List<Map<String, dynamic>> conversations;
  const ImportResult(
      {required this.imported, required this.skipped, required this.conversations});
  Map<String, dynamic> toJson() => {
        'imported': imported,
        'skipped': skipped,
        'conversations': conversations.length,
      };
}

/// Chatbox：顶层 sessions[] → 每个含 messages[]。
ImportResult importFromChatbox(Map<String, dynamic> j) {
  final sessions = (j['sessions'] as List? ?? const []);
  final convs = <Map<String, dynamic>>[];
  var skipped = 0;
  var seq = 0;
  for (final s in sessions) {
    if (s is! Map) {
      skipped++;
      continue;
    }
    final title = (s['name'] ?? s['topic'] ?? '导入会话').toString();
    final conv = _convSkeleton('c-imp-${DateTime.now().millisecondsSinceEpoch}-$seq', title);
    seq++;
    final msgs = (s['messages'] as List? ?? const []);
    var msgSeq = 0;
    for (final m in msgs) {
      if (m is! Map) {
        skipped++;
        continue;
      }
      final content = (m['content'] ?? '').toString();
      if (content.isEmpty) {
        skipped++;
        continue;
      }
      (conv['messages'] as List).add(_msg(
          'm-imp-$seq-$msgSeq',
          (m['role'] ?? '').toString(),
          content,
          m['createTime'] ?? m['create_time']));
      msgSeq++;
    }
    if ((conv['messages'] as List).isNotEmpty) {
      convs.add(conv);
    } else {
      skipped++;
    }
  }
  return ImportResult(
      imported: convs.length, skipped: skipped, conversations: convs);
}

/// CherryStudio：顶层 topics[]（或 sessions[] 兼容）→ 每个含 messages[]。
ImportResult importFromCherryStudio(Map<String, dynamic> j) {
  final topics = (j['topics'] as List? ?? j['sessions'] as List? ?? const []);
  final convs = <Map<String, dynamic>>[];
  var skipped = 0;
  var seq = 0;
  for (final t in topics) {
    if (t is! Map) {
      skipped++;
      continue;
    }
    final title = (t['name'] ?? t['topicName'] ?? '导入会话').toString();
    final conv = _convSkeleton('c-imp-${DateTime.now().millisecondsSinceEpoch}-$seq', title);
    seq++;
    final msgs = (t['messages'] as List? ?? const []);
    var msgSeq = 0;
    for (final m in msgs) {
      if (m is! Map) {
        skipped++;
        continue;
      }
      final content = (m['content'] ?? '').toString();
      if (content.isEmpty) {
        skipped++;
        continue;
      }
      (conv['messages'] as List).add(_msg(
          'm-imp-$seq-$msgSeq',
          (m['role'] ?? '').toString(),
          content,
          m['createdAt'] ?? m['created_at']));
      msgSeq++;
    }
    if ((conv['messages'] as List).isNotEmpty) {
      convs.add(conv);
    } else {
      skipped++;
    }
  }
  return ImportResult(
      imported: convs.length, skipped: skipped, conversations: convs);
}

/// DeepSeek 官方 App：chat_sessions[] → 每个含 system_prompt + messages[]
/// （字段：chat_session_id / create_time / system_prompt / messages[].role/
/// messages[].content/create_time）。
ImportResult importFromDeepSeek(Map<String, dynamic> j) {
  final sessions = (j['chat_sessions'] as List? ?? const []);
  final convs = <Map<String, dynamic>>[];
  var skipped = 0;
  var seq = 0;
  for (final s in sessions) {
    if (s is! Map) {
      skipped++;
      continue;
    }
    final title = (s['title'] ?? s['system_prompt'] ?? '导入会话').toString();
    final conv = _convSkeleton('c-imp-${DateTime.now().millisecondsSinceEpoch}-$seq', title);
    seq++;
    // DeepSeek 会话自带 system_prompt（若有 → 作为首条 system 消息）
    final sysPrompt = (s['system_prompt'] ?? '').toString();
    if (sysPrompt.isNotEmpty) {
      (conv['messages'] as List).add(_msg(
          'm-imp-$seq-sys', 'system', sysPrompt, s['create_time']));
    }
    final msgs = (s['messages'] as List? ?? const []);
    var msgSeq = 0;
    for (final m in msgs) {
      if (m is! Map) {
        skipped++;
        continue;
      }
      final content = (m['content'] ?? '').toString();
      if (content.isEmpty) {
        skipped++;
        continue;
      }
      (conv['messages'] as List).add(_msg(
          'm-imp-$seq-$msgSeq',
          (m['role'] ?? '').toString(),
          content,
          m['create_time']));
      msgSeq++;
    }
    if ((conv['messages'] as List).isNotEmpty) {
      convs.add(conv);
    } else {
      skipped++;
    }
  }
  return ImportResult(
      imported: convs.length, skipped: skipped, conversations: convs);
}

/// 统一入口：按 format 分发（chatbox/cherrystudio/deepseek）。
ImportResult importFrom(String format, Map<String, dynamic> j) {
  switch (format.toLowerCase().trim()) {
    case 'chatbox':
      return importFromChatbox(j);
    case 'cherrystudio':
    case 'cherry_studio':
      return importFromCherryStudio(j);
    case 'deepseek':
      return importFromDeepSeek(j);
    default:
      return const ImportResult(imported: 0, skipped: 0, conversations: []);
  }
}
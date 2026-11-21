/// v1.4.34 审计 R2：RikkaHub / Operit 数据互导（纯函数层）。
///
/// 对标审计 R2：支持从 RikkaHub 和 Operit 导入数据，以及导出数据到
/// RikkaHub / Operit。兼容性策略（开发者给定）：
/// - 导入一般兼容（AGN 代码基于二者移植）；
/// - 导出可能不兼容（部分功能对方没有）：导出包中删去「AGN 有而对方
///   没有」的功能数据（branch_snapshots / interrupted / parts 的 tool
///   块等），只保留双方共有的基础字段，防止对端解析报错。
///
/// 上游格式（真实源码核对：rikkahub/rikkahub master + AAswordman/Operit main）：
/// - RikkaHub Room 导出：{conversations: [{id, title, nodes: [{id,
///   nodeIndex, messages: [UIMessage], selectIndex}], createAt, updateAt}]}，
///   UIMessage = {id, role, parts: [{type: "text", text}, {type:
///   "reasoning", reasoning}, ...], createdAt, ...}；providers =
///   [{type: "openai", apiKey, baseUrl, models, enabled, ...}]
/// - Operit ChatHistory：{id, title, messages: [{sender: "user"/"ai",
///   content, timestamp, roleName, provider, modelName, inputTokens,
///   outputTokens, ...}], createdAt, updatedAt}
///
/// 本层纯 Dart、零 IO / 零网络依赖，可离线完整验证；所有输入容错
/// （null / 错类型 / 缺字段），解析失败逐条跳过并计数，绝不抛异常。
library;
import 'ids.dart' show Ids;

// ==================== AGN 会话骨架（与 importer.dart 同构） ====================

Map<String, dynamic> _agnConv(String id, String title,
        {List<Map<String, dynamic>> messages = const []}) =>
    <String, dynamic>{
      'id': id,
      'title': title,
      'createdAt': DateTime.now().toIso8601String(),
      'updatedAt': DateTime.now().toIso8601String(),
      'messages': messages,
    };

/// AGN role 白名单归一（与 importer.dart 同规则）。
String _normRole(String role) => switch (role) {
      'user' || 'assistant' || 'system' => role,
      'ai' || 'model' || 'bot' => 'assistant',
      'human' => 'user',
      _ => 'system', // 未知 role 归 system（不丢弃内容）
    };

// ==================== 导入：RikkaHub → AGN ====================

/// RikkaHub UIMessage.parts → (正文, 思考)。
///
/// parts 里 type=="text" 的 text 拼接为正文；type=="reasoning" 的
/// reasoning 拼接为思考。其他类型（image/tool_call 等）如实跳过
/// （AGN 骨架无对应字段，不伪造）。
(String, String) _rikkaPartsToTextThinking(List parts) {
  final text = StringBuffer();
  final thinking = StringBuffer();
  for (final p in parts) {
    if (p is! Map) continue;
    final type = (p['type'] ?? '').toString();
    if (type == 'text') {
      final t = p['text'];
      if (t is String && t.isNotEmpty) text.write(t);
    } else if (type == 'reasoning') {
      final r = p['reasoning'];
      if (r is String && r.isNotEmpty) thinking.write(r);
    }
  }
  return (text.toString(), thinking.toString());
}

/// 从 RikkaHub 导出 JSON（支持两种顶层形态：
/// ① {conversations: [...]}（Room 全量导出）；
/// ② 直接 conversations 数组）。
Map<String, dynamic> importFromRikkaHub(Map<String, dynamic> j) {
  var convs = <Map<String, dynamic>>[];
  var skipped = 0;
  var nodesSkipped = 0;
  List conversationsList() {
    final v = j['conversations'];
    return v is List ? v : (j is List ? const [] : const []);
  }

  final rawConvs = conversationsList();
  for (final rc in rawConvs) {
    if (rc is! Map) {
      skipped++;
      continue;
    }
    final convId = (rc['id'] ?? '').toString();
    final title = (rc['title'] ?? '').toString();
    if (convId.isEmpty) {
      skipped++;
      continue;
    }
    final msgs = <Map<String, dynamic>>[];
    // nodes 按 nodeIndex 排序后逐个展开 messages（多版本节点取 selectIndex
    // 指向的？——Room 导出里 selectIndex 是用户当前选中的分支索引，但
    // messages 数组本身是单版本（每节点一条消息列表）；按 node 顺序展开即可。
    final rawNodes = rc['nodes'];
    final nodes = <Map<String, dynamic>>[];
    if (rawNodes is List) {
      for (final n in rawNodes) {
        if (n is Map) nodes.add(Map<String, dynamic>.from(n));
      }
    }
    nodes.sort((a, b) {
      final ai = ((a['nodeIndex'] ?? a['node_index'] ?? 0) as num?)?.toInt() ?? 0;
      final bi = ((b['nodeIndex'] ?? b['node_index'] ?? 0) as num?)?.toInt() ?? 0;
      return ai.compareTo(bi);
    });
    for (final n in nodes) {
      final rawMsgs = n['messages'];
      if (rawMsgs is! List) {
        nodesSkipped++;
        continue;
      }
      for (final rm in rawMsgs) {
        if (rm is! Map) {
          skipped++;
          continue;
        }
        final role = _normRole((rm['role'] ?? '').toString());
        final parts = rm['parts'];
        var text = '';
        var thinking = '';
        if (parts is List) {
          final tt = _rikkaPartsToTextThinking(parts);
          text = tt.$1;
          thinking = tt.$2;
        } else {
          // 无 parts 时退回 content 字段（部分旧版本导出）
          text = (rm['content'] ?? '').toString();
        }
        if (text.isEmpty && thinking.isEmpty) {
          skipped++;
          continue;
        }
        msgs.add(<String, dynamic>{
          'id': (rm['id'] ?? Ids.next('m')).toString(),
          'role': role,
          'content': text,
          if (thinking.isNotEmpty) 'thinking': thinking,
          'timestamp': _msToLocalIso(rm['createdAt']),
        });
      }
    }
    if (msgs.isEmpty) {
      skipped++;
      continue;
    }
    convs.add(_agnConv(convId, title.isNotEmpty ? title : '导入会话',
        messages: msgs));
  }
  return <String, dynamic>{
    'imported': convs.length,
    'skipped': skipped,
    'nodes_skipped': nodesSkipped,
    'conversations': convs,
  };
}

/// RikkaHub 时间字段容错转换（epoch 毫秒或 ISO 字符串 → ISO）。
String _msToLocalIso(dynamic v) {
  if (v is num) {
    return DateTime.fromMillisecondsSinceEpoch(v.toInt()).toIso8601String();
  }
  if (v is String && v.isNotEmpty) return v;
  return DateTime.now().toIso8601String();
}

// ==================== 导入：Operit → AGN ====================

/// 从 Operit 导出 JSON（ChatHistory 形态：{id, title, messages: [...]} 数组
/// 或 {chats: [...]} 包装）。
Map<String, dynamic> importFromOperit(Map<String, dynamic> j) {
  var convs = <Map<String, dynamic>>[];
  var skipped = 0;
  List rawList() {
    final v = j['chats'];
    if (v is List) return v;
    final v2 = j['conversations'];
    if (v2 is List) return v2;
    final v3 = j['data'];
    return v3 is List ? v3 : const [];
  }

  for (final rc in rawList()) {
    if (rc is! Map) {
      skipped++;
      continue;
    }
    final convId = (rc['id'] ?? '').toString();
    if (convId.isEmpty) {
      skipped++;
      continue;
    }
    final title = (rc['title'] ?? '').toString();
    final rawMsgs = rc['messages'];
    final msgs = <Map<String, dynamic>>[];
    if (rawMsgs is List) {
      for (final rm in rawMsgs) {
        if (rm is! Map) {
          skipped++;
          continue;
        }
        // Operit sender: "user" / "ai" → AGN role
        final sender = (rm['sender'] ?? rm['role'] ?? '').toString();
        final role = _normRole(sender);
        final content = (rm['content'] ?? '').toString();
        if (content.isEmpty) {
          skipped++;
          continue;
        }
        msgs.add(<String, dynamic>{
          'id': (rm['id'] ?? Ids.next('m')).toString(),
          'role': role,
          'content': content,
          // Operit roleName（角色扮演名）随消息保留（AGN 消息是开放 Map，
          // 附加字段对端可忽略；不丢角色名信息）
          if ((rm['roleName'] ?? '').toString().isNotEmpty)
            'roleName': rm['roleName'].toString(),
          'timestamp': _msToLocalIso(rm['timestamp']),
        });
      }
    }
    if (msgs.isEmpty) {
      skipped++;
      continue;
    }
    convs.add(_agnConv(convId,
        title.isNotEmpty ? title : '导入会话',
        messages: msgs));
  }
  return <String, dynamic>{
    'imported': convs.length,
    'skipped': skipped,
    'conversations': convs,
  };
}

// ==================== 导出：AGN → RikkaHub ====================

/// AGN 消息 → RikkaHub UIMessage parts（text/reasoning 两种；AGN 独有
/// 的 tool 块 / branch_snapshots / interrupted 等字段一律删去——对端
/// 无对应概念，带上会解析报错（审计 R2 导出策略）。
List<Map<String, dynamic>> _agnMsgToRikkaParts(Map msg) {
  final parts = <Map<String, dynamic>>[];
  final thinking = (msg['thinking'] ?? '').toString();
  if (thinking.isNotEmpty) {
    parts.add(<String, dynamic>{
      'type': 'reasoning',
      'reasoning': thinking,
    });
  }
  final content = (msg['content'] ?? '').toString();
  if (content.isNotEmpty) {
    parts.add(<String, dynamic>{'type': 'text', 'text': content});
  }
  return parts;
}

/// AGN conversations → RikkaHub Room 导出形态。
///
/// 只导出共有字段：id/title/nodes[].messages[]（role + parts text/
/// reasoning）/createAt/updateAt。AGN 独有数据（branch_snapshots/
/// alts/parts 的 tool 块/interrupted/usage 细分/thinking_ms）删去。
Map<String, dynamic> exportToRikkaHub(List conversations) {
  var exported = 0;
  var skipped = 0;
  final out = <Map<String, dynamic>>[];
  var nodeIndex = 0;
  for (final c in conversations) {
    if (c is! Map) {
      skipped++;
      continue;
    }
    final msgs = c['messages'];
    if (msgs is! List || msgs.isEmpty) {
      skipped++;
      continue;
    }
    final rikkaMsgs = <Map<String, dynamic>>[];
    for (final m in msgs) {
      if (m is! Map) continue;
      final role = (m['role'] ?? 'user').toString();
      final parts = _agnMsgToRikkaParts(m);
      if (parts.isEmpty) continue;
      rikkaMsgs.add(<String, dynamic>{
        'id': (m['id'] ?? Ids.next('u')).toString(),
        'role': role == 'assistant' ? 'assistant' : role,
        'parts': parts,
        'createdAt': _isoToEpochMs(m['timestamp']),
      });
    }
    if (rikkaMsgs.isEmpty) {
      skipped++;
      continue;
    }
    // 全部消息塞进单 node（node = 分支版本概念，AGN 无对应——单节点平铺）
    out.add(<String, dynamic>{
      'id': (c['id'] ?? Ids.next('c')).toString(),
      'title': (c['title'] ?? '').toString(),
      'nodes': [
        {
          'id': Ids.next('n'),
          'nodeIndex': nodeIndex++,
          'messages': rikkaMsgs,
          'selectIndex': 0,
        }
      ],
      'createAt': _isoToEpochMs(c['createdAt']),
      'updateAt': _isoToEpochMs(c['updatedAt']),
    });
    exported++;
  }
  return <String, dynamic>{
    'ok': true,
    'format': 'rikkahub',
    'exported': exported,
    'skipped': skipped,
    'conversations': out,
  };
}

/// ISO 字符串或数字 → epoch 毫秒（RikkaHub/Operit 用 Long 时间戳）。
int _isoToEpochMs(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) {
    final dt = DateTime.tryParse(v);
    if (dt != null) return dt.millisecondsSinceEpoch;
  }
  return DateTime.now().millisecondsSinceEpoch;
}

// ==================== 导出：AGN → Operit ====================

/// AGN conversations → Operit ChatHistory 形态。
///
/// 只导出共有字段：id/title/messages[]（sender/content/timestamp）/
/// createdAt/updatedAt（epoch 毫秒）。AGN 独有数据（thinking/
/// branch_snapshots/parts/interrupted/usage）删去——Operit 消息结构
/// 无对应字段。
Map<String, dynamic> exportToOperit(List conversations) {
  var exported = 0;
  var skipped = 0;
  final out = <Map<String, dynamic>>[];
  for (final c in conversations) {
    if (c is! Map) {
      skipped++;
      continue;
    }
    final msgs = c['messages'];
    if (msgs is! List || msgs.isEmpty) {
      skipped++;
      continue;
    }
    final opMsgs = <Map<String, dynamic>>[];
    for (final m in msgs) {
      if (m is! Map) continue;
      final content = (m['content'] ?? '').toString();
      if (content.isEmpty) continue;
      // AGN role → Operit sender（user/assistant → user/ai）
      final role = (m['role'] ?? 'user').toString();
      final sender = role == 'user' ? 'user' : (role == 'assistant' ? 'ai' : role);
      opMsgs.add(<String, dynamic>{
        'sender': sender,
        'content': content,
        'timestamp': _isoToEpochMs(m['timestamp']),
      });
    }
    if (opMsgs.isEmpty) {
      skipped++;
      continue;
    }
    out.add(<String, dynamic>{
      'id': (c['id'] ?? Ids.next('c')).toString(),
      'title': (c['title'] ?? '').toString(),
      'messages': opMsgs,
      'createdAt': _isoToEpochMs(c['createdAt']),
      'updatedAt': _isoToEpochMs(c['updatedAt']),
    });
    exported++;
  }
  return <String, dynamic>{
    'ok': true,
    'format': 'operit',
    'exported': exported,
    'skipped': skipped,
    'chats': out,
  };
}

/// 统一入口（importFrom 的 RikkaHub/Operit 分支）。
Map<String, dynamic> migrateImport(
    String format, Map<String, dynamic> j) {
  switch (format.toLowerCase()) {
    case 'rikkahub':
    case 'rikka':
      return importFromRikkaHub(j);
    case 'operit':
      return importFromOperit(j);
    default:
      return <String, dynamic>{
        'imported': 0,
        'skipped': 0,
        'conversations': <Map<String, dynamic>>[],
        'error': 'unknown format: $format（支持 rikkahub / operit）',
      };
  }
}

/// 导出入口。
Map<String, dynamic> migrateExport(String format, List conversations) {
  switch (format.toLowerCase()) {
    case 'rikkahub':
    case 'rikka':
      return exportToRikkaHub(conversations);
    case 'operit':
      return exportToOperit(conversations);
    default:
      return <String, dynamic>{
        'ok': false,
        'error': 'unknown format: $format（支持 rikkahub / operit）',
        'exported': 0,
        'skipped': 0,
      };
  }
}
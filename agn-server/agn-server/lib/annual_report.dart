// v5 S-6：年度报告（Operit annualreport 三件套源码级移植，AGN 数据源适配）。
//
// 数据契约对照 operit AnnualReportModels.kt（schemaVersion=1）：
//  - window / install / tokens / messages / activity / hours / firstMessage /
//    longestChat / topCharacter / aiWork / tools / creations 13 段；
//  - 可空字段 = 今年没有这项数据（序列化保留 null，前端据此决定场景）。
//
// 数据源适配（AGN Store vs Operit Room/ObjectBox）：
//  - messages：store.conversations[].messages（role: user/assistant/system+
//    type=summary 摘要消息；Operit 的 sender= user/ai 对应 role）；
//  - tokens：store.usageLog（t/p/c/m/v/g 五键逐条记录，Operit TokenStats
//    体系按 provider 聚合，AGN 以 usageLog 逐条聚合对齐口径）；
//  - activity：用户消息按本地日期分组（timestamp ISO 串按天切片）；
//  - hours：用户消息按小时分桶（24 桶）；
//  - tools：store.stats.tools（既有工具调用计数），无数据时如实 0；
//  - creations：memories / personas / workflows 计数（AGN 数据结构）。
//
// 窗口语义对照 Operit windowOf：本地时区 1/1 00:00 起，到现在（年内）或
// 次年 1/1（已过完）；窗口 [start, end) 左闭右开。year 未开始 → null
// （由 REST 层转 400，不输出缺字段的报告）。
library;

/// 年报数据契约 schema 版本（与 Operit ANNUAL_REPORT_SCHEMA_VERSION 对齐）。
const int kAnnualReportSchemaVersion = 1;

/// 年报 Top 模型数（Operit TOP_MODELS = 3）。
const int kAnnualReportTopModels = 3;

/// 年报 Top 工具数（Operit TOP_TOOLS = 5）。
const int kAnnualReportTopTools = 5;

/// 首条用户消息保留字数（Operit FIRST_MESSAGE_CHARS = 120）。
const int kAnnualReportFirstMessageChars = 120;

// ---------------------------------------------------------------------------
// 数据契约（Operit AnnualReportModels.kt 一一对应）
// ---------------------------------------------------------------------------

Map<String, dynamic> _reportWindow(DateTime start, DateTime end, String zone) =>
    <String, dynamic>{
      'start': start.toIso8601String(),
      'end': end.toIso8601String(),
      'timeZone': zone,
    };

Map<String, dynamic> _dailyActivity(String date, int messages, int tokens) =>
    <String, dynamic>{'date': date, 'messages': messages, 'tokens': tokens};

/// 求值年窗口（本地时区）。year 未开始返回 null（Operit require 语义）。
({DateTime start, DateTime end, String zone})? annualReportWindowOf(
    int year, DateTime now) {
  final zone = now.timeZoneName;
  final start = DateTime(year, 1, 1);
  final nextYear = DateTime(year + 1, 1, 1);
  if (!now.isAfter(start)) return null; // 年还没开始
  final end = now.isBefore(nextYear) ? now : nextYear;
  return (start: start, end: end, zone: zone);
}

// ---------------------------------------------------------------------------
// 采集主入口（纯函数：只读 Store 数据，不落任何写操作）
// ---------------------------------------------------------------------------

/// 构建 AGN 年度报告（数据契约与 Operit UserReport 对齐）。
///
/// 入参是只读数据（与 Store 解耦，便于离线测试）：
/// - [conversations]：store.conversations；
/// - [usageLog]：store.usageLog（{t,p,c,m?,v?,g?}）；
/// - [memoriesCount] / [personasCount] / [workflowsCount]：创作计数；
/// - [installAt]：应用首装时间（无则 null）；
/// - [toolStats]：工具调用计数 {toolName: count}（无则空）。
/// year 非法（未开始）→ null；数据源读取失败不静默（本函数为纯函数，
/// 由调用方传入数据，转换失败如实抛出）。
Map<String, dynamic>? buildAnnualReport({
  required int year,
  required List<Map<String, dynamic>> conversations,
  required List<Map<String, dynamic>> usageLog,
  required int memoriesCount,
  required int personasCount,
  required int workflowsCount,
  required int favoritesCount,
  DateTime? installAt,
  Map<String, dynamic> toolStats = const <String, dynamic>{},
  DateTime? now,
}) {
  final n = now ?? DateTime.now();
  final window = annualReportWindowOf(year, n);
  if (window == null) return null;
  final startMs = window.start.millisecondsSinceEpoch;
  final endMs = window.end.millisecondsSinceEpoch;

  // —— 时间戳解析（容错：非法/空串跳过该条，不炸报告）——
  DateTime? tryParseTs(dynamic v) {
    if (v is DateTime) return v;
    if (v is! String || v.isEmpty) return null;
    return DateTime.tryParse(v)?.toLocal();
  }

  // —— 消息窗口过滤（timestamp 落 [start, end) 的消息）——
  final inWindow = <Map<String, dynamic>>[];
  final convCreatedAt = <String, DateTime>{};
  for (final c in conversations) {
    final ct = tryParseTs(c['createdAt']);
    if (ct != null &&
        ct.millisecondsSinceEpoch >= startMs &&
        ct.millisecondsSinceEpoch < endMs) {
      convCreatedAt[c['id']?.toString() ?? ''] = ct;
    }
    final msgs = c['messages'];
    if (msgs is! List) continue;
    for (final m in msgs) {
      if (m is! Map) continue;
      final ts = tryParseTs(m['timestamp']);
      if (ts == null) continue;
      final t = ts.millisecondsSinceEpoch;
      if (t < startMs || t >= endMs) continue;
      inWindow.add(<String, dynamic>{
        'convId': c['id']?.toString() ?? '',
        'convTitle': c['title']?.toString() ?? '',
        'id': m['id']?.toString() ?? '',
        'role': m['role']?.toString() ?? '',
        'content': m['content']?.toString() ?? '',
        'ts': ts,
        'usage': m['usage'],
        'thinkingMs': m['thinking_ms'],
        'type': m['type']?.toString() ?? '',
      });
    }
  }
  inWindow.sort((a, b) =>
      (a['ts'] as DateTime).compareTo(b['ts'] as DateTime));

  // —— messages 段（user/ai/chatsCreated/summary）——
  final userMsgs = inWindow.where((m) => m['role'] == 'user').toList();
  final aiMsgs = inWindow.where((m) => m['role'] == 'assistant').toList();
  final summaryMsgs =
      inWindow.where((m) => m['type'] == 'summary').toList();

  // —— tokens 段（usageLog 逐条聚合）——
  var totalTokens = 0, inputTokens = 0, outputTokens = 0, requests = 0;
  final byMonth = List<int>.filled(12, 0);
  final byModel = <String, int>{};
  final byModelReqs = <String, int>{};
  for (final u in usageLog) {
    final t = tryParseTs(u['t']);
    if (t == null) continue;
    final tms = t.millisecondsSinceEpoch;
    if (tms < startMs || tms >= endMs) continue;
    final p = ((u['p'] ?? 0) as num).toInt();
    final c = ((u['c'] ?? 0) as num).toInt();
    final m = (u['m'] ?? '').toString();
    totalTokens += p + c;
    inputTokens += p;
    outputTokens += c;
    requests++;
    byMonth[t.month - 1] += p + c;
    if (m.isNotEmpty) {
      byModel[m] = (byModel[m] ?? 0) + p + c;
      byModelReqs[m] = (byModelReqs[m] ?? 0) + 1;
    }
  }
  final topModels = byModel.entries.toList()
    ..sort((a, b) {
      final cmp = b.value.compareTo(a.value);
      if (cmp != 0) return cmp;
      return a.key.compareTo(b.key);
    });
  final modelUsage = topModels.take(kAnnualReportTopModels).map((e) {
    return <String, dynamic>{
      'model': e.key,
      'tokens': e.value,
      'requests': byModelReqs[e.key] ?? 0,
    };
  }).toList();
  DateTime? coverageStart;
  for (final u in usageLog) {
    final t = tryParseTs(u['t']);
    if (t == null) continue;
    final tms = t.millisecondsSinceEpoch;
    if (tms < startMs || tms >= endMs) continue;
    if (coverageStart == null || t.isBefore(coverageStart)) {
      coverageStart = t;
    }
  }

  // —— activity 段（用户消息按天 + usageLog 按天聚合）——
  final msgByDay = <String, int>{};
  for (final m in userMsgs) {
    final d = (m['ts'] as DateTime);
    final key =
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    msgByDay[key] = (msgByDay[key] ?? 0) + 1;
  }
  final tokenByDay = <String, int>{};
  for (final u in usageLog) {
    final t = tryParseTs(u['t']);
    if (t == null) continue;
    final tms = t.millisecondsSinceEpoch;
    if (tms < startMs || tms >= endMs) continue;
    final key =
        '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
    tokenByDay[key] = (tokenByDay[key] ?? 0) +
        (((u['p'] ?? 0) as num).toInt() + ((u['c'] ?? 0) as num).toInt());
  }
  final allDays = {...msgByDay.keys, ...tokenByDay.keys}.toList()..sort();
  final days = <Map<String, dynamic>>[
    for (final d in allDays)
      _dailyActivity(d, msgByDay[d] ?? 0, tokenByDay[d] ?? 0)
  ];
  final activeDates = msgByDay.entries.where((e) => e.value > 0).map((e) => e.key).toList()
    ..sort();
  final longestStreak = _longestStreak(activeDates);
  Map<String, dynamic>? busiestDay;
  var busiestCount = 0;
  msgByDay.forEach((k, v) {
    if (v > busiestCount) {
      busiestCount = v;
      busiestDay = <String, dynamic>{'date': k, 'messages': v};
    }
  });

  // —— hours 段（用户消息 24 小时分桶 + 最晚夜聊）——
  final byHour = List<int>.filled(24, 0);
  for (final m in userMsgs) {
    byHour[(m['ts'] as DateTime).hour]++;
  }
  String? latestNight;
  for (final m in userMsgs.reversed) {
    final h = (m['ts'] as DateTime).hour;
    if (h >= 0 && h < 5) {
      latestNight = (m['ts'] as DateTime).toIso8601String();
      break;
    }
  }

  // —— firstMessage 段（首条用户消息，清理结构化标记）——
  Map<String, dynamic>? firstMessage;
  if (userMsgs.isNotEmpty) {
    final first = userMsgs.first;
    final cleaned = _cleanUserText(first['content'].toString());
    firstMessage = <String, dynamic>{
      'at': (first['ts'] as DateTime).toIso8601String(),
      'text': cleaned.isEmpty
          ? '一条只有附件的消息'
          : (cleaned.length > kAnnualReportFirstMessageChars
              ? '${cleaned.substring(0, kAnnualReportFirstMessageChars)}…'
              : cleaned),
      'chatTitle': first['convTitle'],
    };
  }

  // —— longestChat 段（窗口内消息最多的会话）——
  final convMsgCount = <String, int>{};
  final convTitleOf = <String, String>{};
  for (final m in inWindow) {
    final cid = m['convId'].toString();
    convMsgCount[cid] = (convMsgCount[cid] ?? 0) + 1;
    convTitleOf[cid] = m['convTitle'].toString();
  }
  Map<String, dynamic>? longestChat;
  var longestCount = 0;
  convMsgCount.forEach((k, v) {
    if (v > longestCount) {
      longestCount = v;
      longestChat = <String, dynamic>{
        'title': convTitleOf[k],
        'messages': v,
      };
    }
  });

  // —— aiWork 段（思考时长累计 + 最长回复 token）——
  var aiDurationMs = 0;
  var longestReplyTokens = 0;
  for (final m in aiMsgs) {
    final tm = m['thinkingMs'];
    if (tm is num) aiDurationMs += tm.toInt();
    final usage = m['usage'];
    if (usage is Map) {
      final tt = usage['total_tokens'];
      if (tt is num && tt.toInt() > longestReplyTokens) {
        longestReplyTokens = tt.toInt();
      }
    }
  }

  // —— tools 段（工具调用计数 Top N）——
  var toolTotal = 0;
  final toolCounts = <String, int>{};
  toolStats.forEach((k, v) {
    final c = (v is num) ? v.toInt() : int.tryParse(v.toString()) ?? 0;
    if (c <= 0) return;
    toolTotal += c;
    toolCounts[k] = c;
  });
  final topTools = toolCounts.entries.toList()
    ..sort((a, b) {
      final cmp = b.value.compareTo(a.value);
      if (cmp != 0) return cmp;
      return a.key.compareTo(b.key);
    });
  final toolUsage = topTools.take(kAnnualReportTopTools).map((e) {
    return <String, dynamic>{'name': e.key, 'count': e.value};
  }).toList();

  // —— 汇编契约 ——
  return <String, dynamic>{
    'schemaVersion': kAnnualReportSchemaVersion,
    'year': year,
    'generatedAt': n.toIso8601String(),
    'window': _reportWindow(window.start, window.end, window.zone),
    'install': <String, dynamic>{
      'firstInstallAt': installAt?.toIso8601String(),
    },
    'tokens': <String, dynamic>{
      'coverageStart': coverageStart?.toIso8601String(),
      'total': totalTokens,
      'input': inputTokens,
      'output': outputTokens,
      'cachedInput': null, // AGN usageLog 无 cached 维度（如实 null）
      'requests': requests,
      'cost': <String, dynamic>{
        'currency': null,
        'known': null,
        'unpricedRequests': null,
      }, // AGN 无价格体系（如实 null）
      'byMonth': byMonth,
      'topModels': modelUsage,
    },
    'messages': <String, dynamic>{
      'user': userMsgs.length,
      'ai': aiMsgs.length,
      'chatsCreated': convCreatedAt.length,
      'regenerations': null, // AGN 分支不计 regen 次数（如实 null）
      'favorites': favoritesCount,
      'summaries': summaryMsgs.length,
    },
    'activity': <String, dynamic>{
      'days': days,
      'activeDays': activeDates.length,
      'longestStreak': longestStreak,
      'busiestDay': busiestDay,
    },
    'hours': <String, dynamic>{
      'byHour': byHour,
      'latestNight': latestNight,
    },
    'firstMessage': firstMessage,
    'longestChat': longestChat,
    'topCharacter': null, // AGN personas 无使用计数（如实 null）
    'aiWork': <String, dynamic>{
      'durationMs': aiDurationMs,
      'longestReplyTokens': longestReplyTokens,
      'coverageStart': coverageStart?.toIso8601String(),
    },
    'tools': <String, dynamic>{
      'total': toolTotal,
      'top': toolUsage,
    },
    'creations': <String, dynamic>{
      'memories': memoriesCount,
      'characterCards': personasCount,
      'workflows': workflowsCount,
    },
  };
}

/// 连续活跃最长天数（Operit longestStreak 同算法）。
Map<String, dynamic>? _longestStreak(List<String> sortedDates) {
  if (sortedDates.isEmpty) return null;
  var bestStart = sortedDates.first;
  var bestEnd = bestStart;
  var runStart = bestStart;
  var previous = bestStart;
  DateTime parse(String s) => DateTime.parse(s);
  for (final d in sortedDates.skip(1)) {
    // 与前一日不连续（非 previous+1 天）→ 重开 streak
    if (!parse(d).isAtSameMomentAs(
        parse(previous).add(const Duration(days: 1)))) {
      runStart = d;
    }
    previous = d;
    final runLen = parse(d).difference(parse(runStart)).inDays + 1;
    final bestLen =
        parse(bestEnd).difference(parse(bestStart)).inDays + 1;
    if (runLen > bestLen) {
      bestStart = runStart;
      bestEnd = d;
    }
  }
  return <String, dynamic>{
    'days': parse(bestEnd).difference(parse(bestStart)).inDays + 1,
    'start': bestStart,
    'end': bestEnd,
  };
}

/// 清理用户消息里的结构化标记（Operit cleanUserText 的 AGN 适配：
/// 附件/记忆/回复引用标记压缩为空格）。
String _cleanUserText(String raw) {
  var text = raw;
  const patterns = [
    '<attachment[\\s\\S]*?</attachment>',
    '<attachment[^>]*/>',
    '<memory>[\\s\\S]*?</memory>',
    '<reply_to[\\s\\S]*?</reply_to>',
    '<reply_to[^>]*/>',
  ];
  for (final p in patterns) {
    text = text.replaceAll(RegExp(p, caseSensitive: false), ' ');
  }
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}
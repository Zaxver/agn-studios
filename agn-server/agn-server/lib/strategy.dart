/// v1.4.4：共享路由策略引擎（llm.dart 与 gateway.dart 共用）。
/// 多提供商 Key 池路由核心：
/// - 排序键策略：A 成功率 / B rpm / C tpm / D 首字延迟 / K 综合可用度
///   （config.gateway.strategy.sort ≤3 个，游标轮换防扎堆）
/// - 失败分类冷却：429 按 Retry-After / 401·403·配额耗尽隔离 30s /
///   5xx·网络错 5s（到期自动恢复）
library;

/// 安全取 config 段（const {} / Map<dynamic,dynamic> 均不炸）
Map<String, dynamic> cfgMap(dynamic v) =>
    v is Map<String, dynamic> ? v : (v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{});

/// 失败分类 → 冷却秒数（429 优先读 Retry-After；401/403/insufficient 30s）
int coolSecondsFor(int? httpCode, Map<String, String> headers, String body) {
  if (httpCode == 429) {
    final ra = headers['retry-after'];
    if (ra != null) {
      final s = int.tryParse(ra.trim());
      if (s != null && s > 0) return s.clamp(1, 3600);
    }
    // 无 Retry-After：配额耗尽（insufficient/quota）按 30s 隔离
    // （v1.4.8：30min → 30s，验收定稿）
    final lb = body.toLowerCase();
    if (lb.contains('insufficient') || lb.contains('quota') || lb.contains('billing')) {
      return 30;
    }
    return 30;
  }
  if (httpCode == 401 || httpCode == 403) return 30; // Key 无效 → 30s 隔离
  return 5; // 5xx / 网络错 / 其他
}

/// Key 是否已隔离（401/403/配额耗尽置 invalid，到期自动恢复）
void coolKey(Map<String, dynamic> key, int seconds, String err, {bool invalid = false}) {
  key['status'] = invalid ? 'invalid' : 'cooling';
  key['cdDur'] = seconds;
  key['cdUntil'] = DateTime.now().millisecondsSinceEpoch + seconds * 1000;
  key['lastErr'] = err;
  key['fail'] = ((key['fail'] ?? 0) as num).toInt() + 1;
  key['lastFailAt'] = DateTime.now().millisecondsSinceEpoch;
}

/// 成功记分：ok++、清错误、若冷却中则恢复、tftt 记录
void scoreKey(Map<String, dynamic> key, {int? tfttMs}) {
  key['ok'] = ((key['ok'] ?? 0) as num).toInt() + 1;
  key['req'] = ((key['req'] ?? 0) as num).toInt() + 1;
  key['lastErr'] = '';
  if (key['status'] != 'available') {
    key['status'] = 'available';
    key['cdUntil'] = null;
  }
  if (tfttMs != null && tfttMs > 0) {
    key['tftt'] = tfttMs; // 最近首字延迟（排序键 D）
  }
}

/// 冷却到期恢复：cdUntil <= now 的 cooling Key 回 available（invalid 同理）
int recoverCooling(List<Map<String, dynamic>> keys) {
  final now = DateTime.now().millisecondsSinceEpoch;
  var n = 0;
  for (final k in keys) {
    final until = (k['cdUntil'] as num?)?.toInt();
    if (k['status'] != 'available' && until != null && until <= now) {
      k['status'] = 'available';
      k['cdUntil'] = null;
      k['lastErr'] = '';
      n++;
    }
  }
  return n;
}

/// 按排序键策略选 Key（返回选中的 Key 或 null）。
/// [sortKeys]：≤3 个排序键（'A','B','C','D','K'，config.gateway.strategy.sort）
/// [cursor]：游标（跨请求轮换，防同 Key 扎堆）——调用方持久化（store.gatewayCursor）
Map<String, dynamic>? pickKeyByStrategy(
  List<Map<String, dynamic>> keys,
  List<String> sortKeys,
  int Function() nextCursor,
) {
  recoverCooling(keys);
  final pool = keys.where((k) => k['status'] == 'available').toList();
  if (pool.isEmpty) return null;
  int score(Map<String, dynamic> k) {
    var s = 0;
    for (final sk in sortKeys.take(3)) {
      switch (sk.toUpperCase()) {
        case 'A': // 成功率优先
          final ok = (k['ok'] ?? 0) as num, fail = (k['fail'] ?? 0) as num;
          s += ((ok.toInt() * 100) ~/ (ok.toInt() + fail.toInt() + 1)) * 100;
        case 'B': // rpm 余量优先（rpmLimit 越小越可能空闲——反着算）
          final rpm = (k['rpmLimit'] ?? 0) as num;
          s += (rpm.toInt() > 0 ? (1000 ~/ rpm.toInt()) : 50) * 10;
        case 'C': // tpm 余量优先
          final tpm = (k['tpmLimit'] ?? 0) as num;
          s += (tpm.toInt() > 0 ? (100000 ~/ tpm.toInt()) : 50) * 10;
        case 'D': // 首字延迟低优先
          final t = (k['tftt'] as num?)?.toInt() ?? 500;
          s += (2000 - t.clamp(0, 2000));
        case 'K': // 综合可用度（默认）
          final ok = (k['ok'] ?? 0) as num, fail = (k['fail'] ?? 0) as num;
          s += ((ok.toInt() + 1) * 10) ~/ (ok.toInt() + fail.toInt() + 2);
      }
    }
    return s;
  }

  pool.sort((a, b) {
    final c = score(b).compareTo(score(a));
    return c != 0 ? c : 0;
  });
  // 同分（多为全 0 新 Key）→ 游标轮换
  final best = score(pool.first);
  final ties = pool.where((k) => score(k) == best).toList();
  final pick = ties.length == 1 ? ties.first : ties[nextCursor() % ties.length];
  return pick;
}

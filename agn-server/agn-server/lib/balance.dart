/// v1.4.5：提供商余额/用量探测（网关特性续作——quota 轮询）。
///
/// 余额没有统一 API：中转站主流是 one-api 系，实现了 OpenAI 旧版
/// 同构的 /dashboard/billing/subscription（总额度 hard_limit_usd）与
/// /dashboard/billing/usage（当月已用 total_usage，美分）。此处对每个
/// 提供商用其第一个可用 Key 探测，成功记录美元额度；失败标记 unknown
/// （UI 显示"不可用"，不影响其他功能）。
///
/// 轮询：启动即探测一次，之后每 10 分钟自动刷新（后台静默，失败不打扰）。
/// 端点（api.dart 挂载）：
/// - GET  /api/providers/balance          → 读取缓存结果
/// - POST /api/providers/balance/refresh  → 立即触发一轮探测
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'store.dart';

class BalanceProbe {
  /// provName → {state: ok/unknown/unavailable, total, used, unit, checkedAt}
  static final Map<String, Map<String, dynamic>> _balances = {};
  static Timer? _timer;
  static bool _probing = false;

  static Map<String, dynamic> snapshot() => {
        'balances': _balances,
        'probing': _probing,
      };

  /// 启动自动轮询（幂等）：立即探测一次 + 每 10 分钟刷新
  static void startPolling(Store store) {
    _timer ??= Timer.periodic(const Duration(minutes: 10), (_) {
      unawaited(refreshAll(store));
    });
    unawaited(refreshAll(store));
  }

  static void dispose() {
    _timer?.cancel();
    _timer = null;
  }

  /// 探测全部提供商（串行，避免瞬时并发打爆上游）
  static Future<void> refreshAll(Store store) async {
    if (_probing) return;
    _probing = true;
    try {
      for (final p in store.providers) {
        final name = (p['name'] ?? '') as String;
        if (name.isEmpty) continue;
        _balances[name] = await probe(store, p);
      }
    } finally {
      _probing = false;
    }
  }

  /// 探测单个提供商
  static Future<Map<String, dynamic>> probe(
      Store store, Map<String, dynamic> prov) async {
    final base = ((prov['base'] ?? '') as String)
        .replaceAll(RegExp(r'/$'), '');
    final name = (prov['name'] ?? '') as String;
    final checkedAt = DateTime.now().toIso8601String();
    if (base.isEmpty) return {'state': 'unavailable', 'checkedAt': checkedAt};
    // 第一个可用 Key（invalid 的没有余额意义）
    final key = store.keys
        .where((k) => k['prov'] == name && k['status'] != 'invalid')
        .firstOrNull;
    final realKey = (key?['realKey'] ?? '') as String;
    if (realKey.isEmpty) {
      return {'state': 'unavailable', 'checkedAt': checkedAt};
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      // 1) 总额度（one-api / OpenAI 旧版：hard_limit_usd）
      final sub = await _getJson(client,
          '$base/dashboard/billing/subscription', realKey);
      if (sub == null) {
        return {'state': 'unknown', 'checkedAt': checkedAt};
      }
      final total = (sub['hard_limit_usd'] ??
              sub['system_hard_limit_usd'] ??
              sub['total_granted'])
          as num?;
      if (total == null) {
        return {'state': 'unknown', 'checkedAt': checkedAt};
      }
      // 2) 当月已用（total_usage 单位为美分；失败不致命，显示为 0）
      var used = 0.0;
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, 1);
      final us = await _getJson(
          client,
          '$base/dashboard/billing/usage'
          '?start_date=${_isoDate(start)}&end_date=${_isoDate(now.add(const Duration(days: 1)))}',
          realKey);
      final cents = (us?['total_usage']) as num?;
      if (cents != null) used = cents / 100.0;
      return {
        'state': 'ok',
        'total': total.toDouble(),
        'used': used,
        'unit': 'USD',
        'checkedAt': checkedAt,
      };
    } catch (_) {
      return {'state': 'unknown', 'checkedAt': checkedAt};
    } finally {
      client.close(force: true);
    }
  }

  static String _isoDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static Future<Map<String, dynamic>?> _getJson(
      HttpClient client, String url, String key) async {
    try {
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 8));
      req.headers.set('authorization', 'Bearer $key');
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final body = await res.transform(utf8.decoder).join();
      final j = jsonDecode(body);
      return j is Map<String, dynamic> ? j : null;
    } catch (_) {
      return null;
    }
  }
}

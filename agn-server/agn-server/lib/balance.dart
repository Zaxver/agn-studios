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
import 'http_proxy.dart'
    show ProxyConfig, basicAuthHeader, parseProxyConfig, proxyUri, shouldBypassProxy;
import 'balance_template.dart';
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

  /// v1.4.34 审计 M5：余额探测同走全局代理（与主路径一致）。
  static HttpClient mkClient(Store store) {
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    _applyProxy(store, c);
    return c;
  }

  /// 探测单个提供商
  static Future<Map<String, dynamic>> probe(
      Store store, Map<String, dynamic> prov) async {
    final checkedAt = DateTime.now().toIso8601String();
    // v1.4.34 审计 A2b：自定义额度查询模板（URL/头/体模板 + JSONPath 取值）。
    // provider.balance_template 配置（零配置 → 旧行为零回归）：
    //   {
    //     'method': 'GET'|'POST'（默认 GET），
    //     'path':   '/v1/xxx'（相对 base 的路径，支持 {key} 占位符），
    //     'headers': {'x-api-key': '{key}'}（可选，Bearer 之外的自定义鉴权），
    //     'body':    {...}（POST 时发送的 JSON 体，支持 {key} 占位符），
    //     'jsonpath': {
    //       'total': '$.data.quota_limit'（返回值中的总额度路径），
    //       'used':  '$.data.quota_used'（已用路径，可选），
    //       'unit':  'USD'（可选，默认 USD；或 '$.data.unit' 取值路径）
    //     }
    //   }
    final tpl = prov['balance_template'];
    // url（完整地址）或 path（相对 base）任一非空即走模板探测。
    final hasUrl = (tpl?['url'] ?? '').toString().isNotEmpty;
    final hasPath = (tpl?['path'] ?? '').toString().isNotEmpty;
    if (tpl is Map && (hasUrl || hasPath)) {
      return _probeWithTemplate(store, prov, tpl, checkedAt);
    }
    final base = ((prov['base'] ?? '') as String)
        .replaceAll(RegExp(r'/$'), '');
    final name = (prov['name'] ?? '') as String;
    if (base.isEmpty) return {'state': 'unavailable', 'checkedAt': checkedAt};
    // 第一个可用 Key（invalid 的没有余额意义）
    final key = store.keys
        .where((k) => k['prov'] == name && k['status'] != 'invalid')
        .firstOrNull;
    final realKey = (key?['realKey'] ?? '') as String;
    if (realKey.isEmpty) {
      return {'state': 'unavailable', 'checkedAt': checkedAt};
    }

    final client = mkClient(store);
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

  /// v1.4.34 审计 M5：全局代理应用到 client（与 llm._applyProxyIfConfigured
  /// 同语义——读取 config.extras.v1428.proxy，未配置 → 零变化）。
  static void _applyProxy(Store store, HttpClient client) {
    final e = store.config['extras'];
    if (e is! Map) return;
    final v = e['v1428'];
    if (v is! Map) return;
    final ProxyConfig? cfg = parseProxyConfig(v['proxy']);
    if (cfg == null || !cfg.enabled) return;
    client.findProxy = (Uri url) {
      if (shouldBypassProxy(cfg, url.host)) return 'DIRECT';
      final uri = proxyUri(cfg);
      if (uri == null) return 'DIRECT';
      final u = Uri.parse(uri);
      return 'PROXY ${u.host}:${u.port}';
    };
    final auth = basicAuthHeader(cfg);
    client.authenticateProxy =
        (String host, int port, String scheme, String? realm) async {
      if (auth == null) return false;
      final u = Uri.parse(proxyUri(cfg) ?? '');
      if (u.userInfo.isEmpty) return false;
      final colon = u.userInfo.indexOf(':');
      final user = Uri.decodeComponent(
          colon < 0 ? u.userInfo : u.userInfo.substring(0, colon));
      final pass = Uri.decodeComponent(
          colon < 0 ? '' : u.userInfo.substring(colon + 1));
      client.addProxyCredentials(host, port, realm ?? 'Proxy',
          HttpClientBasicCredentials(user, pass));
      return true;
    };
  }

  /// v1.4.34 审计 A2b：模板探测——按 balance_template 请求并取 JSONPath 值。
  static Future<Map<String, dynamic>> _probeWithTemplate(Store store,
      Map<String, dynamic> prov, Map tpl, String checkedAt) async {
    // v1.4.34 审计 A2b（第三十九批）：复用公共模块 balance_template.dart。
    // 请求构造（url 完整地址优先 / path 相对 base 兼容、{key}{model} 插值、
    // 默认 Bearer + 模板头覆盖）全部委托 buildBalanceRequest；JSONPath 取值
    // （含引号键增强）委托公共 jsonPath。本方法仅保留 HTTP 发送与结果组装。
    final base = ((prov['base'] ?? '') as String)
        .replaceAll(RegExp(r'/$'), '');
    final name = (prov['name'] ?? '') as String;
    final urlTpl = (tpl['url'] ?? '').toString();
    if (base.isEmpty && urlTpl.isEmpty) {
      return {'state': 'unavailable', 'checkedAt': checkedAt};
    }
    final key = store.keys
        .where((k) => k['prov'] == name && k['status'] != 'invalid')
        .firstOrNull;
    final realKey = (key?['realKey'] ?? '') as String;
    if (realKey.isEmpty) {
      return {'state': 'unavailable', 'checkedAt': checkedAt};
    }
    // {model} 占位符替换源：该 provider 的第一个模型（找不到为空串）。
    final model = store.models
        .where((m) => m['prov'] == name)
        .map((m) => (m['id'] ?? '').toString())
        .firstWhere((id) => id.isNotEmpty, orElse: () => '');
    final built = buildBalanceRequest(tpl,
        key: realKey, model: model, baseUrl: base);
    final client = mkClient(store);
    try {
      final uri = Uri.parse(built['url'] as String);
      final HttpClientRequest req;
      if (built['method'] == 'POST') {
        req = await client.postUrl(uri).timeout(const Duration(seconds: 8));
      } else {
        req = await client.getUrl(uri).timeout(const Duration(seconds: 8));
      }
      (built['headers'] as Map<String, String>)
          .forEach((k, v) => req.headers.set(k, v));
      if (built['method'] == 'POST') {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode((built['body'] ?? '') as String));
      }
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return {'state': 'unknown', 'checkedAt': checkedAt};
      }
      final jRaw = jsonDecode(await res.transform(utf8.decoder).join());
      if (jRaw is! Map) {
        return {'state': 'unknown', 'checkedAt': checkedAt};
      }
      final j = Map<String, dynamic>.from(jRaw);
      final jp = tpl['jsonpath'];
      final jpMap = jp is Map
          ? Map<String, dynamic>.from(jp)
          : const <String, dynamic>{};
      final total = jsonPath(j, (jpMap['total'] ?? '').toString());
      if (total is! num) {
        return {'state': 'unknown', 'checkedAt': checkedAt};
      }
      var used = 0.0;
      final usedRaw = jsonPath(j, (jpMap['used'] ?? '').toString());
      if (usedRaw is num) used = usedRaw.toDouble();
      // unit：字面量或 $.path 取值；缺省 USD
      final unitSpec = (jpMap['unit'] ?? 'USD').toString();
      final unitRaw = jsonPath(j, unitSpec);
      final unit = unitRaw is String ? unitRaw : unitSpec;
      return {
        'state': 'ok',
        'total': total.toDouble(),
        'used': used,
        'unit': unit,
        'checkedAt': checkedAt,
        'template': true,
      };
    } catch (_) {
      return {'state': 'unknown', 'checkedAt': checkedAt};
    } finally {
      client.close(force: true);
    }
  }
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

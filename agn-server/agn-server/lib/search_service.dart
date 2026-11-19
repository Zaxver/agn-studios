/// v1.4.24 / v1.4.33 P1-12：联网搜索执行层 —— 统一驱动 HTML 型与
/// 12 家 API 型 provider（新增 firecrawl/perplexity/linkup/zhipu）。
/// 仅依赖 dart:io 的 HttpClient + search_providers.dart 的纯函数；
/// 本层不联网校验 key，未配置/异常由 makeSearchOutcome 如实报错。
library;

import 'dart:convert';
import 'dart:io';
import 'search_providers.dart';

const Duration _timeout = Duration(seconds: 8);

/// 审计 2026-11 §二.8 + bug #4：搜索 fallback 链。
/// 单 provider 畸形响应/网络失败时，此前直接「本轮无结果」返回空——
/// 搜索突然空了。本链按配置顺序依次尝试多个 provider：
///   1) 主 provider 成功 → 直接返回（行为与原 performSearch 一致）；
///   2) 主 provider 失败且有 fallback → 逐个降级尝试；
///   3) 全部失败 → 返回收集到的全部失败原因（如实标注，绝不伪造）；
///   4) 多 provider 成功（aggregate 模式）→ 结果合并 + URL 去重。
/// 配置（search 段）：
///   fallback_providers: ['tavily', 'brave', 'ddg']（可选，按序尝试）
///   aggregate: true（可选，默认 false = 降级模式，仅失败才切下一个）
/// fail_visible 语义不变：失败链全部失败时按 failVisible 回传原因。
Future<SearchOutcome> performSearchWithFallback({
  required String query,
  required Map<String, dynamic> searchCfg,
  int maxResults = 5,
  void Function(String level, String msg)? log,
}) async {
  final chain = <SearchProvider>[
    resolveSearchProvider(searchCfg['provider']),
  ];
  for (final raw in ((searchCfg['fallback_providers'] ?? const [])
          as List)
      .toList()) {
    final p = resolveSearchProvider(raw);
    if (!chain.contains(p)) chain.add(p);
  }
  if (chain.length == 1) {
    // 无 fallback 配置：行为与原 performSearch 完全一致（零回归）。
    return performSearch(
        query: query, searchCfg: searchCfg, maxResults: maxResults, log: log);
  }
  final aggregate = (searchCfg['aggregate'] ?? false) == true;
  final errors = <String>[];
  final seenUrls = <String>{};
  final merged = <SearchHit>[];
  var anyOk = false;
  for (var i = 0; i < chain.length; i++) {
    final cfg = <String, dynamic>{...searchCfg, 'provider': searchProviderName(chain[i])};
    final outcome = await performSearch(
        query: query, searchCfg: cfg, maxResults: maxResults, log: log);
    if (outcome.ok && outcome.hits.isNotEmpty) {
      anyOk = true;
      if (!aggregate) {
        // 降级模式：第一个成功者胜出（返回原始 outcome，保持 hits 原样）。
        if (i > 0) {
          log?.call('info', '搜索降级成功：主 provider 失败，'
              '${searchProviderName(chain[i])} 兜底返回 ${outcome.hits.length} 条');
        }
        return outcome;
      }
      for (final h in outcome.hits) {
        var key = h.url.isEmpty ? '${h.title}|${h.snippet}' : h.url;
        if (seenUrls.contains(key)) continue;
        seenUrls.add(key);
        merged.add(h);
        if (merged.length >= maxResults) break;
      }
      if (merged.length >= maxResults) break;
    } else {
      final reason = outcome.ok
          ? '${searchProviderName(chain[i])}：未解析到结果'
          : '${searchProviderName(chain[i])}：${outcome.error}';
      errors.add(reason);
      log?.call('warn', '搜索 provider 失败：$reason');
    }
  }
  if (anyOk) {
    return SearchOutcome(
        hits: merged, failVisible: (searchCfg['fail_visible'] ?? true) == true);
  }
  return SearchOutcome(
    error: errors.isEmpty ? '全部搜索 provider 均未返回结果' : '搜索链全部失败：${errors.join('；')}',
    failVisible: (searchCfg['fail_visible'] ?? true) == true,
  );
}

/// 执行一次联网搜索，返回统一 [SearchOutcome]（成功/失败同构，绝不抛出）。
/// - [searchCfg]：search 配置段（provider / api_key / custom_endpoint /
///   max_results / fail_visible 等）。
/// - [maxResults]：解析结果上限，透传给 [makeSearchOutcome]。
/// - [log]：可选日志回调 `(level, msg)`。
Future<SearchOutcome> performSearch({
  required String query,
  required Map<String, dynamic> searchCfg,
  int maxResults = 5,
  void Function(String level, String msg)? log,
}) async {
  final provider = resolveSearchProvider(searchCfg['provider']);
  final failVisible = (searchCfg['fail_visible'] ?? true) == true;
  final client = HttpClient();
  String body = '';
  var statusCode = 0;
  String? err;
  try {
    final spec = buildApiSearchSpec(provider, query, searchCfg);
    final HttpClientRequest req;
    if (spec != null) {
      req = await client.openUrl(spec.method, spec.uri);
      spec.headers.forEach((k, v) => req.headers.set(k, v));
      if (spec.body != null) {
        req.add(utf8.encode(spec.body!));
      }
    } else {
      req = await client.getUrl(buildSearchUri(provider, query,
          customEndpoint: (searchCfg['custom_endpoint'] ?? '').toString()));
      req.headers.set('user-agent', 'Mozilla/5.0 (AGN-Server)');
    }
    final res = await req.close().timeout(_timeout);
    statusCode = res.statusCode;
    body = await res.transform(utf8.decoder).join().timeout(_timeout);
    log?.call('info',
        '搜索请求完成[${searchProviderName(provider)}]: HTTP $statusCode');
  } catch (e) {
    err = '网络请求失败: $e';
    statusCode = 0;
    log?.call('warn', err);
  } finally {
    client.close();
  }
  return makeSearchOutcome(provider, body,
      statusCode: statusCode,
      failVisible: failVisible,
      networkError: err,
      maxResults: maxResults);
}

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
  // v1.4.34 审计 O2：QuickJS 桥与工作区目录透传（仅 provider=js 分支消费）。
  JsEval? jsEval,
  String? workspaceDir,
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
        query: query, searchCfg: searchCfg, maxResults: maxResults, log: log,
        jsEval: jsEval, workspaceDir: workspaceDir);
  }
  final aggregate = (searchCfg['aggregate'] ?? false) == true;
  final errors = <String>[];
  final seenUrls = <String>{};
  final merged = <SearchHit>[];
  var anyOk = false;
  for (var i = 0; i < chain.length; i++) {
    final cfg = <String, dynamic>{...searchCfg, 'provider': searchProviderName(chain[i])};
    final outcome = await performSearch(
        query: query, searchCfg: cfg, maxResults: maxResults, log: log,
        jsEval: jsEval, workspaceDir: workspaceDir);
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
/// v1.4.34 审计 O2：provider=js 时走 QuickJS 两段式契约——
/// jsEval 桥（由 llm.dart 经 `_bridgeTool('js_eval')` 注入）→ buildRequest
/// 构造请求 → Dart 发 HTTP → parseResponse 解析结果。jsEval 未注入时
/// 如实报错，绝不回落到其他 provider 伪造成功。
Future<SearchOutcome> performSearch({
  required String query,
  required Map<String, dynamic> searchCfg,
  int maxResults = 5,
  void Function(String level, String msg)? log,
  JsEval? jsEval,
  String? workspaceDir,
}) async {
  final provider = resolveSearchProvider(searchCfg['provider']);
  final failVisible = (searchCfg['fail_visible'] ?? true) == true;
  // v1.4.34 审计 O2：js 源专用路径。
  if (provider == SearchProvider.js) {
    return _performJsSearch(query, searchCfg,
        jsEval: jsEval,
        maxResults: maxResults,
        failVisible: failVisible,
        workspaceDir: workspaceDir,
        log: log);
  }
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

// ───────── v1.4.34 审计 O2：js 源专用执行路径 ─────────
/// js 源两段式执行：QuickJS eval buildRequest → Dart HttpClient 发请求 →
/// QuickJS eval parseResponse → SearchOutcome。每一步失败如实返回 error，
/// 绝不伪造结果、绝不静默回落到其他 provider。
/// 脚本来源：searchCfg['js_script']（内联）优先；否则 js_script_path（相对
/// [workspaceDir] 的路径，读文件展开；文件不存在 → 如实报错）。
Future<SearchOutcome> _performJsSearch(
    String query, Map<String, dynamic> searchCfg,
    {JsEval? jsEval,
    int maxResults = 5,
    bool failVisible = true,
    String? workspaceDir,
    void Function(String level, String msg)? log}) async {
  // 1) 脚本来源解析（内联优先，文件其次）。
  var script = (searchCfg['js_script'] ?? '').toString();
  if (script.trim().isEmpty) {
    final scriptPath = (searchCfg['js_script_path'] ?? '').toString().trim();
    if (scriptPath.isEmpty) {
      return SearchOutcome(
          error: 'js 源未配置脚本（js_script / js_script_path）',
          failVisible: failVisible);
    }
    if (workspaceDir == null || workspaceDir.isEmpty) {
      return SearchOutcome(
          error: 'js_script_path 需要工作区目录（workspaceDir 未提供）',
          failVisible: failVisible);
    }
    final f = File('$workspaceDir/$scriptPath');
    if (!f.existsSync()) {
      return SearchOutcome(
          error: 'js_script_path 文件不存在：$scriptPath', failVisible: failVisible);
    }
    try {
      script = f.readAsStringSync();
    } catch (e) {
      return SearchOutcome(
          error: '读取 js_script_path 失败：$e', failVisible: failVisible);
    }
  }
  final timeoutSec =
      int.tryParse((searchCfg['js_timeout'] ?? 10).toString()) ?? 10;
  // 2) QuickJS eval buildRequest → ApiSearchSpec。
  final specResult = await buildJsSearchSpec(script, query, searchCfg,
      jsEval: jsEval, timeoutSec: timeoutSec);
  if (specResult.error != null || specResult.spec == null) {
    log?.call('warn', 'js 搜索源构造失败：${specResult.error}');
    return SearchOutcome(
        error: 'js 搜索源 buildRequest 失败：${specResult.error}',
        failVisible: failVisible);
  }
  final spec = specResult.spec!;
  log?.call('info', 'js 搜索源请求就绪：${spec.method} ${spec.uri}');
  // 3) Dart 侧发 HTTP（网络留在 Dart，脚本不联网）。
  final client = HttpClient();
  String body = '';
  var statusCode = 0;
  String? err;
  try {
    final req = await client.openUrl(spec.method, spec.uri);
    if (spec.headers.isNotEmpty) {
      spec.headers.forEach((k, v) => req.headers.set(k, v));
    }
    if (spec.body != null && spec.body!.isNotEmpty) {
      req.add(utf8.encode(spec.body!));
    }
    final res = await req.close().timeout(_timeout);
    statusCode = res.statusCode;
    body = await res.transform(utf8.decoder).join().timeout(_timeout);
    log?.call('info', 'js 搜索源请求完成: HTTP $statusCode');
  } catch (e) {
    err = 'js 搜索源网络请求失败: $e';
    log?.call('warn', err);
  } finally {
    client.close();
  }
  if (err != null) {
    return SearchOutcome(error: err, failVisible: failVisible);
  }
  // 4) QuickJS eval parseResponse → List<SearchHit>。
  final parseResult = await parseJsSearchResults(script, body, statusCode, query,
      jsEval: jsEval, timeoutSec: timeoutSec, maxResults: maxResults);
  if (parseResult.error != null) {
    log?.call('warn', 'js 搜索源解析失败：${parseResult.error}');
    return SearchOutcome(
        error: 'js 搜索源 parseResponse 失败：${parseResult.error}',
        failVisible: failVisible);
  }
  return SearchOutcome(hits: parseResult.hits, failVisible: failVisible);
}

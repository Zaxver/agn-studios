/// v1.4.24 / v1.4.33 P1-12：联网搜索执行层 —— 统一驱动 HTML 型与
/// 12 家 API 型 provider（新增 firecrawl/perplexity/linkup/zhipu）。
/// 仅依赖 dart:io 的 HttpClient + search_providers.dart 的纯函数；
/// 本层不联网校验 key，未配置/异常由 makeSearchOutcome 如实报错。
library;

import 'dart:convert';
import 'dart:io';

import 'search_providers.dart';

const Duration _timeout = Duration(seconds: 8);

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

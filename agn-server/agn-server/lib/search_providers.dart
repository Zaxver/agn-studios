/// v1.4.23 链路核心纯函数集（二）：可配置搜索 provider + 失败可见。
/// 纯 Dart SDK；本文件不发起网络请求（抓取由 llm.dart 完成），只负责
/// provider 选择、URL 构造、结果解析与统一返回结构，便于独立测试。
library;

import 'dart:convert';

/// 支持的搜索 provider。
enum SearchProvider { ddg, bing, custom }

/// 从配置值解析 provider，未知/空 → 默认 ddg。
SearchProvider resolveSearchProvider(dynamic raw) {
  switch (raw.toString().toLowerCase().trim()) {
    case 'bing':
      return SearchProvider.bing;
    case 'custom':
      return SearchProvider.custom;
    case 'ddg':
    default:
      return SearchProvider.ddg;
  }
}

String searchProviderName(SearchProvider p) =>
    const <SearchProvider, String>{
      SearchProvider.ddg: 'ddg',
      SearchProvider.bing: 'bing',
      SearchProvider.custom: 'custom',
    }[p]!;

/// 构造搜索请求 Uri。custom 用 [customEndpoint]（为空时退回 ddg 地址）；
/// 支持 `{q}` 占位符，否则自动追加 `?q=` / `&q=`。
Uri buildSearchUri(SearchProvider p, String query,
    {String customEndpoint = ''}) {
  final q = Uri.encodeQueryComponent(query);
  switch (p) {
    case SearchProvider.bing:
      return Uri.parse('https://www.bing.com/search?q=$q');
    case SearchProvider.custom:
      final ep = customEndpoint.trim();
      if (ep.isEmpty) {
        return Uri.parse('https://html.duckduckgo.com/html/?q=$q');
      }
      if (ep.contains('{q}')) {
        return Uri.parse(ep.replaceAll('{q}', q));
      }
      final sep = ep.contains('?') ? '&' : '?';
      return Uri.parse('$ep$sep' 'q=$q');
    case SearchProvider.ddg:
      return Uri.parse('https://html.duckduckgo.com/html/?q=$q');
  }
}

/// 统一搜索结果条目。
class SearchHit {
  final String title;
  final String snippet;
  final String url;
  const SearchHit({required this.title, this.snippet = '', this.url = ''});

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'title': title, 'snippet': snippet, 'url': url};
}

/// 统一返回结构（成功/失败同构）。
class SearchOutcome {
  final List<SearchHit> hits;
  final String? error; // 非 null = 失败原因
  final bool failVisible; // search.fail_visible
  const SearchOutcome(
      {this.hits = const <SearchHit>[], this.error, this.failVisible = true});

  bool get ok => error == null;

  /// 供注入用户上下文 / status 事件的可见文本。
  /// 成功：结果条目；失败且 failVisible：明确写出失败原因（绝不静默吞掉）；
  /// 失败且 !failVisible：空串（调用方仍须记日志）。
  String toVisibleText() {
    if (ok) {
      if (hits.isEmpty) return '';
      return <String>[
        for (final h in hits)
          '- ${h.title}${h.snippet.isNotEmpty ? '：${h.snippet}' : ''}'
              '${h.url.isNotEmpty ? '（${h.url}）' : ''}',
      ].join('\n');
    }
    if (!failVisible) return '';
    return '【联网搜索失败】原因：$error。'
        '请稍后重试、更换搜索提供商，或改用其他方式获取信息。';
  }
}

/// 解析 provider 返回的 HTML/JSON 为统一结果。
List<SearchHit> parseSearchResults(SearchProvider p, String body) {
  switch (p) {
    case SearchProvider.bing:
      return _parseBing(body);
    case SearchProvider.custom:
      return _parseCustom(body);
    case SearchProvider.ddg:
      return _parseDdg(body);
  }
}

String _clean(String s) => s
    .replaceAll(RegExp(r'<[^>]+>'), '')
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#x27;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&nbsp;', ' ')
    .trim();

List<SearchHit> _parseDdg(String html) {
  final re = RegExp(
      r'<a[^>]*class="result__a"[^>]*>(.*?)</a>.*?class="result__snippet"[^>]*>(.*?)</a>',
      multiLine: true,
      dotAll: true);
  return <SearchHit>[
    for (final m in re.allMatches(html).take(5))
      SearchHit(
          title: _clean(m.group(1) ?? ''),
          snippet: _clean(m.group(2) ?? '')),
  ];
}

List<SearchHit> _parseBing(String html) {
  final re = RegExp(r'<li[^>]*class="b_algo"[^>]*>(.*?)</li>',
      multiLine: true, dotAll: true);
  final hits = <SearchHit>[];
  for (final m in re.allMatches(html).take(5)) {
    final block = m.group(1) ?? '';
    final a = RegExp(r'<h2[^>]*>\s*<a[^>]*href="([^"]*)"[^>]*>(.*?)</a>',
            dotAll: true)
        .firstMatch(block);
    if (a == null) continue;
    final p = RegExp(r'<p[^>]*>(.*?)</p>', dotAll: true).firstMatch(block);
    hits.add(SearchHit(
      title: _clean(a.group(2) ?? ''),
      snippet: _clean(p?.group(1) ?? ''),
      url: a.group(1) ?? '',
    ));
  }
  return hits;
}

List<SearchHit> _parseCustom(String body) {
  final t = body.trimLeft();
  if (t.startsWith('{') || t.startsWith('[')) {
    try {
      final j = jsonDecode(body);
      final list = j is List ? j : (j is Map ? j['results'] : null);
      if (list is List) {
        return <SearchHit>[
          for (final e in list.take(5))
            if (e is Map)
              SearchHit(
                title: (e['title'] ?? '').toString(),
                snippet: (e['snippet'] ?? e['content'] ?? '').toString(),
                url: (e['url'] ?? '').toString(),
              ),
        ];
      }
    } catch (_) {}
  }
  // 纯文本兜底：按行取前 5 条非空行。
  return <SearchHit>[
    for (final l in body.split('\n').where((l) => l.trim().isNotEmpty).take(5))
      SearchHit(title: l.trim()),
  ];
}

/// 根据抓取结果构造统一返回（含失败可见判定）。
/// [networkError] 非空时优先作为失败原因；否则非 200 或解析为空都视为失败。
SearchOutcome makeSearchOutcome(
  SearchProvider provider,
  String body, {
  required int statusCode,
  required bool failVisible,
  String? networkError,
}) {
  if (networkError != null) {
    return SearchOutcome(error: networkError, failVisible: failVisible);
  }
  if (statusCode != 200) {
    return SearchOutcome(
        error: 'HTTP $statusCode（搜索服务返回非成功状态）',
        failVisible: failVisible);
  }
  final hits = parseSearchResults(provider, body);
  if (hits.isEmpty) {
    return SearchOutcome(
      error: '未解析到搜索结果（页面结构可能已变化或服务不可用）',
      failVisible: failVisible,
    );
  }
  return SearchOutcome(hits: hits, failVisible: failVisible);
}

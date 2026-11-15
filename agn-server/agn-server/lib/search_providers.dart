/// v1.4.23 链路核心纯函数集（二）：可配置搜索 provider + 失败可见。
/// 纯 Dart SDK；本文件不发起网络请求（抓取由 llm.dart 完成），只负责
/// provider 选择、URL 构造、结果解析与统一返回结构，便于独立测试。
/// v1.4.24：新增 API 型搜索 provider（tavily/exa/jina/brave/searxng）的
/// 请求规格构造与 JSON 解析；HTML 路径（ddg/bing/custom）行为保持不变。
library;

import 'dart:convert';

/// 支持的搜索 provider。
enum SearchProvider {
  ddg,
  bing,
  tavily,
  exa,
  jina,
  brave,
  searxng,
  // v1.4.33 P1-12：新增 4 家可配置 API 型 provider。
  firecrawl,
  perplexity,
  linkup,
  zhipu,
  custom,
}

/// 从配置值解析 provider，未知/空 → 默认 ddg。
SearchProvider resolveSearchProvider(dynamic raw) {
  switch (raw.toString().toLowerCase().trim()) {
    case 'bing':
      return SearchProvider.bing;
    case 'custom':
      return SearchProvider.custom;
    case 'tavily':
      return SearchProvider.tavily;
    case 'exa':
      return SearchProvider.exa;
    case 'jina':
      return SearchProvider.jina;
    case 'brave':
      return SearchProvider.brave;
    case 'searxng':
      return SearchProvider.searxng;
    case 'firecrawl':
      return SearchProvider.firecrawl;
    case 'perplexity':
    case 'sonar':
      return SearchProvider.perplexity;
    case 'linkup':
      return SearchProvider.linkup;
    case 'zhipu':
    case 'bigmodel':
    case 'glm':
      return SearchProvider.zhipu;
    case 'ddg':
    default:
      return SearchProvider.ddg;
  }
}

String searchProviderName(SearchProvider p) =>
    const <SearchProvider, String>{
      SearchProvider.ddg: 'ddg',
      SearchProvider.bing: 'bing',
      SearchProvider.tavily: 'tavily',
      SearchProvider.exa: 'exa',
      SearchProvider.jina: 'jina',
      SearchProvider.brave: 'brave',
      SearchProvider.searxng: 'searxng',
      SearchProvider.firecrawl: 'firecrawl',
      SearchProvider.perplexity: 'perplexity',
      SearchProvider.linkup: 'linkup',
      SearchProvider.zhipu: 'zhipu',
      SearchProvider.custom: 'custom',
    }[p]!;

/// 是否为走 [buildApiSearchSpec] 请求规格的 API 型 provider。
bool isApiSearchProvider(SearchProvider p) => p != SearchProvider.ddg &&
    p != SearchProvider.bing &&
    p != SearchProvider.custom;

/// 构造搜索请求 Uri。custom 用 [customEndpoint]（为空时退回 ddg 地址）；
/// 支持 `{q}` 占位符，否则自动追加 `?q=` / `&q=`。
/// API 型 provider 不走此 HTML 路径，统一兜底到 ddg 地址。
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
    case SearchProvider.tavily:
    case SearchProvider.exa:
    case SearchProvider.jina:
    case SearchProvider.brave:
    case SearchProvider.searxng:
    case SearchProvider.firecrawl:
    case SearchProvider.perplexity:
    case SearchProvider.linkup:
    case SearchProvider.zhipu:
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

// ───────── v1.4.24：API 型搜索请求规格 ─────────

/// API 型搜索服务的请求规格（URL / 方法 / 头 / 请求体）。
/// HTML 型 provider（ddg/bing/custom）由 [buildSearchUri] 走抓取路径，
/// [buildApiSearchSpec] 对它们返回 null。
class ApiSearchSpec {
  final Uri uri;
  final String method;
  final Map<String, String> headers;
  final String? body;
  const ApiSearchSpec({
    required this.uri,
    required this.method,
    this.headers = const <String, String>{},
    this.body,
  });
}

int _maxResults(dynamic raw) {
  final n = raw is int ? raw : int.tryParse(raw.toString()) ?? 5;
  if (n < 1) return 1;
  if (n > 20) return 20;
  return n;
}

/// 为 API 型 provider 构造请求规格；ddg/bing/custom 返回 null。
/// `<n>` = cfg['max_results']，默认 5，clamp 1..20。
ApiSearchSpec? buildApiSearchSpec(
    SearchProvider p, String query, Map<String, dynamic> cfg) {
  final apiKey = (cfg['api_key'] ?? '').toString();
  final n = _maxResults(cfg['max_results']);
  switch (p) {
    case SearchProvider.tavily:
      return ApiSearchSpec(
        uri: Uri.parse('https://api.tavily.com/search'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode(<String, dynamic>{
          'query': query,
          'max_results': n,
          'search_depth': 'basic',
        }),
      );
    case SearchProvider.exa:
      return ApiSearchSpec(
        uri: Uri.parse('https://api.exa.ai/search'),
        method: 'POST',
        headers: <String, String>{
          'x-api-key': apiKey,
          'content-type': 'application/json',
        },
        body: jsonEncode(<String, dynamic>{
          'query': query,
          'numResults': n,
          'contents': <String, dynamic>{'text': true},
        }),
      );
    case SearchProvider.jina:
      return ApiSearchSpec(
        uri: Uri.parse('https://s.jina.ai/${Uri.encodeComponent(query)}'),
        method: 'GET',
        headers: <String, String>{
          if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
          'Accept': 'application/json',
        },
      );
    case SearchProvider.brave:
      return ApiSearchSpec(
        uri: Uri.parse('https://api.search.brave.com/res/v1/web/search'
            '?q=${Uri.encodeQueryComponent(query)}&count=$n'),
        method: 'GET',
        headers: <String, String>{
          'X-Subscription-Token': apiKey,
          'Accept': 'application/json',
        },
      );
    case SearchProvider.searxng:
      final ep = (cfg['custom_endpoint'] ?? '').toString().trim();
      final base = ep.isEmpty ? 'https://searx.be/search' : ep;
      final q = Uri.encodeQueryComponent(query);
      final String url;
      if (base.contains('{q}')) {
        url = base.replaceAll('{q}', q);
      } else {
        final sep = base.contains('?') ? '&' : '?';
        url = '$base${sep}q=$q&format=json';
      }
      return ApiSearchSpec(
        uri: Uri.parse(url),
        method: 'GET',
        headers: const <String, String>{'Accept': 'application/json'},
      );
    // v1.4.33 P1-12：4 家新增 API provider。请求规格按各家公开搜索端点
    // 构造；本层只构造/解析，不联网、不校验 key。真连通需用户配置
    // api_key 且联网，未配置/返回异常由 makeSearchOutcome 如实报错，
    // 绝不伪造命中。字段名差异由解析层做多路径容错。
    case SearchProvider.firecrawl:
      return ApiSearchSpec(
        uri: Uri.parse('https://api.firecrawl.dev/v1/search'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode(<String, dynamic>{'query': query, 'limit': n}),
      );
    case SearchProvider.perplexity:
      return ApiSearchSpec(
        uri: Uri.parse('https://api.perplexity.ai/chat/completions'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode(<String, dynamic>{
          'model': 'sonar',
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': query},
          ],
          'return_citations': true,
        }),
      );
    case SearchProvider.linkup:
      return ApiSearchSpec(
        uri: Uri.parse('https://api.linkup.so/v1/search'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode(<String, dynamic>{
          'q': query,
          'depth': 'standard',
          'outputType': 'searchResults',
        }),
      );
    case SearchProvider.zhipu:
      return ApiSearchSpec(
        uri: Uri.parse('https://open.bigmodel.cn/api/paas/v4/chat/completions'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode(<String, dynamic>{
          'model': 'glm-4-plus',
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': query},
          ],
          'tools': <Map<String, dynamic>>[
            <String, dynamic>{
              'type': 'web_search',
              'web_search': <String, dynamic>{'enable': true},
            },
          ],
        }),
      );
    case SearchProvider.ddg:
    case SearchProvider.bing:
    case SearchProvider.custom:
      return null;
  }
}

/// 解析 provider 返回的 HTML/JSON 为统一结果。
/// 旧 HTML provider（ddg/bing/custom）行为不变；新 API provider 解析 JSON，
/// 最多 [maxResults] 条。
List<SearchHit> parseSearchResults(SearchProvider p, String body,
    {int maxResults = 5}) {
  switch (p) {
    case SearchProvider.bing:
      return _parseBing(body);
    case SearchProvider.custom:
      return _parseCustom(body);
    case SearchProvider.ddg:
      return _parseDdg(body);
    case SearchProvider.tavily:
      return _parseJsonHits(body, maxResults,
          root: 'results', title: 'title', url: 'url', content: 'content');
    case SearchProvider.exa:
      return _parseJsonHits(body, maxResults,
          root: 'results', title: 'title', url: 'url', content: 'text');
    case SearchProvider.jina:
      return _parseJina(body, maxResults);
    case SearchProvider.brave:
      return _parseJsonHits(body, maxResults,
          root: 'web.results',
          title: 'title',
          url: 'url',
          content: 'description');
    case SearchProvider.searxng:
      return _parseJsonHits(body, maxResults,
          root: 'results', title: 'title', url: 'url', content: 'content');
    case SearchProvider.firecrawl:
      return _parseFlexibleHits(body, maxResults,
          roots: <String>['data', 'results'],
          titles: <String>['title'],
          urls: <String>['url', 'link'],
          contents: <String>['description', 'content', 'markdown']);
    case SearchProvider.perplexity:
      return _parsePerplexity(body, maxResults);
    case SearchProvider.linkup:
      return _parseFlexibleHits(body, maxResults,
          roots: <String>['results', 'sources'],
          titles: <String>['name', 'title'],
          urls: <String>['url', 'link'],
          contents: <String>['content', 'snippet']);
    case SearchProvider.zhipu:
      return _parseFlexibleHits(body, maxResults,
          roots: <String>['web_search', 'search_result', 'search_results'],
          titles: <String>['title'],
          urls: <String>['link', 'url', 'media'],
          contents: <String>['content', 'snippet']);
  }
}

/// 按 `.` 分隔的 JSON 路径取列表，并映射为 [SearchHit]。
List<SearchHit> _parseJsonHits(String body, int maxResults,
    {required String root,
    required String title,
    required String url,
    required String content}) {
  try {
    dynamic node = jsonDecode(body);
    for (final key in root.split('.')) {
      if (node is! Map) return const <SearchHit>[];
      node = node[key];
    }
    if (node is! List) return const <SearchHit>[];
    return <SearchHit>[
      for (final e in node.take(maxResults))
        if (e is Map)
          SearchHit(
            title: (e[title] ?? '').toString(),
            snippet: (e[content] ?? '').toString(),
            url: (e[url] ?? '').toString(),
          ),
    ];
  } catch (_) {
    return const <SearchHit>[];
  }
}

/// v1.4.33 P1-12：多字段名容错的 JSON 命中解析。
/// 新 API provider 不同版本/端点的列表路径与字段名略有差异，故按
/// [roots] 依次尝试取列表，每条命中按 [titles]/[urls]/[contents] 顺序取
/// 第一个非空值。畸形输入 / 路径不命中一律返回空（绝不伪造、绝不抛出）。
List<SearchHit> _parseFlexibleHits(
  String body,
  int maxResults, {
  required List<String> roots,
  required List<String> titles,
  required List<String> urls,
  required List<String> contents,
}) {
  try {
    final j = jsonDecode(body);
    if (j is! Map) return const <SearchHit>[];
    List<dynamic>? list;
    for (final root in roots) {
      dynamic node = j;
      var ok = true;
      for (final key in root.split('.')) {
        if (node is! Map) {
          ok = false;
          break;
        }
        node = node[key];
      }
      if (ok && node is List) {
        list = node;
        break;
      }
    }
    if (list == null) return const <SearchHit>[];
    String pick(Map<dynamic, dynamic> e, List<String> keys) {
      for (final k in keys) {
        final v = e[k];
        if (v != null && v.toString().trim().isNotEmpty) return v.toString();
      }
      return '';
    }

    return <SearchHit>[
      for (final e in list.take(maxResults))
        if (e is Map)
          SearchHit(
            title: pick(e, titles),
            url: pick(e, urls),
            snippet: pick(e, contents),
          ),
    ];
  } catch (_) {
    return const <SearchHit>[];
  }
}

/// Perplexity Sonar：`choices[0].message.content` 综述 + 顶层
/// `citations`（URL 列表）逐条转命中。畸形输入返回空，不抛。
List<SearchHit> _parsePerplexity(String body, int maxResults) {
  try {
    final j = jsonDecode(body);
    if (j is! Map) return const <SearchHit>[];
    final out = <SearchHit>[];
    final choices = j['choices'];
    if (choices is List && choices.isNotEmpty && choices.first is Map) {
      final msg = (choices.first as Map)['message'];
      if (msg is Map) {
        final content = (msg['content'] ?? '').toString().trim();
        if (content.isNotEmpty) {
          out.add(SearchHit(title: 'Perplexity 综述', snippet: content));
        }
      }
    }
    final citations = j['citations'];
    if (citations is List) {
      final remain = maxResults - out.length;
      if (remain > 0) {
        for (final c in citations.take(remain)) {
          final u = c.toString().trim();
          if (u.isEmpty) continue;
          var host = u;
          final uri = Uri.tryParse(u);
          if (uri != null && uri.host.isNotEmpty) host = uri.host;
          out.add(SearchHit(title: host, url: u));
        }
      }
    }
    return out;
  } catch (_) {
    return const <SearchHit>[];
  }
}

List<SearchHit> _textLines(String body, int maxResults) => <SearchHit>[
      for (final l in body
          .split('\n')
          .where((l) => l.trim().isNotEmpty)
          .take(maxResults))
        SearchHit(title: l.trim()),
    ];

List<SearchHit> _parseJina(String body, int maxResults) {
  final t = body.trimLeft();
  if (!t.startsWith('{') && !t.startsWith('[')) {
    return _textLines(body, maxResults);
  }
  try {
    final j = jsonDecode(body);
    final list = j is Map ? j['data'] : (j is List ? j : null);
    if (list is! List) return _textLines(body, maxResults);
    return <SearchHit>[
      for (final e in list.take(maxResults))
        if (e is Map)
          SearchHit(
            title: (e['title'] ?? '').toString(),
            snippet: (e['content'] ?? '').toString(),
            url: (e['url'] ?? '').toString(),
          ),
    ];
  } catch (_) {
    return _textLines(body, maxResults);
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
  int maxResults = 5,
}) {
  if (networkError != null) {
    return SearchOutcome(error: networkError, failVisible: failVisible);
  }
  if (statusCode != 200) {
    return SearchOutcome(
        error: 'HTTP $statusCode（搜索服务返回非成功状态）',
        failVisible: failVisible);
  }
  final hits = parseSearchResults(provider, body, maxResults: maxResults);
  if (hits.isEmpty) {
    return SearchOutcome(
      error: '未解析到搜索结果（页面结构可能已变化或服务不可用）',
      failVisible: failVisible,
    );
  }
  return SearchOutcome(hits: hits, failVisible: failVisible);
}

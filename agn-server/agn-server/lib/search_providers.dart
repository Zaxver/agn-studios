/// v1.4.23 链路核心纯函数集（二）：可配置搜索 provider + 失败可见。
/// 纯 Dart SDK；本文件不发起网络请求（抓取由 llm.dart 完成），只负责
/// provider 选择、URL 构造、结果解析与统一返回结构，便于独立测试。
/// v1.4.24：新增 API 型搜索 provider（tavily/exa/jina/brave/searxng）的
/// 请求规格构造与 JSON 解析；HTML 路径（ddg/bing/custom）行为保持不变。
library;

import 'dart:async';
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
  // v1.4.34 审计 O2：JS 自定义搜索源（QuickJS 沙箱两段式契约）。
  // js 源由用户脚本驱动：buildRequest(query) 构造请求 → Dart 发 HTTP →
  // parseResponse(body) 解析结果；网络留在 Dart，变换留在 QuickJS。
  js,
  // v3 报告 §二-7（第五十六批）：对标 RikkaHub 补 6 家 API 型 provider。
  // 请求/解析规格按 RikkaHub search 模块源码逐家核对（BochaSearchService.kt
  // 等 6 文件），本层只构造/解析，不联网、不校验 key。
  bocha,
  metaso,
  serper,
  ollama,
  tinyfish,
  rikkahub,
  // v4 审计十章（第九十八批）：对标 LineCode 6 Provider 方案补差集。
  // bingRss：Bing RSS 免费源（免 Key，RSS XML 解析，手写最小提取不引入
  // xml 依赖）；serpApi：SerpAPI（Key 走 Query 参数）；bingApi：Bing Web
  // Search v7（Key 走 Header Ocp-Apim-Subscription-Key）。本层只构造/
  // 解析，不联网、不校验 key（缺失/异常由 makeSearchOutcome 如实报错）。
  bingRss,
  serpApi,
  bingApi,
}

/// 从配置值解析 provider，未知/空 → 默认 bingRss（v5 审计 P1-11：
/// 未配置时回落免 Key 的 Bing RSS 免费源，对标 LineCode 默认 bing_rss_free）。
SearchProvider resolveSearchProvider(dynamic raw) {
  switch (raw.toString().toLowerCase().trim()) {
    case 'bing':
      return SearchProvider.bing;
    case 'ddg':
    case 'duckduckgo':
      return SearchProvider.ddg;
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
    // v1.4.34 审计 O2：JS 自定义搜索源。
    case 'js':
    case 'javascript':
    case 'script':
      return SearchProvider.js;
    // v3 报告 §二-7（第五十六批）：六家新增 API 型 provider。
    case 'bocha':
      return SearchProvider.bocha;
    case 'metaso':
      return SearchProvider.metaso;
    case 'serper':
      return SearchProvider.serper;
    case 'ollama':
      return SearchProvider.ollama;
    case 'tinyfish':
      return SearchProvider.tinyfish;
    case 'rikkahub':
    case 'rikka':
    case 'rikka-search':
      return SearchProvider.rikkahub;
    // v4 审计十章（第九十八批）：三家差集。注意 serpapi ≠ serper（Serper.dev），
    // bing_rss（免 Key）≠ bing（HTML 爬虫型）≠ bing_api（v7 订阅 API）。
    case 'bing_rss':
    case 'bing-rss':
    case 'bingrss':
      return SearchProvider.bingRss;
    case 'serpapi':
    case 'serp-api':
      return SearchProvider.serpApi;
    case 'bing_api':
    case 'bing-api':
    case 'bingapi':
      return SearchProvider.bingApi;
    default:
      // v5 审计 P1-11：未配置 provider 的回落改为 bingRss（Bing RSS 免费源，
      // 免 Key 即可用，对标 LineCode 默认 bing_rss_free——此前回落 ddg
      // （HTML 抓取）在反爬环境下首个请求就易失败）。显式配置 'ddg'/
      // 'duckduckgo' 走上方具名 case，不受影响。
      return SearchProvider.bingRss;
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
      SearchProvider.js: 'js',
      SearchProvider.bocha: 'bocha',
      SearchProvider.metaso: 'metaso',
      SearchProvider.serper: 'serper',
      SearchProvider.ollama: 'ollama',
      SearchProvider.tinyfish: 'tinyfish',
      SearchProvider.rikkahub: 'rikkahub',
      // v4 审计十章（第九十八批）：三家差集。name 遵循项目既有约定
      // （v1424 不变式 name == p.name，此前各批新增 provider 均如此），
      // snake_case 规格名由 resolve 别名承载（'bing_rss'/'serpapi'/
      // 'bing_api' 均可解析；fallback 链 name 写回经小写别名无损还原）。
      SearchProvider.bingRss: 'bingRss',
      SearchProvider.serpApi: 'serpApi',
      SearchProvider.bingApi: 'bingApi',
    }[p]!;

/// 是否为走 [buildApiSearchSpec] 请求规格的 API 型 provider。
/// v1.4.34 审计 O2：js 源走专用 [buildJsSearchSpec] 两段式契约，不走此路径。
bool isApiSearchProvider(SearchProvider p) => p != SearchProvider.ddg &&
    p != SearchProvider.bing &&
    p != SearchProvider.custom &&
    p != SearchProvider.js;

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
    case SearchProvider.js:
    case SearchProvider.bocha:
    case SearchProvider.metaso:
    case SearchProvider.serper:
    case SearchProvider.ollama:
    case SearchProvider.tinyfish:
    case SearchProvider.rikkahub:
    // v4 审计十章（第九十八批）：三家均为 API 型，不走 HTML 抓取路径，
    // 与既有 API 型一致兜底到 ddg 地址（实际请求由 buildApiSearchSpec 接管）。
    case SearchProvider.bingRss:
    case SearchProvider.serpApi:
    case SearchProvider.bingApi:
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
/// v5 审计 P1-12：custom 源的认证位置双字段（对标 LineCode
/// webSearch.apiKeyHeader / apiKeyParam）。
///   - `api_key_header`：认证头名（如 'X-Api-Key'）。非空 → 认证走 Header。
///   - `api_key_param`：Query 参数名（如 'api_key'）。非空 → 认证走 Query。
/// 两字段可同时配（Header + Query 都带）；都为空（默认）→ 无认证，
/// custom 源仍是纯 HTML/JSON 抓取，历史行为零变化。
/// `api_key` 为空时即使配了认证字段也不发空值（绝不发空认证头）。
class CustomAuthSpec {
  final String headerName;
  final String paramName;
  final String apiKey;
  const CustomAuthSpec({
    this.headerName = '',
    this.paramName = '',
    this.apiKey = '',
  });
  bool get hasHeader => headerName.isNotEmpty && apiKey.isNotEmpty;
  bool get hasParam => paramName.isNotEmpty && apiKey.isNotEmpty;
  bool get isEnabled => hasHeader || hasParam;
}
/// 从 search 配置段解析 custom 源认证字段（键名对齐 LineCode
/// webSearch.apiKeyHeader / webSearch.apiKeyParam）。header 名做最小
/// 规范化（trim；首尾空白），param 名同样 trim；两者均不猜测默认值。
CustomAuthSpec resolveCustomAuth(Map<String, dynamic> cfg) {
  final header = (cfg['api_key_header'] ?? '').toString().trim();
  final param = (cfg['api_key_param'] ?? '').toString().trim();
  final key = (cfg['api_key'] ?? '').toString().trim();
  return CustomAuthSpec(
    headerName: header,
    paramName: param,
    apiKey: key,
  );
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
    // v3 报告 §二-7（第五十六批）：六家新增 API 型 provider，请求规格
    // 按 RikkaHub search 模块源码逐家核对（本层只构造，不联网）。
    case SearchProvider.bocha:
      return ApiSearchSpec(
        uri: Uri.parse('https://api.bochaai.com/v1/web-search'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode(<String, dynamic>{
          'query': query,
          'summary': true,
          'count': n,
        }),
      );
    case SearchProvider.metaso:
      return ApiSearchSpec(
        uri: Uri.parse('https://metaso.cn/api/v1/search'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode(<String, dynamic>{
          'q': query,
          'scope': 'webpage',
          'size': n,
          'includeSummary': false,
        }),
      );
    case SearchProvider.serper:
      return ApiSearchSpec(
        uri: Uri.parse('https://google.serper.dev/search'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'X-API-KEY': apiKey,
        },
        body: jsonEncode(<String, dynamic>{
          'q': query,
          'num': n,
        }),
      );
    case SearchProvider.ollama:
      return ApiSearchSpec(
        uri: Uri.parse('https://ollama.com/api/web_search'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode(<String, dynamic>{
          'query': query,
          'max_results': n.clamp(5, 10),
        }),
      );
    case SearchProvider.tinyfish:
      return ApiSearchSpec(
        uri: Uri.parse(
            'https://api.search.tinyfish.ai?query=${Uri.encodeQueryComponent(query)}'),
        method: 'GET',
        headers: <String, String>{
          'X-API-Key': apiKey,
        },
      );
    case SearchProvider.rikkahub:
      return ApiSearchSpec(
        uri: Uri.parse('https://api.rikka-ai.com/v1/search'),
        method: 'POST',
        headers: <String, String>{
          'content-type': 'application/json',
          'Authorization': 'Bearer $apiKey',
        },
        body: jsonEncode(<String, dynamic>{
          'q': query,
          'depth': 'standard',
          'outputType': 'sourcedAnswer',
          'includeImages': 'false',
        }),
      );
    // ─── v4 审计十章（第九十八批）：三家差集 ───
    // bingRss：Bing RSS 免费源，免 Key。q 需 URL 编码后拼入（RSS 端点
    // 用 Uri.replace(queryParameters:) 需先保留 format 基参，直接构造更稳）。
    case SearchProvider.bingRss:
      return ApiSearchSpec(
        uri: Uri.parse(
            'https://www.bing.com/search?q=${Uri.encodeQueryComponent(query)}&format=rss&count=$n'),
        method: 'GET',
        headers: const <String, String>{'Accept': 'application/rss+xml'},
      );
    // serpApi：Key 走 Query 参数（api_key），engine=google 为搜索引擎基准。
    case SearchProvider.serpApi:
      return ApiSearchSpec(
        uri: Uri.parse('https://serpapi.com/search'
            '?q=${Uri.encodeQueryComponent(query)}'
            '&engine=google&num=$n'
            '&api_key=${Uri.encodeQueryComponent(apiKey)}'),
        method: 'GET',
        headers: const <String, String>{'Accept': 'application/json'},
      );
    // bingApi：Bing Web Search v7，Key 走 Header
    // Ocp-Apim-Subscription-Key（微软官方口径，绝不放 Query 泄露）。
    case SearchProvider.bingApi:
      return ApiSearchSpec(
        uri: Uri.parse('https://api.bing.microsoft.com/v7.0/search'
            '?q=${Uri.encodeQueryComponent(query)}&count=$n'),
        method: 'GET',
        headers: <String, String>{
          'Ocp-Apim-Subscription-Key': apiKey,
          'Accept': 'application/json',
        },
      );
    case SearchProvider.ddg:
    case SearchProvider.bing:
    case SearchProvider.js:
      return null;
    case SearchProvider.custom:
      // v5 审计 P1-12：custom 源配置了认证双字段（api_key_header /
      // api_key_param）时走 API 型请求规格（含认证头/Query 认证）；
      // 未配置时保持历史行为（返回 null → buildSearchUri HTML 抓取路径）。
      final auth = resolveCustomAuth(cfg);
      if (!auth.isEnabled) return null;
      final ep = (cfg['custom_endpoint'] ?? '').toString().trim();
      final q = Uri.encodeQueryComponent(query);
      final base = ep.isEmpty ? 'https://html.duckduckgo.com/html/' : ep;
      // custom 端点含 {q} 占位符时先替换再追加认证参数（占位符优先级最高）。
      final String urlBase;
      if (base.contains('{q}')) {
        urlBase = base.replaceAll('{q}', q);
      } else if (!base.contains('?')) {
        urlBase = '$base?q=$q';
      } else {
        urlBase = '$base&q=$q';
      }
      final url = auth.hasParam
          ? '${urlBase}${urlBase.contains('?') ? '&' : '?'}'
              '${auth.paramName}=${Uri.encodeQueryComponent(auth.apiKey)}'
          : urlBase;
      return ApiSearchSpec(
        uri: Uri.parse(url),
        method: 'GET',
        headers: <String, String>{
          if (auth.hasHeader) auth.headerName: auth.apiKey,
        },
      );
  }
}
// ───────── v1.4.34 审计 O2：JS 自定义搜索源（两段式契约） ─────────
/// js 源的用户脚本契约（上游同款自定义 JS 搜索源，QuickJS 沙箱）：
///   // 1) 构造请求（Dart 侧发 HTTP，脚本不联网）
///   function buildRequest(query, opts) {
///     return { url: 'https://...', method: 'GET',
///              headers: {'Authorization': 'Bearer ...'}, body: '...' };
///   }
///   // 2) 解析响应（QuickJS eval，返回 [{title, snippet, url}]）
///   function parseResponse(body, statusCode, query) {
///     return [{ title: '...', snippet: '...', url: '...' }];
///   }
/// [jsEval] 由调用层（search_service / llm.dart）经 `_bridgeTool('js_eval')`
/// 桥到设备端 QuickJS（agn/quickjs.evalOneShot）；返回脚本的字符串结果，
/// null/空 = QuickJS 不可用或被拒绝（如实报错，绝不伪造）。
/// 配置（search 段）：provider: 'js' + js_script（内联）/ js_script_path
/// （工作区相对路径，由 search_service 读文件展开）+ js_timeout（秒，默认 10）。
typedef JsEval = Future<String?> Function(String code);

/// js 源构造阶段的载体：spec 为 null 时 error 说明原因。
class JsSearchSpec {
  final ApiSearchSpec? spec;
  final String? error;
  const JsSearchSpec({this.spec, this.error});
}

/// js 源解析阶段的载体：error 非 null = 失败原因。
class JsSearchParse {
  final List<SearchHit> hits;
  final String? error;
  const JsSearchParse({this.hits = const <SearchHit>[], this.error});
}

/// QuickJS eval 用户脚本的 `buildRequest(query, opts)` → [ApiSearchSpec]。
/// 脚本缺失 / 桥不可用 / eval 异常 / 返回非法结构 → spec 为 null + error。
Future<JsSearchSpec> buildJsSearchSpec(
    String script, String query, Map<String, dynamic> cfg,
    {JsEval? jsEval, int timeoutSec = 10}) async {
  if (jsEval == null) {
    return const JsSearchSpec(
        error: 'QuickJS 不可用（未注入 jsEval；设备端需加载 libquickjs.so）');
  }
  final scriptCode = _jsScriptOf(script, cfg);
  if (scriptCode.trim().isEmpty) {
    return const JsSearchSpec(
        error: 'js 源未配置脚本（js_script / js_script_path）');
  }
  final t = timeoutSec.clamp(1, 60);
  final extra = _jsOpts(cfg);
  final opts = extra == null
      ? <String, dynamic>{'max_results': _maxResults(cfg['max_results'])}
      : <String, dynamic>{
          'max_results': _maxResults(cfg['max_results']),
          ...extra,
        };
  final wrapper = '(function() {\n'
      '  try {\n'
      '    var __mod = ($scriptCode);\n'
      "    if (typeof __mod.buildRequest !== 'function') {\n"
      "      return JSON.stringify({error: '脚本未定义 buildRequest(query, opts) 函数'});\n"
      '    }\n'
      '    var __req = __mod.buildRequest('
      "'${_jsJson(query)}', '${_jsJsonMap(opts)}');\n"
      '    return JSON.stringify({request: __req});\n'
      '  } catch (e) {\n'
      '    return JSON.stringify({error: String(e)});\n'
  '  }\n'
      '})()';
  // 超时竞速：本 SDK 的 Future.timeout 对 Future<T?> 泛型推导有 quirk
  // （onTimeout 被推断为 FutureOr<String> 拒绝 null），改用 Future.any
  // 与延迟 null 竞速，语义等价且桥异常也兜住。
  String? result;
  try {
    result = await Future.any<String?>(<Future<String?>>[
      jsEval(wrapper),
      Future<String?>.delayed(Duration(seconds: t), () => null),
    ]);
  } catch (_) {
    result = null;
  }
  if (result == null || result.isEmpty) {
    return const JsSearchSpec(error: 'QuickJS eval 失败或被拒绝（返回空）');
  }
  try {
    final decoded = jsonDecode(result);
    if (decoded is! Map) {
      return JsSearchSpec(error: 'QuickJS 返回非 JSON 对象: $result');
    }
    final d = Map<String, dynamic>.from(decoded);
    final err = d['error'];
    if (err is String && err.isNotEmpty) {
      return JsSearchSpec(error: '脚本执行异常: $err');
    }
    final req = d['request'];
    if (req is! Map) {
      return JsSearchSpec(error: 'buildRequest 未返回对象: $req');
    }
    final url = (req['url'] ?? '').toString();
    if (url.isEmpty) {
      return const JsSearchSpec(error: 'buildRequest 未返回 url');
    }
    final Uri uri;
    try {
      uri = Uri.parse(url);
    } catch (_) {
      return JsSearchSpec(error: 'buildRequest 返回的 url 无法解析: $url');
    }
    if (!uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return JsSearchSpec(
          error: 'buildRequest 返回的 url 必须是 http/https: $url');
    }
    final headers = <String, String>{};
    final hs = req['headers'];
    if (hs is Map) {
      hs.forEach((k, v) => headers[k.toString()] = v.toString());
    }
    final method = (req['method'] ?? 'GET').toString().trim().toUpperCase();
    return JsSearchSpec(
      spec: ApiSearchSpec(
        uri: uri,
        method: method.isEmpty ? 'GET' : method,
        headers: headers,
        body: req['body'] == null ? null : req['body'].toString(),
      ),
    );
  } catch (e) {
    return JsSearchSpec(error: '解析 buildRequest 结果失败: $e');
  }
}

/// QuickJS eval 用户脚本的 `parseResponse(body, statusCode, query)`
/// → List<SearchHit>（title/url 双空条目剔除，超过 maxResults 截断）。
Future<JsSearchParse> parseJsSearchResults(
    String script, String body, int statusCode, String query,
    {JsEval? jsEval, int timeoutSec = 10, int maxResults = 5}) async {
  if (jsEval == null) {
    return const JsSearchParse(
        error: 'QuickJS 不可用（未注入 jsEval；设备端需加载 libquickjs.so）');
  }
  final scriptCode = _jsScriptOf(script, const <String, dynamic>{});
  if (scriptCode.trim().isEmpty) {
    return const JsSearchParse(error: 'js 源未配置脚本');
  }
  final t = timeoutSec.clamp(1, 60);
  final wrapper = '(function() {\n'
      '  try {\n'
      '    var __mod = ($scriptCode);\n'
      "    if (typeof __mod.parseResponse !== 'function') {\n"
      "      return JSON.stringify({error: '脚本未定义 parseResponse(body, statusCode, query) 函数'});\n"
      '    }\n'
      '    var __hits = __mod.parseResponse('
      "'${_jsJson(body)}', $statusCode, '${_jsJson(query)}');\n"
      '    return JSON.stringify({hits: __hits});\n'
      '  } catch (e) {\n'
      "    return JSON.stringify({error: String(e)});\n"
      '  }\n'
      '})()';
  // 超时竞速：本 SDK 的 Future.timeout 对 Future<T?> 泛型推导有 quirk
  // （onTimeout 被推断为 FutureOr<String> 拒绝 null），改用 Future.any
  // 与延迟 null 竞速，语义等价且桥异常也兜住。
  String? result;
  try {
    result = await Future.any<String?>(<Future<String?>>[
      jsEval(wrapper),
      Future<String?>.delayed(Duration(seconds: t), () => null),
    ]);
  } catch (_) {
    result = null;
  }
  if (result == null || result.isEmpty) {
    return const JsSearchParse(error: 'QuickJS eval 失败或被拒绝（返回空）');
  }
  try {
    final decoded = jsonDecode(result);
    if (decoded is! Map) {
      return JsSearchParse(error: 'QuickJS 返回非 JSON 对象: $result');
    }
    final d = Map<String, dynamic>.from(decoded);
    final err = d['error'];
    if (err is String && err.isNotEmpty) {
      return JsSearchParse(error: '脚本执行异常: $err');
    }
    final out = <SearchHit>[];
    final raw = d['hits'];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        final title = (m['title'] ?? '').toString();
        final snippet = (m['snippet'] ?? m['content'] ?? '').toString();
        final url = (m['url'] ?? m['link'] ?? '').toString();
        if (title.isEmpty && url.isEmpty) continue;
        out.add(SearchHit(title: title, snippet: snippet, url: url));
        if (out.length >= maxResults) break;
      }
    }
    return JsSearchParse(hits: out);
  } catch (e) {
    return JsSearchParse(error: '解析 parseResponse 结果失败: $e');
  }
}

/// JS 侧安全字面量：jsonEncode 再把 `'` 双写，包在 `'...'` 里传入 wrapper。
String _jsJson(String s) => jsonEncode(s).replaceAll("'", "''");
String _jsJsonMap(Map<String, dynamic> m) =>
    jsonEncode(m).replaceAll("'", "''");

/// 脚本来源解析：显式 script 参数优先，其次 cfg['js_script'] 内联；
/// js_script_path（工作区文件路径）由 search_service 读文件展开后作为
/// script 传入，本层不碰文件系统。
String _jsScriptOf(String script, Map<String, dynamic> cfg) {
  if (script.trim().isNotEmpty) return script;
  final inline = cfg['js_script'];
  if (inline is String && inline.trim().isNotEmpty) return inline;
  return script;
}

Map<String, dynamic>? _jsOpts(Map<String, dynamic> cfg) {
  final raw = cfg['js_opts'];
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return null;
}

/// 解析 provider 返回的 HTML/JSON 为统一结果。
/// 旧 HTML provider（ddg/bing/custom）行为不变；新 API provider 解析 JSON，
/// 最多 [maxResults] 条。
List<SearchHit> parseSearchResults(SearchProvider p, String body,
    {int maxResults = 5}) {
  switch (p) {
    // v1.4.34 审计 O2：js 源不走 parseSearchResults（由
    // parseJsSearchResults 经 QuickJS eval 用户脚本解析）。
    case SearchProvider.js:
      return const <SearchHit>[];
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
    // v3 报告 §二-7（第五十六批）：六家新增 provider 的响应解析。
    case SearchProvider.bocha:
      return _parseFlexibleHits(body, maxResults,
          roots: <String>['data.webPages.value'],
          titles: <String>['name', 'title'],
          urls: <String>['url'],
          contents: <String>['summary', 'snippet']);
    case SearchProvider.metaso:
      return _parseFlexibleHits(body, maxResults,
          roots: <String>['webpages'],
          titles: <String>['title'],
          urls: <String>['link', 'url'],
          contents: <String>['snippet', 'summary']);
    case SearchProvider.serper:
      return _parseFlexibleHits(body, maxResults,
          roots: <String>['organic'],
          titles: <String>['title'],
          urls: <String>['link', 'url'],
          contents: <String>['snippet']);
    case SearchProvider.ollama:
      return _parseFlexibleHits(body, maxResults,
          roots: <String>['results'],
          titles: <String>['title'],
          urls: <String>['url'],
          contents: <String>['content', 'snippet']);
    case SearchProvider.tinyfish:
      return _parseFlexibleHits(body, maxResults,
          roots: <String>['results'],
          titles: <String>['title'],
          urls: <String>['url'],
          contents: <String>['snippet']);
    case SearchProvider.rikkahub:
      return _parseRikkaHub(body, maxResults);
    // ─── v4 审计十章（第九十八批）：三家差集 ───
    case SearchProvider.bingRss:
      return _parseBingRss(body, maxResults);
    case SearchProvider.serpApi:
      return _parseJsonHits(body, maxResults,
          root: 'organic_results', title: 'title', url: 'link', content: 'snippet');
    case SearchProvider.bingApi:
      return _parseJsonHits(body, maxResults,
          root: 'webPages.value', title: 'name', url: 'url', content: 'snippet');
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

/// v3 报告 §二-7（第五十六批）：RikkaHub 搜索源解析——`answer` 综述 +
/// 顶层 `sources[]`（name/url/snippet）逐条转命中。畸形输入返回空，不抛。
List<SearchHit> _parseRikkaHub(String body, int maxResults) {
  try {
    final j = jsonDecode(body);
    if (j is! Map) return const <SearchHit>[];
    final out = <SearchHit>[];
    final answer = (j['answer'] ?? '').toString().trim();
    if (answer.isNotEmpty) {
      out.add(SearchHit(title: 'RikkaHub 综述', snippet: answer));
    }
    final sources = j['sources'];
    if (sources is List) {
      final remain = maxResults - out.length;
      if (remain > 0) {
        for (final s in sources.take(remain)) {
          if (s is! Map) continue;
          final name = (s['name'] ?? '').toString();
          final url = (s['url'] ?? '').toString();
          final snippet = (s['snippet'] ?? '').toString();
          if (name.isEmpty && url.isEmpty) continue;
          out.add(SearchHit(title: name, url: url, snippet: snippet));
        }
      }
    }
    return out;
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
/// v4 审计十章（第九十八批）：Bing RSS 免费源解析——最小 RSS item 提取。
/// pubspec 无 xml 包，按最小依赖原则手写正则（不新增依赖）：逐个
/// <item>…</item> 块内取 <title>/<link>/<description> 文本（CDATA 与
/// 转义均解），title/url 双空条目剔除。畸形输入/无 item → 空，不抛。
List<SearchHit> _parseBingRss(String body, int maxResults) {
  final itemRe = RegExp(r'<item\b[^>]*>(.*?)</item>', dotAll: true);
  final hits = <SearchHit>[];
  for (final m in itemRe.allMatches(body)) {
    String tag(String name) {
      final t = RegExp('<$name\\b[^>]*>(.*?)</$name>', dotAll: true)
          .firstMatch(m.group(1) ?? '');
      if (t == null) return '';
      var raw = t.group(1) ?? '';
      // RSS title/description 常以 <![CDATA[…]]> 包裹，先剥包再走实体解码。
      final cdata = RegExp(r'^\s*<!\[CDATA\[(.*?)\]\]>\s*$', dotAll: true)
          .firstMatch(raw);
      if (cdata != null) raw = cdata.group(1) ?? '';
      return _clean(raw);
    }
    final title = tag('title');
    final url = tag('link');
    final snippet = tag('description');
    if (title.isEmpty && url.isEmpty) continue;
    hits.add(SearchHit(title: title, snippet: snippet, url: url));
    if (hits.length >= maxResults) break;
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

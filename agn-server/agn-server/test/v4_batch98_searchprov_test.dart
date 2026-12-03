// v4 需求清单十章（第九十八批）：搜索 Provider 三家差集回归。
// bing_rss（Bing RSS 免费源）/ serpapi（SerpAPI）/ bing_api（Bing Web Search
// v7）——resolve 别名 / 请求规格（端点/方法/Key 位置）/ 响应解析（手写样例
// 含空结果边界）+ 既有 provider（serper/brave/tavily/ddg）零回归断言。
// 全部离线：只验证纯函数构造与解析，不联网、不校验 key。
library;
import 'package:agn_server/search_providers.dart';
import 'package:test/test.dart';

void main() {
  // ───────────── P1. resolve / 名称映射 / API 型判定 ─────────────
  group('P1 三家新枚举 resolve 与名称', () {
    test('P1a 别名解析（含连字符/大小写归一）', () {
      expect(resolveSearchProvider('bing_rss'), SearchProvider.bingRss);
      expect(resolveSearchProvider('bing-rss'), SearchProvider.bingRss);
      expect(resolveSearchProvider('bingrss'), SearchProvider.bingRss);
      expect(resolveSearchProvider('  BING_RSS '), SearchProvider.bingRss);
      expect(resolveSearchProvider('serpapi'), SearchProvider.serpApi);
      expect(resolveSearchProvider('serp-api'), SearchProvider.serpApi);
      expect(resolveSearchProvider('  SerpApi '), SearchProvider.serpApi);
      expect(resolveSearchProvider('bing_api'), SearchProvider.bingApi);
      expect(resolveSearchProvider('bing-api'), SearchProvider.bingApi);
      expect(resolveSearchProvider('bingapi'), SearchProvider.bingApi);
    });
    test('P1b 名称映射（遵循项目约定 name==p.name）与 resolve 往返一致', () {
      // 项目不变式（search_v1424_test 约束）：searchProviderName(p) == p.name。
      expect(searchProviderName(SearchProvider.bingRss), 'bingRss');
      expect(searchProviderName(SearchProvider.serpApi), 'serpApi');
      expect(searchProviderName(SearchProvider.bingApi), 'bingApi');
      for (final p in [
        SearchProvider.bingRss,
        SearchProvider.serpApi,
        SearchProvider.bingApi,
      ]) {
        expect(searchProviderName(p), p.name, reason: p.name);
      }
      // 规格名（snake_case）经 resolve 别名解析回同一枚举（fallback 链
      // cfg['provider'] 写回用 name，小写后命中同名/别名无损还原）。
      for (final spec in ['bing_rss', 'serpapi', 'bing_api']) {
        final p = resolveSearchProvider(spec);
        expect(resolveSearchProvider(searchProviderName(p).toLowerCase()), p,
            reason: spec);
      }
    });
    test('P1c 三家均为 API 型；serpapi ≠ serper、bing_rss ≠ bing ≠ bing_api',
        () {
      expect(isApiSearchProvider(SearchProvider.bingRss), isTrue);
      expect(isApiSearchProvider(SearchProvider.serpApi), isTrue);
      expect(isApiSearchProvider(SearchProvider.bingApi), isTrue);
      // 与既有近名 provider 严格区分（不是同一家）。
      expect(SearchProvider.serpApi, isNot(SearchProvider.serper));
      expect(SearchProvider.bingRss, isNot(SearchProvider.bing));
      expect(SearchProvider.bingApi, isNot(SearchProvider.bing));
    });
  });

  // ───────────── P2. bingRss 请求构造（免 Key） ─────────────
  group('P2 bingRss 请求规格', () {
    test('P2a 免费源：无任何 Key（头与 query 均无）', () {
      final spec = buildApiSearchSpec(
          SearchProvider.bingRss, 'hello world', const <String, dynamic>{})!;
      expect(spec.method, 'GET');
      expect(spec.uri.host, 'www.bing.com');
      expect(spec.uri.path, '/search');
      expect(spec.uri.queryParameters['q'], 'hello world');
      expect(spec.uri.queryParameters['format'], 'rss');
      expect(spec.uri.queryParameters['count'], '5');
      // 免 Key 断言：任何位置都不带认证信息。
      expect(spec.headers.containsKey('Authorization'), isFalse);
      expect(spec.headers.containsKey('X-API-KEY'), isFalse);
      expect(
          spec.headers.containsKey('Ocp-Apim-Subscription-Key'), isFalse);
      expect(spec.uri.queryParameters.containsKey('api_key'), isFalse);
      expect(spec.body, isNull);
    });
    test('P2b max_results 透传 + 非 ASCII 查询编码往返', () {
      final spec = buildApiSearchSpec(SearchProvider.bingRss, '高性能 机器人',
          const <String, dynamic>{'max_results': 9})!;
      expect(spec.uri.queryParameters['count'], '9');
      expect(spec.uri.queryParameters['q'], '高性能 机器人');
      expect(spec.uri.toString(),
          startsWith('https://www.bing.com/search?q='));
      // 原串编码后必须完整出现在 URL 里（非 ASCII 不允许裸拼）。
      expect(spec.uri.toString().contains(Uri.encodeQueryComponent('高性能')),
          isTrue);
    });
  });

  // ───────────── P3. serpApi 请求构造（Key 走 Query） ─────────────
  group('P3 serpApi 请求规格', () {
    test('P3a Key 在 Query 参数，engine=google', () {
      final spec = buildApiSearchSpec(SearchProvider.serpApi, 'dart test',
          const <String, dynamic>{'api_key': 'sk-serp'})!;
      expect(spec.method, 'GET');
      expect(spec.uri.host, 'serpapi.com');
      expect(spec.uri.path, '/search');
      expect(spec.uri.queryParameters['q'], 'dart test');
      expect(spec.uri.queryParameters['engine'], 'google');
      expect(spec.uri.queryParameters['num'], '5');
      // Key 位置断言：在 query，不在 header。
      expect(spec.uri.queryParameters['api_key'], 'sk-serp');
      expect(spec.headers.containsKey('Authorization'), isFalse);
      expect(spec.headers.containsKey('X-API-KEY'), isFalse);
      expect(spec.body, isNull);
    });
    test('P3b 空 Key 如实传空串（本层不校验，服务端拒绝由 outcome 报错）',
        () {
      final spec = buildApiSearchSpec(SearchProvider.serpApi, 'q',
          const <String, dynamic>{})!;
      expect(spec.uri.queryParameters['api_key'], '');
    });
  });

  // ───────────── P4. bingApi 请求构造（Key 走 Header） ─────────────
  group('P4 bingApi 请求规格', () {
    test('P4a Key 在 Header Ocp-Apim-Subscription-Key，绝不在 query', () {
      final spec = buildApiSearchSpec(SearchProvider.bingApi, 'bing search',
          const <String, dynamic>{'api_key': 'sk-bing7'})!;
      expect(spec.method, 'GET');
      expect(spec.uri.host, 'api.bing.microsoft.com');
      expect(spec.uri.path, '/v7.0/search');
      expect(spec.uri.queryParameters['q'], 'bing search');
      expect(spec.uri.queryParameters['count'], '5');
      // Key 位置断言：在 header，不在 query。
      expect(spec.headers['Ocp-Apim-Subscription-Key'], 'sk-bing7');
      expect(spec.uri.queryParameters.containsKey('api_key'), isFalse);
      expect(spec.headers.containsKey('Authorization'), isFalse);
      expect(spec.body, isNull);
    });
    test('P4b max_results 上限 clamp 到 20（既有约定 1..20）', () {
      final spec = buildApiSearchSpec(SearchProvider.bingApi, 'q',
          const <String, dynamic>{'max_results': 99})!;
      expect(spec.uri.queryParameters['count'], '20');
    });
  });

  // ───────────── P5. bingRss RSS 解析 ─────────────
  group('P5 bingRss 响应解析（手写 RSS 样例）', () {
    const rssBody = '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<rss version="2.0">\n'
        '<channel>\n'
        '  <title>test - Bing</title>\n'
        '  <item>\n'
        '    <title><![CDATA[Dart &amp; Flutter]]></title>\n'
        '    <link>https://example.com/dart</link>\n'
        '    <description><![CDATA[Dart 语言 &lt;官方&gt; 门户]]></description>\n'
        '  </item>\n'
        '  <item>\n'
        '    <title>Rust &amp; Cargo</title>\n'
        '    <link>https://example.com/rust</link>\n'
        '    <description>系统级语言 <b>工具链</b> 说明</description>\n'
        '  </item>\n'
        '  <item>\n'
        '    <link>https://example.com/no-title</link>\n'
        '    <description>只有链接的条目应保留（title 留空）</description>\n'
        '  </item>\n'
        '  <item>\n'
        '    <description>title/link 双空的条目应剔除</description>\n'
        '  </item>\n'
        '</channel>\n'
        '</rss>';
    test('P5a CDATA 与实体转义都解开，双空条目剔除', () {
      final hits =
          parseSearchResults(SearchProvider.bingRss, rssBody, maxResults: 5);
      expect(hits.length, 3); // 第 4 条 title/link 双空 → 剔除
      expect(hits[0].title, 'Dart & Flutter');
      expect(hits[0].url, 'https://example.com/dart');
      expect(hits[0].snippet, 'Dart 语言 <官方> 门户');
      expect(hits[1].title, 'Rust & Cargo');
      expect(hits[1].url, 'https://example.com/rust');
      // 非标签内容被剥：`<b>` 与 `</b>` 去除，文字保留。
      expect(hits[1].snippet, '系统级语言 工具链 说明');
      expect(hits[2].title, '');
      expect(hits[2].url, 'https://example.com/no-title');
    });
    test('P5b 空 channel / 无 item → 空结果（如实，不伪造）', () {
      const emptyRss = '<?xml version="1.0"?><rss><channel>'
          '<title>empty</title></channel></rss>';
      expect(parseSearchResults(SearchProvider.bingRss, emptyRss),
          isEmpty);
      // 非 XML 畸形输入同样空。
      expect(parseSearchResults(SearchProvider.bingRss, 'not rss at all'),
          isEmpty);
      expect(parseSearchResults(SearchProvider.bingRss, ''), isEmpty);
    });
    test('P5c maxResults 截断', () {
      final hits =
          parseSearchResults(SearchProvider.bingRss, rssBody, maxResults: 1);
      expect(hits.length, 1);
      expect(hits[0].url, 'https://example.com/dart');
    });
  });

  // ───────────── P6. serpApi JSON 解析 ─────────────
  group('P6 serpApi 响应解析', () {
    const serpBody = '{"search_metadata": {"status": "Success"},'
        ' "organic_results": ['
        '{"position": 1, "title": "Dart", "link": "https://dart.dev",'
        ' "snippet": "client-optimized language"},'
        '{"position": 2, "title": "Flutter", "link": "https://flutter.dev",'
        ' "snippet": "ui toolkit"}]}';
    test('P6a organic_results 逐条 title/link/snippet', () {
      final hits = parseSearchResults(SearchProvider.serpApi, serpBody);
      expect(hits.length, 2);
      expect(hits[0].title, 'Dart');
      expect(hits[0].url, 'https://dart.dev');
      expect(hits[0].snippet, 'client-optimized language');
      expect(hits[1].title, 'Flutter');
      expect(hits[1].url, 'https://flutter.dev');
    });
    test('P6b 空结果与畸形输入 → 空，不抛', () {
      expect(
          parseSearchResults(SearchProvider.serpApi,
              '{"organic_results": []}'),
          isEmpty);
      expect(
          parseSearchResults(SearchProvider.serpApi,
              '{"search_metadata": {"status": "No Results"}}'),
          isEmpty);
      expect(parseSearchResults(SearchProvider.serpApi, 'not json'),
          isEmpty);
    });
  });

  // ───────────── P7. bingApi JSON 解析 ─────────────
  group('P7 bingApi 响应解析', () {
    const bingBody = '{"_type": "SearchResponse", "webPages": {'
        '"value": ['
        '{"name": "Result One", "url": "https://one.example",'
        ' "snippet": "first snippet"},'
        '{"name": "Result Two", "url": "https://two.example",'
        ' "snippet": "second snippet"}]}}';
    test('P7a webPages.value 逐条 name/url/snippet', () {
      final hits = parseSearchResults(SearchProvider.bingApi, bingBody);
      expect(hits.length, 2);
      expect(hits[0].title, 'Result One');
      expect(hits[0].url, 'https://one.example');
      expect(hits[0].snippet, 'first snippet');
      expect(hits[1].title, 'Result Two');
      expect(hits[1].url, 'https://two.example');
    });
    test('P7b 空结果边界：value 空数组 / 缺 webPages / 畸形', () {
      expect(
          parseSearchResults(SearchProvider.bingApi,
              '{"_type": "SearchResponse", "webPages": {"value": []}}'),
          isEmpty);
      expect(
          parseSearchResults(
              SearchProvider.bingApi, '{"_type": "SearchResponse"}'),
          isEmpty);
      expect(parseSearchResults(SearchProvider.bingApi, '<html>'), isEmpty);
    });
    test('P7c makeSearchOutcome：空解析 → 如实失败（failVisible 可见）', () {
      final out = makeSearchOutcome(SearchProvider.bingApi,
          '{"webPages": {"value": []}}',
          statusCode: 200, failVisible: true);
      expect(out.ok, isFalse);
      expect(out.error, contains('未解析到搜索结果'));
      expect(out.toVisibleText(), contains('联网搜索失败'));
    });
  });

  // ───────────── P8. 既有 provider 零回归 ─────────────
  group('P8 既有 provider 回归', () {
    test('P8a serper（Serper.dev）行为不变，且与 serpapi 明确两家', () {
      expect(resolveSearchProvider('serper'), SearchProvider.serper);
      expect(resolveSearchProvider('serpapi'), SearchProvider.serpApi);
      final spec = buildApiSearchSpec(SearchProvider.serper, 'q',
          const <String, dynamic>{'api_key': 'k'})!;
      expect(spec.uri.toString(), 'https://google.serper.dev/search');
      expect(spec.method, 'POST');
      expect(spec.headers['X-API-KEY'], 'k');
      final hits = parseSearchResults(SearchProvider.serper,
          '{"organic": [{"title": "t", "link": "https://x", "snippet": "s"}]}');
      expect(hits.single.title, 't');
      expect(hits.single.url, 'https://x');
    });
    test('P8b brave / tavily 行为不变', () {
      expect(resolveSearchProvider('brave'), SearchProvider.brave);
      expect(resolveSearchProvider('tavily'), SearchProvider.tavily);
      final brave = buildApiSearchSpec(SearchProvider.brave, 'q',
          const <String, dynamic>{'api_key': 'k'})!;
      expect(brave.uri.host, 'api.search.brave.com');
      expect(brave.method, 'GET');
      expect(brave.headers['X-Subscription-Token'], 'k');
      final tavily = buildApiSearchSpec(SearchProvider.tavily, 'q',
          const <String, dynamic>{'api_key': 'k'})!;
      expect(tavily.method, 'POST');
      expect(tavily.headers['Authorization'], 'Bearer k');
    });
    test('P8c 默认源回落 bingRss（v5 P1-11 起切换，ddg 具名保留）', () {
      expect(resolveSearchProvider('unknown-xx'), SearchProvider.bingRss);
      expect(resolveSearchProvider(null), SearchProvider.bingRss);
      expect(resolveSearchProvider(''), SearchProvider.bingRss);
      expect(searchProviderName(SearchProvider.bingRss), 'bingRss');
    });
    test('P8d 新三家在 HTML 抓取路径的兜底与既有 API 型一致（防御路径）',
        () {
      // buildApiSearchSpec 返回非 null，正常链路不会走到 buildSearchUri；
      // 这里只确认防御兜底行为与 tavily 等既有 API 型一致（ddg 地址）。
      final expectDdg = Uri.parse('https://html.duckduckgo.com/html/?q=q');
      for (final p in [
        SearchProvider.tavily,
        SearchProvider.bingRss,
        SearchProvider.serpApi,
        SearchProvider.bingApi,
      ]) {
        expect(buildSearchUri(p, 'q').toString(), expectDdg.toString(),
            reason: searchProviderName(p));
      }
    });
  });
}

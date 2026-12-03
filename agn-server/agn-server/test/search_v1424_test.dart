/// v1.4.24：信息获取能力回归 —— API 型搜索 provider 规格 / JSON 解析 /
/// 搜索执行层 / 网页正文抓取。纯函数 + 本地 HttpServer stub，不依赖外网。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/search_providers.dart';
import 'package:agn_server/search_service.dart';
import 'package:agn_server/web_scraper.dart';
import 'package:test/test.dart';

void main() {
  group('resolveSearchProvider', () {
    test('8 个 provider 字符串全部识别（含大小写 / trim）', () {
      expect(resolveSearchProvider('ddg'), SearchProvider.ddg);
      expect(resolveSearchProvider('bing'), SearchProvider.bing);
      expect(resolveSearchProvider('tavily'), SearchProvider.tavily);
      expect(resolveSearchProvider('exa'), SearchProvider.exa);
      expect(resolveSearchProvider('jina'), SearchProvider.jina);
      expect(resolveSearchProvider('brave'), SearchProvider.brave);
      expect(resolveSearchProvider('searxng'), SearchProvider.searxng);
      expect(resolveSearchProvider('custom'), SearchProvider.custom);
      expect(resolveSearchProvider('  TAVILY  '), SearchProvider.tavily);
      expect(resolveSearchProvider('ExA'), SearchProvider.exa);
      expect(resolveSearchProvider('SEARXNG'), SearchProvider.searxng);
    });

    test('未知 / 空 / null 回落 bingRss（v5 P1-11 起默认源切换）', () {
      expect(resolveSearchProvider(null), SearchProvider.bingRss);
      expect(resolveSearchProvider(''), SearchProvider.bingRss);
      expect(resolveSearchProvider('weird'), SearchProvider.bingRss);
      expect(resolveSearchProvider(123), SearchProvider.bingRss);
      // v5 P1-11：显式 ddg / duckduckgo 仍走具名 case，不受默认切换影响。
      expect(resolveSearchProvider('ddg'), SearchProvider.ddg);
      expect(resolveSearchProvider('duckduckgo'), SearchProvider.ddg);
    });
  });

  group('searchProviderName', () {
    test('覆盖全部 8 个值且与枚举名一致', () {
      for (final p in SearchProvider.values) {
        expect(searchProviderName(p), p.name, reason: '${p.name} 名称应一致');
      }
      expect(searchProviderName(SearchProvider.ddg), 'ddg');
      expect(searchProviderName(SearchProvider.searxng), 'searxng');
      expect(searchProviderName(SearchProvider.custom), 'custom');
    });
  });

  group('buildApiSearchSpec', () {
    test('tavily：POST / 头含 api_key / body 含 query 与 max_results', () {
      final spec = buildApiSearchSpec(SearchProvider.tavily, 'hello world',
          <String, dynamic>{'api_key': 'K1', 'max_results': 7});
      expect(spec, isNotNull);
      expect(spec!.method, 'POST');
      expect(spec.uri.host, 'api.tavily.com');
      expect(spec.headers['content-type'], 'application/json');
      expect(spec.headers['Authorization'], 'Bearer K1');
      expect(spec.body, isNotNull);
      final b = jsonDecode(spec.body!) as Map<String, dynamic>;
      expect(b['query'], 'hello world');
      expect(b['max_results'], 7);
      expect(b['search_depth'], 'basic');
    });

    test('exa：POST / x-api-key / contents.text / numResults', () {
      final spec = buildApiSearchSpec(
          SearchProvider.exa, 'q', <String, dynamic>{'api_key': 'EK'});
      expect(spec, isNotNull);
      expect(spec!.method, 'POST');
      expect(spec.uri.host, 'api.exa.ai');
      expect(spec.headers['x-api-key'], 'EK');
      expect(spec.headers['content-type'], 'application/json');
      final b = jsonDecode(spec.body!) as Map<String, dynamic>;
      expect(b['query'], 'q');
      expect(b['numResults'], 5);
      expect((b['contents'] as Map)['text'], isTrue);
    });

    test('jina：GET / 有 key 带 Authorization，无 key 省略', () {
      final withKey = buildApiSearchSpec(SearchProvider.jina, 'hello',
          <String, dynamic>{'api_key': 'JK'})!;
      expect(withKey.method, 'GET');
      expect(withKey.uri.host, 's.jina.ai');
      expect(withKey.headers['Authorization'], 'Bearer JK');
      expect(withKey.headers['Accept'], 'application/json');
      expect(withKey.uri.toString(), contains('hello'));
      expect(withKey.uri.toString(), isNot(contains(' ')));
      expect(withKey.body, isNull);

      final noKey = buildApiSearchSpec(
          SearchProvider.jina, 'x', <String, dynamic>{})!;
      expect(noKey.headers.containsKey('Authorization'), isFalse);
      expect(noKey.headers['Accept'], 'application/json');
    });

    test('brave：GET / X-Subscription-Token / q 与 count 参数', () {
      final spec = buildApiSearchSpec(SearchProvider.brave, 'dart lang',
          <String, dynamic>{'api_key': 'BK', 'max_results': 9})!;
      expect(spec.method, 'GET');
      expect(spec.uri.host, 'api.search.brave.com');
      expect(spec.headers['X-Subscription-Token'], 'BK');
      expect(spec.headers['Accept'], 'application/json');
      expect(spec.uri.queryParameters['q'], 'dart lang');
      expect(spec.uri.queryParameters['count'], '9');
      expect(spec.body, isNull);
    });

    test('searxng：默认 host + q + format=json', () {
      final spec = buildApiSearchSpec(
          SearchProvider.searxng, 'hi', <String, dynamic>{})!;
      expect(spec.method, 'GET');
      expect(spec.uri.host, 'searx.be');
      expect(spec.uri.queryParameters['q'], 'hi');
      expect(spec.uri.queryParameters['format'], 'json');
      expect(spec.headers['Accept'], 'application/json');
      expect(spec.body, isNull);
    });

    test('searxng：自定义 endpoint 与 {q} 占位符', () {
      final a = buildApiSearchSpec(SearchProvider.searxng, 'hi',
          <String, dynamic>{'custom_endpoint': 'https://sx.example.com/search'})!;
      expect(a.uri.host, 'sx.example.com');
      expect(a.uri.queryParameters['q'], 'hi');
      expect(a.uri.queryParameters['format'], 'json');

      final b = buildApiSearchSpec(
          SearchProvider.searxng,
          'hi',
          <String, dynamic>{
            'custom_endpoint': 'https://sx.example.com/s?q={q}&format=json'
          })!;
      expect(b.uri.toString(), contains('q=hi'));
      expect(b.uri.queryParameters['format'], 'json');
    });

    test('ddg / bing / custom 返回 null（沿用 HTML 路径）', () {
      for (final p in <SearchProvider>[
        SearchProvider.ddg,
        SearchProvider.bing,
        SearchProvider.custom
      ]) {
        expect(buildApiSearchSpec(p, 'x', <String, dynamic>{}), isNull);
      }
    });

    test('max_results clamp 到 1..20 且默认 5', () {
      Object? nOf(dynamic n) => jsonDecode(buildApiSearchSpec(
              SearchProvider.tavily, 'q', <String, dynamic>{'max_results': n})!
          .body!)['max_results'];
      expect(nOf(999), 20);
      expect(nOf(0), 1);
      expect(nOf(-3), 1);
      expect(nOf('3'), 3);
      expect(nOf(null), 5);
    });
  });

  group('buildSearchUri 回归（旧行为不变）', () {
    test('ddg / bing / custom 保持原语义，新 provider 安全兜底', () {
      expect(buildSearchUri(SearchProvider.ddg, 'a b').host,
          contains('duckduckgo'));
      expect(buildSearchUri(SearchProvider.ddg, 'a b').queryParameters['q'],
          'a b');
      expect(buildSearchUri(SearchProvider.bing, 'x').host, contains('bing'));
      expect(
          buildSearchUri(SearchProvider.custom, 'x',
              customEndpoint: 'https://s.example/api').queryParameters['q'],
          'x');
      expect(
          buildSearchUri(SearchProvider.tavily, 'x').host,
          contains('duckduckgo'));
    });
  });

  group('parseSearchResults（新 provider JSON）', () {
    test('tavily：results[].title / url / content', () {
      final body = jsonEncode(<String, dynamic>{
        'results': <Map<String, dynamic>>[
          <String, dynamic>{'title': 'T1', 'url': 'http://a', 'content': 'C1'},
          <String, dynamic>{'title': 'T2', 'url': 'http://b', 'content': 'C2'},
        ]
      });
      final hits = parseSearchResults(SearchProvider.tavily, body);
      expect(hits.length, 2);
      expect(hits[0].title, 'T1');
      expect(hits[0].snippet, 'C1');
      expect(hits[0].url, 'http://a');
      expect(hits[1].title, 'T2');
    });

    test('exa：results[].title / url / text', () {
      final body = jsonEncode(<String, dynamic>{
        'results': <Map<String, dynamic>>[
          <String, dynamic>{'title': 'E1', 'url': 'http://e', 'text': 'ET1'},
        ]
      });
      final hits = parseSearchResults(SearchProvider.exa, body);
      expect(hits.length, 1);
      expect(hits[0].title, 'E1');
      expect(hits[0].snippet, 'ET1');
      expect(hits[0].url, 'http://e');
    });

    test('brave：web.results[].title / url / description', () {
      final body = jsonEncode(<String, dynamic>{
        'web': <String, dynamic>{
          'results': <Map<String, dynamic>>[
            <String, dynamic>{
              'title': 'B1',
              'url': 'http://b1',
              'description': 'BD1'
            },
            <String, dynamic>{
              'title': 'B2',
              'url': 'http://b2',
              'description': 'BD2'
            },
          ]
        }
      });
      final hits = parseSearchResults(SearchProvider.brave, body);
      expect(hits.length, 2);
      expect(hits[0].title, 'B1');
      expect(hits[0].snippet, 'BD1');
      expect(hits[0].url, 'http://b1');
    });

    test('searxng：results[].title / url / content', () {
      final body = jsonEncode(<String, dynamic>{
        'results': <Map<String, dynamic>>[
          <String, dynamic>{'title': 'S1', 'url': 'http://s', 'content': 'SC1'},
        ]
      });
      final hits = parseSearchResults(SearchProvider.searxng, body);
      expect(hits.length, 1);
      expect(hits[0].title, 'S1');
      expect(hits[0].snippet, 'SC1');
    });

    test('jina：data[] JSON 与非 JSON 按非空行切分', () {
      final j = jsonEncode(<String, dynamic>{
        'data': <Map<String, dynamic>>[
          <String, dynamic>{
            'title': 'J1',
            'url': 'http://j1',
            'content': 'JC1'
          },
        ]
      });
      final hits = parseSearchResults(SearchProvider.jina, j);
      expect(hits.length, 1);
      expect(hits[0].title, 'J1');
      expect(hits[0].snippet, 'JC1');
      expect(hits[0].url, 'http://j1');

      final lines = parseSearchResults(
          SearchProvider.jina, 'line1\n\n  line2  \nline3');
      expect(lines.length, 3);
      expect(lines[0].title, 'line1');
      expect(lines[1].title, 'line2');
    });

    test('maxResults 限制条数（默认 5）', () {
      final body = jsonEncode(<String, dynamic>{
        'results': List<Map<String, dynamic>>.generate(
            10,
            (i) => <String, dynamic>{
                  'title': 'T$i',
                  'url': 'u$i',
                  'content': 'c$i'
                })
      });
      expect(parseSearchResults(SearchProvider.tavily, body, maxResults: 3).length,
          3);
      expect(parseSearchResults(SearchProvider.tavily, body).length, 5);
    });

    test('坏 JSON / 缺根字段返回空列表', () {
      expect(parseSearchResults(SearchProvider.tavily, '{not json'), isEmpty);
      expect(parseSearchResults(SearchProvider.brave, '{}'), isEmpty);
      expect(parseSearchResults(SearchProvider.exa, '[]'), isEmpty);
    });

    test('旧 HTML provider 行为不变', () {
      const ddgHtml = '<a class="result__a" href="u1">标题一</a>'
          '<a class="result__snippet">摘要一</a>';
      final hits = parseSearchResults(SearchProvider.ddg, ddgHtml);
      expect(hits.length, 1);
      expect(hits[0].title, '标题一');
      expect(hits[0].snippet, '摘要一');
    });
  });

  group('makeSearchOutcome', () {
    test('成功：新 provider + maxResults 透传', () {
      final body = jsonEncode(<String, dynamic>{
        'results': List<Map<String, dynamic>>.generate(
            8,
            (i) => <String, dynamic>{
                  'title': 'T$i',
                  'url': 'u',
                  'content': 'c'
                })
      });
      final ok = makeSearchOutcome(SearchProvider.tavily, body,
          statusCode: 200, failVisible: true, maxResults: 4);
      expect(ok.ok, isTrue);
      expect(ok.hits.length, 4);
      expect(ok.toVisibleText(), contains('T0'));
    });

    test('失败：非 200 / 网络错误 / 空结果 + fail_visible 判定', () {
      final http = makeSearchOutcome(SearchProvider.ddg, '',
          statusCode: 503, failVisible: true);
      expect(http.ok, isFalse);
      expect(http.toVisibleText(), contains('503'));

      final hidden = makeSearchOutcome(SearchProvider.ddg, '',
          statusCode: 503, failVisible: false);
      expect(hidden.toVisibleText(), '');

      final net = makeSearchOutcome(SearchProvider.exa, '',
          statusCode: 0, failVisible: true, networkError: '连接超时');
      expect(net.toVisibleText(), contains('连接超时'));

      final empty = makeSearchOutcome(SearchProvider.brave, '{}',
          statusCode: 200, failVisible: true);
      expect(empty.ok, isFalse);
      expect(empty.toVisibleText(), contains('未解析到搜索结果'));
    });
  });

  group('ScrapeResult', () {
    test('ok=true 与成功 toVisibleText', () {
      const r = ScrapeResult(title: '我的标题', text: '正文内容', url: 'http://x');
      expect(r.ok, isTrue);
      expect(r.toVisibleText(), contains('【网页正文：我的标题】'));
      expect(r.toVisibleText(), contains('正文内容'));
      expect(r.toVisibleText(), contains('（来源：http://x）'));
    });

    test('ok=false 与失败 toVisibleText', () {
      const r = ScrapeResult(url: 'http://x', error: '超时');
      expect(r.ok, isFalse);
      expect(r.toVisibleText(), contains('【网页抓取失败】'));
      expect(r.toVisibleText(), contains('超时'));
      expect(r.toVisibleText(), contains('可改用其他来源'));
    });
  });

  group('scrapeWebPage 正文抽取（本地 stub）', () {
    late HttpServer server;
    late int port;

    setUp(() async {
      server = await HttpServer.bind('127.0.0.1', 0);
      port = server.port;
      server.listen((HttpRequest req) async {
        if (req.uri.path == '/fail') {
          req.response.statusCode = 500;
          await req.response.close();
          return;
        }
        final String body;
        if (req.uri.path == '/big') {
          body = '<html><body>${'x' * 50000}</body></html>';
        } else {
          body = '<html><head><title>测试 &amp; 标题</title>'
              '<style>.x{color:red}</style></head>'
              '<body><!-- 注释别出现 -->'
              '<script>var secret="NO_SCRIPT";</script>'
              '<nav>导航NO_NAV</nav>'
              '<h1>正文 &lt;标题&gt;</h1>'
              '<p>AT&amp;T &quot;引号&quot; &#39;单引号&#39; &nbsp; 结尾</p>'
              '<style>BODY_STYLE_NO</style>'
              '</body></html>';
        }
        req.response.headers.contentType = ContentType.html;
        req.response.write(body);
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('去 script/style/nav/注释 + 抽 title + 解码实体', () async {
      final r = await scrapeWebPage('http://127.0.0.1:$port/page');
      expect(r.ok, isTrue, reason: r.error);
      expect(r.title, '测试 & 标题');
      expect(r.text, isNot(contains('NO_SCRIPT')));
      expect(r.text, isNot(contains('BODY_STYLE_NO')));
      expect(r.text, isNot(contains('color:red')));
      expect(r.text, isNot(contains('NO_NAV')));
      expect(r.text, isNot(contains('注释别出现')));
      expect(r.text, contains('正文'));
      expect(r.text, contains('AT&T'));
      expect(r.text, contains('<标题>'));
      expect(r.text, contains('"引号"'));
      expect(r.text, contains("'单引号'"));
      expect(r.url, 'http://127.0.0.1:$port/page');
    });

    test('maxChars 截断', () async {
      final r = await scrapeWebPage('http://127.0.0.1:$port/big',
          maxChars: 100);
      expect(r.ok, isTrue, reason: r.error);
      expect(r.text.length, 100);
    });

    test('HTTP 500 返回 error 不抛', () async {
      final r = await scrapeWebPage('http://127.0.0.1:$port/fail');
      expect(r.ok, isFalse);
      expect(r.error, contains('500'));
      expect(r.toVisibleText(), contains('【网页抓取失败】'));
    });

    test('非法 scheme 返回 error 不抛（不发请求）', () async {
      expect((await scrapeWebPage('file:///etc/passwd')).ok, isFalse);
      expect((await scrapeWebPage('ftp://x/y')).ok, isFalse);
      expect((await scrapeWebPage('not a url')).ok, isFalse);
      expect((await scrapeWebPage('')).ok, isFalse);
    });
  });

  group('performSearch 集成（本地 stub）', () {
    late HttpServer server;
    late int port;

    setUp(() async {
      server = await HttpServer.bind('127.0.0.1', 0);
      port = server.port;
      server.listen((HttpRequest req) async {
        if (req.uri.path == '/fail') {
          req.response.statusCode = 503;
          await req.response.close();
          return;
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'results': <Map<String, dynamic>>[
            <String, dynamic>{
              'title': '本地结果',
              'snippet': '摘要',
              'url': 'http://local'
            },
          ]
        }));
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('custom provider（HTML 路径）成功返回 hits + failVisible', () async {
      final out = await performSearch(
        query: 'q',
        searchCfg: <String, dynamic>{
          'provider': 'custom',
          'custom_endpoint': 'http://127.0.0.1:$port/custom',
          'fail_visible': true,
        },
      );
      expect(out.ok, isTrue, reason: out.error);
      expect(out.hits.length, 1);
      expect(out.hits.first.title, '本地结果');
      expect(out.failVisible, isTrue);
      expect(out.toVisibleText(), contains('本地结果'));
    });

    test('HTTP 非 200 → 失败可见 + log 回调', () async {
      final logs = <String>[];
      final out = await performSearch(
        query: 'q',
        searchCfg: <String, dynamic>{
          'provider': 'custom',
          'custom_endpoint': 'http://127.0.0.1:$port/fail',
          'fail_visible': true,
        },
        log: (lvl, msg) => logs.add('$lvl:$msg'),
      );
      expect(out.ok, isFalse);
      expect(out.toVisibleText(), contains('503'));
      expect(logs, isNotEmpty);
    });
  });
}

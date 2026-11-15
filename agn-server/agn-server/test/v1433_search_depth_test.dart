// v1.4.33 · P1-12：搜索升级回归。
//
// 报告断点（Latest-check.md §5 #12）：
//  1) API 型服务不够（只有 tavily/exa/jina/brave/searxng）；
//  2) web_scraper 只有静态 HTML 抽取，没有服务端渲染抓取规格 / 边界标注；
//  3) 深度搜索是「固定后缀」多轮（薄封装），不是 LLM 驱动多轮 + 引用标注。
//
// 本测试全部离线：新 provider 只验证请求规格构造 + JSON 解析；渲染抓取
// 只验证规格/解析/如实标注（真 JS 渲染需外部服务，绝不冒充）；LLM 规划器
// 以注入回调验证；llm.dart 接线以注入 searchExecutor / deepSearchPlanner
// 端到端验证，且默认分支（plan != llm）逐字零回归。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/llm.dart';
import 'package:agn_server/research_kit.dart';
import 'package:agn_server/search_providers.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/web_scraper.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late Store store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('agn-v1433-search-');
    store = Store(dir.path)..seed();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  LlmService newLlm() => LlmService(store);

  // ───────────── A. 新增 4 家 API provider ─────────────
  group('A. Firecrawl / Perplexity / LinkUp / Zhipu', () {
    test('A1 resolve / name / isApiSearchProvider', () {
      expect(resolveSearchProvider('firecrawl'), SearchProvider.firecrawl);
      expect(resolveSearchProvider('  PERPLEXITY '),
          SearchProvider.perplexity);
      expect(resolveSearchProvider('sonar'), SearchProvider.perplexity);
      expect(resolveSearchProvider('linkup'), SearchProvider.linkup);
      expect(resolveSearchProvider('ZHIPU'), SearchProvider.zhipu);
      expect(resolveSearchProvider('bigmodel'), SearchProvider.zhipu);
      expect(resolveSearchProvider('glm'), SearchProvider.zhipu);
      for (final p in <SearchProvider>[
        SearchProvider.firecrawl,
        SearchProvider.perplexity,
        SearchProvider.linkup,
        SearchProvider.zhipu,
      ]) {
        expect(searchProviderName(p), isNotEmpty);
        expect(isApiSearchProvider(p), isTrue);
      }
      expect(isApiSearchProvider(SearchProvider.ddg), isFalse);
      expect(isApiSearchProvider(SearchProvider.bing), isFalse);
      expect(isApiSearchProvider(SearchProvider.custom), isFalse);
    });

    test('A2 buildApiSearchSpec 4 家都构造 POST + Bearer + 合法 JSON body', () {
      for (final p in <SearchProvider>[
        SearchProvider.firecrawl,
        SearchProvider.perplexity,
        SearchProvider.linkup,
        SearchProvider.zhipu,
      ]) {
        final spec = buildApiSearchSpec(
            p, 'Flutter 状态管理', <String, dynamic>{
          'api_key': 'K123',
          'max_results': 3,
        });
        expect(spec, isNotNull, reason: '${searchProviderName(p)} 无规格');
        expect(spec!.method, 'POST');
        expect(spec.headers['Authorization'], 'Bearer K123');
        expect(spec.headers['content-type'], 'application/json');
        expect(spec.uri.host, isNotEmpty);
        final body = jsonDecode(spec.body!) as Map;
        expect(body, isA<Map>());
      }
      // HTML 型 provider 仍返回 null（零回归）
      expect(buildApiSearchSpec(SearchProvider.ddg, 'q', <String, dynamic>{}),
          isNull);
    });

    test('A3 parseSearchResults 4 家典型响应解析为统一命中', () {
      final cases = <SearchProvider, String>{
        SearchProvider.firecrawl: jsonEncode(<String, dynamic>{
          'data': <Map<String, dynamic>>[
            <String, dynamic>{
              'title': 'FC 标题',
              'url': 'https://fc.example/a',
              'description': 'FC 摘要',
            },
          ],
        }),
        SearchProvider.linkup: jsonEncode(<String, dynamic>{
          'results': <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'LU 名称',
              'url': 'https://lu.example/b',
              'content': 'LU 正文',
            },
          ],
        }),
        SearchProvider.zhipu: jsonEncode(<String, dynamic>{
          'web_search': <Map<String, dynamic>>[
            <String, dynamic>{
              'title': 'GLM 标题',
              'link': 'https://zhipu.example/c',
              'content': 'GLM 摘要',
            },
          ],
        }),
      };
      for (final e in cases.entries) {
        final hits = parseSearchResults(e.key, e.value, maxResults: 5);
        expect(hits.length, 1, reason: '${searchProviderName(e.key)} 未解析');
        expect(hits.first.title, isNotEmpty);
        expect(hits.first.url, startsWith('https://'));
        expect(hits.first.snippet, isNotEmpty);
      }
      // Perplexity：综述 + citations
      final pp = parseSearchResults(
          SearchProvider.perplexity,
          jsonEncode(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{'content': '一段综述'},
              },
            ],
            'citations': <String>['https://pp.example/x', 'https://pp.example/y'],
          }),
          maxResults: 5);
      expect(pp.length, 3);
      expect(pp.first.snippet, '一段综述');
      expect(pp[1].url, 'https://pp.example/x');
      expect(pp[2].title, 'pp.example');
    });

    test('A4 空 / 畸形 / 路径不命中一律返回空，不抛、不伪造', () {
      for (final p in <SearchProvider>[
        SearchProvider.firecrawl,
        SearchProvider.perplexity,
        SearchProvider.linkup,
        SearchProvider.zhipu,
      ]) {
        expect(parseSearchResults(p, 'not json'), isEmpty);
        expect(parseSearchResults(p, '{}'), isEmpty);
        expect(parseSearchResults(p, '{"data":[]}'), isEmpty);
        expect(parseSearchResults(p, '[1,2,3]'), isEmpty);
      }
    });

    test('A5 buildSearchUri 对新 provider 仍兜底 ddg（HTML 路径零回归）', () {
      for (final p in <SearchProvider>[
        SearchProvider.firecrawl,
        SearchProvider.perplexity,
        SearchProvider.linkup,
        SearchProvider.zhipu,
      ]) {
        final uri = buildSearchUri(p, 'a b');
        expect(uri.host, 'html.duckduckgo.com');
        expect(uri.queryParameters['q'], 'a b');
      }
    });

    test('A6 makeSearchOutcome：新 provider 空命中如实失败可见', () {
      final o = makeSearchOutcome(SearchProvider.firecrawl, '{"data":[]}',
          statusCode: 200, failVisible: true);
      expect(o.ok, isFalse);
      expect(o.toVisibleText(), contains('联网搜索失败'));
      final ok = makeSearchOutcome(
          SearchProvider.linkup,
          jsonEncode(<String, dynamic>{
            'results': <Map<String, dynamic>>[
              <String, dynamic>{'name': 'A', 'url': 'https://a', 'content': 'c'},
            ],
          }),
          statusCode: 200,
          failVisible: true);
      expect(ok.ok, isTrue);
      expect(ok.hits.length, 1);
    });
  });

  // ───────────── B. 服务端渲染抓取规格 + 如实标注 ─────────────
  group('B. 渲染抓取规格与诚实边界', () {
    test('B1 extractReadableText 纯函数：去噪 / title / 先去标签再解码', () {
      final r = extractReadableText('<html><head><title>标题 &amp; T</title>'
          '<style>.x{color:red}</style></head><body>'
          '<header>页头NO_HEADER</header><nav>导航NO_NAV</nav>'
          '<script>var s="NO_SCRIPT";</script><!-- 注释NO_COMMENT -->'
          '<h1>正文 &lt;标题&gt;</h1><p>AT&amp;T &quot;引号&quot;</p>'
          '<footer>页脚NO_FOOTER</footer></body></html>');
      expect(r.ok, isTrue);
      expect(r.title, '标题 & T');
      expect(r.text, contains('正文'));
      expect(r.text, contains('<标题>'), reason: '先去标签再解码实体');
      expect(r.text, contains('AT&T'));
      expect(r.text, contains('"引号"'));
      for (final noise in <String>[
        'NO_HEADER',
        'NO_NAV',
        'NO_SCRIPT',
        'NO_COMMENT',
        'NO_FOOTER',
        'color:red',
      ]) {
        expect(r.text, isNot(contains(noise)), reason: noise);
      }
      expect(r.rendered, isFalse, reason: '本地静态抽取绝不冒充已渲染');
    });

    test('B2 <main>/<article> 优先正文区', () {
      final r = extractReadableText('<html><body>'
          '<aside>侧栏NO_ASIDE</aside>'
          '<main><p>主体正文 ONLY_MAIN</p></main>'
          '<footer>页脚NO_FOOTER</footer></body></html>');
      expect(r.text, contains('ONLY_MAIN'));
      expect(r.text, isNot(contains('NO_ASIDE')));
      expect(r.text, isNot(contains('NO_FOOTER')));
    });

    test('B3 maxChars 截断', () {
      final r = extractReadableText('<p>${'x' * 500}</p>', maxChars: 100);
      expect(r.text.length, 100);
    });

    test('B4 ScrapeResult 默认 rendered:false 且 toJson 如实标注', () {
      const r = ScrapeResult(title: 'T', text: 'X', url: 'http://x');
      expect(r.rendered, isFalse);
      expect(r.toJson()['rendered'], isFalse);
      expect(r.toJson()['render_note'].toString(), contains('未运行 JavaScript'));
      expect(r.toVisibleText(), contains('【网页正文：T】'));
    });

    test('B5 buildRenderFetchSpec：firecrawl / jina 规格', () {
      final fc = buildRenderFetchSpec('https://example.com', apiKey: 'K');
      expect(fc.provider, 'firecrawl');
      expect(fc.method, 'POST');
      expect(fc.headers['Authorization'], 'Bearer K');
      expect((jsonDecode(fc.body!) as Map)['url'], 'https://example.com');
      expect((jsonDecode(fc.body!) as Map)['formats'], <String>['markdown']);

      final jina = buildRenderFetchSpec('https://example.com', provider: 'jina');
      expect(jina.provider, 'jina');
      expect(jina.method, 'GET');
      expect(jina.uri.toString(), contains('r.jina.ai'));
      expect(jina.headers.containsKey('Authorization'), isFalse);

      // 未配置 key 仍返回规格（不带 Authorization），由服务端如实报错
      final noKey = buildRenderFetchSpec('https://example.com');
      expect(noKey.headers.containsKey('Authorization'), isFalse);
    });

    test('B6 parseRenderedContent：成功 rendered:true，空/畸形不冒充', () {
      final ok = parseRenderedContent(
          jsonEncode(<String, dynamic>{
            'data': <String, dynamic>{
              'markdown': '# 标题\n正文内容',
              'title': '渲染页',
            },
          }),
          'https://example.com');
      expect(ok.ok, isTrue);
      expect(ok.rendered, isTrue);
      expect(ok.title, '渲染页');
      expect(ok.text, contains('正文内容'));
      expect(ok.renderNote, contains('非本地静态抽取'));

      // Jina Reader 纯文本
      final plain = parseRenderedContent('渲染后的纯文本正文', 'https://e.com');
      expect(plain.ok, isTrue);
      expect(plain.rendered, isTrue);
      expect(plain.text, contains('渲染后的纯文本正文'));

      final empty = parseRenderedContent('{"data":{}}', 'https://e.com');
      expect(empty.ok, isFalse);
      expect(empty.rendered, isFalse);
      expect(empty.renderNote, contains('不伪造'));
    });
  });

  // ───────────── C. LLM 驱动多轮规划器（纯逻辑） ─────────────
  group('C. DeepSearchPlanner', () {
    test('C1 parsePlannedQueries：JSON / 围栏 / 编号行 / 去重 / clamp', () {
      final a = parsePlannedQueries('["q1","q2"]', maxRounds: 3);
      expect(a.fromLlm, isTrue);
      expect(a.queries, <String>['q1', 'q2']);

      final b = parsePlannedQueries('```json\n["r1", "r2"]\n```',
          maxRounds: 5);
      expect(b.fromLlm, isTrue);
      expect(b.queries, <String>['r1', 'r2']);

      final c = parsePlannedQueries('1. 甲\n- 乙\n3) 丙\n甲', maxRounds: 5);
      expect(c.fromLlm, isTrue);
      expect(c.queries, <String>['甲', '乙', '丙']);

      final d = parsePlannedQueries('["a","b","c","d"]', maxRounds: 2);
      expect(d.queries.length, 2);
    });

    test('C2 空/畸形输出回落确定性兜底并如实标注', () {
      final empty = parsePlannedQueries('', fallbackQuery: 'Flutter');
      expect(empty.fromLlm, isFalse);
      expect(empty.fallbackReason, isNotNull);
      expect(empty.queries.first, 'Flutter');

      final bad = parsePlannedQueries('[not json',
          fallbackQuery: 'Dart', maxRounds: 2);
      expect(bad.fromLlm, isFalse);
      expect(bad.queries.first, 'Dart');

      final stop = parsePlannedQueries('[]', fallbackQuery: 'X');
      expect(stop.fromLlm, isTrue, reason: 'LLM 明确判定无需继续');
      expect(stop.queries, isEmpty);
    });

    test('C3 buildDeepSearchPlanMessages 结构 + 空命中如实说明', () {
      final noHit = buildDeepSearchPlanMessages(
          query: 'Flutter', round: 1, maxRounds: 3,
          priorHits: <Map<String, dynamic>>[]);
      expect(noHit.length, 2);
      expect(noHit.first['role'], 'system');
      expect(noHit.last['content'].toString(), contains('不要假装已有结果'));

      final withHit = buildDeepSearchPlanMessages(
          query: 'Flutter', round: 2, maxRounds: 3,
          priorHits: <Map<String, dynamic>>[
            <String, dynamic>{'title': '官方文档', 'url': 'https://docs.flutter.dev'},
          ]);
      expect(withHit.last['content'].toString(), contains('docs.flutter.dev'));
    });

    test('C4 annotateCitationReport：引用映射 + 文本标注 + unmatched', () {
      final hits = <Map<String, dynamic>>[
        <String, dynamic>{'citation': 1, 'title': 'Flutter 文档', 'url': 'https://a', 'snippet': 's'},
        <String, dynamic>{'citation': 2, 'title': '未出现来源', 'url': 'https://b', 'snippet': ''},
      ];
      final r = annotateCitationReport(hits,
          answerText: '参见 Flutter 文档的说明');
      expect(r['citation_count'], 2);
      expect(r['marks_applied'], 1);
      expect(r['unmatched'], 1);
      expect(r['annotated_text'].toString(), contains('[1]'));
      expect((r['citation_map'] as List).length, 2);
    });

    test('C5 旧纯函数零回归（确定性后缀仍在）', () {
      expect(buildDeepSearchQueries('Flutter', rounds: 3).length, 3);
      expect(formatCitations(<Map<String, dynamic>>[]), '');
      expect(
          mergeSearchRounds(<List<Map<String, dynamic>>>[
            <Map<String, dynamic>>[
              <String, dynamic>{'title': 'A', 'url': 'https://a'},
            ],
          ]).first['citation'],
          1);
    });

    test('C6 无 plan 无 search：无命中、如实兜底、绝不伪造', () async {
      final report = await DeepSearchPlanner(query: 'Flutter', maxRounds: 3).run();
      expect(report.hasHits, isFalse);
      expect(report.hits, isEmpty);
      expect(report.citationsText, isEmpty);
      expect(report.llmPlannedRounds, 0);
      expect(report.fallbackRounds, greaterThan(0));
      expect(report.toVisibleText(), contains('未伪造'));
      expect(report.toJson()['honest_note'].toString(), contains('绝不伪造'));
    });

    test('C7 注入 fake LLM 规划 + fake 检索：真多轮、LLM 规划计数、引用编号',
        () async {
      var planCalls = 0;
      final searched = <String>[];
      final planner = DeepSearchPlanner(
        query: 'Flutter',
        maxRounds: 3,
        plan: (msgs) async {
          planCalls++;
          expect(msgs.length, 2);
          return '["Flutter 源码分析", "Flutter 性能对比"]';
        },
        search: (q) async {
          searched.add(q);
          return <Map<String, dynamic>>[
            <String, dynamic>{
              'title': '命中-$q',
              'url': 'https://e.com/${q.hashCode}',
              'snippet': '摘要',
            },
          ];
        },
      );
      final report = await planner.run();
      expect(planCalls, greaterThan(0));
      expect(searched.length, greaterThanOrEqualTo(2));
      expect(report.llmPlannedRounds, greaterThan(0));
      expect(report.hasHits, isTrue);
      expect(report.hits.length, greaterThanOrEqualTo(2));
      expect(report.citationsText, contains('[1]'));
      expect(report.hits.first['citation'], 1);
      expect(report.toVisibleText(), contains('LLM 规划'));
    });

    test('C8 LLM 规划抛异常 → 确定性兜底 + 如实原因', () async {
      final planner = DeepSearchPlanner(
        query: 'Dart',
        maxRounds: 3,
        plan: (msgs) async => throw StateError('上游不可用'),
        search: (q) async => <Map<String, dynamic>>[],
      );
      final report = await planner.run();
      expect(report.llmPlannedRounds, 0);
      expect(report.fallbackRounds, greaterThan(0));
      expect(report.fallbackReasons.join(), contains('LLM 规划异常'));
      expect(report.hasHits, isFalse);
    });

    test('C9 检索执行器抛异常 → 该轮空命中 + 如实 error，不伪造', () async {
      final planner = DeepSearchPlanner(
        query: 'X',
        maxRounds: 2,
        search: (q) async => throw StateError('network down'),
      );
      final report = await planner.run();
      expect(report.hasHits, isFalse);
      expect(report.perRound.first['error'].toString(),
          contains('检索执行失败'));
      expect(report.toVisibleText(), contains('未伪造'));
    });
  });

  // ───────────── D. llm.dart 真接线 ─────────────
  group('D. 主循环接线', () {
    test('D1 deep_research schema 补 plan 参数', () {
      final schemas = newLlm().toolSchemasForTest();
      final dr = schemas.firstWhere(
          (s) => (s['function'] as Map)['name'] == 'deep_research');
      final props = ((dr['function'] as Map)['parameters'] as Map)['properties']
          as Map;
      expect(props.containsKey('query'), isTrue);
      expect(props.containsKey('plan'), isTrue);
      expect((dr['function'] as Map)['description'].toString(),
          contains('动态规划'));
    });

    test('D2 plan=llm 真走 LLM 规划器：命中 / 引用 / 报告', () async {
      final llm = newLlm();
      llm.searchExecutor = ({
        required String query,
        required Map<String, dynamic> searchCfg,
        int maxResults = 5,
        void Function(String level, String msg)? log,
      }) async {
        return SearchOutcome(hits: <SearchHit>[
          SearchHit(
            title: '命中-$query',
            url: 'https://e.com/${query.hashCode}',
            snippet: '',
          ),
        ]);
      };
      llm.deepSearchPlanner = (msgs) async =>
          '["第二轮检索词", "第三轮交叉验证"]';
      final r = await llm.runToolForTest('deep_research',
          <String, dynamic>{'query': 'Flutter', 'rounds': 3, 'plan': 'llm'});
      expect(r['success'], isTrue, reason: r['output'].toString());
      final j = r['_deep_research'] as Map<String, dynamic>;
      expect(j['has_hits'], isTrue);
      expect(j['llm_planned_rounds'] as int, greaterThan(0));
      expect((j['queries'] as List).length, greaterThanOrEqualTo(2));
      expect(j['citation_count'] as int, greaterThanOrEqualTo(1));
      expect(r['output'].toString(), contains('[1]'));
      expect(r['output'].toString(), contains('LLM 规划'));
    });

    test('D3 默认分支（无 plan）零回归：无命中如实不伪造', () async {
      final llm = newLlm();
      llm.searchExecutor = ({
        required String query,
        required Map<String, dynamic> searchCfg,
        int maxResults = 5,
        void Function(String level, String msg)? log,
      }) async =>
          SearchOutcome(error: '服务不可用');
      final r = await llm.runToolForTest('deep_research',
          <String, dynamic>{'query': 'Flutter', 'rounds': 2});
      expect(r['success'], isFalse);
      expect(r['output'].toString(), contains('未伪造'));
      expect(r.containsKey('_deep_research'), isFalse,
          reason: '默认分支逐字保留旧返回结构');
    });

    test('D4 scrape_web 非法地址：如实失败 + _render 标注未渲染', () async {
      final llm = newLlm();
      final r = await llm.runToolForTest('scrape_web',
          <String, dynamic>{'url': 'ftp://x/y'});
      expect(r['success'], isFalse);
      final render = r['_render'] as Map<String, dynamic>;
      expect(render['rendered'], isFalse);
      expect(render['render_note'].toString(), contains('未运行 JavaScript'));
    });

    test('D5 scrape_web 成功：output 如实标注静态抽取、未冒充渲染', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        req.response.headers.contentType = ContentType.html;
        req.response.write('<html><head><title>本地页</title></head>'
            '<body><main><p>正文 ONLY_BODY</p></main></body></html>');
        await req.response.close();
      });
      final llm = newLlm();
      final r = await llm.runToolForTest('scrape_web',
          <String, dynamic>{'url': 'http://127.0.0.1:${server.port}/'});
      expect(r['success'], isTrue);
      expect(r['output'].toString(), contains('ONLY_BODY'));
      expect(r['output'].toString(), contains('未运行 JavaScript'));
      expect((r['_render'] as Map)['rendered'], isFalse);
    });
  });
}

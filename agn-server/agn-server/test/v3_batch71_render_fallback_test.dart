// v3 审计报告不完整#8（第七十一批）：网页渲染抓取免费兜底链。
//
// 断点：web_scraper.dart 静态抓取为主，渲染服务 Jina 需付费 Key，
// rendered 默认 false；无免费的服务端渲染兜底。本批实现渲染兜底链：
//  1) 已配置 Key → 付费通道（行为不变）；
//  2) 无 Key / 付费失败 → 免费兜底 GET <freePrefix><url>
//     （默认 Jina Reader 免费层，无 Key、有速率限制）；
//  3) 全部失败 → rendered=false 如实返回，绝不伪造成功。
//
// 验证（mock HTTP 模式：HttpServer.bind('127.0.0.1', 0) 随机端口 +
// 参数化 base URL，沿用 batch31 模式）：
//  T1) 已配置 Key → 付费通道（mock 验证 Authorization 头带上）；
//  T2) 无 Key → 免费兜底（mock 免费端点）rendered=true + free_tier 标注；
//  T3) 免费兜底失败（mock 500）→ rendered=false 如实；
//  T4) 非法 URL 容错不崩（不发请求）；
//  T5) Key 配置了但付费通道失败 → 回退免费层并标注（设计决策：测试锁定）。
// 依赖说明：llm.dart 属大文件，首次编译慢，故整个文件用宽松 timeout。
@Timeout(Duration(seconds: 240))
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/web_scraper.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late Store store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('agn-batch71-');
    store = Store(dir.path)..seed();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  /// mock 付费/免费渲染端点（用 Authorization 头区分付费/免费请求，
  /// 贴近真实语义：付费通道带 Bearer Key，免费层无 Key）。
  /// [paidStatus] 付费通道状态码；[freeStatus] 免费兜底状态码。
  Future<String> startMockRenderServer({
    int paidStatus = 200,
    int freeStatus = 200,
    List<String>? seenAuthHeaders,
  }) async {
    final seen = seenAuthHeaders ?? <String>[];
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((HttpRequest req) async {
      final auth =
          req.headers.value(HttpHeaders.authorizationHeader) ?? '<none>';
      seen.add(auth);
      final isPaid = auth != '<none>';
      final status = isPaid ? paidStatus : freeStatus;
      if (isPaid) {
        if (status == 200) {
          req.response.write(jsonEncode(<String, dynamic>{
            'data': <String, dynamic>{
              'title': '付费渲染页',
              'markdown': '# 付费通道正文 PAID_RENDERED_BODY',
            },
          }));
        } else {
          req.response.statusCode = status;
        }
      } else {
        if (status == 200) {
          req.response.write('# 免费层正文');
        } else {
          req.response.statusCode = status;
        }
      }
      await req.response.close();
    });
    return 'http://127.0.0.1:${server.port}/';
  }

  group('T. 纯函数层（无 IO）', () {
    test('T0a buildRenderFetchSpec freePrefix 可注入（默认 r.jina.ai）', () {
      // 默认前缀不变（零回归）。
      final d = buildRenderFetchSpec('https://example.com',
          provider: 'jina');
      expect(d.uri.toString(), 'https://r.jina.ai/https://example.com');
      expect(d.headers.containsKey('Authorization'), isFalse);
      expect(d.headers['Accept'], 'text/plain');
      // 注入 mock 前缀。
      final m = buildRenderFetchSpec('http://127.0.0.1:9/x',
          provider: 'jina', freePrefix: 'http://127.0.0.1:9/free/');
      expect(m.uri.toString(), 'http://127.0.0.1:9/free/http://127.0.0.1:9/x');
      // 空串回退默认。
      final f = buildRenderFetchSpec('https://example.com',
          provider: 'jina', freePrefix: '  ');
      expect(f.uri.toString(), contains('r.jina.ai'));
      // firecrawl 分支不受影响（零回归）。
      final fc = buildRenderFetchSpec('https://example.com',
          apiKey: 'K', freePrefix: 'http://mock/');
      expect(fc.provider, 'firecrawl');
      expect(fc.method, 'POST');
      expect((jsonDecode(fc.body!) as Map)['url'], 'https://example.com');
    });

    test('T0b parseRenderedContent renderTier 档位标注（paid/free_tier）',
        () {
      // 默认 paid（零回归：既有测试锁定 renderNote 原文案）。
      final paid = parseRenderedContent(
          jsonEncode(<String, dynamic>{
            'data': <String, dynamic>{
              'markdown': '# 正文',
              'title': '付费页',
            },
          }),
          'https://example.com');
      expect(paid.rendered, isTrue);
      expect(paid.renderTier, 'paid');
      expect(paid.renderNote, contains('非本地静态抽取'));
      expect(paid.renderNote, isNot(contains('免费')));
      // free_tier 档位：note 联动标注。
      final free = parseRenderedContent('免费层正文', 'https://example.com',
          renderTier: 'free_tier');
      expect(free.rendered, isTrue);
      expect(free.renderTier, 'free_tier');
      expect(free.renderNote, contains('免费兜底层'));
      expect(free.renderNote, contains('速率限制'));
      // 空正文 / 畸形不冒充（零回归）。纯文本（Jina Reader 格式）非空即成功；
      // 以 { 开头的畸形 JSON 才走解析失败路径。
      expect(
          parseRenderedContent('', 'https://x').ok, isFalse);
      expect(
          parseRenderedContent(jsonEncode(<String, dynamic>{
            'data': <String, dynamic>{},
          }), 'https://x')
              .ok,
          isFalse);
      expect(parseRenderedContent('{bad json', 'https://x').ok, isFalse);
    });

    test('T0c ScrapeResult.toJson 含 render_tier 字段', () {
      final j = ScrapeResult(
              title: 't', text: 'b', url: 'https://x', rendered: true, renderTier: 'free_tier')
          .toJson();
      expect(j['render_tier'], 'free_tier');
      expect(j['rendered'], isTrue);
      // 默认值：本地静态抽取 → ''。
      expect(ScrapeResult(url: 'https://x').toJson()['render_tier'], '');
    });
  });

  group('I. 编排层 renderScrapeWebPage（mock HTTP）', () {
    test('T1 已配置 Key → 付费通道（Authorization 头带上）', () async {
      final seen = <String>[];
      final base = await startMockRenderServer(seenAuthHeaders: seen);
      final r = await renderScrapeWebPage(
        'https://example.com/page',
        provider: 'jina',
        apiKey: 'SK-PAID-KEY',
        freePrefix: '${base}free/',
      );
      expect(r.ok, isTrue, reason: r.error);
      expect(r.rendered, isTrue);
      expect(r.renderTier, 'paid');
      expect(r.text, contains('PAID_RENDERED_BODY'));
      // 付费通道必须带 Authorization。
      expect(seen, isNotEmpty);
      expect(seen.first, 'Bearer SK-PAID-KEY');
    });

    test('T2 无 Key → 免费兜底 rendered=true + free_tier 标注', () async {
      final seen = <String>[];
      final base = await startMockRenderServer(seenAuthHeaders: seen);
      final r = await renderScrapeWebPage(
        'https://example.com/page',
        freePrefix: '${base}free/',
      );
      expect(r.ok, isTrue, reason: r.error);
      expect(r.rendered, isTrue);
      expect(r.renderTier, 'free_tier');
      expect(r.text, contains('免费层正文'));
      expect(r.renderNote, contains('免费兜底层'));
      // 免费层不带 Key：Authorization 头必须缺失。
      expect(seen.first, '<none>');
    });

    test('T3 免费兜底失败（mock 500）→ rendered=false 如实', () async {
      final base = await startMockRenderServer(freeStatus: 500);
      final r = await renderScrapeWebPage(
        'https://example.com/page',
        freePrefix: '${base}free/',
      );
      expect(r.ok, isFalse);
      expect(r.rendered, isFalse);
      expect(r.renderTier, '');
      expect(r.error, contains('HTTP 500'));
      expect(r.renderNote, contains('不伪造结果'));
    });

    test('T4 非法 URL 容错不崩（不发请求）', () async {
      var hit = 0;
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        hit++;
        await req.response.close();
      });
      final prefix = 'http://127.0.0.1:${server.port}/';
      for (final bad in <String>[
        '',
        'not a url',
        'ftp://x/y',
        'file:///etc/passwd',
      ]) {
        final r = await renderScrapeWebPage(bad, freePrefix: prefix);
        expect(r.ok, isFalse, reason: bad);
        expect(r.rendered, isFalse);
        expect(r.error, contains('仅支持 http/https'));
      }
      expect(hit, 0, reason: '非法 URL 必须在发请求前被拒');
    });

    test('T5 付费通道失败 → 回退免费层并标注（设计锁定）', () async {
      final seen = <String>[];
      final base = await startMockRenderServer(
          paidStatus: 500, seenAuthHeaders: seen);
      final r = await renderScrapeWebPage(
        'https://example.com/page',
        provider: 'jina',
        apiKey: 'SK-PAID-KEY',
        freePrefix: '${base}free/',
      );
      expect(r.ok, isTrue, reason: r.error);
      expect(r.rendered, isTrue);
      expect(r.renderTier, 'free_tier');
      expect(r.text, contains('免费层正文'));
      expect(r.renderNote, contains('免费兜底层'));
      // 两次请求都发出：付费（带 Key）→ 免费（无 Key）。
      expect(seen.length, 2);
      expect(seen[0], 'Bearer SK-PAID-KEY');
      expect(seen[1], '<none>');
    });

    test('T5b 付费通道 200 但解析失败（空正文）→ 也回退免费层', () async {
      final seen = <String>[];
      // 付费端点返回 200 空正文（按 Authorization 头区分）。
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        final auth =
            req.headers.value(HttpHeaders.authorizationHeader) ?? '<none>';
        seen.add(auth);
        if (auth != '<none>') {
          await req.response.close();
          return;
        }
        req.response.write('免费层兜住了解析失败');
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}/';
      final r = await renderScrapeWebPage(
        'https://example.com/page',
        provider: 'jina',
        apiKey: 'SK-PAID-KEY',
        freePrefix: '${base}free/',
      );
      expect(r.ok, isTrue, reason: r.error);
      expect(r.renderTier, 'free_tier');
      expect(r.text, contains('免费层兜住了解析失败'));
      expect(seen.length, 2);
      expect(seen[0], 'Bearer SK-PAID-KEY');
      expect(seen[1], '<none>');
    });
  });

  group('L. llm.dart scrape_web 接线（mock HTTP）', () {
    test('L1 rendered:true + 配置 free_prefix → 免费兜底全链路', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        req.response.write('LLM_WIRE_FREE_BODY 服务端渲染正文');
        await req.response.close();
      });
      final llm = LlmService(store);
      // 配置 free_prefix 指向 mock（extras.render_service）。
      store.config['extras'] = <String, dynamic>{
        'render_service': <String, dynamic>{
          'free_prefix': 'http://127.0.0.1:${server.port}/free/',
        },
      };
      final r = await llm.runToolForTest('scrape_web', <String, dynamic>{
        'url': 'https://example.com/page',
        'rendered': true,
      });
      expect(r['success'], isTrue, reason: r['output'].toString());
      expect(r['output'].toString(), contains('LLM_WIRE_FREE_BODY'));
      final render = r['_render'] as Map<String, dynamic>;
      expect(render['rendered'], isTrue);
      expect(render['render_tier'], 'free_tier');
      expect(render['render_note'].toString(), contains('免费兜底层'));
    });

    test('L2 rendered 未传（默认）→ 本地静态抽取零回归', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        req.response.headers.contentType = ContentType.html;
        req.response.write(
            '<html><head><title>页</title></head><body><main>'
            '<p>STATIC_ONLY_BODY</p></main></body></html>');
        await req.response.close();
      });
      final llm = LlmService(store);
      final r = await llm.runToolForTest('scrape_web', <String, dynamic>{
        'url': 'http://127.0.0.1:${server.port}/',
      });
      expect(r['success'], isTrue, reason: r['output'].toString());
      expect(r['output'].toString(), contains('STATIC_ONLY_BODY'));
      expect(r['output'].toString(), contains('未运行 JavaScript'));
      final render = r['_render'] as Map<String, dynamic>;
      expect(render['rendered'], isFalse);
      expect(render['render_tier'], '');
    });

    test('L3 rendered:true + 付费 Key 配置 → 付费通道优先（Authorization 带上）',
        () async {
      final seen = <String>[];
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        seen.add(req.headers.value(HttpHeaders.authorizationHeader) ?? '<none>');
        if (req.uri.path.contains('/paid/')) {
          req.response.write(jsonEncode(<String, dynamic>{
            'data': <String, dynamic>{
              'title': '付费页',
              'markdown': 'PAID_VIA_LLM 正文',
            },
          }));
          await req.response.close();
          return;
        }
        req.response.write('免费层正文（不该被走到）');
        await req.response.close();
      });
      final llm = LlmService(store);
      store.config['extras'] = <String, dynamic>{
        'render_service': <String, dynamic>{
          'provider': 'firecrawl',
          'api_key': 'SK-L3-KEY',
          'endpoint': 'http://127.0.0.1:${server.port}/paid/scrape',
          'free_prefix': 'http://127.0.0.1:${server.port}/free/',
        },
      };
      final r = await llm.runToolForTest('scrape_web', <String, dynamic>{
        'url': 'https://example.com/page',
        'rendered': true,
      });
      expect(r['success'], isTrue, reason: r['output'].toString());
      expect(r['output'].toString(), contains('PAID_VIA_LLM'));
      expect(seen.first, 'Bearer SK-L3-KEY');
      final render = r['_render'] as Map<String, dynamic>;
      expect(render['rendered'], isTrue);
      expect(render['render_tier'], 'paid');
    });

    test('L4 rendered:true 付费失败 → 回退免费层（端到端兜底链）', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        if (req.uri.path.contains('/paid/')) {
          req.response.statusCode = 500;
          await req.response.close();
          return;
        }
        req.response.write('LLM_WIRE_FALLBACK_BODY 免费兜底正文');
        await req.response.close();
      });
      final llm = LlmService(store);
      store.config['extras'] = <String, dynamic>{
        'render_service': <String, dynamic>{
          'provider': 'firecrawl',
          'api_key': 'SK-L4-KEY',
          'endpoint': 'http://127.0.0.1:${server.port}/paid/scrape',
          'free_prefix': 'http://127.0.0.1:${server.port}/free/',
        },
      };
      final r = await llm.runToolForTest('scrape_web', <String, dynamic>{
        'url': 'https://example.com/page',
        'rendered': true,
      });
      expect(r['success'], isTrue, reason: r['output'].toString());
      expect(r['output'].toString(), contains('LLM_WIRE_FALLBACK_BODY'));
      final render = r['_render'] as Map<String, dynamic>;
      expect(render['render_tier'], 'free_tier');
    });
  });
}

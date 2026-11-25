// v1.4.34 · 审计第十六批（v2 报告 P1）：O2 JS 自定义搜索源 + L9 图表显示工具。
//
// 报告断点（AGN-Studios-三方功能对比与缺漏审计报告-v2.md）：
//  O2：AGN custom provider 仅固定端点配置；对标 RikkaHub
//      CustomJsSearchService 的「用户 JS 脚本驱动搜索源（无上限）」。
//      实现路径：search_providers.dart 增 js 源类型 → QuickJS eval
//      （QuickJsRuntime 已有）→ 结构化结果。因 QuickJS JNI 无 fetch 桥，
//      本批采用两段式契约：脚本 buildRequest 构造请求 → Dart 发 HTTP →
//      脚本 parseResponse 解析结果（网络留在 Dart，变换留在沙箱）。
//  L9：AGN 无 chart_display；对标 RikkaHub ChartDisplayTool
//      （AI 生成图表卡片渲染）。实现路径：工具注册 + 现有 Markdown
//      管线挂渲染（本批交付 fenced ```chart 结构化块，前端可挂 fl_chart）。
//
// 测试全部离线：jsEval 以注入回调模拟 QuickJS（含错误路径）；
// 桥不可用 / 脚本缺失 / 非法返回 / 数值校验失败全部如实断言，绝不伪造。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/agent_tools.dart';
import 'package:agn_server/research_kit.dart';
import 'package:agn_server/search_providers.dart';
import 'package:agn_server/search_service.dart';
import 'package:test/test.dart';

void main() {
  // ───────────── O2：JS 自定义搜索源 ─────────────
  group('O2. JS 自定义搜索源（两段式契约）', () {
    test('O1 resolve：js / javascript / script 都解析为 js provider', () {
      expect(resolveSearchProvider('js'), SearchProvider.js);
      expect(resolveSearchProvider('JavaScript'), SearchProvider.js);
      expect(resolveSearchProvider('script'), SearchProvider.js);
      expect(searchProviderName(SearchProvider.js), 'js');
      // isApiSearchProvider 排除 js（走专用路径，不走 buildApiSearchSpec）。
      expect(isApiSearchProvider(SearchProvider.js), isFalse);
      // buildApiSearchSpec / parseSearchResults / buildSearchUri 对 js
      // 均为安全兜底（null / 空列表 / ddg 地址），不冒充结果。
      expect(buildApiSearchSpec(SearchProvider.js, 'q', const {}), isNull);
      expect(parseSearchResults(SearchProvider.js, '{}'), isEmpty);
      expect(
          buildSearchUri(SearchProvider.js, 'q').toString(),
          contains('duckduckgo'));
    });

    test('O2 buildJsSearchSpec：合法脚本 → ApiSearchSpec（含 opts 透传）',
        () async {
      final script = '''
{
  buildRequest: function(query, opts) {
    return {
      url: 'https://example.com/search?q=' + encodeURIComponent(query),
      method: 'POST',
      headers: {'content-type': 'application/json',
                'Authorization': 'Bearer tok'},
      body: JSON.stringify({q: query, n: opts.max_results})
    };
  },
  parseResponse: function(body, statusCode, query) { return []; }
}
''';
      // 模拟 QuickJS：真执行 wrapper（用 dart 的 eval 不行——改用本地 JS
      // 契约的受控模拟器，按契约返回合法结果）。
      var seenCode = '';
      Future<String?> jsEval(String code) async {
        seenCode = code;
        // 模拟 QuickJS 对 wrapper 的执行结果（buildRequest 返回合法请求）。
        return jsonEncode(<String, dynamic>{
          'request': <String, dynamic>{
            'url': 'https://example.com/search?q=agn',
            'method': 'post',
            'headers': <String, dynamic>{
              'content-type': 'application/json',
              'Authorization': 'Bearer tok',
            },
            'body': '{"q":"agn","n":5}',
          }
        });
      }

      final r = await buildJsSearchSpec(script, 'agn',
          <String, dynamic>{'max_results': 5}, jsEval: jsEval);
      expect(r.error, isNull, reason: '构造阶段不应失败');
      expect(r.spec, isNotNull);
      expect(r.spec!.method, 'POST');
      expect(r.spec!.uri.toString(), 'https://example.com/search?q=agn');
      expect(r.spec!.headers['Authorization'], 'Bearer tok');
      expect(r.spec!.body, contains('"q":"agn"'));
      // wrapper 里嵌入了用户脚本与两参 JSON 字面量。
      expect(seenCode, contains('buildRequest'));
      expect(seenCode, contains('agn'));
    });

    test('O3 buildJsSearchSpec：脚本缺 buildRequest → 如实报错不伪造', () async {
      final r = await buildJsSearchSpec('{ parseResponse: function(){} }',
          'q', const <String, dynamic>{},
          jsEval: (code) async => jsonEncode(<String, dynamic>{
                'error': '脚本未定义 buildRequest(query, opts) 函数',
              }));
      expect(r.spec, isNull);
      expect(r.error, contains('buildRequest'));
    });

    test('O4 buildJsSearchSpec：jsEval 桥不可用 → 如实报错', () async {
      final r = await buildJsSearchSpec('function(){}', 'q',
          const <String, dynamic>{},
          jsEval: null);
      expect(r.spec, isNull);
      expect(r.error, contains('QuickJS 不可用'));
    });

    test('O5 buildJsSearchSpec：脚本抛异常 / 返回非法 url → 如实标注',
        () async {
      // 脚本抛异常
      var r = await buildJsSearchSpec('js script', 'q',
          const <String, dynamic>{},
          jsEval: (code) async =>
              jsonEncode(<String, dynamic>{'error': 'ReferenceError: x'}));
      expect(r.spec, isNull);
      expect(r.error, contains('ReferenceError'));
      // 返回非 http/https
      r = await buildJsSearchSpec('js script', 'q', const <String, dynamic>{},
          jsEval: (code) async => jsonEncode(<String, dynamic>{
                'request': <String, dynamic>{
                  'url': 'file:///etc/passwd',
                },
              }));
      expect(r.spec, isNull);
      expect(r.error, contains('http/https'));
      // 返回空 url
      r = await buildJsSearchSpec('js script', 'q', const <String, dynamic>{},
          jsEval: (code) async => jsonEncode(<String, dynamic>{
                'request': <String, dynamic>{'url': ''},
              }));
      expect(r.spec, isNull);
      expect(r.error, contains('未返回 url'));
    });

    test('O6 parseJsSearchResults：合法 hits → SearchHit 列表（截断/剔空）',
        () async {
      final script = '''
{
  buildRequest: function() { return {url: 'https://x'}; },
  parseResponse: function(body) {
    return JSON.parse(body).items.map(function(x) {
      return {title: x.t, snippet: x.s, url: x.u};
    });
  }
}
''';
      final body = jsonEncode(<String, dynamic>{
        'items': [
          {'t': 'a', 's': 'sa', 'u': 'https://a'},
          {'t': '', 's': '', 'u': ''}, // 双空 → 剔除
          {'t': 'b', 's': 'sb', 'u': 'https://b'},
        ]
      });
      final r = await parseJsSearchResults(script, body, 200, 'q',
          jsEval: (code) async => jsonEncode(<String, dynamic>{
                'hits': [
                  {'title': 'a', 'snippet': 'sa', 'url': 'https://a'},
                  {'title': '', 'snippet': '', 'url': ''},
                  {'title': 'b', 'snippet': 'sb', 'url': 'https://b'},
                ],
              }),
          maxResults: 5);
      expect(r.error, isNull);
      expect(r.hits.length, 2);
      expect(r.hits[0].title, 'a');
      expect(r.hits[1].url, 'https://b');
    });

    test('O7 performSearch(js)：端到端两段式（模拟 QuickJS + 本地 HTTP）',
        () async {
      // 本地起 HTTP server 模拟搜索 API。
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final searchResp = jsonEncode(<String, dynamic>{
        'items': [
          {'t': 'agn', 's': 'best', 'u': 'https://agn'},
        ]
      });
      server.listen((req) async {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(searchResp);
        await req.response.close();
      });
      final script = '''
{
  buildRequest: function(query, opts) {
    return { url: 'http://127.0.0.1:${server.port}/s?q=' + query,
             method: 'GET' };
  },
  parseResponse: function(body) {
    return JSON.parse(body).items.map(function(x) {
      return {title: x.t, snippet: x.s, url: x.u};
    });
  }
}
''';
      // 模拟 QuickJS eval：解析 wrapper 契约结构太复杂，直接按两段式
      // 分别返回合法结果（构造阶段返回请求、解析阶段返回 hits）。
      // 判定依据：wrapper 内含 buildRequest 的声明调用（构造 wrapper），
      // parseResponse 的声明调用（解析 wrapper）。脚本本体两个函数都定义，
      // 但构造 wrapper 只调用 buildRequest、解析 wrapper 只调用 parseResponse，
      // 以「函数名后紧跟 ( 的调用点」区分（定义处是 function buildRequest(）。
      var stage = 0;
      Future<String?> jsEval(String code) async {
        final isBuild =
            code.contains('buildRequest(') && !code.contains('parseResponse(');
        stage++;
        if (isBuild) {
          return jsonEncode(<String, dynamic>{
            'request': <String, dynamic>{
              'url': 'http://127.0.0.1:${server.port}/s?q=agn',
              'method': 'GET',
            }
          });
        }
        return jsonEncode(<String, dynamic>{
          'hits': [
            {'title': 'agn', 'snippet': 'best', 'url': 'https://agn'},
          ]
        });
      }

      final outcome = await performSearch(
        query: 'agn',
        searchCfg: <String, dynamic>{
          'provider': 'js',
          'js_script': script,
        },
        jsEval: jsEval,
        maxResults: 5,
      );
      expect(outcome.ok, isTrue, reason: 'js 源端到端应成功');
      expect(outcome.hits.length, 1);
      expect(outcome.hits[0].title, 'agn');
      expect(outcome.hits[0].url, 'https://agn');
      expect(stage, greaterThanOrEqualTo(2), reason: 'buildRequest 与 parseResponse 两段都执行');
    });

    test('O8 performSearch(js)：桥不可用 → SearchOutcome.error 如实（fallback 链）',
        () async {
      final outcome = await performSearchWithFallback(
        query: 'agn',
        searchCfg: <String, dynamic>{
          'provider': 'js',
          'js_script': 'function(){}',
        },
      );
      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('QuickJS 不可用'));
    });

    test('O9 performSearch(js)：js_script_path 文件不存在 → 如实报错',
        () async {
      final outcome = await performSearch(
        query: 'agn',
        searchCfg: <String, dynamic>{
          'provider': 'js',
          'js_script_path': 'no/such/file.js',
        },
        jsEval: (code) async => '{}',
        workspaceDir: Directory.systemTemp.path,
      );
      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('不存在'));
    });

    test('O10 performSearch(js)：js_script_path 从工作区读文件 → 端到端成功',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.statusCode = 200;
        req.response.write(jsonEncode(<String, dynamic>{
          'items': [
            {'t': 'file', 's': 's', 'u': 'https://file'},
          ]
        }));
        await req.response.close();
      });
      final dir = Directory.systemTemp.createTempSync('agn-o2-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final script = '''
{
  buildRequest: function(query) {
    return { url: 'http://127.0.0.1:${server.port}/s' };
  },
  parseResponse: function(body) {
    return JSON.parse(body).items.map(function(x) {
      return {title: x.t, snippet: x.s, url: x.u};
    });
  }
}
''';
      File('${dir.path}/mysearch.js').writeAsStringSync(script);
      Future<String?> jsEval(String code) async {
        final isBuild =
            code.contains('buildRequest(') && !code.contains('parseResponse(');
        if (isBuild) {
          return jsonEncode(<String, dynamic>{
            'request': <String, dynamic>{
              'url': 'http://127.0.0.1:${server.port}/s',
            }
          });
        }
        return jsonEncode(<String, dynamic>{
          'hits': [
            {'title': 'file', 'snippet': 's', 'url': 'https://file'},
          ]
        });
      }

      final outcome = await performSearch(
        query: 'agn',
        searchCfg: <String, dynamic>{
          'provider': 'js',
          'js_script_path': 'mysearch.js',
        },
        jsEval: jsEval,
        workspaceDir: dir.path,
        maxResults: 5,
      );
      expect(outcome.ok, isTrue);
      expect(outcome.hits[0].title, 'file');
    });

    test('O11 零回归：未配置 js 源时 custom 路径行为不变（jsEval 不消费）',
        () async {
      // provider=custom + custom_endpoint 指向本地 server：HTML/JSON 抓取
      // 路径原样走通（js 源改造未影响既有 provider 分支）。
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.statusCode = 200;
        req.response.write(jsonEncode(<String, dynamic>{
          'results': [
            {'title': 'custom-hit', 'snippet': 's', 'url': 'https://custom'},
          ]
        }));
        await req.response.close();
      });
      final outcome = await performSearch(
        query: 'agn',
        searchCfg: <String, dynamic>{
          'provider': 'custom',
          'custom_endpoint': 'http://127.0.0.1:${server.port}/s',
        },
        jsEval: (code) async => null,
      );
      expect(outcome.ok, isTrue, reason: 'custom provider 原有路径应照常成功');
      expect(outcome.hits.length, 1);
      expect(outcome.hits[0].title, 'custom-hit');
    });
  });

  // ───────────── L9：图表显示工具 chart_display ─────────────
  group('L9. chart_display 图表卡片', () {
    test('L1 chartDisplay：bar 卡片带 type/title/data/total', () {
      final out = chartDisplay(
        'bar',
        '本周各日使用时长',
        <Map<String, dynamic>>[
          {'label': '周一', 'value': 3},
          {'label': '周二', 'value': 5},
        ],
      );
      expect(out, startsWith('```chart\n'));
      expect(out, endsWith('\n```'));
      final payload =
          jsonDecode(out.substring(9, out.length - 4)) as Map<String, dynamic>;
      expect(payload['type'], 'bar');
      expect(payload['title'], '本周各日使用时长');
      expect((payload['data'] as List).length, 2);
      expect(payload['total'], 2);
      expect(payload.containsKey('note'), isFalse);
      expect(payload.containsKey('invalid_points'), isFalse);
    });

    test('L2 chartDisplay：pie / line 类型直通', () {
      for (final t in <String>['pie', 'line']) {
        final out = chartDisplay(t, 't', <Map<String, dynamic>>[
          {'label': 'a', 'value': 1},
        ]);
        final payload = jsonDecode(
            out.substring(9, out.length - 4)) as Map<String, dynamic>;
        expect(payload['type'], t);
      }
    });

    test('L3 chartDisplay：未知类型按 bar 渲染并带 note 标注', () {
      final out = chartDisplay('radar', 't', <Map<String, dynamic>>[
        {'label': 'a', 'value': 1},
      ]);
      final payload =
          jsonDecode(out.substring(9, out.length - 4)) as Map<String, dynamic>;
      expect(payload['type'], 'bar');
      expect(payload['note'], contains('radar'));
    });

    test('L4 chartDisplay：非数字 value 拒绝并列入 invalid_points', () {
      final out = chartDisplay('bar', 't', <Map<String, dynamic>>[
        {'label': 'a', 'value': 1},
        {'label': 'b', 'value': 'not-a-number'},
        {'label': '', 'value': 2},
      ]);
      final payload =
          jsonDecode(out.substring(9, out.length - 4)) as Map<String, dynamic>;
      expect((payload['data'] as List).length, 1);
      expect(payload['total'], 1);
      final invalid = (payload['invalid_points'] as List).cast<String>();
      expect(invalid.length, 2);
      expect(invalid.any((s) => s.contains('非数字')), isTrue);
      expect(invalid.any((s) => s.contains('label')), isTrue);
    });

    test('L5 chartDisplay：空数据不伪造（data 空列表，无 total）', () {
      final out = chartDisplay('bar', '空', const <Map<String, dynamic>>[]);
      final payload =
          jsonDecode(out.substring(9, out.length - 4)) as Map<String, dynamic>;
      expect((payload['data'] as List), isEmpty);
      expect(payload.containsKey('total'), isFalse);
    });

    test('L6 工具声明与必填参数表：chart_display 已注册且一致', () {
      final schemas = advancedToolSchemas();
      final found = schemas.firstWhere(
        (s) => s['function']['name'] == 'chart_display',
        orElse: () => fail('chart_display 未在 advancedToolSchemas 注册'),
      );
      // v3 报告 §二-5（第五十八批）：data / series 二选一，data 移出
      // required（校验下沉到 chartDisplayFromArgs）。
      expect(found['function']['parameters']['required'],
          <String>['type']);
    });

    test('L7 runAdvancedTool：chart_display 走 chartDisplay 纯函数', () {
      final out = runAdvancedTool(
        'chart_display',
        <String, dynamic>{
          'type': 'bar',
          'title': '测试',
          'data': <Map<String, dynamic>>[
            {'label': 'a', 'value': 1},
          ],
        },
        deepSearch: (query, rounds) => const <Map<String, dynamic>>[],
        mergeRounds: (rounds, maxResults) => const <Map<String, dynamic>>[],
        formatCites: (hits) => '',
        chart: (type, data) => 'md-chart',
        askUser: (question, options) => 'ask',
        share: (cfg) => const <String, dynamic>{},
        chunk: (text, chunkChars, overlap) => const <Map<String, dynamic>>[],
        memoryCandidates: (conversation, maxCandidates) => const <String>[],
        consolidate: (items) => const <String, dynamic>{},
      );
      expect(out, startsWith('```chart'));
      final payload = jsonDecode(out.substring(9, out.length - 4));
      expect(payload['type'], 'bar');
    });
  });
}
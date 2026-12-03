// v3 报告 §二-7（第五十六批）：六家新增搜索 provider 回归。
// Bocha/Metaso/Serper/Ollama/Tinyfish/RikkaHubSearch——resolve 别名 /
// 请求规格（端点/方法/头）/ 响应解析（真实响应形态样例）全链路验证。
library;
import 'dart:convert';
import 'package:agn_server/search_providers.dart';
import 'package:test/test.dart';

void main() {
  test('S1 resolve：六家别名全部解析正确', () {
    expect(resolveSearchProvider('bocha'), SearchProvider.bocha);
    expect(resolveSearchProvider('Bocha'), SearchProvider.bocha);
    expect(resolveSearchProvider('metaso'), SearchProvider.metaso);
    expect(resolveSearchProvider('serper'), SearchProvider.serper);
    expect(resolveSearchProvider('ollama'), SearchProvider.ollama);
    expect(resolveSearchProvider('tinyfish'), SearchProvider.tinyfish);
    expect(resolveSearchProvider('rikkahub'), SearchProvider.rikkahub);
    expect(resolveSearchProvider('rikka'), SearchProvider.rikkahub);
    expect(resolveSearchProvider('rikka-search'), SearchProvider.rikkahub);
    // 未识别仍默认 bingRss（v5 P1-11 后语义零回归）
    expect(resolveSearchProvider('unknown-xx'), SearchProvider.bingRss);
  });

  test('S2 名称映射：六家 name 输出正确', () {
    expect(searchProviderName(SearchProvider.bocha), 'bocha');
    expect(searchProviderName(SearchProvider.metaso), 'metaso');
    expect(searchProviderName(SearchProvider.serper), 'serper');
    expect(searchProviderName(SearchProvider.ollama), 'ollama');
    expect(searchProviderName(SearchProvider.tinyfish), 'tinyfish');
    expect(searchProviderName(SearchProvider.rikkahub), 'rikkahub');
  });

  test('S3 六家均为 API 型（isApiSearchProvider=true）', () {
    for (final p in [
      SearchProvider.bocha,
      SearchProvider.metaso,
      SearchProvider.serper,
      SearchProvider.ollama,
      SearchProvider.tinyfish,
      SearchProvider.rikkahub,
    ]) {
      expect(isApiSearchProvider(p), isTrue, reason: searchProviderName(p));
    }
  });

  test('S4 请求规格：六家端点/方法/认证头', () {
    final cfg = <String, dynamic>{'api_key': 'sk-test'};
    final bocha = buildApiSearchSpec(SearchProvider.bocha, 'q', cfg)!;
    expect(bocha.uri.toString(), 'https://api.bochaai.com/v1/web-search');
    expect(bocha.method, 'POST');
    expect(bocha.headers['Authorization'], 'Bearer sk-test');
    expect(jsonDecode(bocha.body!)['query'], 'q');
    expect(jsonDecode(bocha.body!)['count'], 5);

    final metaso = buildApiSearchSpec(SearchProvider.metaso, 'q', cfg)!;
    expect(metaso.uri.toString(), 'https://metaso.cn/api/v1/search');
    expect(jsonDecode(metaso.body!)['scope'], 'webpage');
    expect(jsonDecode(metaso.body!)['includeSummary'], false);

    final serper = buildApiSearchSpec(SearchProvider.serper, 'q', cfg)!;
    expect(serper.uri.toString(), 'https://google.serper.dev/search');
    expect(serper.headers['X-API-KEY'], 'sk-test');

    final ollama = buildApiSearchSpec(SearchProvider.ollama, 'q', cfg)!;
    expect(ollama.uri.toString(), 'https://ollama.com/api/web_search');
    expect(jsonDecode(ollama.body!)['max_results'], 5);

    final tiny = buildApiSearchSpec(SearchProvider.tinyfish, 'q', cfg)!;
    expect(tiny.method, 'GET');
    expect(tiny.uri.host, 'api.search.tinyfish.ai');
    expect(tiny.uri.queryParameters['query'], 'q');
    expect(tiny.headers['X-API-Key'], 'sk-test');

    final rikka = buildApiSearchSpec(SearchProvider.rikkahub, 'q', cfg)!;
    expect(rikka.uri.toString(), 'https://api.rikka-ai.com/v1/search');
    expect(jsonDecode(rikka.body!)['outputType'], 'sourcedAnswer');
  });

  test('S5 Bocha 响应解析：data.webPages.value 路径', () {
    const body = '{"code":200,"data":{"webPages":{"value":['
        '{"name":"Result A","url":"https://a.com","summary":"Sum A"},'
        '{"name":"Result B","url":"https://b.com","snippet":"Snp B"}]}}}';
    final hits = parseSearchResults(SearchProvider.bocha, body);
    expect(hits, hasLength(2));
    expect(hits[0].title, 'Result A');
    expect(hits[0].url, 'https://a.com');
    expect(hits[0].snippet, 'Sum A');
    expect(hits[1].snippet, 'Snp B'); // summary 缺失时回落 snippet
  });

  test('S6 Metaso/Serper/Ollama/Tinyfish 响应解析', () {
    const metasoBody = '{"webpages":['
        '{"title":"T1","link":"https://1.com","snippet":"S1"}]}';
    expect(parseSearchResults(SearchProvider.metaso, metasoBody).first.title, 'T1');

    const serperBody = '{"organic":['
        '{"title":"Google R","link":"https://g.com","snippet":"GR"}]}';
    expect(parseSearchResults(SearchProvider.serper, serperBody).first.url, 'https://g.com');

    const ollamaBody = '{"results":['
        '{"title":"O R","url":"https://o.com","content":"OC"}]}';
    expect(parseSearchResults(SearchProvider.ollama, ollamaBody).first.snippet, 'OC');

    const tinyBody = '{"results":['
        '{"title":"TF R","url":"https://tf.com","snippet":"TFS"}]}';
    expect(parseSearchResults(SearchProvider.tinyfish, tinyBody).first.title, 'TF R');
  });

  test('S7 RikkaHub 响应解析：answer 综述 + sources 列表', () {
    const body = '{"answer":"这是综述","sources":['
        '{"name":"S1","url":"https://s1.com","snippet":"SS1"},' // ,
        '{"name":"S2","url":"https://s2.com","snippet":"SS2"}]}';
    final hits = parseSearchResults(SearchProvider.rikkahub, body, maxResults: 5);
    expect(hits, hasLength(3)); // 综述 + 2 sources
    expect(hits[0].title, 'RikkaHub 综述');
    expect(hits[0].snippet, '这是综述');
    expect(hits[1].title, 'S1');
    expect(hits[2].url, 'https://s2.com');
  });

  test('S8 畸形输入如实空（六家全部不抛不伪造）', () {
    for (final p in [
      SearchProvider.bocha,
      SearchProvider.metaso,
      SearchProvider.serper,
      SearchProvider.ollama,
      SearchProvider.tinyfish,
      SearchProvider.rikkahub,
    ]) {
      expect(parseSearchResults(p, ''), isEmpty);
      expect(parseSearchResults(p, 'not-json'), isEmpty);
      expect(parseSearchResults(p, '{}'), isEmpty);
    }
  });
}

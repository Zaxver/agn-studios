// v5 审计批：P1-11（默认搜索源 ddg→bingRss）+ P1-12（custom 源 Key
// 位置双字段）。
//
// P1-11：resolveSearchProvider 的 default 分支从 ddg（HTML 抓取型，
// 反爬环境下首个请求就易失败）切换为 bingRss（Bing RSS 免费源，免 Key
// 即可用，对标 LineCode 默认 bing_rss_free）。显式 'ddg'/'duckduckgo'
// 走具名 case，不受影响。
//
// P1-12：custom 源此前在 buildApiSearchSpec 返回 null、一律走 HTML
// 抓取——配置了 API Key 也不生效。现读取 search 配置段的双字段
// api_key_header / api_key_param（键名对齐 LineCode），认证启用时按
// API 型请求：URL 支持 {q} 占位符替换 / q 追加 / 认证 Query 参数，
// headers 携带认证头。未配置认证时维持 null（HTML 抓取）历史行为。
import 'package:agn_server/search_providers.dart';
import 'package:test/test.dart';

void main() {
  group('P1-11 默认搜索源', () {
    test('未配置 / 未知 / 空 / 非字符串一律回落 bingRss', () {
      expect(resolveSearchProvider(null), SearchProvider.bingRss);
      expect(resolveSearchProvider(''), SearchProvider.bingRss);
      expect(resolveSearchProvider('unknown-xx'), SearchProvider.bingRss);
      expect(resolveSearchProvider(123), SearchProvider.bingRss);
    });
    test('显式 ddg / duckduckgo 走具名 case 不受默认切换影响', () {
      expect(resolveSearchProvider('ddg'), SearchProvider.ddg);
      expect(resolveSearchProvider('duckduckgo'), SearchProvider.ddg);
      expect(resolveSearchProvider('  DDG  '), SearchProvider.ddg);
    });
    test('bingRss 别名（bing-rss / bingrss）齐全', () {
      expect(resolveSearchProvider('bing_rss'), SearchProvider.bingRss);
      expect(resolveSearchProvider('bing-rss'), SearchProvider.bingRss);
      expect(resolveSearchProvider('bingrss'), SearchProvider.bingRss);
    });
  });

  group('P1-12 resolveCustomAuth', () {
    test('空配置 → 未启用', () {
      final auth = resolveCustomAuth(const <String, dynamic>{});
      expect(auth.isEnabled, isFalse);
      expect(auth.hasHeader, isFalse);
      expect(auth.hasParam, isFalse);
    });
    test('header 双字段（api_key_header + api_key）→ 认证头启用', () {
      final auth = resolveCustomAuth(const <String, dynamic>{
        'api_key_header': 'X-Api-Key',
        'api_key': 'sk-test',
      });
      expect(auth.hasHeader, isTrue);
      expect(auth.hasParam, isFalse);
      expect(auth.isEnabled, isTrue);
    });
    test('param 双字段（api_key_param + api_key）→ Query 参数启用', () {
      final auth = resolveCustomAuth(const <String, dynamic>{
        'api_key_param': 'apikey',
        'api_key': 'sk-test',
      });
      expect(auth.hasHeader, isFalse);
      expect(auth.hasParam, isTrue);
      expect(auth.isEnabled, isTrue);
    });
    test('字段名与 Key 空白被 trim，全空白视为未配置', () {
      final auth = resolveCustomAuth(const <String, dynamic>{
        'api_key_header': '  X-Api-Key  ',
        'api_key': '  sk-test  ',
      });
      expect(auth.headerName, 'X-Api-Key');
      expect(auth.apiKey, 'sk-test');
      expect(auth.hasHeader, isTrue);
      final blank = resolveCustomAuth(const <String, dynamic>{
        'api_key_header': '   ',
        'api_key': '   ',
      });
      expect(blank.isEnabled, isFalse);
    });
    test('只有 header 名没有 api_key → 未启用（Key 是启用前提）', () {
      final auth = resolveCustomAuth(const <String, dynamic>{
        'api_key_header': 'X-Api-Key',
      });
      expect(auth.hasHeader, isFalse);
      expect(auth.isEnabled, isFalse);
    });
  });

  group('P1-12 custom 源 buildApiSearchSpec', () {
    test('未配置认证 → null（HTML 抓取历史行为零回归）', () {
      final spec = buildApiSearchSpec(SearchProvider.custom, 'q',
          const <String, dynamic>{'custom_endpoint': 'https://e.test/s'});
      expect(spec, isNull);
    });
    test('认证头模式：endpoint 带 {q} 占位符被替换 + headers 带认证头', () {
      final spec = buildApiSearchSpec(
          SearchProvider.custom,
          'hello world',
          const <String, dynamic>{
            'custom_endpoint': 'https://e.test/s?q={q}',
            'api_key_header': 'X-Api-Key',
            'api_key': 'sk-test',
          })!;
      expect(spec.method, 'GET');
      expect(spec.uri.toString(), 'https://e.test/s?q=hello+world');
      expect(spec.headers['X-Api-Key'], 'sk-test');
    });
    test('认证头模式：endpoint 无占位符 → q 追加到 Query', () {
      final spec = buildApiSearchSpec(SearchProvider.custom, 'cat',
          const <String, dynamic>{
            'custom_endpoint': 'https://e.test/s',
            'api_key_header': 'Authorization',
            'api_key': 'Bearer x',
          })!;
      expect(spec.uri.toString(), 'https://e.test/s?q=cat');
      expect(spec.headers['Authorization'], 'Bearer x');
    });
    test('Query 参数模式：api_key_param 作为 Query 键追加', () {
      final spec = buildApiSearchSpec(
          SearchProvider.custom,
          'dog',
          const <String, dynamic>{
            'custom_endpoint': 'https://e.test/s?q={q}',
            'api_key_param': 'apikey',
            'api_key': 'sk-test',
          })!;
      expect(spec.uri.toString(),
          'https://e.test/s?q=dog&apikey=sk-test');
      expect(spec.headers.containsKey('X-Api-Key'), isFalse);
    });
    test('header 与 param 独立叠加（都配置时两个通道同时生效）', () {
      final spec = buildApiSearchSpec(SearchProvider.custom, 'q',
          const <String, dynamic>{
            'custom_endpoint': 'https://e.test/s',
            'api_key_header': 'X-Api-Key',
            'api_key_param': 'apikey',
            'api_key': 'sk-test',
          })!;
      expect(spec.headers['X-Api-Key'], 'sk-test');
      expect(spec.uri.toString(), 'https://e.test/s?q=q&apikey=sk-test');
    });
    test('endpoint 首尾空白被 trim，{q} 与 Query 认证可组合', () {
      final spec = buildApiSearchSpec(SearchProvider.custom, 'q',
          const <String, dynamic>{
            'custom_endpoint': '  https://e.test/s?x=1&q={q}  ',
            'api_key_param': 'apikey',
            'api_key': 'sk test',
          })!;
      expect(spec.uri.toString(),
          'https://e.test/s?x=1&q=q&apikey=sk+test');
    });
  });
}

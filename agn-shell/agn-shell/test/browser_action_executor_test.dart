// v1.4.33 · P0-5：浏览器 Agent 动作执行器回归（全离线，注入 fake API / WebView）。
//
// 验证报告点名的断点：页面动作真的先调用 /api/browser/* 校验，校验通过才
// 执行 WebView；抽取结果真的过 /api/browser/metadata；截图如实标注不可用。
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/browser_action_executor.dart';

class _FakeWebView implements BrowserWebViewOps {
  final List<String> loaded = <String>[];
  final List<String> jsReturning = <String>[];
  final List<String> js = <String>[];
  Object? result = 'clicked';
  Object? html = '<html><head><title>TITLE_X</title></head>'
      '<body>hello</body></html>';
  bool throwOnLoad = false;
  bool throwOnJs = false;

  @override
  Future<void> loadUrl(String url) async {
    if (throwOnLoad) throw StateError('webview load failed');
    loaded.add(url);
  }

  @override
  Future<Object?> runJsReturning(String source) async {
    if (throwOnJs) throw StateError('js failed');
    jsReturning.add(source);
    return source.contains('outerHTML') ? html : result;
  }

  @override
  Future<void> runJs(String source) async {
    if (throwOnJs) throw StateError('js failed');
    js.add(source);
  }
}

class _FakeApi {
  final List<String> paths = <String>[];
  final List<Map<String, dynamic>> bodies = <Map<String, dynamic>>[];
  Map<String, dynamic> urlReply = <String, dynamic>{
    'ok': true,
    'url': 'https://example.com/',
    'host': 'example.com',
  };
  Map<String, dynamic> actionReply = <String, dynamic>{
    'ok': true,
    'type': 'click',
    'target': 'x',
    'executed': false,
  };
  Map<String, dynamic> metaReply = <String, dynamic>{
    'ok': true,
    'title': 'TITLE_X',
    'description': 'DESC_X',
    'links': <String>['https://a.example', 'https://b.example'],
    'link_count': 2,
  };
  bool fail = false;

  Future<Map<String, dynamic>> post(
      String path, Map<String, dynamic> body) async {
    paths.add(path);
    bodies.add(body);
    if (fail) throw StateError('network down');
    if (path == '/api/browser/url') {
      return Map<String, dynamic>.from(urlReply);
    }
    if (path == '/api/browser/metadata') {
      return Map<String, dynamic>.from(metaReply);
    }
    return Map<String, dynamic>.from(actionReply);
  }
}

void main() {
  late _FakeApi api;
  late _FakeWebView web;
  late BrowserActionExecutor ex;

  setUp(() {
    api = _FakeApi();
    web = _FakeWebView();
    ex = BrowserActionExecutor(apiPost: api.post, webView: web);
  });

  group('N. 导航', () {
    test('N1 先过 /api/browser/url，再用规范化 URL 真 loadRequest', () async {
      final r = await ex.execute('browser_navigate',
          <String, dynamic>{'url': 'https://example.com/#frag'});
      expect(r['success'], true);
      expect(ex.apiCalls, <String>['/api/browser/url']);
      expect(api.bodies.single['url'], 'https://example.com/#frag');
      expect(web.loaded, <String>['https://example.com/']);
    });

    test('N2 URL 校验失败 → 不打开页面，如实返回', () async {
      api.urlReply = <String, dynamic>{'ok': false, 'error': 'userinfo in url rejected'};
      final r = await ex.execute('browser_navigate',
          <String, dynamic>{'url': 'https://u:p@example.com'});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('userinfo'));
      expect(web.loaded, isEmpty);
    });
  });

  group('C. 点击', () {
    test('C1 先过 /api/browser/action，再真执行点击 JS', () async {
      final r = await ex.execute('browser_click',
          <String, dynamic>{'selector': '#submit'});
      expect(r['success'], true);
      expect(ex.apiCalls, <String>['/api/browser/action']);
      expect(api.bodies.single['type'], 'click');
      expect(api.bodies.single['target'], '#submit');
      expect(web.jsReturning.single, contains('document.querySelector'));
    });

    test('C2 元素未找到 → 如实失败，不冒充已点击', () async {
      web.result = 'not_found';
      final r = await ex.execute('browser_click',
          <String, dynamic>{'selector': '.missing'});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('未找到'));
    });

    test('C3 选择器经 jsonEncode 转义，不破坏 JS 字面量', () async {
      await ex.execute('browser_click',
          <String, dynamic>{'selector': 'a[href="x"]'});
      expect(web.jsReturning.single, contains('"a[href=\\"x\\"]"'));
    });

    test('C4 动作校验失败 → 不执行 JS', () async {
      api.actionReply = <String, dynamic>{'ok': false, 'error': 'target required'};
      final r = await ex.execute('browser_click',
          <String, dynamic>{'selector': ''});
      expect(r['success'], false);
      expect(web.jsReturning, isEmpty);
    });
  });

  group('S. 滚动', () {
    test('S1 down 默认 600px / up 取负 / 自定义 amount', () async {
      expect((await ex.execute('browser_scroll',
          <String, dynamic>{'direction': 'down'}))
          ['success'], true);
      expect(web.js.single, 'window.scrollBy(0, 600)');
      await ex.execute('browser_scroll',
          <String, dynamic>{'direction': 'up', 'amount': 300});
      expect(web.js.last, 'window.scrollBy(0, -300)');
      expect(api.bodies.length, 2);
      expect(api.bodies.every((b) => b['type'] == 'scroll'), isTrue);
    });
  });

  group('E. 抽取 + 元数据', () {
    test('E1 text 抽取真调用 action 与 metadata 两个端点', () async {
      web.result = 'BODY_TEXT_X';
      final r = await ex.execute('browser_extract',
          <String, dynamic>{'kind': 'text'});
      expect(r['success'], true);
      expect(ex.apiCalls,
          <String>['/api/browser/action', '/api/browser/metadata']);
      expect(api.bodies.last['html'].toString(), contains('<title>TITLE_X'));
      final out = r['output'].toString();
      expect(out, contains('WebView 真渲染结果'));
      expect(out, contains('TITLE_X'));
      expect(out, contains('DESC_X'));
      expect(out, contains('链接数: 2'));
      expect(out, contains('BODY_TEXT_X'));
    });

    test('E2 title / links 分别使用对应 JS', () async {
      await ex.execute('browser_extract',
          <String, dynamic>{'kind': 'title'});
      expect(web.jsReturning.first, 'document.title');
      web.jsReturning.clear();
      await ex.execute('browser_extract',
          <String, dynamic>{'kind': 'links'});
      expect(web.jsReturning.first, contains('querySelectorAll("a")'));
    });
  });

  group('X. 边界与如实降级', () {
    test('X1 未注入截图能力时如实失败，不伪造', () async {
      final r = await ex.execute('browser_screenshot', <String, dynamic>{});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('未接入截图通道'));
      expect(ex.apiCalls, isEmpty);
      expect(web.loaded, isEmpty);
    });

    test('X2 未知工具不执行任何动作', () async {
      final r = await ex.execute('browser_unknown', <String, dynamic>{});
      expect(r['success'], false);
      expect(ex.apiCalls, isEmpty);
      expect(web.js, isEmpty);
    });

    test('X3 服务端异常 → 如实失败，不吞成成功', () async {
      api.fail = true;
      final r = await ex.execute('browser_navigate',
          <String, dynamic>{'url': 'https://example.com'});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('异常'));
      expect(web.loaded, isEmpty);
    });

    test('X4 WebView 异常 → 如实失败', () async {
      web.throwOnLoad = true;
      final r = await ex.execute('browser_navigate',
          <String, dynamic>{'url': 'https://example.com'});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('异常'));
    });

    test('X5 四类页面动作全部经过 /api/browser/*（报告断点回归）', () async {
      await ex.execute('browser_navigate',
          <String, dynamic>{'url': 'https://example.com'});
      await ex.execute('browser_click',
          <String, dynamic>{'selector': '#a'});
      await ex.execute('browser_scroll',
          <String, dynamic>{'direction': 'down'});
      await ex.execute('browser_extract',
          <String, dynamic>{'kind': 'text'});
      expect(api.paths.every((p) => p.startsWith('/api/browser/')), isTrue);
      expect(api.paths.length, 5,
          reason: 'url 1 + action 3 + metadata 1');
      expect(api.paths, contains('/api/browser/url'));
      expect(api.paths, contains('/api/browser/action'));
      expect(api.paths, contains('/api/browser/metadata'));
    });
  });
}

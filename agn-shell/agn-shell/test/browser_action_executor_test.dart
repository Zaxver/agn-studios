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
  group('B10. 深度工具（v1.4.34 审计 B10）', () {
    test('B10-1 evaluate：先过 action 校验再执行任意 JS', () async {
      web.result = '42';
      final r = await ex.execute('browser_evaluate',
          <String, dynamic>{'js': '1 + 41'});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'evaluate');
      expect(api.bodies.single['target'], '1 + 41');
      expect(web.jsReturning.single, '1 + 41');
      expect(r['output'].toString(), contains('42'));
    });
    test('B10-2 evaluate：空 js 如实拒绝', () async {
      final r = await ex.execute('browser_evaluate',
          <String, dynamic>{'js': '  '});
      expect(r['success'], false);
      expect(web.jsReturning, isEmpty);
    });
    test('B10-3 type：填文本 + input/change 事件 + 原生 setter', () async {
      web.result = 'typed:你好';
      final r = await ex.execute('browser_type',
          <String, dynamic>{'selector': '#q', 'text': '你好'});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'type');
      expect(web.jsReturning.single, contains('HTMLInputElement.prototype'));
      expect(web.jsReturning.single, contains('new Event("input"'));
      expect(web.jsReturning.single, contains('new Event("change"'));
    });
    test('B10-4 type：clear=false 追加模式（el.value + 文本）', () async {
      web.result = 'typed:ab';
      final r = await ex.execute('browser_type',
          <String, dynamic>{'selector': '#q', 'text': 'b', 'clear': false});
      expect(r['success'], true);
      expect(web.jsReturning.single, contains('el.value + "b"'));
    });
    test('B10-5 type：元素未找到 → 如实失败', () async {
      web.result = 'not_found';
      final r = await ex.execute('browser_type',
          <String, dynamic>{'selector': '.missing', 'text': 'x'});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('未找到'));
    });
    test('B10-6 hover：三事件序列', () async {
      web.result = 'hovered';
      final r = await ex.execute('browser_hover',
          <String, dynamic>{'selector': '.menu'});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'hover');
      expect(web.jsReturning.single, contains('mouseover'));
      expect(web.jsReturning.single, contains('mouseenter'));
      expect(web.jsReturning.single, contains('mousemove'));
    });
    test('B10-7 drag：pointer 序列 + 双选择器', () async {
      web.result = 'dragged';
      final r = await ex.execute('browser_drag',
          <String, dynamic>{
            'from_selector': '.src',
            'to_selector': '.dst',
          });
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'drag');
      expect(web.jsReturning.single, contains('pointerdown'));
      expect(web.jsReturning.single, contains('pointermove'));
      expect(web.jsReturning.single, contains('pointerup'));
    });
    test('B10-8 drag：起点未找到 → 如实失败', () async {
      web.result = 'from_not_found';
      final r = await ex.execute('browser_drag',
          <String, dynamic>{
            'from_selector': '.nope',
            'to_selector': '.dst',
          });
      expect(r['success'], false);
      expect(r['output'].toString(), contains('起点'));
    });
    test('B10-9 console：注入拦截器 + 读取', () async {
      web.result = '["log|hello"]';
      final r = await ex.execute('browser_console',
          <String, dynamic>{'clear': true});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'console');
      // 两次 runJsReturning：注入 + 读取
      expect(web.jsReturning.length, 2);
      expect(web.jsReturning.first, contains('__agnConsoleHooked'));
      expect(web.jsReturning.last, contains('splice(0)'));
      expect(r['output'].toString(), contains('log|hello'));
    });
    test('B10-10 network：fetch/XHR 双拦截器', () async {
      web.result = '["fetch|/api/x|200"]';
      final r = await ex.execute('browser_network',
          <String, dynamic>{'clear': true});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'network');
      expect(web.jsReturning.first, contains('window.fetch'));
      expect(web.jsReturning.first, contains('XMLHttpRequest.prototype.open'));
      expect(r['output'].toString(), contains('fetch|/api/x|200'));
    });
    test('B10-11 dialog：策略写入 + 非法策略拒绝', () async {
      web.result = 'accept';
      final r = await ex.execute('browser_dialog',
          <String, dynamic>{'strategy': 'accept', 'prompt_text': 'ok'});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'dialog');
      expect(api.bodies.single['target'], 'accept');
      expect(web.jsReturning.single, contains('__agnDialogStrategy'));
      // 非法策略
      final r2 = await ex.execute('browser_dialog',
          <String, dynamic>{'strategy': 'maybe'});
      expect(r2['success'], false);
      expect(r2['output'].toString(), contains('none / accept / dismiss'));
    });
    test('B10-12 七工具全部先过 /api/browser/action 校验（不绕过）', () async {
      await ex.execute('browser_evaluate', <String, dynamic>{'js': '1'});
      await ex.execute('browser_type',
          <String, dynamic>{'selector': '#a', 'text': 'x'});
      await ex.execute('browser_hover', <String, dynamic>{'selector': '#b'});
      await ex.execute('browser_drag',
          <String, dynamic>{'from_selector': '#a', 'to_selector': '#b'});
      await ex.execute('browser_console', <String, dynamic>{});
      await ex.execute('browser_network', <String, dynamic>{});
      await ex.execute('browser_dialog', <String, dynamic>{'strategy': 'none'});
      expect(api.paths.length, 7);
      expect(api.paths.every((p) => p == '/api/browser/action'), isTrue);
    });
  });
}

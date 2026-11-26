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

  group('B66. 补 8 工具（v3 审计报告不完整#2 第六十六批）', () {
    test('B66-1 fill_form：JSON 数组注入 + input/change 事件', () async {
      web.result = '["#user|alice","#pass|"]';
      final r = await ex.execute('browser_fill_form', <String, dynamic>{
        'fields': '[{"selector":"#user","value":"alice"},{"selector":"#pass"}]',
      });
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'fill_form');
      expect(web.jsReturning.single, contains('HTMLInputElement.prototype'));
      expect(web.jsReturning.single, contains('new Event("input"'));
      expect(web.jsReturning.single, contains('new Event("change"'));
      expect(r['output'].toString(), contains('#user|alice'));
    });
    test('B66-2 fill_form：非法 JSON / 非数组 / 缺 selector 如实拒绝', () async {
      expect(
          (await ex.execute('browser_fill_form',
              <String, dynamic>{'fields': 'not json'}))['success'],
          false);
      expect(
          (await ex.execute('browser_fill_form',
              <String, dynamic>{'fields': '{"a":1}'}))['success'],
          false);
      expect(
          (await ex.execute('browser_fill_form',
              <String, dynamic>{'fields': '[{"value":"x"}]'}))['success'],
          false);
      expect(
          (await ex.execute('browser_fill_form',
              <String, dynamic>{'fields': '  '}))['success'],
          false);
      expect(web.jsReturning, isEmpty, reason: '校验失败绝不执行 JS');
    });
    test('B66-3 select_option：value setter + change 事件', () async {
      web.result = 'selected:cn';
      final r = await ex.execute('browser_select_option', <String, dynamic>{
        'selector': '#lang',
        'value': 'cn',
      });
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'select_option');
      expect(web.jsReturning.single, contains('HTMLSelectElement'));
      expect(web.jsReturning.single, contains('new Event("change"'));
      expect(r['output'].toString(), contains('selected:cn'));
    });
    test('B66-4 select_option：元素/选项未找到 → 如实失败', () async {
      web.result = 'option_not_found';
      final r = await ex.execute('browser_select_option', <String, dynamic>{
        'selector': '#lang',
        'value': 'xx',
      });
      expect(r['success'], false);
      expect(r['output'].toString(), contains('未找到'));
    });
    test('B66-5 file_upload：WebView 限制 → needs_manual，不伪造成功', () async {
      web.result = 'file_input_ready';
      final r = await ex.execute('browser_file_upload', <String, dynamic>{
        'selector': 'input[type=file]',
        'file_path': '/sdcard/a.png',
      });
      expect(r['success'], false);
      expect(r['output'].toString(), contains('needs_manual'));
      expect(api.bodies.single['type'], 'file_upload');
      expect(web.jsReturning.single, contains('type.toLowerCase()'));
    });
    test('B66-6 file_upload：非 file 控件 / 未找到 → 如实失败', () async {
      web.result = 'not_file_input';
      expect(
          (await ex.execute('browser_file_upload',
              <String, dynamic>{'selector': '#x'}))['output'],
          contains('不是 input[type=file]'));
      web.result = 'not_found';
      expect(
          (await ex.execute('browser_file_upload',
              <String, dynamic>{'selector': '#x'}))['output'],
          contains('未找到'));
    });
    test('B66-7 run_code：IIFE 包装执行语句块', () async {
      web.result = '7';
      final r = await ex.execute('browser_run_code',
          <String, dynamic>{'code': 'let a = 3; a + 4'});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'run_code');
      expect(web.jsReturning.single, contains('(() => { let a = 3; a + 4 })()'));
      expect(r['output'].toString(), contains('[run_code] 7'));
    });
    test('B66-8 run_code：空 code 如实拒绝', () async {
      expect(
          (await ex.execute('browser_run_code', <String, dynamic>{'code': ''}))
              ['success'],
          false);
      expect(web.jsReturning, isEmpty);
    });
    test('B66-9 wait_for：条件满足即返回', () async {
      web.result = 'true';
      final r = await ex.execute('browser_wait_for',
          <String, dynamic>{'condition': 'document.ready'});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'wait_for');
      expect(api.bodies.single['target'], 'document.ready');
      expect(web.jsReturning.single, contains('!!(document.ready)'));
      expect(r['output'].toString(), contains('条件满足'));
    });
    test('B66-10 wait_for：超时如实失败 + clampWaitTimeout 上下限', () async {
      // 纯函数直测归一化：缺省 10、下限 1、上限 60、非数字回缺省。
      expect(BrowserActionExecutor.clampWaitTimeout(null), 10);
      expect(BrowserActionExecutor.clampWaitTimeout(0), 1);
      expect(BrowserActionExecutor.clampWaitTimeout(100), 60);
      expect(BrowserActionExecutor.clampWaitTimeout('8'), 10);
      // 条件永假 + timeout=1 → 真轮询 1s 后如实超时。
      web.result = 'false';
      final r = await ex.execute('browser_wait_for',
          <String, dynamic>{'condition': 'false', 'timeout': 1});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('超时 1s'));
      expect(
          (await ex.execute('browser_wait_for', <String, dynamic>{'condition': ''}))
              ['success'],
          false);
    });
    test('B66-11 resize：写目标尺寸并回读 inner/screen', () async {
      web.result = '{"viewport":{"w":1280,"h":800}}';
      final r = await ex.execute('browser_resize',
          <String, dynamic>{'width': 1280, 'height': 800});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'resize');
      expect(web.jsReturning.single, contains('__agnViewport'));
      expect(web.jsReturning.single, contains('w: 1280'));
      expect(r['output'].toString(), contains('1280×800'));
    });
    test('B66-12 resize：非数字 w/h 如实拒绝', () async {
      expect(
          (await ex.execute('browser_resize',
              <String, dynamic>{'width': 'wide'}))['success'],
          false);
      expect(web.jsReturning, isEmpty);
    });
    test('B66-13 network_requests：performance API 读取', () async {
      web.result = '[{"url":"/a.js","type":"script","bytes":100,"duration":5}]';
      final r = await ex.execute('browser_network_requests', <String, dynamic>{});
      expect(r['success'], true);
      expect(api.bodies.single['type'], 'network_requests');
      expect(web.jsReturning.single, contains('getEntriesByType("resource")'));
      expect(web.jsReturning.single, contains('transferSize'));
      expect(r['output'].toString(), contains('/a.js'));
    });
    test('B66-14 network_requests：API 不可用如实失败', () async {
      web.result = 'unavailable';
      expect(
          (await ex.execute('browser_network_requests', <String, dynamic>{}))
              ['success'],
          false);
    });
    test('B66-15 tabs：list → new（URL 过校验）→ switch → close 闭环', () async {
      // 初始 1 个 about:blank
      var r = await ex.execute('browser_tabs', <String, dynamic>{});
      expect(r['success'], true);
      expect(r['output'].toString(), contains('[tabs] 1 个标签'));
      // new：先过 /api/browser/url
      r = await ex.execute('browser_tabs',
          <String, dynamic>{'action': 'new', 'url': 'https://example.com'});
      expect(r['success'], true);
      expect(web.loaded.last, 'https://example.com/');
      expect(api.paths, contains('/api/browser/url'));
      // list：2 个标签，[1] 为当前
      r = await ex.execute('browser_tabs', <String, dynamic>{});
      expect(r['output'].toString(), contains('[tabs] 2 个标签'));
      expect(r['output'].toString(), contains('* [1]'));
      // switch 回 [0]
      r = await ex.execute('browser_tabs',
          <String, dynamic>{'action': 'switch', 'tab_index': 0});
      expect(r['success'], true);
      expect(web.loaded.last, 'about:blank');
      // close 当前 [0]
      r = await ex.execute('browser_tabs', <String, dynamic>{'action': 'close'});
      expect(r['success'], true);
      expect(r['output'].toString(), contains('已关闭标签 [0]'));
      // 保底：最后一个标签不可关
      r = await ex.execute('browser_tabs', <String, dynamic>{'action': 'close'});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('保底'));
    });
    test('B66-16 tabs：非法 action / 无效 tab_index / new 缺 url 如实失败', () async {
      expect(
          (await ex.execute('browser_tabs',
              <String, dynamic>{'action': 'jump'}))['success'],
          false);
      expect(
          (await ex.execute('browser_tabs',
              <String, dynamic>{'action': 'switch', 'tab_index': 9}))
              ['success'],
          false);
      expect(
          (await ex.execute('browser_tabs', <String, dynamic>{'action': 'new'}))
              ['success'],
          false);
      expect(web.loaded, isEmpty);
    });
    test('B66-17 navigate 顺序导航自动入栈（tabs 与页面一致）', () async {
      await ex.execute('browser_navigate',
          <String, dynamic>{'url': 'https://example.com'});
      final r = await ex.execute('browser_tabs', <String, dynamic>{});
      // 首次导航替换 about:blank 占位 → 仍 1 个标签，但 URL 已换
      expect(r['output'].toString(), contains('[tabs] 1 个标签'));
      expect(r['output'].toString(), contains('https://example.com/'));
    });
    test('B66-18 八工具全部先过 /api/browser/action 校验（不绕过）', () async {
      web.result = 'true';
      await ex.execute('browser_fill_form',
          <String, dynamic>{'fields': '[{"selector":"#a","value":"x"}]'});
      await ex.execute('browser_select_option',
          <String, dynamic>{'selector': '#s', 'value': 'v'});
      await ex.execute('browser_file_upload', <String, dynamic>{'selector': '#f'});
      await ex.execute('browser_run_code', <String, dynamic>{'code': '1'});
      await ex.execute('browser_wait_for', <String, dynamic>{'condition': 'true'});
      await ex.execute('browser_resize', <String, dynamic>{'width': 800, 'height': 600});
      await ex.execute('browser_network_requests', <String, dynamic>{});
      await ex.execute('browser_tabs', <String, dynamic>{'action': 'list'});
      expect(api.paths.length, 8);
      expect(api.paths.every((p) => p == '/api/browser/action'), isTrue);
    });
  });
}

// v1.4.33 · P0-5：浏览器 Agent 动作执行器（页面动作 → 服务端校验 → WebView 真执行）。
//
// 断点（Latest-check.md §3.5）：BrowserAgentScreen 已有真 WebView，但
//   a) 页面动作完全不调用 /api/browser/*（v1.4.31 的数据层白拿）；
//   b) Agent 工具链里没有 browser_* 工具，模型够不到这个页面。
//
// 本文件把「校验 + 执行」抽成可注入的纯 Dart 服务：
//   1) 每个动作先 POST /api/browser/url 或 /api/browser/action 做服务端
//      规范化/白名单校验，校验不过绝不执行；
//   2) 校验通过才调用 WebViewController 真打开/真点击/真滚动/真抽取；
//   3) 抽取结果再 POST /api/browser/metadata 做静态元数据解析；
//   4) WebView 截图平台能力不确定 → 如实返回不可用，绝不伪造图片。
//
// WebView 与 HTTP 均通过接口注入，因而可在离线环境完整单测。
library;
import 'dart:convert';
import 'browser_screenshot.dart' show BrowserCapture, executeBrowserScreenshot;

typedef BrowserApiPost = Future<Map<String, dynamic>> Function(
    String path, Map<String, dynamic> body);

abstract class BrowserWebViewOps {
  Future<void> loadUrl(String url);
  Future<Object?> runJsReturning(String js);
  Future<void> runJs(String js);
}

class BrowserActionExecutor {
  BrowserActionExecutor(
      {required this.apiPost, required this.webView, this.screenshot});

  final BrowserApiPost apiPost;
  final BrowserWebViewOps webView;

  /// v1.4.34 审计 B9：可选截图能力注入（BrowserAgentScreen 注册
  /// RepaintBoundary 后传入）。未注入时 browser_screenshot 如实失败。
  final BrowserCapture? screenshot;

  /// 记录所有服务端校验调用，供测试/诊断断言「页面动作真的过了 /api/browser/*」。
  final List<String> apiCalls = <String>[];

  Future<Map<String, dynamic>> _post(
      String path, Map<String, dynamic> body) async {
    apiCalls.add(path);
    return apiPost(path, body);
  }

  static Map<String, dynamic> _ok(String output) =>
      <String, dynamic>{'output': output, 'success': true};

  static Map<String, dynamic> _fail(String output) =>
      <String, dynamic>{'output': output, 'success': false};

  Future<Map<String, dynamic>> execute(
      String tool, Map<String, dynamic> args) async {
    try {
      switch (tool) {
        case 'browser_navigate':
          return await _navigate(args);
        case 'browser_click':
          return await _click(args);
        case 'browser_scroll':
          return await _scroll(args);
        case 'browser_extract':
          return await _extract(args);
        case 'browser_screenshot':
          // v1.4.34 审计 B9：WebView 截图真实现（RepaintBoundary + dart:ui）。
          // 未注入截图能力（老 WebView 页面/离线测试）时如实失败，不伪造图片。
          {
            final cap = screenshot;
            if (cap == null) {
              return _fail('当前 WebView 页面未接入截图通道；'
                  '请在「设置 → 浏览器 Agent」页面重试。此工具未执行，不伪造结果。');
            }
            final shot = await executeBrowserScreenshot(capture: cap);
            if (shot['success'] == true) {
              return <String, dynamic>{
                'output': shot['output'],
                'success': true,
                if (shot['bytes'] is List<int>) 'bytes': shot['bytes'],
              };
            }
            return _fail(shot['output'].toString());
          }
        default:
          return _fail('浏览器工具 $tool 未实现（不执行任何动作）');
      }
    } catch (e) {
      return _fail('浏览器动作执行异常：$e');
    }
  }

  Future<Map<String, dynamic>> _navigate(Map<String, dynamic> args) async {
    final raw = (args['url'] ?? '').toString();
    final v = await _post('/api/browser/url', <String, dynamic>{'url': raw});
    if (v['ok'] != true) {
      return _fail('URL 校验未通过：${v['error'] ?? '未知原因'}（未打开页面）');
    }
    final url = (v['url'] ?? raw).toString();
    await webView.loadUrl(url);
    return _ok('已在 WebView 打开 $url（服务端 URL 规范化通过，host=${v['host'] ?? ''}）');
  }

  Future<Map<String, dynamic>> _click(Map<String, dynamic> args) async {
    final selector = (args['selector'] ?? '').toString();
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'click',
      'target': selector,
    });
    if (v['ok'] != true) {
      return _fail('点击动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    // jsonEncode 防选择器里的引号/括号破坏 JS 字面量。
    final js = '(() => { const el = document.querySelector(${jsonEncode(selector)}); '
        'if (!el) return "not_found"; el.click(); return "clicked"; })()';
    final r = await webView.runJsReturning(js);
    final clicked = r.toString().contains('clicked');
    return clicked
        ? _ok('已在 WebView 点击元素 $selector')
        : _fail('WebView 中未找到元素 $selector（未点击）');
  }

  Future<Map<String, dynamic>> _scroll(Map<String, dynamic> args) async {
    final dir = (args['direction'] ?? 'down').toString().toLowerCase();
    final amount = (args['amount'] is num)
        ? (args['amount'] as num).toInt().abs()
        : 600;
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'scroll',
      'target': dir,
    });
    if (v['ok'] != true) {
      return _fail('滚屏动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    final delta = dir == 'up' ? -amount : amount;
    await webView.runJs('window.scrollBy(0, $delta)');
    return _ok('已${dir == 'up' ? '向上' : '向下'}滚动 $amount px');
  }

  Future<Map<String, dynamic>> _extract(Map<String, dynamic> args) async {
    final kind = (args['kind'] ?? 'text').toString().toLowerCase();
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'extract',
      'target': kind,
    });
    if (v['ok'] != true) {
      return _fail('抽取动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    late final String js;
    switch (kind) {
      case 'title':
        js = 'document.title';
        break;
      case 'links':
        js = 'JSON.stringify(Array.from(document.querySelectorAll("a"))'
            '.map(a => a.href).slice(0, 200))';
        break;
      default:
        js = 'document.body ? document.body.innerText.substring(0, 5000) : ""';
    }
    final content = (await webView.runJsReturning(js)).toString();
    // 用真实 DOM outerHTML 走服务端静态元数据端点（如实标注非渲染结果）。
    final html = (await webView.runJsReturning(
            'document.documentElement ? '
            'document.documentElement.outerHTML.substring(0, 200000) : ""'))
        .toString();
    final meta = await _post(
        '/api/browser/metadata', <String, dynamic>{'html': html});
    final title = meta['title']?.toString() ?? '';
    final desc = meta['description']?.toString() ?? '';
    final links = meta['links'] is List
        ? (meta['links'] as List).take(20).toList()
        : <dynamic>[];
    final linkCount = meta['link_count'] ?? links.length;
    return _ok(<String>[
      '[浏览器抽取] kind=$kind · WebView 真渲染结果',
      if (title.isNotEmpty) '页面标题: $title',
      if (desc.isNotEmpty) '描述: $desc',
      '链接数: $linkCount',
      if (links.isNotEmpty) '链接样例: ${links.join(', ')}',
      '--- 内容 ---',
      content,
    ].join('\n'));
  }
}

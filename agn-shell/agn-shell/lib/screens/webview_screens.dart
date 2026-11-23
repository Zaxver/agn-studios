// v1.4.32 · WebView OAuth 授权页 + 浏览器 Agent 页。
//
// DEV-03：OAuth2 授权码流程
//   - WebView 打开授权 URL（用户在 WebView 内登录授权）
//   - 拦截 redirect_uri 回调提取 code
//   - 生成/保存 state + code_verifier（PKCE）
//   - 调后端 /api/v1432/oauth/token 换 token
//   - token 明文不出现在日志与返回（只存 active 状态）
//
// DEV-04：浏览器 Agent 渲染与交互
//   - WebView 真渲染网页
//   - JS 注入（runJavaScript）
//   - 动作闭环：点击/滚动/抽取文本
//   - viewport 截图（captureWebView）

import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../services/userscript_match.dart';
import '../services/agn_api.dart';
// v1.4.33 P0-5：页面动作经 /api/browser/* 校验，并注册进 Agent 工具链。
import '../services/browser_action_executor.dart';
import '../services/browser_bridge.dart' show browserBridgeRegistry;
import '../services/brand.dart';
import '../services/agn_theme.dart';
import '../widgets/top_toast.dart';
// v1.4.34 审计 B9：WebView 截图（RepaintBoundary → PNG）。
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:path_provider/path_provider.dart';
import '../services/browser_screenshot.dart';

// ================================================================
// DEV-03 · OAuth 授权页
// ================================================================

class OAuthAuthorizeScreen extends StatefulWidget {
  final AgnApi api;
  const OAuthAuthorizeScreen({super.key, required this.api});

  @override
  State<OAuthAuthorizeScreen> createState() => _OAuthAuthorizeScreenState();
}

class _OAuthAuthorizeScreenState extends State<OAuthAuthorizeScreen> {
  final _authUrlCtrl = TextEditingController();
  final _redirectUriCtrl = TextEditingController(text: 'agn://oauth/callback');
  final _tokenEndpointCtrl = TextEditingController();
  final _clientIdCtrl = TextEditingController();
  final _clientSecretCtrl = TextEditingController();
  bool _loading = false;
  String? _authCode;
  String? _stateToken;
  String? _codeVerifier;
  WebViewController? _wvc;

  String _generatePkceVerifier() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  String _generateState() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  String _pkceChallenge(String verifier) {
    final digest = sha256.convert(utf8.encode(verifier));
    return base64Url.encode(digest.bytes).replaceAll('=', '');
  }

  void _startAuth() {
    final authUrl = _authUrlCtrl.text.trim();
    final redirectUri = _redirectUriCtrl.text.trim();
    if (authUrl.isEmpty || redirectUri.isEmpty) {
      TopToast.show(context, '请填写授权 URL 和 redirect_uri', error: true);
      return;
    }

    _stateToken = _generateState();
    _codeVerifier = _generatePkceVerifier();
    final challenge = _pkceChallenge(_codeVerifier!);

    // 构建 URL（追加 state + code_challenge）
    final sep = authUrl.contains('?') ? '&' : '?';
    final fullUrl = '$authUrl$sep'
        'response_type=code'
        '&redirect_uri=${Uri.encodeComponent(redirectUri)}'
        '&state=$_stateToken'
        '&code_challenge=$challenge'
        '&code_challenge_method=S256';

    _wvc = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (req) {
          // 拦截 redirect_uri
          if (req.url.startsWith(redirectUri)) {
            final uri = Uri.parse(req.url);
            final code = uri.queryParameters['code'];
            final state = uri.queryParameters['state'];
            if (state != _stateToken) {
              if (mounted) {
                TopToast.show(context, 'state 不匹配，拒绝放行', error: true);
              }
              return NavigationDecision.prevent;
            }
            if (code != null && code.isNotEmpty) {
              setState(() => _authCode = code);
              _exchangeToken(code);
            }
            return NavigationDecision.prevent;
          }
          return NavigationDecision.navigate;
        },
      ))
      ..loadRequest(Uri.parse(fullUrl));

    setState(() => _loading = true);
  }

  Future<void> _exchangeToken(String code) async {
    try {
      final res = await widget.api.httpPost('/api/v1432/oauth/token', body: {
        'token_endpoint': _tokenEndpointCtrl.text.trim(),
        'client_id': _clientIdCtrl.text.trim(),
        'code': code,
        'code_verifier': _codeVerifier,
        'redirect_uri': _redirectUriCtrl.text.trim(),
        'client_secret': _clientSecretCtrl.text.trim().isEmpty
            ? null
            : _clientSecretCtrl.text.trim(),
      });
      if (mounted) {
        if (res['ok'] == true) {
          TopToast.show(context, 'OAuth 授权成功！token 已获取');
          setState(() => _loading = false);
        } else {
          TopToast.show(context, 'Token 交换失败: ${res['error'] ?? res['code']}', error: true);
          setState(() => _loading = false);
        }
      }
    } catch (e) {
      if (mounted) {
        TopToast.show(context, '请求失败: $e', error: true);
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('OAuth 授权')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            TextField(
              controller: _authUrlCtrl,
              decoration: const InputDecoration(
                labelText: '授权 URL (authorization endpoint)',
                hintText: 'https://provider.com/oauth/authorize',
              ),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: TextField(
                controller: _redirectUriCtrl,
                decoration: const InputDecoration(
                  labelText: 'Redirect URI',
                  hintText: 'agn://oauth/callback',
                ),
              )),
            ]),
            const SizedBox(height: 8),
            TextField(
              controller: _tokenEndpointCtrl,
              decoration: const InputDecoration(
                labelText: 'Token Endpoint',
                hintText: 'https://provider.com/oauth/token',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _clientIdCtrl,
              decoration: const InputDecoration(labelText: 'Client ID'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _clientSecretCtrl,
              decoration: const InputDecoration(
                labelText: 'Client Secret (可选)',
              ),
              obscureText: true,
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _loading ? null : _startAuth,
              icon: const Icon(Icons.login),
              label: Text(_loading ? '等待授权回调…' : '开始授权'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Brand.primary,
                foregroundColor: Colors.white,
              ),
            ),
            if (_authCode != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('授权码已获取（不显示明文）',
                    style: TextStyle(fontSize: 11, color: AppC.okStrong)),
              ),
          ]),
        ),
        if (_wvc != null)
          Expanded(child: WebViewWidget(controller: _wvc!)),
      ]),
    );
  }
}

// ================================================================
// DEV-04 · 浏览器 Agent（WebView 真渲染 + JS 注入 + 动作闭环）
// ================================================================

/// WebViewController → BrowserWebViewOps 适配（本文件唯一依赖真 WebView 的桥）。
/// 动作执行器本身保持纯 Dart，可离线完整单测。
class _WebViewOps implements BrowserWebViewOps {
  _WebViewOps(this._c);
  final WebViewController _c;

  @override
  Future<void> loadUrl(String url) => _c.loadRequest(Uri.parse(url));

  @override
  Future<Object?> runJsReturning(String js) =>
      _c.runJavaScriptReturningResult(js);

  @override
  Future<void> runJs(String js) => _c.runJavaScript(js);
}

class BrowserAgentScreen extends StatefulWidget {
  final AgnApi api;
  const BrowserAgentScreen({super.key, required this.api});

  @override
  State<BrowserAgentScreen> createState() => _BrowserAgentScreenState();
}

class _BrowserAgentScreenState extends State<BrowserAgentScreen> {
  final _urlCtrl = TextEditingController(text: 'https://example.com');
  final _jsCtrl = TextEditingController(text: 'document.title');
  final _extractCtrl = TextEditingController();
  late final WebViewController _wvc;
  late final BrowserActionExecutor _executor;
  final GlobalKey _boundaryKey = GlobalKey();
  String _pageTitle = '';
  String _extractedText = '';
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _wvc = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (url) {
          setState(() {
            _loaded = true;
            _pageTitle = url;
          });
          // 自动抽取页面标题
          _wvc.runJavaScriptReturningResult('document.title').then((r) {
            setState(() => _pageTitle = r.toString());
          }).catchError((_) {});
          // v1.4.34 审计 B11（第五十四批）：Userscript 自动注入。
          // 后端拉取启用脚本 → 前端 @match 匹配 → WebView 注入。
          _injectUserscripts(url);
        },
      ));

    // v1.4.33 P0-5：把本页面的 WebView 动作注册给 Agent 工具链。
    // 页面活跃期间 browser_* 才可执行，退出页面即如实失效。
    _executor = BrowserActionExecutor(
      apiPost: (path, body) => widget.api.httpPost(path, body: body),
      webView: _WebViewOps(_wvc),
      // v1.4.34 审计 B9：注入 WebView 截图能力（RepaintBoundary 真截）。
      screenshot: () async {
        final ctx = _boundaryKey.currentContext;
        if (ctx == null) {
          throw StateError('WebView 尚未渲染完成，boundary 上下文不存在');
        }
        final rb = ctx.findRenderObject();
        if (rb is! RenderRepaintBoundary || !rb.attached) {
          throw StateError('WebView 尚未渲染完成，截图边界不可用');
        }
        return captureRepaintBoundary(rb);
      },
    );
    browserBridgeRegistry.register(_executor.execute);
  }

  @override
  void dispose() {
    browserBridgeRegistry.unregister();
    _urlCtrl.dispose();
    _jsCtrl.dispose();
    _extractCtrl.dispose();
    super.dispose();
  }

  /// 页面按钮与 Agent bridge 共用同一执行器：动作都先过 /api/browser/* 校验。
  Future<Map<String, dynamic>> _run(
      String tool, Map<String, dynamic> args) async {
    final r = await _executor.execute(tool, args);
    if (!mounted) return r;
    final out = (r['output'] ?? '').toString();
    setState(() => _extractedText = out);
    TopToast.show(context,
        r['success'] == true ? '$tool 执行完成' : out,
        error: r['success'] != true);
    return r;
  }

  /// B11（第五十四批）：拉取启用脚本 → @match 匹配 → 注入。
  /// 失败静默（后端未启动/网络断开不阻断浏览），绝不伪造注入结果。
  Future<void> _injectUserscripts(String url) async {
    try {
      final r = await widget.api.httpRaw('GET', '/api/userscripts');
      if (r is! Map<String, dynamic> || r['ok'] != true) return;
      final scripts = (r['userscripts'] as List? ?? const [])
          .whereType<Map>()
          .map((s) => Map<String, dynamic>.from(s))
          .toList();
      for (final s in scripts) {
        if (s['enabled'] == false) continue;
        if (!userscriptMatches(s, url)) continue;
        final code = (s['code'] ?? '').toString();
        if (code.isEmpty) continue;
        await _wvc.runJavaScript(code);
      }
    } catch (_) {
      // 后端不可达：跳过注入（不影响页面本身浏览）。
    }
  }
  Future<void> _navigate() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) return;
    final r = await _run('browser_navigate', <String, dynamic>{'url': url});
    if (r['success'] == true && mounted) setState(() => _loaded = false);
  }

  Future<void> _injectJs() async {
    // 自由 JS 注入是本地调试入口，不属于 browser_* 工具链，保留原行为。
    final js = _jsCtrl.text.trim();
    if (js.isEmpty) return;
    try {
      final result = await _wvc.runJavaScriptReturningResult(js);
      if (!mounted) return;
      setState(() => _extractedText = result.toString());
      TopToast.show(context, 'JS 执行结果已获取');
    } catch (e) {
      if (!mounted) return;
      TopToast.show(context, 'JS 执行失败: $e', error: true);
    }
  }

  Future<void> _extractText() async {
    await _run('browser_extract', <String, dynamic>{'kind': 'text'});
  }

  Future<void> _scrollDown() async {
    await _run('browser_scroll', <String, dynamic>{'direction': 'down'});
  }

  /// v1.4.34 审计 B9：截图按钮——经 executor 走 screenshot 注入，
  /// 成功后落盘到应用文档目录（browser-时间戳.png）。
  Future<void> _screenshot() async {
    try {
      final shot = await executeBrowserScreenshot(capture: _executor.screenshot);
      if (shot['success'] != true) {
        if (!mounted) return;
        TopToast.show(context, shot['output'].toString(), error: true);
        return;
      }
      final stamp = DateTime.now();
      final name =
          'browser-${stamp.month}${stamp.day}-${stamp.hour}${stamp.minute}${stamp.second}.png';
      final dir = await getApplicationDocumentsDirectory();
      final path = await saveBrowserScreenshotFile(shot, '${dir.path}/$name');
      if (!mounted) return;
      TopToast.show(context, '已保存：$path');
    } catch (e) {
      if (!mounted) return;
      TopToast.show(context, '截图失败: $e', error: true);
    }
  }

  Future<void> _clickElement() async {
    final selector = _extractCtrl.text.trim();
    if (selector.isEmpty) {
      TopToast.show(context, '请在输入框填写 CSS 选择器', error: true);
      return;
    }
    await _run('browser_click', <String, dynamic>{'selector': selector});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('浏览器 Agent')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Expanded(child: TextField(
              controller: _urlCtrl,
              decoration: const InputDecoration(
                hintText: 'https://example.com',
                isDense: true,
              ),
              onSubmitted: (_) => _navigate(),
            )),
            const SizedBox(width: 8),
            ElevatedButton(
              onPressed: _navigate,
              style: ElevatedButton.styleFrom(
                backgroundColor: Brand.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('打开'),
            ),
          ]),
        ),
        if (_loaded)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text('页面标题: $_pageTitle',
                style: TextStyle(fontSize: 11, color: AppC.fg3)),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(children: [
            Expanded(child: TextField(
              controller: _jsCtrl,
              decoration: const InputDecoration(
                hintText: 'JavaScript to inject',
                isDense: true,
              ),
            )),
            const SizedBox(width: 8),
            ElevatedButton(onPressed: _injectJs, child: const Text('执行 JS')),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: Row(children: [
            Expanded(child: TextField(
              controller: _extractCtrl,
              decoration: const InputDecoration(
                hintText: 'CSS 选择器（点击用）',
                isDense: true,
              ),
            )),
            const SizedBox(width: 4),
            ElevatedButton(onPressed: _clickElement, child: const Text('点击')),
            const SizedBox(width: 4),
            ElevatedButton(onPressed: _extractText, child: const Text('抽取')),
            const SizedBox(width: 4),
            ElevatedButton(onPressed: _scrollDown, child: const Text('滚动')),
            const SizedBox(width: 4),
            // v1.4.34 审计 B9：页面按钮截图，真截真存（RepaintBoundary）。
            ElevatedButton(onPressed: _screenshot, child: const Text('截图')),
          ]),
        ),
        Expanded(
          flex: 3,
          // v1.4.34 审计 B9：RepaintBoundary 包住 WebView，
          // browser_screenshot 工具经此 boundary 真截图。
          child: RepaintBoundary(
            key: _boundaryKey,
            child: WebViewWidget(controller: _wvc),
          ),
        ),
        if (_extractedText.isNotEmpty)
          Container(
            height: 120,
            padding: const EdgeInsets.all(12),
            color: AppC.card2,
            child: SingleChildScrollView(
              child: SelectableText(_extractedText,
                  style: TextStyle(fontSize: 11, color: AppC.fg2)),
            ),
          ),
      ]),
    );
  }
}
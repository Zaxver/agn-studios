// v5 P1-28：Markdown 预览页（rikkahub WebViewPage 模式移植）。
//
// - 数据流：markdown 文本 → buildMarkdownPreviewHtml（mark.html 模板 +
//   10 色主题替换 + markdown base64 注入）→ WebView loadHtmlString
//   （marked + KaTeX + highlight.js，mark.html 内建脚本）；
// - 主题：亮暗切换（rikkahub THEME_LIGHT/THEME_DARK 同语义）；
// - 模板：assets/html/mark.html（rootBundle 本地 asset 加载）；
//   KaTeX/highlight.js/marked 走 CDN（mark.html 原设计，无网降级文本兜底）；
// - 失败：模板加载失败如实显示错误（不渲染空白冒充成功）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:webview_flutter/webview_flutter.dart';

import '../l10n/app_strings.dart';
import '../services/agn_theme.dart';
import '../services/markdown_preview.dart';

class MarkdownPreviewScreen extends StatefulWidget {
  const MarkdownPreviewScreen({super.key, required this.markdown});
  final String markdown;

  @override
  State<MarkdownPreviewScreen> createState() => _MarkdownPreviewScreenState();
}

class _MarkdownPreviewScreenState extends State<MarkdownPreviewScreen> {
  late final WebViewController _controller;
  String? _error;
  bool _dark = false;

  @override
  void initState() {
    super.initState();
    _dark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark;
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted);
    _reload();
  }

  Future<void> _reload() async {
    try {
      final template = await rootBundle.loadString('assets/html/mark.html');
      if (!mounted) return;
      final cs = _dark ? _darkColors : const MarkdownPreviewColors();
      final html =
          buildMarkdownPreviewHtml(template, widget.markdown, colors: cs);
      await _controller.loadHtmlString(html, baseUrl: 'about:blank');
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  /// 暗色主题（Material 3 dark 色板，与 AGN AppC 暗色系一致）。
  static const MarkdownPreviewColors _darkColors = MarkdownPreviewColors(
    background: '#141218',
    onBackground: '#E6E0E9',
    surface: '#1D1B20',
    onSurface: '#E6E0E9',
    surfaceVariant: '#49454F',
    onSurfaceVariant: '#CAC4D0',
    primary: '#D0BCFF',
    outline: '#938F99',
    outlineVariant: '#49454F',
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppC.sheet2,
      appBar: AppBar(
        backgroundColor: AppC.sheet2,
        title: Text(tr('Markdown 预览'), style: const TextStyle(fontSize: 16)),
        actions: [
          // 亮暗切换（rikkahub THEME_LIGHT/THEME_DARK 同语义）
          IconButton(
            icon: Icon(_dark ? Icons.light_mode : Icons.dark_mode),
            tooltip: tr('切换主题'),
            onPressed: () {
              setState(() {
                _dark = !_dark;
                _error = null;
              });
              _reload();
            },
          ),
        ],
      ),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  '${tr('模板加载失败')}：$_error',
                  style: const TextStyle(color: Colors.red, fontSize: 13),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : WebViewWidget(controller: _controller),
    );
  }
}
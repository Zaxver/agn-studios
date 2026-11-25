// v3 报告 B6（第五十七批）：Mermaid 全量渲染——WebView + 本地
// assets/html/mermaid.min.js（v11，RikkaHub 同模式）。
//
// 渲染链：MermaidView（入口，图类型分派）→ WebView 可用且图型超出
// 自绘子集时用本 widget 的 HTML 全量渲染；WebView 不可用（测试/桌面
// headless 环境）时如实回落既有 CustomPainter 自绘子集，绝不冒充。
//
// HTML 构造为纯函数（buildMermaidHtml），颜色经参数注入（明暗主题），
// mermaid 源码经 _escapeHtml 转义后嵌入 <pre class="mermaid">；
// 渲染失败（语法错误）时 mermaid 显示原始错误文本，不伪造图形。
library;
import 'dart:convert' show htmlEscape;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart'
    show WebViewPlatform;

/// 构造 Mermaid 渲染 HTML（纯函数，测试可直接断言）。
///
/// [code] mermaid 源码；[dark] 暗色主题（主题色注入 themeVariables）。
String buildMermaidHtml(String code, {bool dark = false}) {
  final bg = dark ? '#1c1b1f' : '#fef7ff';
  final surface = dark ? '#2b2930' : '#f7f2fa';
  final primary = dark ? '#4f378b' : '#eaddff';
  final secondary = dark ? '#4a4458' : '#e8def8';
  final tertiary = dark ? '#493333' : '#ffd8e4';
  final onBg = dark ? '#e6e0e9' : '#1d1b20';
  final line = dark ? '#cac4d0' : '#49454f';
  final escaped = htmlEscape.convert(code);
  return '''
<!DOCTYPE html>
<html>
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<script src="asset:///assets/html/mermaid.min.js"></script>
<style>
  body { margin: 0; padding: 0; display: flex; justify-content: center;
         background-color: $bg; }
  .mermaid { padding: 8px; width: fit-content; min-width: 100%; }
  .mermaid svg { background: transparent !important; }
</style>
</head>
<body>
<pre class="mermaid">$escaped</pre>
<script>
  mermaid.initialize({
    startOnLoad: true,
    theme: 'base',
    themeVariables: {
      background: '$bg',
      mainBkg: '$primary',
      secondBkg: '$secondary',
      tertiaryBkg: '$tertiary',
      nodeBkg: '$surface',
      nodeBorder: '$primary',
      clusterBkg: '$surface',
      clusterBorder: '$primary',
      lineColor: '$line',
      textColor: '$onBg',
      labelColor: '$onBg',
      actorBkg: '$surface',
      actorBorder: '$primary',
      actorTextColor: '$onBg',
      actorLineColor: '$primary',
      taskBkgColor: '$primary',
      taskBorderColor: '$primary'
    }
  });
</script>
</body>
</html>
''';
}

/// Mermaid 全量渲染 WebView（B6 批）：加载 [buildMermaidHtml] 的 HTML。
///
/// 网络零依赖（mermaid.min.js 为本地 asset）；语法错误由 mermaid 在页面内
/// 如实显示错误文本。加载失败静默显示空白（外层 MermaidView 提供源码回退）。
class MermaidWebView extends StatefulWidget {
  const MermaidWebView({
    super.key,
    required this.code,
    this.height = 320,
    this.dark = false,
  });

  final String code;
  final double height;
  final bool dark;

  @override
  State<MermaidWebView> createState() => _MermaidWebViewState();
}

class _MermaidWebViewState extends State<MermaidWebView> {
  late final WebViewController _controller;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..loadHtmlString(
        buildMermaidHtml(widget.code, dark: widget.dark),
        baseUrl: 'about:blank',
      );
  }

  @override
  void didUpdateWidget(MermaidWebView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code || oldWidget.dark != widget.dark) {
      _controller.loadHtmlString(
        buildMermaidHtml(widget.code, dark: widget.dark),
        baseUrl: 'about:blank',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: WebViewWidget(controller: _controller),
    );
  }
}

/// WebView 在当前运行环境是否可用（测试环境 / kIsWeb / 平台实现未注册
/// 时均不可用）。用途：MermaidView 入口分派——可用走 WebView 全量渲染，
/// 不可用如实回落自绘子集/源码视图，绝不因平台缺失崩溃。
bool mermaidWebViewAvailable() =>
    !kIsWeb && WebViewPlatform.instance != null;

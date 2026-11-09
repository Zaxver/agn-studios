/// v1.4.24：网页正文抓取 —— 仅取 http/https，去噪后返回纯文本，失败不抛。
library;

import 'dart:convert';
import 'dart:io';

const Duration _timeout = Duration(seconds: 10);

/// 网页正文抓取结果（成功/失败同构）。
class ScrapeResult {
  final String title;
  final String text;
  final String url;
  final String? error;
  const ScrapeResult({
    this.title = '',
    this.text = '',
    this.url = '',
    this.error,
  });

  bool get ok => error == null;

  String toVisibleText() {
    if (!ok) {
      return '【网页抓取失败】原因：$error。可改用其他来源。';
    }
    return '【网页正文：$title】\n$text\n（来源：$url）';
  }
}

String _decode(String s) => s
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'")
    .replaceAll('&amp;', '&');

/// 抓取 [rawUrl] 的网页正文：去 script/style/nav/HTML 注释 → 抽 `<title>` →
/// 去标签 → 解码常见实体 → 压缩空白 → 截断到 [maxChars]。
/// 失败一律返回带 error 的 [ScrapeResult]，不抛异常。仅允许 http/https。
Future<ScrapeResult> scrapeWebPage(String rawUrl,
    {int maxChars = 12000}) async {
  final url = rawUrl.trim();
  final uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return ScrapeResult(url: rawUrl, error: '仅支持 http/https 地址');
  }
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    req.headers.set('user-agent', 'Mozilla/5.0 (AGN-Server)');
    final res = await req.close().timeout(_timeout);
    if (res.statusCode != 200) {
      return ScrapeResult(url: rawUrl, error: 'HTTP ${res.statusCode}');
    }
    final html =
        await res.transform(utf8.decoder).join().timeout(_timeout);

    var s = html;
    s = s.replaceAll(
        RegExp(r'<script[^>]*>.*?</script>',
            caseSensitive: false, dotAll: true),
        ' ');
    s = s.replaceAll(
        RegExp(r'<style[^>]*>.*?</style>',
            caseSensitive: false, dotAll: true),
        ' ');
    s = s.replaceAll(
        RegExp(r'<nav[^>]*>.*?</nav>', caseSensitive: false, dotAll: true),
        ' ');
    s = s.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ' ');

    final tm = RegExp(r'<title[^>]*>(.*?)</title>',
            caseSensitive: false, dotAll: true)
        .firstMatch(s);
    final title = _decode(
            (tm?.group(1) ?? '').replaceAll(RegExp(r'<[^>]+>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    var text = _decode(s.replaceAll(RegExp(r'<[^>]+>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (maxChars > 0 && text.length > maxChars) {
      text = text.substring(0, maxChars);
    }
    return ScrapeResult(title: title, text: text, url: rawUrl);
  } catch (e) {
    return ScrapeResult(url: rawUrl, error: '抓取失败: $e');
  } finally {
    client.close();
  }
}

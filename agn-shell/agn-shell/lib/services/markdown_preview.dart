// v5 P1-28：WebView Markdown 预览（rikkahub MarkdownWeb + WebViewContentCache
// 源码级移植，Flutter 适配）。
//
// - buildMarkdownPreviewHtml：mark.html 模板 + 10 个色彩占位符替换 +
//   markdown base64 编码注入（与 rikkahub buildMarkdownPreviewHtml 同构）；
// - WebViewContentCache：SHA256 内容寻址 + 7 天 LRU 过期清理
//   （与 rikkahub WebViewContentCache 同算法）。
// 纯逻辑：模板字符串入参（页面层用 rootBundle 加载 assets/html/mark.html）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

/// 构建预览 HTML：模板 + 10 个主题色占位符替换 + markdown base64 注入。
///
/// [colors] 为可选主题色覆盖（缺省为 rikkahub 浅色主题默认值的 hex）；
/// 与 rikkahub 的 ColorScheme.toCssHex() 语义一致：`#RRGGBB`。
String buildMarkdownPreviewHtml(
  String htmlTemplate,
  String markdown, {
  MarkdownPreviewColors? colors,
}) {
  final c = colors ?? const MarkdownPreviewColors();
  return htmlTemplate
      .replaceAll('{{MARKDOWN_BASE64}}', base64Encode(utf8.encode(markdown)))
      .replaceAll('{{BACKGROUND_COLOR}}', c.background)
      .replaceAll('{{ON_BACKGROUND_COLOR}}', c.onBackground)
      .replaceAll('{{SURFACE_COLOR}}', c.surface)
      .replaceAll('{{ON_SURFACE_COLOR}}', c.onSurface)
      .replaceAll('{{SURFACE_VARIANT_COLOR}}', c.surfaceVariant)
      .replaceAll('{{ON_SURFACE_VARIANT_COLOR}}', c.onSurfaceVariant)
      .replaceAll('{{PRIMARY_COLOR}}', c.primary)
      .replaceAll('{{OUTLINE_COLOR}}', c.outline)
      .replaceAll('{{OUTLINE_VARIANT_COLOR}}', c.outlineVariant);
}

/// 预览主题色（Material 3 色彩位；hex 带 # 前缀）。
class MarkdownPreviewColors {
  final String background;
  final String onBackground;
  final String surface;
  final String onSurface;
  final String surfaceVariant;
  final String onSurfaceVariant;
  final String primary;
  final String outline;
  final String outlineVariant;
  const MarkdownPreviewColors({
    this.background = '#FFFFFF',
    this.onBackground = '#1C1B1F',
    this.surface = '#FFFBFE',
    this.onSurface = '#1C1B1F',
    this.surfaceVariant = '#E7E0EC',
    this.onSurfaceVariant = '#49454F',
    this.primary = '#6750A4',
    this.outline = '#79747E',
    this.outlineVariant = '#CAC4D0',
  });
}

/// WebView 内容缓存（SHA256 内容寻址 + 7 天过期）。
///
/// 与 rikkahub WebViewContentCache 同算法：
/// - [store]：内容写 `webview_content/<sha256>`，返回 id；
/// - [load]：id 合法（64 位 hex）才读，读到刷新 mtime；
/// - 每次写时清理 7 天未访问的旧文件（LRU 语义）。
class WebViewContentCache {
  static const String directoryName = 'webview_content';
  static const int hashLength = 64;
  static const Duration maxAge = Duration(days: 7);

  /// 写入内容，返回 SHA256 id（同内容幂等：已存在不重写）。
  static String store(Directory cacheDir, String content) {
    final id = _sha256(content);
    final dir = Directory('${cacheDir.path}/$directoryName');
    dir.createSync(recursive: true);
    final file = File('${dir.path}/$id');
    if (!file.existsSync()) {
      file.writeAsStringSync(content);
    }
    file.setLastModifiedSync(DateTime.now());
    _removeExpired(dir);
    return id;
  }

  /// 读缓存：id 非法（非 64 位 hex）→ null（防路径穿越）。
  static String? load(Directory cacheDir, String id) {
    if (!isSha256(id)) return null;
    final file = File('${cacheDir.path}/$directoryName/$id');
    if (!file.existsSync()) return null;
    try {
      final text = file.readAsStringSync();
      file.setLastModifiedSync(DateTime.now());
      return text;
    } catch (_) {
      return null;
    }
  }

  static bool isSha256(String s) =>
      s.length == hashLength &&
      s.codeUnits.every((c) =>
          (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66));

  static void _removeExpired(Directory dir) {
    final expiration = DateTime.now().subtract(maxAge);
    try {
      for (final e in dir.listSync()) {
        if (e is File && e.lastModifiedSync().isBefore(expiration)) {
          e.deleteSync();
        }
      }
    } catch (_) {}
  }

  /// SHA256 内容寻址（与 rikkahub WebViewContentCache.sha256 同构；
  /// crypto 包已是直接依赖）。
  static String _sha256(String content) =>
      crypto.sha256.convert(utf8.encode(content)).toString();
}
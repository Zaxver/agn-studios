// v5 P1-28：Markdown 预览纯逻辑回归。
//
// 覆盖：buildMarkdownPreviewHtml（10 色占位符 + base64 注入 + 中文）/
// WebViewContentCache（store/load 幂等 + 非法 id 防穿越 + 7 天过期清理）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_app/services/markdown_preview.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const template = '''
<!DOCTYPE html>
<html>
<head><style>
body { background: {{BACKGROUND_COLOR}}; color: {{ON_BACKGROUND_COLOR}}; }
.card { background: {{SURFACE_COLOR}}; color: {{ON_SURFACE_COLOR}};
        border: 1px solid {{OUTLINE_VARIANT_COLOR}}; }
.muted { background: {{SURFACE_VARIANT_COLOR}}; color: {{ON_SURFACE_VARIANT_COLOR}}; }
a { color: {{PRIMARY_COLOR}}; }
hr { border-color: {{OUTLINE_COLOR}}; }
</style></head>
<body>
<div id="content" data-md="{{MARKDOWN_BASE64}}"></div>
</body>
</html>
''';

  group('P1-28 buildMarkdownPreviewHtml', () {
    test('M1 十个色彩占位符全部替换 + base64 注入', () {
      final html = buildMarkdownPreviewHtml(
        template,
        '# 标题\n\n中文内容 **加粗**',
      );
      expect(html.contains('{{'), isFalse, reason: '所有占位符应被替换');
      expect(html.contains('{{MARKDOWN_BASE64}}'), isFalse);
      // markdown base64 注入可解回
      final md = RegExp(r'data-md="([^"]+)"').firstMatch(html)!.group(1)!;
      expect(utf8.decode(base64Decode(md)), '# 标题\n\n中文内容 **加粗**');
      // 默认色值落地
      expect(html.contains('#FFFFFF'), isTrue);
      expect(html.contains('#6750A4'), isTrue);
    });

    test('M2 自定义暗色主题色', () {
      final html = buildMarkdownPreviewHtml(
        template,
        'x',
        colors: const MarkdownPreviewColors(background: '#000000'),
      );
      expect(html.contains('#000000'), isTrue);
      // 未覆盖的走默认
      expect(html.contains('#6750A4'), isTrue);
    });
  });

  group('P1-28 WebViewContentCache', () {
    late Directory tmp;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('agn_p128_');
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });

    test('C1 store/load 幂等（同内容同 id）+ SHA256 长度', () {
      final id1 = WebViewContentCache.store(tmp, '内容 A');
      final id2 = WebViewContentCache.store(tmp, '内容 A');
      expect(id1, id2, reason: '同内容同 SHA256 id');
      expect(id1.length, WebViewContentCache.hashLength);
      expect(WebViewContentCache.isSha256(id1), isTrue);
      // load 回读
      expect(WebViewContentCache.load(tmp, id1), '内容 A');
      // 不同内容不同 id
      final id3 = WebViewContentCache.store(tmp, '内容 B');
      expect(id3, isNot(id1));
    });

    test('C2 非法 id 防路径穿越（load null）', () {
      expect(WebViewContentCache.load(tmp, ''), isNull);
      expect(WebViewContentCache.load(tmp, '../../etc/passwd'), isNull,
          reason: '非 64 位 hex 拒绝');
      expect(WebViewContentCache.load(tmp, 'Z' * 64), isNull,
          reason: '非 hex 字符拒绝');
      expect(WebViewContentCache.load(tmp, '0' * 63), isNull);
    });

    test('C3 7 天过期清理（旧文件被删，新文件保留）', () {
      // 写两个内容
      final idOld = WebViewContentCache.store(tmp, '旧内容');
      final idNew = WebViewContentCache.store(tmp, '新内容');
      // 把旧内容 mtime 拨到 8 天前
      final dir = Directory('${tmp.path}/${WebViewContentCache.directoryName}');
      File('${dir.path}/$idOld')
          .setLastModifiedSync(DateTime.now().subtract(const Duration(days: 8)));
      // 再写一条触发清理
      WebViewContentCache.store(tmp, '触发清理');
      expect(File('${dir.path}/$idOld').existsSync(), isFalse,
          reason: '8 天前的文件应被清理');
      expect(File('${dir.path}/$idNew').existsSync(), isTrue,
          reason: '新文件不应被清理');
    });
  });
}
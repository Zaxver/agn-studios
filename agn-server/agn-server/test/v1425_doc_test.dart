import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:test/test.dart';

import 'package:agn_server/attachment_cache.dart';
import 'package:agn_server/document_parser.dart';

/// 用 archive 造一个最小 zip（docx/pptx/epub/odt 都是 zip 容器）。
List<int> makeZip(Map<String, String> entries) {
  final arc = Archive();
  entries.forEach((name, content) {
    arc.addFile(ArchiveFile.string(name, content));
  });
  return ZipEncoder().encode(arc);
}

void main() {
  test('documentFormatOf 覆盖支持格式与 unknown', () {
    expect(documentFormatOf('x.pdf'), 'pdf');
    expect(documentFormatOf('x.docx'), 'docx');
    expect(documentFormatOf('x.pptx'), 'pptx');
    expect(documentFormatOf('x.epub'), 'epub');
    expect(documentFormatOf('x.odt'), 'odt');
    expect(documentFormatOf('x.md'), 'md');
    expect(documentFormatOf('x.csv'), 'csv');
    expect(documentFormatOf('a/b/c.yaml'), 'yaml');
    expect(documentFormatOf('x.xyz'), 'unknown');
    expect(documentFormatOf('noext'), 'unknown');
  });

  test('isDocumentFile 覆盖支持/不支持与大小写', () {
    expect(isDocumentFile('x.pdf'), isTrue);
    expect(isDocumentFile('x.PPTX'), isTrue);
    expect(isDocumentFile('x.HTML'), isTrue);
    expect(isDocumentFile('x.png'), isFalse);
    expect(isDocumentFile('x'), isFalse);
  });

  test('txt/md/json/csv 解析且 csv 保留行结构', () {
    expect(parseDocument('a.txt', utf8.encode('hello txt')).text, 'hello txt');
    expect(parseDocument('a.md', utf8.encode('# Title\n\nbody')).text,
        contains('Title'));
    expect(parseDocument('a.json', utf8.encode('{"k": 1}')).text,
        contains('"k"'));
    final csv = parseDocument('a.csv', utf8.encode('a,b\n1,2\n3,4'));
    expect(csv.ok, isTrue);
    expect(csv.text.split('\n').length, 3);
  });

  test('扩展名大小写不敏感', () {
    final r = parseDocument('A.TXT', utf8.encode('upper'));
    expect(r.format, 'txt');
    expect(r.text, 'upper');
  });

  test('html 去标签、移除 script/style、解码实体', () {
    final html = '<html><head><style>.x{color:red}</style>'
        '<script>var a="NOPE";</script></head>'
        '<body><h1>Title</h1>'
        '<p>A &amp; B &lt;tag&gt; &quot;q&quot; &#39;s&#39; &nbsp; end</p>'
        '</body></html>';
    final r = parseDocument('page.html', utf8.encode(html));
    expect(r.ok, isTrue);
    expect(r.error, isNull);
    expect(r.text, contains('Title'));
    expect(r.text, isNot(contains('NOPE')));
    expect(r.text, isNot(contains('color:red')));
    expect(r.text, isNot(contains('<h1>')));
    expect(r.text, contains('A & B <tag>'));
    expect(r.text, contains('"q"'));
  });

  test('xml 去标签', () {
    final r = parseDocument(
        'a.xml', utf8.encode('<root><item>One</item><item>Two</item></root>'));
    expect(r.text, contains('One'));
    expect(r.text, contains('Two'));
    expect(r.text, isNot(contains('<root>')));
  });

  test('docx 抽 <w:t> 并按 </w:p> 换行', () {
    final bytes = makeZip({
      'word/document.xml': '<w:document><w:body>'
          '<w:p><w:r><w:t>第一段</w:t></w:r></w:p>'
          '<w:p><w:r><w:t>第二段</w:t></w:r></w:p>'
          '</w:body></w:document>',
    });
    final r = parseDocument('report.docx', bytes);
    expect(r.ok, isTrue);
    expect(r.format, 'docx');
    expect(r.text, contains('第一段'));
    expect(r.text, contains('第二段'));
    expect(r.text.indexOf('第一段'), lessThan(r.text.indexOf('第二段')));
    expect(r.text, contains('\n'));
  });

  test('pptx 按 slide 数字序且插入页分隔', () {
    final bytes = makeZip({
      'ppt/slides/slide2.xml': '<p:sld><a:t>第二页内容</a:t></p:sld>',
      'ppt/slides/slide1.xml': '<p:sld><a:t>第一页内容</a:t></p:sld>',
    });
    final r = parseDocument('deck.pptx', bytes);
    expect(r.ok, isTrue);
    expect(r.text, contains('--- 第 1 页 ---'));
    expect(r.text, contains('--- 第 2 页 ---'));
    expect(r.text.indexOf('第一页内容'), lessThan(r.text.indexOf('第二页内容')));
  });

  test('epub 多 html 按文件名拼接且排除 nav.xhtml', () {
    final bytes = makeZip({
      'OEBPS/chapter2.xhtml': '<html><body><p>Chapter Two</p></body></html>',
      'OEBPS/chapter1.xhtml': '<html><body><p>Chapter One</p></body></html>',
      'OEBPS/nav.xhtml': '<html><body>SHOULDNOTAPPEAR</body></html>',
    });
    final r = parseDocument('book.epub', bytes);
    expect(r.ok, isTrue);
    expect(r.text, contains('Chapter One'));
    expect(r.text, contains('Chapter Two'));
    expect(r.text, isNot(contains('SHOULDNOTAPPEAR')));
    expect(r.text.indexOf('Chapter One'), lessThan(r.text.indexOf('Chapter Two')));
  });

  test('odt 抽 content.xml 的 <text:p>', () {
    final bytes = makeZip({
      'content.xml': '<office:text>'
          '<text:p>ODT 段落一</text:p><text:p>ODT 段落二</text:p>'
          '</office:text>',
    });
    final r = parseDocument('doc.odt', bytes);
    expect(r.ok, isTrue);
    expect(r.text, contains('ODT 段落一'));
    expect(r.text, contains('ODT 段落二'));
  });

  test('损坏 zip 返回 error 不抛异常', () {
    final broken = utf8.encode('PK\u0003\u0004 this is truncated, not a zip');
    final r = parseDocument('broken.docx', broken);
    expect(r.ok, isFalse);
    expect(r.error, isNotNull);
    expect(r.text, isEmpty);
    final r2 = parseDocument('garbage.docx', List<int>.filled(64, 0xFF));
    expect(r2.ok, isFalse);
    expect(r2.error, isNotNull);
  });

  test('PDF 抽取 (...) Tj 文本', () {
    final bytes = 'BT\n(Hello World) Tj\nET'.codeUnits;
    final r = parseDocument('a.pdf', bytes);
    expect(r.ok, isTrue);
    expect(r.text, contains('Hello World'));
  });

  test('PDF 还原 \\( \\) \\\\ 转义', () {
    final bytes = r'BT (Hello \(World\) \\ end) Tj ET'.codeUnits;
    final r = parseDocument('esc.pdf', bytes);
    expect(r.ok, isTrue);
    expect(r.text, contains('Hello (World)'));
    expect(r.text, contains('end'));
  });

  test('PDF 抽取 [...] TJ 数组片段', () {
    final bytes = r'BT [(Hel) -20 (lo) ( World)] TJ ET'.codeUnits;
    final r = parseDocument('arr.pdf', bytes);
    expect(r.ok, isTrue);
    expect(r.text, contains('Hello World'));
  });

  test('PDF 无可读文本返回明确 error', () {
    final bytes = '%PDF-1.7\n1 0 obj\n<< /Filter /FlateDecode >>\n'
            'stream\n\x00\x01\x02\x03\nendstream\n%%EOF'
        .codeUnits;
    final r = parseDocument('scan.pdf', bytes);
    expect(r.ok, isFalse);
    expect(r.error, contains('扫描件'));
    expect(r.error, contains('视觉模型 OCR'));
  });

  test('不支持格式（二进制）返回 error', () {
    final bin = <int>[
      0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE, 0x00, 0x01, 0xFF, 0xFE,
    ];
    final r = parseDocument('x.xyz', bin);
    expect(r.ok, isFalse);
    expect(r.error, contains('不支持'));
  });

  test('maxChars 截断并追加原文共 N 字标注', () {
    final r = parseDocument('long.txt', utf8.encode('abcdefghij' * 10),
        maxChars: 20);
    expect(r.text, startsWith('abcdefghijabcdefghij'));
    expect(r.text, contains('已截断'));
    expect(r.text, contains('原文共 100 字'));
  });

  test('toVisibleText 成功格式', () {
    final r = parseDocument('a.txt', utf8.encode('hello world'));
    final v = r.toVisibleText();
    expect(v, contains('【文档：a.txt（txt）】'));
    expect(v, contains('hello world'));
    expect(v, contains('共 11 字'));
  });

  test('toVisibleText 失败格式', () {
    const r = ParsedDocument(name: 'x.pdf', format: 'pdf', error: 'boom');
    final v = r.toVisibleText();
    expect(v, contains('【文档解析失败】x.pdf：boom'));
    expect(v, contains('可改用纯文本或让视觉模型识图'));
  });

  test('ocrImagePrompt 含 OCR 要求与用户指令', () {
    final p = ocrImagePrompt('请总结要点');
    expect(p, contains('逐字转录'));
    expect(p, contains('Markdown'));
    expect(p, contains('请总结要点'));
  });

  test('summarizeAttachment 正常/空/截断', () {
    expect(summarizeAttachment('a.txt', ''), '【附件：a.txt】（空文件）');
    expect(summarizeAttachment('a.txt', 'hi'), '【附件：a.txt】\nhi');
    expect(summarizeAttachment('big.txt', 'x' * 100, maxChars: 10),
        '【附件：big.txt】\nxxxxxxxxxx');
  });

  group('AttachmentCache', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('v1425_doc_'));
    tearDown(() {
      try {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('put/read/has/count/totalBytes/cachedPath', () {
      final cache = AttachmentCache(tmp.path);
      expect(cache.has('a.png'), isFalse);
      expect(cache.read('a.png'), isNull);
      final path = cache.put('a.png', [1, 2, 3]);
      expect(path, isNotEmpty);
      expect(path, startsWith(tmp.path));
      expect(path, endsWith('.png'));
      expect(cache.has('a.png'), isTrue);
      expect(cache.read('a.png'), [1, 2, 3]);
      expect(cache.count, 1);
      expect(cache.totalBytes, 3);
    });

    test('同名相同内容跳过、不同内容覆盖（去重）', () {
      final cache = AttachmentCache(tmp.path);
      final p1 = cache.put('a.bin', [1, 2, 3]);
      final p2 = cache.put('a.bin', [1, 2, 3]);
      expect(p2, p1);
      expect(cache.count, 1);
      cache.put('a.bin', [9, 9, 9]);
      expect(cache.read('a.bin'), [9, 9, 9]);
      expect(cache.count, 1);
      expect(cache.totalBytes, 3);
    });

    test('文件名哈希避免路径穿越与非法字符', () {
      final cache = AttachmentCache(tmp.path);
      final path = cache.put('../evil name/../x.dat', [7]);
      expect(path, isNotEmpty);
      expect(path, startsWith('${tmp.path}/'));
      expect(File(path).existsSync(), isTrue);
      expect(cache.read('../evil name/../x.dat'), [7]);
    });

    test('put 自动递归创建不存在的父目录', () {
      final nested = '${tmp.path}/a/b/c';
      final cache = AttachmentCache(nested);
      expect(Directory(nested).existsSync(), isFalse);
      final path = cache.put('f.bin', [4, 5]);
      expect(path, isNotEmpty);
      expect(File(path).existsSync(), isTrue);
      expect(cache.read('f.bin'), [4, 5]);
    });

    test('evict 按阈值删除并返回是否删过', () {
      final cache = AttachmentCache(tmp.path);
      cache.put('a.bin', List.filled(100, 1));
      cache.put('b.bin', List.filled(100, 2));
      cache.put('c.bin', List.filled(100, 3));
      expect(cache.totalBytes, 300);
      expect(cache.evict(maxBytes: 1000), isFalse);
      expect(cache.evict(maxBytes: 50), isTrue);
      expect(cache.totalBytes, lessThanOrEqualTo(50));
    });
  });

  test('attachmentFingerprint 输出 name.length:bytes.length:hex', () {
    expect(attachmentFingerprint('ab', [1, 2, 3]), '2:3:010203');
    expect(attachmentFingerprint('', []), '0:0:');
  });

  test('guessMimeByMagic 覆盖 PNG/JPEG/PDF/ZIP/unknown 等', () {
    expect(guessMimeByMagic([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]),
        'image/png');
    expect(guessMimeByMagic([0xFF, 0xD8, 0xFF, 0xE0]), 'image/jpeg');
    expect(guessMimeByMagic(utf8.encode('GIF89a')), 'image/gif');
    expect(guessMimeByMagic([...utf8.encode('RIFF'), 0, 0, 0, 0,
      ...utf8.encode('WEBP')]), 'image/webp');
    expect(guessMimeByMagic(utf8.encode('BM')), 'image/bmp');
    expect(guessMimeByMagic(utf8.encode('%PDF-1.7')), 'application/pdf');
    expect(guessMimeByMagic([0x50, 0x4B, 0x03, 0x04, 0, 0]),
        'application/zip');
    expect(guessMimeByMagic([1, 2, 3]), 'application/octet-stream');
  });

  test('isImageMime 判断 image/* ', () {
    expect(isImageMime('image/png'), isTrue);
    expect(isImageMime('image/webp'), isTrue);
    expect(isImageMime('application/pdf'), isFalse);
    expect(isImageMime('application/octet-stream'), isFalse);
  });
}

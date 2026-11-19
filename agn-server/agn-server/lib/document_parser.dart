import 'dart:convert';
import 'dart:io' show ZLibDecoder;

import 'package:archive/archive.dart' as ziparc;

// 审计 2026-11 §二.6：zlib 解压用 dart:convert 的 ZLibDecoder（同步 convert），
// 不用 archive 4.x 的异步 API；archive 只用 zip 解析（as ziparc 避免命名冲突）。

/// v1.4.25：文档解析纯函数层。把常见文档附件转成可注入 LLM 上下文的文本。
/// 只依赖 archive（zip 解析）与 dart:convert，绝不抛异常。

const _kPdfNoTextError =
    'PDF 无可抽取文本（扫描件或仅含未映射字体），请用视觉模型 OCR';

const _kFormats = <String>{
  'txt', 'md', 'json', 'csv', 'log', 'yaml', 'yml', 'xml', 'html', 'htm',
  'docx', 'pptx', 'epub', 'odt', 'pdf',
};

class ParsedDocument {
  final String name;
  final String text;
  final String format;
  final String? error;

  const ParsedDocument({
    required this.name,
    required this.format,
    this.text = '',
    this.error,
  });

  bool get ok => error == null;

  String toVisibleText() {
    if (!ok) {
      return '【文档解析失败】$name：$error。可改用纯文本或让视觉模型识图。';
    }
    return '【文档：$name（$format）】\n$text\n（共 ${text.length} 字）';
  }
}

/// 返回小写扩展名（不含点），无扩展名返回 ''。
String _extOf(String name) {
  final base = name.split(RegExp(r'[\\/]')).last;
  final i = base.lastIndexOf('.');
  if (i < 0 || i == base.length - 1) return '';
  return base.substring(i + 1).toLowerCase();
}

/// 返回 'pdf'/'docx'/'pptx'/'epub'/'odt'/'txt'... 或 'unknown'。
String documentFormatOf(String name) {
  final ext = _extOf(name);
  return _kFormats.contains(ext) ? ext : 'unknown';
}

/// 是否为支持的文档扩展名。
bool isDocumentFile(String name) => _kFormats.contains(_extOf(name));

/// 生成给视觉模型的 OCR 提示词，并把 [userInstruction] 附在末尾。
String ocrImagePrompt(String userInstruction) {
  return '请逐字转录图片中的所有文字，不要改写或概括，尽量保留原有排版与段落结构；'
      '若图中含表格，请转换为 Markdown 表格；'
      '若图片中没有可识别文字，请明确说明「图片中未检测到文字」。\n'
      '用户指令：$userInstruction';
}

/// 生成注入上下文的附件摘要。
String summarizeAttachment(String name, String text, {int maxChars = 8000}) {
  if (text.isEmpty) return '【附件：$name】（空文件）';
  final clipped = (maxChars > 0 && text.length > maxChars)
      ? text.substring(0, maxChars)
      : text;
  return '【附件：$name】\n$clipped';
}

/// 解析文档，按扩展名分派。任何异常都转成 [ParsedDocument.error]，绝不抛出。
ParsedDocument parseDocument(String name, List<int> bytes,
    {int maxChars = 20000}) {
  final fmt = documentFormatOf(name);
  try {
    final String raw;
    switch (fmt) {
      case 'html':
      case 'htm':
      case 'xml':
        raw = _htmlToText(utf8.decode(bytes, allowMalformed: true));
        break;
      case 'docx':
        raw = _parseDocx(bytes);
        break;
      case 'pptx':
        raw = _parsePptx(bytes);
        break;
      case 'epub':
        raw = _parseEpub(bytes);
        break;
      case 'odt':
        raw = _parseOdt(bytes);
        break;
      case 'pdf':
        final extracted = _pdfExtract(bytes);
        final probe = _normalize(extracted);
        if (probe.isEmpty || !_looksReadable(probe)) {
          return ParsedDocument(
              name: name, format: fmt, error: _kPdfNoTextError);
        }
        raw = extracted;
        break;
      case 'txt':
      case 'md':
      case 'json':
      case 'csv':
      case 'log':
      case 'yaml':
      case 'yml':
        raw = utf8.decode(bytes, allowMalformed: true);
        break;
      default:
        final text = utf8.decode(bytes, allowMalformed: true);
        if (!_looksReadable(text)) {
          return ParsedDocument(
              name: name, format: 'unknown', error: '不支持的文档格式');
        }
        raw = text;
    }
    final cleaned = _normalize(raw);
    return ParsedDocument(
        name: name, format: fmt, text: _truncate(cleaned, maxChars));
  } catch (e) {
    return ParsedDocument(name: name, format: fmt, error: '解析失败：$e');
  }
}

/// 通用清洗：去控制字符、压缩空白、压缩连续空行、去首尾空白。
String _normalize(String raw) {
  var s = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  s = s.replaceAllMapped(
      RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]'), (_) => ' ');
  s = s.replaceAllMapped(RegExp(r'[ \t]{2,}'), (_) => ' ');
  s = s.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return s.trim();
}

/// 按 [maxChars] 截断并追加截断标注。
String _truncate(String s, int maxChars) {
  if (maxChars <= 0 || s.length <= maxChars) return s;
  return '${s.substring(0, maxChars)}\n…（已截断，原文共 ${s.length} 字）';
}

/// 判断字符串是否像可读文本（替换字符 / 控制字符占比过高则不可读）。
bool _looksReadable(String s) {
  if (s.isEmpty) return true;
  var bad = 0;
  for (final cu in s.codeUnits) {
    if (cu == 0xFFFD) {
      bad++;
    } else if (cu < 0x20 && cu != 0x0A && cu != 0x0D && cu != 0x09) {
      bad++;
    }
  }
  return bad / s.length < 0.1;
}

String _charFromCode(int code) =>
    (code >= 0 && code <= 0x10FFFF) ? String.fromCharCode(code) : '';

/// 解码常见 HTML 实体（&amp; 放最后，避免二次解码）。
String _decodeEntities(String s) {
  return s
      .replaceAll('&nbsp;', ' ')
      .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'),
          (m) => _charFromCode(int.parse(m.group(1)!, radix: 16)))
      .replaceAllMapped(RegExp(r'&#(\d+);'),
          (m) => _charFromCode(int.parse(m.group(1)!)))
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
}

String _stripTags(String s) => s.replaceAll(RegExp(r'<[^>]*>'), '');

/// html/xml → 文本：移除 script/style，块级标签转换行，去标签，解实体。
String _htmlToText(String input) {
  var s = input;
  s = s.replaceAll(
      RegExp(r'<script\b[^>]*>.*?</script>',
          caseSensitive: false, dotAll: true),
      ' ');
  s = s.replaceAll(
      RegExp(r'<style\b[^>]*>.*?</style>',
          caseSensitive: false, dotAll: true),
      ' ');
  s = s.replaceAll(
      RegExp(r'<br\s*/?>|</(?:p|div|li|tr|h[1-6])\s*>',
          caseSensitive: false),
      '\n');
  s = s.replaceAll(RegExp(r'<[^>]*>'), ' ');
  return _decodeEntities(s);
}

ziparc.ArchiveFile? _zipEntry(ziparc.Archive arc, bool Function(String name) test) {
  for (final f in arc.files) {
    if (f.isFile && test(f.name)) return f;
  }
  return null;
}

String _entryText(ziparc.ArchiveFile f) => utf8.decode(f.content, allowMalformed: true);

/// 解码 zip；解不出任何条目视为损坏，抛异常交由外层 catch 转成 error。
ziparc.Archive _decodeZip(List<int> bytes) {
  final arc = ziparc.ZipDecoder().decodeBytes(bytes);
  if (arc.files.isEmpty) throw StateError('zip 无有效条目');
  return arc;
}

/// docx：抽 word/document.xml 的 <w:t>，按 </w:p> 换行。
String _parseDocx(List<int> bytes) {
  final arc = _decodeZip(bytes);
  final doc = _zipEntry(arc,
      (n) => n == 'word/document.xml' || n.endsWith('/word/document.xml'));
  if (doc == null) throw StateError('docx 缺少 word/document.xml');
  final xml = _entryText(doc);
  final paraRe = RegExp(r'<w:p(?:\s[^>]*)?>(.*?)</w:p>',
      dotAll: true, caseSensitive: false);
  final tRe = RegExp(r'<w:t(?:\s[^>]*)?>(.*?)</w:t>',
      dotAll: true, caseSensitive: false);
  final sb = StringBuffer();
  final paras = paraRe.allMatches(xml).toList();
  if (paras.isNotEmpty) {
    for (final p in paras) {
      final parts = tRe
          .allMatches(p.group(1)!)
          .map((m) => _decodeEntities(_stripTags(m.group(1)!)));
      sb.writeln(parts.join());
    }
  } else {
    for (final m in tRe.allMatches(xml)) {
      sb.write(_decodeEntities(_stripTags(m.group(1)!)));
      sb.write(' ');
    }
  }
  return sb.toString();
}

/// pptx：slideN.xml 按数字序，抽 <a:t>，每页用 --- 第 N 页 --- 分隔。
String _parsePptx(List<int> bytes) {
  final arc = _decodeZip(bytes);
  final slideRe =
      RegExp(r'(?:^|/)ppt/slides/slide(\d+)\.xml$', caseSensitive: false);
  final slides = <MapEntry<int, ziparc.ArchiveFile>>[];
  for (final f in arc.files) {
    final m = slideRe.firstMatch(f.name);
    if (m != null && f.isFile) {
      slides.add(MapEntry(int.parse(m.group(1)!), f));
    }
  }
  if (slides.isEmpty) throw StateError('pptx 缺少 slide 条目');
  slides.sort((a, b) => a.key.compareTo(b.key));
  final tRe = RegExp(r'<a:t(?:\s[^>]*)?>(.*?)</a:t>',
      dotAll: true, caseSensitive: false);
  final sb = StringBuffer();
  for (var i = 0; i < slides.length; i++) {
    final xml = _entryText(slides[i].value);
    final parts = tRe
        .allMatches(xml)
        .map((m) => _decodeEntities(_stripTags(m.group(1)!)));
    sb.write('\n--- 第 ${i + 1} 页 ---\n');
    sb.writeln(parts.join(' '));
  }
  return sb.toString();
}

/// epub：*.xhtml/*.html 条目按文件名排序拼接（排除 nav.xhtml / toc.ncx）。
String _parseEpub(List<int> bytes) {
  final arc = _decodeZip(bytes);
  final items = <ziparc.ArchiveFile>[];
  for (final f in arc.files) {
    if (!f.isFile) continue;
    final lower = f.name.toLowerCase();
    if (!(lower.endsWith('.xhtml') ||
        lower.endsWith('.html') ||
        lower.endsWith('.htm'))) {
      continue;
    }
    final base = lower.split('/').last;
    if (base == 'nav.xhtml' || base == 'toc.ncx') continue;
    items.add(f);
  }
  if (items.isEmpty) throw StateError('epub 缺少 html 条目');
  items.sort((a, b) => a.name.compareTo(b.name));
  return items.map((f) => _htmlToText(_entryText(f))).join('\n');
}

/// odt：content.xml 抽 <text:p>/<text:h>。
String _parseOdt(List<int> bytes) {
  final arc = _decodeZip(bytes);
  final entry = _zipEntry(
      arc, (n) => n == 'content.xml' || n.endsWith('/content.xml'));
  if (entry == null) throw StateError('odt 缺少 content.xml');
  final re = RegExp(r'<text:(?:p|h)(?:\s[^>]*)?>(.*?)</text:(?:p|h)>',
      dotAll: true, caseSensitive: false);
  final sb = StringBuffer();
  for (final m in re.allMatches(_entryText(entry))) {
    sb.writeln(_decodeEntities(_stripTags(m.group(1)!)));
  }
  return sb.toString();
}

/// PDF：先按流抽取——FlateDecode（zlib）流解压后与未压缩流一起走
/// BT..ET → Tj/TJ 字符串提取；解压失败/解不出文本再回退全文扫描
/// （零回归：未压缩老式 PDF 路径保持原行为）。
/// 审计 2026-11 §二.6：真实 PDF 内容流几乎全为 FlateDecode 压缩，
/// 纯 dart:io ZLibDecoder 即可解（不引第三方依赖）。
String _pdfExtract(List<int> bytes) {
  final streams = _pdfDecodedStreams(bytes);
  final sb = StringBuffer();
  for (final stream in streams) {
    final text = _pdfTextFromContentStream(stream);
    if (text.isNotEmpty) sb.writeln(text);
  }
  if (sb.isNotEmpty) return sb.toString();
  // 兜底：内容流没抽到字（如未压缩、或对象流里混排）→ 原全文扫描路径。
  return _pdfTextFromContentStream(String.fromCharCodes(bytes));
}

/// 提取 PDF 中所有 stream...endstream 字节段，FlateDecode 的解压后返回，
/// 非 Flate 的原样返回（解码失败静默跳过该段，不抛出）。
List<String> _pdfDecodedStreams(List<int> bytes) {
  final s = String.fromCharCodes(bytes);
  final out = <String>[];
  // 三捕获组：前缀(stream+换行) / 数据 / 后缀(换行+endstream)——
  // 用前缀长度精确定位数据在整体匹配中的起始偏移。
  final re = RegExp(r'(stream\r?\n)(.*?)(\r?\nendstream)', dotAll: true);
  for (final m in re.allMatches(s)) {
    final seg = m.group(2)!;
    final segStart = m.start + m.group(1)!.length;
    // 用字节切（latin1 与字节一一对应，长度一致）
    final segBytes = bytes.sublist(segStart, segStart + seg.length);
    final head = s.substring((segStart - 128).clamp(0, s.length), segStart);
    // 仅对该段前面声明了 FlateDecode 的流尝试 zlib 解压；
    // 其余（含 JPEG/DCTDecode 图片等二进制）直接原样交给正则
    // ——正则只认 BT..ET 文本段，二进制段自然抽不出东西。
    if (head.contains('FlateDecode')) {
      try {
        final inflated = ZLibDecoder().convert(segBytes);
        out.add(String.fromCharCodes(inflated));
        continue;
      } catch (_) {
        // 解压失败（如 zlib 数据被截断）→ 回退原样
      }
    }
    out.add(seg);
  }
  return out;
}

/// 从单个（可能已解压的）内容流字符串中抽 BT..ET 块内文本。
String _pdfTextFromContentStream(String s) {
  final blockRe = RegExp(r'BT(.*?)ET', dotAll: true);
  final opRe = RegExp(
      r'\[([^\]]*)\]\s*TJ|\(((?:\\.|[^\\()])*)\)\s*Tj',
      dotAll: true);
  final strRe = RegExp(r'\(((?:\\.|[^\\()])*)\)', dotAll: true);
  final sb = StringBuffer();
  for (final block in blockRe.allMatches(s)) {
    final pieces = <String>[];
    for (final m in opRe.allMatches(block.group(1)!)) {
      final arr = m.group(1);
      if (arr != null) {
        pieces.add(strRe
            .allMatches(arr)
            .map((x) => _pdfUnescape(x.group(1)!))
            .join());
      } else {
        final single = m.group(2);
        if (single != null) pieces.add(_pdfUnescape(single));
      }
    }
    if (pieces.isNotEmpty) sb.writeln(pieces.join(' '));
  }
  return sb.toString();
}

/// 还原 PDF 字符串转义：\( \) \\ \n \r \t \b \f 与八进制 \ddd。
String _pdfUnescape(String s) {
  final sb = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c != r'\' || i == s.length - 1) {
      sb.write(c);
      continue;
    }
    final n = s[i + 1];
    switch (n) {
      case 'n':
        sb.write('\n');
        i++;
        break;
      case 'r':
        sb.write('\r');
        i++;
        break;
      case 't':
        sb.write('\t');
        i++;
        break;
      case 'b':
        sb.write('\b');
        i++;
        break;
      case 'f':
        sb.write('\f');
        i++;
        break;
      case '(':
      case ')':
      case r'\':
        sb.write(n);
        i++;
        break;
      default:
        final code = n.codeUnitAt(0);
        if (code >= 0x30 && code <= 0x37) {
          final oct = StringBuffer();
          var j = i + 1;
          while (j < s.length &&
              oct.length < 3 &&
              s.codeUnitAt(j) >= 0x30 &&
              s.codeUnitAt(j) <= 0x37) {
            oct.write(s[j]);
            j++;
          }
          sb.write(_charFromCode(int.parse(oct.toString(), radix: 8)));
          i = j - 1;
        } else {
          sb.write(c);
        }
    }
  }
  return sb.toString();
}

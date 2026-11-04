/// v1.4.7：纯 Dart 的 tar.gz 流式解压器（替代系统 tar）。
///
/// 背景（验收实测）：Android toybox tar 解压 Ubuntu rootfs 时对
/// 绝对符号链接（var/lock -> /run/lock、/etc/alternatives 链）、
/// 硬链接（perl5.38.2 -> perl）、特殊文件大量报错
/// （"not under '...'" / "can't link ..." / "Unexpected file type"），
/// 整包以 exit 1 失败。自实现解压彻底绕开系统 tar 的行为差异：
///
/// - 符号链接：一律照建（绝对目标也合法，运行时由 proot/chroot 解释）
/// - 硬链接：Dart 无硬链接 API → 降级为复制源文件；源未提取的挂起最后补
/// - 字符/块设备、FIFO：跳过（rootfs 运行时不需要）
/// - 支持 ustar prefix、GNU longname/longlink（L/K）、PAX 扩展头（x/g）
/// - zip-slip 防护：条目路径必须落在解压目录内
///
/// 流式处理（gzip 解码 + 分块读写），内存占用与归档总大小无关。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 解压 [archivePath]（tar.gz）到 [destDir]。
/// [onProgress]：0~1（按已读压缩字节 / 压缩文件总大小近似）。
Future<void> extractTarGz(
  String archivePath,
  String destDir, {
  void Function(double progress)? onProgress,
}) async {
  final dest = _normalizePath(Directory(destDir).absolute.path);
  await Directory(dest).create(recursive: true);
  final pendingHardlinks = <(String, String, String)>[]; // (linkRel, srcAbs, dstAbs)

  var raw = 0;
  final total = await File(archivePath).length();
  final src = File(archivePath).openRead().map((chunk) {
    raw += chunk.length;
    if (total > 0 && onProgress != null) onProgress(raw / total);
    return chunk;
  });
  final bytes = GZipCodec().decoder.bind(src);
  final reader = _BlockReader(bytes);

  String? longName; // GNU 'L'
  String? longLink; // GNU 'K'
  Map<String, String>? pax; // PAX 'x'（path/linkpath 覆盖）

  while (true) {
    final header = await reader.readBlock();
    if (header == null) break; // EOF
    if (_isZeroBlock(header)) break; // 归档结束（全零块）

    final size = _octal(header, 124, 12);
    final typeFlag = header[156] == 0 ? 0x30 : header[156]; // 缺省按普通文件
    final type = String.fromCharCode(typeFlag);

    // —— 元数据条目（不产生实体）——
    if (type == 'L') {
      longName = _fieldString(await _collect(reader, size));
    } else if (type == 'K') {
      longLink = _fieldString(await _collect(reader, size));
    } else if (type == 'x') {
      pax = _parsePax(await _collect(reader, size));
    } else if (type == 'g' || type == 'S') {
      await _consume(reader, size); // 全局头 / sparse：跳过
    } else {
      // —— 实体条目 ——
      var name = longName ?? _fieldString(header.sublist(0, 100));
      final prefix = _fieldString(header.sublist(345, 500));
      if (longName == null && prefix.isNotEmpty) name = '$prefix/$name';
      if (pax?.containsKey('path') == true) name = pax!['path']!;
      var link = longLink ?? _fieldString(header.sublist(157, 257));
      if (pax?.containsKey('linkpath') == true) link = pax!['linkpath']!;

      if (name.isEmpty || name == '.') {
        await _consume(reader, size);
      } else {
        final abs = _safeJoin(dest, name);
        switch (type) {
          case '5': // 目录
            await Directory(abs).create(recursive: true);
            await _consume(reader, size); // 旧式目录可能带数据区
          case '2': // 符号链接（绝对/相对目标都照建）
            await Directory(_dirOf(abs)).create(recursive: true);
            await _clearPath(abs);
            await Link(abs).create(link);
          case '1': // 硬链接 → 降级复制
            final srcAbs = _safeJoin(dest, link);
            final dstAbs = abs;
            final sf = File(srcAbs);
            if (sf.existsSync()) {
              await Directory(_dirOf(dstAbs)).create(recursive: true);
              await _clearPath(dstAbs);
              try {
                await sf.copy(dstAbs);
              } catch (_) {
                pendingHardlinks.add((link, srcAbs, dstAbs));
              }
            } else {
              pendingHardlinks.add((link, srcAbs, dstAbs));
            }
          case '0': // 普通文件
            await _writeFile(reader, abs, size);
          default: // 字符/块设备、FIFO 等：跳过（rootfs 运行时不需要）
            await _consume(reader, size);
        }
      }
      longName = null;
      longLink = null;
      pax = null;
    }
  }

  // 第二遍：前向引用的硬链接（源在链接之后才出现）
  for (final (_, srcAbs, dstAbs) in pendingHardlinks) {
    final sf = File(srcAbs);
    if (!sf.existsSync()) continue; // 源也不存在 → 放弃该条（不影响整体）
    await Directory(_dirOf(dstAbs)).create(recursive: true);
    await _clearPath(dstAbs);
    try {
      await sf.copy(dstAbs);
    } catch (_) {}
  }
}

// ============ 基础设施 ============

/// 把数据区按 1MB 分块交给 [onChunk]，最后消费 512 对齐 padding。
Future<void> _consume(_BlockReader r, int size,
    {void Function(Uint8List chunk)? onChunk}) async {
  final pad = (512 - (size % 512)) % 512;
  var left = size;
  while (left > 0) {
    final n = left > (1 << 20) ? (1 << 20) : left;
    final chunk = await r.readRaw(n);
    if (chunk == null) throw Exception('tar 归档截断（数据区不完整）');
    if (onChunk != null) onChunk(chunk);
    left -= n;
  }
  if (pad > 0) await r.readRaw(pad);
}

/// 小条目（长名/长链接/PAX 头）整读。
Future<Uint8List> _collect(_BlockReader r, int size) async {
  final out = BytesBuilder(copy: false);
  await _consume(r, size, onChunk: out.add);
  return out.takeBytes();
}

Future<void> _writeFile(_BlockReader r, String abs, int size) async {
  await Directory(_dirOf(abs)).create(recursive: true);
  await _clearPath(abs);
  final f = File(abs);
  if (size == 0) {
    await f.create();
    return;
  }
  final sink = f.openWrite();
  try {
    await _consume(r, size, onChunk: sink.add);
    await sink.flush();
    await sink.close();
  } catch (e) {
    await sink.close().catchError((_) {});
    rethrow;
  }
}

/// 已存在条目先清掉（重装覆盖旧文件；symlink 不被 follow）。
Future<void> _clearPath(String p) async {
  final t = FileSystemEntity.typeSync(p, followLinks: false);
  if (t == FileSystemEntityType.notFound) return;
  try {
    switch (t) {
      case FileSystemEntityType.directory:
        await Directory(p).delete(recursive: true);
      case FileSystemEntityType.link:
        await Link(p).delete(); // 只删链接本身
      default:
        await File(p).delete();
    }
  } catch (_) {}
}

/// 拼接并做 zip-slip 防护：条目路径必须落在 dest 内。
/// 合法的顶层条目（'.'、'./'）返回 dest 本身。
String _safeJoin(String dest, String entry) {
  var p = entry.replaceAll('\\', '/');
  while (p.startsWith('/')) {
    p = p.substring(1); // 绝对条目相对化
  }
  final out = <String>[];
  var escapes = 0;
  for (final seg in p.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (out.isNotEmpty) {
        out.removeLast();
      } else {
        escapes++; // 越出解压根目录
      }
      continue;
    }
    out.add(seg);
  }
  if (escapes > 0) {
    throw Exception('tar 条目越界（zip-slip 防护）: $entry');
  }
  return out.isEmpty ? dest : '$dest/${out.join('/')}';
}

String _dirOf(String p) {
  final i = p.lastIndexOf('/');
  return i <= 0 ? '/' : p.substring(0, i);
}

/// 规范化解压根目录（清除多余分隔符与 ..）。
String _normalizePath(String p) {
  final isAbs = p.startsWith('/');
  final out = <String>[];
  for (final seg in p.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (out.isNotEmpty) out.removeLast();
      continue;
    }
    out.add(seg);
  }
  return (isAbs ? '/' : '') + out.join('/');
}

bool _isZeroBlock(Uint8List b) {
  for (final v in b) {
    if (v != 0) return false;
  }
  return true;
}

/// NUL 结尾的字段字符串（trim 兼容尾随空格填充）。
String _fieldString(List<int> b) {
  var end = 0;
  while (end < b.length && b[end] != 0) {
    end++;
  }
  return utf8.decode(b.sublist(0, end), allowMalformed: true).trim();
}

/// 八进制字段（含 GNU base-256 大数扩展）。
int _octal(Uint8List header, int off, int len) {
  final b = header.sublist(off, off + len);
  if (b.isNotEmpty && (b[0] & 0x80) != 0) {
    var v = 0;
    for (var i = 0; i < b.length; i++) {
      v = (v << 8) | (i == 0 ? b[i] & 0x7f : b[i]);
    }
    return v;
  }
  var s = '';
  for (final c in b) {
    if (c == 0 || c == 0x20) break;
    s += String.fromCharCode(c);
  }
  if (s.isEmpty) return 0;
  return int.tryParse(s, radix: 8) ?? 0;
}

/// PAX 扩展头："%d key=value\n" 记录序列。
Map<String, String> _parsePax(Uint8List data) {
  final out = <String, String>{};
  var i = 0;
  while (i < data.length) {
    var j = i;
    while (j < data.length && data[j] != 0x20) {
      j++;
    }
    if (j >= data.length) break;
    final len = int.tryParse(String.fromCharCodes(data.sublist(i, j))) ?? 0;
    if (len <= 0 || i + len > data.length) break;
    final rec =
        utf8.decode(data.sublist(j + 1, i + len - 1), allowMalformed: true);
    final eq = rec.indexOf('=');
    if (eq > 0) out[rec.substring(0, eq)] = rec.substring(eq + 1);
    i += len;
  }
  return out;
}

/// 从字节流中按需读取任意长度（内部缓冲跨块拼接）。
class _BlockReader {
  _BlockReader(this._src);

  final Stream<List<int>> _src;
  StreamIterator<List<int>>? _it;
  Uint8List _buf = Uint8List(0);
  int _pos = 0;

  Future<_fillResult> _fill() async {
    _it ??= StreamIterator(_src);
    if (!await _it!.moveNext()) return _fillResult.eof;
    final rest = _pos == 0 ? _buf : Uint8List.sublistView(_buf, _pos);
    final cur = _it!.current;
    final merged = Uint8List(rest.length + cur.length);
    merged.setAll(0, rest);
    merged.setAll(rest.length, cur);
    _buf = merged;
    _pos = 0;
    return _fillResult.more;
  }

  /// 恰好读 [n] 字节；流耗尽返回 null（n==0 时返回空）。
  Future<Uint8List?> readRaw(int n) async {
    if (n == 0) return Uint8List(0);
    while (_buf.length - _pos < n) {
      if (await _fill() == _fillResult.eof) {
        // 数据不足：归档截断
        if (_buf.length - _pos == 0) return null;
        throw Exception('tar 归档截断（数据区不完整）');
      }
    }
    final out = Uint8List.sublistView(_buf, _pos, _pos + n);
    _pos += n;
    // 防 buffer 无限增长
    if (_pos > (1 << 20)) {
      _buf = Uint8List.sublistView(_buf, _pos);
      _pos = 0;
    }
    return out;
  }

  /// 读一个 512 字节 header 块；EOF / 全零块返回 null。
  Future<Uint8List?> readBlock() async {
    final b = await readRaw(512);
    if (b == null) return null;
    if (_isZeroBlock(b)) return null;
    return b;
  }
}

enum _fillResult { more, eof }

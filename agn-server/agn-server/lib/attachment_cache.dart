import 'dart:convert';
import 'dart:io';

/// v1.4.25：附件本地缓存纯函数层。用稳定哈希做文件名，避免路径穿越与非法字符。
/// 所有 IO 异常都被吞掉（返回空串 / null / false），绝不抛。

/// FNV-1a 64 位（BigInt 实现，纯 Dart、无溢出歧义），返回 16 位十六进制。
String _hashHex(String input) {
  final mask = (BigInt.one << 64) - BigInt.one;
  final prime = BigInt.parse('100000001b3', radix: 16);
  var hash = BigInt.parse('cbf29ce484222325', radix: 16);
  for (final b in utf8.encode(input)) {
    hash = ((hash ^ BigInt.from(b)) * prime) & mask;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

String _extOf(String name) {
  final base = name.split(RegExp(r'[\\/]')).last;
  final i = base.lastIndexOf('.');
  if (i < 0 || i == base.length - 1) return 'bin';
  final ext = base.substring(i + 1).toLowerCase();
  return RegExp(r'^[a-z0-9]{1,8}$').hasMatch(ext) ? ext : 'bin';
}

String _join(String dir, String file) =>
    (dir.endsWith('/') || dir.endsWith('\\')) ? '$dir$file' : '$dir/$file';

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class AttachmentCache {
  AttachmentCache(String cacheDir) : _dir = cacheDir;

  final String _dir;

  String get dir => _dir;

  /// 返回 <cacheDir>/<hash(name)>.<ext>，不检查文件是否存在。
  String cachedPath(String name) => _join(dir, '${_hashHex(name)}.${_extOf(name)}');

  bool has(String name) {
    try {
      return File(cachedPath(name)).existsSync();
    } catch (_) {
      return false;
    }
  }

  /// 写文件；已存在且字节相同则跳过。返回路径，异常返回空串。
  String put(String name, List<int> bytes) {
    try {
      final path = cachedPath(name);
      final file = File(path);
      if (file.existsSync() && _sameBytes(file.readAsBytesSync(), bytes)) {
        return path;
      }
      final parent = file.parent;
      if (!parent.existsSync()) parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes, flush: true);
      return path;
    } catch (_) {
      return '';
    }
  }

  List<int>? read(String name) {
    try {
      final file = File(cachedPath(name));
      if (!file.existsSync()) return null;
      return file.readAsBytesSync();
    } catch (_) {
      return null;
    }
  }

  /// 目录总大小超 [maxBytes] 时，按最后修改时间从旧到新删除，直到不再超标。
  /// 返回是否删过文件。
  bool evict({int maxBytes = 64 * 1024 * 1024}) {
    try {
      final files = _files();
      files.sort((a, b) {
        try {
          return a.lastModifiedSync().compareTo(b.lastModifiedSync());
        } catch (_) {
          return 0;
        }
      });
      var total = 0;
      for (final f in files) {
        try {
          total += f.lengthSync();
        } catch (_) {}
      }
      if (total <= maxBytes) return false;
      var removed = false;
      for (final f in files) {
        if (total <= maxBytes) break;
        try {
          final len = f.lengthSync();
          f.deleteSync();
          total -= len;
          removed = true;
        } catch (_) {}
      }
      return removed;
    } catch (_) {
      return false;
    }
  }

  int get count => _files().length;

  int get totalBytes {
    var total = 0;
    for (final f in _files()) {
      try {
        total += f.lengthSync();
      } catch (_) {}
    }
    return total;
  }

  List<File> _files() {
    try {
      final d = Directory(dir);
      if (!d.existsSync()) return <File>[];
      return d.listSync().whereType<File>().toList();
    } catch (_) {
      return <File>[];
    }
  }
}

/// 轻量去重指纹：'<name.length>:<bytes.length>:<前 16 字节 hex>'。
String attachmentFingerprint(String name, List<int> bytes) {
  final take = bytes.length < 16 ? bytes.length : 16;
  final hex = StringBuffer();
  for (var i = 0; i < take; i++) {
    hex.write(bytes[i].toRadixString(16).padLeft(2, '0'));
  }
  return '${name.length}:${bytes.length}:$hex';
}

/// 按文件魔数判断 MIME。
String guessMimeByMagic(List<int> bytes) {
  bool has(int off, List<int> sig) {
    if (bytes.length < off + sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (bytes[off + i] != sig[i]) return false;
    }
    return true;
  }

  bool ascii(int off, String s) => has(off, s.codeUnits);

  if (has(0, [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (has(0, [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (ascii(0, 'GIF8')) return 'image/gif';
  if (ascii(0, 'RIFF') && ascii(8, 'WEBP')) return 'image/webp';
  if (ascii(0, 'BM')) return 'image/bmp';
  if (ascii(0, '%PDF')) return 'application/pdf';
  if (has(0, [0x50, 0x4B, 0x03, 0x04])) return 'application/zip';
  return 'application/octet-stream';
}

bool isImageMime(String mime) => mime.startsWith('image/');

/// AGN Server —— API Key 落盘轻量保护（v1.4.22）
///
/// 用户明确「key 加密随便弄一下就行」，因此这里刻意保持轻量：
///
/// **强度边界（如实标注，不做安全承诺）**
/// - 这是**轻量混淆**，目标是让 `agn_data.json`、备份文件、误传的文件里
///   不再出现一眼可见的 `sk-xxxx` 明文 Key。
/// - **不是密码学安全加密**：salt 与算法都在 App 内、纯 Dart、不接 Android
///   Keystore，能被逆向还原。自用场景足够，不等同于系统级密钥保护。
/// - 只在**落盘瞬间**加密；`Store` 内存中 `keys[i]['realKey']` 始终是明文，
///   因此 `llm.dart` / `api.dart` / 网关等所有业务代码零改动。
/// - 密文带 `enc:v1:` 前缀；老版本写入的明文 Key 读入时原样返回（平滑升级），
///   下一次 `flush()` 自动转成密文。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

class KeyCipher {
  static const String prefix = 'enc:v1:';
  static const int _tag = 0xA67C;
  static const String _magic = 'AGN-Keys-v1';

  /// 每个数据文件独立随机盐，随 JSON 一起落盘（备份/迁移时不会丢）。
  final List<int> salt;

  KeyCipher(List<int> salt) : salt = List<int>.unmodifiable(salt);

  factory KeyCipher.fresh() {
    final r = Random.secure();
    return KeyCipher(List<int>.generate(16, (_) => r.nextInt(256)));
  }

  /// 从 JSON 的 `vault` 字段恢复；老文件没有该字段（或字段损坏）时新建盐，
  /// 老明文 Key 仍可正常读取。
  factory KeyCipher.fromJson(Object? vault) {
    if (vault is Map && vault['salt'] is String) {
      try {
        final s = base64Decode(vault['salt'] as String);
        if (s.isNotEmpty) return KeyCipher(s);
      } catch (_) {
        // 落到 fresh：损坏的 vault 不该让整个数据文件加载失败
      }
    }
    return KeyCipher.fresh();
  }

  Map<String, dynamic> toJson() => {'v': 1, 'salt': base64Encode(salt)};

  static bool isSealed(String s) => s.startsWith(prefix);

  int get _seed {
    var h = 0x9E3779B9;
    for (final b in salt) {
      h = ((h ^ b) * 16777619) & 0xFFFFFFFF;
    }
    for (final c in _magic.codeUnits) {
      h = ((h ^ c) * 16777619) & 0xFFFFFFFF;
    }
    return h == 0 ? 0x6D2B79F5 : h;
  }

  /// xorshift32 生成与明文等长的密钥流（仅用于混淆，非 CSPRNG 承诺）。
  Uint8List _stream(int n) {
    var x = _seed;
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) {
      x = (x ^ ((x << 13) & 0xFFFFFFFF)) & 0xFFFFFFFF;
      x = (x ^ (x >>> 17)) & 0xFFFFFFFF;
      x = (x ^ ((x << 5) & 0xFFFFFFFF)) & 0xFFFFFFFF;
      out[i] = x & 0xFF;
    }
    return out;
  }

  /// 布局：`prefix + base64( XOR([len_hi,len_lo,tag_hi,tag_lo, ...utf8], ks) )`
  /// 头部长度与固定 tag 用于 `open()` 自检，避免用错盐时解出乱码冒充 Key。
  String seal(String plain) {
    if (plain.isEmpty || isSealed(plain)) return plain;
    final src = utf8.encode(plain);
    if (src.length > 0xFFFF) return plain; // Key 不会这么长，超长不处理
    final total = 4 + src.length;
    final ks = _stream(total);
    final out = Uint8List(total);
    final head = <int>[
      (src.length >> 8) & 0xFF,
      src.length & 0xFF,
      (_tag >> 8) & 0xFF,
      _tag & 0xFF,
    ];
    for (var i = 0; i < total; i++) {
      out[i] = (i < 4 ? head[i] : src[i - 4]) ^ ks[i];
    }
    return prefix + base64Encode(out);
  }

  /// 非密文（老明文）或任何异常/篡改一律**原样返回**：
  /// 不抛异常、不产生乱码 Key，保证「会话数据第一重要」不被加密逻辑破坏。
  String open(String stored) {
    if (!isSealed(stored)) return stored;
    try {
      final raw = base64Decode(stored.substring(prefix.length));
      if (raw.length < 4) return stored;
      final ks = _stream(raw.length);
      final dec = Uint8List(raw.length);
      for (var i = 0; i < raw.length; i++) {
        dec[i] = raw[i] ^ ks[i];
      }
      final len = (dec[0] << 8) | dec[1];
      final tag = (dec[2] << 8) | dec[3];
      if (tag != _tag || len != raw.length - 4) return stored;
      return utf8.decode(dec.sublist(4));
    } catch (_) {
      return stored;
    }
  }
}

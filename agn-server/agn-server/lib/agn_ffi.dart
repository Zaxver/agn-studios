/// AGN v1.4.27 —— Rust 核心层（agn-core）的 Dart FFI 封装（方案 B）。
///
/// 设计红线（对应《AGN-路线转向-完整待办清单》G2「不卡顿」/ G4「别修坏」）：
///  1. **UI isolate 不碰 FFI**：只有后端 isolate 里的热路径（token 估算 / SSE 归并 /
///     摘要 / 指纹）调用，全部是同步、无锁、微秒级的纯计算，不阻塞渲染。
///  2. **优雅降级**：`.so` 不存在、ABI 不匹配、或任何一次调用抛异常 → 立刻永久降级为
///     纯 Dart 实现，绝不把 FFI 异常抛给业务层，绝不因为 Rust 缺失导致应用打不开。
///  3. ABI 版本不匹配时拒绝使用（避免结构体布局不一致的未定义行为）。
library agn_ffi;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show File, Platform;

import 'package:crypto/crypto.dart' as crypto;
import 'package:ffi/ffi.dart';
import 'version.dart';

// ---------------------------------------------------------------- native 签名

typedef _VersionC = Pointer<Utf8> Function();
typedef _VersionD = Pointer<Utf8> Function();
typedef _AbiC = Uint32 Function();
typedef _AbiD = int Function();
typedef _U64StrC = Uint64 Function(Pointer<Utf8>);
typedef _U64StrD = int Function(Pointer<Utf8>);
typedef _U32StrC = Uint32 Function(Pointer<Utf8>);
typedef _U32StrD = int Function(Pointer<Utf8>);
typedef _StrStrC = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _StrStrD = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _StrStr2C = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _StrStr2D = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _StrVoidC = Pointer<Utf8> Function();
typedef _StrVoidD = Pointer<Utf8> Function();
typedef _BenchC = Uint64 Function(Pointer<Utf8>, Uint64);
typedef _BenchD = int Function(Pointer<Utf8>, int);
typedef _FreeC = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
// v1.4.28 追加：agn_qr_matrix(const char* text, int ecc) -> char* (JSON)
typedef _QrC = Pointer<Utf8> Function(Pointer<Utf8>, Int32);
typedef _QrD = Pointer<Utf8> Function(Pointer<Utf8>, int);
// v1.4.29 追加：统一原生原语分派
//   char* agn_native_dispatch(const char* op, const char* payload_json);
//   char* agn_native_ops(void);
typedef _NativeDispatchC = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _NativeDispatchD = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _NativeOpsC = Pointer<Utf8> Function();
typedef _NativeOpsD = Pointer<Utf8> Function();

/// Rust 核心层入口。单例，进程内只 dlopen 一次。
class AgnCore {
  AgnCore._internal();

  static final AgnCore instance = AgnCore._internal().._init();

  /// 测试 / 冒烟用：显式绑定一个已打开的库，覆盖真实 Rust 路径。
  factory AgnCore.withLibrary(DynamicLibrary lib) {
    final c = AgnCore._internal();
    c._bind(lib);
    return c;
  }

  static const int expectedAbi = 1;

  DynamicLibrary? _lib;
  bool _available = false;
  bool _disabled = false;
  int _abi = 0;
  String _version = 'unavailable';
  String? _loadError;
  String? _fallbackReason;

  _VersionD? _versionFn;
  _AbiD? _abiFn;
  _U64StrD? _tokenFn;
  _StrStrD? _sseFn;
  _StrStrD? _shaFn;
  _StrStr2D? _hmacFn;
  _StrStrD? _b64EncFn;
  _StrStrD? _b64DecFn;
  _StrStrD? _fnvFn;
  _U32StrD? _crcFn;
  _StrVoidD? _healthFn;
  _StrVoidD? _errFn;
  _BenchD? _benchFn;
  _FreeD? _freeFn;

  bool get available => _available && !_disabled;
  int get abiVersion => _abi;
  String get version => _version;
  String? get loadError => _loadError;
  String? get fallbackReason => _fallbackReason;

  void _init() {
    try {
      final lib = _openLibrary();
      if (lib == null) {
        _loadError = 'libagn_core.so 未找到';
        _fallbackReason = _loadError;
        return;
      }
      _bind(lib);
    } catch (e) {
      _loadError = 'FFI 初始化异常：$e';
      _fallbackReason = _loadError;
      _disabled = true;
    }
  }

  void _bind(DynamicLibrary lib) {
    try {
      _lib = lib;
      _freeFn = lib.lookupFunction<_FreeC, _FreeD>('agn_string_free');
      _versionFn = lib.lookupFunction<_VersionC, _VersionD>('agn_version');
      _abiFn = lib.lookupFunction<_AbiC, _AbiD>('agn_abi_version');
      _tokenFn = lib.lookupFunction<_U64StrC, _U64StrD>('agn_token_estimate');
      _sseFn = lib.lookupFunction<_StrStrC, _StrStrD>('agn_sse_collect');
      _shaFn = lib.lookupFunction<_StrStrC, _StrStrD>('agn_sha256_hex');
      _hmacFn = lib.lookupFunction<_StrStr2C, _StrStr2D>('agn_hmac_sha256_hex');
      _b64EncFn = lib.lookupFunction<_StrStrC, _StrStrD>('agn_base64_encode');
      _b64DecFn = lib.lookupFunction<_StrStrC, _StrStrD>('agn_base64_decode');
      _fnvFn = lib.lookupFunction<_StrStrC, _StrStrD>('agn_fnv1a64_hex');
      _crcFn = lib.lookupFunction<_U32StrC, _U32StrD>('agn_crc32');
      _healthFn = lib.lookupFunction<_StrVoidC, _StrVoidD>('agn_health_json');
      _errFn = lib.lookupFunction<_StrVoidC, _StrVoidD>('agn_last_error');
      _benchFn = lib.lookupFunction<_BenchC, _BenchD>('agn_bench');

      _abi = _abiFn!();
      if (_abi != expectedAbi) {
        _loadError = 'ABI 不匹配：期望 $expectedAbi，实际 $_abi（拒绝加载以避免未定义行为）';
        _fallbackReason = _loadError;
        _disabled = true;
        return;
      }
      _version = _take(_versionFn!());
      _available = true;
    } catch (e) {
      _loadError = 'FFI 初始化异常：$e';
      _fallbackReason = _loadError;
      _disabled = true;
    }
  }

  DynamicLibrary? _openLibrary() {
    final candidates = <String>[];
    final env = Platform.environment['AGN_CORE_LIB'];
    if (env != null && env.isNotEmpty) candidates.add(env);
    try {
      final dir = File(Platform.resolvedExecutable).parent.path;
      candidates.add('$dir/libagn_core.so');
      candidates.add('$dir/lib/libagn_core.so');
    } catch (_) {
      // resolvedExecutable 在部分平台不可用，忽略
    }
    candidates.addAll(<String>['libagn_core.so', './libagn_core.so']);
    for (final path in candidates) {
      try {
        return DynamicLibrary.open(path);
      } catch (_) {
        // 继续尝试下一个候选
      }
    }
    return null;
  }

  /// 任何一次运行期异常都永久降级，避免反复抛错拖慢主循环。
  void _degrade(Object e) {
    _disabled = true;
    _fallbackReason = '运行期异常：$e';
  }

  Pointer<Utf8> _native(String s) => s.toNativeUtf8();

  String _take(Pointer<Utf8> p) {
    if (p == nullptr) {
      final fn = _errFn;
      if (fn != null) {
        try {
          final e = fn();
          if (e != nullptr) {
            final msg = e.toDartString();
            _freeFn?.call(e);
            if (msg.isNotEmpty) _fallbackReason = msg;
          }
        } catch (_) {}
      }
      return '';
    }
    try {
      return p.toDartString();
    } finally {
      _freeFn?.call(p);
    }
  }

  // ------------------------------------------------------------ 公开能力

  /// 中英混合 token 估算。
  int tokenEstimate(String text) {
    if (!available) return _dartTokenEstimate(text);
    final p = _native(text);
    try {
      return _tokenFn!.call(p);
    } catch (e) {
      _degrade(e);
      return _dartTokenEstimate(text);
    } finally {
      calloc.free(p);
    }
  }

  /// 归并 SSE 多行为结构化 JSON Map。
  Map<String, dynamic> sseCollect(String sse) {
    if (!available) return _dartSseCollect(sse);
    final p = _native(sse);
    try {
      final j = _take(_sseFn!.call(p));
      if (j.isEmpty) return _dartSseCollect(sse);
      final v = jsonDecode(j);
      return v is Map<String, dynamic> ? v : _dartSseCollect(sse);
    } catch (e) {
      _degrade(e);
      return _dartSseCollect(sse);
    } finally {
      calloc.free(p);
    }
  }

  String sha256Hex(String text) {
    if (!available) return _dartSha256Hex(text);
    final p = _native(text);
    try {
      final v = _take(_shaFn!.call(p));
      return v.isEmpty ? _dartSha256Hex(text) : v;
    } catch (e) {
      _degrade(e);
      return _dartSha256Hex(text);
    } finally {
      calloc.free(p);
    }
  }

  String hmacSha256Hex(String key, String msg) {
    if (!available) return _dartHmacSha256Hex(key, msg);
    final k = _native(key);
    final m = _native(msg);
    try {
      final v = _take(_hmacFn!.call(k, m));
      return v.isEmpty ? _dartHmacSha256Hex(key, msg) : v;
    } catch (e) {
      _degrade(e);
      return _dartHmacSha256Hex(key, msg);
    } finally {
      calloc.free(k);
      calloc.free(m);
    }
  }

  String base64EncodeUtf8(String text) {
    if (!available) return base64.encode(utf8.encode(text));
    final p = _native(text);
    try {
      final v = _take(_b64EncFn!.call(p));
      return v.isEmpty ? base64.encode(utf8.encode(text)) : v;
    } catch (e) {
      _degrade(e);
      return base64.encode(utf8.encode(text));
    } finally {
      calloc.free(p);
    }
  }

  String? base64DecodeUtf8(String encoded) {
    if (!available) {
      try {
        return utf8.decode(base64.decode(encoded));
      } catch (_) {
        return null;
      }
    }
    final p = _native(encoded);
    try {
      final j = _take(_b64DecFn!.call(p));
      if (j.isEmpty) return null;
      final v = jsonDecode(j);
      if (v is Map && v['ok'] == true && v['utf8'] is String) {
        return v['utf8'] as String;
      }
      return null;
    } catch (e) {
      _degrade(e);
      try {
        return utf8.decode(base64.decode(encoded));
      } catch (_) {
        return null;
      }
    } finally {
      calloc.free(p);
    }
  }

  String fnv1a64Hex(String text) {
    if (!available) return _dartFnv1a64Hex(text);
    final p = _native(text);
    try {
      final v = _take(_fnvFn!.call(p));
      return v.isEmpty ? _dartFnv1a64Hex(text) : v;
    } catch (e) {
      _degrade(e);
      return _dartFnv1a64Hex(text);
    } finally {
      calloc.free(p);
    }
  }

  int crc32(String text) {
    if (!available) return _dartCrc32(text);
    final p = _native(text);
    try {
      return _crcFn!.call(p);
    } catch (e) {
      _degrade(e);
      return _dartCrc32(text);
    } finally {
      calloc.free(p);
    }
  }

  /// 引擎健康信息（供 `/api/rust` 与启动日志）。
  Map<String, dynamic> health() {
    if (!available) return _dartHealth();
    try {
      final j = _take(_healthFn!());
      if (j.isEmpty) return _dartHealth();
      final v = jsonDecode(j);
      if (v is Map<String, dynamic>) return v;
    } catch (e) {
      _degrade(e);
    }
    return _dartHealth();
  }

  /// 微基准，返回耗时微秒；不可用返回 -1。
  int bench(String name, int iters) {
    if (!available) return -1;
    final p = _native(name);
    try {
      return _benchFn!.call(p, iters);
    } catch (e) {
      _degrade(e);
      return -1;
    } finally {
      calloc.free(p);
    }
  }

  /// 供 REST / 日志使用的状态摘要。
  Map<String, dynamic> status() {
    final h = health();
    return <String, dynamic>{
      'available': available,
      'library_loaded': _lib != null,
      'engine': h['engine'] ?? 'unknown',
      'version': available ? _version : 'unavailable',
      'abi': _abi,
      'expected_abi': expectedAbi,
      'capabilities': h['capabilities'] ?? const <String>[],
      'load_error': _loadError,
      'fallback_reason': _fallbackReason,
      'fallback_active': !available,
    };
  }

  /// 生成真实 QR 二维码矩阵（字节模式 UTF-8，版本 1~10 自动选择）。
  /// 成功返回 `{"ok":true,"version":..,"size":..,"ecc":..,"modules":[[0,1,..],..]}`，
  /// `modules` 为 0/1 整数二维数组，不含 quiet zone（前端绘制时补 4 模块白边）。
  /// Rust 引擎就绪 → 调 `agn_qr_matrix` 解析 JSON；缺库 / ABI 不匹配 / 符号缺失 /
  /// 任意异常一律优雅降级到纯 Dart `_dartQrMatrix`（如实报错，绝不伪造二维码）。
  Map<String, dynamic> qrMatrix(String text, {int ecc = 0}) {
    if (!available) return _dartQrMatrix(text, ecc);
    try {
      // 懒绑定：QR 符号缺失时只降级 QR 能力，不影响其它已绑定的 Rust 能力（别修坏）。
      final fn = _lib!.lookupFunction<_QrC, _QrD>('agn_qr_matrix');
      final p = _native(text);
      try {
        final j = _take(fn(p, ecc));
        if (j.isEmpty) return _dartQrMatrix(text, ecc);
        final v = jsonDecode(j);
        return v is Map<String, dynamic> ? v : _dartQrMatrix(text, ecc);
      } finally {
        calloc.free(p);
      }
    } catch (_) {
      // 优雅降级：仅 QR 能力降级，不调用 _degrade 拖垮其它能力。
      return _dartQrMatrix(text, ecc);
    }
  }

  /// v1.4.29：统一原生原语分派（方案 B 的 Rust 重能力渐进）。
  ///
  /// `op` 为点分操作名（如 `workflow.dag.topo`），`payload` 为 JSON 对象。
  /// Rust 引擎就绪 → 调 `agn_native_dispatch` 解析 JSON；缺库 / ABI 不匹配 /
  /// 符号缺失 / 任意异常一律优雅降级到纯 Dart（如实报错，绝不伪造原语结果）。
  /// 返回的 Map 至少含 `ok`；失败时含 `engine:'dart-fallback'` 与 `error`。
  Map<String, dynamic> nativeDispatch(
      String op, Map<String, dynamic> payload) {
    if (!available) return _dartNativeDispatch(op);
    try {
      // 懒绑定：v1.4.29 符号缺失时只降级原生原语能力，不影响已绑定的其它
      // Rust 能力（QR / token / sha256 ...），守住 G4「别修坏」。
      final fn = _lib!
          .lookupFunction<_NativeDispatchC, _NativeDispatchD>(
              'agn_native_dispatch');
      final opPtr = _native(op);
      final payloadPtr = _native(jsonEncode(payload));
      try {
        final j = _take(fn(opPtr, payloadPtr));
        if (j.isEmpty) return _dartNativeDispatch(op);
        final v = jsonDecode(j);
        if (v is Map<String, dynamic>) return v;
        return _dartNativeDispatch(op);
      } finally {
        calloc.free(opPtr);
        calloc.free(payloadPtr);
      }
    } catch (_) {
      return _dartNativeDispatch(op);
    }
  }

  /// v1.4.29：返回 Rust 侧已注册的全部原生原语 op（JSON 数组）。
  /// 引擎不可用时返回空列表 + `ok:false`，绝不伪造可用 op。
  Map<String, dynamic> nativeOps() {
    if (!available) {
      return <String, dynamic>{
        'ok': false,
        'engine': 'dart-fallback',
        'ops': const <String>[],
        'error': 'Rust 原生原语引擎不可用（libagn_core.so 缺失或加载失败）',
      };
    }
    try {
      final fn = _lib!.lookupFunction<_NativeOpsC, _NativeOpsD>(
          'agn_native_ops');
      final j = _take(fn());
      if (j.isEmpty) {
        return <String, dynamic>{
          'ok': false,
          'ops': const <String>[],
          'error': 'agn_native_ops 返回空',
        };
      }
      final v = jsonDecode(j);
      if (v is List) {
        return <String, dynamic>{
          'ok': true,
          'engine': 'agn-core',
          'ops': v.map((e) => e.toString()).toList(),
          'count': v.length,
        };
      }
      if (v is Map<String, dynamic> && v['ops'] is List) {
        return <String, dynamic>{
          'ok': true,
          'engine': 'agn-core',
          'ops': (v['ops'] as List).map((e) => e.toString()).toList(),
          'count': (v['ops'] as List).length,
        };
      }
      return <String, dynamic>{
        'ok': false,
        'ops': const <String>[],
        'error': 'agn_native_ops 返回格式异常',
      };
    } catch (_) {
      return <String, dynamic>{
        'ok': false,
        'engine': 'dart-fallback',
        'ops': const <String>[],
        'error': '原生原语 op 枚举不可用（Rust 侧未接线或异常）',
      };
    }
  }
}

// ---------------------------------------------------------------- 纯 Dart 回退

int _dartTokenEstimate(String s) {
  if (s.isEmpty) return 0;
  var cjk = 0, alnum = 0, other = 0;
  for (final codeUnit in s.runes) {
    if ((codeUnit >= 0x4e00 && codeUnit <= 0x9fff) ||
        (codeUnit >= 0x3400 && codeUnit <= 0x4dbf) ||
        (codeUnit >= 0x3000 && codeUnit <= 0x303f) ||
        (codeUnit >= 0x3040 && codeUnit <= 0x30ff) ||
        (codeUnit >= 0xac00 && codeUnit <= 0xd7af)) {
      cjk++;
    } else if ((codeUnit >= 0x30 && codeUnit <= 0x39) ||
        (codeUnit >= 0x41 && codeUnit <= 0x5a) ||
        (codeUnit >= 0x61 && codeUnit <= 0x7a)) {
      alnum++;
    } else {
      other++;
    }
  }
  final est = cjk + alnum / 4.0 + other / 2.0;
  return est.ceil() < 1 ? 1 : est.ceil();
}

String _dartSha256Hex(String s) =>
    crypto.sha256.convert(utf8.encode(s)).toString();

String _dartHmacSha256Hex(String key, String msg) => crypto.Hmac(
      crypto.sha256,
      utf8.encode(key),
    ).convert(utf8.encode(msg)).toString();

String _dartFnv1a64Hex(String s) {
  // Dart int 是有符号 64 位，直接位运算会因高位溢出产生负号；
  // 用 BigInt + 显式 64 位掩码精确模拟 Rust u64 的 wrapping 语义。
  final mask = BigInt.parse('ffffffffffffffff', radix: 16);
  final prime = BigInt.parse('100000001b3', radix: 16);
  var h = BigInt.parse('cbf29ce484222325', radix: 16);
  for (final b in utf8.encode(s)) {
    h = (h ^ BigInt.from(b)) & mask;
    h = (h * prime) & mask;
  }
  return h.toRadixString(16).padLeft(16, '0');
}

int _dartCrc32(String s) {
  var crc = 0xffffffff;
  for (final b in utf8.encode(s)) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0
          ? (crc >> 1) ^ 0xedb88320
          : crc >> 1;
    }
  }
  return (~crc) & 0xffffffff;
}

Map<String, dynamic> _dartSseCollect(String sse) {
  final content = StringBuffer();
  final reasoning = StringBuffer();
  var chunks = 0, toolCallChunks = 0, done = false;
  for (final raw in const LineSplitter().convert(sse)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith(':')) continue;
    if (!line.startsWith('data:')) continue;
    final data = line.substring(5).trim();
    if (data == '[DONE]') {
      done = true;
      continue;
    }
    chunks++;
    try {
      final j = jsonDecode(data);
      if (j is Map) {
        final choices = j['choices'];
        if (choices is List && choices.isNotEmpty && choices.first is Map) {
          final delta = (choices.first as Map)['delta'];
          if (delta is Map) {
            if (delta['content'] is String) content.write(delta['content']);
            if (delta['reasoning_content'] is String) {
              reasoning.write(delta['reasoning_content']);
            } else if (delta['reasoning'] is String && reasoning.isEmpty) {
              reasoning.write(delta['reasoning']);
            }
          }
        }
        if (j.containsKey('tool_calls') ||
            data.contains('"tool_calls"')) toolCallChunks++;
      }
    } catch (_) {
      // 单个 chunk 解析失败不影响其它 chunk
    }
  }
  return <String, dynamic>{
    'ok': true,
    'chunks': chunks,
    'done': done,
    'content': content.toString(),
    'reasoning_content': reasoning.toString(),
    'tool_call_chunks': toolCallChunks,
  };
}

Map<String, dynamic> _dartHealth() => <String, dynamic>{
      'ok': true,
      'engine': 'dart-fallback',
      'version': agnSoftwareVersion,
      'abi': 0,
      'capabilities': const <String>[
        'token_estimate',
        'sse_collect',
        'sha256',
        'hmac_sha256',
        'base64',
        'fnv1a64',
        'crc32',
      ],
      'note': 'Rust .so 未加载，已自动降级为纯 Dart 实现；功能一致，性能略低',
    };

/// 纯 Dart 降级：**如实报错，绝不伪造二维码**（G7「不冒充完成」）。
/// `text` / `ecc` 保留以与 Rust 路径签名统一；纯 Dart 不提供 QR 编码能力。
Map<String, dynamic> _dartQrMatrix(String text, int ecc) => <String, dynamic>{
      'ok': false,
      'error':
          'Rust QR 引擎不可用；纯 Dart 降级不提供 QR 编码（请检查 libagn_core.so）',
      'engine': 'dart-fallback',
    };

/// v1.4.29 纯 Dart 降级：原生原语**如实报错，绝不伪造计算结果**。
/// 系统级能力本就需真机授权，降级路径更不能假装已执行。
Map<String, dynamic> _dartNativeDispatch(String op) => <String, dynamic>{
      'ok': false,
      'op': op,
      'engine': 'dart-fallback',
      'error':
          'Rust 原生原语引擎不可用；纯 Dart 降级不提供该原语（请检查 libagn_core.so）',
      'needs_device': true,
    };

// ---------------------------------------------------------------- 顶层便捷函数

int agnTokenEstimate(String text) => AgnCore.instance.tokenEstimate(text);
Map<String, dynamic> agnSseCollect(String sse) =>
    AgnCore.instance.sseCollect(sse);
String agnSha256Hex(String text) => AgnCore.instance.sha256Hex(text);
String agnFnv1a64Hex(String text) => AgnCore.instance.fnv1a64Hex(text);
Map<String, dynamic> agnCoreStatus() => AgnCore.instance.status();

/// 顶层便捷函数：生成真实 QR 矩阵（引擎不可用时优雅降级为如实报错的纯 Dart 实现）。
Map<String, dynamic> agnQrMatrix(String text, {int ecc = 0}) =>
    AgnCore.instance.qrMatrix(text, ecc: ecc);

/// v1.4.29 顶层便捷函数：统一原生原语分派（含优雅降级）。
Map<String, dynamic> agnNativeDispatch(
        String op, Map<String, dynamic> payload) =>
    AgnCore.instance.nativeDispatch(op, payload);

/// v1.4.29 顶层便捷函数：枚举 Rust 侧已注册的原生原语 op。
Map<String, dynamic> agnNativeOps() => AgnCore.instance.nativeOps();

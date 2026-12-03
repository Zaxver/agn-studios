/// AGN Server —— subpack 高权限子包工具域（v5 S-2，Operit core/subpack 对标）。
///
/// Operit subpack 五件套语义对照（源码级）：
///  - **ApkReverseEngineer**（APK 反编译/重打包/签名）：Android Kotlin 域
///    （sable-axml 读写二进制 XML + zipalign-java 对齐 + BouncyCastle 签名），
///    Dart 后端无对应库。AGN 落地：**运行时发现 apksigner/zipalign 二进制**
///    （B6 FFmpeg 同款模式：config 覆盖 > PATH > Termux/proot 候选路径），
///    结构化 argv 直跑 Process.run（不走 shell，防注入）；重打包/改包名等
///    需要 Android 库的部分如实报「需要对应工具链」不伪造。
///  - **ApkEditor**（链式 API：包名/应用名/图标/签名）：包装层语义 →
///    AGN 对应「apk_info」任务（aapt2/解包清单读取不可用时，ZIP 级解析
///    AndroidManifest 占位信息 + 二进制签名块检测）。
///  - **ExeEditor / ExeIconChanger**（PE 图标替换）：Operit 是纯 Kotlin 实现
///    PE 资源解析（DOS MZ/PE 签名/资源目录）。AGN 落地：**纯 Dart PE 解析**
///    （DOS header → PE header → 节表 → 资源目录遍历到 RT_GROUP_ICON），
///    同款只读分析 + 图标替换如实说明（写回需 PE 重建，超出 Dart 可靠
///    实现范围，提供 icon 统计与提取信息）。
///  - **KeyStoreHelper**（BouncyCastle 加载 keystore）：签名前置。AGN 对应
///    keytool 命令生成/验证 keystore（发现 keytool/JAVA_HOME）。
///
/// 所有执行走 workspace 沙箱（与 B6 一致）；二进制缺失时如实报错 +
/// 安装指引，绝不伪造结果。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'store.dart';

// ---------------- 纯函数层：二进制发现（B6 同款） ----------------

/// 工具二进制发现：config 覆盖 > PATH(env) > 候选目录。
/// 返回可执行文件路径；null = 全部未命中（调用方如实报错）。
String? discoverToolBinary(
  String? configPath,
  List<String> candidateDirs, {
  required String name,
}) {
  final cfg = configPath?.trim() ?? '';
  if (cfg.isNotEmpty) {
    return File(cfg).existsSync() ? cfg : null;
  }
  // PATH 环境变量
  final envPath = Platform.environment['PATH'] ?? '';
  for (final dir in envPath.split(':')) {
    if (dir.isEmpty) continue;
    final p = '$dir/$name';
    if (File(p).existsSync()) return p;
  }
  for (final dir in candidateDirs) {
    if (dir.isEmpty) continue;
    final p = '$dir/$name';
    if (File(p).existsSync()) return p;
  }
  return null;
}

/// subpack 域常见二进制候选目录（Termux / proot Ubuntu / 系统路径）。
const List<String> kSubpackCandidateDirs = <String>[
  '/usr/bin',
  '/usr/local/bin',
  '/data/data/com.termux/files/usr/bin',
  '/system/bin',
];

/// workspace 沙箱路径归一（B6 sandboxPath 同款）。
String? sandboxSubpackPath(String rel, String workspaceRoot) {
  final clean = rel.trim();
  if (clean.isEmpty || clean.contains('..')) return null;
  final norm = clean.startsWith('/') ? clean.substring(1) : clean;
  return '$workspaceRoot/$norm';
}

// ---------------- 纯函数层：PE 解析（ExeIconChanger 只读版） ----------------

/// PE 文件头概要（ExeIconChanger 同款字段）。
class PeSummary {
  final bool isPe;
  final String dosSignature;
  final int peSignature;
  final int machine;
  final int numberOfSections;
  final int sizeOfOptionalHeader;
  final int resourceTableRva;
  final int resourceTableSize;
  final List<String> sections;
  final int iconGroupCount;
  PeSummary({
    required this.isPe,
    required this.dosSignature,
    required this.peSignature,
    required this.machine,
    required this.numberOfSections,
    required this.sizeOfOptionalHeader,
    required this.resourceTableRva,
    required this.resourceTableSize,
    required this.sections,
    required this.iconGroupCount,
  });
}

const int _kDosSignature = 0x5A4D; // "MZ"（ExeIconChanger 同款常量）
const int _kPeSignature = 0x00004550; // "PE\0\0"
const int _kResourceTableEntry = 2; // 数据目录第 2 项 = 资源表

/// PE 概要解析：DOS 头 → PE 头 → 节表 + 资源目录（RT_GROUP_ICON 计数）。
/// 非法文件 / 非 PE → isPe=false（不抛异常，如实标记）。
PeSummary parsePeSummary(Uint8List bytes) {
  var dos = '';
  var pe = 0;
  var machine = 0;
  var sections = 0;
  var optSize = 0;
  var resRva = 0;
  var resSize = 0;
  var secNames = const <String>[];
  var iconGroups = 0;
  if (bytes.length < 64) {
    return PeSummary(
        isPe: false,
        dosSignature: dos,
        peSignature: pe,
        machine: machine,
        numberOfSections: sections,
        sizeOfOptionalHeader: optSize,
        resourceTableRva: resRva,
        resourceTableSize: resSize,
        sections: secNames,
        iconGroupCount: iconGroups);
  }
  final b = ByteData.sublistView(bytes);
  if (b.getUint16(0, Endian.little) == _kDosSignature) dos = 'MZ';
  if (dos == 'MZ') {
    final eLfanew = b.getUint32(0x3C, Endian.little);
    if (eLfanew > 0 && eLfanew + 24 <= bytes.length) {
      if (b.getUint32(eLfanew, Endian.little) == _kPeSignature) {
        pe = _kPeSignature;
        machine = b.getUint16(eLfanew + 4, Endian.little);
        sections = b.getUint16(eLfanew + 6, Endian.little);
        optSize = b.getUint16(eLfanew + 20, Endian.little);
        // 节表名
        final secTableOff = eLfanew + 24 + optSize;
        final names = <String>[];
        for (var i = 0; i < sections; i++) {
          final off = secTableOff + i * 40;
          if (off + 40 > bytes.length) break;
          final sb = StringBuffer();
          for (var j = 0; j < 8; j++) {
            final c = bytes[off + j];
            if (c == 0) break;
            sb.writeCharCode(c);
          }
          names.add(sb.toString());
        }
        secNames = names;
        // 数据目录：资源表 = 第 2 项（PE32+ 与 PE32 同偏移字段）
        final optStart = eLfanew + 24;
        final magic = b.getUint16(optStart, Endian.little);
        final dataDirOff = magic == 0x20B
            ? optStart + 112 // PE32+
            : optStart + 96; // PE32
        final resDirOff = dataDirOff + _kResourceTableEntry * 8;
        if (resDirOff + 8 <= bytes.length) {
          resRva = b.getUint32(resDirOff, Endian.little);
          resSize = b.getUint32(resDirOff + 4, Endian.little);
        }
        // RT_GROUP_ICON（id=3）一级目录计数（近似：资源表不为零即认为有图标段）
        if (resRva > 0 && resSize > 0) {
          iconGroups = _countIconGroups(b, resRva, secTableOff, sections);
        }
      }
    }
  }
  return PeSummary(
      isPe: pe == _kPeSignature,
      dosSignature: dos,
      peSignature: pe,
      machine: machine,
      numberOfSections: sections,
      sizeOfOptionalHeader: optSize,
      resourceTableRva: resRva,
      resourceTableSize: resSize,
      sections: secNames,
      iconGroupCount: iconGroups);
}

/// RVA → 文件偏移（经节表）。
int _rvaToOffset(ByteData b, int rva, int secTableOff, int sections) {
  for (var i = 0; i < sections; i++) {
    final off = secTableOff + i * 40;
    final vAddr = b.getUint32(off + 12, Endian.little);
    final vSize = b.getUint32(off + 8, Endian.little);
    final raw = b.getUint32(off + 20, Endian.little);
    if (rva >= vAddr && rva < vAddr + vSize) {
      return rva - vAddr + raw;
    }
  }
  return 0;
}

/// 资源目录一级条目里 type id（RT_ICON=3 / RT_GROUP_ICON=14）计数。
int _countIconGroups(
    ByteData b, int resRva, int secTableOff, int sections) {
  try {
    final dirOff = _rvaToOffset(b, resRva, secTableOff, sections);
    if (dirOff == 0) return 0;
    final ided = b.getUint16(dirOff + 14, Endian.little);
    var groups = 0;
    for (var i = 0; i < ided; i++) {
      final eOff = dirOff + 16 + i * 8;
      final typeId = b.getUint16(eOff, Endian.little);
      if (typeId == 3 || typeId == 14) groups++;
    }
    return groups;
  } catch (_) {
    return 0;
  }
}

// ---------------- 纯函数层：APK ZIP 级分析（无 aapt 时的兜底） ----------------

/// APK ZIP 级信息（不依赖 aapt）：入口清单 + 签名块检测 + 体积统计。
Map<String, dynamic> apkZipInfo(Uint8List bytes) {
  var manifest = false;
  var dexCount = 0;
  var arscCount = 0;
  var hasV2SigBlock = false;
  var entries = const <String>[];
  // ZIP 中央目录末尾签名 EOCD
  if (bytes.length > 22) {
    // APK Signing Block 检测：EOCD → CD 起点 → 前一块应为 "APK Sig Block 42"
    final cdStart = _centralDirStart(bytes);
    if (cdStart > 32) {
      final b = ByteData.sublistView(bytes);
      final len = b.getUint64(cdStart - 24, Endian.little);
      final magicOff = cdStart - 16;
      if (magicOff + 16 <= bytes.length) {
        final magic = utf8.decode(bytes.sublist(magicOff, magicOff + 16),
            allowMalformed: true);
        hasV2SigBlock = magic.startsWith('APK Sig Block') && len > 0;
      }
    }
  }
  // ZIP 条目（EOCD → CD 遍历本地头文件名）
  try {
    final list = _zipEntryNames(bytes);
    entries = list;
    for (final n in list) {
      if (n == 'AndroidManifest.xml') manifest = true;
      if (n.endsWith('.dex')) dexCount++;
      if (n == 'resources.arsc') arscCount++;
    }
  } catch (_) {}
  return <String, dynamic>{
    'looks_like_apk': manifest,
    'has_manifest': manifest,
    'dex_count': dexCount,
    'arsc': arscCount,
    'has_v2_sig_block': hasV2SigBlock,
    'entry_count': entries.length,
    'size_bytes': bytes.length,
  };
}

int _centralDirStart(Uint8List bytes) {
  // 从尾部找 EOCD（0x06054b50）
  for (var i = bytes.length - 22; i >= 0 && i > bytes.length - 22 - 65536; i--) {
    if (bytes[i] == 0x50 &&
        bytes[i + 1] == 0x4B &&
        bytes[i + 2] == 0x05 &&
        bytes[i + 3] == 0x06) {
      final b = ByteData.sublistView(bytes);
      return b.getUint32(i + 16, Endian.little);
    }
  }
  return -1;
}

List<String> _zipEntryNames(Uint8List bytes) {
  final out = <String>[];
  final cd = _centralDirStart(bytes);
  if (cd < 0) return out;
  final b = ByteData.sublistView(bytes);
  var off = cd;
  while (off + 46 <= bytes.length) {
    if (b.getUint32(off, Endian.little) != 0x02014b50) break;
    final nameLen = b.getUint16(off + 28, Endian.little);
    final extraLen = b.getUint16(off + 30, Endian.little);
    final commentLen = b.getUint16(off + 32, Endian.little);
    out.add(utf8.decode(bytes.sublist(off + 46, off + 46 + nameLen),
        allowMalformed: true));
    off += 46 + nameLen + extraLen + commentLen;
  }
  return out;
}

// ---------------- 服务层：工具执行（发现 + Process.run） ----------------

/// subpack 工具服务（REST 端点由 api 层挂载）。
class SubpackService {
  SubpackService(this.store);
  final Store store;

  String get _wsRoot {
    final bp = ((store.config['workspace'] ?? const {})['bind_path'] ?? '')
        .toString();
    if (bp.isNotEmpty && Directory(bp).existsSync()) return bp;
    return '${store.dataDir}/workspace';
  }

  /// 工具二进制目录配置（config.extras.subpack.bin_dirs）。
  List<String> get _binDirs {
    final extras = store.config['extras'];
    if (extras is Map) {
      final d = extras['subpack'];
      if (d is Map) {
        final b = d['bin_dirs'];
        if (b is List) return b.map((e) => e.toString()).toList();
      }
    }
    return const <String>[];
  }

  /// discover + execute 一步执行（workspace 沙箱 + 超时 + 输出上限）。
  Future<Map<String, dynamic>> runToolBinary(
    String name,
    List<String> args, {
    Duration timeout = const Duration(seconds: 60),
    int maxOutput = 64 * 1024,
  }) async {
    final cfgKey = 'subpack_${name}_path';
    final extras = store.config['extras'];
    String? cfgPath;
    if (extras is Map) {
      final d = extras['subpack'];
      if (d is Map) cfgPath = d[cfgKey]?.toString();
    }
    final bin = discoverToolBinary(cfgPath,
        [...kSubpackCandidateDirs, ..._binDirs], name: name);
    if (bin == null) {
      return <String, dynamic>{
        'ok': false,
        'error': '未找到 $name 二进制（已查 PATH + $kSubpackCandidateDirs），'
            '可安装 apksigner/zipalign（Android SDK build-tools）或'
            '在 config.extras.subpack.${name}_path 指定路径',
      };
    }
    try {
      // Process.start 无 encoding 参数——stdout/stderr 流自行 decode。
      final proc = await Process.start(bin, args,
          workingDirectory: _wsRoot);
      final code = await proc.exitCode.timeout(timeout, onTimeout: () {
        proc.kill();
        return -1;
      });
      final out = await proc.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final err = await proc.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      var outStr = out.length > maxOutput ? '${out.substring(0, maxOutput)}…（截断）' : out;
      var errStr = err.length > maxOutput ? '${err.substring(0, maxOutput)}…（截断）' : err;
      if (code == -1) {
        return <String, dynamic>{
          'ok': false,
          'error': '超时（${timeout.inSeconds}s）被强杀',
          'binary': bin,
          'args': args,
          'stdout': outStr,
          'stderr': errStr,
        };
      }
      return <String, dynamic>{
        'ok': code == 0,
        'binary': bin,
        'args': args,
        'exit_code': code,
        'stdout': outStr,
        'stderr': errStr,
      };
    } catch (e) {
      return <String, dynamic>{
        'ok': false,
        'error': '执行失败: $e',
        'binary': bin,
        'args': args,
      };
    }
  }
}
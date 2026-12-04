// v5 P2-20：DeepSeek 网页端「导出数据」ZIP 批量导入——纯函数层。
//
// DeepSeek 网页端「设置 → 导出数据」产出形如 deepseek_data-YYYY-MM-DD.zip
// 的压缩包，内含 chat_sessions/<uuid>.json 单会话文件（export_format_version
// 各版本均为此结构）。既有链路（v4 第 104 批）只支持「用户手工提取的单会话
// JSON」逐个导入——本层补齐 ZIP 直读：
//  - extractDeepSeekSessionsFromZip：解包 + 扫描 chat_sessions/*.json +
//    逐文件 jsonDecode，非法文件名 / 非 JSON / 非对象如实计入 skipped；
//  - 与后端 parseDeepSeekWeb 单会话解析完全复用（每会话仍走
//    POST /api/import/deepseek，后端 id 去重 422 如实上报）。
//
// 纯 Dart 解析层零 IO（字节由调用方读入），archive 为既有直接依赖
// （pubspec.yaml L31 archive: ^4.0.0），零新增依赖。
library;

import 'dart:convert';
import 'package:archive/archive.dart';

/// ZIP 解包结果：成功解析的会话对象 + 逐文件跳过原因（如实，不静默吞）。
class DeepSeekZipResult {
  /// 解析成功的会话 JSON 对象（chat_sessions/<uuid>.json 的内容）。
  final List<Map<String, dynamic>> sessions;

  /// 跳过的文件：{name, reason}（非 chat_sessions 路径不算跳过，只是忽略）。
  final List<Map<String, String>> skipped;

  const DeepSeekZipResult({required this.sessions, required this.skipped});

  bool get hasData => sessions.isNotEmpty;
}

/// 从 DeepSeek 网页端「导出数据」ZIP 字节中提取全部会话。
///
/// 只认 `chat_sessions/<uuid>.json`（大小写不敏感、正反斜杠兼容 Windows 打包）；
/// 其余文件（如顶层的说明文件）忽略不计 skipped。
/// 会话 JSON 必须是 JSON 对象（DeepSeek 导出固定为对象）。
DeepSeekZipResult extractDeepSeekSessionsFromZip(List<int> zipBytes) {
  final sessions = <Map<String, dynamic>>[];
  final skipped = <Map<String, String>>[];
  // ZIP 魔数校验：合法 ZIP 必以 PK\x03\x04（本地文件头）或 PK\x05\x06
  // （空归档 EOCD）等 PK 签名开头。archive 库对无签名字节静默返回空
  // Archive——这里主动拦截，垃圾字节明确报「不是 ZIP」而非误导为空包。
  final isZip = zipBytes.length >= 4 &&
      zipBytes[0] == 0x50 &&
      zipBytes[1] == 0x4B &&
      (zipBytes[2] == 0x03 || zipBytes[2] == 0x05 || zipBytes[2] == 0x07) &&
      (zipBytes[3] == 0x04 || zipBytes[3] == 0x06 || zipBytes[3] == 0x08);
  if (!isZip) {
    throw const FormatException(
        'ZIP 解包失败（不是合法的 ZIP 文件）：缺少 PK 签名');
  }
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(zipBytes);
  } catch (e) {
    throw FormatException('ZIP 解包失败（不是合法的 ZIP 文件）：$e');
  }
  for (final f in archive.files) {
    if (!f.isFile) continue;
    final name = f.name.replaceAll('\\', '/');
    if (!name.toLowerCase().startsWith('chat_sessions/')) continue;
    if (!name.toLowerCase().endsWith('.json')) {
      skipped.add({'name': name, 'reason': '非 JSON 文件'});
      continue;
    }
    final raw = f.readBytes();
    if (raw == null) {
      skipped.add({'name': name, 'reason': '读取失败'});
      continue;
    }
    Object? data;
    try {
      data = jsonDecode(utf8.decode(raw));
    } catch (e) {
      skipped.add({'name': name, 'reason': 'JSON 解析失败：$e'});
      continue;
    }
    if (data is! Map) {
      skipped.add({'name': name, 'reason': '非 JSON 对象'});
      continue;
    }
    sessions.add(Map<String, dynamic>.from(data));
  }
  return DeepSeekZipResult(sessions: sessions, skipped: skipped);
}

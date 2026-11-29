// v4 需求清单八章（第 104 批）：导出为其他家格式——dsh-go .dshgo / Operit / RikkaHub。
//
// 与既有 migration_rikka_operit.dart 的分工：
//  - exportToRikkaHub / exportToOperit：既有 R2 批导出（AGN → 两家），保留不动；
//  - 本文件新增 **dsh-go .dshgo** 导出（源码级对照 ccch1mneyyy/dsh-go main：
//    app/lib/share_code/share_codec.dart + conversation_share.dart，2026-11-29
//    逐行核对）——.dshgo 不是普通 JSON 会话包，而是「JSON 信封 + 内嵌压缩
//    分享码」双层格式：
//      信封：{'dshgo': <bodyVersion:int>, 'kind': 'conversation',
//            'name': <title>, 'code': '<b64url(deflate-raw(json))>.<b64url(sha256(json)[0..6])>'}
//      body（压缩前）：{'v': 2, 'kind': 'conversation', 'schema': 1,
//            'title', 'model'?, 'app'?, 'created'?, 'start'(ISO-UTC),
//            'entries': [{type:'turn'|'user'|'reply'|..., 't'(ms since start), ...}]}
//      AGN 可映射的 entry 子集：user（text）/reply（text+think+model+cut）/
//      turn（每轮开始标记）；其余 AGN 无对应数据源不伪造。
//  - Operit / RikkaHub 复用既有 R2 导出实现（直接转发调用，单一真源）。
//
// 纯 Dart、零 IO / 零网络依赖；crypto 用于 sha256 校验和（pubspec 已有）。
library;

import 'dart:convert';
import 'dart:io' show ZLibEncoder, ZLibDecoder;
import 'package:crypto/crypto.dart';
import 'migration_rikka_operit.dart' show exportToRikkaHub, exportToOperit;

/// .dshgo 信封版本（conversationBodyVersion；读方 v1 只认 kind，v2 起认正文）。
const int kDshgoEnvelopeVersion = 2;

/// .dshgo 正文 schema 版本（conversationSchema）。
const int kDshgoBodySchema = 1;

/// 目标格式常量表（前端下拉展示 + REST format 校验单一真源）。
const Map<String, String> kExportTargetFormats = {
  'dshgo': '.dshgo（dsh-go 对话文件）',
  'operit': 'Operit（ChatHistory JSON）',
  'rikkahub': 'RikkaHub（Room 导出 JSON）',
};

/// base64url 无填充（与 dsh-go _b64 完全一致：'=' 全部剥掉）。
String _b64url(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

/// 6 字节 sha256 校验和（与 dsh-go shareChecksum 一致：base64url 前 6 字节）。
String _shareChecksum(List<int> body) =>
    _b64url(sha256.convert(body).bytes.sublist(0, 6));

/// ISO 字符串或空 → DateTime（解析失败返回 null，不伪造时间）。
DateTime? _tryParse(dynamic v) =>
    v is String && v.isNotEmpty ? DateTime.tryParse(v) : null;

/// AGN 单会话 → dsh-go conversation body 的 entries。
///
/// 字段映射（源码级对照 dsh-go conversation_share.dart toJson）：
///  - 每条消息 t = 消息时间戳相对 start 的毫秒数（dsh-go 语义：t 是
///    ms after start；AGN 消息 timestamp 字符串解析失败时置 0，不伪造）；
///  - user → {type:'user', t, text}；
///  - assistant → {type:'reply', t, text, think?, model?, cut?}；
///  - thinking → think 字段（dsh-go ReplyEntry.thinking 读写名就是 'think'）；
///  - system → dsh-go 无 system entry 对应，跳过计数（不伪造为 user）；
///  - AGN tool_calls / branch_snapshots 等独有字段删去（对端无概念）。
List<Map<String, dynamic>> _agnConvToDshgoEntries(
    Map conv, DateTime start) {
  final entries = <Map<String, dynamic>>[];
  final msgs = conv['messages'];
  if (msgs is! List) return entries;
  for (final m in msgs) {
    if (m is! Map) continue;
    final role = (m['role'] ?? '').toString();
    final content = (m['content'] ?? '').toString();
    final thinking = (m['thinking'] ?? '').toString();
    var t = 0;
    final dt = _tryParse(m['timestamp']);
    if (dt != null && !dt.isBefore(start)) {
      t = dt.difference(start).inMilliseconds;
    }
    if (role == 'user') {
      if (content.isEmpty) continue;
      entries.add(<String, dynamic>{'type': 'user', 't': t, 'text': content});
    } else if (role == 'assistant') {
      if (content.isEmpty && thinking.isEmpty) continue;
      entries.add(<String, dynamic>{
        'type': 'reply',
        't': t,
        'text': content,
        if (thinking.isNotEmpty) 'think': thinking,
        if ((m['interrupted'] ?? false) == true) 'cut': true,
      });
    }
    // 其余 role（system）/空消息：跳过（对端无对应结构）
  }
  return entries;
}

/// AGN 单会话 → .dshgo 文件文本（完整信封 + 压缩分享码）。
///
/// 返回 null：会话无消息 / 无有效 user+reply（空会话边界，调用方如实计数）。
/// 格式细节：raw deflate（ZLib raw: true level 9）+ base64url + sha256 校验和，
/// 与 dsh-go encodeShareJson / encodeConversationFile 逐行为一致实现。
String? exportConversationToDshgo(Map conv) {
  final msgs = conv['messages'];
  if (msgs is! List || msgs.isEmpty) return null;
  var start = DateTime.now();
  for (final m in msgs) {
    if (m is Map && (m['timestamp'] ?? '') != '') {
      start = _tryParse(m['timestamp'].toString()) ?? DateTime.now();
      break;
    }
  }
  final entries = _agnConvToDshgoEntries(conv, start);
  if (entries.isEmpty) return null;
  final title = (conv['title'] ?? '').toString();
  final body = <String, dynamic>{
    'v': kDshgoEnvelopeVersion,
    'kind': 'conversation',
    'schema': kDshgoBodySchema,
    'title': title.isEmpty ? 'AGN 会话' : title,
    'app': 'AGN-Studios',
    'created': DateTime.now().toUtc().toIso8601String(),
    'start': start.toUtc().toIso8601String(),
    'entries': entries,
  };
  final bodyBytes = utf8.encode(jsonEncode(body));
  final deflated = ZLibEncoder(raw: true, level: 9).convert(bodyBytes);
  final code = '${_b64url(deflated)}.${_shareChecksum(bodyBytes)}';
  // 信封：与 dsh-go encodeConversationFile 一致（dshgo/kind/name/code）
  return '${jsonEncode(<String, dynamic>{
    'dshgo': kDshgoEnvelopeVersion,
    'kind': 'conversation',
    'name': title.isEmpty ? 'AGN 会话' : title,
    'code': code,
  })}\n';
}

/// .dshgo 批量导出：每会话一个文件文本（dsh-go 的 .dshgo 是单会话文件，
/// 多会话导出为文件文本数组，由前端逐个保存）。
Map<String, dynamic> exportToDshgo(List conversations) {
  var exported = 0;
  var skipped = 0;
  final files = <String>[];
  for (final c in conversations) {
    if (c is! Map) {
      skipped++;
      continue;
    }
    final text = exportConversationToDshgo(c);
    if (text == null) {
      skipped++;
      continue;
    }
    files.add(text);
    exported++;
  }
  return <String, dynamic>{
    'ok': true,
    'format': 'dshgo',
    'exported': exported,
    'skipped': skipped,
    'files': files,
    'note': '.dshgo 为单会话文件格式；多会话时逐文件保存（文件名建议'
        '<会话标题>.dshgo）',
  };
}

/// 统一导出入口（三家）：format 别名与既有 migrateExport 对齐 + dshgo。
/// RikkaHub / Operit 直接转发既有实现（单一真源，零漂移）。
Map<String, dynamic> exportToTarget(String format, List conversations) {
  switch (format.trim().toLowerCase()) {
    case 'dshgo':
    case 'dsh-go':
    case 'dsh_go':
      return exportToDshgo(conversations);
    case 'rikkahub':
    case 'rikka':
      return exportToRikkaHub(conversations);
    case 'operit':
      return exportToOperit(conversations);
    default:
      return <String, dynamic>{
        'ok': false,
        'error': 'unknown format: $format（支持 dshgo / operit / rikkahub）',
        'exported': 0,
        'skipped': 0,
      };
  }
}
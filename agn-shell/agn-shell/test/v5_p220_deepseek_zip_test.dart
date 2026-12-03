// v5 P2-20：DeepSeek 网页端「导出数据」ZIP 批量导入——纯函数层回归。
//
// 用 archive 的 ZipEncoder 构造与 DeepSeek 真实导出同构的 ZIP（chat_sessions/
// 下多个会话 JSON + 干扰文件），验证 extractDeepSeekSessionsFromZip 的解包 /
// 扫描 / 逐文件容错。批量导入的 REST 链路复用既有 /api/import/deepseek
// （v4 第 104 批已有测试覆盖），本文件只测纯函数层。
library;

import 'dart:convert';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/deepseek_zip_import.dart';

/// 构造一个最小合法的 DeepSeek 网页端会话 JSON。
Map<String, dynamic> _session(String id, {String? title, int msgN = 2}) {
  return {
    'id': id,
    'title': title,
    'pinned': false,
    'current_message_id': 2,
    'inserted_at': '2026-11-27T00:00:00Z',
    'updated_at': '2026-11-27T01:00:00Z',
    'messages': [
      for (var i = 0; i < msgN; i++)
        {
          'id': i + 1,
          'parent_id': i == 0 ? null : i,
          'role': i % 2 == 0 ? 'USER' : 'ASSISTANT',
          'status': 'FINISHED',
          'inserted_at': '2026-11-27T00:0$i:00Z',
          'fragments': [
            {'type': 'REQUEST', 'content': '消息 $i'},
          ],
        },
    ],
  };
}

void main() {
  test('M1 标准 ZIP：chat_sessions 下多个会话全部解出', () {
    final zip = Archive();
    zip.addFile(ArchiveFile.string(
        'chat_sessions/uuid-aaa.json', jsonEncode(_session('conv-aaa'))));
    zip.addFile(ArchiveFile.string(
        'chat_sessions/uuid-bbb.json', jsonEncode(_session('conv-bbb'))));
    zip.addFile(ArchiveFile.string('README.txt', '顶层干扰文件，应忽略'));
    final bytes = ZipEncoder().encode(zip);
    final r = extractDeepSeekSessionsFromZip(bytes);
    expect(r.sessions.length, 2, reason: '两个会话都应解出');
    expect(r.sessions.map((s) => s['id']), containsAll(['conv-aaa', 'conv-bbb']));
    expect(r.skipped, isEmpty, reason: '顶层干扰文件忽略不计 skipped');
    expect(r.hasData, isTrue);
  });

  test('M2 Windows 反斜杠路径 + 大小写不敏感', () {
    final zip = Archive();
    zip.addFile(ArchiveFile.string(
        'Chat_Sessions\\uuid-ccc.json', jsonEncode(_session('conv-ccc'))));
    final bytes = ZipEncoder().encode(zip);
    final r = extractDeepSeekSessionsFromZip(bytes);
    expect(r.sessions.length, 1, reason: '反斜杠 + 大小写变体应识别');
    expect(r.sessions.first['id'], 'conv-ccc');
  });

  test('M3 坏文件如实计入 skipped，好会话仍解出', () {
    final zip = Archive();
    zip.addFile(ArchiveFile.string(
        'chat_sessions/good.json', jsonEncode(_session('conv-good'))));
    zip.addFile(ArchiveFile.string(
        'chat_sessions/broken.json', '{"id": "x",')); // JSON 语法错误
    zip.addFile(ArchiveFile.string(
        'chat_sessions/not-json.txt', '纯文本')); // 非 JSON 后缀
    zip.addFile(ArchiveFile.string(
        'chat_sessions/array.json', '[1,2,3]')); // JSON 数组非对象
    final bytes = ZipEncoder().encode(zip);
    final r = extractDeepSeekSessionsFromZip(bytes);
    expect(r.sessions.length, 1, reason: '只有 good 应解出');
    expect(r.skipped.length, 3, reason: '坏文件逐个如实记录');
    final reasons = r.skipped.map((s) => s['reason']).toSet();
    expect(reasons.any((x) => x!.contains('JSON 解析失败')), isTrue);
    expect(reasons.any((x) => x!.contains('非 JSON 文件')), isTrue);
    expect(reasons.any((x) => x!.contains('非 JSON 对象')), isTrue);
  });

  test('M4 空 ZIP / 无 chat_sessions 目录 → 无会话不抛异常', () {
    final zip = Archive();
    zip.addFile(ArchiveFile.string('other/file.txt', '无关内容'));
    final bytes = ZipEncoder().encode(zip);
    final r = extractDeepSeekSessionsFromZip(bytes);
    expect(r.sessions, isEmpty);
    expect(r.skipped, isEmpty);
    expect(r.hasData, isFalse);
  });

  test('M5 非 ZIP 字节 → FormatException 如实抛出', () {
    expect(() => extractDeepSeekSessionsFromZip([1, 2, 3, 4, 5, 6, 7, 8]),
        throwsA(isA<FormatException>()),
        reason: '垃圾字节应抛 FormatException 而非静默');
  });

  test('M6 中文内容 round-trip（utf8 编解码完整）', () {
    final zip = Archive();
    final s = _session('conv-中文', title: '中文标题会话');
    zip.addFile(
        ArchiveFile.string('chat_sessions/zh.json', jsonEncode(s)));
    final bytes = ZipEncoder().encode(zip);
    final r = extractDeepSeekSessionsFromZip(bytes);
    expect(r.sessions.length, 1);
    expect(r.sessions.first['title'], '中文标题会话');
    final msgs = r.sessions.first['messages'] as List;
    final frag = (msgs[0]['fragments'] as List)[0] as Map;
    expect(frag['content'], '消息 0');
  });
}
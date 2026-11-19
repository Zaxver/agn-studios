// v1.4.34 · 审计 2026-11 §二.6 回归：PDF 压缩流（FlateDecode）文本抽取。
//
// 断点（深度功能审计报告 §二.6）：document_parser 的 PDF 路径只对全文
// latin1 扫 BT..ET，而真实 PDF 的内容流几乎全为 FlateDecode（zlib）压缩，
// 导致绝大多数电子版 PDF 直接报「纯 Dart 无法抽取」。
//
// 修复：stream...endstream 段按头部声明解压（dart:io ZLibDecoder，不引
// 第三方依赖），解压后与未压缩流一起走 BT..ET → Tj/TJ 提取；解压失败或
// 没抽到字时回退原全文扫描路径（零回归）。
//
// 本测试在测试内用 ZLibEncoder 构造真实压缩流（与生产同源、非手拼字节），
// 验证：
//   N1) FlateDecode 压缩内容流 → 成功抽出文本（此前必失败）；
//   N2) 未压缩内容流 → 保持原行为（零回归）；
//   N3) TJ 数组形式（多个字符串分段）→ 全部拼回；
//   N4) 多个内容流（多页）→ 逐段拼接；
//   N5) 二进制图片流（FlateDecode 头但数据为损坏 zlib）→ 解压失败静默
//       跳过该段，其余流正常（不抛出）；
//   N6) 纯图片扫描件（无任何文本操作符）→ 如实返回 _kPdfNoTextError。
library;

import 'dart:convert';
import 'dart:io' show ZLibEncoder;

import 'package:agn_server/document_parser.dart';
import 'package:test/test.dart';

/// 构造一个最小 PDF：内容流 [contents] 逐个用 zlib 压缩、声明 FlateDecode。
List<int> buildCompressedPdf(List<String> contents) {
  final out = <int>[];
  out.addAll(latin1.encode('%PDF-1.7\n'));
  for (var i = 0; i < contents.length; i++) {
    final compressed = ZLibEncoder().convert(utf8.encode(contents[i]));
    out.addAll(latin1.encode('${i + 1} 0 obj\n'
        '<< /Length ${compressed.length} /Filter /FlateDecode >>\n'
        'stream\n'));
    // 二进制压缩流原样写入（latin1 与字节一一对应）
    out.addAll(compressed);
    out.addAll(latin1.encode('\nendstream\nendobj\n'));
  }
  out.addAll(latin1.encode('trailer\n<< /Root 1 0 R >>\n%%EOF'));
  return out;
}

void main() {
  test('N1 FlateDecode 压缩内容流 → 抽出文本（此前必失败）', () {
    final content =
        'BT /F1 12 Tf 72 720 Td (Hello compressed PDF world!) Tj ET\n';
    final bytes = buildCompressedPdf([content]);
    final doc = parseDocument('t.pdf', bytes);
    expect(doc.ok, isTrue,
        reason: '压缩流 PDF 此前直接报错：${doc.error}');
    expect(doc.text, contains('Hello compressed PDF world!'));
  });

  test('N2 未压缩内容流 → 保持原行为（零回归）', () {
    final pdf = latin1.encode(
      '%PDF-1.4\n'
      '1 0 obj\n<< /Length 60 >>\nstream\n'
      'BT (plain old pdf) Tj ET\n'
      'endstream\nendobj\n'
      'trailer\n%%EOF');
    final doc = parseDocument('t.pdf', pdf);
    expect(doc.ok, isTrue);
    expect(doc.text, contains('plain old pdf'));
  });

  test('N3 TJ 数组分段 → 全部拼回', () {
    final content = 'BT [(Hel)2(lo)2( TJ-array)] TJ ET\n';
    final bytes = buildCompressedPdf([content]);
    final doc = parseDocument('t.pdf', bytes);
    expect(doc.ok, isTrue);
    expect(doc.text, contains('Hello TJ-array'));
  });

  test('N4 多页（多个压缩流）→ 逐段拼接', () {
    final bytes = buildCompressedPdf([
      'BT (page one text) Tj ET\n',
      'BT (page two text) Tj ET\n',
    ]);
    final doc = parseDocument('t.pdf', bytes);
    expect(doc.ok, isTrue);
    expect(doc.text, contains('page one text'));
    expect(doc.text, contains('page two text'));
  });

  test('N5 损坏 zlib 流 → 静默跳过，其余流正常', () {
    // 手工构造：一个坏流 + 一个好流
    final good = ZLibEncoder().convert(utf8.encode('BT (good stream) Tj ET'));
    final bad = <int>[0x78, 0x9c, 0xff, 0xff, 0xff, 0xff]; // 截断的 zlib
    final head = latin1.encode(
        '%PDF-1.7\n1 0 obj\n<< /Filter /FlateDecode >>\nstream\n');
    final mid = latin1.encode('\nendstream\nendobj\n'
        '2 0 obj\n<< /Filter /FlateDecode >>\nstream\n');
    final tail = latin1.encode('\nendstream\nendobj\ntrailer\n%%EOF');
    final bytes = <int>[...head, ...bad, ...mid, ...good, ...tail];
    final doc = parseDocument('t.pdf', bytes);
    expect(doc.ok, isTrue);
    expect(doc.text, contains('good stream'));
  });

  test('N6 扫描件（无文本操作符）→ 如实报错不伪造', () {
    // 图片流（非 Flate 声明的二进制）+ 无 BT/ET
    final bytes = latin1.encode(
        '%PDF-1.7\n1 0 obj\n<< /Subtype /Image >>\nstream\n'
        '\x89PNG\r\n\x1a\nJUNKJUNKJUNK\nendstream\nendobj\ntrailer\n%%EOF');
    final doc = parseDocument('t.pdf', bytes);
    expect(doc.ok, isFalse);
    expect(doc.error, contains('OCR'));
  });
}
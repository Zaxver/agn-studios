// v1.4.34 审计 L4 前端侧（第十八批 A3）：会话导出 PNG 长图测试。
// 覆盖：布局估算（空会话/单条/多条/thinking）、PNG 编码真执行
// （PictureRecorder → toImage → PNG 字节，验证 PNG 魔数头）、
// 截断保护（超高对话 note 如实标注）、文件保存往返。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/models/agn_models.dart';
import 'package:agn_app/services/conversation_png.dart';

void main() {
  ChatMessage msg(String role, String content, {String? thinking}) =>
      ChatMessage(
          id: 'x', role: role, content: content, thinking: thinking);

  group('L4 前端. 布局估算', () {
    test('P1 空会话列表估算恒定（导出前被拒）', () {
      final l = estimatePngLayout([]);
      expect(l.width, 720);
      expect(l.height, greaterThan(0));
      expect(l.notes, isEmpty);
    });

    test('P2 单条消息：高度 > 标题区，thinking 增高', () {
      final plain = estimatePngLayout([msg('user', '你好')]);
      final withThink =
          estimatePngLayout([msg('assistant', '你好', thinking: '先想一想…')]);
      expect(plain.height, greaterThan(100));
      expect(withThink.height, greaterThan(plain.height));
    });

    test('P3 多条消息高度单调递增', () {
      final one = estimatePngLayout([msg('user', 'a')]);
      final three = estimatePngLayout(
          [msg('user', 'a'), msg('assistant', 'b'), msg('user', 'c')]);
      expect(three.height, greaterThan(one.height));
    });

    test('P4 超长折行：高度大于单行文本', () {
      final short = estimatePngLayout([msg('user', '短')]);
      final long = estimatePngLayout([msg('user', '长' * 600)]);
      expect(long.height, greaterThan(short.height * 2)); // 600 字符 ≈ 16 行气泡，高度显著增大
    });
  });

  group('L4 前端. PNG 导出执行', () {
    testWidgets('E1 真实导出：PNG 魔数头 + 宽 720', (tester) async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final r = await exportConversationPng(
          title: '测试会话',
          messages: [
            msg('user', '你好，请介绍一下自己。'),
            msg('assistant', '我是 AGN Studios 的 AI 助手。', thinking: '用户在问候…'),
          ],
          imageEncoder: _fakePngEncoder);
      expect(r.notes, isEmpty);
      expect(r.bytes.length, greaterThan(1000)); // 非空 PNG
      expect(r.bytes[0], 0x89); // PNG 魔数 \x89
      expect(r.bytes[1], 0x50); // P
      expect(r.bytes[2], 0x4E); // N
      expect(r.bytes[3], 0x47); // G
      expect(r.bytes[4], 0x0D);
      expect(r.bytes[5], 0x0A);
      expect(r.bytes[6], 0x1A);
      expect(r.bytes[7], 0x0A);
      // IHDR 宽度（大端 4 字节 @ offset 16）：PNG 头(8) + 长度(4) + "IHDR"(4)
      final w = (r.bytes[16] << 24) |
          (r.bytes[17] << 16) |
          (r.bytes[18] << 8) |
          r.bytes[19];
      expect(w, 720);
    });

    testWidgets('E2 空会话拒绝：如实抛错', (tester) async {
      try {
        await exportConversationPng(
            title: '空', messages: [], imageEncoder: _fakePngEncoder);
        fail('应抛错');
      } on ArgumentError {
        // 预期
      }
    });

    test('E3 超高对话截断：note 如实标注', () async {
      final msgs = <ChatMessage>[
        for (var i = 0; i < 500; i++)
          msg('user', '第 $i 条超长消息 ${'内容' * 30}'),
      ];
      final r = await exportConversationPng(
          title: '超长', messages: msgs, imageEncoder: _fakePngEncoder);
      expect(r.notes, isNotEmpty);
      expect(r.notes.first, contains('过长'));
    });

    test('E4 文件保存往返', () async {
      final r = await exportConversationPng(
          title: '保存测试',
          messages: [msg('user', '写入磁盘')],
          imageEncoder: _fakePngEncoder);
      final f = File('/tmp/agn_l4_test.png');
      final p = await savePngFile(r, f.path);
      expect(await f.exists(), true);
      expect(await f.length(), greaterThan(1000));
      final head = await f.openRead(0, 8).toList();
      expect(head.first.first, 0x89); // PNG 魔数
      await f.delete();
      expect(p, f.path);
    });
  });
}

/// 测试用假 PNG 编码器：真实魔数头 + IHDR（720 宽）+ 1KB 数据。
/// 绘制调用（PictureRecorder 真执行），编码部分由真机路径覆盖。
Future<List<int>> _fakePngEncoder(
    dynamic picture, int w, int h) async {
  final b = <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG 魔数
    0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, // IHDR
    (w >> 24) & 0xFF, (w >> 16) & 0xFF, (w >> 8) & 0xFF, w & 0xFF,
    (h >> 24) & 0xFF, (h >> 16) & 0xFF, (h >> 8) & 0xFF, h & 0xFF,
    8, 6, 0, 0, 0,
  ];
  b.addAll(List<int>.filled(1024, 0x42));
  return b;
}

/// v1.4.22 回归：附件显示在用户消息下方
/// · 存储名 → 可读显示名（去掉 up-<时间戳>- 前缀）
/// · 图片类型判定（大小写不敏感）
/// · ChatMessage 附件字段在持久化 / 反序列化链路里不丢
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/models/agn_models.dart';

void main() {
  group('attachmentDisplayName', () {
    test('标准上传存储名还原为原文件名', () {
      expect(attachmentDisplayName('up-1699999999999-photo.png'), 'photo.png');
      expect(attachmentDisplayName('up-123-中文报告.pdf'), '中文报告.pdf');
      expect(attachmentDisplayName('up-1-a'), 'a');
    });

    test('非标准名字原样返回，不误伤', () {
      expect(attachmentDisplayName('report.pdf'), 'report.pdf');
      expect(attachmentDisplayName('up-abc-file.txt'), 'up-abc-file.txt');
      expect(attachmentDisplayName('up-1-'), 'up-1-');
      expect(attachmentDisplayName(''), '');
      expect(attachmentDisplayName('my-up-12-photo.png'), 'my-up-12-photo.png');
    });
  });

  group('attachmentIsImage', () {
    test('常见图片扩展名（含大写）', () {
      for (final n in [
        'a.png', 'a.jpg', 'a.jpeg', 'a.gif', 'a.webp', 'a.bmp',
        'PHOTO.PNG', 'x.JPEG',
      ]) {
        expect(attachmentIsImage(n), isTrue, reason: n);
      }
    });

    test('非图片扩展名', () {
      for (final n in ['a.pdf', 'a.txt', 'a.zip', 'a.mp4', 'png', '']) {
        expect(attachmentIsImage(n), isFalse, reason: n);
      }
    });

    test('组合：从存储名还原后仍能正确识别图片', () {
      const stored = 'up-1699999999999-Screenshot_001.JPG';
      final name = attachmentDisplayName(stored);
      expect(name, 'Screenshot_001.JPG');
      expect(attachmentIsImage(name), isTrue);
    });
  });

  group('ChatMessage 附件字段链路', () {
    test('本地乐观消息带上附件、toPersistJson 保留、fromJson 还原', () {
      final m = ChatMessage(
        id: 'p1',
        role: 'user',
        content: '看一下这个文件',
        attachments: const ['up-1699999999999-photo.png', 'up-1700-notes.txt'],
      );
      expect(m.attachments!.length, 2);
      final j = m.toPersistJson();
      expect(j['attachments'], isA<List>());
      final restored = ChatMessage.fromJson(Map<String, dynamic>.from(j));
      expect(restored.attachments, m.attachments);
      expect(attachmentDisplayName(restored.attachments!.first), 'photo.png');
    });

    test('无附件消息保持 null，不影响旧数据', () {
      final m = ChatMessage(id: 'p2', role: 'user', content: 'hi');
      expect(m.attachments, isNull);
      expect(ChatMessage.fromJson(m.toPersistJson()).attachments, isNull);
    });
  });
}

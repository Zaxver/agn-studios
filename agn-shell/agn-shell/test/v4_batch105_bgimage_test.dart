/// v4 需求清单 13-D（第一百零五批）：聊天背景自定义图片——纯函数层测试。
///
/// 覆盖：
/// - dim 强度归一化（默认值 / 合法区间 / 负数与超界回退默认 / NaN 与非法串）
/// - 背景路径解析 + 存在性判定（无配置 / 文件缺失 / 空文件 / 上跳段防护）
/// - 无背景态「零变化」判定（这是「不影响原有渲染」的可测契约）
/// - 蒙层颜色计算（dim → 黑色半透明）
/// - 落盘命名与扩展名推断（相册临时文件持久化约定）
@Timeout(Duration(seconds: 240))
library;

import 'dart:io';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/chat_bg.dart';

void main() {
  group('dim 强度归一化 clampDim', () {
    test('合法区间内的值原样返回', () {
      expect(ChatBg.clampDim(0.0), 0.0);
      expect(ChatBg.clampDim(0.3), 0.3);
      expect(ChatBg.clampDim(0.45), 0.45);
      expect(ChatBg.clampDim(0.8), 0.8);
    });

    test('int 类型也接受（配置里可能是整数 0 / 1）', () {
      expect(ChatBg.clampDim(0), 0.0);
      expect(ChatBg.clampDim(1), ChatBg.defaultDim); // 1 > 0.8 越界
    });

    test('数字字符串可解析', () {
      expect(ChatBg.clampDim('0.5'), 0.5);
      expect(ChatBg.clampDim(' 0.35 '), 0.35);
    });

    test('负数回退默认（不夹到 0）', () {
      expect(ChatBg.clampDim(-0.1), ChatBg.defaultDim);
      expect(ChatBg.clampDim(-5), ChatBg.defaultDim);
    });

    test('超出上限回退默认（不夹到 0.8）', () {
      expect(ChatBg.clampDim(0.81), ChatBg.defaultDim);
      expect(ChatBg.clampDim(100), ChatBg.defaultDim);
    });

    test('null / NaN / 无穷 / 非数字串 / 其它类型一律回退默认', () {
      expect(ChatBg.clampDim(null), ChatBg.defaultDim);
      expect(ChatBg.clampDim(double.nan), ChatBg.defaultDim);
      expect(ChatBg.clampDim(double.infinity), ChatBg.defaultDim);
      expect(ChatBg.clampDim(double.negativeInfinity), ChatBg.defaultDim);
      expect(ChatBg.clampDim('abc'), ChatBg.defaultDim);
      expect(ChatBg.clampDim(''), ChatBg.defaultDim);
      expect(ChatBg.clampDim(<String, dynamic>{}), ChatBg.defaultDim);
      expect(ChatBg.clampDim(true), ChatBg.defaultDim);
    });

    test('默认值常量就是规格要求的 0.3', () {
      expect(ChatBg.defaultDim, 0.3);
      expect(ChatBg.minDim, 0.0);
      expect(ChatBg.maxDim, 0.8);
    });
  });

  group('蒙层颜色 dimColor', () {
    test('dim → 黑色 + 对应不透明度', () {
      final c = ChatBg.dimColor(0.3);
      expect(c.r, 0.0);
      expect(c.g, 0.0);
      expect(c.b, 0.0);
      expect(c.a, closeTo(0.3, 1e-6));
    });

    test('0.0 = 完全透明（等于不加蒙层）', () {
      expect(ChatBg.dimColor(0.0).a, closeTo(0.0, 1e-6));
    });

    test('0.8 = 上限不透明度', () {
      expect(ChatBg.dimColor(0.8).a, closeTo(0.8, 1e-6));
    });

    test('非法 dim 走 clampDim 回退默认 → 0.3', () {
      expect(ChatBg.dimColor(-1).a, closeTo(ChatBg.defaultDim, 1e-6));
      expect(ChatBg.dimColor(9).a, closeTo(ChatBg.defaultDim, 1e-6));
      // 颜色计算全程不抛异常
      expect(() => ChatBg.dimColor(double.nan), returnsNormally);
    });
  });

  group('背景相对路径归一化 normalizeRelPath', () {
    test('正常相对路径原样返回（去空白）', () {
      expect(ChatBg.normalizeRelPath('chat_bg/bg1.jpg'), 'chat_bg/bg1.jpg');
      expect(ChatBg.normalizeRelPath('  chat_bg/bg1.png  '),
          'chat_bg/bg1.png');
    });

    test('空串 / null / 非字符串 → null', () {
      expect(ChatBg.normalizeRelPath(''), isNull);
      expect(ChatBg.normalizeRelPath('   '), isNull);
      expect(ChatBg.normalizeRelPath(null), isNull);
      expect(ChatBg.normalizeRelPath(123), isNull);
      expect(ChatBg.normalizeRelPath(<String, dynamic>{}), isNull);
    });

    test('含上跳段 .. 视为非法（防穿越）', () {
      expect(ChatBg.normalizeRelPath('../secret.jpg'), isNull);
      expect(ChatBg.normalizeRelPath('chat_bg/../../x.jpg'), isNull);
      expect(ChatBg.normalizeRelPath('chat_bg\\..\\x.jpg'), isNull);
    });

    test('文件名里含 .. 但不是独立路径段 → 合法', () {
      expect(ChatBg.normalizeRelPath('chat_bg/bg..1.jpg'),
          'chat_bg/bg..1.jpg');
    });
  });

  group('路径解析与存在性判定', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('agn_bg105_'));
    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('无配置 → 无文件、判定无背景（零变化）', () {
      expect(ChatBg.resolveFile(tmp.path, ''), isNull);
      expect(ChatBg.resolveFile(tmp.path, null), isNull);
      expect(ChatBg.hasBackground(tmp.path, ''), isFalse);
      expect(ChatBg.hasBackground(tmp.path, null), isFalse);
    });

    test('dataDir 缺失 → 无文件、判定无背景', () {
      expect(ChatBg.resolveFile(null, 'chat_bg/a.jpg'), isNull);
      expect(ChatBg.resolveFile('', 'chat_bg/a.jpg'), isNull);
      expect(ChatBg.hasBackground(null, 'chat_bg/a.jpg'), isFalse);
    });

    test('配置了但文件不存在 → 判定无背景（失效降级）', () {
      expect(ChatBg.hasBackground(tmp.path, 'chat_bg/missing.jpg'), isFalse);
    });

    test('文件真实存在且非空 → 判定有背景', () async {
      final dir = Directory('${tmp.path}/${ChatBg.dirName}')
        ..createSync(recursive: true);
      final f = File('${dir.path}/bg1.jpg')..writeAsBytesSync([1, 2, 3, 4]);
      expect(ChatBg.hasBackground(tmp.path, 'chat_bg/bg1.jpg'), isTrue);
      expect(ChatBg.resolveFile(tmp.path, 'chat_bg/bg1.jpg')!.path, f.path);
    });

    test('空文件视为无效（避免 0 字节脏文件把背景弄黑）', () {
      final dir = Directory('${tmp.path}/${ChatBg.dirName}')
        ..createSync(recursive: true);
      File('${dir.path}/empty.jpg').writeAsBytesSync(<int>[]);
      expect(ChatBg.hasBackground(tmp.path, 'chat_bg/empty.jpg'), isFalse);
    });

    test('文件被手动删除后立刻回落到无背景态', () {
      final dir = Directory('${tmp.path}/${ChatBg.dirName}')
        ..createSync(recursive: true);
      final f = File('${dir.path}/bg2.jpg')..writeAsBytesSync([9, 9]);
      expect(ChatBg.hasBackground(tmp.path, 'chat_bg/bg2.jpg'), isTrue);
      f.deleteSync();
      expect(ChatBg.hasBackground(tmp.path, 'chat_bg/bg2.jpg'), isFalse);
    });

    test('绝对路径配置原样使用（兼容手工写入）', () {
      final f = File('${tmp.path}/abs.jpg')..writeAsBytesSync([7]);
      expect(ChatBg.resolveFile(tmp.path, f.path)!.path, f.path);
      expect(ChatBg.hasBackground(tmp.path, f.path), isTrue);
    });

    test('上跳段配置不解析（防越权读取）', () {
      expect(ChatBg.resolveFile(tmp.path, '../x.jpg'), isNull);
      expect(ChatBg.hasBackground(tmp.path, '../x.jpg'), isFalse);
    });
  });

  group('落盘命名与扩展名推断', () {
    test('扩展名推断', () {
      expect(ChatBg.extensionOf('a.jpg'), 'jpg');
      expect(ChatBg.extensionOf('a.JPEG'), 'jpeg');
      expect(ChatBg.extensionOf('a.png'), 'png');
      expect(ChatBg.extensionOf('/tmp/x/photo.webp'), 'webp');
      expect(ChatBg.extensionOf('noext'), 'jpg');
      expect(ChatBg.extensionOf(''), 'jpg');
      expect(ChatBg.extensionOf(null), 'jpg');
      expect(ChatBg.extensionOf('weird.!!!'), 'jpg'); // 非字母数字回退 jpg
    });

    test('文件名含时间戳防覆盖', () {
      expect(ChatBg.copyFileName('a.png', epochMs: 1234), 'bg1234.png');
      expect(ChatBg.copyFileName('a.JPG', epochMs: 5), 'bg5.jpg');
    });

    test('copyInto 拷贝到持久目录并返回相对路径', () async {
      final tmp = Directory.systemTemp.createTempSync('agn_bg105_copy_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final src = File('${tmp.path}/src.png')..writeAsBytesSync([1, 2, 3]);
      final destDir = Directory('${tmp.path}/${ChatBg.dirName}');
      final rel = await ChatBg.copyInto(src, destDir,
          epochMs: 999, originalName: 'src.png');
      expect(rel, 'chat_bg/bg999.png');
      final copied = File('${destDir.path}/bg999.png');
      expect(copied.existsSync(), isTrue);
      expect(copied.lengthSync(), 3);
      // 拷贝后即可被判定为有效背景
      expect(ChatBg.hasBackground(tmp.path, rel), isTrue);
      // 原图删除后背景依旧可用（持久化目的达成）
      src.deleteSync();
      expect(ChatBg.hasBackground(tmp.path, rel), isTrue);
    });
  });

  group('配置键常量', () {
    test('键名与规格一致', () {
      expect(ChatBg.pathKey, 'chat_bg_path');
      expect(ChatBg.dimKey, 'chat_bg_dim');
      expect(ChatBg.dirName, 'chat_bg');
    });
  });
}
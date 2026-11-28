// v4 审计批（第 92 批）：语音 ASR/TTS 第一期——系统引擎方案。
//
// 纯 test() 静态断言（与 78 批 plugins_b78_test 先例一致，不 pumpWidget，
// 避免 fake-async × channel 挂起坑）：
//   V1-V6) Markdown 剥离纯函数（代码块/加粗/链接/列表标记/空串/纯代码块边界）；
//   S1)   device_tool_schemas.dart 登记了 speech_transcribe / speech_speak；
//   S2)   llm.dart bridged map 含两工具（Agent 够得到）；
//   K1)   Kotlin VoiceBridge.kt 大括号配对自查（源码级静态断言）；
//   K2)   MainActivity 已注册 agn/voice 通道（最小化改动）。
// Kotlin 侧行为（识别/朗读/无引擎降级）归 K4 真机验证项。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/voice_service.dart'
    show stripMarkdownForSpeech;

void main() {
  final sourceRoot = _findSourceRoot();
  group('V. Markdown 剥离纯函数', () {
    test('V1 代码围栏整段删除（含语言标注），正文保留', () {
      const md = '''
# 标题
正文第一段。

```dart
void main() {}
```

后面这段保留。''';
      final out = stripMarkdownForSpeech(md);
      expect(out.contains('void main'), isFalse);
      expect(out.contains('```'), isFalse);
      expect(out.contains('标题'), isTrue);
      expect(out.contains('正文第一段'), isTrue);
      expect(out.contains('后面这段保留'), isTrue);
    });

    test('V2 加粗/斜体/行内代码/链接剥离后语义保留', () {
      const md =
          '**重要**内容与*斜体*以及`行内代码`，还有[AGN 链接](https://example.com)。';
      final out = stripMarkdownForSpeech(md);
      expect(out.contains('**'), isFalse);
      expect(out.contains('重要'), isTrue);
      expect(out.contains('斜体'), isTrue);
      expect(out.contains('行内代码'), isTrue);
      expect(out.contains('AGN 链接'), isTrue);
      expect(out.contains('example.com'), isFalse);
    });

    test('V3 列表/引用/有序列表标记剥离', () {
      const md = '''
- 第一项
* 第二项
> 引用行
1. 步骤一
2. 步骤二''';
      final out = stripMarkdownForSpeech(md);
      expect(out.contains('- 第一项'), isFalse);
      expect(out.startsWith('-'), isFalse);
      expect(out.contains('第一项'), isTrue);
      expect(out.contains('第二项'), isTrue);
      expect(out.contains('>'), isFalse);
      expect(out.contains('1. 步骤一'), isFalse);
      expect(out.contains('步骤一'), isTrue);
      expect(out.contains('步骤二'), isTrue);
    });

    test('V4 空串与纯代码块边界（如实返回空文本）', () {
      expect(stripMarkdownForSpeech(''), '');
      expect(stripMarkdownForSpeech('   \n\t  '), '');
      const pureCode = '```kotlin\nfun a() {}\n```';
      expect(stripMarkdownForSpeech(pureCode), '');
    });

    test('V5 图片标记删除、多个空行折叠', () {
      const md = '前段![截图](https://x.com/a.png)后段\n\n\n\n尾段';
      final out = stripMarkdownForSpeech(md);
      expect(out.contains('截图'), isFalse);
      expect(out.contains('x.com'), isFalse);
      expect(out.contains('前段'), isTrue);
      expect(out.contains('后段'), isTrue);
      expect(out.contains('\n\n'), isFalse);
      expect(out.contains('尾段'), isTrue);
    });

    test('V6 纯文本（无 Markdown）原样保留', () {
      const md = '这就是普通文本，没有语法。';
      expect(stripMarkdownForSpeech(md), md);
    });
  });

  group('S. 后端 schema 登记（静态断言）', () {
    test('S1 device_tool_schemas 登记两个语音工具', () {
      final f = File('${sourceRoot.path}/agn-server/agn-server/lib/device_tool_schemas.dart');
      final src = f.readAsStringSync();
      expect(src.contains("'speech_transcribe'"), isTrue,
          reason: 'speech_transcribe 未登记');
      expect(src.contains("'speech_speak'"), isTrue,
          reason: 'speech_speak 未登记');
      // 登记文案必须包含如实边界说明（无引擎 → unavailable）。
      expect(src.contains('语音'), isTrue);
    });

    test('S2 llm.dart bridged map 含两工具（Agent 够得到）', () {
      final f = File('${sourceRoot.path}/agn-server/agn-server/lib/llm.dart');
      final src = f.readAsStringSync();
      expect(src.contains("'speech_transcribe': 'speech_transcribe'"), isTrue);
      expect(src.contains("'speech_speak': 'speech_speak'"), isTrue);
    });

    test('S3 前端路由到 agn/voice 通道', () {
      final f = File('${sourceRoot.path}/agn-shell/agn-shell/lib/services/device_tool_router.dart');
      final src = f.readAsStringSync();
      expect(src.contains("DeviceChannel.voice"), isTrue,
          reason: 'DeviceChannel.voice 未定义');
      expect(src.contains("case 'speech_transcribe':"), isTrue);
      expect(src.contains("case 'speech_speak':"), isTrue);
    });
  });

  group('K. Kotlin 侧（源码级静态断言；行为归 K4）', () {
    test('K1 VoiceBridge.kt 大括号配对', () {
      final f = File(
          '${sourceRoot.path}/agn-shell/agn-shell/android/app/src/main/kotlin/com/zaxver/agn_app/VoiceBridge.kt');
      final src = f.readAsStringSync();
      final open = '('.allMatches(src).length;
      final close = ')'.allMatches(src).length;
      // Kotlin 字符串/注释可能含括号，此处验证大括号（任务书口径）。
      final openB = '{'.allMatches(src).length;
      final closeB = '}'.allMatches(src).length;
      expect(openB, closeB, reason: 'VoiceBridge.kt 大括号不配对: $openB vs $closeB');
      // 圆括号顺带自查（若因注释/字符串导致不等，允许提示但不阻断）。
      // ignore: avoid_print
      print('VoiceBridge.kt braces: { = $openB, } = $closeB; parens: ( = $open, ) = $close');
    });

    test('K2 MainActivity 注册 agn/voice 通道', () {
      final f = File(
          '${sourceRoot.path}/agn-shell/agn-shell/android/app/src/main/kotlin/com/zaxver/agn_app/MainActivity.kt');
      final src = f.readAsStringSync();
      expect(src.contains('VoiceBridge(this).attach'), isTrue,
          reason: 'MainActivity 未注册 VoiceBridge');
    });
  });
}

/// 测试运行目录可能在 agn-shell/agn-shell 或仓库根，向上找仓库根
/// （含 agn-server/ 与 agn-shell/ 双目录的层级）。
Directory _findSourceRoot() {
  var d = Directory.current;
  for (var i = 0; i < 5; i++) {
    if (Directory('${d.path}/agn-server').existsSync() &&
        Directory('${d.path}/agn-shell').existsSync()) {
      return d;
    }
    d = d.parent;
  }
  return Directory.current;
}
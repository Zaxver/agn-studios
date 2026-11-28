// v4 审计批（第 91 批）：解除语音 G3/G8 红线——口径对齐 12-A 全量移植。
//
// 本批为纯注释 / 声明级修改（不实现任何语音功能，实现归语音批），
// 故测试为源码级断言（读文件文本钉死口径，防止红线注释回潮）：
//  T1  api_v1429.dart 不含「永久红线」（语音红线已解除；G8 语义以
//      「永久排除项」措辞保留，与 tool_pkg.dart 既有口径一致）
//  T2  api_v1430.dart 同上
//  T3  native_capabilities.dart 含语音能力条目新口径（12-A 全量移植 /
//      移植中 / 归语音批三要素）
//  T4  三处锚点均不再含「音频/语音永久排除」旧口径
//  T5  本批未伪造功能：三处锚点不含任何语音工具 / 端点 / 通道方法实现
//      （红线解除只改口径，代码未动——功能实现归语音批）
//  T6  native_capabilities.dart 矩阵结构未变（仍是 18 项 /
//      media_generation_silent 条目保持 needs_device 诚实状态）
import 'dart:io';

import 'package:test/test.dart';

const Set<String> kAnchorFiles = <String>{
  'lib/api_v1429.dart',
  'lib/api_v1430.dart',
  'lib/native_capabilities.dart',
};

String _read(String rel) =>
    File('lib/${rel.split('/').skip(1).join('/')}').readAsStringSync();

void main() {
  group('第 91 批 · 红线解除口径（源码级断言）', () {
    test('T1 api_v1429.dart 不含「永久红线」', () {
      final s = _read('lib/api_v1429.dart');
      expect(s.contains('永久红线'), isFalse,
          reason: '语音 G3 红线已解除，注释不得再称「永久红线」');
    });

    test('T2 api_v1430.dart 不含「永久红线」', () {
      final s = _read('lib/api_v1430.dart');
      expect(s.contains('永久红线'), isFalse,
          reason: '语音 G3 红线已解除，注释不得再称「永久红线」');
    });

    test('T3 native_capabilities.dart 含语音能力条目新口径', () {
      final s = _read('lib/native_capabilities.dart');
      // 12-A 全量移植
      expect(s.contains('12-A'), isTrue, reason: '必须声明按 v4 12-A 全量移植');
      expect(s.contains('全量移植'), isTrue, reason: '必须声明全量移植');
      // 移植中（如实标注，不冒充已完成）
      expect(s.contains('移植中'), isTrue, reason: '必须如实标注移植中');
      // 实现归语音批
      expect(s.contains('归语音批'), isTrue, reason: '必须声明实现归语音批');
      // 条目标题已从「静默媒体生成」改为语音条目
      expect(s.contains('语音/媒体生成'), isTrue,
          reason: 'media_generation_silent 条目标题应为语音能力条目');
      expect(s.contains('静默媒体生成'), isFalse,
          reason: '旧「静默媒体生成」占位标题应被替换');
      // 红线解除声明 + 决策依据
      expect(s.contains('终局批示'), isTrue, reason: '应引用 2026-11-24 终局批示');
      expect(s.contains('G3「完全静音」红线'), isTrue,
          reason: '应明确 G3 静音红线已解除');
      expect(s.contains('未冒充完成'), isTrue, reason: '诚实口径保持');
    });

    test('T4 三处锚点均不再含「音频/语音永久排除」旧口径', () {
      // 语音旧口径的精确指纹：「音频/语音永久排除」「音频语音能力」。
      // 注意「永久排除」字样本身仍可出现于 G8 在线市场语境（合法保留）；
      // 「完全静音」仅允许作为旧红线名称被引用以声明其解除（见 T3），
      // 不得再作为现行规定出现。
      for (final f in kAnchorFiles) {
        final s = _read(f);
        expect(s.contains('音频/语音永久排除'), isFalse,
            reason: '$f 不得再含语音永久排除旧口径原句');
        expect(s.contains('音频语音能力'), isFalse,
            reason: '$f 不得再含旧口径原句（音频语音能力）');
        expect(s.contains('无音频/语音能力'), isFalse,
            reason: '$f 不得再含旧口径原句（无音频/语音能力）');
      }
    });

    test('T5 红线解除仅口径级：锚点未混入任何语音功能代码', () {
      // 本批严禁实现语音功能（实现归语音批）。红线解除只改注释与
      // 能力矩阵声明文本，不应出现任何语音工具 / REST 端点 / 通道方法。
      const forbiddenTokens = <String>[
        "'/api/voice",
        "'/api/tts",
        "'/api/stt",
        "'/api/speech",
        'agn/voice.',
        'agn/tts.',
        'agn/stt.',
        'agn/speech.',
        'synthesizeSpeech',
        'synthesize_speech',
        'speech_to_text',
        'SpeechToText',
        'TextToSpeech',
        'RECORD_AUDIO',
      ];
      for (final f in kAnchorFiles) {
        final s = _read(f);
        for (final t in forbiddenTokens) {
          expect(s.contains(t), isFalse,
              reason: '$f 出现功能级语音代码 $t——本批只解除红线口径');
        }
      }
    });

    test('T6 native_capabilities.dart 矩阵结构未变（18 项 / 诚实状态）', () {
      // 本批只改注释与条目声明文本；矩阵结构与既有测试契约保持零变化，
      // 既有 v1429_native_capabilities_test / v1433_capability_wiring_test
      // 仍应全绿（本测试只做轻量结构复核，完整契约由上述测试钉死）。
      final s = _read('lib/native_capabilities.dart');
      expect(s.contains('恰好 18 项'), isTrue, reason: '18 项契约注释保留');
      expect(
        RegExp(r"id: 'media_generation_silent'").hasMatch(s),
        isTrue,
        reason: '条目 id 保持 media_generation_silent（契约不可动）',
      );
      // 语音条目状态仍是 needs_device（诚实：移植中，未冒充已完成）
      final m = RegExp(
        r"id: 'media_generation_silent',\s*\n\s*title:[^\n]*\n\s*group:[^\n]*\n\s*status:\s*NativeCapabilityStatus\.(\w+)",
      ).firstMatch(s);
      expect(m, isNotNull, reason: 'media_generation_silent 条目结构应可解析');
      expect(m!.group(1), 'needsDevice',
          reason: '语音条目须保持 needsDevice（移植中，非完成态）');
    });
  });
}

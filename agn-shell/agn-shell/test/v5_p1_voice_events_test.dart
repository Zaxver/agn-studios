// v5 审计语音域批：P1-3 / P1-3b / P2-5 / P1-4 / P1-5。
//
// 纯 test() 静态断言（92 批先例口径，不 pumpWidget 避免 fake-async ×
// channel 挂起坑）：
//   T1-T3)  P1-3：VoiceBridge.kt 注册 UtteranceProgressListener 推
//           onTtsDone/onTtsStart；main_screen 事件订阅含两分支 + 兜底
//           轮询放宽 30s。
//   T4)     P1-3b：router 的 speech_speak 'stop' 短路映射 ttsStop（不再
//           被当文本读出）。
//   T5-T6)  P2-5：_endVoiceInput 3.5s 超时不再静默——partial 落框 /
//           空则「识别超时，请重试」提示文案存在。
//   T7-T9)  P1-4：voice_settings 归一化 auto_read（含非法值兜底）；
//           main_screen done 钩子接 _autoSpeakReply；设置页有开关。
//   T10-T13) P1-5：kVoiceLangs 七档；rate/pitch 钳制；设置页有语速/
//           音调滑条与语言下拉；asrStart/ttsSpeak 跟随 vs.lang。
library;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/voice_settings.dart';

void main() {
  final sourceRoot = _findSourceRoot();
  final shellPath = '${sourceRoot.path}/agn-shell/agn-shell';

  group('T. P1-3 TTS 完成事件（源码级静态断言）', () {
    test('T1 VoiceBridge.kt 注册 UtteranceProgressListener 推 onTtsDone', () {
      final f = File(
          '$shellPath/android/app/src/main/kotlin/com/zaxver/agn_app/VoiceBridge.kt');
      final src = f.readAsStringSync();
      expect(src.contains('setOnUtteranceProgressListener'), isTrue,
          reason: 'P1-3 未注册 UtteranceProgressListener');
      expect(src.contains('pushEvent("onTtsDone"'), isTrue,
          reason: 'P1-3 未推 onTtsDone 事件');
      expect(src.contains('pushEvent("onTtsStart"'), isTrue,
          reason: 'P1-3 未推 onTtsStart 事件');
      // Deprecated 两参 onError 也须覆盖（旧机型回调）。
      expect(src.contains('onError(utteranceId: String?, errorCode: Int)'), isTrue,
          reason: 'P1-3 未覆盖 Deprecated 两参 onError');
    });

    test('T2 main_screen 事件订阅含 onTtsDone/onTtsStart 分支', () {
      final f = File('$shellPath/lib/screens/main_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains("'onTtsDone'"), isTrue,
          reason: '前端未订阅 onTtsDone 事件');
      expect(src.contains("'onTtsStart'"), isTrue,
          reason: '前端未订阅 onTtsStart 事件');
    });

    test('T3 兜底轮询从 2s 放宽 30s（事件驱动为主）', () {
      final f = File('$shellPath/lib/screens/main_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains('Duration(seconds: 30)'), isTrue,
          reason: 'P1-3 兜底轮询未放宽到 30s');
      // _pollTtsDone 函数体内不得残留 2s 轮询（其他功能的 2s 定时器不涉）。
      final idx = src.indexOf('void _pollTtsDone()');
      expect(idx, greaterThanOrEqualTo(0), reason: '找不到 _pollTtsDone');
      final seg = src.substring(idx, idx + 800);
      expect(seg.contains('Duration(seconds: 2)'), isFalse,
          reason: '_pollTtsDone 仍残留 2s 轮询');
      expect(seg.contains('Duration(seconds: 30)'), isTrue,
          reason: '_pollTtsDone 兜底间隔非 30s');
    });
  });

  group('B. P1-3b speech_speak stop 短路', () {
    test('T4 router 对 text==stop 短路映射 ttsStop', () {
      final f = File('$shellPath/lib/services/device_tool_router.dart');
      final src = f.readAsStringSync();
      expect(src.contains("case 'speech_speak':"), isTrue);
      // 短路逻辑：stop 字符串映射到 ttsStop（不再入 TTS 队列被读出）。
      final idx =
          src.indexOf("case 'speech_speak':", src.indexOf('v5 审计 P1-3b') - 300);
      expect(idx, greaterThanOrEqualTo(0), reason: '找不到短路分支');
      final seg = src.substring(idx, idx + 500);
      expect(seg.contains('stop'), isTrue,
          reason: 'speech_speak 无 stop 短路');
      expect(seg.contains('ttsStop'), isTrue,
          reason: 'stop 未映射 ttsStop');
    });
  });

  group('O. P2-5 ASR 超时兜底不再静默', () {
    test('T5 超时 Timer 处理 partial 落框 + 空提示文案', () {
      final f = File('$shellPath/lib/screens/main_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains('识别超时，已填入识别中的部分结果'), isTrue,
          reason: 'P2-5 partial 落框提示缺失');
      expect(src.contains('识别超时，请重试'), isTrue,
          reason: 'P2-5 空结果提示缺失');
    });

    test('T6 l10n 四字典含超时两条', () {
      for (final p in [
        '$shellPath/lib/l10n/app_strings.dart',
        '$shellPath/lib/l10n/app_strings_extra.dart',
      ]) {
        final src = File(p).readAsStringSync();
        expect(src.contains('识别超时，已填入识别中的部分结果'), isTrue,
            reason: '$p 缺 partial 落框词条');
        expect(src.contains('识别超时，请重试'), isTrue,
            reason: '$p 缺重试词条');
      }
    });
  });

  group('A. P1-4 自动朗读', () {
    test('T7 voice_settings 归一化 auto_read（非法值兜底 false）', () {
      expect(normalizeVoiceSettings(null).autoRead, isFalse);
      expect(normalizeVoiceSettings({}).autoRead, isFalse);
      expect(normalizeVoiceSettings({'auto_read': true}).autoRead, isTrue);
      expect(normalizeVoiceSettings({'auto_read': 'true'}).autoRead, isTrue);
      expect(normalizeVoiceSettings({'auto_read': '1'}).autoRead, isTrue);
      expect(normalizeVoiceSettings({'auto_read': 'garbage'}).autoRead,
          isFalse);
      expect(normalizeVoiceSettings({'auto_read': 0}).autoRead, isFalse);
      expect(normalizeVoiceSettings({'auto_read': 2}).autoRead, isTrue);
    });

    test('T8 main_screen done 钩子接 _autoSpeakReply', () {
      final f = File('$shellPath/lib/screens/main_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains('_autoSpeakReply(bodyText)'), isTrue,
          reason: 'P1-4 done 钩子未接自动朗读');
      expect(src.contains('vs.autoRead'), isTrue,
          reason: '自动朗读未读开关');
    });

    test('T9 设置页有自动朗读开关（写 config.voice.auto_read）', () {
      final f = File('$shellPath/lib/screens/settings_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains('回复完成自动朗读'), isTrue,
          reason: '设置页缺自动朗读开关');
      expect(src.contains("'auto_read': v"), isTrue,
          reason: '开关未写 config.voice.auto_read');
    });
  });

  group('L. P1-5 语音设置（语言/语速/音调）', () {
    test('T10 kVoiceLangs 七档（BCP-47）', () {
      expect(kVoiceLangs.length, 7);
      expect(kVoiceLangs.first.$1, 'zh-CN');
      expect(kVoiceLangs.any((e) => e.$1 == 'ja-JP'), isTrue);
      expect(kVoiceLangs.any((e) => e.$1 == 'ko-KR'), isTrue);
      expect(voiceLangLabel('zh-CN'), contains('简体'));
      expect(voiceLangLabel('xx-XX'), 'xx-XX');
    });

    test('T11 rate/pitch 钳制（0.1–3.0；非法值兜底 1.0）', () {
      final s1 = normalizeVoiceSettings({'rate': 99.0, 'pitch': 0.0});
      expect(s1.rate, 3.0);
      expect(s1.pitch, 0.1);
      final s2 = normalizeVoiceSettings({'rate': 'x', 'pitch': -5});
      expect(s2.rate, 1.0);
      expect(s2.pitch, 0.1);
      final s3 = normalizeVoiceSettings({'rate': 0.5, 'pitch': 1.7});
      expect(s3.rate, 0.5);
      expect(s3.pitch, 1.7);
    });

    test('T12 设置页有语言下拉 + 双滑条（写 config.voice）', () {
      final f = File('$shellPath/lib/screens/settings_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains('朗读语速'), isTrue, reason: '缺语速滑条');
      expect(src.contains('朗读音调'), isTrue, reason: '缺音调滑条');
      expect(src.contains("'lang': v"), isTrue, reason: '缺语言下拉');
      expect(src.contains("'rate': v"), isTrue, reason: '滑条未写 rate');
      expect(src.contains("'pitch': v"), isTrue, reason: '滑条未写 pitch');
    });

    test('T13 asrStart/ttsSpeak 跟随 vs.lang / vs.rate / vs.pitch', () {
      final f = File('$shellPath/lib/screens/main_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains('asrStart(vs.lang)'), isTrue,
          reason: '识别未跟随设置语言');
      expect(src.contains('lang: vs.lang, rate: vs.rate, pitch: vs.pitch'),
          isTrue,
          reason: '朗读未跟随语言/语速/音调');
    });
  });
}

/// 测试运行目录可能在 agn-shell/agn-shell 或仓库根，向上找仓库根。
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
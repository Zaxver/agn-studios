// v5 审计语音域批：P0-4 / P0-5 / S-5。
//
// 纯 test() 静态断言 + 纯函数单测（92 批先例口径）：
//   P1)  P0-4：Provider 注册表（kAsrProviderIds/kTtsProviderIds/
//        标签/Key 提示）；DashScope 端点归一与 session.update 帧；
//        Volcengine 鉴权头；OpenAI/Qwen/MiniMax 请求构造；MiniMax
//        响应解析与 hex 解码；VoiceSettings provider 归一化。
//   P2)  P0-5：detectSherpaModelDir 四文件齐全才可用；缺任一文件
//        如实返回 null（降级链入口）；sherpa 档在注册表。
//   S1-S3) S-5：FloatingChatChannel 语音按钮（Kotlin 回调
//        onVoiceTouch + Dart install 参数 + updateInput 落框）；
//        debug_screen 全链路接线（ASR 事件 + auto_read 朗读钩子）。
library;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/voice_providers.dart';
import 'package:agn_app/services/voice_settings.dart';

void main() {
  final sourceRoot = _findSourceRoot();
  final shellPath = '${sourceRoot.path}/agn-shell/agn-shell';

  group('P. P0-4 云语音 Provider 抽象层', () {
    test('P1 注册表与标签（ASR 4 档 + TTS 4 档 + sherpa）', () {
      expect(kAsrProviderIds, containsAll(['system', 'dashscope', 'volcengine']));
      expect(kAsrProviderIds, contains('sherpa'), reason: 'P0-5 sherpa 档缺失');
      expect(kTtsProviderIds, containsAll(['system', 'openai', 'qwen', 'minimax']));
      expect(voiceProviderLabel('system'), '系统引擎');
      expect(voiceProviderLabel('dashscope'), contains('DashScope'));
      expect(voiceProviderLabel('unknown-x'), 'unknown-x');
      expect(voiceProviderKeyHint('system'), isNull);
      expect(voiceProviderKeyHint('openai'), isNotNull);
      expect(voiceProviderKeyHint('sherpa'), isNotNull,
          reason: 'sherpa 档应有模型提示而非 Key 提示');
    });

    test('P2 DashScope 端点归一 + session.update 帧', () {
      const c = DashScopeAsrConfig(apiKey: 'sk-test', language: 'zh-CN');
      // 默认端点已含 model 查询参数（不再补）。
      final ep = c.endpoint();
      expect(ep.startsWith('wss://dashscope.aliyuncs.com'), isTrue);
      expect(ep.contains('model=qwen3-asr-flash-realtime'), isTrue);
      // 旧 /inference 路径归一到 /realtime。
      const c2 = DashScopeAsrConfig(
          websocketUrl:
              'wss://dashscope.aliyuncs.com/api-ws/v1/inference?model=x');
      expect(c2.endpoint().contains('/realtime'), isTrue);
      // session.update 帧结构（RikkaHub DashScopeASRController 同源）。
      final upd = c.sessionUpdateEvent();
      expect(upd['type'], 'session.update');
      final session = upd['session'] as Map<String, dynamic>;
      expect(session['input_audio_format'], 'pcm');
      expect(session['sample_rate'], 16000);
      final td = session['turn_detection'] as Map<String, dynamic>;
      expect(td['type'], 'server_vad');
      final ap = c.audioAppendEvent('QUJD');
      expect(ap['type'], 'input_audio_buffer.append');
      expect(ap['audio'], 'QUJD');
      expect(c.sessionFinishEvent()['type'], 'session.finish');
    });

    test('P3 DashScope 事件解析（delta/final/error/未知）', () {
      final delta = parseDashScopeAsrEvent(
          '{"type":"conversation.item.input_audio_transcription.delta","delta":"你好"}');
      expect(delta['type'], 'delta');
      expect(delta['text'], '你好');
      final fin = parseDashScopeAsrEvent(
          '{"type":"conversation.item.input_audio_transcription.completed","transcript":"你好世界"}');
      expect(fin['type'], 'final');
      expect(fin['text'], '你好世界');
      final err = parseDashScopeAsrEvent(
          '{"type":"error","error":{"message":"bad key"}}');
      expect(err['type'], 'error');
      expect(err['error'], 'bad key');
      final bad = parseDashScopeAsrEvent('not-json');
      expect(bad['type'], 'invalid');
      final unknown = parseDashScopeAsrEvent('{"type":"session.created"}');
      expect(unknown['type'], 'session.created');
    });

    test('P4 Volcengine 鉴权头 + 请求体', () {
      const c = VolcengineAsrConfig(apiKey: 'vk-123');
      final h = c.authHeaders();
      expect(h['X-Api-App-Key'], 'app');
      expect(h['X-Api-Access-Key'], 'vk-123');
      expect(h['X-Api-Resource-Id'], 'volc.seedasr.sauc.duration');
      final body = c.requestPayload();
      final audio = body['audio'] as Map<String, dynamic>;
      expect(audio['format'], 'pcm');
      expect(audio['rate'], 16000);
      final req = body['request'] as Map<String, dynamic>;
      expect(req['model_name'], 'bigmodel');
    });

    test('P5 三家 TTS 请求构造（url/headers/body）', () {
      const o = OpenAiTtsRequest(
          baseUrl: 'https://api.openai.com/v1', apiKey: 'sk-1', text: 'hi');
      expect(o.url(), 'https://api.openai.com/v1/audio/speech');
      expect(o.headers()['Authorization'], 'Bearer sk-1');
      expect(o.body()['input'], 'hi');
      expect(o.body()['response_format'], 'mp3');
      const q = QwenTtsRequest(apiKey: 'sk-2', text: '你好');
      expect(q.url(),
          'https://dashscope.aliyuncs.com/api/v1/services/audio/tts/SpeechSynthesizer');
      expect((q.body()['input'] as Map)['text'], '你好');
      const m = MinimaxTtsRequest(apiKey: 'mm-3', text: '世界');
      expect(m.url(), 'https://api.minimax.chat/v1/t2a_v2');
      final mb = m.body();
      expect(mb['stream'], false);
      expect((mb['voice_setting'] as Map)['voice_id'], 'male-qn-qingse');
    });

    test('P6 MiniMax 响应解析 + hex 解码', () {
      final ok = parseMinimaxTtsResponse(
          '{"base_resp":{"status_code":0},"data":{"audio":"414243"}}');
      expect(ok['ok'], isTrue);
      expect(ok['audio_hex'], '414243');
      expect(hexToBytes('414243'), [65, 66, 67]);
      final err = parseMinimaxTtsResponse(
          '{"base_resp":{"status_code":1004,"status_msg":"bad voice"}}');
      expect(err['ok'], isFalse);
      expect(err['error'], contains('1004'));
      expect(parseMinimaxTtsResponse('garbage')['ok'], isFalse);
      expect(parseMinimaxTtsResponse('{"data":{}}')['ok'], isFalse);
      expect(() => hexToBytes('ABC'), throwsFormatException);
      expect(() => hexToBytes('ZZ'), throwsFormatException);
    });

    test('P7 VoiceSettings 归一化 provider 字段（非法兜底 system）', () {
      expect(normalizeVoiceSettings(null).asrProvider, 'system');
      expect(normalizeVoiceSettings(null).ttsProvider, 'system');
      expect(normalizeVoiceSettings({'asr_provider': 'dashscope'}).asrProvider,
          'dashscope');
      expect(normalizeVoiceSettings({'tts_provider': 'minimax'}).ttsProvider,
          'minimax');
      expect(normalizeVoiceSettings({'asr_provider': 'bogus'}).asrProvider,
          'system');
      expect(normalizeVoiceSettings({'tts_provider': ''}).ttsProvider,
          'system');
    });

    test('P8 CloudVoiceBridge.kt 存在 + MainActivity 注册 + 大括号配对', () {
      final f = File(
          '$shellPath/android/app/src/main/kotlin/com/zaxver/agn_app/CloudVoiceBridge.kt');
      expect(f.existsSync(), isTrue, reason: 'CloudVoiceBridge.kt 未创建');
      final src = f.readAsStringSync();
      expect('{'.allMatches(src).length, '}'.allMatches(src).length,
          reason: 'CloudVoiceBridge.kt 大括号不配对');
      expect(src.contains('cloudTtsFetch'), isTrue);
      expect(src.contains('cloudTtsPlay'), isTrue);
      expect(src.contains('onCloudTtsDone'), isTrue);
      final ma = File(
          '$shellPath/android/app/src/main/kotlin/com/zaxver/agn_app/MainActivity.kt')
          .readAsStringSync();
      expect(ma.contains('CloudVoiceBridge(this).attach'), isTrue,
          reason: 'MainActivity 未注册 CloudVoiceBridge');
    });

    test('P9 前端云 TTS 链路（Key 池预检 + 失败降级）', () {
      final f = File('$shellPath/lib/screens/main_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains('_speakCloudTts'), isTrue,
          reason: '云 TTS 执行方法缺失');
      expect(src.contains("_buildTtsRequest"), isTrue,
          reason: '请求构造分派缺失');
      expect(src.contains("ttsProvider != 'system'"), isTrue,
          reason: '云 TTS 分支未接');
      expect(src.contains('vs.ttsProvider'), isTrue);
    });

    test('P10 设置页 Provider 双下拉（写 config.voice.asr/tts_provider）', () {
      final f = File('$shellPath/lib/screens/settings_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains("{'asr_provider': v}"), isTrue,
          reason: 'ASR Provider 下拉未落');
      expect(src.contains("{'tts_provider': v}"), isTrue,
          reason: 'TTS Provider 下拉未落');
    });
  });

  group('F. P0-5 sherpa 本地离线回退', () {
    test('F1 detectSherpaModelDir：四文件齐全才可用', () {
      final found = <String>[];
      final dir = detectSherpaModelDir(['/x/y'],
          fileExists: (p) {
            found.add(p);
            return true;
          });
      expect(dir, '/x/y/$kSherpaModelDirName');
      // 四文件都探测过。
      for (final f in kSherpaModelFiles) {
        expect(found.contains('/x/y/$kSherpaModelDirName/$f'), isTrue,
            reason: '未探测 $f');
      }
    });

    test('F2 缺任一文件如实返回 null（降级链入口）', () {
      // encoder 缺失。
      final miss = detectSherpaModelDir(['/x'],
          fileExists: (p) => !p.contains('encoder'));
      expect(miss, isNull);
      // 全缺（默认 fileExists=false）。
      expect(detectSherpaModelDir(['/a', '/b']), isNull);
      // 多目录：第一个缺、第二个齐 → 命中第二个。
      final second = detectSherpaModelDir(['/miss', '/ok'],
          fileExists: (p) => p.startsWith('/ok'));
      expect(second, isNotNull);
      expect(second!.startsWith('/ok'), isTrue);
    });

    test('F3 main_screen 决策链 + 回退提示 + sherpa 搜索目录', () {
      final f = File('$shellPath/lib/screens/main_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains('_resolveAsrProvider'), isTrue,
          reason: 'P0-5 决策链缺失');
      expect(src.contains('sherpa_model_missing'), isTrue);
      expect(src.contains('asr_key_missing'), isTrue);
      expect(src.contains('kSherpaSearchDirs'), isTrue);
      // 回退提示文案（用户可感知，不再静默）。
      expect(src.contains('已回退系统引擎'), isTrue);
    });

    test('F4 l10n 四字典含回退提示词条', () {
      for (final p in [
        '$shellPath/lib/l10n/app_strings.dart',
        '$shellPath/lib/l10n/app_strings_extra.dart',
      ]) {
        final src = File(p).readAsStringSync();
        expect(src.contains('本地离线模型未下载'), isTrue, reason: '$p 缺 sherpa 回退词条');
        expect(src.contains('云识别 Key 缺失'), isTrue, reason: '$p 缺 Key 回退词条');
      }
    });
  });

  group('S. S-5 悬浮窗语音通话', () {
    test('S1 Kotlin 语音按钮 + onVoiceTouch 回调 + updateInput', () {
      final f = File(
          '$shellPath/android/app/src/main/kotlin/com/zaxver/agn_app/FloatingChatChannel.kt');
      final src = f.readAsStringSync();
      expect(src.contains('voiceBtn'), isTrue, reason: '语音按钮缺失');
      expect(src.contains('onVoiceTouch'), isTrue, reason: '触摸回调未推 Dart');
      expect(src.contains('"updateInput"'), isTrue, reason: 'updateInput 未注册');
      // 大括号配对自查。
      expect('{'.allMatches(src).length, '}'.allMatches(src).length,
          reason: 'FloatingChatChannel.kt 大括号不配对');
    });

    test('S2 Dart 通道 onVoiceTouch 回调 + updateInput 落框', () {
      final f = File('$shellPath/lib/services/floating_chat_channel.dart');
      final src = f.readAsStringSync();
      expect(src.contains("case 'onVoiceTouch'"), isTrue);
      expect(src.contains('_onVoiceTouch'), isTrue);
      expect(src.contains('static Future<Map<String, dynamic>?> updateInput'),
          isTrue);
    });

    test('S3 debug_screen 全链路（ASR 事件 + auto_read 朗读钩子）', () {
      final f = File('$shellPath/lib/screens/debug_screen.dart');
      final src = f.readAsStringSync();
      expect(src.contains('onVoiceTouch:'), isTrue,
          reason: '语音按钮回调未接线');
      expect(src.contains('VoiceChannel.asrStart'), isTrue,
          reason: '未接 ASR 启动');
      expect(src.contains('onAsrFinal'), isTrue, reason: '未订阅 final 事件');
      expect(src.contains('FloatingChatChannel.updateInput'), isTrue,
          reason: '识别结果未落浮层输入框');
      expect(src.contains('vs.autoRead'), isTrue,
          reason: 'auto_read 朗读钩子未接');
      expect(src.contains('VoiceChannel.ttsSpeak'), isTrue,
          reason: '回复自动朗读未接');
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
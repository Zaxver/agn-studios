// v4 需求清单 12-A（第九十二批）：语音 ASR/TTS 第一期——系统引擎方案（Dart 侧封装）。
//
// 通道：agn/voice → VoiceBridge.kt（SpeechRecognizer / TextToSpeech）。
// 能力面：
//   - ASR：asrStart(lang) / asrStop / asrCancel / asrAvailable；
//     partial + final 两级结果事件（onAsrPartial / onAsrFinal）；
//   - TTS：ttsSpeak(text, lang, rate, pitch) / ttsStop / ttsStatus；
//     完成事件 onTtsDone（v5 P1-3：UtteranceProgressListener 事件驱动，
//     前端不再 2s 轮询 ttsStatus）；
//
// 如实边界（与 SystemChannel._safe 同口径）：
// - 插件缺失/通道异常一律 ok:false，绝不冒充成功；
// - 设备无识别引擎 / 无 TTS 数据 → unavailable:true，由调用方如实提示；
// - [stripMarkdownForSpeech] 为朗读前的 Markdown 粗略剥离纯函数
//   （去代码围栏/加粗/链接语法符/列表标记，不追求完美），可离线单测。
library;

import 'dart:async';

import 'package:flutter/services.dart';

/// Markdown → 纯文本（朗读用粗略剥离）：
/// 1. 整段删除代码围栏（```...```）内容（朗读代码没有意义）；
/// 2. 行内代码 `x` → x；加粗/斜体 **x** / *x* / __x__ → x；
/// 3. 链接 [文本](url) → 文本；图片 ![alt](url) → 删除；
/// 4. 标题/列表/引用标记（# ## - * > 1. 等）行首剥离；
/// 5. 多余空行折叠，首尾空白去除。
/// 空串 / 纯代码块 → 空串（调用方按空文本如实处理）。
/// 注：Dart replaceAll 不解析 $1 捕获引用（与 JS 不同），捕获组
/// 替换一律走 replaceAllMapped。
String stripMarkdownForSpeech(String md) {
  if (md.isEmpty) return '';
  var s = md;
  // 1. 代码围栏整段删除（含语言标注），非闭合时删到结尾。
  s = s.replaceAll(RegExp(r'```[\s\S]*?(```|$)'), ' ');
  // 2. 行内代码 / 加粗 / 斜体（捕获组 → replaceAllMapped）。
  s = s.replaceAllMapped(RegExp(r'`([^`\n]*)`'), (m) => m[1] ?? '');
  s = s.replaceAllMapped(RegExp(r'\*\*\*([^*\n]+)\*\*\*'), (m) => m[1] ?? '');
  s = s.replaceAllMapped(RegExp(r'\*\*([^*\n]+)\*\*'), (m) => m[1] ?? '');
  s = s.replaceAllMapped(RegExp(r'__([^_\n]+)__'), (m) => m[1] ?? '');
  s = s.replaceAllMapped(
      RegExp(r'(?<![*\w])\*([^*\n]+)\*(?![*\w])'), (m) => m[1] ?? '');
  // 3. 链接 [文本](url) → 文本；图片 ![alt](url) 删除。
  s = s.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), ' ');
  s = s.replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1] ?? '');
  // 4. 行首标记：标题 / 无序列表 / 有序列表 / 引用 / 任务项。
  s = s.replaceAll(
    RegExp(r'^\s*(?:#{1,6}|>|[-*+]|\d+[.)]|\[[ xX]\])\s+', multiLine: true),
    '',
  );
  // 5. 空白折叠 + 首尾修剪。
  s = s.replaceAll(RegExp(r'\n{2,}'), '\n');
  s = s.replaceAll(RegExp(r'[ \t]{2,}'), ' ');
  return s.trim();
}

/// 单例语音通道封装。
class VoiceChannel {
  static const MethodChannel _ch = MethodChannel('agn/voice');

  /// partial / final 识别结果流（asrStart 前订阅有效）。
  static final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();
  static Stream<Map<String, dynamic>> get events => _events.stream;

  static bool _handlerInstalled = false;

  static void _ensureHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _ch.setMethodCallHandler((call) async {
      // 事件方法名（onAsrPartial / onAsrFinal / onAsrError / onAsrReady /
      // onTtsInit）与参数一起并入事件 map，__method 供订阅方分派。
      _events.add(Map<String, dynamic>.from(call.arguments as Map? ?? {})
        ..['__method'] = call.method);
      return null;
    });
  }

  static Future<Map<String, dynamic>> _call(String method,
      [Map<String, dynamic>? args]) async {
    try {
      _ensureHandler();
      final r = await _ch.invokeMethod<dynamic>(method, args ?? const {});
      if (r is Map) return Map<String, dynamic>.from(r);
      return <String, dynamic>{'ok': false, 'error': 'invalid_channel_result'};
    } on MissingPluginException {
      return <String, dynamic>{
        'ok': false,
        'error': 'voice_unavailable',
        'unavailable': true,
      };
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': e.toString()};
    }
  }

  /// 是否有可用的系统识别引擎（不弹任何 UI）。
  static Future<bool> asrAvailable() async =>
      (await _call('asrAvailable'))['available'] == true;

  /// 开始语音识别（长按说话）。[lang] 由设置页语音分组持久化
  /// （config.voice.lang，P1-5：默认 zh-CN，不再全链路硬编码）。
  static Future<Map<String, dynamic>> asrStart(
          [String lang = 'zh-CN']) =>
      _call('asrStart', {'lang': lang});

  /// 结束识别（松手）：等 final 结果事件。
  static Future<Map<String, dynamic>> asrStop() => _call('asrStop');

  /// 放弃识别（取消）。
  static Future<Map<String, dynamic>> asrCancel() => _call('asrCancel');

  /// 朗读文本（lang 默认跟随识别语言；rate/pitch 由设置页语音分组
  /// 持久化——P1-5：config.voice.rate / config.voice.pitch）。
  /// 完成事件 onTtsDone（P1-3：Kotlin UtteranceProgressListener 推送）。
  static Future<Map<String, dynamic>> ttsSpeak(String text,
          {String lang = 'zh-CN', double rate = 1.0, double pitch = 1.0}) =>
      _call('ttsSpeak',
          {'text': text, 'lang': lang, 'rate': rate, 'pitch': pitch});

  /// 停止朗读。
  static Future<Map<String, dynamic>> ttsStop() => _call('ttsStop');

  /// TTS 引擎状态。
  static Future<Map<String, dynamic>> ttsStatus() => _call('ttsStatus');
}

/// v5 审计 P0-4：云语音 Provider 通道封装（agn/cloud_voice →
/// CloudVoiceBridge.kt）。Dart 配置层（voice_providers.dart）构造
/// url/body/headers，本类执行 HTTP 下载 + MediaPlayer 播放；
/// 完成/出错事件 onCloudTtsDone 走 [events]（与系统 TTS 同一事件流，
/// 供 UI 统一收尾）。
class CloudVoiceChannel {
  static const MethodChannel _ch = MethodChannel('agn/cloud_voice');

  /// 下载云端 TTS 音频：POST [url]（[body] JSON 字符串）→ 落盘 →
  /// 返回 {ok, path?, bytes?}。调用方（main_screen 云 TTS 分支）负责
  /// Key 缺失预检与失败降级系统引擎（P0-5 fallback 链）。
  static Future<Map<String, dynamic>> ttsFetch({
    required String url,
    required String body,
    Map<String, String> headers = const {},
  }) async {
    try {
      final r = await _ch.invokeMethod<dynamic>('cloudTtsFetch',
          {'url': url, 'body': body, 'headers': headers});
      if (r is Map) return Map<String, dynamic>.from(r);
      return <String, dynamic>{'ok': false, 'error': 'invalid_channel_result'};
    } on MissingPluginException {
      return <String, dynamic>{
        'ok': false,
        'error': 'cloud_voice_unavailable',
        'unavailable': true,
      };
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': e.toString()};
    }
  }

  /// 播放已下载的音频文件（path 来自 ttsFetch）。
  static Future<Map<String, dynamic>> ttsPlay(String path) async {
    try {
      final r = await _ch.invokeMethod<dynamic>('cloudTtsPlay', {'path': path});
      if (r is Map) return Map<String, dynamic>.from(r);
      return <String, dynamic>{'ok': false, 'error': 'invalid_channel_result'};
    } on MissingPluginException {
      return <String, dynamic>{
        'ok': false,
        'error': 'cloud_voice_unavailable',
        'unavailable': true,
      };
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': e.toString()};
    }
  }

  /// 停止云端播放（幂等）。
  static Future<Map<String, dynamic>> ttsStop() async {
    try {
      final r = await _ch.invokeMethod<dynamic>('cloudTtsStop');
      if (r is Map) return Map<String, dynamic>.from(r);
      return <String, dynamic>{'ok': false, 'error': 'invalid_channel_result'};
    } on MissingPluginException {
      return <String, dynamic>{'ok': false, 'error': 'cloud_voice_unavailable'};
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': e.toString()};
    }
  }
}
// v5 审计 P1-4 / P1-5：语音设置（自动朗读 + 语言/语速/音调）纯函数层。
//
// 配置落 config.voice 段（PATCH /api/config 深合并，旧数据文件零迁移
// ——与 v1.4.23 起新键不预置约定一致，读取方缺省兜底）：
//   voice: {
//     auto_read: false,     // P1-4：回复完成自动朗读（默认关）
//     lang: 'zh-CN',        // P1-5：识别/朗读语言（BCP-47）
//     rate: 1.0,            // P1-5：TTS 语速（0.1–3.0）
//     pitch: 1.0,           // P1-5：TTS 音调（0.1–3.0）
//     asr_provider: 'system', // P0-4：ASR Provider（system/dashscope/volcengine）
//     tts_provider: 'system', // P0-4：TTS Provider（system/openai/qwen/minimax）
//   }
//
// 全部为无副作用纯函数（含缺省兜底 + 范围钳制），可离线单测；
/// 设置页（_VoicePage）读、main_screen（语音链路）读同一份归一化结果。
library;
import 'voice_providers.dart' show kAsrProviderIds, kTtsProviderIds;

/// 归一化后的语音设置快照。
class VoiceSettings {
  const VoiceSettings({
    this.autoRead = false,
    this.lang = 'zh-CN',
    this.rate = 1.0,
    this.pitch = 1.0,
    this.asrProvider = 'system',
    this.ttsProvider = 'system',
  });

  /// P1-4：回复完成自动朗读最后一条助手消息（默认关）。
  final bool autoRead;

  /// P1-5：识别 / 朗读语言（BCP-47；默认 zh-CN，与既有链路缺省一致）。
  final String lang;

  /// P1-5：TTS 语速（0.1–3.0，默认 1.0；通道 Kotlin 侧同样 coerce）。
  final double rate;
  /// P1-5：TTS 音调（0.1–3.0，默认 1.0）。
  final double pitch;
  /// P0-4：ASR Provider（system/dashscope/volcengine；默认 system）。
  final String asrProvider;
  /// P0-4：TTS Provider（system/openai/qwen/minimax；默认 system）。
  final String ttsProvider;
}

/// 归一化 config.voice 段 → [VoiceSettings]（非法/缺失一律缺省兜底，
/// 绝不抛异常——与 llm.dart _cfgMap 同口径）。
VoiceSettings normalizeVoiceSettings(dynamic raw) {
  if (raw is! Map) return const VoiceSettings();
  bool pickBool(String key, bool def) {
    final v = raw[key];
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final s = v.toLowerCase().trim();
      if (s == 'true' || s == '1') return true;
      if (s == 'false' || s == '0') return false;
    }
    return def;
  }

  double pickClamp(String key, double def) {
    final v = raw[key];
    final d = v is num
        ? v.toDouble()
        : double.tryParse(v?.toString() ?? '') ?? def;
    return d.clamp(0.1, 3.0);
  }

  final lang = (raw['lang'] ?? '').toString().trim();
  String pickProvider(String key, List<String> allowed) {
    final v = (raw[key] ?? '').toString().trim();
    return allowed.contains(v) ? v : 'system';
  }
  return VoiceSettings(
    autoRead: pickBool('auto_read', false),
    lang: lang.isEmpty ? 'zh-CN' : lang,
    rate: pickClamp('rate', 1.0),
    pitch: pickClamp('pitch', 1.0),
    asrProvider: pickProvider('asr_provider', kAsrProviderIds),
    ttsProvider: pickProvider('tts_provider', kTtsProviderIds),
  );
}

/// P1-5：语音语言候选（BCP-47 → 显示名）。
/// 与系统引擎兼容的常用档位（SpeechRecognizer / TTS 都按 locale 分派）。
const List<(String, String)> kVoiceLangs = <(String, String)>[
  ('zh-CN', '中文（简体，大陆）'),
  ('zh-TW', '中文（繁體，台灣）'),
  ('zh-HK', '中文（粤語，香港）'),
  ('en-US', 'English (US)'),
  ('en-GB', 'English (UK)'),
  ('ja-JP', '日本語'),
  ('ko-KR', '한국어'),
];

/// P1-5：语言显示名（未知代码原样返回）。
String voiceLangLabel(String code) {
  for (final (c, label) in kVoiceLangs) {
    if (c == code) return label;
  }
  return code;
}

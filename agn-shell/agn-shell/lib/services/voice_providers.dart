// v5 审计 P0-4：云语音 Provider 抽象层（Dart 侧配置层）。
//
// 矩阵对标 RikkaHub（6 ASR + 13 TTS）与 dsh-go（5 模 ASR）——本批
// 落 2 家 WS 流式 ASR（DashScope qwen3-asr-flash-realtime / Volcengine
// sauc bigmodel）+ 3 家 HTTP TTS（OpenAI /audio/speech、Qwen
// /services/audio/tts、MiniMax），全部零新依赖（http 包已有）。
//
// 分层（任务书口径：Dart 配置层与 Kotlin WS 客户端分层落）：
//   Dart 侧（本文件）：Provider 注册表 + 请求构造 + 响应解析纯函数，
//     可离线单测；真实网络执行由调用方注入 executor（与 A2b 模板、
//     search fallback 同款注入式架构）。
//   Kotlin 侧（CloudVoiceBridge.kt）：AudioRecord 采集 + WebSocket
//     推流 + MediaPlayer 播放（真执行，真机行为归 K4）。
//
// Provider 选择落 config.voice：asr_provider（system/sherpa/dashscope/
// volcengine）与 tts_provider（system/openai/qwen/minimax）——键引用既有
// Key 池（store.keys 的 prov 名），绝不另存明文 Key。
library;
import 'dart:convert' show jsonDecode;

/// ASR Provider 标识（system = 既有系统引擎方案，缺省）。
/// sherpa = P0-5 本地离线档（dsh-go zipformer 同款路线；模型目录
/// 缺失时 normalizeVoiceSettings 不归一到 sherpa，如实降级 system
/// 并在设置页提示——不硬撑不伪造）。
const List<String> kAsrProviderIds = <String>[
  'system',
  'sherpa',
  'dashscope',
  'volcengine',
];

/// TTS Provider 标识（system = 既有系统引擎方案，缺省）。
const List<String> kTtsProviderIds = <String>[
  'system',
  'openai',
  'qwen',
  'minimax',
];

/// Provider 显示名（未知 id 原样返回）。
String voiceProviderLabel(String id) => switch (id) {
      'system' => '系统引擎',
      'sherpa' => '本地离线（sherpa-onnx）',
      'dashscope' => 'DashScope（阿里云）',
      'volcengine' => 'Volcengine（火山引擎）',
      'openai' => 'OpenAI TTS',
      'qwen' => 'Qwen TTS（百炼）',
      'minimax' => 'MiniMax TTS',
      _ => id,
    };
/// Provider 需要的 Key 提示（system 无需 Key）。
String? voiceProviderKeyHint(String id) => switch (id) {
      'system' => null,
      'sherpa' => '需要下载双语 zipformer 模型到应用目录（断网可用；'
          '未下载时自动回退系统引擎）',
      'dashscope' => '需要在「API Keys」添加提供商 dashscope 的 Key',
      'volcengine' => '需要在「API Keys」添加提供商 volcengine 的 Key',
      'openai' => '需要在「API Keys」添加提供商 openai 的 Key',
      'qwen' => '需要在「API Keys」添加提供商 qwen 的 Key',
      'minimax' => '需要在「API Keys」添加提供商 minimax 的 Key',
      _ => null,
    };
/// v5 审计 P0-5：sherpa 本地离线档的模型目录（dsh-go 同款双语
/// zipformer int8 四文件布局；文件缺失 = 目录不可用 = 如实降级）。
const List<String> kSherpaModelFiles = <String>[
  'tokens.txt',
  'encoder-epoch-99-avg-1.onnx',
  'decoder-epoch-99-avg-1.onnx',
  'joiner-epoch-99-avg-1.onnx',
];
/// sherpa 模型目录名（dsh-go streaming_asr 同源命名）。
const String kSherpaModelDirName =
    'sherpa-ncnn-streaming-zipformer-bilingual-zh-en';
/// 检测 [dirs] 里第一个文件齐全的 sherpa 模型目录（同步版，设置页
/// 与链路共用；无可用目录返回 null = P0-5 如实降级 system）。
String? detectSherpaModelDir(List<String> dirs,
    {bool Function(String path) fileExists = _never}) {
  for (final d in dirs) {
    var dir = d;
    if (!dir.endsWith(kSherpaModelDirName)) {
      dir = dir.endsWith('/') ? '$dir$kSherpaModelDirName' : '$dir/$kSherpaModelDirName';
    }
    var allPresent = true;
    for (final f in kSherpaModelFiles) {
      if (!fileExists('$dir/$f')) {
        allPresent = false;
        break;
      }
    }
    if (allPresent) return dir;
  }
  return null;
}
bool _never(String path) => false;

/// DashScope realtime ASR 会话配置（endpoint 归一 + session.update 帧，
/// 事件序列与 RikkaHub DashScopeASRController 同源：input_audio_buffer.append
/// base64 PCM → conversation.item.input_audio_transcription.* 文本增量）。
class DashScopeAsrConfig {
  const DashScopeAsrConfig({
    this.apiKey = '',
    this.websocketUrl = 'wss://dashscope.aliyuncs.com/api-ws/v1/realtime',
    this.model = 'qwen3-asr-flash-realtime',
    this.language = '',
    this.sampleRate = 16000,
  });

  final String apiKey;
  final String websocketUrl;
  final String model;
  final String language;
  final int sampleRate;

  /// 归一 endpoint：/api-ws/v1/inference 旧路径映射 /realtime，
  /// 无 model 查询参数时补 ?model=（与 RikkaHub websocketEndpoint() 同源）。
  String endpoint() {
    var e = websocketUrl.trim();
    e = e.replaceAll('/api-ws/v1/inference', '/api-ws/v1/realtime');
    final sep = e.contains('?') ? '&' : '?';
    return e.contains('model=') ? e : '$e${sep}model=$model';
  }

  Map<String, dynamic> sessionUpdateEvent() => {
        'event_id': 'evt_session_update',
        'type': 'session.update',
        'session': {
          'input_audio_format': 'pcm',
          'sample_rate': sampleRate,
          'input_audio_transcription': {
            if (language.isNotEmpty) 'language': language,
          },
          'turn_detection': {
            'type': 'server_vad',
            'threshold': 0.0,
            'silence_duration_ms': 400,
          },
        },
      };

  /// PCM16LE 帧 → input_audio_buffer.append 帧（base64 音频）。
  Map<String, dynamic> audioAppendEvent(String base64Pcm) => {
        'event_id': 'evt_${DateTime.now().millisecondsSinceEpoch}',
        'type': 'input_audio_buffer.append',
        'audio': base64Pcm,
      };

  /// 结束帧（服务端收尾出 final 转写）。
  Map<String, dynamic> sessionFinishEvent() => {
        'event_id': 'evt_session_finish_${DateTime.now().millisecondsSinceEpoch}',
        'type': 'session.finish',
      };
}

/// 服务端事件解析（纯函数：JSON 字符串 → 事件记录）。
/// 返回 {type, text?, error?}——delta/completed 合并增量文本、
/// error 与 session.finished 如实透传，未知事件 type 原样返回。
Map<String, dynamic> parseDashScopeAsrEvent(String raw) {
  dynamic j;
  try {
    j = jsonDecode(raw);
  } catch (_) {
    return {'type': 'invalid', 'error': 'bad_json'};
  }
  if (j is! Map) return {'type': 'invalid', 'error': 'bad_json'};
  final type = (j['type'] ?? '').toString();
  switch (type) {
    case 'conversation.item.input_audio_transcription.delta':
      return {'type': 'delta', 'text': (j['delta'] ?? '').toString()};
    case 'conversation.item.input_audio_transcription.completed':
      return {
        'type': 'final',
        'text': (j['transcript'] ?? '').toString().trim(),
      };
    case 'conversation.item.input_audio_transcription.failed':
      final err = j['error'];
      return {
        'type': 'error',
        'error': err is Map
            ? (err['message'] ?? 'asr_failed').toString()
            : 'asr_failed',
      };
    case 'error':
      final err = j['error'];
      return {
        'type': 'error',
        'error': err is Map
            ? (err['message'] ?? 'asr_error').toString()
            : 'asr_error',
      };
    case 'session.finished':
      return {'type': 'finished'};
    default:
      return {'type': type};
  }
}

/// Volcengine SAUC ASR：V3 二进制帧协议（全双工）——header 4 字节
/// + payload size + gzip(请求 JSON) / 裸 PCM；与 RikkaHub
/// VolcengineASRProtocol 同源。此处只落请求构造与配置；
/// 二进制成帧在 Kotlin 侧（真执行层）。
class VolcengineAsrConfig {
  const VolcengineAsrConfig({
    this.apiKey = '',
    this.websocketUrl =
        'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async',
    this.resourceId = 'volc.seedasr.sauc.duration',
    this.language = '',
    this.silenceDurationMs = 800,
  });

  final String apiKey;
  final String websocketUrl;
  final String resourceId;
  final String language;
  final int silenceDurationMs;

  /// 初始请求 JSON（鉴权 + 音频格式 + 二遍识别）。
  Map<String, dynamic> requestPayload() => {
        'user': {'uid': 'agn_app'},
        'audio': {
          'format': 'pcm',
          'codec': 'raw',
          'rate': 16000,
          'bits': 16,
          'channel': 1,
          if (language.isNotEmpty) 'language': language,
        },
        'request': {
          'model_name': 'bigmodel',
          'enable_itn': true,
          'enable_punc': true,
          'show_utterances': true,
          'result_type': 'full',
          'enable_nonstream': true,
          'end_window_size': silenceDurationMs.clamp(300, 5000),
        },
      };

  /// WS 鉴权头（X-Api-App-Key / X-Api-Access-Key / X-Api-Resource-Id）。
  Map<String, String> authHeaders() => {
        'X-Api-App-Key': 'app',
        'X-Api-Access-Key': apiKey,
        'X-Api-Resource-Id': resourceId,
      };
}

/// OpenAI 兼容 TTS 请求构造（POST {base}/audio/speech → mp3 bytes）。
/// 适配 OpenAI / Groq / SiliconFlow / MiniMax 等所有 /audio/speech
/// 兼容端点（RikkaHub OpenAITTSProvider 同源协议）。
class OpenAiTtsRequest {
  const OpenAiTtsRequest({
    required this.baseUrl,
    required this.apiKey,
    required this.text,
    this.model = 'gpt-4o-mini-tts',
    this.voice = 'alloy',
    this.format = 'mp3',
  });

  final String baseUrl;
  final String apiKey;
  final String text;
  final String model;
  final String voice;
  final String format;

  String url() =>
      '${baseUrl.trimRight()}/audio/speech';

  Map<String, String> headers() => {
        'Authorization': 'Bearer $apiKey',
        'Content-Type': 'application/json',
      };

  Map<String, dynamic> body() => {
        'model': model,
        'input': text,
        'voice': voice,
        'response_format': format,
      };
}

/// Qwen TTS（百炼 SpeechSynthesizer HTTP 端点，非 SSE 简化路径：
/// 直接 POST JSON → wav 二进制，与 RikkaHub QwenTTSProvider
/// SSE 解析同源端点；此处按非流式 wav 交付，SSE 属真机验证项）。
class QwenTtsRequest {
  const QwenTtsRequest({
    required this.apiKey,
    required this.text,
    this.model = 'qwen-audio-3.0-tts-flash',
    this.voice = 'longanhuan_v3.6',
    this.sampleRate = 24000,
    this.baseUrl =
        'https://dashscope.aliyuncs.com/api/v1',
  });

  final String apiKey;
  final String text;
  final String model;
  final String voice;
  final int sampleRate;
  final String baseUrl;

  String url() => '${baseUrl.trimRight()}/services/audio/tts/SpeechSynthesizer';

  Map<String, String> headers() => {
        'Authorization': 'Bearer $apiKey',
        'Content-Type': 'application/json',
      };

  Map<String, dynamic> body() => {
        'model': model,
        'input': {
          'text': text,
          'voice': voice,
          'format': 'wav',
          'sample_rate': sampleRate,
        },
      };
}

/// MiniMax TTS（t2a_v2 端点，JSON 里 base64 音频）。
class MinimaxTtsRequest {
  const MinimaxTtsRequest({
    required this.apiKey,
    required this.text,
    this.model = 'speech-02-hd',
    this.voice = 'male-qn-qingse',
    this.baseUrl = 'https://api.minimax.chat/v1',
  });

  final String apiKey;
  final String text;
  final String model;
  final String voice;
  final String baseUrl;

  String url() => '${baseUrl.trimRight()}/t2a_v2';

  Map<String, String> headers() => {
        'Authorization': 'Bearer $apiKey',
        'Content-Type': 'application/json',
      };

  Map<String, dynamic> body() => {
        'model': model,
        'text': text,
        'stream': false,
        'voice_setting': {
          'voice_id': voice,
          'speed': 1.0,
          'vol': 1.0,
          'pitch': 1.0,
        },
        'audio_setting': {
          'sample_rate': 32000,
          'bitrate': 128000,
          'format': 'mp3',
          'channel': 1,
        },
      };
}

/// MiniMax t2a_v2 响应解析：data.audio 为 hex 编码音频（官方 v2 契约），
/// base_resp.status_code != 0 如实报错。
Map<String, dynamic> parseMinimaxTtsResponse(String raw) {
  dynamic j;
  try {
    j = jsonDecode(raw);
  } catch (_) {
    return {'ok': false, 'error': 'bad_json'};
  }
  if (j is! Map) return {'ok': false, 'error': 'bad_json'};
  final baseResp = j['base_resp'];
  if (baseResp is Map && (baseResp['status_code'] ?? 0) != 0) {
    return {
      'ok': false,
      'error': 'minimax ${baseResp['status_code']}: '
          '${baseResp['status_msg'] ?? ''}',
    };
  }
  final data = j['data'];
  final audio = data is Map ? data['audio'] : null;
  if (audio is! String || audio.isEmpty) {
    return {'ok': false, 'error': 'no_audio_in_response'};
  }
  return {'ok': true, 'audio_hex': audio};
}

/// hex 字符串 → bytes（MiniMax v2 音频解码；非法 hex 抛 FormatException，
/// 由调用方如实报错）。
List<int> hexToBytes(String hex) {
  if (hex.length % 2 != 0) throw const FormatException('hex length odd');
  final out = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    final b = int.tryParse(hex.substring(i, i + 2), radix: 16);
    if (b == null) throw const FormatException('invalid hex');
    out.add(b);
  }
  return out;
}

// jsonDecode 直接来自 dart:convert（hex 解码同源基础库），
// 供本文件两个解析函数复用——本文件保持零 Flutter 依赖。

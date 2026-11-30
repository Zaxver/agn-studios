/// v1.4.25：模型能力注册表 + 内置供应商预设 + 分任务模型 + 连接测试规格。
/// 纯函数 / 纯数据，无网络 / 无 IO。
library;

import 'dart:convert';

import 'provider_spec.dart';

/// 单个模型的能力描述。
class ModelCapability {
  final String id;
  /// 支持的输入/输出模态，如 ['text', 'image']。
  final List<String> modalities;
  final int contextWindow;
  final bool tools;
  final bool vision;
  /// 每百万 token 价格（可空）。
  final double? inputPrice;
  final double? outputPrice;
  /// 审计 2026-11 §二.14：限速细粒度（可空 = 未登记/不限）。
  final int? rpm;
  final int? tpm;

  const ModelCapability({
    required this.id,
    this.modalities = const ['text'],
    this.contextWindow = 8192,
    this.tools = true,
    this.vision = false,
    this.inputPrice,
    this.outputPrice,
    this.rpm,
    this.tpm,
  });
  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'modalities': modalities,
        'contextWindow': contextWindow,
        'tools': tools,
        'vision': vision,
        if (inputPrice != null) 'inputPrice': inputPrice,
        if (outputPrice != null) 'outputPrice': outputPrice,
        if (rpm != null) 'rpm': rpm,
        if (tpm != null) 'tpm': tpm,
      };
  factory ModelCapability.fromJson(Map<String, dynamic> j) => ModelCapability(
        id: j['id']?.toString() ?? '',
        modalities: _stringList(j['modalities']) ?? const <String>['text'],
        contextWindow: _asInt(j['contextWindow'] ?? j['context_window']) ?? 8192,
        tools: j['tools'] is bool ? j['tools'] as bool : true,
        vision: j['vision'] is bool ? j['vision'] as bool : false,
        inputPrice: _asDouble(j['inputPrice']),
        outputPrice: _asDouble(j['outputPrice']),
        rpm: _asInt(j['rpm']),
        tpm: _asInt(j['tpm']),
      );
}

/// 内置供应商预设。
class ProviderPreset {
  final String name;
  final String base;

  /// [protocolName] 的输出值之一。
  final String protocol;
  final List<String> models;

  const ProviderPreset({
    required this.name,
    required this.base,
    required this.protocol,
    required this.models,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'base': base,
        'protocol': protocol,
        'models': models,
      };
}

/// 内置供应商预设（v4 三章基准 17 家全覆盖）。
/// protocol 字符串与 [protocolName] 输出一致：
/// openai_chat / openai_responses / anthropic_messages / google_generative。
const List<ProviderPreset> builtinProviderPresets = <ProviderPreset>[
  ProviderPreset(
    name: 'OpenAI',
    base: 'https://api.openai.com/v1',
    protocol: 'openai_chat',
    models: <String>['gpt-4o', 'gpt-4o-mini', 'gpt-4.1'],
  ),
  ProviderPreset(
    name: 'OpenAI Responses',
    base: 'https://api.openai.com/v1',
    protocol: 'openai_responses',
    models: <String>['gpt-4o', 'o3-mini'],
  ),
  ProviderPreset(
    name: 'Anthropic',
    base: 'https://api.anthropic.com',
    protocol: 'anthropic_messages',
    models: <String>['claude-3-5-sonnet-latest', 'claude-3-7-sonnet-latest'],
  ),
  ProviderPreset(
    name: 'Google Gemini',
    base: 'https://generativelanguage.googleapis.com',
    protocol: 'google_generative',
    models: <String>['gemini-1.5-pro', 'gemini-2.0-flash'],
  ),
  ProviderPreset(
    name: 'DeepSeek',
    base: 'https://api.deepseek.com/v1',
    protocol: 'openai_chat',
    models: <String>['deepseek-chat', 'deepseek-reasoner'],
  ),
  ProviderPreset(
    name: 'Moonshot',
    base: 'https://api.moonshot.cn/v1',
    protocol: 'openai_chat',
    models: <String>['moonshot-v1-8k', 'moonshot-v1-128k'],
  ),
  ProviderPreset(
    name: 'Groq',
    base: 'https://api.groq.com/openai/v1',
    protocol: 'openai_chat',
    models: <String>['llama-3.3-70b-versatile', 'llama-3.1-8b-instant'],
  ),
  ProviderPreset(
    name: 'OpenRouter',
    base: 'https://openrouter.ai/api/v1',
    protocol: 'openai_chat',
    models: <String>['openai/gpt-4o', 'anthropic/claude-3.5-sonnet'],
  ),
  ProviderPreset(
    name: 'Ollama',
    base: 'http://localhost:11434/v1',
    protocol: 'openai_chat',
    models: <String>['llama3.1', 'qwen2.5'],
  ),
  ProviderPreset(
    name: 'LM Studio',
    base: 'http://localhost:1234/v1',
    protocol: 'openai_chat',
    models: <String>['local-model'],
  ),
  ProviderPreset(
    name: '硅基流动 SiliconFlow',
    base: 'https://api.siliconflow.cn/v1',
    protocol: 'openai_chat',
    models: <String>['Qwen/Qwen2.5-72B-Instruct', 'deepseek-ai/DeepSeek-V3'],
  ),
  ProviderPreset(
    name: '智谱 GLM',
    base: 'https://open.bigmodel.cn/api/paas/v4',
    protocol: 'openai_chat',
    models: <String>['glm-4-plus', 'glm-4-flash'],
  ),
  ProviderPreset(
    name: '阿里通义',
    base: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    protocol: 'openai_chat',
    models: <String>['qwen-plus', 'qwen-max'],
  ),
  ProviderPreset(
    name: 'Mimo（小米）',
    base: 'https://api.xiaomimimo.com/v1',
    protocol: 'openai_chat',
    models: <String>['mimo-v2.6-pro', 'mimo-v2.6-flash'],
  ),
  ProviderPreset(
    name: 'Mimo Token 计划',
    base: 'https://token-plan-cn.xiaomimimo.com/v1',
    protocol: 'openai_chat',
    models: <String>['mimo-v2.6-pro', 'mimo-v2.6-flash'],
  ),
  ProviderPreset(
    name: 'Together AI',
    base: 'https://api.together.xyz/v1',
    protocol: 'openai_chat',
    models: <String>[
      'meta-llama/Llama-3.3-70B-Instruct-Turbo',
      'deepseek-ai/DeepSeek-V3',
    ],
  ),
  ProviderPreset(
    name: 'MiniMax',
    base: 'https://api.minimax.chat/v1',
    protocol: 'openai_chat',
    models: <String>['MiniMax-M3.1-Flash', 'MiniMax-M3'],
  ),
  ProviderPreset(
    name: 'Codex',
    base: 'https://api.openai.com/v1',
    protocol: 'openai_responses',
    models: <String>['gpt-4o', 'o3-mini'],
  ),
];

/// 模型能力注册表。
class ModelRegistry {
  final Map<String, ModelCapability> _caps = <String, ModelCapability>{};

  ModelRegistry([Iterable<ModelCapability> caps = const <ModelCapability>[]]) {
    for (final c in caps) {
      upsert(c);
    }
  }

  void upsert(ModelCapability c) => _caps[c.id] = c;

  ModelCapability? lookup(String id) => _caps[id];

  /// 命中注册表用 vision 字段；否则按 id 字符串猜测。
  bool supportsVision(String id) {
    final c = lookup(id);
    return c != null ? c.vision : _guessVision(id);
  }

  /// 命中注册表用 tools 字段；否则默认 true。
  bool supportsTools(String id) {
    final c = lookup(id);
    return c != null ? c.tools : true;
  }

  int contextWindow(String id, {int fallback = 8192}) =>
      lookup(id)?.contextWindow ?? fallback;

  int get size => _caps.length;

  String toJson() => jsonEncode(<String, dynamic>{
        'models': _caps.values.map((ModelCapability c) => c.toJson()).toList(),
      });

  /// 容错：非法 JSON / 形状不符返回空注册表。
  static ModelRegistry fromJson(String s) {
    try {
      final j = jsonDecode(s);
      if (j is! Map) return ModelRegistry();
      final list = j['models'];
      if (list is! List) return ModelRegistry();
      final caps = <ModelCapability>[];
      for (final e in list) {
        final m = _asStringDynamicMap(e);
        if (m != null) caps.add(ModelCapability.fromJson(m));
      }
      return ModelRegistry(caps);
    } catch (_) {
      return ModelRegistry();
    }
  }

  /// 解析 models.dev 风格 `{provider: {models: {id: {...}}}}`，容错。
  static ModelRegistry fromModelsDev(String json) {
    try {
      final j = jsonDecode(json);
      if (j is! Map) return ModelRegistry();
      final caps = <ModelCapability>[];
      for (final providerEntry in j.values) {
        final pe = _asStringDynamicMap(providerEntry);
        if (pe == null) continue;
        final models = pe['models'];
        if (models is! Map) continue;
        models.forEach((dynamic id, dynamic v) {
          final m = _asStringDynamicMap(v);
          if (m == null) return;
          final limit = _asStringDynamicMap(m['limit']);
          caps.add(ModelCapability(
            id: id.toString(),
            modalities: _modalitiesOf(m),
            contextWindow:
                _asInt(limit?['context'] ?? m['context_window'] ?? m['limit']) ??
                    8192,
            tools: m['tool_call'] is bool
                ? m['tool_call'] as bool
                : (m['tools'] is bool ? m['tools'] as bool : true),
            vision: _visionOf(m),
            inputPrice: _priceOf(m, 'input'),
            outputPrice: _priceOf(m, 'output'),
          ));
        });
      }
      return ModelRegistry(caps);
    } catch (_) {
      return ModelRegistry();
    }
  }
}

/// 分任务模型解析：空值（null / '' / 纯空白 / 缺键）一律回落 [defaultModel]。
Map<String, dynamic> resolveTaskModels(
    Map<String, dynamic> cfg, String defaultModel) {
  const keys = <String>[
    'fast',
    'memory',
    'ocr',
    'translate',
    'ui',
    'title',
    'summary',
  ];
  final out = <String, dynamic>{};
  for (final k in keys) {
    final v = cfg[k];
    final s = v?.toString().trim() ?? '';
    out[k] = s.isEmpty ? defaultModel : s;
  }
  return out;
}

/// 构造「连接测试」用的最小请求描述 `{uri, method, headers, body}`。
/// GET /models 或等价轻量请求；只描述，不发网络。
Map<String, dynamic> buildConnectionTestSpec(
    String base, String apiKey, UpstreamProtocol p) {
  final trimmed = base.replaceAll(RegExp(r'/+$'), '');
  final headers = <String, String>{'accept': 'application/json'};
  String url;
  switch (p) {
    case UpstreamProtocol.anthropicMessages:
      final anthBase = trimmed.endsWith('/v1') ? trimmed : '$trimmed/v1';
      url = '$anthBase/models';
      headers['x-api-key'] = apiKey;
      headers['anthropic-version'] = '2023-06-01';
      break;
    case UpstreamProtocol.googleGenerative:
      url = '$trimmed/v1beta/models';
      if (apiKey.isNotEmpty) url += '?key=${Uri.encodeComponent(apiKey)}';
      break;
    case UpstreamProtocol.openaiChat:
    case UpstreamProtocol.openaiResponses:
      url = '$trimmed/models';
      headers['authorization'] = 'Bearer $apiKey';
      break;
  }
  return <String, dynamic>{
    'uri': url,
    'method': 'GET',
    'headers': headers,
    'body': '',
  };
}

// ───────────────────────── 私有辅助 ─────────────────────────

Map<String, dynamic>? _asStringDynamicMap(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : null;

List<String>? _stringList(dynamic v) => v is List
    ? List<String>.from(v.map((dynamic e) => e.toString()))
    : null;

int? _asInt(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

double? _asDouble(dynamic v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

List<String> _modalitiesOf(Map<String, dynamic> m) {
  final mods = m['modalities'];
  if (mods is Map && mods['input'] is List) {
    return _stringList(mods['input']) ?? const <String>['text'];
  }
  return _stringList(mods) ?? const <String>['text'];
}

bool _visionOf(Map<String, dynamic> m) {
  if (m['vision'] is bool) return m['vision'] as bool;
  if (m['attachment'] == true) return true;
  final mods = m['modalities'];
  if (mods is Map && mods['input'] is List) {
    return (mods['input'] as List).contains('image');
  }
  return false;
}

double? _priceOf(Map<String, dynamic> m, String key) {
  final cost = m['cost'];
  if (cost is Map) return _asDouble(cost[key]);
  return _asDouble(m['${key}Price'] ?? m['${key}_price']);
}

/// 未命中注册表时按模型 id 字符串猜测 vision 能力。
bool _guessVision(String id) {
  final s = id.toLowerCase();
  const keys = <String>[
    'vision',
    'gpt-4o',
    'gpt-4-turbo',
    'gpt-4.1',
    'claude-3',
    'claude-4',
    'gemini-1.5',
    'gemini-2',
    'gemini-3',
    'llava',
    'qwen-vl',
    'qwen2-vl',
    'glm-4v',
    'internvl',
    'pixtral',
  ];
  for (final k in keys) {
    if (s.contains(k)) return true;
  }
  return false;
}

// 纯配置/数据层；真实代理应用与每日拉取由主 agent 接线；内置快照非实时。
//
// v1.4.28 路线清单 §4.2-19「models.dev 快照目录」：ETag 判定与快照解析已在
// agent_tools.dart 的 parseModelsDevSnapshot()/shouldRefreshSnapshot() 中实现，
// 本文件补齐「内置静态目录数据 + 目录查询 / 合并纯函数」。
//
// 【重要 · 如实标注】以下目录是一份**内置静态快照**，用于离线兜底与检索，
// 不是实时数据：contextWindow / 能力标记为快照时刻的公开参考值，可能过期；
// **不含任何价格**，也绝不伪造实时价格 / 可用性 / 配额。
// 真实每日拉取、ETag 比对、把 live 快照传给 mergeCatalogWithLive 由主 agent
// 在联网侧接线；本文件不 import dart:io / dart:isolate、不发请求、不读文件。
library;

// ---------------------------------------------------------------------------
// 内置静态快照数据（≥10 家 provider，每家若干模型）
// 每条：provider / id / name / contextWindow(int) / capabilities(List<String>)
//       / source（恒为 'builtin-snapshot'）
// ---------------------------------------------------------------------------

const List<Map<String, dynamic>> _kBuiltinCatalog = <Map<String, dynamic>>[
  // openai
  <String, dynamic>{
    'provider': 'openai',
    'id': 'gpt-4o',
    'name': 'GPT-4o',
    'contextWindow': 128000,
    'capabilities': <String>['tool_call', 'vision', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'openai',
    'id': 'gpt-4o-mini',
    'name': 'GPT-4o mini',
    'contextWindow': 128000,
    'capabilities': <String>['tool_call', 'vision', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'openai',
    'id': 'o1',
    'name': 'o1',
    'contextWindow': 200000,
    'capabilities': <String>['reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'openai',
    'id': 'gpt-4.1',
    'name': 'GPT-4.1',
    'contextWindow': 1047576,
    'capabilities': <String>['tool_call', 'vision', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // anthropic
  <String, dynamic>{
    'provider': 'anthropic',
    'id': 'claude-opus-4-20250514',
    'name': 'Claude Opus 4',
    'contextWindow': 200000,
    'capabilities': <String>['tool_call', 'vision', 'reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'anthropic',
    'id': 'claude-sonnet-4-20250514',
    'name': 'Claude Sonnet 4',
    'contextWindow': 200000,
    'capabilities': <String>['tool_call', 'vision', 'reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'anthropic',
    'id': 'claude-3-5-haiku-20241022',
    'name': 'Claude 3.5 Haiku',
    'contextWindow': 200000,
    'capabilities': <String>['tool_call', 'vision', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // google
  <String, dynamic>{
    'provider': 'google',
    'id': 'gemini-2.5-pro',
    'name': 'Gemini 2.5 Pro',
    'contextWindow': 1048576,
    'capabilities': <String>['tool_call', 'vision', 'reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'google',
    'id': 'gemini-2.5-flash',
    'name': 'Gemini 2.5 Flash',
    'contextWindow': 1048576,
    'capabilities': <String>['tool_call', 'vision', 'reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'google',
    'id': 'gemini-1.5-pro',
    'name': 'Gemini 1.5 Pro',
    'contextWindow': 2097152,
    'capabilities': <String>['tool_call', 'vision', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // deepseek
  <String, dynamic>{
    'provider': 'deepseek',
    'id': 'deepseek-chat',
    'name': 'DeepSeek V3 (Chat)',
    'contextWindow': 64000,
    'capabilities': <String>['tool_call', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'deepseek',
    'id': 'deepseek-reasoner',
    'name': 'DeepSeek R1 (Reasoner)',
    'contextWindow': 64000,
    'capabilities': <String>['reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // moonshot
  <String, dynamic>{
    'provider': 'moonshot',
    'id': 'kimi-k2-0711-preview',
    'name': 'Kimi K2',
    'contextWindow': 128000,
    'capabilities': <String>['tool_call', 'reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'moonshot',
    'id': 'moonshot-v1-128k',
    'name': 'Moonshot v1 128K',
    'contextWindow': 128000,
    'capabilities': <String>['tool_call', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // zhipu
  <String, dynamic>{
    'provider': 'zhipu',
    'id': 'glm-4.5',
    'name': 'GLM-4.5',
    'contextWindow': 131072,
    'capabilities': <String>['tool_call', 'reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'zhipu',
    'id': 'glm-4-flash',
    'name': 'GLM-4 Flash',
    'contextWindow': 131072,
    'capabilities': <String>['tool_call', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // qwen
  <String, dynamic>{
    'provider': 'qwen',
    'id': 'qwen3-235b-a22b',
    'name': 'Qwen3 235B',
    'contextWindow': 131072,
    'capabilities': <String>['tool_call', 'reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'qwen',
    'id': 'qwen-plus',
    'name': 'Qwen Plus',
    'contextWindow': 131072,
    'capabilities': <String>['tool_call', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'qwen',
    'id': 'qwen-vl-max',
    'name': 'Qwen VL Max',
    'contextWindow': 32000,
    'capabilities': <String>['vision', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // groq
  <String, dynamic>{
    'provider': 'groq',
    'id': 'llama-3.3-70b-versatile',
    'name': 'Llama 3.3 70B',
    'contextWindow': 128000,
    'capabilities': <String>['tool_call', 'open_weights', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'groq',
    'id': 'llama-3.1-8b-instant',
    'name': 'Llama 3.1 8B',
    'contextWindow': 128000,
    'capabilities': <String>['tool_call', 'open_weights', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // mistral
  <String, dynamic>{
    'provider': 'mistral',
    'id': 'mistral-large-latest',
    'name': 'Mistral Large',
    'contextWindow': 128000,
    'capabilities': <String>['tool_call', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'mistral',
    'id': 'codestral-latest',
    'name': 'Codestral',
    'contextWindow': 32000,
    'capabilities': <String>['tool_call', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'mistral',
    'id': 'mistral-small-latest',
    'name': 'Mistral Small',
    'contextWindow': 32000,
    'capabilities': <String>['tool_call', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // ollama（本地）
  <String, dynamic>{
    'provider': 'ollama',
    'id': 'llama3.1',
    'name': 'Llama 3.1 (local)',
    'contextWindow': 128000,
    'capabilities': <String>['local', 'open_weights', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'ollama',
    'id': 'qwen2.5',
    'name': 'Qwen 2.5 (local)',
    'contextWindow': 32768,
    'capabilities': <String>['local', 'open_weights', 'streaming'],
    'source': 'builtin-snapshot',
  },
  <String, dynamic>{
    'provider': 'ollama',
    'id': 'deepseek-r1',
    'name': 'DeepSeek R1 (local)',
    'contextWindow': 64000,
    'capabilities': <String>['local', 'open_weights', 'reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // xai
  <String, dynamic>{
    'provider': 'xai',
    'id': 'grok-3',
    'name': 'Grok 3',
    'contextWindow': 131072,
    'capabilities': <String>['tool_call', 'reasoning', 'streaming'],
    'source': 'builtin-snapshot',
  },
  // cohere
  <String, dynamic>{
    'provider': 'cohere',
    'id': 'command-r-plus',
    'name': 'Command R+',
    'contextWindow': 128000,
    'capabilities': <String>['tool_call', 'streaming'],
    'source': 'builtin-snapshot',
  },
];

// ---------------------------------------------------------------------------
// 容错小工具
// ---------------------------------------------------------------------------

String _s(dynamic v) => v == null ? '' : v.toString();

Map<String, dynamic> _asMap(dynamic v) {
  if (v is! Map) return <String, dynamic>{};
  final Map<String, dynamic> out = <String, dynamic>{};
  v.forEach((dynamic k, dynamic val) => out[_s(k)] = val);
  return out;
}

// ---------------------------------------------------------------------------
// 目录查询（纯函数）
// ---------------------------------------------------------------------------

/// 返回内置静态目录的防御性副本（每条 map、capabilities 列表均为新对象，
/// 调用方随意修改也不会污染常量快照）。如实标注 source='builtin-snapshot'。
List<Map<String, dynamic>> builtinModelCatalog() => _kBuiltinCatalog
    .map((Map<String, dynamic> m) => <String, dynamic>{
          'provider': m['provider'],
          'id': m['id'],
          'name': m['name'],
          'contextWindow': m['contextWindow'],
          'capabilities': List<String>.from(m['capabilities'] as List),
          'source': m['source'],
        })
    .toList();

/// 内置目录覆盖的 provider 列表（去重、保持首次出现顺序）。
List<String> catalogProviders() {
  final Set<String> seen = <String>{};
  final List<String> order = <String>[];
  for (final Map<String, dynamic> m in _kBuiltinCatalog) {
    final String p = _s(m['provider']);
    if (p.isEmpty) continue;
    if (seen.add(p.toLowerCase())) order.add(p);
  }
  return order;
}

/// 返回指定 provider 的全部模型（大小写不敏感）；未知 / 空 provider 返回空列表。
List<Map<String, dynamic>> catalogModels(String provider) {
  final String p = provider.trim().toLowerCase();
  if (p.isEmpty) return <Map<String, dynamic>>[];
  return builtinModelCatalog()
      .where((Map<String, dynamic> m) =>
          _s(m['provider']).toLowerCase() == p)
      .toList();
}

/// 按 provider / id / name 做大小写不敏感的子串匹配；空 query 返回全部。
List<Map<String, dynamic>> searchCatalog(String query) {
  final String q = query.trim().toLowerCase();
  final List<Map<String, dynamic>> all = builtinModelCatalog();
  if (q.isEmpty) return all;
  return all
      .where((Map<String, dynamic> m) =>
          _s(m['provider']).toLowerCase().contains(q) ||
          _s(m['id']).toLowerCase().contains(q) ||
          _s(m['name']).toLowerCase().contains(q))
      .toList();
}

// ---------------------------------------------------------------------------
// live 快照合并（纯函数）
// ---------------------------------------------------------------------------

String _modelKey(Map<String, dynamic> m) {
  final String p = _s(m['provider']).trim().toLowerCase();
  final String id = _s(m['id']).trim().toLowerCase();
  if (p.isEmpty || id.isEmpty) return '';
  return '$p|$id';
}

/// 补齐 live 条目的 provider：优先用自带字段，其次用分组 key，最后用 id 的
/// `prefix/` 段（兼容 models.dev 常见 `provider/model` 写法）。
Map<String, dynamic> _fillProvider(Map<String, dynamic> raw, String groupKey) {
  final Map<String, dynamic> m = Map<String, dynamic>.from(raw);
  if (_s(m['provider']).trim().isNotEmpty) return m;
  if (groupKey.trim().isNotEmpty) {
    m['provider'] = groupKey.trim();
    return m;
  }
  final String id = _s(m['id']);
  if (id.contains('/')) m['provider'] = id.split('/').first.trim();
  return m;
}

/// 从 live 快照中提取模型条目，兼容两种常见形状：
///   1) {'models': [ {provider,id,...}, ... ]}
///   2) {'providers': {p: {'models': [ {id,...} ]}}}（parseModelsDevSnapshot 输出风格）
/// 全程容错：非 Map 元素跳过，缺字段不抛异常。
List<Map<String, dynamic>> _extractLiveModels(Map<String, dynamic>? live) {
  if (live == null) return <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];

  final dynamic models = live['models'];
  if (models is List) {
    for (final dynamic e in models) {
      if (e is Map) out.add(_fillProvider(_asMap(e), ''));
    }
  }

  final dynamic providers = live['providers'];
  if (providers is Map) {
    providers.forEach((dynamic pk, dynamic pv) {
      if (pv is! Map) return;
      final dynamic groupModels = pv['models'];
      if (groupModels is! List) return;
      for (final dynamic e in groupModels) {
        if (e is Map) out.add(_fillProvider(_asMap(e), _s(pk)));
      }
    });
  }
  return out;
}

List<String> _collectProviders(List<Map<String, dynamic>> models) {
  final Set<String> seen = <String>{};
  final List<String> out = <String>[];
  for (final Map<String, dynamic> m in models) {
    final String p = _s(m['provider']);
    if (p.isEmpty) continue;
    if (seen.add(p.toLowerCase())) out.add(p);
  }
  return out;
}

/// 把 live 快照合并进内置目录：同 provider+id 的项由 live 字段级覆盖，并如实
/// 标 source='live'；live 独有的新模型追加到末尾；未命中的 builtin 项保留。
///
/// 返回 `{models, providers, etag, hasLive, note}`：
///   - live 为 null 或不含有效模型 → 原样返回 builtin、hasLive=false；
///   - etag 原样透传，便于与 shouldRefreshSnapshot 联动；
///   - note 如实说明内置快照非实时、不含实时价格、每日拉取由主 agent 接线。
/// 全程容错，任何畸形输入都不抛异常。
Map<String, dynamic> mergeCatalogWithLive(
  List<Map<String, dynamic>> builtin,
  Map<String, dynamic>? liveSnapshot, {
  String? etag,
}) {
  final List<Map<String, dynamic>> liveRaw = _extractLiveModels(liveSnapshot);
  final bool hasLive = liveSnapshot != null && liveRaw.isNotEmpty;

  final List<Map<String, dynamic>> models = <Map<String, dynamic>>[];
  if (!hasLive) {
    // 原样返回（浅拷贝，避免与调用方列表共享引用）。
    for (final dynamic b in builtin) {
      if (b is Map) models.add(Map<String, dynamic>.from(b));
    }
  } else {
    final Map<String, Map<String, dynamic>> liveByKey =
        <String, Map<String, dynamic>>{};
    final List<String> liveOrder = <String>[];
    for (final Map<String, dynamic> e in liveRaw) {
      final String key = _modelKey(e);
      if (key.isEmpty) continue;
      if (!liveByKey.containsKey(key)) liveOrder.add(key);
      liveByKey[key] = e; // 同 key 最后一条胜出
    }

    final Set<String> overridden = <String>{};
    for (final dynamic b in builtin) {
      final Map<String, dynamic> bm = _asMap(b);
      final String key = _modelKey(bm);
      final Map<String, dynamic>? lm = liveByKey[key];
      if (lm != null) {
        // 字段级覆盖：live 覆盖 builtin，缺失字段沿用 builtin，source 标 live。
        models.add(<String, dynamic>{...bm, ...lm, 'source': 'live'});
        overridden.add(key);
      } else {
        models.add(bm);
      }
    }
    for (final String key in liveOrder) {
      if (overridden.contains(key)) continue;
      final Map<String, dynamic> lm =
          Map<String, dynamic>.from(liveByKey[key]!);
      lm['source'] = 'live';
      models.add(lm);
    }
  }

  return <String, dynamic>{
    'models': models,
    'providers': _collectProviders(models),
    'etag': etag,
    'hasLive': hasLive,
    'note': hasLive
        ? '已用实时快照覆盖同 provider+id 项（实时性由调用方保证）；'
            '内置快照非实时、不含实时价格。每日拉取与 ETag 判定由主 agent 接线。'
        : '未提供有效实时快照，原样返回内置静态目录（内置快照，非实时，不含实时价格）。'
            '每日拉取与 ETag 判定由主 agent 接线。',
  };
}

/// AGN Server —— WebUI「引擎」tab 的引擎参数 / Agent 循环状态纯逻辑层。
///
/// v4 审计批（第 108 批）：移植 Operit 引擎页（Agent 循环 / 命令执行 / 引擎参数）
/// 的**后端数据面**。本文件零 IO、零网络、零 shelf 依赖，只做：
///   1) 引擎参数白名单规格（键 / 标签 / 类型 / 合法范围 / 说明）——单一口径，
///      REST 读写与 WebUI 表单都从这里取，避免前后端各写一份范围导致漂移；
///   2) 读：按点路径从 store.config 取值，缺省按后端真实默认值兜底
///      （默认值逐条对齐 store.dart defaultConfig() 与 llm.dart 读取处）；
///   3) 写：严格校验（类型 + 范围 + 模型存在性），非法值抛
///      [EngineParamException]，由 REST 层转 400——非法值绝不静默夹逼，
///      与既有端点「如实报 400」风格一致；
///   4) Agent 循环状态快照：由真实会话数据 + 真实并行任务表推导，
///      不伪造「正在生成」也不隐瞒活动会话。
///
/// 范围口径来源（均为既有后端源码，非本批自定）：
///   - gateway.max_retry        → llm.dart:1421 `clamp(1, 10)`
///   - agent.auto_compress.threshold_pct → llm.dart:1793 `clamp(50, 95)`
///   - agent.temperature        → store.dart 默认 0.7（上游通用 0..2）
///   - agent.title_model        → llm.dart:5593 'auto' 或模型 id
///   - agent.summary_model      → llm.dart:5629 'auto' 或模型 id
///     （任务书写作 compress_model；后端真实键名是 summary_model，
///      无独立 compress_model 键，此处按真实键名实现并在说明中注明）
library;

/// 引擎参数校验失败（REST 层转 400）。
class EngineParamException implements Exception {
  EngineParamException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 单条引擎参数的规格描述（类型 / 范围 / 说明 / 缺省值）。
class EngineParamSpec {
  const EngineParamSpec(
    this.key,
    this.label,
    this.type, {
    this.min,
    this.max,
    this.defaultValue,
    this.note = '',
  });

  /// `store.config` 内的点路径键，例如 `gateway.max_retry`。
  final String key;

  /// WebUI 展示用标签。
  final String label;

  /// `int` / `double` / `bool` / `model`。
  final String type;

  final num? min;
  final num? max;

  /// 后端真实缺省值（配置缺键时读这个，不凭空造）。
  final Object? defaultValue;

  /// 说明文字（含范围与生效位置），WebUI 表单逐条展示。
  final String note;

  /// 范围展示文本。
  String get rangeText {
    if (type == 'int' && min != null && max != null) {
      return '${min!.toInt()}-${max!.toInt()}';
    }
    if (type == 'double' && min != null && max != null) {
      return '${_trimNum(min!)}-${_trimNum(max!)}';
    }
    if (type == 'model') return "'auto' 或已配置模型 id";
    if (type == 'bool') return 'true / false';
    return '';
  }

  Map<String, dynamic> toJson(Object? value) => <String, dynamic>{
        'key': key,
        'label': label,
        'type': type,
        if (min != null) 'min': min,
        if (max != null) 'max': max,
        'range': rangeText,
        'note': note,
        'value': value,
      };

  static String _trimNum(num v) {
    final d = v.toDouble();
    return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
  }
}

/// 引擎页可读写的参数白名单（顺序即 WebUI 展示顺序）。
const List<EngineParamSpec> engineParamSpecs = <EngineParamSpec>[
  EngineParamSpec(
    'gateway.max_retry',
    '网关重试次数（换 Key）',
    'int',
    min: 1,
    max: 10,
    defaultValue: 3,
    note: '生成失败时换 Key 重试的次数上限。后端 llm.dart 实际 clamp 1..10；'
        '本页保存时直接拒绝越界值（不静默夹逼）。',
  ),
  EngineParamSpec(
    'agent.auto_compress.enabled',
    '自动压缩上下文',
    'bool',
    defaultValue: true,
    note: '开启后按「模型 ctx × 阈值百分比」裁剪历史（llm.dart auto_compress.enabled）。',
  ),
  EngineParamSpec(
    'agent.auto_compress.threshold_pct',
    '自动压缩阈值（%）',
    'int',
    min: 50,
    max: 95,
    defaultValue: 80,
    note: '上下文用量达到模型 ctx 的该百分比时触发压缩。后端 llm.dart 实际 clamp 50..95。',
  ),
  EngineParamSpec(
    'agent.temperature',
    '温度 temperature',
    'double',
    min: 0,
    max: 2,
    defaultValue: 0.7,
    note: '逐次请求的采样温度（后端默认 0.7）；上游通用合法区间 0..2。',
  ),
  EngineParamSpec(
    'agent.title_model',
    '标题模型 title_model',
    'model',
    defaultValue: 'auto',
    note: "'auto' = 用首条消息本地截断生成标题；指定模型则真实调用该模型生成 ≤12 字标题"
        '（llm.dart _autoTitle）。',
  ),
  EngineParamSpec(
    'agent.summary_model',
    '压缩/总结模型 summary_model',
    'model',
    defaultValue: 'auto',
    note: "'auto' = 本地要点提取；指定模型则真实调用该模型做会话总结与上下文压缩"
        '（llm.dart _maybeAutoSummary）。注意后端真实键名是 summary_model，'
        '不存在独立的 compress_model 键。',
  ),
  // v5 审计 P2-33：白名单补缺——tool_rounds / soft_threshold_pct /
  // tools_enabled 此前有真实消费处但引擎页不可配。
  EngineParamSpec(
    'agent.tool_rounds',
    '工具调用轮数上限',
    'int',
    min: 1,
    max: 20,
    defaultValue: 4,
    note: 'Agent 单轮生成的最大工具调用轮数（llm.dart 实际 clamp 1..20，'
        '缺省 4；防上游死循环）。',
  ),
  EngineParamSpec(
    'agent.tools_enabled',
    '工具调用总开关',
    'bool',
    defaultValue: true,
    note: '关闭后生成请求不携带 tools（llm.dart tools_enabled 消费；'
        '提示词注入链同开关）。',
  ),
  EngineParamSpec(
    'agent.auto_compress.soft_threshold_pct',
    '软压缩预警阈值（%）',
    'int',
    min: 20,
    max: 79,
    defaultValue: 50,
    note: '达到硬阈值前的预警压缩线（soft_compress.dart 实际 clamp '
        '20..硬阈值-1，缺省 50）。软压缩行为见 llm.dart 软压缩链。',
  ),
  // 运行时型：并行生成上限存 ParallelChatRegistry（非 config 持久键），
  // 引擎页写转发 registry.setMaxConcurrent。
  EngineParamSpec(
    'runtime.parallel.max_concurrent',
    '并行生成上限（运行时）',
    'int',
    min: 1,
    max: 8,
    defaultValue: 3,
    note: '同进程并行生成会话数上限（ParallelChatRegistry，重启回默认 3）。'
        '引擎页保存即热调整（POST /api/engine/params 转发注册表，'
        '等价 /api/parallel/config）。',
  ),
];

/// 引擎参数键集合（白名单，写入时只接受这些键）。
final Set<String> engineParamKeys = <String>{
  for (final s in engineParamSpecs) s.key,
};

/// 规格查找；未知键返回 null。
EngineParamSpec? engineParamSpecOf(String key) {
  for (final s in engineParamSpecs) {
    if (s.key == key) return s;
  }
  return null;
}

/// 按点路径从配置 Map 取值；不存在的段返回 null。
Object? readByPath(Map<String, dynamic> config, String path) {
  Object? cur = config;
  for (final part in path.split('.')) {
    if (cur is! Map) return null;
    cur = cur[part];
  }
  return cur;
}

/// 按点路径写入配置 Map：中间段已存在且是 Map 时就地写入（保持同一引用，
/// 深合并语义与 PATCH /api/config 一致）；不存在或非 Map 时建新 Map。
void writeByPath(Map<String, dynamic> config, String path, Object? value) {
  final parts = path.split('.');
  var cur = config;
  for (var i = 0; i < parts.length - 1; i++) {
    final k = parts[i];
    final next = cur[k];
    if (next is Map<String, dynamic>) {
      cur = next;
    } else if (next is Map) {
      final norm = Map<String, dynamic>.from(next);
      cur[k] = norm;
      cur = norm;
    } else {
      final fresh = <String, dynamic>{};
      cur[k] = fresh;
      cur = fresh;
    }
  }
  cur[parts.last] = value;
}

/// 读取全部引擎参数：返回 [engineParamSpecs] 顺序的 JSON 列表。
/// 配置缺键 → 用规格里的后端真实缺省值（只读，不回写配置）。
List<Map<String, dynamic>> readEngineParams(Map<String, dynamic> config) {
  return <Map<String, dynamic>>[
    for (final s in engineParamSpecs)
      s.toJson(readByPath(config, s.key) ?? s.defaultValue),
  ];
}

/// 单个参数的校验与类型归一：返回可直接写入配置的值。
///
/// [raw] 允许 JSON 原生类型与等价的字符串形式（WebUI 表单全是字符串）。
/// [modelIds] 为当前已配置模型 id 集合，`model` 类型据此校验存在性
/// （'auto' 永远合法）；传 null 表示不校验存在性。
Object? coerceEngineParam(
  EngineParamSpec spec,
  Object? raw, {
  Set<String>? modelIds,
}) {
  final key = spec.key;
  switch (spec.type) {
    case 'int':
      final n = _asNum(raw);
      if (n == null) {
        throw EngineParamException('$key 必须是整数，收到 ${_describe(raw)}');
      }
      if (n != n.roundToDouble()) {
        throw EngineParamException('$key 必须是整数，收到 $n');
      }
      final v = n.toInt();
      _checkRange(spec, v);
      return v;
    case 'double':
      final n = _asNum(raw);
      if (n == null) {
        throw EngineParamException('$key 必须是数字，收到 ${_describe(raw)}');
      }
      _checkRange(spec, n);
      return n.toDouble();
    case 'bool':
      if (raw is bool) return raw;
      if (raw is String) {
        final t = raw.trim().toLowerCase();
        if (t == 'true') return true;
        if (t == 'false') return false;
      }
      throw EngineParamException(
          '$key 必须是布尔值（true / false），收到 ${_describe(raw)}');
    case 'model':
      final s = raw == null ? '' : raw.toString().trim();
      if (s.isEmpty) {
        throw EngineParamException('$key 不能为空（用 "auto" 表示自动）');
      }
      if (s == 'auto') return s;
      if (modelIds != null && !modelIds.contains(s)) {
        throw EngineParamException(
            '$key 指向的模型「$s」不存在（可选 "auto" 或已配置模型 id）');
      }
      return s;
    default:
      throw EngineParamException('$key 的类型 ${spec.type} 不受支持');
  }
}

/// 批量校验 + 应用：只处理白名单键，未知键抛 400（不静默忽略）。
/// 任一项非法 → 抛异常且**不写入任何一项**（先全量校验再落）。
/// 返回实际写入的键值对（按规格顺序）。
Map<String, Object?> applyEngineParams(
  Map<String, dynamic> config,
  Map<String, dynamic> patch, {
  Set<String>? modelIds,
}) {
  if (patch.isEmpty) {
    throw EngineParamException('没有需要更新的参数（body 为空）');
  }
  final staged = <EngineParamSpec, Object?>{};
  for (final entry in patch.entries) {
    final spec = engineParamSpecOf(entry.key);
    if (spec == null) {
      throw EngineParamException('未知参数「${entry.key}」；'
          '可用参数：${engineParamSpecs.map((s) => s.key).join(', ')}');
    }
    staged[spec] = coerceEngineParam(spec, entry.value, modelIds: modelIds);
  }
  final applied = <String, Object?>{};
  for (final s in engineParamSpecs) {
    if (!staged.containsKey(s)) continue;
    final v = staged[s];
    writeByPath(config, s.key, v);
    applied[s.key] = v;
  }
  return applied;
}

num? _asNum(Object? raw) {
  if (raw is num) return raw;
  if (raw is String) {
    final t = raw.trim();
    if (t.isEmpty) return null;
    return num.tryParse(t);
  }
  return null;
}

void _checkRange(EngineParamSpec spec, num v) {
  if (spec.min != null && v < spec.min!) {
    throw EngineParamException(
        '${spec.key} 超出合法范围（${spec.rangeText}），收到 $v');
  }
  if (spec.max != null && v > spec.max!) {
    throw EngineParamException(
        '${spec.key} 超出合法范围（${spec.rangeText}），收到 $v');
  }
}

String _describe(Object? raw) => raw == null ? 'null' : '"$raw"';

/// Agent 循环状态快照（WebUI 引擎页第一区）。
///
/// [tasks] 为并行生成任务表的真实快照（`ParallelChatTask.toJson()` 形态：
/// `{conv_id, state, model, started_at, age_ms}`）；
/// [conversations] 为 store 会话列表（读取 id / title / messages 数）；
/// 全部由调用方传入，本函数只做纯推导，不读任何全局状态。
Map<String, dynamic> buildAgentLoopStatus({
  required List<Map<String, dynamic>> tasks,
  required List<Map<String, dynamic>> conversations,
}) {
  String titleOf(String convId) {
    for (final c in conversations) {
      if ((c['id'] ?? '').toString() == convId) {
        final t = (c['title'] ?? '').toString().trim();
        return t.isEmpty ? convId : t;
      }
    }
    return convId;
  }

  int msgCountOf(String convId) {
    for (final c in conversations) {
      if ((c['id'] ?? '').toString() == convId) {
        final m = c['messages'];
        return m is List ? m.length : 0;
      }
    }
    return 0;
  }

  const activeStates = <String>{'queued', 'running', 'cancelling'};
  final active = <Map<String, dynamic>>[];
  final recentDone = <Map<String, dynamic>>[];
  for (final t in tasks) {
    final state = (t['state'] ?? '').toString();
    final convId = (t['conv_id'] ?? '').toString();
    final row = <String, dynamic>{
      'conversation_id': convId,
      'title': titleOf(convId),
      'state': state,
      'model': (t['model'] ?? '').toString(),
      'started_at': (t['started_at'] ?? '').toString(),
      'age_ms': t['age_ms'] is num ? (t['age_ms'] as num).toInt() : 0,
      'messages': msgCountOf(convId),
    };
    if (activeStates.contains(state)) {
      active.add(row);
    } else {
      recentDone.add(row);
    }
  }
  // 最近完成：按 started_at 倒序（ISO8601 字符串可直接比较）
  recentDone.sort((a, b) => (b['started_at'] ?? '')
      .toString()
      .compareTo((a['started_at'] ?? '').toString()));
  return <String, dynamic>{
    'ok': true,
    // 活动会话：任务表里仍在 queued/running/cancelling 的会话
    'active_count': active.length,
    'active': active,
    'generating': active.where((r) => r['state'] == 'running').toList(),
    'recent_done': recentDone.take(10).toList(),
    'task_total': tasks.length,
    'conversation_total': conversations.length,
    'note': '数据源：并行生成任务表 /api/parallel/tasks + 会话表 /api/conversations；'
        '「正在生成」只来自任务表 state=running，不做任何推测。',
  };
}
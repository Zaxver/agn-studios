// v1.4.34 审计 v3 报告 7.4（第七十二批）：模型级配置（纯函数，无 IO）。
//
// 对标 dsh-go 每模型独立配置 + Operit ModelConfigData 可移植：
//   - max_output   模型最大输出 tokens（缺省 8192，与既有 agent.max_tokens 一致）
//   - input_types  输入类型 ['text'] | ['text','image']（缺省 ['text']）
//   - thinking_level 思考档位 off/low/medium/high（缺省 'off'，行为同既有 effort）
//
// 全部字段可选、旧模型数据（id/prov/ctx/vision/rpm_limit...）零破坏：
// 读取缺省兜底 + 写入规范化 + 迁移迁移（不改变缺省行为），
// 与 store.models 既有 List<Map<String,dynamic>> 形状完全兼容。
library;

/// 缺省最大输出 tokens（与 store 默认 agent.max_tokens = 8192 对齐）。
const int defaultMaxOutput = 8192;

/// 合法输入类型集合（只此两种；'image' 单独出现时规范化为 ['text','image']）。
const List<String> validInputTypes = ['text', 'image'];

/// 合法思考档位（顺序 = 下拉顺序）。
/// v5 审计 P2-35：四档扩六档——与前端 effort_slider kEffortLevels /
/// 发送链 'effort' 键（off/low/medium/high/xhigh/max）统一口径，
/// 此前滑条六档 vs 模型级 thinking_level 四档互不相认。
const List<String> validThinkingLevels = [
  'off',
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
];
/// 兼容值：模型数据里可能存的历史档位别名 → 规范档位。
const Map<String, String> _thinkingLevelAliases = {
  'none': 'off',
  'minimal': 'low',
  'auto': 'off',
  'ultra': 'xhigh',
  'maximum': 'max',
};

/// 读取 models[].max_output：非法 / 缺失 → [defaultMaxOutput]。
/// 旧数据无此字段不崩，且不把缺省值写回原 Map（保持读取纯函数）。
int modelMaxOutput(Map<String, dynamic>? model) {
  final v = model?['max_output'];
  if (v is num) return v.toInt();
  if (v is String) {
    final n = int.tryParse(v);
    if (n != null) return n;
  }
  return defaultMaxOutput;
}

/// 读取 models[].input_types：规范化后的类型列表。
/// 兼容旧数据 'vision': true / 布尔 input_types['image'] → ['text','image']。
List<String> modelInputTypes(Map<String, dynamic>? model) {
  final v = model?['input_types'];
  final out = <String>[];
  void add(String t) {
    if (t == 'image' && !out.contains('text')) {
      out.insert(0, 'text'); // 图片必然隐含文本输入
    }
    if (!out.contains(t)) out.add(t);
  }

  if (v is List) {
    for (final e in v) {
      final s = (e is String ? e : '').trim().toLowerCase();
      if (validInputTypes.contains(s)) add(s);
    }
  } else if (model?['vision'] == true) {
    // 旧数据 vision 开关 = 输入类型（text+image）
    add('text');
    add('image');
  }
  if (out.isEmpty) return ['text'];
  return out;
}

/// 读取 models[].thinking_level：非法 / 缺失 → 'off'。
/// 大小写不敏感、自动 trim、历史别名（none/minimal/auto）规范化。
String modelThinkingLevel(Map<String, dynamic>? model) {
  final v = model?['thinking_level'];
  final s = (v is String ? v : '').trim().toLowerCase();
  if (validThinkingLevels.contains(s)) return s;
  return _thinkingLevelAliases[s] ?? 'off';
}

/// 模型是否支持图片输入（input_types 含 'image' 或旧 vision 开关）。
bool modelSupportsImage(Map<String, dynamic>? model) =>
    modelInputTypes(model).contains('image');

/// 读取 models[].ctx：非法 / 缺失 → 32768（既有缺省，零变化）。
int modelContextLength(Map<String, dynamic>? model) {
  final v = model?['ctx'];
  if (v is num) return v.toInt();
  if (v is String) {
    final n = int.tryParse(v);
    if (n != null) return n;
  }
  return 32768;
}

/// POST / PATCH /models 时的新字段规范化（写入端点用）。
///
/// 输入是请求 body 中带的新字段原值，返回 (规范值, 错误列表)：
/// - 规范值**只包含 body 中出现的字段**（缺席字段不产出键 → 零破坏旧数据）
/// - 非法值进错误列表（调用方决定 400 还是忽略——REST 端点选 400）
/// - max_output 边界：1..1000000；input_types 只允许 text/image 子集；
///   thinking_level 只允许 off/low/medium/high（别名 none/minimal/auto 规范化）。
(Map<String, dynamic> fields, List<String> errors)
    normalizeModelConfigFields(Map<String, dynamic> body) {
  final out = <String, dynamic>{};
  final errors = <String>[];
  if (body.containsKey('max_output')) {
    final v = body['max_output'];
    int? n;
    if (v is num) {
      n = v.toInt();
    } else if (v is String) {
      n = int.tryParse(v);
    }
    if (n == null || n < 1 || n > 1000000) {
      errors.add('max_output 必须是 1~1000000 的整数');
    } else {
      out['max_output'] = n;
    }
  }
  if (body.containsKey('input_types')) {
    final v = body['input_types'];
    if (v is! List || v.isEmpty) {
      errors.add('input_types 必须是非空列表');
    } else {
      bool isKnown(dynamic e) =>
          e is String &&
          validInputTypes.contains(e.trim().toLowerCase());
      if (!v.every(isKnown)) {
        errors.add('input_types 只支持 text/image');
      } else {
        out['input_types'] = modelInputTypes({'input_types': v});
      }
    }
  }
  if (body.containsKey('thinking_level')) {
    final v = body['thinking_level'];
    final s = (v is String ? v : '').trim().toLowerCase();
    if (!validThinkingLevels.contains(s) &&
        !_thinkingLevelAliases.containsKey(s)) {
      errors.add('thinking_level 只支持 off/low/medium/high/xhigh/max');
    } else {
      out['thinking_level'] = _thinkingLevelAliases[s] ?? s;
    }
  }
  return (out, errors);
}

/// 新对话默认模型策略（设置项 general.new_chat_model）。
///
/// 取值：
///   - 'last'（缺省）：沿上次新会话用的模型
///   - 'default:<模型id>'：固定默认模型
///   - 其他 / 空串 / null：'last'
/// 返回 null = 沿用上次（'last'）；非 null = 固定默认模型 id。
String? resolveNewChatModel(String? settingValue) {
  final s = (settingValue ?? '').trim();
  if (s == 'last' || s.isEmpty) return null;
  if (s.startsWith('default:')) {
    final id = s.substring(8).trim();
    return id.isEmpty ? null : id;
  }
  return null;
}

/// 新对话默认模型策略序列化（'last' | 'default:<id>'）。
String serializeNewChatModel(String mode, [String modelId = '']) {
  if (mode == 'default' && modelId.trim().isNotEmpty) {
    return 'default:${modelId.trim()}';
  }
  return 'last';
}

/// v1.4.25 纯函数数据层（一）：逐工具三档权限策略 + 执行计划。
/// 纯 Dart SDK，零业务依赖，供 llm.dart / api.dart 接线。
library;

/// 工具执行策略：直接允许 / 每次询问 / 禁止。
enum ToolPolicy { allow, ask, deny }

/// 把配置里的各种别名归一到三档策略；null / 未知 / 无法识别 → ask。
ToolPolicy parseToolPolicy(dynamic v) {
  if (v is bool) return v ? ToolPolicy.allow : ToolPolicy.deny;
  if (v == null) return ToolPolicy.ask;
  final s = v.toString().toLowerCase().trim();
  switch (s) {
    case 'allow':
    case 'auto':
    case 'always':
    case 'allow_always':
      return ToolPolicy.allow;
    case 'ask':
    case 'confirm':
    case 'once':
    case '每次询问':
      return ToolPolicy.ask;
    case 'deny':
    case 'block':
    case 'never':
    case '禁止':
      return ToolPolicy.deny;
    default:
      return ToolPolicy.ask;
  }
}

/// 策略 -> 持久化名称。
String toolPolicyName(ToolPolicy p) => p.name;

/// 常见写操作工具名集合（用于 confirmation 判定与接线复用）。
const Set<String> defaultWriteTools = <String>{
  'write_file',
  'edit_file',
  'delete_file',
  'run_command',
  'terminal',
  'termux_exec',
  'http_request',
  'save_memory',
  'delete_memory',
  'create_file',
  'move_file',
  'append_file',
  'replace_file',
  'patch_file',
  'exec_command',
};

/// 是否为写操作工具：命中默认集合或具备写操作前缀。
bool isWriteTool(String tool) =>
    defaultWriteTools.contains(tool) ||
    tool.startsWith('write_') ||
    tool.startsWith('delete_') ||
    tool.startsWith('create_');

/// 一套工具权限配置：per-tool 覆盖 + 默认策略 + 需确认的写工具集合 +
/// 按 personaId 的 role_overrides。全部不可变。
class ToolPermissionSet {
  final Map<String, ToolPolicy> perTool;
  final ToolPolicy defaultPolicy;
  final Set<String> confirmTools;

  /// personaId -> (tool -> policy)；承载 cfg 里的 role_overrides。
  final Map<String, Map<String, ToolPolicy>> roleOverrides;

  const ToolPermissionSet({
    this.perTool = const <String, ToolPolicy>{},
    this.defaultPolicy = ToolPolicy.ask,
    this.confirmTools = const <String>{},
  }) : roleOverrides = const <String, Map<String, ToolPolicy>>{};

  const ToolPermissionSet._withRoleOverrides(
    this.perTool,
    this.defaultPolicy,
    this.confirmTools,
    this.roleOverrides,
  );

  /// cfg 非 Map → 全默认；各子字段做类型容错。
  factory ToolPermissionSet.fromConfig(dynamic cfg) {
    if (cfg is! Map) return const ToolPermissionSet();
    final def = parseToolPolicy(cfg['default']);

    final perTool = <String, ToolPolicy>{};
    final pt = cfg['per_tool'];
    if (pt is Map) {
      pt.forEach((k, v) => perTool[k.toString()] = parseToolPolicy(v));
    }

    final confirmTools = <String>{};
    final ct = cfg['confirm_tools'];
    if (ct is List) {
      for (final c in ct) {
        confirmTools.add(c.toString());
      }
    }

    final roleOverrides = <String, Map<String, ToolPolicy>>{};
    final ro = cfg['role_overrides'];
    if (ro is Map) {
      ro.forEach((pid, body) {
        final inner = <String, ToolPolicy>{};
        if (body is Map) {
          final bpt = body['per_tool'];
          if (bpt is Map) {
            bpt.forEach((k, v) => inner[k.toString()] = parseToolPolicy(v));
          }
        }
        roleOverrides[pid.toString()] = inner;
      });
    }

    return ToolPermissionSet._withRoleOverrides(
        perTool, def, confirmTools, roleOverrides);
  }

  /// 优先级：role_overrides[personaId].per_tool[tool] > perTool[tool] >
  /// (isWrite && confirmTools.contains(tool) ? ask : null) > defaultPolicy。
  ToolPolicy policyOf(String tool,
      {bool isWrite = false, String? personaId}) {
    if (personaId != null) {
      final ro = roleOverrides[personaId];
      if (ro != null && ro.containsKey(tool)) return ro[tool]!;
    }
    final direct = perTool[tool];
    if (direct != null) return direct;
    if (isWrite && confirmTools.contains(tool)) return ToolPolicy.ask;
    return defaultPolicy;
  }

  bool needsConfirm(String tool,
          {bool isWrite = false, String? personaId}) =>
      policyOf(tool, isWrite: isWrite, personaId: personaId) ==
      ToolPolicy.ask;

  bool isDenied(String tool,
          {bool isWrite = false, String? personaId}) =>
      policyOf(tool, isWrite: isWrite, personaId: personaId) ==
      ToolPolicy.deny;

  /// 序列化回配置形态（值用 toolPolicyName 归一化）。
  Map<String, dynamic> toConfig() => <String, dynamic>{
        'default': toolPolicyName(defaultPolicy),
        'per_tool': <String, dynamic>{
          for (final e in perTool.entries) e.key: toolPolicyName(e.value),
        },
        'confirm_tools': confirmTools.toList(),
        'role_overrides': <String, dynamic>{
          for (final e in roleOverrides.entries)
            e.key: <String, dynamic>{
              'per_tool': <String, dynamic>{
                for (final p in e.value.entries)
                  p.key: toolPolicyName(p.value),
              },
            },
        },
      };

  /// 返回带单工具覆盖的新实例，不改原实例；保留 default/confirm/role。
  ToolPermissionSet withOverride(String tool, ToolPolicy p) {
    final next = Map<String, ToolPolicy>.from(perTool)..[tool] = p;
    return ToolPermissionSet._withRoleOverrides(
      next,
      defaultPolicy,
      Set<String>.from(confirmTools),
      Map<String, Map<String, ToolPolicy>>.from(roleOverrides),
    );
  }
}

/// 单工具执行计划（策略 + 超时 + 重试）。
class ToolExecutionPlan {
  final String tool;
  final ToolPolicy policy;
  final int timeoutSeconds;
  final int maxRetries;

  const ToolExecutionPlan(
      this.tool, this.policy, this.timeoutSeconds, this.maxRetries);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tool': tool,
        'policy': toolPolicyName(policy),
        'timeoutSeconds': timeoutSeconds,
        'maxRetries': maxRetries,
      };
}

int _asInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

/// 构建执行计划：overrides = {tool_timeouts:{name:sec}, tool_retries:{name:n}}。
/// timeout 默认 20 clamp 1..300；retries 默认 0 clamp 0..5；policy = policyOf。
ToolExecutionPlan buildToolPlan(String tool, ToolPermissionSet perms,
    {Map<String, dynamic>? overrides, bool isWrite = false}) {
  final o = overrides ?? const <String, dynamic>{};

  var timeout = 20;
  final tm = o['tool_timeouts'];
  if (tm is Map && tm[tool] != null) timeout = _asInt(tm[tool], 20);
  timeout = timeout.clamp(1, 300).toInt();

  var retries = 0;
  final rm = o['tool_retries'];
  if (rm is Map && rm[tool] != null) retries = _asInt(rm[tool], 0);
  retries = retries.clamp(0, 5).toInt();

  final policy = perms.policyOf(tool, isWrite: isWrite);
  return ToolExecutionPlan(tool, policy, timeout, retries);
}

// v1.4.28 纯逻辑层：本地插件包 ToolPkg manifest 解析/校验/注册计划（路线清单 P2-14）。
// 本文件为纯逻辑层；REST 注册与主循环接线由主 agent 完成；ToolPkg 仅本地包，无任何在线分发。
// Skill/插件在线市场、远程下载/安装属永久排除项（G8 红线），本文件只做本地 manifest 处理。
// 仅依赖 dart:core（零 IO、零外部依赖、不引入任何新 pub 依赖），自成一体不 import 其它 lib。
library;

// ---------------------------------------------------------------------------
// 容错小工具
// ---------------------------------------------------------------------------

String _s(dynamic v) => v == null ? '' : (v is String ? v : v.toString());

Map<String, dynamic> _asMap(dynamic v) {
  if (v is! Map) return <String, dynamic>{};
  final out = <String, dynamic>{};
  v.forEach((dynamic k, dynamic val) {
    out[_s(k)] = val;
  });
  return out;
}

/// 字符串数组容错：List / 逗号分号空格分隔串 / 其它一律空列表。
List<String> _stringList(dynamic v) {
  if (v is List) {
    return <String>[
      for (final dynamic e in v)
        if (_s(e).trim().isNotEmpty) _s(e).trim(),
    ];
  }
  if (v is String && v.trim().isNotEmpty) {
    return <String>[
      for (final p in v.split(RegExp(r'[\s,，;；]+')))
        if (p.trim().isNotEmpty) p.trim(),
    ];
  }
  return <String>[];
}

// ---------------------------------------------------------------------------
// 常量（导出，供校验与接线复用）
// ---------------------------------------------------------------------------

/// 内置保留工具名：本地包不得占用，命中即拒绝（error）。
const Set<String> reservedToolNames = <String>{
  'read_file',
  'write_file',
  'edit_file',
  'delete_file',
  'create_file',
  'run_command',
  'terminal',
  'http_request',
  'save_memory',
  'delete_memory',
  'deep_research',
  'cite_text',
  'memory_candidates',
  'consolidate_memories',
  'chunk_document',
  'render_chart',
  // v1.4.34 审计 L9（batch37）：图表卡片工具同为内置保留名。
  'chart_display',
  'calendar_info',
  'ask_user_card',
  'share_provider_config',
  'project_template',
  'git_status_hint',
  'mode_injection',
  'time_info',
  'graph_add_node',
  'graph_remove_node',
  'graph_add_edge',
  'graph_shortest_path',
  'graph_clusters',
  'graph_stats',
  'tool_pkg_validate',
  'tool_pkg_install',
  'list_tools',
  'get_time',
  'calculator',
};

/// 已知权限白名单：白名单外只给 warning，注册时由 filterPermissions 裁剪。
const Set<String> knownPermissions = <String>{
  'file_read',
  'file_write',
  'memory_read',
  'memory_write',
  'settings_read',
  'settings_write',
  'ui_render',
  'clipboard',
  'log_read',
  'shell_limited',
};

/// 在线分发字段（归一化后匹配）：出现即拒绝，与字段值无关（红线从严）。
const Set<String> _kOnlineKeys = <String>{'url', 'downloadurl', 'remoteurl'};

final RegExp _kVersionRe = RegExp(r'^\d+\.\d+\.\d+$');
final RegExp _kNameRe = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.-]*$');
final RegExp _kKeyNormRe = RegExp(r'[-_\s]');

// ---------------------------------------------------------------------------
// Manifest
// ---------------------------------------------------------------------------

/// 工具 + UI(Provider) + Hook + 运行时五合一的本地包清单。全字段不可变语义。
class ToolPkgManifest {
  final String name;
  final String version;
  final String description;
  final List<String> tools;
  final List<String> providers;
  final List<String> hooks;
  final List<String> permissions;

  const ToolPkgManifest({
    required this.name,
    required this.version,
    this.description = '',
    this.tools = const <String>[],
    this.providers = const <String>[],
    this.hooks = const <String>[],
    this.permissions = const <String>[],
  });

  /// 结构解析：非 Map → null；其余字段全容错（数组支持 List 或分隔字符串）。
  /// 语义合法性（非空/版本号/保留名/在线字段）由 validateToolPkg 单独负责。
  static ToolPkgManifest? tryParse(dynamic v) {
    if (v is! Map) return null;
    final m = _asMap(v);
    return ToolPkgManifest(
      name: _s(m['name']).trim(),
      version: _s(m['version']).trim(),
      description: _s(m['description']).trim(),
      tools: _stringList(m['tools']),
      providers: _stringList(m['providers']),
      hooks: _stringList(m['hooks']),
      permissions: _stringList(m['permissions']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'version': version,
        'description': description,
        'tools': List<String>.from(tools),
        'providers': List<String>.from(providers),
        'hooks': List<String>.from(hooks),
        'permissions': List<String>.from(permissions),
      };
}

// ---------------------------------------------------------------------------
// 校验 / 注册计划 / 权限裁剪 / 摘要
// ---------------------------------------------------------------------------

/// 校验任意输入，返回 {ok: bool, errors: List<String>, warnings: List<String>}。
/// 校验项：① name/version 非空 ② version 形如 x.y.z ③ 名称合法字符
/// ④ 工具名不与内置保留名冲突 ⑤ 含 url/downloadUrl/remoteUrl 字段即判在线分发并拒绝
/// ⑥ permissions 白名单外给 warning。绝不抛异常。
Map<String, dynamic> validateToolPkg(dynamic v) {
  final errors = <String>[];
  final warnings = <String>[];
  if (v is! Map) {
    errors.add('manifest 必须是对象（Map），实际为 ${v.runtimeType}');
    return <String, dynamic>{
      'ok': false,
      'errors': errors,
      'warnings': warnings,
    };
  }
  final m = _asMap(v);

  // ① name / version 非空
  final name = _s(m['name']).trim();
  final version = _s(m['version']).trim();
  if (name.isEmpty) errors.add('name 不能为空');
  if (version.isEmpty) errors.add('version 不能为空');

  // ② version 形如 x.y.z
  if (version.isNotEmpty && !_kVersionRe.hasMatch(version)) {
    errors.add('version「$version」不符合 x.y.z 格式');
  }

  // ③ 名称合法字符：首字符字母/数字/下划线，其后可含 . _ - 字母数字
  if (name.isNotEmpty && !_kNameRe.hasMatch(name)) {
    errors.add('name「$name」含非法字符'
        '（仅允许字母/数字/下划线/点/连字符，且不得以点或连字符开头）');
  }

  // ④ 工具名不与内置保留名冲突
  for (final t in _stringList(m['tools'])) {
    if (reservedToolNames.contains(t)) {
      errors.add('工具名「$t」与内置保留名冲突');
    }
  }

  // ⑤ G8 红线：任何在线分发字段一律拒绝（大小写/下划线/连字符变体均覆盖）
  for (final key in m.keys) {
    final norm = key.toLowerCase().replaceAll(_kKeyNormRe, '');
    if (_kOnlineKeys.contains(norm)) {
      errors.add('检测到在线分发字段「$key」：'
          '在线市场/远程下载永久排除，ToolPkg 仅支持本地包');
    }
  }

  // ⑥ permissions 白名单外给 warning
  for (final p in _stringList(m['permissions'])) {
    if (!knownPermissions.contains(p)) {
      warnings.add('权限「$p」不在已知白名单，注册时将被裁剪');
    }
  }

  return <String, dynamic>{
    'ok': errors.isEmpty,
    'errors': errors,
    'warnings': warnings,
  };
}

/// 生成纯数据的【本地注册计划】，不执行、不联网、不落盘。
/// enabledTools 为空表示全量注册；非空则只注册交集，未启用项进 skipped。
/// 无论何种情况，命中 reservedToolNames 的工具一律进 skipped。
/// providers / hooks 全量注册；runtime 明确标记 mode=local / online=false。
Map<String, dynamic> toolPkgInstallPlan(
  ToolPkgManifest m, {
  List<String> enabledTools = const <String>[],
}) {
  final enabled = enabledTools.isEmpty
      ? null
      : <String>{
          for (final e in enabledTools)
            if (e.trim().isNotEmpty) e.trim(),
        };
  final tools = <String>[];
  final skipped = <String>[];
  void skip(String t) {
    if (!skipped.contains(t)) skipped.add(t);
  }

  for (final t in m.tools) {
    if (reservedToolNames.contains(t) ||
        (enabled != null && !enabled.contains(t))) {
      skip(t);
      continue;
    }
    if (!tools.contains(t)) tools.add(t);
  }
  final providers = <String>[
    for (final p in m.providers)
      if (p.trim().isNotEmpty) p.trim(),
  ];
  final hooks = <String>[
    for (final h in m.hooks)
      if (h.trim().isNotEmpty) h.trim(),
  ];
  return <String, dynamic>{
    'tools': tools,
    'providers': providers,
    'hooks': hooks,
    'runtime': <String, dynamic>{
      'mode': 'local',
      'package': m.name,
      'version': m.version,
      'online': false,
      'tool_count': tools.length,
      'provider_count': providers.length,
      'hook_count': hooks.length,
      'permissions': List<String>.from(m.permissions),
    },
    'skipped': skipped,
  };
}

/// 权限裁剪：granted ∩ manifest.permissions，顺序以 manifest 为准并去重。
List<String> filterPermissions(ToolPkgManifest m, List<String> granted) {
  final g = <String>{
    for (final p in granted)
      if (p.trim().isNotEmpty) p.trim(),
  };
  final out = <String>[];
  final seen = <String>{};
  for (final p in m.permissions) {
    if (g.contains(p) && seen.add(p)) out.add(p);
  }
  return out;
}

/// 一行摘要：'name@version — 描述｜工具 N · Provider N · Hook N · 权限 N'。
String toolPkgSummary(ToolPkgManifest m) {
  final desc = m.description.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
  final d = desc.isEmpty ? '（无描述）' : desc;
  return '${m.name}@${m.version} — $d｜工具 ${m.tools.length} · '
      'Provider ${m.providers.length} · Hook ${m.hooks.length} · '
      '权限 ${m.permissions.length}';
}

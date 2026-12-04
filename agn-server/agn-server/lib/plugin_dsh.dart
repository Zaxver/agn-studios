// v5 P0-11/P0-12（插件生态批）：dsh plugin-kit 包格式兼容层——纯函数层。
//
// 参照源码（dsh-go-src/sdk/plugin-kit/，只读对照）：
//  - schema/manifest.schema.json：dsh 插件 manifest（package.json "dshGo" 字段，
//    协议 v1，≤16KiB）。必填 v:1 + contributes；contributes 八类贡献面：
//    composer.actions(≤2)/message.actions(≤2)/composer.strip(≤1)/panels(≤4，
//    含 view 相对路径 + placement 枚举)/media(≤2)/micro(≤2)/overlays(≤2)/
//    composer.tools(≤2)/session.actions(≤2)/turn.note(≤1)。
//  - schema/view.schema.json：面板 view JSON 组件树（固定目录组件 + {"$":"data.x"}
//    绑定 + formula 有界算术）。
//  - app/lib/share_code/share_net.dart：npm registry 元数据（registry.npmjs.org
//    → registry.npmmirror.com 回落，dist.integrity sha512 摘要）。
//
// 本文件三层：
//  1. parseDshManifest：package.json（含 dshGo 字段）→ 结构化解析 +
//     校验（必填 v/contributes、id 模式、上限、贡献面枚举），缺失字段
//     如实报错不伪造；
//  2. dshManifestToToolPkg：dshGo manifest → AGN ToolPkg manifest 的字段
//     映射表转换（composer.tools → tools；contributes 八面 → mounts；
//     capabilities → 权限白名单裁剪）；映射不到的维度如实进
//     unmapped（不静默丢弃）；
//  3. parseDshView：view JSON → 校验（固定组件目录 + 绑定路径 + 深度/
//     大小上限），供前端 msgmenu/panel 挂载位渲染消费。
//
// 设计原则：零 IO、零外部依赖、纯函数可离线单测；网络下载链在
// plugin_dsh_downloader.dart（P0-12），REST 接线在 api_v1428.dart。
library;

import 'dart:convert';

// ---------------------------------------------------------------------------
// 常量（对照 manifest.schema.json / view.schema.json）
// ---------------------------------------------------------------------------

/// dshGo 贡献面键全集（manifest.schema.json contributes.*，含上限）。
const Map<String, int> kDshContributionSurfaces = <String, int>{
  'composer.actions': 2,
  'message.actions': 2,
  'composer.strip': 1,
  'panels': 4,
  'media': 2,
  'micro': 2,
  'overlays': 2,
  'composer.tools': 2,
  'session.actions': 2,
  'turn.note': 1,
};

/// dsh capabilities 枚举（manifest.schema.json）。
const Set<String> kDshCapabilities = <String>{
  'audio',
  'voice',
  'micro',
  'overlay',
  'files',
};

/// dsh wants 枚举（触达声明：draft/clipboard/message）。
const Set<String> kDshWants = <String>{'draft', 'clipboard', 'message'};

/// panel placement 枚举（manifest.schema.json $defs.panel.placement）。
const Set<String> kDshPanelPlacements = <String>{
  'session.tab',
  'features',
  'chat.panel',
  'plugin',
};

/// view.schema.json 固定组件目录（v1 + v2 全量；渲染由前端按目录分流，
/// 未实现组件如实标注，不冒充）。
const Set<String> kDshViewComponents = <String>{
  // v1 展示组件
  'stack', 'row', 'text', 'metric', 'chart', 'compare', 'steps', 'callout',
  'list', 'keyValue', 'progress', 'table', 'actions', 'image',
  // v2 输入组件
  'textField', 'number', 'stepper', 'toggle', 'slider', 'select', 'segmented',
  'chips', 'date', 'time', 'rating', 'form', 'tabs', 'collapsible',
  'accordion', 'carousel', 'timeline', 'grid', 'badge', 'tag', 'avatar',
  'codeBlock', 'divider', 'spacer', 'emptyState', 'gallery',
};

/// view JSON 大小上限（字节；manifest.schema.json panel.view ≤ 32KiB）。
const int kDshViewMaxBytes = 32 * 1024;

/// view 组件树节点数上限（x-dsh-go 约束由宿主执行；对齐 dsh 宿主量级）。
const int kDshViewMaxNodes = 200;

/// view 组件树深度上限。
const int kDshViewMaxDepth = 12;

/// dsh id 模式：^[A-Za-z0-9][A-Za-z0-9_.-]{0,39}$。
final RegExp _kDshIdRe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,39}$');

/// dsh pkg 名模式：^(@scope/)?name（npm 包名，≤214 字符）。
final RegExp _kDshPkgRe =
    RegExp(r'^(@[a-z0-9][a-z0-9._~-]*/)?[a-z0-9][a-z0-9._~-]*$');

/// 相对路径模式：^(\\./)?[^/\\\\][^\\\\]*$（包目录内、无反斜杠）。
final RegExp _kDshRelativePathRe = RegExp(r'^(\./)?[^/\\][^\\]*$');

/// 绑定路径模式：^data((\\.[^.\\[\\]]+)|(\\[[0-9]+\\])){0,16}$。
final RegExp _kDshBindingRe =
    RegExp(r'^data((\.[^.\[\]]+)|(\[[0-9]+\])){0,16}$');

// ---------------------------------------------------------------------------
// 1. dshGo manifest 解析 + 校验
// ---------------------------------------------------------------------------

/// dshGo manifest 解析结果。errors 非空 = 校验不通过；warnings 为容错提示。
Map<String, dynamic> parseDshManifest(dynamic packageJson, {int maxBytes = 16 * 1024}) {
  final errors = <String>[];
  final warnings = <String>[];
  if (packageJson is! Map) {
    return <String, dynamic>{
      'ok': false,
      'errors': <String>['package.json 必须是对象，实际为 ${packageJson.runtimeType}'],
      'warnings': warnings,
    };
  }
  // 大小红线（序列化后 ≤16KiB）。
  try {
    final size = _jsonBytes(packageJson);
    if (size > maxBytes) {
      errors.add('manifest 序列化后 ${size}B 超过上限 ${maxBytes}B');
    }
  } catch (_) {
    errors.add('manifest 无法序列化（含不可 JSON 化字段）');
  }
  // 顶层 name/version（package.json 标准 npm 字段，AGN 映射目标）。
  final name = _s(packageJson['name']).trim();
  if (name.isEmpty) {
    errors.add('package.json name 不能为空');
  } else if (!_kDshPkgRe.hasMatch(name) || name.length > 214) {
    errors.add('name「$name」不是合法 npm 包名');
  }
  final version = _s(packageJson['version']).trim();
  if (version.isEmpty) {
    errors.add('package.json version 不能为空');
  }
  final dshGo = packageJson['dshGo'];
  if (dshGo is! Map) {
    errors.add('package.json 缺少 dshGo 对象（dsh 插件协议 v1 必填）');
    return <String, dynamic>{
      'ok': false,
      'errors': errors,
      'warnings': warnings,
    };
  }
  // v 必须为 1（协议主版本）。
  final v = dshGo['v'];
  if (v != 1) {
    errors.add('dshGo.v 必须为 1（协议 v1），实际为 $v');
  }
  final dsh = <String, dynamic>{...dshGo};
  final minApp = _s(dsh['minApp']).trim();
  if (minApp.isNotEmpty && !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(minApp)) {
    errors.add('dshGo.minApp「$minApp」不是 x.y.z 版本号');
  }
  // wants：白名单外报错（从严——声明的触达面必须合法）。
  final wants = _stringList(dsh['wants']);
  for (final w in wants) {
    if (!kDshWants.contains(w)) {
      errors.add('dshGo.wants「$w」不在枚举 draft/clipboard/message 内');
    }
  }
  // capabilities：白名单外 warning（对照 dsh：桥忽略未知面）。
  final capabilities = _stringList(dsh['capabilities']);
  for (final c in capabilities) {
    if (!kDshCapabilities.contains(c)) {
      warnings.add('dshGo.capabilities「$c」不在枚举内，将被忽略');
    }
  }
  // contributes：必填对象 + 八面逐项校验。
  final contributes = dsh['contributes'];
  if (contributes is! Map) {
    errors.add('dshGo.contributes 必填且必须是对象');
    return <String, dynamic>{
      'ok': false,
      'errors': errors,
      'warnings': warnings,
    };
  }
  final parsedSurfaces = <String, List<Map<String, dynamic>>>{};
  for (final entry in contributes.entries) {
    final key = entry.key.toString();
    final limit = kDshContributionSurfaces[key];
    if (limit == null) {
      warnings.add('contributes「$key」不是 dsh 协议 v1 贡献面，将被忽略');
      continue;
    }
    final list = entry.value;
    if (list is! List) {
      errors.add('contributes.$key 必须是数组，实际为 ${list.runtimeType}');
      continue;
    }
    if (list.length > limit) {
      errors.add('contributes.$key 有 ${list.length} 项，超过协议上限 $limit');
    }
    final items = <Map<String, dynamic>>[];
    for (final e in list) {
      if (e is! Map) {
        errors.add('contributes.$key 内含非对象项，已剔除');
        continue;
      }
      final item = <String, dynamic>{...e};
      final id = _s(item['id']).trim();
      if (id.isEmpty) {
        errors.add('contributes.\$key 内有缺 id 的项');
      } else if (!_kDshIdRe.hasMatch(id)) {
        errors.add('contributes.\$key 的 id「\$id」不匹配 ^[A-Za-z0-9][A-Za-z0-9_.-]{0,39}\$');
      }
      // label 必填面（actions/tools/strip 带 label；panels 带 title）。
      if (key.contains('actions') || key == 'composer.tools') {
        final label = item['label'];
        if (label is String && label.trim().isEmpty) {
          errors.add('contributes.$key 的 id「$id」label 为空串');
        } else if (label == null && item['effect'] == null) {
          errors.add('contributes.$key 的 id「$id」缺 label（静态 effect 除外）');
        }
      }
      if (key == 'panels') {
        final title = item['title'];
        if (title == null || (title is String && title.trim().isEmpty)) {
          errors.add('contributes.panels 的 id「$id」缺 title');
        }
        final view = _s(item['view']).trim();
        if (view.isNotEmpty && !_kDshRelativePathRe.hasMatch(view)) {
          errors.add('contributes.panels 的 id「$id」view「$view」不是包内相对路径');
        }
        final placement = _stringList(item['placement']);
        if (placement.isEmpty && item['placement'] != null) {
          errors.add('contributes.panels 的 id「$id」placement 非法（须为非空数组）');
        }
        for (final p in placement) {
          if (!kDshPanelPlacements.contains(p)) {
            errors.add('contributes.panels 的 id「$id」placement「$p」不在枚举内');
          }
        }
      }
      items.add(item);
    }
    parsedSurfaces[key] = items;
  }
  // 同包内 id 唯一（manifest.schema.json $defs.id 描述）。
  final seenIds = <String, String>{};
  for (final entry in parsedSurfaces.entries) {
    for (final item in entry.value) {
      final id = _s(item['id']).trim();
      if (id.isEmpty) continue;
      final owner = seenIds[id];
      if (owner != null) {
        errors.add('id「$id」在 $owner 与 ${entry.key} 中重复（同包须唯一）');
      } else {
        seenIds[id] = entry.key;
      }
    }
  }
  return <String, dynamic>{
    'ok': errors.isEmpty,
    'errors': errors,
    'warnings': warnings,
    'name': name,
    'version': version,
    'dshGo': dsh,
    'surfaces': parsedSurfaces,
    'capabilities': capabilities.where(kDshCapabilities.contains).toList(),
    'wants': wants,
  };
}

// ---------------------------------------------------------------------------
// 2. dshGo manifest → AGN ToolPkg manifest 字段映射
// ---------------------------------------------------------------------------

/// dsh capabilities → AGN 权限白名单（tool_pkg.dart knownPermissions）映射表。
/// 对齐语义：files→file_read/file_write；clipboard/overlay 语义对齐；
/// audio/voice/micro 涉及录音/播报，AGN 权限模型无对应面 → unmapped。
const Map<String, List<String>> _kCapToPerms = <String, List<String>>{
  'files': <String>['file_read', 'file_write'],
  'overlay': <String>['ui_render'],
  'clipboard': <String>['clipboard'],
};

/// dsh 贡献面 → AGN 挂载位（plugin_runtime.dart kPluginMountPoints）映射表。
const Map<String, String> _kSurfaceToMount = <String, String>{
  'composer.actions': 'plusmenu', // 输入框侧动作 → 加号面板
  'composer.tools': 'plusmenu', // 输入框工具 → 加号面板
  'message.actions': 'msgmenu', // 消息菜单
  'session.actions': 'convops', // 对话操作
  'turn.note': 'turnnote', // 回合尾注
  'panels': 'panel', // 面板
};

/// dshGo manifest → AGN ToolPkg manifest（字段映射表转换，不伪造缺失字段）。
///
/// 映射表：
///  - name/version/description：package.json 标准字段直映；
///  - contributes.composer.tools[].id → tools（dsh 工具可被模型调用）；
///  - contributes 八面 → mounts（见 _kSurfaceToMount）；
///  - capabilities → permissions（白名单交集）；
///  - wants → unmapped（AGN 无内容触达声明面，如实记录不伪造）。
///
/// 返回 {manifest: AGN ToolPkg manifest, unmapped: {字段: 说明}, warnings}。
/// manifest 可直接送 validateToolPkg / toolPkgRuntime.install。
Map<String, dynamic> dshManifestToToolPkg(Map<String, dynamic> parsed) {
  final warnings = <String>[];
  final unmapped = <String, String>{};
  final dsh = parsed['dshGo'] as Map<String, dynamic>? ?? <String, dynamic>{};
  final surfaces =
      parsed['surfaces'] as Map<String, dynamic>? ?? <String, dynamic>{};
  // tools：composer.tools 的 id 列表（dsh 工具 = AGN 可调用工具）。
  final tools = <String>[];
  for (final t in (surfaces['composer.tools'] as List? ?? const [])) {
    if (t is Map) {
      final id = _s(t['id']).trim();
      if (id.isNotEmpty && !tools.contains(id)) tools.add(id);
    }
  }
  // mounts：贡献面映射。
  final mounts = <String>[];
  for (final entry in surfaces.entries) {
    final mount = _kSurfaceToMount[entry.key];
    if (mount == null) {
      unmapped[entry.key] = '贡献面「${entry.key}」无 AGN 挂载位映射';
      continue;
    }
    if (!mounts.contains(mount)) mounts.add(mount);
  }
  // permissions：capabilities 映射（白名单交集）。
  final perms = <String>[];
  final caps = (parsed['capabilities'] as List? ?? const [])
      .whereType<String>()
      .toSet();
  for (final c in caps) {
    final mapped = _kCapToPerms[c];
    if (mapped == null) {
      unmapped['capability:$c'] = '能力「$c」在 AGN 权限模型无对应权限，未映射';
      continue;
    }
    for (final p in mapped) {
      if (!perms.contains(p)) perms.add(p);
    }
  }
  // wants：AGN 无内容触达声明面。
  final wants = (parsed['wants'] as List? ?? const []);
  if (wants.isNotEmpty) {
    unmapped['wants'] = 'dshGo.wants（${wants.join('/')}）AGN 无对应声明面，未映射';
  }
  if ((surfaces['media'] as List? ?? const []).isNotEmpty) {
    unmapped['media'] = 'media 贡献面（音频/媒体资源）AGN 无对应挂载位';
  }
  if ((surfaces['micro'] as List? ?? const []).isNotEmpty) {
    unmapped['micro'] = 'micro 贡献面（微面板）AGN 无对应挂载位';
  }
  if ((surfaces['overlays'] as List? ?? const []).isNotEmpty) {
    unmapped['overlays'] = 'overlays 贡献面（悬浮层）AGN 无对应挂载位';
  }
  if (tools.isEmpty) {
    warnings.add('dsh 包无 composer.tools，映射后 tools 为空（纯 UI 插件，'
        '只能通过挂载位渲染与 msgmenu 使用，不能被模型调用）');
  }
  return <String, dynamic>{
    'manifest': <String, dynamic>{
      'name': parsed['name'] ?? '',
      'version': parsed['version'] ?? '',
      'description': _s(dsh['title']).trim().isNotEmpty
          ? _s(dsh['title']).trim()
          : _s(parsed['description']).trim(),
      'tools': tools,
      'permissions': perms,
      'mounts': mounts,
      'risk': 'medium', // 远端来源缺风险声明 → medium（不明即中风险）
      'source_kind': 'dsh',
      'dsh': dsh, // 原始 dshGo 字段全量保留（view 路径/panel 配置等）
    },
    'unmapped': unmapped,
    'warnings': warnings,
  };
}

// ---------------------------------------------------------------------------
// 3. view JSON 解析 + 校验（P0-12 view 渲染协议的校验层）
// ---------------------------------------------------------------------------

/// view JSON 校验结果。
/// {ok, errors, warnings, root: {type, title, v}, stats: {nodes, depth, bytes}}。
Map<String, dynamic> parseDshView(dynamic viewJson) {
  final errors = <String>[];
  final warnings = <String>[];
  if (viewJson is! Map) {
    return <String, dynamic>{
      'ok': false,
      'errors': <String>['view 必须是对象，实际为 ${viewJson.runtimeType}'],
      'warnings': warnings,
    };
  }
  final bytes = _jsonBytes(viewJson);
  if (bytes > kDshViewMaxBytes) {
    errors.add('view 序列化后 ${bytes}B 超过上限 ${kDshViewMaxBytes}B');
  }
  final node = _checkViewNode(viewJson, 0, errors, warnings);
  return <String, dynamic>{
    'ok': errors.isEmpty,
    'errors': errors,
    'warnings': warnings,
    'root': node,
    'stats': <String, dynamic>{
      'nodes': _nodeCount,
      'depth': _maxDepth,
      'bytes': bytes,
    },
  };
}

int _nodeCount = 0;
int _maxDepth = 0;

/// 递归校验单个组件节点（固定目录 + 深度计数）。
Map<String, dynamic> _checkViewNode(dynamic node, int depth,
    List<String> errors, List<String> warnings) {
  _nodeCount++;
  if (depth > _maxDepth) _maxDepth = depth;
  if (node is! Map) {
    if (node is String) {
      // children 内的纯字符串视为 text 快捷形式（dsh view.js builder 风格）。
      return <String, dynamic>{'type': 'text', 'text': node};
    }
    errors.add('组件节点必须是对象，实际为 ${node.runtimeType}');
    return <String, dynamic>{'type': 'unknown'};
  }
  if (_nodeCount > kDshViewMaxNodes) {
    errors.add('组件树节点数超过上限 $kDshViewMaxNodes');
    return <String, dynamic>{'type': 'truncated'};
  }
  if (depth > kDshViewMaxDepth) {
    errors.add('组件树深度超过上限 $kDshViewMaxDepth');
    return <String, dynamic>{'type': 'truncated'};
  }
  final type = _s(node['type']).trim();
  if (type.isEmpty) {
    errors.add('组件节点缺 type');
    return <String, dynamic>{'type': 'unknown'};
  }
  if (!kDshViewComponents.contains(type)) {
    warnings.add('组件「$type」不在固定目录内（dsh 协议未知组件），'
        '渲染层将如实降级为占位');
    return <String, dynamic>{'type': type, 'unknown': true};
  }
  // 标题（仅根；≤80 字符截断由渲染层做）。
  final title = node['title'];
  if (title != null && title is! String && title is! Map) {
    errors.add('组件「$type」的 title 必须是字符串或绑定对象');
  }
  // 子节点数组键递归（children/list/items/columns/rows 等容器键）。
  for (final key in const ['children', 'list', 'items', 'columns', 'rows']) {
    final v = node[key];
    if (v is List) {
      for (final c in v) {
        _checkViewNode(c, depth + 1, errors, warnings);
      }
    }
  }
  // 绑定对象校验：节点上任意 Map 型属性值（text/label/value/tone/icon/
  // action 等全域绑定语义——view.schema 各字段的绑定不限键白名单）。
  for (final entry in node.entries) {
    if (entry.key == 'type' || entry.key == 'title') continue;
    final v = entry.value;
    if (v is Map && v.containsKey(r'$')) {
      _checkBinding(v, errors);
    } else if (v is String && v.startsWith(r'{"$')) {
      // 容错：绑定写成了字符串形式（非标准，但给 warning 不硬拒）。
      warnings.add('组件「$type」的 ${entry.key} 用了字符串形式的绑定，已按绑定对象容错');
    }
  }
  return <String, dynamic>{'type': type};
}

/// 绑定对象校验（{"$": "data.path"}）。
void _checkBinding(dynamic v, List<String> errors) {
  if (v is! Map) return;
  final path = _s(v[r'$']).trim();
  if (path.isEmpty) {
    errors.add('绑定对象缺 \$ 路径');
    return;
  }
  if (!_kDshBindingRe.hasMatch(path)) {
    errors.add('绑定路径「$path」不匹配 ^data(\\.字段|\\[下标\\]) 模式');
  }
}

// ---------------------------------------------------------------------------
// 容错小工具（与 tool_pkg.dart 同风格）
// ---------------------------------------------------------------------------

String _s(dynamic v) => v == null ? '' : (v is String ? v : v.toString());

List<String> _stringList(dynamic v) {
  if (v is List) {
    return <String>[
      for (final dynamic e in v)
        if (_s(e).trim().isNotEmpty) _s(e).trim(),
    ];
  }
  return <String>[];
}

int _jsonBytes(dynamic v) {
  // UTF-8 字节数（codeUnits 逐码元估算：ASCII 1B、两字节区 2B、其余按 3B
  // 计；BMP 外字符按 4B——codeUnits 已拆代理对，各按 3B 覆盖）。
  final s = v is String ? v : _encodeOr(v);
  var bytes = 0;
  for (final cu in s.codeUnits) {
    bytes += cu < 0x80 ? 1 : (cu < 0x800 ? 2 : 3);
  }
  return bytes;
}

String _encodeOr(dynamic v) {
  try {
    return jsonEncode(v);
  } catch (_) {
    return '';
  }
}

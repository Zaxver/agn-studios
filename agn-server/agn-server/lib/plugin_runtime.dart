/// AGN 插件生态（AGNP v1，v3 报告 7.2 渐进口径）——核心执行层。
///
/// 立足既有地基（不重造轮子）：
///  - ToolPkgRuntime（v1.4.28）：manifest 校验 / 安装 / 权限裁剪 /
///    Hook / Provider 注入 / REST `/api/tool-pkgs/*` 全套；
///  - QuickJS sandbox:'tools'（第七十批）：fetch（仅 http(s)、10s 超时、
///    256KB 截断）+ Tools.Files（工作区根内强制、写 ≤1MB）；
///  - 桌面端 tool_pkg.dart：在线分发字段红线（url/downloadurl/remoteurl
///    出现即拒绝——插件必须本地导入）。
///
/// 本文件补齐 7.2 渐进口径的核心三件（invoke schema + 权限门 + 设置）：
///  1. [pluginScriptOf] / [PluginScriptStore]：脚本（工具名 → JS 源码）
///     持久化在 config.extras.plugin_scripts（包名为键的嵌套 Map），
///     安装/卸载由 REST 层同步维护。
///  2. [parsePluginSettings] / [PluginSettingsGate]：manifest.settings
///     schema（开关/选项/文本/数字四型 + required 标记）解析与校验；
///     「插件必须需要配置才能使用」= required 项未配置时 invoke 拒绝。
///  3. [pluginInvoke]：统一执行入口——权限门（granted 未含声明权限 →
///     拒绝）→ 设置门（required 未配置 → 拒绝）→ 脚本拼装（注入
///     `__pluginSettings`/`__pluginArgs` 全局）→ jsEval 桥（sandbox:
///     'tools'）→ 结果归一化。执行器由调用方注入（离线可测）。
///
/// 真实边界（如实、不冒充）：jsEval 桥不可用（前端未连 WS）时如实
/// ok:false 引导；本文件不做 HTML 渲染（view schema 挂载位 v1 先做
/// panel 一处，由前端消费 manifest.mounts 声明自行渲染）。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

/// 挂载位白名单（对齐 dsh-go 七挂载位的 v1 子集 + 前缀占位）。
/// v1 渐进：panel（面板）先落地；其余六位（capsule/statusbar/msgmenu/
/// plusmenu/convops/turnnote）仅允许声明、注册时如实标注 pending。
const Set<String> kPluginMountPoints = <String>{
  'panel', // 面板（前端 extras 页插件 tab 挂载）
  'capsule', // 胶囊（聊天页顶部胶囊条，pending）
  'statusbar', // 状态条（pending）
  'msgmenu', // 消息菜单（pending）
  'plusmenu', // 加号面板（pending）
  'convops', // 对话操作（pending）
  'turnnote', // 回合尾注（pending）
};

/// v1 已实现（前端有对应挂载位渲染）的挂载位。
/// v5 P1-27/P2-12：msgmenu（消息菜单）落地——前端长按消息菜单动态
/// 合并已安装插件 message.actions 贡献项（main_screen._showMsgMenu）。
const Set<String> kPluginMountsImplemented = <String>{'panel', 'msgmenu'};

/// 风险分级白名单（市场/安装页展示用）。
const Set<String> kPluginRiskLevels = <String>{'low', 'medium', 'high'};

/// 设置项类型白名单（原生编辑页四型，对齐 dsh-go 渐进口径）。
const Set<String> kPluginSettingTypes = <String>{'toggle', 'select', 'text', 'number'};

/// 归一化挂载位声明：非法值剔除、去重；未知位保留并标 pending。
/// 返回 {mounts: List<String>, pending: List<String>}。
Map<String, dynamic> normalizePluginMounts(dynamic raw) {
  final seen = <String>{};
  final mounts = <String>[];
  final pending = <String>[];
  final list = raw is List ? raw : const [];
  for (final m in list) {
    final s = m.toString().trim().toLowerCase();
    if (s.isEmpty || seen.contains(s)) continue;
    seen.add(s);
    if (kPluginMountPoints.contains(s)) {
      mounts.add(s);
      if (!kPluginMountsImplemented.contains(s)) pending.add(s);
    }
    // 白名单外：静默丢弃（与 permissions 裁剪口径一致——从严）。
  }
  return <String, dynamic>{'mounts': mounts, 'pending': pending};
}

/// 归一化风险分级：非法/缺失 → 'medium'（不明即中风险，不默认 low）。
String normalizePluginRisk(dynamic raw) {
  final s = raw?.toString().trim().toLowerCase() ?? '';
  return kPluginRiskLevels.contains(s) ? s : 'medium';
}

// ---------------------------------------------------------------------------
// 设置 schema（manifest.settings）
// ---------------------------------------------------------------------------

/// 单个设置项的解析结果（不可变）。
class PluginSettingItem {
  const PluginSettingItem({
    required this.key,
    required this.type,
    required this.required,
    this.def,
    this.options = const <String>[],
    this.label = '',
  });
  final String key;
  final String type; // toggle/select/text/number
  final bool required;
  final dynamic def; // 缺省值（toggle→bool、number→num、其余→String）
  final List<String> options; // select 选项
  final String label;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'key': key,
        'type': type,
        'required': required,
        if (def != null) 'default': def,
        if (options.isNotEmpty) 'options': List<String>.from(options),
        if (label.isNotEmpty) 'label': label,
      };
}

/// 解析 manifest.settings（非法项剔除并归 warning，合法项归一化）。
/// 返回 {items: List<PluginSettingItem>, warnings: List<String>}。
Map<String, dynamic> parsePluginSettings(dynamic raw) {
  final items = <PluginSettingItem>[];
  final warnings = <String>[];
  if (raw is! List) return <String, dynamic>{
    'items': items,
    'warnings': warnings,
  };
  for (final e in raw) {
    if (e is! Map) continue;
    final key = (e['key'] ?? e['name'] ?? '').toString().trim();
    if (key.isEmpty) continue;
    final typeRaw = (e['type'] ?? 'text').toString().trim().toLowerCase();
    if (!kPluginSettingTypes.contains(typeRaw)) {
      warnings.add('设置项 $key 类型「$typeRaw」不在四型白名单（toggle/select/text/number），已剔除');
      continue;
    }
    final options = <String>[];
    if (typeRaw == 'select') {
      final o = e['options'];
      if (o is List) {
        for (final x in o) {
          final s = x.toString().trim();
          if (s.isNotEmpty) options.add(s);
        }
      }
      if (options.isEmpty) {
        warnings.add('设置项 $key 类型为 select 但 options 为空，已剔除');
        continue;
      }
    }
    items.add(PluginSettingItem(
      key: key,
      type: typeRaw,
      required: e['required'] == true,
      def: e['default'] ?? e['def'],
      options: options,
      label: (e['label'] ?? '').toString().trim(),
    ));
  }
  return <String, dynamic>{'items': items, 'warnings': warnings};
}

/// 设置值读写门（纯函数，存储由调用方注入）。
class PluginSettingsGate {
  const PluginSettingsGate(this.items);
  final List<PluginSettingItem> items;

  /// required 项是否全部已配置（值非 null 且非空串）。
  /// 「插件必须需要配置才能使用」的判定点。
  Map<String, dynamic> checkConfigured(Map<String, dynamic> values) {
    final missing = <String>[];
    for (final it in items) {
      if (!it.required) continue;
      final v = values[it.key];
      final empty = v == null ||
          (v is String && v.trim().isEmpty) ||
          (v is num && v.isNaN);
      if (empty) missing.add(it.key);
    }
    return <String, dynamic>{
      'ok': missing.isEmpty,
      'missing': missing,
    };
  }

  /// 值归一化（保存入口）：类型转换 + 缺省填充 + 白名单校验。
  /// 返回 {values: Map, errors: List<String>}；非法值剔除并报错（不静默改写）。
  Map<String, dynamic> normalizeValues(Map<String, dynamic> raw) {
    final values = <String, dynamic>{};
    final errors = <String>[];
    for (final it in items) {
      if (!raw.containsKey(it.key)) continue;
      final v = raw[it.key];
      switch (it.type) {
        case 'toggle':
          if (v is bool) {
            values[it.key] = v;
          } else if (v is String && (v == 'true' || v == 'false')) {
            values[it.key] = v == 'true';
          } else {
            errors.add('设置项 ${it.key} 需布尔（toggle），收到 ${v.runtimeType}');
          }
          break;
        case 'select':
          final s = v.toString();
          if (it.options.contains(s)) {
            values[it.key] = s;
          } else {
            errors.add('设置项 ${it.key} 的值「$s」不在选项 ${it.options} 内');
          }
          break;
        case 'number':
          if (v is num) {
            values[it.key] = v;
          } else if (v is String) {
            final n = num.tryParse(v);
            if (n != null) {
              values[it.key] = n;
            } else {
              errors.add('设置项 ${it.key} 需数字，收到「$v」');
            }
          } else {
            errors.add('设置项 ${it.key} 需数字，收到 ${v.runtimeType}');
          }
          break;
        default: // text
          final s = v.toString();
          if (s.trim().isNotEmpty) values[it.key] = s;
          break;
      }
    }
    return <String, dynamic>{'values': values, 'errors': errors};
  }
}

// ---------------------------------------------------------------------------
// 脚本存取（config.extras.plugin_scripts）
// ---------------------------------------------------------------------------

/// 插件脚本存取纯函数：extras.plugin_scripts 形如
/// {包名: {工具名: {source: String, sha256: String}}}。
class PluginScriptStore {
  /// 写入一个包的全部脚本（安装时）。返回更新后的 plugin_scripts Map。
  /// v5 P2-11：摘要字段改用真 SHA-256（crypto 包）——此前 FNV-1a 128bit
  /// 变体冒名 sha256 字段名（审计指出），现为诚实命名 + 真算法双修。
  static Map<String, dynamic> putPackage(
    Map<String, dynamic> extras,
    String pkg,
    Map<String, String> scripts,
  ) {
    final store = _read(extras);
    if (scripts.isEmpty) {
      store.remove(pkg);
    } else {
      store[pkg] = <String, dynamic>{
        for (final e in scripts.entries)
          e.key: <String, dynamic>{
            'source': e.value,
            'sha256': sha256Hex(e.value),
          },
      };
    }
    return <String, dynamic>{...extras, 'plugin_scripts': store};
  }

  /// 卸载：移除整个包的脚本。
  static Map<String, dynamic> removePackage(
      Map<String, dynamic> extras, String pkg) {
    final store = _read(extras);
    store.remove(pkg);
    return <String, dynamic>{...extras, 'plugin_scripts': store};
  }

  /// 读取某工具的脚本源码（null = 无脚本）。
  static String? scriptOf(Map<String, dynamic> extras, String pkg, String tool) {
    final p = _read(extras)[pkg];
    if (p is! Map) return null;
    final t = p[tool];
    if (t is! Map) return null;
    return t['source']?.toString();
  }

  /// 摘要核对：脚本源码摘要与安装时登记的摘要是否一致（版本 pin /
  /// 防篡改）。返回 true=一致或无登记摘要（旧数据兼容）。
  static bool verifyIntegrity(
      Map<String, dynamic> extras, String pkg, String tool, String source) {
    final p = _read(extras)[pkg];
    if (p is! Map) return false;
    final t = p[tool];
    if (t is! Map) return false;
    final reg = t['sha256']?.toString();
    if (reg == null || reg.isEmpty) return true; // 旧数据无摘要：放行
    // v5 P2-11：新数据为真 SHA-256（64 hex）；旧数据为 FNV-1a 128bit
    // 变体（32 hex，字段名历史上冒名 sha256）。两种长度分别按各自算法
    // 核对，不混算（旧脚本重装后自然升级为真 SHA-256）。
    if (reg.length == 64) return reg == sha256Hex(source);
    return reg == fnv1a128(source);
  }

  static Map<String, dynamic> _read(Map<String, dynamic> extras) {
    final s = extras['plugin_scripts'];
    if (s is Map) {
      return Map<String, dynamic>.from(s);
    }
    return <String, dynamic>{};
  }
}

/// 真 SHA-256 摘要（hex 小写；crypto 包——pubspec 既有依赖）。
String sha256Hex(String input) =>
    crypto.sha256.convert(utf8.encode(input)).toString();

/// FNV-1a 128bit 变体摘要（hex 32 位；v5 P2-11 前的旧算法，保留仅为
/// 校验旧登记数据的完整性——不再用于新写入）。
String fnv1a128(String input) {
  final bytes = utf8.encode(input);
  var h1 = 0xcbf29ce484222325, h2 = 0x84222325cbf29ce4;
  for (final b in bytes) {
    h1 = (h1 ^ b) * 0x100000001b3 & 0xFFFFFFFFFFFFFFFF;
    h2 = (h2 ^ ((b << 3) | (b >> 5) & 0xFF)) * 0x100000001b3 & 0xFFFFFFFFFFFFFFFF;
  }
  return (h1.toRadixString(16).padLeft(16, '0') +
          h2.toRadixString(16).padLeft(16, '0'))
      .toLowerCase();
}

// ---------------------------------------------------------------------------
// 统一执行入口 pluginInvoke
// ---------------------------------------------------------------------------

/// jsEval 桥注入签名：与 llm.dart _bridgeTool('js_eval', {...}) 同构。
/// 返回 {success: bool, output: String}（失败 output 为错误说明）。
typedef PluginJsEvalBridge = Future<Map<String, dynamic>> Function(
    Map<String, dynamic> args);

/// 插件工具统一执行（AGNP v1 invoke schema）。
///
/// 参数：
///  - [pkg]/[tool]：包名与工具名（须已在 ToolPkgRuntime 注册）；
///  - [args]：模型侧工具调用参数（JSON 可序列化）；
///  - [extras]：config.extras（读 plugin_scripts / plugin_settings）；
///  - [granted]：该包已授权的权限集合；
///  - [requiredPerms]：manifest 声明的权限集合；
///  - [settingsItems]：parsePluginSettings 解析出的设置项；
///  - [jsEval]：QuickJS 桥（sandbox:'tools'）；
///  - [workspace]：工作区根（sandbox:'tools' 需要时传入）。
///
/// 执行序（从严到宽，任一失败如实返回）：
///  权限门 → 设置门 → 脚本定位 → 摘要核对 → 拼装注入 → jsEval → 归一化。
Future<Map<String, dynamic>> pluginInvoke({
  required String pkg,
  required String tool,
  required Map<String, dynamic> args,
  required Map<String, dynamic> extras,
  required Set<String> granted,
  required Set<String> requiredPerms,
  required List<PluginSettingItem> settingsItems,
  required PluginJsEvalBridge jsEval,
  String workspace = '',
}) async {
  // ① 权限门：声明权限必须全部已授予（首次询问由安装流程完成）。
  final missingPerms = requiredPerms.difference(granted).toList()..sort();
  if (missingPerms.isNotEmpty) {
    return <String, dynamic>{
      'ok': false,
      'error': '权限未授予：${missingPerms.join('、')}（请在插件设置页授权后重试）',
      'stage': 'permission_gate',
    };
  }
  // ② 设置门：required 项未配置 → 拒绝（「必须配置才能使用」）。
  final gate = PluginSettingsGate(settingsItems);
  final values = _readPluginSettings(extras, pkg);
  final cfgOk = gate.checkConfigured(values);
  if (cfgOk['ok'] != true) {
    return <String, dynamic>{
      'ok': false,
      'error': '插件需要配置后才能使用：缺少必填设置 ${(cfgOk['missing'] as List).join('、')}',
      'stage': 'settings_gate',
    };
  }
  // ③ 脚本定位。
  final source = PluginScriptStore.scriptOf(extras, pkg, tool);
  if (source == null) {
    return <String, dynamic>{
      'ok': false,
      'error': '工具「$tool」在包「$pkg」中没有脚本（检查安装包 scripts 字段）',
      'stage': 'script_lookup',
    };
  }
  // ④ 摘要核对（防篡改 / 版本 pin）。
  if (!PluginScriptStore.verifyIntegrity(extras, pkg, tool, source)) {
    return <String, dynamic>{
      'ok': false,
      'error': '脚本摘要核对失败（内容与安装时不一致，请重新安装插件包）',
      'stage': 'integrity_check',
    };
  }
  // ⑤ 拼装：脚本前注入 __pluginSettings / __pluginArgs 全局（只读快照，
  // 脚本内改不影响外部）。JSON 序列化失败如实报错。
  String injected;
  try {
    injected =
        'var __pluginSettings = ${jsonEncode(values)}; var __pluginArgs = ${jsonEncode(args)};\n'
        '$source';
  } catch (e) {
    return <String, dynamic>{
      'ok': false,
      'error': '插件参数序列化失败：$e',
      'stage': 'inject',
    };
  }
  // ⑥ jsEval 桥（sandbox:'tools'：fetch + Tools.Files）。
  Map<String, dynamic> r;
  try {
    r = await jsEval(<String, dynamic>{
      'code': injected,
      'sandbox': 'tools',
      if (workspace.isNotEmpty) 'workspace': workspace,
    });
  } catch (e) {
    return <String, dynamic>{
      'ok': false,
      'error': '插件执行桥异常：$e',
      'stage': 'js_eval',
    };
  }
  // ⑦ 归一化：桥 {success, output} → {ok, result}。
  final ok = r['success'] == true;
  return <String, dynamic>{
    'ok': ok,
    if (ok)
      'result': r['output']?.toString() ?? ''
    else
      'error': r['output']?.toString().isNotEmpty == true
          ? r['output'].toString()
          : '插件执行失败',
    'stage': ok ? 'done' : 'js_eval',
    'package': pkg,
    'tool': tool,
  };
}

Map<String, dynamic> _readPluginSettings(
    Map<String, dynamic> extras, String pkg) {
  final ps = extras['plugin_settings'];
  if (ps is! Map) return <String, dynamic>{};
  final v = ps[pkg];
  if (v is Map) return Map<String, dynamic>.from(v);
  return <String, dynamic>{};
}

// ---------------------------------------------------------------------------
// v5 P1-27/P2-12：msgmenu（消息菜单）挂载位——注册表纯函数层
// ---------------------------------------------------------------------------

/// msgmenu 注册表条目（不可变语义的 plain map）：
/// {pkg, id, label, kind}。kind：'dsh'（dshGo.message.actions 贡献项）/
/// 'agn'（AGNP manifest.mounts 含 msgmenu 的包整包注册，label = description）。
Map<String, dynamic> _msgmenuEntry(
    String pkg, String id, String label, String kind) {
  return <String, dynamic>{
    'pkg': pkg,
    'id': id,
    'label': label,
    'kind': kind,
  };
}

/// 从已安装包清单（extras.v1428.tool_pkgs_installed）收集 msgmenu 注册表。
/// dsh 包：读 manifest.dsh.contributes['message.actions']（id/label）；
/// AGNP 包：manifest.mounts 含 'msgmenu' 即整包注册（无 per-item id，
/// label 用包 description，id 用包名——点按走插件 invoke 语义）。
/// 只收 mounts 含 msgmenu 的包；label 空/超长（>12 字符）如实跳过并记
/// skipped（参照 dsh message.actions label ≤12 字符约束）。
List<Map<String, dynamic>> collectPluginMsgMenu(
    List<Map<String, dynamic>> installedPkgs) {
  return (collectPluginMsgMenuDetailed(installedPkgs)['entries']
      as List<Map<String, dynamic>>);
}

/// 收集 msgmenu 注册表（带 skipped 明细）。
/// 返回 {entries: [{pkg, id, label, kind}], skipped: [原因]}。
Map<String, dynamic> collectPluginMsgMenuDetailed(
    List<Map<String, dynamic>> installedPkgs) {
  final entries = <Map<String, dynamic>>[];
  final skipped = <String>[];
  for (final pkg in installedPkgs) {
    final name = pkg['name']?.toString() ?? '';
    if (name.isEmpty) continue;
    final manifest = pkg['manifest'] is Map
        ? Map<String, dynamic>.from(pkg['manifest'] as Map)
        : <String, dynamic>{};
    final mounts = normalizePluginMounts(manifest['mounts'])['mounts'];
    if ((mounts as List?)?.contains('msgmenu') != true) continue;
    // dsh 贡献面优先：per-item 注册。
    final dsh = manifest['dsh'] is Map
        ? Map<String, dynamic>.from(manifest['dsh'] as Map)
        : <String, dynamic>{};
    final contributes = dsh['contributes'] is Map
        ? Map<String, dynamic>.from(dsh['contributes'] as Map)
        : <String, dynamic>{};
    final actions = contributes['message.actions'];
    if (actions is List && actions.isNotEmpty) {
      for (final a in actions) {
        if (a is! Map) continue;
        final id = a['id']?.toString() ?? '';
        final label = _resolveDshLabel(a['label']);
        if (id.isEmpty) {
          skipped.add('$name: message.actions 项缺 id');
          continue;
        }
        if (label.isEmpty) {
          skipped.add('$name/$id: label 为空');
          continue;
        }
        if (label.length > 12) {
          skipped.add('$name/$id: label「$label」超过 12 字符（dsh 协议上限）');
          continue;
        }
        entries.add(_msgmenuEntry(name, id, label, 'dsh'));
      }
      continue;
    }
    // AGNP 整包注册。
    final label = manifest['description']?.toString() ?? '';
    if (label.isEmpty || label.length > 12) {
      skipped.add(
          '$name: 整包 msgmenu 注册但 description 为空或超 12 字符，跳过');
      continue;
    }
    entries.add(_msgmenuEntry(name, name, label, 'agn'));
  }
  return <String, dynamic>{'entries': entries, 'skipped': skipped};
}

/// dsh label 解析：string 直取；locale map 按 zh→en→first 回退
/// （对齐 manifest.schema.json $defs.text 的 locale 解析序 exact→lang→
/// en→zh→first 的实用子集）。
String _resolveDshLabel(dynamic label) {
  if (label is String) return label.trim();
  if (label is Map && label.isNotEmpty) {
    for (final k in ['zh', 'en']) {
      final v = label[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    final first = label.values.first;
    if (first is String) return first.trim();
  }
  return '';
}

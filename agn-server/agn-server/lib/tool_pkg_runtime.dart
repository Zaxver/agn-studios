// v1.4.34 · ToolPkg 运行时：loader / Hook 注册 / Provider 注入 / 工具执行。
//
// 背景（DEV-06 / P1-11）：v1.4.28~v1.4.33 只交付了 manifest 校验 + install-plan
// 纯数据层，没有 loader / 执行。本文件补齐运行时层，使本地 ToolPkg 包的
// tools/hooks/providers 能被真实注册并执行。
//
// 设计原则：
//  - 纯 Dart SDK，零外部依赖（不引入新 pub 包）。
//  - 本地包的 scripts 通过 agn/quickjs 通道执行（Agent 工具 js_eval）。
//  - Hook 注册接入 tool_runtime.dart 的 pre/post Hook 机制。
//  - Provider 注入把包声明的 providers 写入 store 的 providers 列表。
//  - 纯逻辑层可离线单测；真机 .so 加载由 Kotlin 侧如实反映。
//  - G8 红线：仅本地包，无在线分发。
library;

import 'dart:convert';

// ---------------------------------------------------------------------------
// 容错（与 tool_pkg.dart 一致的风格）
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
// 已安装包记录
// ---------------------------------------------------------------------------
class InstalledToolPkg {
  final String name;
  final String version;
  final String description;
  final List<String> tools;
  final List<String> providers;
  final List<String> hooks;
  final List<String> permissions;
  final String installedAt;
  final Map<String, dynamic> manifest;

  InstalledToolPkg({
    required this.name,
    required this.version,
    this.description = '',
    this.tools = const <String>[],
    this.providers = const <String>[],
    this.hooks = const <String>[],
    this.permissions = const <String>[],
    required this.installedAt,
    required this.manifest,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'version': version,
        'description': description,
        'tools': List<String>.from(tools),
        'providers': List<String>.from(providers),
        'hooks': List<String>.from(hooks),
        'permissions': List<String>.from(permissions),
        'installedAt': installedAt,
        'manifest': manifest,
      };

  static InstalledToolPkg fromJson(dynamic v) {
    final m = _asMap(v);
    return InstalledToolPkg(
      name: _s(m['name']).trim(),
      version: _s(m['version']).trim(),
      description: _s(m['description']).trim(),
      tools: _stringList(m['tools']),
      providers: _stringList(m['providers']),
      hooks: _stringList(m['hooks']),
      permissions: _stringList(m['permissions']),
      installedAt: _s(m['installedAt']),
      manifest: m['manifest'] is Map<String, dynamic>
          ? m['manifest'] as Map<String, dynamic>
          : <String, dynamic>{},
    );
  }
}

// ---------------------------------------------------------------------------
// 运行时状态
// ---------------------------------------------------------------------------
/// 进程内存态：已安装包列表 + 活跃工具→包映射 + 活跃 Hook 列表。
/// 进程重启即清空（与 DeviceImplementationLedger 一致的设计）。
class ToolPkgRuntime {
  final List<InstalledToolPkg> _installed = <InstalledToolPkg>[];
  final Map<String, String> _toolToPkg = <String, String>{};
  final List<Map<String, dynamic>> _activeHooks = <Map<String, dynamic>>[];
  final List<String> _injectedProviders = <String>[];

  List<InstalledToolPkg> get installed =>
      List<InstalledToolPkg>.unmodifiable(_installed);

  Map<String, String> get toolToPkg =>
      Map<String, String>.unmodifiable(_toolToPkg);

  List<Map<String, dynamic>> get activeHooks =>
      List<Map<String, dynamic>>.unmodifiable(_activeHooks);

  List<String> get injectedProviders =>
      List<String>.unmodifiable(_injectedProviders);

  /// 安装一个包：校验 → 注册工具 → 注册 Hook → 注入 Provider。
  /// 返回安装结果，绝不抛异常。
  Map<String, dynamic> install(Map<String, dynamic> manifest,
      {List<String> enabledTools = const <String>[],
      List<String> grantedPermissions = const <String>[]}) {
    final name = _s(manifest['name']).trim();
    final version = _s(manifest['version']).trim();
    if (name.isEmpty || version.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': 'name 和 version 不能为空',
      };
    }

    // 检查是否已安装
    final existing = _installed.indexWhere((p) => p.name == name);
    if (existing >= 0) {
      // 先卸载旧版
      uninstall(name);
    }

    final tools = _stringList(manifest['tools']);
    final providers = _stringList(manifest['providers']);
    final hooks = _stringList(manifest['hooks']);
    final permissions = _stringList(manifest['permissions']);

    // 权限裁剪
    final granted = <String>{
      for (final p in grantedPermissions)
        if (p.trim().isNotEmpty) p.trim(),
    };
    final effectivePerms = <String>[
      for (final p in permissions)
        if (granted.contains(p)) p,
    ];

    // 工具注册：enabledTools 为空表示全量
    final enabled = enabledTools.isEmpty
        ? null
        : <String>{
            for (final e in enabledTools)
              if (e.trim().isNotEmpty) e.trim(),
          };
    final registeredTools = <String>[];
    final skippedTools = <String>[];
    for (final t in tools) {
      if (enabled != null && !enabled.contains(t)) {
        skippedTools.add(t);
        continue;
      }
      _toolToPkg[t] = name;
      registeredTools.add(t);
    }

    // Hook 注册：把每个 hook 名转为 tool_runtime 格式
    for (final h in hooks) {
      _activeHooks.add(<String, dynamic>{
        'tool': '*',
        'phase': h, // pre / post / onError 等
        'enabled': true,
        'pkg': name,
      });
    }

    // Provider 注入
    for (final p in providers) {
      if (!_injectedProviders.contains(p)) {
        _injectedProviders.add(p);
      }
    }

    final pkg = InstalledToolPkg(
      name: name,
      version: version,
      description: _s(manifest['description']).trim(),
      tools: registeredTools,
      providers: providers,
      hooks: hooks,
      permissions: effectivePerms,
      installedAt: DateTime.now().toIso8601String(),
      manifest: manifest,
    );
    _installed.add(pkg);

    return <String, dynamic>{
      'ok': true,
      'package': name,
      'version': version,
      'tools_registered': registeredTools.length,
      'tools_skipped': skippedTools.length,
      'hooks_registered': hooks.length,
      'providers_injected': providers.length,
      'permissions_effective': effectivePerms.length,
    };
  }

  /// 卸载一个包：移除工具映射 / Hook / Provider。
  Map<String, dynamic> uninstall(String name) {
    final before = _installed.length;
    _installed.removeWhere((p) => p.name == name);
    _toolToPkg.removeWhere((tool, pkg) => pkg == name);
    _activeHooks.removeWhere((h) => h['pkg'] == name);
    // Provider 注入的清理：只移除该包独有的
    final remainingProviders = <String>{};
    for (final p in _installed) {
      remainingProviders.addAll(p.providers);
    }
    _injectedProviders.removeWhere((p) => !remainingProviders.contains(p));

    return <String, dynamic>{
      'ok': true,
      'removed': before - _installed.length,
    };
  }

  /// 查找工具所属包名（null = 内置工具或未注册）。
  String? pkgOfTool(String tool) => _toolToPkg[tool];

  /// 工具是否属于某个已安装包。
  bool isToolFromPkg(String tool) => _toolToPkg.containsKey(tool);

  /// 执行包内脚本：通过 js_eval 通道。
  /// 本方法只构造执行请求，真执行由调用方（Agent 工具链 / bridge）完成。
  Map<String, dynamic> buildExecRequest(String tool, Map<String, dynamic> args) {
    final pkgName = _toolToPkg[tool];
    if (pkgName == null) {
      return <String, dynamic>{
        'ok': false,
        'error': '工具「$tool」不属于任何已安装的 ToolPkg',
      };
    }
    final pkg = _installed.firstWhere((p) => p.name == pkgName);
    return <String, dynamic>{
      'ok': true,
      'tool': tool,
      'package': pkgName,
      'version': pkg.version,
      'exec_method': 'js_eval',
      // v3 审计报告不完整#3（第七十批）：QuickJS tools 沙箱已上线——
      // ToolPkg 脚本现在可用 sandbox:'tools' 获得文件 / 网络能力。
      'script_hint': 'ToolPkg 脚本通过 Agent 工具链 js_eval（agn/quickjs 通道）执行；'
          '调用 js_eval 时传 sandbox:"tools" 可注入 fetch(url, options)'
          '（仅 http/https，超时 10s，响应截断 256KB，失败返回 {ok:false,error}）'
          '与 Tools.Files（read/write/list，路径限后端工作区根内防穿越，'
          '写单文件 ≤1MB）；默认 sandbox:"pure" 纯计算',
    };
  }

  /// 运行时摘要。
  Map<String, dynamic> summary() => <String, dynamic>{
        'installed_count': _installed.length,
        'tools_registered': _toolToPkg.length,
        'hooks_active': _activeHooks.length,
        'providers_injected': _injectedProviders.length,
        'packages': _installed.map((p) => p.toJson()).toList(),
      };

  /// 序列化（用于持久化到 store config extras）。
  List<Map<String, dynamic>> toJsonList() =>
      _installed.map((p) => p.toJson()).toList();

  /// 从持久化数据恢复（进程重启后）。
  void restore(List<dynamic> data) {
    _installed.clear();
    _toolToPkg.clear();
    _activeHooks.clear();
    _injectedProviders.clear();
    for (final item in data) {
      final pkg = InstalledToolPkg.fromJson(item);
      _installed.add(pkg);
      for (final t in pkg.tools) {
        _toolToPkg[t] = pkg.name;
      }
      for (final h in pkg.hooks) {
        _activeHooks.add(<String, dynamic>{
          'tool': '*',
          'phase': h,
          'enabled': true,
          'pkg': pkg.name,
        });
      }
      for (final p in pkg.providers) {
        if (!_injectedProviders.contains(p)) {
          _injectedProviders.add(p);
        }
      }
    }
  }
}

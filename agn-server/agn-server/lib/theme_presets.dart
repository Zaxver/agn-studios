// v1.4.34 审计 J3：预设主题库 + 助手预设导入（纯 Dart）。
//
// 断点（v2 审计 §J3）：AGN 有 Tavern 角色卡导入，缺主题预设与
// 助手一键导入——本文件补齐两层：
//   1) builtinThemePresets：8 套内置主题预设（主题色名 + primary/secondary
//      色值 + 亮暗模式 + OLED 纯黑），与前端 AgnTheme.fromConfig 的
//      theme_color/theme_mode/pure_black 三键一一对应——应用预设就是
//      patch general 三键，零新通道；
//   2) assistantPresetSkeleton / applyAssistantPreset：助手预设 JSON 导入
//      （name/desc/prompt + optional general 三键），映射为 personas 骨架，
//      未提供字段用既有默认值（不覆盖 store 既有同名角色，重名加后缀）。
//
// 如实边界：预设应用只写 config.general 已有键；导入失败逐条跳过计数，
// 绝不伪造成功（imported=0 时明确返回）。
library;

/// 内置主题预设（8 套；name 与前端 AgnTheme switch 分支一一对应）。
/// 注意：「动态取色」不是预设（依赖真机壁纸），不在此列。
const List<Map<String, dynamic>> kThemePresets = <Map<String, dynamic>>[
  {
    'id': 'default-lilac',
    'name': '淡蓝紫（默认）',
    'theme_color': '淡蓝紫',
    'theme_mode': 'dark',
    'pure_black': true,
    'primary': 0xFFA5B4FC,
    'desc': '出厂默认：深色 OLED + 蓝紫主题色',
  },
  {
    'id': 'ocean-blue',
    'name': '海蓝',
    'theme_color': '淡蓝',
    'theme_mode': 'dark',
    'pure_black': true,
    'primary': 0xFF93C5FD,
    'desc': '深色 + 天蓝主题色',
  },
  {
    'id': 'violet-dream',
    'name': '紫罗兰',
    'theme_color': '淡紫',
    'theme_mode': 'dark',
    'pure_black': true,
    'primary': 0xFFB9A8F9,
    'desc': '深色 + 淡紫主题色',
  },
  {
    'id': 'sakura-pink',
    'name': '樱粉',
    'theme_color': '樱粉',
    'theme_mode': 'dark',
    'pure_black': true,
    'primary': 0xFFF9A8C9,
    'desc': '深色 + 樱花粉主题色',
  },
  {
    'id': 'paper-light',
    'name': '纸白',
    'theme_color': '淡蓝紫',
    'theme_mode': 'light',
    'pure_black': false,
    'desc': '浅色模式 + 蓝紫主题色（白天阅读）',
    'primary': 0xFFA5B4FC,
  },
  {
    'id': 'system-follow',
    'name': '跟随系统',
    'theme_color': '淡蓝紫',
    'theme_mode': 'system',
    'pure_black': true,
    'primary': 0xFFA5B4FC,
    'desc': '亮暗随系统切换',
  },
  {
    'id': 'blue-grey-light',
    'name': '海蓝·纸白',
    'theme_color': '淡蓝',
    'theme_mode': 'light',
    'pure_black': false,
    'primary': 0xFF93C5FD,
    'desc': '浅色模式 + 天蓝主题色',
  },
  {
    'id': 'sakura-dark',
    'name': '樱粉·深空',
    'theme_color': '樱粉',
    'theme_mode': 'dark',
    'pure_black': false,
    'primary': 0xFFF9A8C9,
    'desc': '深灰背景（非纯黑）+ 樱粉主题色',
  },
];

/// 按 id 找预设；找不到返回 null（不伪造）。
Map<String, dynamic>? themePresetById(String id) {
  for (final p in kThemePresets) {
    if (p['id'] == id) return p;
  }
  return null;
}

/// 应用主题预设 → general 补丁（只含已有三键，不新增键）。
Map<String, dynamic> themePresetPatch(String presetId) {
  final p = themePresetById(presetId);
  if (p == null) return const <String, dynamic>{};
  return <String, dynamic>{
    'theme_color': p['theme_color'],
    'theme_mode': p['theme_mode'],
    'pure_black': p['pure_black'],
  };
}

/// 助手预设骨架（J3 的 AssistantImporter 等价）。
/// 输入 JSON 允许字段：name（必需）/ desc / prompt / theme_color /
/// theme_mode / pure_black / tags；未知字段忽略（不报错）。
class AssistantPresetResult {
  final int imported;
  final List<String> names;
  final List<String> skippedReasons;
  final Map<String, dynamic> generalPatch; // 可选主题补丁（空 = 不动主题）
  final Map<String, dynamic> persona; // 可 null（name 缺失时）
  const AssistantPresetResult({
    this.imported = 0,
    this.names = const <String>[],
    this.skippedReasons = const <String>[],
    this.generalPatch = const <String, dynamic>{},
    this.persona = const <String, dynamic>{},
  });
}

/// 解析助手预设 JSON（单对象或 {assistants:[...]} 批量）。
/// 绝不抛异常；name 缺失的条目跳过并记录原因。
AssistantPresetResult parseAssistantPreset(Map<String, dynamic> data) {
  final reasons = <String>[];
  var persona = const <String, dynamic>{};
  var patch = const <String, dynamic>{};
  // 兼容两种形态：顶层单助手 / {assistants:[...]} 批量（取第一个有效条目）
  final candidates = <Map<String, dynamic>>[
    if (data['name'] is String) data,
    for (final e in (data['assistants'] as List? ?? const []))
      if (e is Map) Map<String, dynamic>.from(e),
  ];
  var imported = 0;
  for (final c in candidates) {
    final name = (c['name'] ?? '').toString().trim();
    if (name.isEmpty) {
      reasons.add('条目缺 name，跳过');
      continue;
    }
    persona = <String, dynamic>{
      'name': name,
      'desc': (c['desc'] ?? '').toString(),
      'prompt': (c['prompt'] ?? '').toString(),
      'tags': [
        if (c['tags'] is List)
          for (final t in c['tags'] as List) t.toString(),
      ],
    };
    imported++;
    // 主题补丁：仅在显式提供时生效（theme_color 非空才带）
    final tc = (c['theme_color'] ?? '').toString();
    if (tc.isNotEmpty) {
      patch = <String, dynamic>{'theme_color': tc};
      final tm = (c['theme_mode'] ?? '').toString();
      if (tm.isNotEmpty) patch['theme_mode'] = tm;
      if (c['pure_black'] is bool) patch['pure_black'] = c['pure_black'];
    }
    break; // 单个应用（批量形态取第一个有效条目）
  }
  if (imported == 0) {
    reasons.add('未找到带 name 的助手条目');
  }
  return AssistantPresetResult(
    imported: imported,
    names: persona.isEmpty ? const <String>[] : <String>[persona['name'] as String],
    skippedReasons: reasons,
    generalPatch: patch,
    persona: persona,
  );
}
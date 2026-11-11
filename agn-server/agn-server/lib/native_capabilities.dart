// v1.4.29 后端原生能力矩阵（子任务 3 独占）。
//
// 总原则（契约 §四 / G7）：本版只交付「Rust 可离线验证的纯计算原语」与
// 「Kotlin 平台通道探测/跳转骨架」。系统级真执行（无障碍真点击、
// MediaProjection 真截屏、proot 真跑、本地 GGUF 真推理、Shizuku 真执行等）
// 一律需真机 + 用户授权，本版绝不冒充已完成。
//
// 因此：状态只允许 primitiveReady / skeleton / needsPermission / needsDevice；
// 没有 done / implemented / ✅；18 项 needsDevice 全为 true；
// implemented_on_device 恒为 0。
//
// 本文件为纯 Dart，能力数据全部内联，不 import 项目内其它 lib，
// 避免与主 agent / 其它子任务并行改动产生冲突。
//
// JSON 键约定：toJson() 使用类字段名（camelCase，与项目既有 toJson 一致，
// 见 tool_runtime.dart）；capabilitySummary()/validateProbeResult() 的结果键
// 使用契约明文规定的 snake_case（total/by_status/by_group/...）。

/// 能力状态。仅四种诚实状态，不含任何「已完成/已实现」取值。
enum NativeCapabilityStatus {
  primitiveReady,
  skeleton,
  needsPermission,
  needsDevice,
}

/// 状态 → 契约字符串。
String _statusToString(NativeCapabilityStatus s) {
  switch (s) {
    case NativeCapabilityStatus.primitiveReady:
      return 'primitive_ready';
    case NativeCapabilityStatus.skeleton:
      return 'skeleton';
    case NativeCapabilityStatus.needsPermission:
      return 'needs_permission';
    case NativeCapabilityStatus.needsDevice:
      return 'needs_device';
  }
}

/// 四种合法状态字符串（供归一化/自检复用）。
const List<String> kNativeCapabilityStatusStrings = <String>[
  'primitive_ready',
  'skeleton',
  'needs_permission',
  'needs_device',
];

/// 诚实矩阵免责声明：capabilitySummary() 与 validateProbeResult() 均携带。
const String kHonestMatrixDisclaimer =
    '本版仅交付 Rust 可验证原语 + Kotlin 平台通道骨架；系统级真执行需真机 + 用户授权，未冒充完成';

/// 单条原生能力。
class NativeCapability {
  const NativeCapability({
    required this.id,
    required this.title,
    required this.group,
    required this.status,
    this.requiredPermissions = const <String>[],
    this.needsDevice = true,
    this.rustOps = const <String>[],
    this.channelMethods = const <String>[],
    this.notes = '',
  });

  final String id;
  final String title;

  /// 'P1' | 'B'。
  final String group;
  final NativeCapabilityStatus status;
  final List<String> requiredPermissions;

  /// 系统级能力最终都需真机授权；本版 18 项一律为 true。
  final bool needsDevice;

  /// primitiveReady 项必须给出 Rust 原语 op 依据。
  final List<String> rustOps;

  /// skeleton 项必须给出 Kotlin 平台通道方法依据。
  final List<String> channelMethods;
  final String notes;

  /// JSON 键 = 字段名；status 序列化为 primitive_ready/skeleton/... 字符串。
  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'group': group,
        'status': _statusToString(status),
        'requiredPermissions': requiredPermissions,
        'needsDevice': needsDevice,
        'rustOps': rustOps,
        'channelMethods': channelMethods,
        'notes': notes,
      };
}

/// 恰好 18 项，id 顺序严格按契约 §四：
/// P1（8）：proot_exec, a11y_automation, media_projection, local_inference,
///          media_generation_silent, browser_agent, visual_workflow,
///          storage_migration
/// B（10）：shizuku_adb, overlay_window, tasker_intent, native_tool_family,
///          saf_filesystem, foreground_service, js_runtime, pty_multi_session,
///          widget_assistant, mcp_stdio
///
/// 构造器默认 needsDevice = true，故 18 项全部需真机授权（契约 §四）。
const List<NativeCapability> kNativeCapabilities = <NativeCapability>[
  // ---------- P1 组（8）----------
  NativeCapability(
    id: 'proot_exec',
    title: 'proot 命令容器真执行',
    group: 'P1',
    status: NativeCapabilityStatus.primitiveReady,
    requiredPermissions: <String>['读写外部存储', 'rootfs 镜像'],
    rustOps: <String>['proot.cmd.check'],
    notes: '仅交付静态白名单/危险参数校验原语（would_execute 恒 false），'
        '真跑 proot 需 rootfs 与真机授权。',
  ),
  NativeCapability(
    id: 'a11y_automation',
    title: '无障碍节点树自动化',
    group: 'P1',
    status: NativeCapabilityStatus.primitiveReady,
    requiredPermissions: <String>['BIND_ACCESSIBILITY_SERVICE', '无障碍服务开关'],
    rustOps: <String>['a11y.tree.flatten', 'a11y.tree.find'],
    notes: '仅交付节点树扁平化/查找纯计算原语；真实点击需无障碍服务被用户授权且真机运行。',
  ),
  NativeCapability(
    id: 'media_projection',
    title: 'MediaProjection 截屏',
    group: 'P1',
    status: NativeCapabilityStatus.primitiveReady,
    requiredPermissions: <String>['MediaProjection 用户授权', '前台服务'],
    rustOps: <String>['screen.frame.rle', 'screen.frame.diff'],
    notes: '仅交付帧 RLE 编码/帧差纯计算原语；真实截屏需 MediaProjection 授权与真机。',
  ),
  NativeCapability(
    id: 'local_inference',
    title: '本地 GGUF 推理',
    group: 'P1',
    status: NativeCapabilityStatus.primitiveReady,
    requiredPermissions: <String>['模型文件读取'],
    rustOps: <String>['gguf.header.parse'],
    notes: '仅交付 GGUF 文件头解析原语；端侧推理引擎本版未实现，需真机算力验证。',
  ),
  NativeCapability(
    id: 'media_generation_silent',
    title: '静默媒体生成',
    group: 'P1',
    status: NativeCapabilityStatus.needsDevice,
    requiredPermissions: <String>['待真机确认'],
    notes: '契约 G3 完全静音，音频/语音永久排除；本项仅占位，'
        '需真机确认边界，未交付任何原语或通道。',
  ),
  NativeCapability(
    id: 'browser_agent',
    title: '浏览器自动化代理',
    group: 'P1',
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['无障碍服务', '网络访问'],
    channelMethods: <String>[
      'probeAll',
      'openAccessibilitySettings',
      'openUsageAccessSettings',
    ],
    notes: '平台通道仅接线能力探测与设置跳转骨架；真实网页操作需真机与用户授权。',
  ),
  NativeCapability(
    id: 'visual_workflow',
    title: '可视化工作流 DAG',
    group: 'P1',
    status: NativeCapabilityStatus.primitiveReady,
    rustOps: <String>['workflow.dag.topo', 'workflow.dag.validate'],
    notes: '仅交付 DAG 拓扑排序/校验纯计算原语；真执行调度需真机联调。',
  ),
  NativeCapability(
    id: 'storage_migration',
    title: '存储增量迁移',
    group: 'P1',
    status: NativeCapabilityStatus.primitiveReady,
    requiredPermissions: <String>['读写外部存储'],
    rustOps: <String>['store.patch.merge'],
    notes: '仅交付 patch 深合并纯计算原语；真实数据迁移落盘需真机执行，本版不触碰 data/。',
  ),

  // ---------- B 类组（10）----------
  NativeCapability(
    id: 'shizuku_adb',
    title: 'Shizuku / ADB 执行',
    group: 'B',
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['Shizuku 授权', '开发者选项'],
    channelMethods: <String>[
      'probeAll',
      'openDeveloperOptions',
      'deviceInfo',
    ],
    notes: '仅接线 Shizuku 探测与开发者选项跳转骨架；真 ADB 执行需真机 + 用户授权。',
  ),
  NativeCapability(
    id: 'overlay_window',
    title: '悬浮窗',
    group: 'B',
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['SYSTEM_ALERT_WINDOW'],
    channelMethods: <String>['openOverlaySettings', 'requestPermission'],
    notes: '仅接线 canDrawOverlays 探测与悬浮窗设置跳转；真实覆盖绘制需真机授权。',
  ),
  NativeCapability(
    id: 'tasker_intent',
    title: 'Tasker Intent 联动',
    group: 'B',
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['外部应用联动'],
    channelMethods: <String>['probeAll', 'deviceInfo'],
    notes: '仅接线设备信息与能力探测骨架；与 Tasker 的真实联动需真机安装与授权。',
  ),
  NativeCapability(
    id: 'native_tool_family',
    title: '原生工具族',
    group: 'B',
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['按工具逐个确认'],
    channelMethods: <String>['probeAll', 'deviceInfo'],
    notes: '仅提供能力探测/设备信息通道骨架；工具族真实现需真机逐个验证。',
  ),
  NativeCapability(
    id: 'saf_filesystem',
    title: 'SAF 文件系统访问',
    group: 'B',
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['ACTION_OPEN_DOCUMENT_TREE 用户授权'],
    channelMethods: <String>['pickDocumentTree', 'requestPermission'],
    notes: '仅接线目录树选择跳转骨架；返回 URI 后真实读写需真机交互，未冒充完成。',
  ),
  NativeCapability(
    id: 'foreground_service',
    title: '前台服务保活',
    group: 'B',
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>[
      'FOREGROUND_SERVICE',
      '通知权限',
      '电池优化白名单',
    ],
    channelMethods: <String>[
      'openBatterySettings',
      'openNotificationAccessSettings',
    ],
    notes: '仅接线电池/通知设置跳转与探测骨架；契约 G4 不注册新 service 组件，真保活需真机确认。',
  ),
  NativeCapability(
    id: 'js_runtime',
    title: 'JS 运行时',
    group: 'B',
    status: NativeCapabilityStatus.needsDevice,
    requiredPermissions: <String>['待真机确认'],
    notes: '本版未交付 JS 引擎绑定，仅占位；需真机评估运行时，未标完成。',
  ),
  NativeCapability(
    id: 'pty_multi_session',
    title: 'PTY 多会话',
    group: 'B',
    status: NativeCapabilityStatus.primitiveReady,
    rustOps: <String>['pty.ansi.strip', 'pty.line.feed'],
    notes: '仅交付 ANSI 转义剥离/行拼接纯计算原语；多会话真 PTY 需真机终端环境。',
  ),
  NativeCapability(
    id: 'widget_assistant',
    title: '桌面小组件助手',
    group: 'B',
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['无障碍服务', '通知读取', '使用情况访问'],
    channelMethods: <String>[
      'openAccessibilitySettings',
      'openNotificationAccessSettings',
      'openUsageAccessSettings',
    ],
    notes: '仅接线相关设置跳转骨架；契约 G4 不注册新组件，真小组件需真机确认。',
  ),
  NativeCapability(
    id: 'mcp_stdio',
    title: 'MCP stdio 进程通道',
    group: 'B',
    status: NativeCapabilityStatus.primitiveReady,
    requiredPermissions: <String>['进程启动权限'],
    rustOps: <String>['proot.cmd.check'],
    notes: '复用 proot.cmd.check 静态校验原语；拉起本地 stdio 子进程需真机授权，本版不真执行。',
  ),
];

/// 按 id 精确查找；未命中返回 null。
NativeCapability? findCapability(String id) {
  for (final c in kNativeCapabilities) {
    if (c.id == id) return c;
  }
  return null;
}

/// 按分组（'P1' / 'B'）筛选；未知分组返回空列表。
List<NativeCapability> capabilitiesByGroup(String group) =>
    kNativeCapabilities.where((c) => c.group == group).toList();

/// 能力矩阵汇总：total / by_status / by_group / implemented_on_device / disclaimer。
/// implemented_on_device 恒为 0（契约 §四 / G7）。
Map<String, dynamic> capabilitySummary() {
  final byStatus = <String, int>{};
  final byGroup = <String, int>{};
  for (final c in kNativeCapabilities) {
    final s = _statusToString(c.status);
    byStatus[s] = (byStatus[s] ?? 0) + 1;
    byGroup[c.group] = (byGroup[c.group] ?? 0) + 1;
  }
  // 保证四种状态都有键（needs_permission 为 0 时也显式存在）。
  for (final s in kNativeCapabilityStatusStrings) {
    byStatus.putIfAbsent(s, () => 0);
  }
  return <String, dynamic>{
    'total': kNativeCapabilities.length,
    'by_status': byStatus,
    'by_group': byGroup,
    'implemented_on_device': 0,
    'disclaimer': kHonestMatrixDisclaimer,
  };
}

/// 去重汇总全部 Rust op（首次出现顺序），必须与 Rust OPS 一致。
List<String> allRustOps() {
  final seen = <String>{};
  final ops = <String>[];
  for (final c in kNativeCapabilities) {
    for (final op in c.rustOps) {
      if (seen.add(op)) ops.add(op);
    }
  }
  return ops;
}

/// 去重汇总全部 Kotlin 平台通道方法名（首次出现顺序）。
List<String> allChannelMethods() {
  final seen = <String>{};
  final methods = <String>[];
  for (final c in kNativeCapabilities) {
    for (final m in c.channelMethods) {
      if (seen.add(m)) methods.add(m);
    }
  }
  return methods;
}

/// 诚实矩阵自检：
/// - 状态全在 4 种诚实取值内（无 done/implemented/完成态）；
/// - 每项 needsDevice == true；
/// - primitiveReady 必有 rustOps 依据、skeleton 必有 channelMethods 依据；
/// - implemented_on_device == 0。
bool isHonestMatrix() {
  const allowed = <NativeCapabilityStatus>{
    NativeCapabilityStatus.primitiveReady,
    NativeCapabilityStatus.skeleton,
    NativeCapabilityStatus.needsPermission,
    NativeCapabilityStatus.needsDevice,
  };
  for (final c in kNativeCapabilities) {
    if (!allowed.contains(c.status)) return false;
    if (!c.needsDevice) return false;
    if (c.status == NativeCapabilityStatus.primitiveReady && c.rustOps.isEmpty) {
      return false;
    }
    if (c.status == NativeCapabilityStatus.skeleton && c.channelMethods.isEmpty) {
      return false;
    }
  }
  return capabilitySummary()['implemented_on_device'] == 0;
}

/// 把 Kotlin 探测结果归一化为诚实、安全的结构。
///
/// 硬规则（契约 §四 / §五 / G7）：
/// - 任何缺失/非法字段一律补 needs_device，绝不补 available:true；
/// - available 恒为 false（本版不认定任何系统级能力已可用，Kotlin 侧本就不应回传 true）；
/// - 出现 available:true（视为伪造）或 state 非法 → 该项强制降级 needs_device；
/// - 全链路 try/catch / 任意输入不抛异常。
///
/// 入参可为裸 List、或 {'probes': List} 包装；其余一律按「无有效数据」降级。
/// 返回：{'ok','probes','count','all_need_device','disclaimer'}。
Map<String, dynamic> validateProbeResult(dynamic raw) {
  final list = _asProbeList(raw);
  final probes = <Map<String, dynamic>>[];
  if (list != null) {
    for (final item in list) {
      probes.add(_normalizeProbe(item));
    }
  }
  return <String, dynamic>{
    'ok': list != null && list.isNotEmpty,
    'probes': probes,
    'count': probes.length,
    'all_need_device': probes.every((p) => p['state'] == 'needs_device'),
    'disclaimer': kHonestMatrixDisclaimer,
  };
}

/// 兼容裸 List 与 {'probes': [...]} 两种入参形状。
List<dynamic>? _asProbeList(dynamic raw) {
  if (raw is List) return raw;
  if (raw is Map && raw['probes'] is List) return raw['probes'] as List<dynamic>;
  return null;
}

/// 单条探测归一化：{id, available, state, detail}。
Map<String, dynamic> _normalizeProbe(dynamic item) {
  const fallbackDetail = '探测数据缺失或非法，按 needs_device 处理（本版不冒充可用）';
  const allowedStates = <String>{
    'granted',
    'denied',
    'needs_permission',
    'needs_device',
    'unsupported',
  };

  if (item is! Map) {
    return <String, dynamic>{
      'id': '',
      'available': false,
      'state': 'needs_device',
      'detail': fallbackDetail,
    };
  }

  final id = item['id'] is String ? item['id'] as String : '';
  final rawDetail = item['detail'];
  final detail = (rawDetail is String && rawDetail.isNotEmpty)
      ? rawDetail
      : fallbackDetail;

  final rawState = item['state'];
  // 任何 available:true 都视为伪造/不可信（契约 §五 Kotlin 不应回传 true）。
  final forgedAvailable = item['available'] == true;

  // 默认降级 needs_device；仅当未伪造且 state 合法时才保留设备侧观测值。
  String state = 'needs_device';
  if (!forgedAvailable &&
      rawState is String &&
      allowedStates.contains(rawState)) {
    state = rawState;
  }

  return <String, dynamic>{
    'id': id,
    'available': false, // 绝不补 available:true
    'state': state,
    'detail': detail,
  };
}

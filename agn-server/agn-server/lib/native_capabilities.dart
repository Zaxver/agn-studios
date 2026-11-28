// v1.4.29 后端原生能力矩阵；v1.4.33 P0-1 契约升级。
//
// 总原则（契约 §四 / G7，v1.4.33 延续）：状态只允许 primitiveReady /
// skeleton / needsPermission / needsDevice 四种诚实取值；没有 done /
// implemented / ✅；18 项 needsDevice 全为 true。系统级真执行（无障碍真点击、
// MediaProjection 真截屏、proot 真跑、本地 GGUF 真推理、Shizuku 真执行等）
// 一律需真机 + 用户授权，绝不冒充已完成。
//
// v1.4.33 P0-1 修正（Function-Phase-Task-Analysis.md / Latest-check.md §2）：
// 旧版把 implemented_on_device 写死为 0、isHonestMatrix() 断言 == 0，
// 与「Kotlin 5 个通道真实现 + Dart 路由 + Agent 工具链接线」的既成事实矛盾。
// 本版改为两层如实口径：
//   1) 静态代码接线：kCodeWiredCapabilities 列出纯代码已接线的能力（可离线
//      核验，不等于真机已验证）；
//   2) 真机执行证据：DeviceImplementationLedger 进程内存登记，只有收到带
//      合法 source 的真机/真执行证据才回填 implemented_on_device；默认 0。
// 静态 status / needsDevice 不因接线而改变，绝不把「代码已写」说成「真机完成」。
//
// 本文件为纯 Dart，能力数据全部内联。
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
    '本版交付 Rust 可验证原语 + Kotlin 平台通道真实现 + Dart/Agent 工具链接线；'
    '系统级真执行仍需真机与用户授权；implemented_on_device 仅在收到真机执行证据后回填，'
    '未登记时为 0，本矩阵未冒充完成';

/// v1.4.33 P0-1：纯代码层面已接线的能力（Kotlin 通道 + Dart 路由 + Agent 工具）。
/// 这是**代码事实**，可离线核验；绝不代表真机已授权 / 已验证 / 已执行。
const Set<String> kCodeWiredCapabilities = <String>{
  'a11y_automation',
  'media_projection',
  'overlay_window',
  'js_runtime',
  'browser_agent',
};

/// 各接线能力对应的真通道 / 工具方法（诊断用）。刻意不并入 channelMethods
/// 全集，避免污染 v1.4.29 契约里「Kotlin 探测 / 设置跳转方法」的语义。
const Map<String, List<String>> kCodeWiredMethods = <String, List<String>>{
  'a11y_automation': <String>[
    'agn/a11y.getFlatTree',
    'agn/a11y.gestureClick',
    'agn/a11y.clickByText',
    'agn/a11y.performScroll',
    'agn/a11y.globalAction',
    'agn/a11y.gestureSwipe',
  ],
  'media_projection': <String>[
    'agn/screen_capture.requestPermission',
    'agn/screen_capture.captureScreen',
  ],
  'overlay_window': <String>[
    'agn/overlay.show',
    'agn/overlay.update',
    'agn/overlay.dismiss',
  ],
  'js_runtime': <String>['agn/quickjs.evalOneShot'],
  'browser_agent': <String>[
    'browser_navigate',
    'browser_click',
    'browser_scroll',
    'browser_extract',
    'browser_evaluate',
    'browser_type',
    'browser_hover',
    'browser_drag',
    'browser_console',
    'browser_network',
    'browser_dialog',
    // v3 审计报告不完整#2（第六十六批）：补 8 工具。
    'browser_fill_form',
    'browser_select_option',
    'browser_file_upload',
    'browser_run_code',
    'browser_wait_for',
    'browser_resize',
    'browser_network_requests',
    'browser_tabs',
  ],
};

/// 允许的真机证据来源（防随手伪造：至少声明来自哪一侧）。
const Set<String> kDeviceEvidenceSources = <String>{
  'kotlin_channel',
  'device_execution',
  'manual_device_test',
  'autotest_handoff',
};

/// v1.4.33 P0-1：进程内存态真机执行证据登记。
///
/// 铁律：只登记「外部声明的证据」，服务端不校验真伪、不改静态矩阵 status /
/// needsDevice；evidence() 明确携带 server_verified:false。进程重启即清空，
/// 默认 implemented_on_device == 0，绝不默认冒充真机完成。
class DeviceImplementationLedger {
  final Map<String, Map<String, dynamic>> _items =
      <String, Map<String, dynamic>>{};

  bool record(String id, {required String source, String detail = ''}) {
    if (!kCodeWiredCapabilities.contains(id)) return false;
    final s = source.trim();
    if (!kDeviceEvidenceSources.contains(s)) return false;
    _items[id] = <String, dynamic>{
      'id': id,
      'source': s,
      'detail': detail.trim().isEmpty ? '真机/真执行证据已登记' : detail.trim(),
      'recorded_at_ms': DateTime.now().millisecondsSinceEpoch,
      'server_verified': false,
      'static_status_changed': false,
    };
    return true;
  }

  int get count => _items.length;

  bool has(String id) => _items.containsKey(id);

  bool revoke(String id) => _items.remove(id) != null;

  void clear() => _items.clear();

  List<Map<String, dynamic>> evidence() =>
      _items.values.map((e) => Map<String, dynamic>.from(e)).toList();
}

/// 全局单例：ApiV1429 登记 / capabilitySummary() 读取，同一 AOT isolate 共享。
final DeviceImplementationLedger deviceImplementationLedger =
    DeviceImplementationLedger();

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
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['BIND_ACCESSIBILITY_SERVICE', '无障碍服务开关'],
    rustOps: <String>['a11y.tree.flatten', 'a11y.tree.find'],
    channelMethods: <String>['getFlatTree'],
    notes: 'v1.4.33：Kotlin agn/a11y 通道真实现 + Dart 路由 + Agent 工具链接线'
        '（纯代码接线，可离线核验）；真实点击仍需无障碍服务被用户授权且真机运行，未冒充完成。',
  ),
  NativeCapability(
    id: 'media_projection',
    title: 'MediaProjection 截屏',
    group: 'P1',
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['MediaProjection 用户授权', '前台服务'],
    rustOps: <String>['screen.frame.rle', 'screen.frame.diff'],
    channelMethods: <String>['captureScreen'],
    notes: 'v1.4.33：Kotlin agn/screen_capture 通道 + screenshot 工具已接线；'
        '真实截屏仍需 MediaProjection 用户授权与真机，未冒充完成。',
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
    title: '语音/媒体生成（TTS/STT 移植中）',
    group: 'P1',
    status: NativeCapabilityStatus.needsDevice,
    requiredPermissions: <String>['权限清单归语音批确定'],
    notes: 'G3「完全静音」红线已按 2026-11-24 终局批示解除'
        '（v4 需求清单 12-A：语音能力全量移植、P0）；'
        '本条目如实标注移植中——实现归语音批，'
        '尚未交付任何语音原语或通道，未冒充完成。',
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
    notes: 'v1.4.33：WebView 页面动作经 /api/browser/* 校验 + browser_* Agent '
        '工具已接线；真实网页操作仍需活跃 WebView 页面与设备，未冒充完成。',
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
    notes: 'v1.4.33：Kotlin agn/overlay 通道 + overlay_* Agent 工具已接线（代码层）；'
        '真实覆盖绘制仍需 SYSTEM_ALERT_WINDOW 授权与真机，未冒充完成。',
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
    status: NativeCapabilityStatus.skeleton,
    requiredPermissions: <String>['QuickJS JNI 与 libquickjs.so 真机加载'],
    channelMethods: <String>['evalOneShot'],
    notes: 'v1.4.33：Kotlin QuickJsRuntime JNI + Dart js_eval 工具已接线（代码层）；'
        '.so 真加载与真执行仍需真机，未冒充完成。',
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

/// 能力矩阵汇总：total / by_status / by_group / implemented_on_device /
/// code_wired_count / code_wired_ids / device_evidence / disclaimer。
///
/// v1.4.33 P0-1：implemented_on_device 不再写死 0 —— 默认仍为 0（无任何
/// 真机证据），收到带合法 source 的真机 / 真执行证据后按
/// deviceImplementationLedger.count 如实回填；静态 status 与 needsDevice
/// 永不因接线或登记而改变（绝不冒充真机完成）。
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
    'implemented_on_device': deviceImplementationLedger.count,
    'code_wired_count': kCodeWiredCapabilities.length,
    'code_wired_ids': kCodeWiredCapabilities.toList()..sort(),
    'device_evidence': deviceImplementationLedger.evidence(),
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
/// - v1.4.33 P0-1：不再断言 implemented_on_device == 0（写死口径已过时），
///   改为校验证据计数自洽——计数必须等于已登记证据数、非负、且不超过
///   代码已接线能力数。真机证据可以如实回填，但绝不改变静态矩阵状态。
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
  final summary = capabilitySummary();
  final n = summary['implemented_on_device'];
  final evidence = summary['device_evidence'] as List;
  return n is int &&
      n >= 0 &&
      n == evidence.length &&
      n == deviceImplementationLedger.count &&
      n <= kCodeWiredCapabilities.length;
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

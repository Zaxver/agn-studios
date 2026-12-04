/// AGN main screen — 混合参考实现：
/// - 聊天气泡：（头像在上、16dp 圆角气泡、nerd line token 统计）
/// - 底部输入框：经典样式（14dp 描边输入盒 + 圆形 + / 发送按钮 + 设置栏）
/// - 顶栏：⚡AGN Studios（60% 亮度）+ 三条杠菜单（工作区/终端）+ API Key 按钮
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import '../models/agn_models.dart';
// v3 审计 §7.5（第七十三批）：授权卡纯函数层（决策映射 + 倒计时）。
import '../models/confirm_card.dart';
import '../services/agn_api.dart';
import '../services/agn_theme.dart';
import '../services/brand.dart';
import '../services/conversation_png.dart';
// v1.4.34 审计 M2（第四十四批）：生成中前台服务（通知 + 切后台保活）。
import '../services/foreground_service_channel.dart';
// v4 需求清单 12-A（第九十二批）：语音 ASR/TTS（系统引擎方案）。
import '../services/voice_service.dart';
// v5 审计 P1-4/P1-5：语音设置归一化（自动朗读 / 语言 / 语速 / 音调）。
import '../services/voice_settings.dart';
// v5 审计 P0-4：云语音 Provider（注册表 + 请求构造 + 响应解析）。
import '../services/voice_providers.dart'
    show
        OpenAiTtsRequest,
        QwenTtsRequest,
        MinimaxTtsRequest,
        detectSherpaModelDir;
// v1.4.33 P0-2/3/5：统一桥接分发（原生设备通道 / 浏览器 Agent / 既有 system）。
import '../services/bridge_dispatch.dart' show BridgeDispatcher;
import '../services/device_tool_router.dart' show DeviceToolExecutor;
import '../services/system_channel.dart';

import 'toolbox_screens.dart' show ToolboxScreen;
// v4 需求清单 12-D（第一百零七批）：通知 / 提醒（四类系统通知 + 深链）。
import '../services/notify_service.dart';
import '../services/message_queue.dart';
// v4 需求清单六章（第 102 批）：chat 模式三预设回答 chip 纯逻辑层。
import '../services/suggest_replies_ui.dart';
// v4 审计批（第 96 批）：会话元数据 UI（置顶/收藏/锁定/文件夹/归档 +
// 侧栏筛选/搜索/排序纯函数）。
import '../services/conv_meta_ui.dart';
import '../services/chat_mode_ui.dart';
// v4 审计批（第 106 批）：被杀恢复——中断判定 + 启动目的地 +
// 上次会话 id 本地记录（纯服务层）。
import '../services/resume_service.dart';
import '../services/a11y_keeper.dart';
// v4 需求清单 13-D（第一百零五批）：聊天背景自定义图片（纯函数层）。
import '../services/chat_bg.dart';
import 'settings_screen.dart';
import 'gateway_screen.dart';
import 'workspace_screen.dart';
import 'terminal_screen.dart';
import 'mcp_screen.dart';
import 'extras_screen.dart';
import 'advanced_screen.dart';
import 'native_capabilities_screen.dart';
import 'orchestration_screen.dart';
import 'message_favorites_screen.dart';
// v5 S-6：年度报告页（Operit annualreport 源码级移植，AGN 适配）。
import 'annual_report_screen.dart';
// v5 P1-28：Markdown 预览页（rikkahub mark.html 模板移植）。
import 'markdown_preview_screen.dart';
import '../services/render_config.dart' show RenderConfig;
import '../services/subagent_strip.dart';
import '../widgets/subagent_detail_sheet.dart';
import '../widgets/configurable_content_view.dart'
    show ConfigurableContentView;
import '../l10n/orchestration_strings.dart' show os;
import 'debug_screen.dart';
import 'tools_screens.dart';
import 'tool_tester_screen.dart';
import 'fullscreen_input.dart';
import '../widgets/top_toast.dart';
// v4 审计批（第 87 批）：effort-slider 视觉重做——四皮肤 + 全套动画 +
// Liquid Glass（从本文件迁出旧 _EffortPanel/_EnergySlider/_EnergySliderPainter）。
import '../widgets/effort_slider.dart' show EffortPanel;
import '../services/model_icon.dart';
import '../l10n/app_strings.dart';

/// Key 池整体状态色：有可用 Key = 绿（修复「有可用却显示全红」的判定 bug）；
/// 无可用但有冷却中 = 黄；全部无效 = 红；空池 = 无颜色（v1.2.1：此前用黄色
/// fallback，用户会被误导成"冷却中"）
Color keyPoolColor(List<ApiKeyInfo> keys, [Color? fallback]) {
  if (keys.isEmpty) return fallback ?? Colors.transparent;
  if (keys.any((k) => k.valid)) return StatusColors.green;
  if (keys.any((k) => k.cooling)) return StatusColors.yellow;
  return StatusColors.red;
}

class MainScreen extends StatefulWidget {
  final AgnApi api;
  final String? backendError;
  final VoidCallback? onRetryBackend;
  const MainScreen({
    super.key,
    required this.api,
    this.backendError,
    this.onRetryBackend,
  });

  @override
  State<MainScreen> createState() => _MainScreenState();
}

// v4 需求清单 12-D（第一百零七批）：通知前台抑制需要感知 App 前后台。
class _MainScreenState extends State<MainScreen> with WidgetsBindingObserver {
  List<Conversation> _conversations = [];
  /// v4 第 96 批：置顶会话 id 集（本地偏好 agn_shell_pinned_convs.json）。
  Set<String> _pinnedIds = {};
  /// v4 第 96 批：侧栏筛选档位 + 文件夹下拉 + 搜索框状态。
  String _drawerFilter = ConvMetaUi.filterAll;
  String _drawerFolder = '';
  final TextEditingController _drawerSearchCtrl = TextEditingController();
  String _drawerQuery = '';
  /// v5 P1-8：内容搜索命中会话 id 集（后端 /api/messages/search 防抖异步
  /// 拉取；标题∪内容混合过滤。null = 尚无结果/后端不可达 → 仅标题匹配）。
  Set<String>? _contentMatchedIds;
  /// v5 P1-8：内容搜索防抖计时器（400ms，参照 Operit ChatHistorySelector）。
  Timer? _contentSearchDebounce;
  /// v4 第 96 批：筛选状态本地持久化键（agn_shell_settings.json 独立
  /// 偏好文件 agn_shell_drawer_pref.json，模式对齐草稿/置顶文件）。
  static const _drawerPrefFileName = 'agn_shell_drawer_pref.json';
  String? _currentConvId;
  Conversation? _currentConv;
  String? _selectedModel;
  GenStatus? _genStatus;
  /// v1.2.1：本轮生成失败原因（null = 无错误）。在消息下方显示红色全宽提示框，
  /// 点 X 或下次发送时自动清除。
  String? _genError;
  // v1.4.19：生成中的内联提示（替代 toast——toast 会挡住消息生成框）。
  // 普通提示绿色、警告黄色，6s 自动消失。
  final List<Map<String, dynamic>> _inlineNotices = []; // {text, warn, at}
  /// v1.4.5：编辑重发时挂到新 user 消息的归档分支（done 后 _selectConv
  /// 拉到服务端生成的消息 id，再挂载并 persistMessage 落库）。
  /// 重发/重新生成的归档不再走延迟挂载——立即挂到锚点并落库（此前 done
  /// 前生成失败时归档分支整体丢失，表现为"重发后没有 ‹ › 切换器"）。
  List<ChatMessage>? _pendingEditBranch;
  /// 分支查看索引（锚点消息 id → 当前显示第几个视图，0 = 主分支）
  final Map<String, int> _altViewIdx = {};
  /// v1.4.0：当前处于分支视图的锚点消息 id（null = 主分支视图）
  String? _branchAnchorId;
  String _pendingText = '';
  String _pendingThinking = '';
  // v1.4.8：思考时长前端计时（思考块一结束立即显示，不等整条回复完成）
  DateTime? _thinkingStartAt;
  int? _pendingThinkingMs;
  /// v1.2.2：生成中的工具调用（专属圆角卡片渲染，done 后由消息自身携带）
  final List<ToolCall> _pendingTools = [];
  // v4 审计批（第 97 批）：子代理运行记录（当前生成期间的 delegate_agent /
  // delegate_parallel 工具调用）。tool_call → running 卡片，tool_result →
  // done ✓ / failed ✗。数据源为 WS 事件流（后端 listSubAgents 只是静态
  // 注册表，运行时状态对前端唯一可见的真实链路就是工具事件）。
  final List<SubAgentRun> _subAgentRuns = [];
  /// 侧栏子会话挂载归属：哪个主会话 id 下挂当前记录（生成发起时记）。
  /// 后端 /api/agents 无 parent/conversation 关联字段（静态注册表），
  /// 子代理运行只能挂在「发起它的主会话」下（规格的 fallback 路径）。
  String? _subAgentRunsConvId;
  /// 已缓存的 /api/agents 注册表（详情页角色/工具列表用；生成开始时拉）。
  List<Map<String, dynamic>> _agentSpecs = [];

  /// v5 审计 P2-2：条区保留窗口截止时间（done/error 收尾后 +4s）。
  /// 非空 = 条区在保留窗口内（生成结束后短暂可见，用户看清子代理
  /// 成败再淡出）。新一轮生成开始即清空。
  DateTime? _subAgentStripHoldUntil;
  Timer? _subAgentStripHoldTimer;

  /// v4 审计批（第 97 批）：生成中判定（与内联提示条同口径——
  /// _genStatus 非 error/idle 即视为生成中，含 connecting/searching）。
  bool get _generatingOrStreaming {
    final s = _genStatus;
    return _sending ||
        (s != null && s.state != 'error' && s.state != 'idle');
  }
  // v1.4.12：有序流式内容块（thinking/text/tool 按时间序）——多个思考块、
  // 工具卡各自独立成块按序渲染，不再互相覆盖、正文不再错位跑上
  final List<Map<String, dynamic>> _streamParts = [];
  bool _backendOnline = false;
  // v1.4.34 审计 L6（第四十批）：离线消息队列——发送失败/后端离线时入队，
  // 后端就绪（_onBackendReady）时 FIFO 保序重发（drain）。
  final MessageQueueService _outbox = MessageQueueService();
  /// v1.4.30 §4.2-21：渲染配置（GET /api/render/config）真正作用到消息正文。
  /// 后端未就绪 / 请求失败时保持默认 RenderConfig()，绝不阻塞首帧（G4）。
  RenderConfig _renderConfig = const RenderConfig();
  bool _renderConfigLoaded = false;
  bool _sending = false;
  // v4 需求清单六章（第 102 批）：chat 模式三预设回答 chip。
  // 数据源 = 后端回合结束后经 WS 下发的 suggest_replies 事件；点击只
  // **填入输入框不直接发送**（用户可再编辑，见 suggest_replies_ui 注释）。
  List<String> _suggestChips = const [];
  /// chip 归属会话（切会话即清，防跨会话残留）。
  String? _suggestChipsConvId;
  // v1.4.11：当前流式回复所属会话（发送时记录）——生成中切到别的会话时，
  // 旧会话的流式内容/完成事件按会话隔离，不再串到当前界面
  String? _streamConvId;
  dynamic _ws;
  StreamSubscription? _wsSub;
  bool _wsConnected = false;
  /// v5 P1-24：心跳探活——最近一次收到服务端 pong 的时间（watchdog 判定）。
  /// 连接建立时置 now；心跳回调无条件 ping；连续两个周期无 pong → 重连。
  DateTime? _lastPongAt;
  /// v1.4.33 P0-2/3/5：统一桥接分发（设备通道优先 / 浏览器页 / 既有 su 回退）。
  final BridgeDispatcher _bridgeDispatcher = BridgeDispatcher();
  // v3 审计报告不完整#3（第七十批）：QuickJS tools 沙箱工作区根。
  // js_eval sandbox:'tools' 时 Kotlin 侧防穿越以此为根；每次桥接分发
  // 前刷新（bind_path 变更即时生效）。config.workspace.bind_path 存在
  // 优先，否则后端 dataDir/workspace（与 llm.dart workspaceDir 同口径）。
  void _refreshQuickjsWorkspace() {
    try {
      final ws = Map<String, dynamic>.from(
          (widget.api.configSnapshot['workspace'] ?? const {}) as Map);
      final bind = (ws['bind_path'] ?? '') as String;
      DeviceToolExecutor.quickjsWorkspaceDir = bind.isNotEmpty
          ? bind
          : '${widget.api.dataDirPath ?? ''}/workspace';
    } catch (_) {
      // 配置读取失败：保持上次值（Kotlin 侧还有 filesDir/workspace 兜底）。
    }
  }
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _drawerKey = GlobalKey<ScaffoldState>();
  // v1.4.34 审计 M1：系统分享文本订阅（dispose 时取消）。
  void Function()? _shareTextSub;
// v1.4.34 审计 I1：外部触发订阅（收 dispose 时同步退订）。
  void Function()? _extTriggerSub;
  // v1.4.34 审计 H2：小组件深链订阅（同上）。
  void Function()? _openConvSub;
  // v4 审计 P0（第九十批）：防起火装置——内存熔断杀任务事件订阅（同上）。
  void Function()? _fireguardKillSub;
  // === v4 目标系统（第 94 批）：会话级 goal（active/done/cleared） ===
  /// null / {status:'none'} = 无目标，卡片不占位；done 态 2 秒后自动清除。
  Map<String, dynamic>? _goalState;
  /// done 态 2 秒自动清除的 Timer（dispose 取消，防 defunct element setState）。
  Timer? _goalDoneTimer;

  // === v1.4.0：工作区 / 终端状态（工具调用可用性联动） ===
  String? _workspaceName; // 绑定的工作区名（null = 未绑定）
  bool _terminalReady = false; // 终端是否已配置
  // v1.4.12：Termux 安装状态缓存（发送时降级判定用；启动时探测）
  bool _termuxInstalled = false;
  // === v1.4.0：环境快照（提示词变量） ===
  String? _deviceInfo;
  String? _batteryLevel;
  String? _systemVersion;

  /// 拉取设备环境信息（原生通道；失败静默）
  Future<void> _loadEnvInfo() async {
    final di = await SystemChannel.bridge('device_info', {});
    if (di['success'] == true) _deviceInfo = di['output'];
    final bt = await SystemChannel.bridge('battery_status', {});
    if (bt['success'] == true) _batteryLevel = bt['output'];
    _systemVersion = Platform.operatingSystemVersion;
  }

  /// v1.4.0：原生桥接事件（后端 AI 工具调用 → MethodChannel 执行 → 回传）
  Future<void> _handleBridge(Map<String, dynamic> data) async {
    final callId = (data['call_id'] ?? '') as String;
    final tool = (data['tool'] ?? '') as String;
    final args = data['args'] is Map
        ? Map<String, dynamic>.from(data['args'] as Map)
        : <String, dynamic>{};
    // v1.4.2：工具执行确认门控（工具执行确认门控）——
    // 后端对写操作类工具先发起 tool_confirm，弹窗 允许/拒绝/本会话总是允许
    if (tool == 'tool_confirm') {
      final choice = await _showToolConfirmDialog(
          (args['tool'] ?? '') as String,
          args['args'] is Map ? Map<String, dynamic>.from(args['args'] as Map) : {});
      try {
        _ws?.sink?.add(jsonEncode({
          'type': 'bridge_result',
          'call_id': callId,
          'output': choice, // 'ok' = 本次允许 / 'always' = 本会话总是允许 / 'deny'
          'success': choice != 'deny',
        }));
      } catch (_) {}
      return;
    }
    // v1.4.33：按工具路由到 5 个原生 MethodChannel / 活跃 WebView；
    // 未知工具与既有设备工具失败回落仍逐字走 SystemChannel.bridge（别修坏）。
    // v3 第七十批：js_eval tools 沙箱工作区根刷新（bind_path 即时生效）。
    if (tool == 'js_eval') _refreshQuickjsWorkspace();
    final r = await _bridgeDispatcher.execute(tool, args);
    try {
      _ws?.sink?.add(jsonEncode({
        'type': 'bridge_result',
        'call_id': callId,
        'output': r['output'],
        'success': r['success'],
      }));
    } catch (_) {}
  }

  /// v1.4.2：工具执行确认弹窗（生成中浮层，60s 超时默认拒绝）
  Future<String> _showToolConfirmDialog(
      String tool, Map<String, dynamic> args) async {
    final argDesc = args.entries.take(4).map((e) {
      final v = e.value.toString();
      return '${e.key}: ${v.length > 60 ? '${v.substring(0, 60)}…' : v}';
    }).join('\n');
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Row(children: [
          Icon(Icons.touch_app_outlined, size: 18, color: Brand.primary),
          const SizedBox(width: 8),
          Text(tr('AI 请求执行工具'), style: TextStyle(fontSize: 15)),
        ]),
        content: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(trParams('工具：{p0}', {'p0': tool}),
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600)),
          if (argDesc.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppC.sheet2,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(argDesc,
                  style: TextStyle(fontSize: 11, color: AppC.fg2, height: 1.5)),
            ),
          ],
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'deny'),
              child: Text(tr('拒绝'), style: TextStyle(color: AppC.err))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'always'),
              child: Text(tr('本会话总是允许'),
                  style: TextStyle(color: AppC.fg2, fontSize: 12))),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Brand.primary),
              onPressed: () => Navigator.pop(ctx, 'ok'),
              child: Text(tr('允许'), style: TextStyle(color: Colors.black))),
        ],
      ),
    ).then((r) => r ?? 'deny').timeout(const Duration(seconds: 60),
        onTimeout: () => 'deny');
  }

  /// v3 审计 §7.5（第七十三批）：授权卡气泡答复回传——
  /// 点击 允许 / 本任务不再询问 / 拒绝 → POST /api/chat/confirm
  /// {convId, id, decision}；失败如实提示（后端按超时=拒绝兜底，不阻塞生成）。
  void _answerConfirmRequest(ConfirmCardState s, ConfirmChoice choice) {
    // 已决定的卡不再重复回传（按钮防抖）。
    if (s.settled) return;
    // 本地即时更新气泡状态（后端到达前先定格 UI）。
    setState(() {
      for (final p in _streamParts) {
        if (p['kind'] == 'confirm') {
          final cur = p['state'];
          if (cur is ConfirmCardState && cur.id == s.id) {
            p['state'] = cur.copyWith(choice: choice);
          }
        }
      }
    });
    unawaited(() async {
      try {
        await widget.api.httpPost('/api/chat/confirm', body: {
          'convId': s.convId,
          'id': s.id,
          'decision': confirmChoiceName(choice),
        });
      } catch (e) {
        // 回传失败如实提示（不伪造成功；后端 30s 超时按拒绝兜底）。
        if (mounted) {
          _snack(trParams('答复回传失败：{p0}', {'p0': '$e'}), warn: true);
        }
      }
    }());
  }
  /// v1.4.0：刷新工作区/终端绑定状态（设置变化后调用）
  Future<void> _refreshWorkspaceState() async {
    final cfg = widget.api.configSnapshot;
    final ws = ((cfg['workspace'] ?? const {}) as Map)['bound_name'];
    final term = (cfg['terminal'] ?? const {}) as Map;
    // 终端就绪 = 选了 Termux（已安装）或内置（rootfs 已下载）
    // v1.4.12：Termux 仅"已安装"不足以执行命令——还须在 Termux 中开启
    // allow-external-apps；未安装时降级为内置终端
    final builtin = term['builtin'] != false;
    final mode = term['mode'] ?? 'builtin';
    var ready = false;
    if (mode == 'termux') {
      _termuxInstalled = await SystemChannel.isAppInstalled('com.termux');
      ready = _termuxInstalled;
    } else {
      final rootfsDir = Directory(
          '${widget.api.dataDirPath}/workspace/rootfs/ubuntu');
      ready = builtin && rootfsDir.existsSync();
    }
    if (mounted) {
      setState(() {
        _workspaceName = ws is String && ws.isNotEmpty ? ws : null;
        _terminalReady = ready;
      });
    }
  }

  /// v1.4.8：恢复某对话自己的工作区绑定（无记录 → 清空绑定，工作区页会
  /// 提示新建）。每对话独立记忆——切换对话即切换工作区（验收反馈）。
  Future<void> _restoreConvWorkspace(String convId) async {
    final m = await ConvWorkspaceStore.load();
    final rec = m[convId];
    final name = rec?['name'] ?? '';
    final path = rec?['path'] ?? '';
    if (name == _workspaceName) return; // 与当前一致不重复写
    await widget.api.patchConfig({
      'workspace': {'bound_name': name, 'bind_path': path},
    });
    if (mounted) setState(() => _workspaceName = name.isEmpty ? null : name);
  }

  /// v1.4.8：把当前激活的工作区绑定记到当前对话（工作区页返回/切换时）
  Future<void> _rememberConvWorkspace() async {
    final convId = _currentConvId;
    if (convId == null) return;
    final ws = Map<String, dynamic>.from(
        (widget.api.configSnapshot['workspace'] ?? const {}) as Map);
    final name = (ws['bound_name'] ?? '') as String;
    await ConvWorkspaceStore.save(
        convId,
        name.isEmpty
            ? null
            : {
                'name': name,
                'path': (ws['bind_path'] ?? '') as String,
              });
  }

  // === 输入区附加状态 ===
  final List<_Attachment> _attachments = [];
  bool _attachmentPanelOpen = false;

  // === 角色卡 / 搜索 / 思考深度 / 待发送队列 ===
  Map<String, dynamic>? _activePersona; // 当前角色卡
  bool _searchEnabled = false; // 搜索开关
  // v1.4.34 审计 v3 #14（第六十五批）：快捷消息面板状态。
  bool _quickPanelOpen = false; // 聊天输入栏快捷消息面板开关
  bool _quickLoading = false; // 快捷消息表加载中（打开面板时拉取）
  String? _quickError; // 拉取失败如实展示（不冒充空列表）
  // v1.4.0：思考深度 6 档（off/low/medium/high/xhigh/max）
  String _effortLevel = 'medium';
  // v5 审计 P1-2/P1-22：闪电模式（父 agent 只编排、活派给子代理）——
  // 接线前为 EffortPanel 纯本地态，开关切换对生成零影响（假开关）。
  bool _lightningMode = false;
  final List<String> _pendingQueue = []; // 长按发送 → 待发送队列
  /// v1.4.2：点停止时已提示过（done(cancelled) 到达不再重复提示）
  bool _stopNotified = false;
  /// 正在编辑的队列条目原位置（点发送=放回原位；长按发送=插到第 1 位）
  int? _editingQueueIdx;
  bool _queuePaused = false; // 断网等原因主对话中断 → 队列暂停
  final _effortBtnKey = GlobalKey(); // 推理等级面板锚点
  // === v4 需求清单 12-A（第九十二批）：语音（长按说话 + 朗读） ===
  bool _listening = false; // ASR 识别中（输入栏显示「正在聆听…」）
  bool _asrSession = false; // 本次长按会话有效（松手后置 false）
  bool _ttsActive = false; // 正在朗读（SnackBar「正在朗读… 点击停止」）
  StreamSubscription<Map<String, dynamic>>? _voiceSub;

  // === 生成计时（真实统计：首 token 延迟 / 总时长 / tok/s） ===
  DateTime? _genStart;
  DateTime? _firstChunkAt;
  int _lastPromptTokens = 0;
  int _lastCompletionTokens = 0;
  int _lastTtftMs = 0;
  int _lastTotalMs = 0;
  double _lastTps = 0;
  // v1.4.13：统计信息按会话保存——新建/切换对话时随会话切换，不再串台
  final Map<String, _GenStats> _convStats = {};

  void _saveCurrentStats() {
    final id = _currentConvId;
    if (id == null || id.isEmpty) return;
    _convStats[id] = _GenStats(
      promptTokens: _lastPromptTokens,
      completionTokens: _lastCompletionTokens,
      ttftMs: _lastTtftMs,
      totalMs: _lastTotalMs,
      tps: _lastTps,
    );
  }

  void _applyStatsFor(String? id) {
    final s = (id == null || id.isEmpty) ? null : _convStats[id];
    _lastPromptTokens = s?.promptTokens ?? 0;
    _lastCompletionTokens = s?.completionTokens ?? 0;
    _lastTtftMs = s?.ttftMs ?? 0;
    _lastTotalMs = s?.totalMs ?? 0;
    _lastTps = s?.tps ?? 0;
  }

  /// 用量提醒阈值（设置页「Token统计 → 用量提醒阈值」）：本次启动已提醒过
  bool _usageWarnShown = false;

  // === 多选模式 ===
  bool _multiSelect = false;
  final Set<String> _selectedMsgIds = <String>{};

  // === 最近图片（真实系统相册） ===
  List<AssetEntity> _recentImages = const [];
  bool _recentImagesLoading = false;
  bool _recentImagesTried = false;

  /// 上下文占用比例（真实：取最近一次请求的 prompt tokens / 配置上限）
  double get _contextRatio {
    final cfg = (widget.api.configSnapshot['agent'] ?? const {})
        as Map<String, dynamic>;
    final max = ((cfg['max_context_length'] ?? 65536) as num).toDouble();
    if (_lastPromptTokens > 0) {
      return (_lastPromptTokens / max).clamp(0.0, 1.0);
    }
    // 尚无真实 usage：按当前会话字符数粗估（1 token ≈ 2 字符）
    final chars = (_currentConv?.messages ?? const [])
        .fold<int>(0, (s, m) => s + m.content.length);
    return ((chars / 2 + 800) / max).clamp(0.0, 1.0);
  }

  // === 外观配置（设置页「主题和外观」真实生效，读实时 configSnapshot） ===
  Map<String, dynamic> get _generalCfg =>
      (widget.api.configSnapshot['general'] ?? <String, dynamic>{}) as Map<String, dynamic>;

  /// 聊天气泡样式：圆角 / 直角 / 气泡尾巴
  String get _bubbleStyle => _generalCfg['bubble_style'] as String? ?? '圆角';
  /// v5 P2-21：用户气泡颜色参数化（general.bubble_color，#RRGGBB / #AARRGGBB；
  /// 缺省 / 非法 → Brand.primary 原色零变化）。
  Color get _userBubbleColor {
    final raw = (_generalCfg['bubble_color'] ?? '').toString().trim();
    if (raw.isEmpty) return Brand.primary;
    var hex = raw.startsWith('#') ? raw.substring(1) : raw;
    if (hex.length == 6) hex = 'FF$hex'; // #RRGGBB → 不透明
    if (hex.length != 8) return Brand.primary;
    final v = int.tryParse(hex, radix: 16);
    return v == null ? Brand.primary : Color(v);
  }

  /// 是否显示消息时间戳
  bool get _showTimestamp => _generalCfg['show_timestamp'] as bool? ?? true;

  /// 消息发送动画开关
  bool get _msgAnimation => _generalCfg['msg_animation'] as bool? ?? true;
  /// 回车发送（设置页「模型设置 → 行为」）：true=回车发送，false=回车换行
  bool get _enterToSend => _generalCfg['enter_to_send'] as bool? ?? true;

  // === v4 第 101 批：chat 模式（v4 需求清单第六章 + 13-H#10） ===
  /// 当前会话渲染模式策略。mode 由第 100 批数据层提供（Conversation.mode，
  /// 服务端 meta.mode 镜像）；字段缺失/未知值时防御回落 code → 现有渲染零变化。
  ChatBubbleStyle get _chatStyle =>
      chatModeBubbleStyle(_currentConv?.mode);

  /// chat 模式是否展示思考过程（设置键 chat_show_thinking，缺省 false）。
  /// 仅在 chat 模式下生效；code / dual 保持思考块原有显示行为。
  bool get _chatShowThinking =>
      readChatShowThinking(_generalCfg);

  /// v4 需求清单 13-D（第一百零五批）：当前聊天背景文件。
  /// null = 未设置 / 配置无效 / 文件已被删除 —— 调用方按「无背景」渲染，
  /// 与改动前零差异。
  File? get _chatBgFile => ChatBg.hasBackground(
      widget.api.dataDirPath, _generalCfg[ChatBg.pathKey])
      ? ChatBg.resolveFile(
          widget.api.dataDirPath, _generalCfg[ChatBg.pathKey])
      : null;

  /// 暗化蒙层强度（非法值回退默认 0.3）。
  double get _chatBgDim =>
      ChatBg.clampDim(_generalCfg[ChatBg.dimKey]);

  /// v4 需求清单 13-D（第一百零五批）：聊天背景层——背景图 + 之上黑色
  /// 半透明蒙层（保证气泡文字可读）。图片解码失败时 errorBuilder 给出透明
  /// 结果，聊天界面等于回到无背景态，不会黑屏也不会弹错。
  Widget _buildChatBgLayer() {
    final f = _chatBgFile;
    if (f == null) return const SizedBox.shrink();
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.file(
          f,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
        // 蒙层：ForegroundContainer 用 IgnorePointer 等价——纯装饰层，
        // 绝不能吞掉消息区的手势（滚动/长按/左滑引用）。
        IgnorePointer(
          child: Container(color: ChatBg.dimColor(_chatBgDim)),
        ),
      ],
    );
  }

  BorderRadius get _userBubbleRadius => switch (_bubbleStyle) {
        '直角' => BorderRadius.circular(4),
        '气泡尾巴' => const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(16),
            bottomRight: Radius.circular(4),
          ),
        _ => BorderRadius.circular(16),
      };
  /// v5 P2-15：chat 模式气泡圆角——按「聊天气泡样式」设置档位参数化：
  /// 直角档 4 / 尾巴与圆角档 16（与 _userBubbleRadius 同源，设置即时生效）。
  Radius get _chatBubbleRadius => switch (_bubbleStyle) {
        '直角' => const Radius.circular(4),
        _ => const Radius.circular(16),
      };
  /// v5 P2-15：chat 模式用户气泡近角（头像侧顶部角）——尾巴档收窄为 4，
  /// 其余档位与主圆角一致（原硬编码 14 → 档位化 16）。
  double get _chatUserNearRadius => _bubbleStyle == '气泡尾巴' ? 4 : 16;

  /// 消息时间戳（HH:mm；无时间不显示）
  String _msgTime(ChatMessage msg) {
    final t = msg.timestamp;
    if (t.isEmpty) return '';
    // ISO8601 → HH:mm
    final dt = DateTime.tryParse(t);
    if (dt == null) return t.length >= 16 ? t.substring(11, 16) : t;
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  // === 长按 + → 带内容新建会话 ===
  Future<void> _newChatCarryOver() async {
    if (_isNewSession) {
      _snack(tr('当前已是新会话，先发条消息吧'));
      return;
    }
    try {
      final conv = await widget.api.createConversation(tr('新对话'));
      final carry = _inputCtrl.text.trim();
      // 会话级统计基线：开启「新会话清零当前会话统计」时在此记基线
      widget.api.noteNewSession();
      setState(() {
        _conversations.insert(0, conv);
        _currentConvId = conv.id;
        _currentConv = conv;
        if (carry.isNotEmpty) _inputCtrl.text = carry;
      });
      _snack(tr('已新建会话，输入框与附件已带过去'));
      if (Navigator.canPop(context)) Navigator.pop(context); // 关抽屉
    } catch (e) {
      if (mounted) _snack(trParams('创建失败: {p0}', {'p0': e}));
    }
  }

  Timer? _reconnectTimer;
  /// v1.2.4：_initData 串行守卫（boot 通知/心跳/手动重试可能并发触发）
  bool _initRunning = false;
  /// v1.2.4：开局快速重连——心跳间隔可能长达数十秒，刚启动等不起
  Timer? _fastReconnectTimer;
  int _fastRetries = 0;
  // v3 审计报告 7.7（第七十五批）：A11yKeeper 无障碍自愈——常驻看守器
  //（2 秒 tick 查连接态 + 断连自动重绑）。开关由扩展页「保持通道」控制
  //（config.extras.a11y_keep），页面打开时读取并同步 keeper.enabled。
  void _startA11yKeeper() {
    widget.api.getConfig().then((cfg) {
      if (!mounted) return;
      final extras =
          Map<String, dynamic>.from((cfg['extras'] ?? <String, dynamic>{}) as Map);
      globalA11yKeeper.enabled = extras['a11y_keep'] == true;
      globalA11yKeeper.start();
    }).catchError((_) {});
  }
  void initState() {
    super.initState();
    // v4 需求清单 12-D（第一百零七批）：订阅前后台 + 通知设置快照。
    WidgetsBinding.instance.addObserver(this);
    AgentNotify.lifecycleState = WidgetsBinding.instance.lifecycleState;
    AgentNotify.updateSettings(widget.api.configSnapshot);
    widget.api.configRevision.addListener(_onConfigRevisionForNotify);
    _inputCtrl.addListener(() {
      setState(() {});
      // 输入草稿即时持久化（全屏输入页也写同一份；App 被杀后恢复）
      widget.api.saveDraft(_inputCtrl.text);
    });
    _initData();
    // v4 第 96 批：置顶集 + 侧栏筛选偏好恢复（本地文件，失败静默保持默认）。
    _loadPinnedAndPrefs();
    _drawerSearchCtrl.addListener(() {
      // 本地过滤，不打后端；setState 重建侧栏列表。
      if (_drawerQuery != _drawerSearchCtrl.text) {
        setState(() => _drawerQuery = _drawerSearchCtrl.text);
        // v5 P1-8：标题∪内容混合搜索——查询变更时重置命中集并安排防抖
        // 内容搜索（≥2 字符才值得打后端；空/单字符保持本地标题匹配）。
        _contentSearchDebounce?.cancel();
        _contentMatchedIds = null;
        final q = _drawerQuery.trim();
        if (q.length >= 2) {
          _contentSearchDebounce =
              Timer(const Duration(milliseconds: 400), () {
            _runContentSearch(q);
          });
        }
      }
    });
    // v3 审计报告 7.7（第七十五批）：A11yKeeper 常驻看守启动
    //（App 启动时检查一次 + 2 秒 tick 断连自愈）。
    _startA11yKeeper();
    // v1.4.30：加载渲染配置（失败保持默认，后端就绪后由 _onBackendReady 重试）
    _loadRenderConfig();
    // v1.4.0：环境快照 + 工作区/终端状态（工具调用可用性）
    _loadEnvInfo();
    _refreshWorkspaceState();
    // v1.2.2：内嵌后端是后台拉起的（不阻塞首帧）——就绪后自动重连，
    // 用户不必再手动点「重试」
    widget.api.backendReady.addListener(_onBackendReady);
    // v1.2.3：boot 完成可能早于本组件挂载——value 已是 true 时 listener
    // 永远不再触发（ValueNotifier 只在变化时通知），必须挂载后立即补查，
    // 否则用户看到"重连中"直到下一个心跳周期才自动连上
    if (widget.api.backendReady.value) _onBackendReady();
    // 内嵌/远程后端异步就绪：离线期间周期重试，连上后自动恢复在线态
    // 重试间隔取设置页「后端 → 心跳间隔」的真实配置
    // v1.2.4：必须用完整 _initData（含 WS 重建）。此前这里只 ping 并置
    // _backendOnline=true，而横幅要求 backendOnline && wsConnected 同时为
    // true —— HTTP 通了但 WS 没建时横幅永不消失，只能手动点「重试」。
    _reconnectTimer =
        Timer.periodic(Duration(seconds: widget.api.heartbeatSeconds), (_) async {
      if (!mounted) return;
      // v5 P1-24：心跳无条件 ping + pong watchdog——原实现在线即 return，
      // TCP 半开（对端已死/网络切换 NAT 超时）无人发现，横幅永远在线。
      // 现在每次心跳：① 在线也发 WS 应用层 ping（服务端 pong 响应器已有，
      //   前端从未发过）；② 连续两个周期无 pong → _wsDown 触发既有重连链。
      final now = DateTime.now();
      if (_wsConnected && _ws != null) {
        try {
          _ws.sink.add(jsonEncode({'type': 'ping'}));
        } catch (_) {/* 半开连接发送可能抛异常——走 watchdog 重连 */}
        final deadline =
            Duration(seconds: widget.api.heartbeatSeconds * 2 + 5);
        if (_lastPongAt != null &&
            now.difference(_lastPongAt!) > deadline) {
          // 两个完整周期无 pong：判定半开，立即断开走重连
          debugPrint('v5 P1-24: pong watchdog 触发（半开连接判定），重连');
          _wsDown();
          return;
        }
      }
      if (_backendOnline && _wsConnected) return;
      await _initData();
    });
    // v1.2.4：开局快速重连（前 30 秒每 2 秒一次）。内嵌后端在部分机型上
    // 启动慢于首帧，若 boot 通知与首帧 _initData 竞态错过，靠心跳要等几十秒，
    // 用户就会一直看到「重连中」——这里用短间隔兜底，连上即停。
    _fastReconnectTimer =
        Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted || ++_fastRetries > 15) {
        _fastReconnectTimer?.cancel();
        return;
      }
      if (_backendOnline && _wsConnected) {
        _fastReconnectTimer?.cancel();
        return;
      }
      await _initData();
    });
    // 上次未发送完的草稿（含全屏输入内容）恢复到输入框
    widget.api.loadDraft().then((t) {
      if (mounted && t.isNotEmpty && _inputCtrl.text.isEmpty) {
        _inputCtrl.text = t;
      }
    });
    // v1.4.34 审计 M1：系统分享接入——冷启动拉取 + 热启动订阅。
    // 分享文本预填输入框（不自动发送，用户确认后发出）。
    SystemChannel.getPendingShareText().then((t) {
      if (mounted && t != null && t.isNotEmpty && _inputCtrl.text.isEmpty) {
        _inputCtrl.text = t;
      }
    });
    _shareTextSub = SystemChannel.listenSharedText((t) {
      if (mounted && t.isNotEmpty) {
        _inputCtrl.text = t;
      }
    });
    // v1.4.34 审计 I1：外部触发订阅（Tasker/Intent/开机广播 → POST 后端收件箱）。
    _extTriggerSub = SystemChannel.listenExternalTrigger((event) {
      widget.api.httpPost('/api/triggers/external', body: {
        'source': event['source'] ?? 'external',
        'trigger_id': event['trigger_id'] ?? '',
        'title': event['title'] ?? '外部触发',
        'body': event['body'] ?? '外部 Intent 触发',
      }).catchError((_) => <String, dynamic>{'ok': false});
    });
    // v1.4.34 审计 H2：小组件深链订阅（点击会话行 → openConversation → 切会话）
    // + 冷启动深链拉取（一次性消费）。
    _openConvSub = SystemChannel.listenOpenConversation((convId) async {
      if (!mounted) return;
      await _selectConv(convId);
    });
    // v4 审计 P0（第九十批）：防起火装置——内存熔断杀任务事件订阅。
    // Kotlin MemoryFireguard 杀后台任务 → ① 当前会话插一条系统提示
    // 气泡（生成中插流式块、非生成中 SnackBar 兜底）；② POST 转发后端
    // /api/fireguard/report 落队列（工具循环注入「请调整策略」提示）。
    // 绝不杀会话、不重启 App、不动前台服务、不动 UI。
    _fireguardKillSub = SystemChannel.listenFireguardKill((taskId, reason) {
      if (!mounted) return;
      final msg = trParams('内存耗尽：已终止任务 {p0}，AI 将调整策略',
          {'p0': taskId});
      // 系统提示气泡：生成中插当前流（file_write 同款时序块先例）+ 内联
      // 提示条（_snack 自带 setState；非生成中走顶部 toast——两条路都是
      // 「气泡可见」，不弹错误对话框，绝不打断聊天）。
      if (_sending) {
        setState(() {
          _streamParts.add({'kind': 'text', 'text': '\n\n$msg\n\n'});
        });
      }
      _snack(msg, warn: true);
      // 转发后端（与 listenExternalTrigger → /api/triggers/external 同款
      // httpPost 先例；后端离线/失败静默——熔断路径绝不因此报错弹窗）。
      widget.api
          .httpPost('/api/fireguard/report',
              body: {'taskId': taskId, 'reason': reason})
          .catchError((_) => <String, dynamic>{});
    });
    SystemChannel.getPendingConversation().then((convId) {
      if (mounted && convId != null && convId.isNotEmpty) {
        _selectConv(convId);
      }
    });
  }

  void _onBackendReady() {
    // v1.2.4：条件是"两个都连上"而非"HTTP 在线"——只判 _backendOnline 时，
    // 心跳可能已先把 HTTP 置为在线，导致 WS 永远没人去建（横幅卡住）
    if (widget.api.backendReady.value && mounted && !(_backendOnline && _wsConnected)) {
      _initData();
    }
    // v1.4.30：后端就绪后补拉渲染配置（首次 initState 可能因后端未启动而失败）。
    if (!_renderConfigLoaded) _loadRenderConfig();
    // v5 P1-27：后端就绪后拉取插件消息菜单注册表（旧后端无端点时静默
    // 空集，基础菜单不受影响）。
    unawaited(_loadPluginMenuEntries());
    // v1.4.34 审计 L6：后端就绪 → 离线队列 FIFO 保序重发。
    _drainOutbox();
  }

  /// v1.4.34 审计 L6：离线队列重发——离线期间入队的消息按序补发。
  /// [canSend] 校验双通道（HTTP + WS）在线，避免半恢复状态重发失败；
  /// 发送走既有 [AgnApi.sendChatText]，失败保留队列待下次恢复。
  Future<void> _drainOutbox() async {
    if (_outbox.isEmpty || !_backendOnline) return;
    final sent = await _outbox.drain();
    if (sent > 0 && mounted) {
      setState(() => _genError = null); // 重发成功清错误横幅
    }
  }

  /// v4 第 96 批：置顶集 + 侧栏筛选偏好加载（本地文件）。
  Future<void> _loadPinnedAndPrefs() async {
    try {
      _pinnedIds = await PinnedConvs.load();
      final f = await _drawerPrefFile();
      if (f != null && f.existsSync()) {
        final j = jsonDecode(f.readAsStringSync());
        if (j is Map) {
          final filter = j['filter']?.toString() ?? '';
          if (filter == ConvMetaUi.filterAll ||
              filter == ConvMetaUi.filterFavorite ||
              filter == ConvMetaUi.filterArchived ||
              ConvMetaUi.isTagFilter(filter)) {
            _drawerFilter = filter;
          }
          _drawerFolder = j['folder']?.toString() ?? '';
        }
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  /// v4 第 96 批：侧栏筛选偏好持久化（尽力写入，失败静默）。
  Future<void> _persistDrawerPrefs() async {
    try {
      final f = await _drawerPrefFile();
      await f?.writeAsString(jsonEncode({
        'filter': _drawerFilter,
        'folder': _drawerFolder,
      }));
    } catch (_) {}
  }

  Future<File?> _drawerPrefFile() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/$_drawerPrefFileName');
    } catch (_) {
      return null;
    }
  }

  /// v4 第 96 批：长按菜单元数据动作——PATCH meta 后本地乐观更新
  ///（extras_screen _toggleMeta 同款模式：失败回滚）。
  Future<void> _patchConvMeta(Conversation c, Map<String, dynamic> patch) async {
    final idx = _conversations.indexOf(c);
    if (idx < 0) return;
    final before = _conversations[idx];
    setState(() {
      _conversations[idx] = c.copyWith(
        folder: patch.containsKey('folder') ? patch['folder']?.toString() : null,
        favorite: patch['favorite'] is bool ? patch['favorite'] as bool : null,
        locked: patch['locked'] is bool ? patch['locked'] as bool : null,
        // v4 第一百批：会话模式乐观更新（非法值透传 null，保留原值）。
        mode: normalizeConvMode(patch['mode']),
        // v5 P1-9：tags 乐观更新（List<String> 才动，否则保留原值）。
        tags: patch['tags'] is List
            ? (patch['tags'] as List)
                .map((e) => e.toString().trim())
                .where((s) => s.isNotEmpty)
                .toList()
            : null,
      );
    });
    try {
      await widget.api.updateConversationMeta(c.id, patch);
    } catch (e) {
      if (!mounted) return;
      setState(() => _conversations[idx] = before);
      _snack(trParams('操作失败: {p0}', {'p0': e}));
    }
  }

  /// v4 第 96 批：置顶切换（本地集 + 本地文件，不走服务端）。
  Future<void> _togglePin(Conversation c) async {
    final next = Set<String>.from(_pinnedIds);
    if (next.contains(c.id)) {
      next.remove(c.id);
    } else {
      next.add(c.id);
    }
    setState(() => _pinnedIds = next);
    await PinnedConvs.save(next);
  }

  /// v4 第 96 批：移入文件夹对话框——现有文件夹选择 + 新建输入。
  Future<void> _pickFolder(Conversation c) async {
    final folders = ConvMetaUi.knownFolders(
        _conversations.map((e) => _convMetaMap(e)).toList());
    final ctrl = TextEditingController();
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDg) => AlertDialog(
          backgroundColor: AppC.card,
          title: Text(tr('移入文件夹'), style: const TextStyle(fontSize: 15)),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: tr('新建文件夹'),
                    isDense: true,
                  ),
                ),
                if (folders.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(tr('或选择现有文件夹'),
                        style: TextStyle(fontSize: 12, color: Colors.grey[500])),
                  ),
                  const SizedBox(height: 4),
                  ...folders.map((f) => ListTile(
                        dense: true,
                        visualDensity: VisualDensity.compact,
                        leading: Icon(Icons.folder_outlined,
                            size: 16, color: AppC.fg),
                        title: Text(f,
                            style:
                                TextStyle(fontSize: 13, color: AppC.fg)),
                        onTap: () => Navigator.pop(ctx, f),
                      )),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('取消'))),
            TextButton(
                onPressed: () {
                  final f = ctrl.text.trim();
                  if (f.isEmpty) return;
                  Navigator.pop(ctx, f);
                },
                child: Text(tr('确定'))),
          ],
        ),
      ),
    );
    if (choice == null) return;
    // 空 folder 输入 = 移出所有文件夹（取消分类）。确定按钮已拦空串。
    await _patchConvMeta(c, {'folder': choice});
    if (mounted) _snack(trParams('已移入「{p0}」', {'p0': choice}));
  }

  /// v4 需求清单六章（第一百批）：模式值的显示文案（长按菜单右侧徽标 +
  /// 选择对话框复用）。
  String _convModeLabel(String mode) {
    switch (normalizeConvMode(mode) ?? kDefaultConvMode) {
      case 'chat':
        return tr('聊天模式');
      case 'dual':
        return tr('双模式兼容');
      default:
        return tr('代码模式');
    }
  }

  /// v5 P1-19：新会话模式选择对话框（创建前调用，参照 _pickConvMode 范式）。
  /// 返回 null = 取消（缺省 code，零回归）；选中后由调用方在创建会话后
  /// PATCH meta.mode + 本地乐观更新。
  Future<String?> _pickNewChatMode() async {
    final current = kDefaultConvMode;
    return showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: AppC.card,
        title: Text(tr('新会话模式'), style: const TextStyle(fontSize: 15)),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(tr('取消则使用默认模式'),
                style: TextStyle(fontSize: 11, color: Colors.grey[500])),
          ),
          for (final m in kConvModes)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, m),
              child: Row(children: [
                Icon(
                    current == m
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 16,
                    color: current == m ? AppC.link : Colors.grey[600]),
                const SizedBox(width: 10),
                Text(_convModeLabel(m),
                    style: TextStyle(
                        fontSize: 13,
                        color: current == m ? AppC.link : AppC.fg)),
              ]),
            ),
        ],
      ),
    );
  }

  /// v4 需求清单六章（第一百批）：会话模式选择对话框（chat / code / dual）。
  /// 仅空会话可达此处（调用方已做锁定判定），选中即 PATCH meta.mode。
  Future<void> _pickConvMode(Conversation c) async {
    final current = normalizeConvMode(c.mode) ?? kDefaultConvMode;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: AppC.card,
        title: Text(tr('会话模式'), style: const TextStyle(fontSize: 15)),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(tr('发起会话后模式不可更改'),
                style: TextStyle(fontSize: 11, color: Colors.grey[500])),
          ),
          for (final m in kConvModes)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, m),
              child: Row(children: [
                Icon(
                    current == m
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 16,
                    color: current == m ? AppC.link : Colors.grey[600]),
                const SizedBox(width: 10),
                Text(_convModeLabel(m),
                    style: TextStyle(
                        fontSize: 13,
                        color: current == m ? AppC.link : AppC.fg)),
              ]),
            ),
        ],
      ),
    );
    if (choice == null || choice == current || !mounted) return;
    await _patchConvMeta(c, {'mode': choice});
    if (mounted) _snack(trParams('已切换到{p0}', {'p0': _convModeLabel(choice)}));
  }
  /// v5 P1-9：tag 编辑对话框（逗号分隔多 tag；空 = 清除全部）。
  /// 服务端 conversation_meta PATCH tags 已就绪（96 批断链的最后一环）。
  Future<void> _editConvTags(Conversation c) async {
    final ctrl = TextEditingController(text: c.tags.join(', '));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('编辑标签'), style: const TextStyle(fontSize: 15)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              style: const TextStyle(fontSize: 14),
              decoration: InputDecoration(
                labelText: tr('标签（逗号分隔）'),
                hintText: tr('如：工作, 灵感, 待办'),
              ),
            ),
            const SizedBox(height: 6),
            Text(tr('留空则清除全部标签'),
                style: TextStyle(fontSize: 11, color: Colors.grey[500])),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('保存'))),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    final tags = ctrl.text
        .split(RegExp(r'[,，]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    await _patchConvMeta(c, {'tags': tags});
    if (mounted) {
      _snack(tags.isEmpty
          ? tr('已清除标签')
          : trParams('已保存标签：{p0}', {'p0': tags.join(', ')}));
    }
  }

  /// v4 第 96 批：Conversation → 纯函数层 Map 视图（复用 ConvMetaUi）。
  Map<String, dynamic> _convMetaMap(Conversation c) => <String, dynamic>{
        'id': c.id,
        'title': c.title,
        'group': c.group,
        'createdAt': c.createdAt,
        'updatedAt': c.updatedAt,
        'folder': c.folder,
        'favorite': c.favorite,
        'locked': c.locked,
        // v5 P1-9：tags 透传（Conversation 模型已解析 meta.tags）。
        'tags': c.tags,
      };

  /// v1.4.30 §4.2-21：把后端下发的渲染配置喂给 `RenderConfig.fromMap`
  ///（7 个键与后端 `defaultRenderConfig()` 一致），真正作用到消息正文渲染。
  /// 后端未就绪 / 网络失败一律静默保持默认，绝不阻塞首帧或让应用打不开（G4）。
  Future<void> _loadRenderConfig() async {
    if (_renderConfigLoaded) return;
    try {
      final r = await widget.api.renderConfigV30();
      final rc = r['render_config'];
      if (rc is Map) {
        final cfg = RenderConfig.fromMap(Map<String, dynamic>.from(rc));
        if (mounted) {
          setState(() {
            _renderConfig = cfg;
            _renderConfigLoaded = true;
          });
        }
      }
    } catch (_) {
      // 保持默认配置；后端就绪事件 / 下一次进入会再试。
    }
  }

  @override
  void dispose() {
    widget.api.backendReady.removeListener(_onBackendReady);
    // v4 需求清单 12-D（第一百零七批）：通知观察者/设置监听退订。
    widget.api.configRevision.removeListener(_onConfigRevisionForNotify);
    WidgetsBinding.instance.removeObserver(this);
    _reconnectTimer?.cancel();
    _fastReconnectTimer?.cancel();
    // v4 目标系统（第 94 批）：done 态自动清除 Timer 取消（防 defunct setState）。
    _goalDoneTimer?.cancel();
    _shareTextSub?.call();
    _extTriggerSub?.call();
    _openConvSub?.call();
    // v4 审计 P0（第九十批）：防起火装置——熔断事件订阅退订。
    _fireguardKillSub?.call();
    // v4 需求清单 12-A（第九十二批）：语音订阅清理 + 停止朗读
    // （离开页面时 TTS 若还在播，直接静默停掉，避免后台持续出声）。
    _voiceSub?.cancel();
    VoiceChannel.ttsStop();
    _inputCtrl.dispose();
    _drawerSearchCtrl.dispose(); // v4 第 96 批
    _contentSearchDebounce?.cancel(); // v5 P1-8
    _scrollCtrl.dispose();
    // 先取消订阅再关连接：close 触发的 onDone 回调若在 defunct element
    // 上 setState 会炸断言（unmount 窗口 mounted 仍为 true）
    _wsSub?.cancel();
    _wsSub = null;
    _ws?.sink?.close();
    super.dispose();
  }

  // v4 需求清单 12-D（第一百零七批）：前后台状态同步给通知层。
  // 前台抑制判定用它决定「生成完成/出错」要不要弹系统通知；确认卡与反问
  // 走 force=true 不受抑制，但用户仍可在设置里单独关掉那两类。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    AgentNotify.lifecycleState = state;
  }

  /// 设置页改了通知开关 → configRevision bump → 刷新通知设置快照。
  void _onConfigRevisionForNotify() {
    AgentNotify.updateSettings(widget.api.configSnapshot);
  }

  /// 当前会话标题（通知标题前缀用；后端事件优先，其次当前会话）。
  String _notifyConvTitle(Map<String, dynamic> data) =>
      convTitleOf(data, _currentConv?.title ?? '');

  Future<void> _initData() async {
    // v1.2.4：串行守卫——boot 通知、心跳、手动重试可能同时触发，并发执行会
    // 互相关闭刚建好的 WS（表现为"刚连上又断开"或横幅卡住）
    if (_initRunning) return;
    _initRunning = true;
    try {
      await _checkBackend();
      if (_backendOnline) {
        await _loadData();
        _connectWs();
      }
      // 用量提醒阈值：进入聊天页时检查一次（累计已达阈值则顶部气泡提醒）
      _checkUsageWarn();
    } finally {
      _initRunning = false;
    }
  }

  Future<void> _checkBackend() async {
    final ok = await widget.api.ping();
    if (mounted) setState(() => _backendOnline = ok);
  }
  /// v1.4.34 审计 H2：把最近会话列表推给桌面小组件（Kotlin 缓存 + 刷新）。
  /// 失败静默（插件缺失环境/桌面未添加小组件时 no-op，绝不影响主流程）。
  void _pushWidgetSessions() {
    try {
      final arr = _conversations.take(3).map((c) => {
            'id': c.id,
            'title': c.title,
            'updatedAt': c.updatedAt, // ISO 字符串（Kotlin 侧按需解析）
          }).toList();
      SystemChannel.pushWidgetSessions(jsonEncode(arr));
    } catch (_) {
      // 序列化失败 / 通道缺失：静默（小组件显示缓存）
    }
  }

  Future<void> _loadData() async {
    try {
      final convs = await widget.api.getConversations();
      final models = await widget.api.getModels();
      if (mounted) {
        setState(() {
          _conversations = convs;
        });
        _pushWidgetSessions(); // v1.4.34 审计 H2：小组件同步
        if (_selectedModel == null && models.isNotEmpty) {
          // v3 报告 7.4（第七十二批）：新对话默认模型策略——
          // 'default:<id>' 固定默认模型优先；'last'（缺省）沿上次 → 首个启用模型
          final setting = ((widget.api.configSnapshot['general'] ??
                  <String, dynamic>{}) as Map)['new_chat_model'];
          final fixed = AgnApi.resolveNewChatModel(setting?.toString());
          final fixedModel = fixed != null && models.any((m) => m.id == fixed)
              ? models.firstWhere((m) => m.id == fixed)
              : null;
          if (fixedModel != null) {
            setState(() => _selectedModel = fixedModel.id);
          } else if (fixed == null) {
            // v5 审计 P2-37：'last' 策略真记忆——冷启动回读上次使用的模型
            // （ResumeStore last_model_id，发送/切换时更新）。此前一律
            // models.first（首个启用模型），'last' 名不副实。模型已删/
            // 无记录 → 回落 models.first（旧行为零回归）。
            final lastId = await ResumeStore.loadLastModelId();
            final lastModel =
                lastId.isNotEmpty && models.any((m) => m.id == lastId)
                    ? models.firstWhere((m) => m.id == lastId)
                    : null;
            if (mounted) {
              setState(() => _selectedModel =
                  lastModel?.id ?? models.first.id);
            }
          } else {
            setState(() => _selectedModel = models.first.id);
          }
        }
        if (convs.isNotEmpty && _currentConvId == null) {
          // v4 审计批（第 106 批）：启动目的地——设置 general.startup_destination
          // 为 'last' 且本地记录了 last_conv_id（仍在列表里）→ 直接进上次会话；
          // 其余（默认首页 / 记录缺失 / 会话已删）→ 沿用旧行为进最近会话。
          final general = Map<String, dynamic>.from(
              (widget.api.configSnapshot['general'] ?? const {}) as Map);
          final lastId = await ResumeStore.loadLastConvId();
          // v5 P1-23：被杀恢复——home 档可能检测错会话：convs.first 是
          // 创建序（服务端头插）≠ 最近活跃。启动时对 last_conv_id 记录的
          // 会话直接做 detectInterrupt：被中断 → 无条件切到该会话（与启动
          // 目的地设置无关——恢复优先于「进哪个会话」）；正常 → 沿用既有
          // resolveStartupConv 语义零变化。
          var resumeTarget = <String>[];
          final inList = lastId.isNotEmpty &&
              convs.any((c) => c.id == lastId);
          if (inList) {
            try {
              final last = await widget.api.getConversation(lastId);
              final msgs = [
                for (final m in last.messages)
                  <String, dynamic>{
                    'role': m.role,
                    'content': m.content,
                    'interrupted': m.interrupted,
                  }
              ];
              final r = ResumeUi.detectInterrupt(msgs);
              if (r.interrupted && r.anchorText.trim().isNotEmpty) {
                resumeTarget = [lastId];
              }
            } catch (_) {/* 检测失败静默——沿用既有目的地 */}
          }
          final target = resumeTarget.isNotEmpty
              ? resumeTarget.first
              : ResumeUi.resolveStartupConv(
                  general['startup_destination']?.toString(),
                  lastId,
                  convs.map((c) => c.id).toList(),
                );
          await _selectConv(
              target.isNotEmpty ? target : convs.first.id);
          // 进入会话后检查「上次是否在生成中被中断」→ 询问是否续发
          //（与启动目的地设置完全独立：无中断时零打扰）。
          unawaited(_maybeOfferResume());
        }
      }

    } catch (e) {
      debugPrint('Load error: $e');
    }
  }

  /// v4 审计批（第 106 批）：被杀恢复——续发询问只弹一次（本次启动内）。
  bool _resumePromptShown = false;

  /// 检测当前会话是否处于「生成中被中断」形态，是则弹窗询问续发。
  ///
  /// 判定与续发锚点全部由 [ResumeUi.detectInterrupt] 纯函数给出（依据后端
  /// stream_journal 恢复出的 `interrupted: true` 标记 + 「最后一条 user 无
  /// assistant 收尾」/ 工具循环未收尾三种落库形态）。续发走既有
  /// [_resendMessage] 链路（resend 模式：不重复落 user 消息，旧内容归档为
  /// 分支，可 ‹ › 切回）。
  Future<void> _maybeOfferResume() async {
    if (_resumePromptShown) return;
    if (!mounted || _currentConv == null || _sending) return;
    // v5 P2-17：跨启动「不再询问」——用户勾选后持久化到
    // agn_shell_resume.json（no_resume_prompt），之后启动不再弹窗。
    if (await ResumeStore.loadNoResumePrompt()) return;
    final conv = _currentConv!;
    final msgs = [
      for (final m in conv.messages)
        <String, dynamic>{
          'role': m.role,
          'content': m.content,
          'interrupted': m.interrupted,
        }
    ];
    final r = ResumeUi.detectInterrupt(msgs);
    if (!r.interrupted || r.anchorText.trim().isEmpty) return;
    if (r.anchorIndex < 0 || r.anchorIndex >= conv.messages.length) return;
    _resumePromptShown = true;
    final anchor = conv.messages[r.anchorIndex];
    if (!mounted) return;
    // v5 P2-17：「不再询问」勾选项（弹窗内联，StatefulBuilder 管理）。
    var noAsk = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppC.card,
          title: Text(tr('上次会话在生成中被中断，是否自动继续？'),
              style: TextStyle(fontSize: 15, color: AppC.fg)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                  trParams('会话「{p0}」的最后一条消息尚未收到完整回复，可把这条消息重新发送一次。',
                      {'p0': conv.title}),
                  style:
                      TextStyle(fontSize: 12.5, height: 1.5, color: AppC.fgSoft)),
              const SizedBox(height: 10),
              InkWell(
                onTap: () => setDialogState(() => noAsk = !noAsk),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                        noAsk
                            ? Icons.check_box
                            : Icons.check_box_outline_blank,
                        size: 15,
                        color: noAsk ? AppC.link : Colors.grey[500]),
                    const SizedBox(width: 5),
                    Text(tr('不再询问'),
                        style:
                            TextStyle(fontSize: 11.5, color: Colors.grey[500])),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(tr('不继续'))),
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(tr('继续发送'))),
          ],
        ),
      ),
    );
    // v5 P2-17：勾选「不再询问」→ 持久化（无论点继续还是不继续）。
    if (noAsk) unawaited(ResumeStore.saveNoResumePrompt(true));
    if (!mounted) return;
    if (ok == true) {
      await _resendMessage(anchor);
    }
  }

  void _connectWs() {
    try {
      _wsSub?.cancel();
      _wsSub = null;
      _ws?.sink?.close();
      _ws = widget.api.connectWs();
      // v5 P1-24：pong watchdog 基准——连接建立视为活体（首个周期不误判），
      // 之后每次心跳无条件 ping，pong 应答刷新该时间戳。
      _lastPongAt = DateTime.now();
      setState(() => _wsConnected = true);
      _wsSub = _ws.stream.listen(
        (data) {
          try {
            final msg = jsonDecode(data.toString());
            _handleWsMessage(msg);
          } catch (e) {
            debugPrint('WS parse error: $e');
          }
        },
        onError: (e) {
          debugPrint('WS error: $e');
          _wsDown();
        },
        onDone: () {
          _wsDown();
        },
      );
    } catch (e) {
      debugPrint('WS connect error: $e');
      _wsDown();
    }
  }

  /// WS 掉线：置连接态并计划重连（dispose 后只重连不 setState）
  void _wsDown() {
    if (mounted) setState(() => _wsConnected = false);
    Future.delayed(const Duration(seconds: 3), _connectWs);
  }

  /// v1.4.11：事件是否属于"当前未查看的会话"（生成中切走了 → 不渲染，
  /// 避免旧会话的流式内容串到当前界面）。首条消息（无 id）与旧后端
  /// （事件不带 conversation_id）不拦。
  bool _evForHiddenConv(Map<String, dynamic> data) {
    final evConv = (data['conversation_id'] ?? '').toString();
    return evConv.isNotEmpty &&
        _currentConvId != null &&
        evConv != _currentConvId;
  }

  /// v4 需求清单六章（第 102 批）：当前会话是否 code 模式。
  /// code 模式整块不出建议 chip（规格）。Conversation.mode 缺失（第 100 批
  /// 字段未落库）→ 视为非 code（按 chat），不影响既有行为。
  bool _isCodeModeConv() {
    final m = (_currentConv?.mode ?? '').toString().trim().toLowerCase();
    return m == 'code' || m == 'coding' || m == 'programming';
  }

  /// v4 需求清单六章（第 102 批）：点击建议 chip → **填入输入框**（不直接发送）。
  /// 用户可再编辑后自己按发送，保留最终控制权（决策理由见
  /// `suggest_replies_ui.dart` 的 composeInputAfterChipTap 文档）。
  void _applySuggestChip(String chip) {
    final next = composeInputAfterChipTap(_inputCtrl.text, chip);
    if (next == _inputCtrl.text) return;
    setState(() {
      // 已采用建议 → chip 使命完成，立即清空（放在改文本之前：即便
      // TextField.onChanged 被程序化赋值触发，_suggestChips 已空 → 幂等无害）
      final clear = shouldClearSuggestChips(inputDirty: true);
      if (clear) {
        _suggestChips = const [];
        _suggestChipsConvId = null;
      }
      _inputCtrl.text = next;
      // 光标移到末尾（与手动输入一致性）
      _inputCtrl.selection =
          TextSelection.collapsed(offset: _inputCtrl.text.length);
    });
  }

  /// v4 需求清单六章（第 102 批）：用户手动改动输入框 → 建议 chip 已过时，
  /// 立即清除（幂等：无 chip 时直接返回，避免程序化赋值引发无谓重建）。
  void _clearSuggestChipsOnInput() {
    if (_suggestChips.isEmpty) return;
    if (!shouldClearSuggestChips(inputDirty: true)) return;
    if (!mounted) return;
    setState(() {
      _suggestChips = const [];
      _suggestChipsConvId = null;
    });
  }

  void _handleWsMessage(Map<String, dynamic> data) {
    // v1.4.12：流式内容块追加——同类连续块合并（思考流/正文流），
    // 异类（思考→正文→工具→正文…）自然分块，保序渲染互不覆盖
    void appendPart(String kind, String delta) {
      if (delta.isEmpty) return;
      final last =
          _streamParts.isNotEmpty ? _streamParts.last : null;
      if (last != null && last['kind'] == kind) {
        last['text'] = ((last['text'] ?? '') as String) + delta;
      } else {
        _streamParts.add({'kind': kind, 'text': delta});
      }
    }
    switch (data['type']) {
      case 'status':
        setState(() {
          final st = GenStatus.fromJson(data);
          // v1.2.1：重试/连接/总结等状态保留转圈；首个 generating 视为"已连接"
          _genStatus = st.state == 'generating'
              ? GenStatus(
                  state: 'generating',
                  message: tr('正在接收回复'),
                  retry: st.retry,
                )
              : st;
          if (_genStatus!.state == 'generating' ||
              _genStatus!.state == 'searching' ||
              _genStatus!.state == 'connecting') {
            _genStart ??= DateTime.now();
          }
        });
        // v1.4.34 审计 M2：流式状态实时刷通知文本（切后台可见进度）
        FgServiceChannel.update(
            (data['message'] ?? tr('正在生成…')).toString());
        break;
      case 'reasoning':
        // v1.4.11：会话隔离——事件属于其他会话（生成中切走了）不渲染
        if (_evForHiddenConv(data)) break;
        // 真实 LLM 的思考增量（DeepSeek-R1 等 reasoning_content）
        setState(() {
          // v1.4.8：思考开始计时——思考块一结束就能定格显示用时
          // （旧实现只有整条回复落库后重取才有 thinkingMs，验收反馈）
          _thinkingStartAt ??= DateTime.now();
          _pendingThinking += data['content'] ?? '';
          // v1.4.12：思考独立成块（第 2 个思考开新块，不覆盖第 1 个）
          appendPart('thinking', (data['content'] ?? '') as String);
        });
        _scrollToBottom();
        break;
      case 'text_chunk':
        // v1.4.11：会话隔离——事件属于其他会话（生成中切走了）不渲染
        if (_evForHiddenConv(data)) break;
        setState(() {
          _firstChunkAt ??= DateTime.now();
          // v1.4.8：正文开始 = 思考结束 → 定格思考时长（即时显示）
          if (_pendingThinking.isNotEmpty && _pendingThinkingMs == null) {
            _pendingThinkingMs = _thinkingStartAt == null
                ? null
                : DateTime.now().difference(_thinkingStartAt!).inMilliseconds;
          }
          _pendingText += data['content'] ?? '';
          // v1.4.12：正文独立成块（工具卡之后的正文开新块，不再错位）
          appendPart('text', (data['content'] ?? '') as String);
        });
        _scrollToBottom();
        break;
      case 'tool_call':
        // v1.4.11：会话隔离
        if (_evForHiddenConv(data)) break;
        setState(() {
          _firstChunkAt ??= DateTime.now();
          // v1.2.2：工具调用走专属圆角卡片（不再拼纯文本）
          // v1.4.12：工具卡独立成块（插入当前时序位置，不再依赖 at 索引）
          final tc = ToolCall(
            id: (data['id'] ?? 'call-${_pendingTools.length}') as String,
            name: (data['name'] ?? '') as String,
            arguments: data['arguments'],
            at: (data['at'] as num?)?.toInt(),
          );
          _pendingTools.add(tc);
          _streamParts.add({'kind': 'tool', 'call': tc});
          // v4 审计批（第 97 批）：子代理委派工具 → 条区卡片（running）。
          // 与工具卡同源同事件，无轮询误差。
          // v5 审计 P1-1：delegate_parallel 按 tasks 展开每任务一卡。
          final sars = subAgentRunsFromToolCall(
            tc.id,
            tc.name,
            data['arguments'],
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
          if (sars.isNotEmpty) {
            _subAgentRuns.addAll(sars);
            _subAgentRunsConvId ??= _currentConvId;
          }
        });
        // v4 需求清单 12-D（第一百零七批）：AI 反问等待用户 → question 通知。
        // 判定点：ask_user_card 工具调用（后端 research_kit.askUserCard 生成
        // 选择题卡片文本，语义就是「等用户作答」）。其它工具一律不发，
        // 不从回复文本里猜问句（不伪造判定）。
        if ((data['name'] ?? '').toString() == 'ask_user_card') {
          final rawArgs = data['arguments'];
          final q = (rawArgs is Map ? rawArgs['question'] : null)?.toString() ?? '';
          unawaited(AgentNotify.askUser(
            convTitle: _notifyConvTitle(data),
            convId: (data['conversation_id'] ?? _currentConvId ?? '').toString(),
            question: q,
          ));
        }
        _scrollToBottom();
        break;
      case 'tool_result':
        // v1.4.11：会话隔离
        if (_evForHiddenConv(data)) break;
        setState(() {
          final id = data['id'];
          final i = _pendingTools.indexWhere((t) => t.id == id);
          if (i >= 0) {
            _pendingTools[i] = ToolCall(
              id: _pendingTools[i].id,
              name: _pendingTools[i].name,
              arguments: _pendingTools[i].arguments,
              result: (data['output'] ?? '').toString(),
              success: data['success'] == true,
              at: (data['at'] as num?)?.toInt() ?? _pendingTools[i].at,
            );
          }
          // v4 审计批（第 97 批）：子代理委派工具收尾 → done ✓ / failed ✗。
          // v5 审计 P1-1：parallel N 卡由单条 tool_result 统一收尾（前缀
          // 匹配 callId#i；逐项输出按「[i] …」行解析分发）。
          final saOut = (data['output'] ?? '').toString();
          final settledAll = settleSubAgentRuns(
            _subAgentRuns,
            (id ?? '').toString(),
            success: data['success'] == true,
            output: saOut,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
          for (final settled in settledAll) {
            final si = _subAgentRuns.indexWhere((r) => r.id == settled.id);
            if (si >= 0) _subAgentRuns[si] = settled;
          }
          // v1.4.12：同步更新时序块里的工具结果
          for (final p in _streamParts) {
            if (p['kind'] == 'tool') {
              final call = p['call'] as ToolCall;
              if (call.id == id) {
                p['call'] = ToolCall(
                  id: call.id,
                  name: call.name,
                  arguments: call.arguments,
                  result: (data['output'] ?? '').toString(),
                  success: data['success'] == true,
                  at: (data['at'] as num?)?.toInt() ?? call.at,
                );
              }
            }
          }
        });
        _scrollToBottom();
        break;
      case 'bridge':
        // v1.4.0：原生能力桥接（后端工具请求 → MethodChannel 执行 → 回传）
        _handleBridge(data);
        break;
      case 'confirm_request':
        // v3 审计 §7.5（第七十三批）：工具确认门（授权卡气泡）——
        // 会话隔离同工具事件；插入时序块流渲染（kind:'confirm'），
        // 三按钮答复经 POST /api/chat/confirm 回传。
        if (_evForHiddenConv(data)) break;
        setState(() {
          _firstChunkAt ??= DateTime.now();
          _streamParts.add({'kind': 'confirm', 'state': ConfirmCardState.fromEvent(data)});
        });
        // v4 需求清单 12-D（第一百零七批）：确认卡出现 → confirm 通知。
        // 确认有超时（默认 30s），无论前后台都提示（force=true），
        // 但用户可在设置里单独关掉 confirm 类。
        unawaited(AgentNotify.toolConfirm(
          convTitle: _notifyConvTitle(data),
          convId: (data['conversation_id'] ?? _currentConvId ?? '').toString(),
          tool: (data['tool'] ?? '').toString(),
        ));
        _scrollToBottom();
        break;
      case 'memory_changed':
        // v1.4.13：AI 通过 save_memory 工具写入记忆 → 刷新前端记忆缓存，
        // 否则记忆库页看不到新记忆（验收反馈「AI 保存记忆无效」）
        unawaited(widget.api.loadMemories());
        break;
      case 'terminal_log':
        // v1.4.8：AI 执行的终端命令 → 终端页回显（此前终端页完全看不到
        // AI 跑了什么——验收反馈）；终端页未打开时由总线暂存
        TerminalLogBus.push(
          (data['cmd'] ?? '') as String,
          (data['output'] ?? '') as String,
        );
        break;
      case 'switch_persona':
        // AI 调用 set_active_character_card → 前端同步
        setState(() {
          _activePersona = data['persona'] is Map
              ? Map<String, dynamic>.from(data['persona'] as Map)
              : null;
          widget.api.activePersonaName =
              (_activePersona?['name'] ?? 'default').toString();
        });
        break;
      case 'switch_conv':
        // AI 调用 switch_chat → 前端切换会话
        final cid = (data['conversation_id'] ?? '').toString();
        if (cid.isNotEmpty) _selectConv(cid);
        break;
      case 'file_write':
        // v1.4.11：会话隔离
        if (_evForHiddenConv(data)) break;
        setState(() {
          _pendingText += '📄 ${data['info']}\n';
          appendPart('text', '📄 ${data['info']}\n');
        });
        _scrollToBottom();
        break;
      case 'done':
        {
          // v1.4.11：会话隔离——完成事件属于其他会话（生成中切走了）→
          // 静默收尾：清流式状态、刷新会话列表，不跳转、不把内容插入当前视图
          if (_evForHiddenConv(data)) {
            setState(() {
              _sending = false;
              _genStatus = null;
              _genStart = null;
              _firstChunkAt = null;
              _pendingText = '';
              _pendingThinking = '';
              _pendingTools.clear();
              _streamParts.clear(); // v1.4.12
              _thinkingStartAt = null;
              _pendingThinkingMs = null;
              _streamConvId = null;
              // v5 审计 P0-3：隐藏会话 done → running 子代理卡片收尾
              //（tool_result 被隔离拦截，卡片会永久 spinner）。
              if (_subAgentRuns.isNotEmpty) {
                final settled = settleRunningByDone(_subAgentRuns,
                    nowMs: DateTime.now().millisecondsSinceEpoch,
                    note: tr('回合已结束'));
                _subAgentRuns
                  ..clear()
                  ..addAll(settled);
              }
            });
            _stopNotified = false;
            // v1.4.34 审计 M2：流结束（隐藏会话分支）→ 停前台服务
            FgServiceChannel.stop();
            // v4 需求清单 12-D（第一百零七批）：隐藏会话完成 → done 通知
            // （后台时；前台抑制由 AgentNotify.suppressed 判定）。
            // v5 P2-25：outcome 三态分流文案（与主 done 分支同口径）。
            unawaited(AgentNotify.generationDone(
              convTitle: _notifyConvTitle(data),
              convId: (data['conversation_id'] ?? '').toString(),
              reply: (data['content'] ?? '').toString(),
              outcome: (data['outcome'] ?? 'done').toString(),
            ));
            // 静默刷新会话列表（原会话 updatedAt 变化），不切换当前查看
            widget.api.getConversations().then((convs) {
              if (mounted) {
                setState(() => _conversations = convs);
                _pushWidgetSessions(); // v1.4.34 审计 H2：小组件同步
              }
            }).catchError((_) {});
            _snack(tr('原会话回复已完成，回到该会话可查看'));
            return;
          }
          // 真实计时：首 token 延迟 / 总时长 / tok/s（来自 usage）
          final now = DateTime.now();
          if (_genStart != null) {
            // 墙钟精度陷阱：极快生成（<1ms，常见于测试环境的 mock 流）
            // 得到 0ms → _lastTotalMs 保持 0 → tok/s 永远算不出，
            // 面板「最近生成」读数恒为 '—'。钳到 1ms 保证可算。
            final totalMs = now.difference(_genStart!).inMilliseconds;
            _lastTotalMs = totalMs < 1 ? 1 : totalMs;
            _lastTtftMs = _firstChunkAt == null
                ? _lastTotalMs
                : _firstChunkAt!.difference(_genStart!).inMilliseconds;
          }
          final usage = data['usage'];
          if (usage is Map) {
            _lastPromptTokens = (usage['prompt_tokens'] as num?)?.toInt() ?? 0;
            _lastCompletionTokens =
                (usage['completion_tokens'] as num?)?.toInt() ?? 0;
            if (_lastTotalMs > 0 && _lastCompletionTokens > 0) {
              _lastTps = _lastCompletionTokens / (_lastTotalMs / 1000);
            }
          }
          final cancelled = data['cancelled'] == true;
          final doneConvId = (data['conversation_id'] ?? '').toString();
          final targetConvId =
              doneConvId.isNotEmpty ? doneConvId : _currentConvId;
          // v1.4.13：核心修复——done 后不再 _selectConv 重取会话覆盖视图。
          // 旧实现完成瞬间把「流式看到的内容」整体换成服务端重取结果，
          // 表现为重新渲染、吞内容、完成与生成时显示不一致。现在直接把
          // 同一份时序块落成消息：生成什么就是什么。
          final rawParts = data['parts'];
          List<Map<String, dynamic>>? finalParts;
          if (rawParts is List && rawParts.isNotEmpty) {
            finalParts = _convertServerParts(rawParts);
          } else if (_streamParts.isNotEmpty) {
            finalParts = List.of(_streamParts);
          }
          final aiMsgId = (data['message_id'] ?? '').toString();
          final serverText = (data['content'] ?? '').toString();
          final bodyText = _pendingText.isNotEmpty ? _pendingText : serverText;
          setState(() {
            _genStatus = null;
            _sending = false;
            _genStart = null;
            _firstChunkAt = null;
            if (_currentConv != null &&
                (bodyText.isNotEmpty ||
                    (finalParts ?? const []).isNotEmpty ||
                    _pendingThinking.trim().isNotEmpty)) {
              _currentConv!.messages.add(ChatMessage(
                id: aiMsgId.isNotEmpty
                    ? aiMsgId
                    : 'local${DateTime.now().millisecondsSinceEpoch}',
                role: 'assistant',
                content: bodyText,
                thinking:
                    _pendingThinking.trim().isEmpty ? null : _pendingThinking,
                thinkingMs: _pendingThinkingMs,
                toolCalls:
                    _pendingTools.isEmpty ? null : List.of(_pendingTools),
                parts: finalParts,
                usage: TokenUsage(
                  promptTokens: _lastPromptTokens,
                  completionTokens: _lastCompletionTokens,
                  totalTokens: _lastPromptTokens + _lastCompletionTokens,
                  timeToFirstTokenMs: _lastTtftMs,
                  durationMs: _lastTotalMs > 0 ? _lastTotalMs : null,
                  tokensPerSecond: _lastTps > 0 ? _lastTps : null,
                ),
              ));
            }
            _pendingTools.clear();
            _streamParts.clear();
            _pendingText = '';
            _pendingThinking = '';
            _thinkingStartAt = null;
            _pendingThinkingMs = null;
            _streamConvId = null;
            // v5 审计 P0-3：done 权威收口——round 结束仍 running 的子代理
            // 卡片收尾（tool_result 丢失/拦截时不再永久 spinner）。
            if (_subAgentRuns.isNotEmpty) {
              final settled = settleRunningByDone(_subAgentRuns,
                  nowMs: DateTime.now().millisecondsSinceEpoch,
                  note: tr('回合已结束'));
              _subAgentRuns
                ..clear()
                ..addAll(settled);
            }
            // v5 审计 P2-2：done 后条区保留 4 秒（生成态已结束，保留
            // 窗口内条区仍可见），到点淡出。
            if (_subAgentRuns.isNotEmpty) {
              _subAgentStripHoldUntil =
                  DateTime.now().add(const Duration(seconds: 4));
              _subAgentStripHoldTimer?.cancel();
              _subAgentStripHoldTimer = Timer(const Duration(seconds: 4), () {
                if (!mounted) return;
                if (DateTime.now().isAfter(_subAgentStripHoldUntil ??
                    DateTime.now())) {
                  setState(() => _subAgentStripHoldUntil = null);
                }
              });
            }
            if (targetConvId != null && targetConvId.isNotEmpty) {
              _currentConvId ??= targetConvId;
            }
            _saveCurrentStats();
          });
          // v1.4.34 审计 M2：流结束（正常 done）→ 停前台服务
          FgServiceChannel.stop();
          // v4 需求清单 12-D（第一百零七批）：本轮正常完成 → done 通知。
          // 取消（cancelled）不提示——用户自己按的停止，没必要通知。
          if (!cancelled) {
            // v5 P2-25：outcome 三态分流通知文案（max_tokens 截断 /
            // interrupted 上游断流时如实标注，不假装一切正常）。
            final outcome = (data['outcome'] ?? 'done').toString();
            unawaited(AgentNotify.generationDone(
              convTitle: _notifyConvTitle(data),
              convId: (targetConvId ?? _currentConvId ?? '').toString(),
              reply: bodyText.isNotEmpty
                  ? bodyText
                  : (data['content'] ?? '').toString(),
              outcome: outcome,
            ));
            // v5 审计 P1-4：回复完成自动朗读（参照 RikkaHub TTSAutoPlay.kt——
            // generationDone 钩子 + autoPlayTTSAfterGeneration 设置开关）。
            // 仅正常完成（非取消）且用户开开关时朗读最后一条助手消息；
            // 内容用与手动朗读同一份 stripMarkdownForSpeech 剥离管线。
            if (bodyText.isNotEmpty) {
              unawaited(_autoSpeakReply(bodyText));
            }
          }
          // 后台只对齐服务端消息 id（不动已显示的任何内容）
          if (targetConvId != null && targetConvId.isNotEmpty) {
            unawaited(_reconcileIds(targetConvId));
          }
          if (cancelled && !_stopNotified) _snack(tr('已停止生成'));
          _stopNotified = false;
          // 用量提醒阈值（设置页「Token统计」）：累计超过阈值时顶部气泡提醒一次
          _checkUsageWarn();
          // 主对话完成 → 自动补发队列下一条（在线时）
          _maybeSendNextQueued();
        }
        break;
      case kSuggestRepliesEventType:
        // v4 需求清单六章（第 102 批）：chat 模式三预设回答——后端回合结束
        // 后异步预思考，此处挂 chip（输入框下方横排）。会话隔离沿用
        // _evForHiddenConv 同语义；生成中/code 模式不挂（纯函数判定）。
        // 事件可能永不到达（无 Key/超时/解析失败/非 chat）→ 长期零 chip 可运行。
        if (!suggestEventForConv(data, _currentConvId)) break;
        {
          final chips = parseSuggestChips(data);
          if (!shouldShowSuggestChips(
            chips: chips,
            codeMode: _isCodeModeConv(),
            sending: _sending,
          )) {
            break;
          }
          setState(() {
            _suggestChips = chips;
            _suggestChipsConvId = (data['conversation_id'] ?? _currentConvId)
                ?.toString();
          });
        }
        break;
      case 'pong':
        // v5 P1-24：心跳探活——服务端 pong 应答（心跳回调无条件 ping 的对端）。
        // 重置 watchdog 时间戳；连续两个周期无 pong → _wsDown 触发重连，
        // 半开 TCP（对端已死但本地不知道）由此被应用层发现。
        _lastPongAt = DateTime.now();
        break;
      case 'error':
        // v1.4.11：会话隔离——错误属于其他会话（生成中切走了）→ 静默收尾，
        // 不把错误红框画到当前会话（回原会话可看到落库的部分内容）
        if (_evForHiddenConv(data)) {
          setState(() {
            _sending = false;
            _genStatus = null;
            _genStart = null;
            _firstChunkAt = null;
            _pendingText = '';
            _pendingThinking = '';
            _pendingTools.clear();
            _streamParts.clear(); // v1.4.12
            _streamConvId = null;
          });
          _snack(trParams('原会话生成失败：{p0}', {'p0': (data['message'] ?? tr('未知错误')).toString()}),
              warn: true);
          return;
        }
        setState(() {
          // v1.2.1：错误不再伪装成状态条 —— 记到 _genError，由消息下方红框展示
          _genError = (data['message'] ?? tr('未知错误')).toString();
          _genStatus = null;
          _sending = false;
          _genStart = null;
          _firstChunkAt = null;
          // 主对话中断 → 队列不自动发送，等「继续」
          if (_pendingQueue.isNotEmpty) _queuePaused = true;
          _streamConvId = null; // v1.4.11：流结束
        });
        // v1.4.34 审计 M2：生成失败 → 停前台服务
        FgServiceChannel.stop();
        // v4 需求清单 12-D（第一百零七批）：生成出错 → error 通知（后台时）。
        unawaited(AgentNotify.generationError(
          convTitle: _notifyConvTitle(data),
          convId: (_currentConvId ?? '').toString(),
          message: (data['message'] ?? tr('未知错误')).toString(),
        ));
        // v1.4.5：失败也刷新会话——编辑重发的归档分支落库挂载在这里完成
        //（此前只有 done 才 _selectConv，失败时分支丢失）
        final errConvId = _currentConvId;
        if (errConvId != null && !_sending) _selectConv(errConvId);
        _scrollToBottom();
        break;
    }
  }

  Future<void> _selectConv(String id) async {
    // v1.4.13：切换会话时先保存旧会话统计，再恢复目标会话的统计
    if (_currentConvId != null && _currentConvId != id) _saveCurrentStats();
    // v5 P1-6b：通知路由感知当前查看会话（正在看的会话前台抑制系统通知）。
    AgentNotify.updateCurrentConvId(id);
    try {
      final conv = await widget.api.getConversation(id);
      // v1.4.5：编辑重发的归档分支落库——新 user 消息 id 由服务端生成，
      // 拉取后挂到会话最后一条 user 消息上并 persistMessage（此前仅内存级
      // 显示，done 后重取会话时分支丢失）
      if (_pendingEditBranch != null) {
        final userIdx = conv.messages.lastIndexWhere((m) => m.role == 'user');
        if (userIdx >= 0) {
          final anchor = conv.messages[userIdx];
          anchor.branchSnapshots ??= [];
          anchor.branchSnapshots!.add(List<ChatMessage>.of(_pendingEditBranch!));
          unawaited(widget.api.persistMessage(conv.id, anchor.id, {
            'branch_snapshots': [
              for (final b in anchor.branchSnapshots!)
                [for (final m in b) m.toPersistJson()],
            ],
          }));
        }
        _pendingEditBranch = null;
      }
      setState(() {
        _currentConvId = id;
        _currentConv = conv;
        _pendingText = '';
        // v4 需求清单六章（第 102 批）：切会话 → 清建议 chip（防跨会话残留）
        if (shouldClearSuggestChips(convChanged: true)) {
          _suggestChips = const [];
          _suggestChipsConvId = null;
        }
        _applyStatsFor(id); // v1.4.13：统计随会话切换
        // v4 审计批（第 106 批）：记录「上次会话」供启动目的地设置使用
        //（本地文件，失败静默；空 id 不记录）。
        if (id.isNotEmpty) unawaited(ResumeStore.saveLastConvId(id));
        // v4 目标系统（第 94 批）：切会话先清旧卡片（防跨会话串显示），
        // 真实 goal 由紧随其后的 _refreshGoal 异步拉取填充。
        _goalDoneTimer?.cancel();
        _goalDoneTimer = null;
        _goalState = null;
      });
      // v4 目标系统（第 94 批）：拉取新会话的 goal。
      unawaited(_refreshGoal());
      // v1.4.8：恢复该对话自己记住的工作区绑定（每对话独立记忆）
      unawaited(_restoreConvWorkspace(id));
      // 打开会话/回复完成后强制回到底部（新内容在视口外时 lazy list 不构建）
      _scrollToBottom(force: true);
    } catch (e) {
      debugPrint('Select error: $e');
    }
  }

  /// v1.4.13：done 后**只**对齐服务端消息 id，不替换任何已显示内容。
  /// 旧实现用 _selectConv 整会话重取，导致完成瞬间重新渲染并吞内容。
  Future<void> _reconcileIds(String convId) async {
    try {
      final remote = await widget.api.getConversation(convId);
      if (!mounted || _currentConvId != convId || _currentConv == null) return;
      final r = remote.messages;
      final l = _currentConv!.messages;
      if (r.length < 2 || l.length < 2) return;
      final rUser = r[r.length - 2];
      final rAi = r[r.length - 1];
      var lUser = l[l.length - 2];
      var lAi = l[l.length - 1];
      if (rUser.role != 'user' || rAi.role != 'assistant') return;
      if (lUser.role != 'user' || lAi.role != 'assistant') return;
      var changed = false;
      if (lUser.id != rUser.id) {
        lUser = lUser.copyWith(id: rUser.id);
        l[l.length - 2] = lUser;
        changed = true;
      }
      if (lAi.id != rAi.id) {
        lAi = lAi.copyWith(id: rAi.id);
        l[l.length - 1] = lAi;
        changed = true;
      }
      // 编辑重发的归档分支：对齐真实 id 后再落库（保留 v1.4.5 语义）
      if (lUser.branchSnapshots != null &&
          lUser.branchSnapshots!.isNotEmpty) {
        unawaited(widget.api.persistMessage(convId, lUser.id, {
          'branch_snapshots': [
            for (final b in lUser.branchSnapshots!)
              [for (final m in b) m.toPersistJson()],
          ],
        }));
      }
      _pendingEditBranch = null;
      if (changed) setState(() {});
    } catch (_) {}
  }

  /// 分支切换：dir=-1 上一分支 / +1 下一分支（0 = 主分支，1..n = 归档分支）。
  /// v1.4.0：切到分支视图时记录锚点，消息列表渲染按锚点替换尾部内容。
  void _switchAlt(ChatMessage msg, int dir) {
    final total = (msg.branchSnapshots?.length ?? 0) + 1;
    if (total < 2) return;
    final cur = ((_altViewIdx[msg.id] ?? 0) + dir).clamp(0, total - 1);
    setState(() {
      _altViewIdx[msg.id] = cur;
      _branchAnchorId = cur == 0 ? null : msg.id;
    });
  }

  /// v1.4.0：当前应显示的消息列表（分支视图 = 锚点之前 + 所选分支内容）
  List<ChatMessage> get _displayMessages {
    final conv = _currentConv;
    if (conv == null) return const [];
    if (_branchAnchorId == null) return conv.messages;
    final idx = conv.messages.indexWhere((m) => m.id == _branchAnchorId);
    if (idx < 0) return conv.messages;
    final anchor = conv.messages[idx];
    final snaps = anchor.branchSnapshots;
    if (snaps == null || snaps.isEmpty) return conv.messages;
    final vi = _altViewIdx[anchor.id] ?? 0;
    if (vi <= 0) return conv.messages; // 主分支
    final branch = snaps[(vi - 1).clamp(0, snaps.length - 1)];
    return [...conv.messages.sublist(0, idx), ...branch];
  }

  /// 当前是否处于“新会话”（没有任何消息）——新会话时不允许再创建新会话
  bool get _isNewSession =>
      _currentConv != null && _currentConv!.messages.isEmpty;

  Future<void> _newChat() async {
    if (_isNewSession) {
      _snack(tr('当前已是新会话，先发条消息吧'));
      return;
    }
    try {
      // v5 P1-19：新会话模式选择（参照 dsh-go new_chat_modes——新会话屏
      // 预选模式、首条消息前应用）。空会话模式可改，这里在创建前问一次；
      // 取消 → 缺省 code（既有默认，零回归）。
      final mode = await _pickNewChatMode();
      final conv = await widget.api.createConversation(tr('新对话'));
      if (!mounted) return;
      if (mode != null) {
        // 创建后立即 PATCH mode（服务端 createConversation 不收 mode 参数，
        // PATCH /meta 走既有链路；失败静默——模式是增强，不阻塞新建会话）
        try {
          await widget.api.updateConversationMeta(
              conv.id, {'mode': mode});
          if (!mounted) return;
          final idx = _conversations.indexWhere((c) => c.id == conv.id);
          setState(() {
            if (idx >= 0) {
              _conversations[idx] = _conversations[idx].copyWith(mode: mode);
            }
          });
        } catch (_) {/* 模式失败不阻塞 */}
      }
      // 会话级统计基线：开启「新会话清零当前会话统计」时在此记基线
      widget.api.noteNewSession();
      _saveCurrentStats(); // v1.4.13：保存旧会话统计
      // v3 报告 7.4（第七十二批）：新对话默认模型策略——
      // 'default:<id>'（固定默认）→ 新会话切到该模型；
      // 'last'（缺省）→ 沿用当前选择（零变化）。
      final setting = ((widget.api.configSnapshot['general'] ??
              <String, dynamic>{}) as Map)['new_chat_model'];
      final fixed = AgnApi.resolveNewChatModel(setting?.toString());
      final fixedExists = fixed != null &&
          widget.api.models.any((m) => m['id'] == fixed && m['on'] != false);
      setState(() {
        _conversations.insert(0, conv);
        _currentConvId = conv.id;
        _currentConv = conv;
        _pendingText = '';
        if (fixedExists) _selectedModel = fixed;
        _applyStatsFor(conv.id); // 新会话统计清零
      });
      if (Navigator.canPop(context)) Navigator.pop(context);
    } catch (e) {
      if (mounted) _snack(trParams('创建失败: {p0}', {'p0': e}));
    }
  }

  /// 停止生成：远程模式通知服务端中止 SSE 流。
  /// v1.4.0：后端 400ms 轮询取消 + done(cancelled) 后自动重取落库内容；
  /// 这里额外做 1.2s 兜底重取（done 丢失时也能把 partial 刷出来）。
  void _snackStop() {
    // v1.4.1：取消必须带当前会话 id（不带 id 时后端走全局取消分支）
    widget.api.cancelGeneration(conversationId: _currentConvId);
    _stopNotified = true; // v1.4.2：done(cancelled) 到达时不再重复提示
    setState(() {
      _sending = false;
      _genStatus = null;
      _lastTotalMs = _genStart == null
          ? 0
          : DateTime.now().difference(_genStart!).inMilliseconds;
      _lastTps = _lastTotalMs > 0 && _pendingText.isNotEmpty
          ? _pendingText.length / (_lastTotalMs / 1000)
          : 0;
    });
    _snack(tr('已停止生成（已生成内容将保留）'));
    // v1.4.19：删除 1.2s 兜底重取——done(cancelled) 已把流式内容**本地固化**
    // 成消息（生成到哪就是哪），旧兜底 _selectConv 会用服务端落库版本整体
    // 重载视图，实测表现为「卡一下 → 重载 → 吞掉最后几条」（验收反馈）。
  }

  Future<void> _sendMessage() async {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;
    // === v4 目标系统（第 94 批）：斜杠命令 /goal <文本> ===
    // 本地命令直接消费，不进聊天流；/goal 无参数 → 弹编辑对话框。
    if (text.startsWith('/goal')) {
      final rest = text.substring('/goal'.length);
      if (rest.startsWith(RegExp(r'[\s　]'))) {
        final goalText = rest.trim();
        if (goalText.isNotEmpty) {
          _inputCtrl.clear();
          await _applyGoalFromUi(goalText);
          return;
        }
      } else if (rest.isEmpty) {
        _inputCtrl.clear();
        await _editGoalDialog();
        return;
      }
    }
    // 正在编辑队列条目 → 点发送 = 放回原位置
    final editIdx = _editingQueueIdx;
    if (editIdx != null) {
      setState(() {
        _editingQueueIdx = null;
        _pendingQueue.insert(editIdx.clamp(0, _pendingQueue.length), text);
        _inputCtrl.clear();
      });
      _snack(trParams('已放回队列第 {p0} 位', {'p0': editIdx.clamp(0, _pendingQueue.length) + 1}));
      return;
    }
    // 正在回复中 → 加入待发送队列（当前回复完成后自动连发）
    if (_sending) {
      // v1.4.11：会话隔离——队列条目会在回复完成后发进"当时的当前会话"，
      // 跨会话排队会把消息发到别的会话里，直接拦下
      if (_streamConvId != null && _streamConvId != _currentConvId) {
        _snack(tr('上一条回复仍在原会话生成中，请完成后再发送'));
        return;
      }
      setState(() {
        _pendingQueue.add(text);
        _inputCtrl.clear();
      });
      _snack(trParams('正在回复中，已加入待发送队列（第 {p0} 条）', {'p0': _pendingQueue.length}));
      return;
    }
    await _sendText(text, clearInput: true);
  }

  /// 发送核心：[clearInput]=普通点击发送（清空输入框并清草稿）；
  /// 队列补发走 clearInput: false。
  /// v1.4.5：[resend]=重发/重新生成——原 user 消息仍在会话里，本地**不再
  /// 新建一条重复消息**（旧实现会变两条），后端也跳过 appendUserTurn 幂等落库。
  Future<void> _sendText(String text,
      {bool clearInput = false, bool resend = false}) async {
    if (text.isEmpty) return;

    if (!_backendOnline) {
      // v1.2.0：诚实报错——后端没连接就明确说明，不本地模拟
      // v1.4.5：聊天页错误改走底部生成失败红框（_genError），不再用 toast
      // v1.4.34 审计 L6：离线入队，后端恢复后 FIFO 保序自动重发。
      _outbox.enqueue(_currentConvId, text);
      final reason = widget.api.embeddedError != null
          ? tr('后端未连接（已加入离线队列），正在自动重试')
          : tr('后端未连接（已加入离线队列），请到「设置 → 后端」检查');
      setState(() => _genError = reason);
      // 队列有存货但主对话不通 → 暂停，等用户点「继续」
      if (_pendingQueue.isNotEmpty && mounted) {
        setState(() => _queuePaused = true);
      }
      return;
    }

    if (_currentConvId == null) {
      try {
        final conv = await widget.api.createConversation(tr('新对话'));
        if (!mounted) return;
        setState(() {
          _conversations.insert(0, conv);
          _currentConvId = conv.id;
          _currentConv = conv;
        });
      } catch (e) {
        if (mounted) setState(() => _genError = trParams('创建对话失败: {p0}', {'p0': e}));
        return;
      }
    }
    if (_currentConvId == null || _ws == null) return;

    // 附件先取快照，再清空（此前的实现先 clear 后读取，导致附件从未真正发出）
    final attachmentNames = <String>[
      for (final a in _attachments)
        if (a.storedName != null) a.storedName!,
    ];
    ChatMessage? localUserMsg;
    setState(() {
      // v1.4.11：记录本次流式回复所属会话（事件隔离 / 队列补发校验基准）
      _streamConvId = _currentConvId;
      if (clearInput) _inputCtrl.clear();
      _sending = true;
      _attachments.clear();
      _attachmentPanelOpen = false;
      // v4 需求清单六章（第 102 批）：新一轮发送 → 清建议 chip（已过时）
      if (shouldClearSuggestChips(sending: true)) {
        _suggestChips = const [];
        _suggestChipsConvId = null;
      }
      if (!resend && _currentConv != null) {
        localUserMsg = ChatMessage(
          id: 'p${DateTime.now().millisecondsSinceEpoch}',
          role: 'user',
          content: text,
          // v1.4.22：发出瞬间就把附件挂到这条消息上，气泡下方立即显示，
          // 无需等会话重载（此前本地乐观消息不带 attachments）。
          attachments: attachmentNames.isEmpty
              ? null
              : List<String>.of(attachmentNames),
        );
        // v1.4.0：编辑重发的归档分支挂到新 user 消息（内存级显示）。
        // v1.4.5：_pendingEditBranch 留到 done/error 后由 _selectConv
        // 挂到服务端生成的消息 id 上并 persistMessage 落库（此前内存级
        // 重启即丢）
        if (_pendingEditBranch != null) {
          localUserMsg!.branchSnapshots =
              [List<ChatMessage>.of(_pendingEditBranch!)];
        }
        _currentConv!.messages.add(localUserMsg!);
      }
      // v1.2.1：先显示「正在连接...」，收到上游首个事件后再转为「正在接收回复」
      _genStatus = GenStatus(state: 'connecting', message: tr('正在连接...'));
      _genError = null; // 上一次的失败红框随新发送自动隐藏
      _genStart = DateTime.now();
      _firstChunkAt = null;
      _pendingThinking = '';
      _thinkingStartAt = null; // v1.4.8：思考计时重置
      _pendingThinkingMs = null;
      _streamParts.clear(); // v1.4.12：新回复的时序块从零开始
      // v4 审计批（第 97 批）：新一轮生成——清上一轮子代理条记录（侧栏子会话
      // 树已消费完上一轮），拉注册表供详情页展示角色/工具。
      // v5 审计 P2-2：上一轮若仍在保留窗口内，新一轮开始即清（新一轮
      // 生成态会重新显示条区，保留窗口只服务「收尾后可看清」场景）。
      _subAgentRuns.clear();
      _subAgentStripHoldUntil = null;
      _subAgentRunsConvId = _currentConvId;
      _loadAgentSpecs();
    });

    // v1.4.34 审计 M2：启动生成中前台服务（切后台继续生成 + 通知进度）
    FgServiceChannel.start(title: tr('正在生成…'));

    _ws.sink.add(jsonEncode({
      'type': 'chat',
      'conversation_id': _currentConvId,
      'content': text,
      // v1.4.5：重发标记——后端跳过用户消息落库（原消息已在会话中）
      if (resend) 'resend': true,
      if (_selectedModel != null) 'model': _selectedModel,
      // 推理等级：关闭不发；其余档位原样透传（off/low/medium/high/xhigh/max）
      if (_effortLevel != 'off' &&
          widget.api.modelSupportsEffort(_selectedModel ?? ''))
        'effort': _effortLevel,
      // v5 审计 P1-2/P1-22：闪电模式（父 agent 只做编排，活全部派给
      // 子代理）——后端 llm.dart 在 system 提示词注入「只编排不执行」指令。
      if (_lightningMode) 'lightning': true,
      // 联网搜索 / 角色卡（后端注入 system 提示词与搜索结果）
      'search': _searchEnabled,
      if (_activePersona != null) 'persona': _activePersona,
      // 附件（远程模式已真实上传到后端 uploads/，这里传存储名）
      if (attachmentNames.isNotEmpty) 'attachments': attachmentNames,
      // v1.3.0：调试器等级 → 工具调用提权（root → su -c）
      'debug_level':
          ((widget.api.configSnapshot['debugger'] ??
                      <String, dynamic>{})['level'] ??
                  'normal')
              .toString(),
      // v1.4.0：环境信息（提示词变量 {{battery_level}} 等）+ 工具可用性
      'env': _clientEnv(),
      'workspace_bound': _workspaceName != null,
      'terminal_ready': _terminalReady,
      // v1.4.8：终端模式（termux = AI 命令转发 Termux；builtin = 内置执行）
      // v1.4.12：Termux 未安装时自动降级内置终端——用户即使选了 Termux、
      // 环境不满足也不会让 AI 命令静默失败
      'terminal': _effectiveTerminalCfg(),
    }));
    if (_effectiveTerminalCfg()['downgraded_reason'] ==
        'termux_not_installed') {
      _snack(tr('Termux 未安装，AI 命令已改用内置终端执行'));
    }
    _scrollToBottom(force: true);
  }

  /// v1.4.12：实际生效的终端配置——mode=termux 但 Termux 未安装 →
  /// 降级 builtin（默认即内置；Termux 需要用户自行下载安装并开启
  /// allow-external-apps 才真正可用）
  Map<String, dynamic> _effectiveTerminalCfg() {
    final t = Map<String, dynamic>.from(
        (widget.api.configSnapshot['terminal'] ?? const {}) as Map);
    if ((t['mode'] ?? 'builtin') == 'termux') {
      final installed = _termuxInstalled;
      if (!installed) {
        t['mode'] = 'builtin';
        t['downgraded_reason'] = 'termux_not_installed';
      }
    }
    return t;
  }

  /// v1.4.0：客户端环境快照（提示词变量取值；电池电量等由原生通道提供）
  Map<String, dynamic> _clientEnv() {
    final now = DateTime.now();
    final tz = now.timeZoneName;
    return {
      'locale': Platform.localeName,
      'timezone': tz,
      'device_info': _deviceInfo ?? '',
      'battery_level': _batteryLevel ?? '',
      'system_version': _systemVersion ?? '',
      'nickname': 'user',
      'char': (_activePersona?['name'] ?? 'default').toString(),
    };
  }

  // ============ 待发送队列：自动连发 / 暂停 / 编辑 / 清除 ============

  /// 队列调度：空闲且在线 → 立即发送队首；断网/生成中 → 等待或暂停
  void _maybeSendNextQueued() {
    if (!mounted || _pendingQueue.isEmpty || _sending) return;
    // v1.4.11：会话隔离——队列条目属于入队时的会话；用户已切到别的会话
    // → 暂停补发（回原会话点「继续」手动触发），防止消息发错会话
    if (_streamConvId != null && _currentConvId != _streamConvId) {
      setState(() => _queuePaused = true);
      return;
    }
    if (!_backendOnline || !_wsConnected) {
      setState(() => _queuePaused = true);
      return;
    }
    final text = _pendingQueue.removeAt(0);
    if (_pendingQueue.isEmpty) _queuePaused = false;
    _sendText(text);
  }

  void _resumeQueue() {
    setState(() => _queuePaused = false);
    _maybeSendNextQueued();
  }

  /// 取出到输入框编辑（记住原位置：
  /// 点发送 → 放回原位；长按发送 → 插到第 1 位）
  void _queueEdit(int i) {
    setState(() {
      _inputCtrl.text = _pendingQueue.removeAt(i);
      _editingQueueIdx = i;
      if (_pendingQueue.isEmpty) _queuePaused = false;
    });
  }

  void _queueRemove(int i) {
    setState(() {
      _pendingQueue.removeAt(i);
      if (_pendingQueue.isEmpty) _queuePaused = false;
    });
  }

  /// 滚动到底部。[force]=用户刚发送消息，强制滚；
  /// 流式输出期间只在本来就在底部附近时跟随，避免把正在翻历史的用户拽走。
  void _scrollToBottom({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollCtrl.hasClients) return;
      final pos = _scrollCtrl.position;
      if (!force && pos.maxScrollExtent - pos.pixels > 120) return;
      _scrollCtrl.jumpTo(pos.maxScrollExtent);
    });
  }

  /// v1.4.13：无权限时弹出授权引导框，而不是只提示「未授权」
  Future<void> _askPermission(
      String title, String message, VoidCallback openSettings) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(title,
            style: TextStyle(fontSize: 15, color: AppC.fg)),
        content: Text(message,
            style:
                TextStyle(fontSize: 12.5, height: 1.5, color: AppC.fgSoft)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                openSettings();
              },
              child: Text(tr('去授权'))),
        ],
      ),
    );
  }

  /// v5 P1-8：内容搜索（防抖后执行）——后端 /api/messages/search 拉
  /// 命中消息的会话 id 集，写入 _contentMatchedIds 触发侧栏重过滤
  ///（标题∪内容混合命中）。失败静默保持 null（仅标题匹配，不伪造结果）。
  Future<void> _runContentSearch(String q) async {
    if (q != _drawerQuery.trim()) return; // 输入已变更：丢弃过期请求
    try {
      final hits = await widget.api.searchMessages(q);
      if (!mounted || q != _drawerQuery.trim()) return; // 过期丢弃
      final ids = <String>{};
      for (final h in hits) {
        if (h is Map) {
          final cid = (h['conversation_id'] ?? h['conv_id'] ?? '')
              .toString();
          if (cid.isNotEmpty) ids.add(cid);
        }
      }
      setState(() => _contentMatchedIds = ids);
    } catch (_) {
      // 后端不可达/超时：保持标题匹配（混合搜索是增强，不是依赖）
    }
  }
  void _snack(String msg, {bool warn = false}) {
    // v1.4.19：页面正在生成消息时不弹 toast（顶部 toast 会挡住消息生成
    // 框）——转为生成状态框下方的内联提示条：普通提示绿色、警告黄色，
    // 6 秒自动消失（验收反馈）
    if (_sending) {
      setState(() {
        _inlineNotices.removeWhere((n) => n['text'] == msg);
        _inlineNotices.add({'text': msg, 'warn': warn, 'at': DateTime.now()});
      });
      Timer(const Duration(seconds: 6), () {
        if (!mounted) return;
        setState(() {
          _inlineNotices.removeWhere((n) => n['text'] == msg);
        });
      });
      return;
    }
    TopToast.show(context, msg);
  }

  /// 累计用量达到设置页「Token统计 → 用量提醒阈值」时，顶部气泡提醒（每次启动一次）
  Future<void> _checkUsageWarn() async {
    if (_usageWarnShown) return;
    final cfgStats = (widget.api.configSnapshot['stats'] ?? const {}) as Map;
    final threshold = (cfgStats['warn_threshold'] as num?)?.toInt() ?? 0;
    if (threshold <= 0) return;
    final st = await widget.api.getStats();
    if (!mounted) return;
    final total = (st['total_tokens'] as num?)?.toInt() ?? 0;
    if (total >= threshold) {
      _usageWarnShown = true;
      _snack(trParams('用量提醒：累计已用 {p0} tokens（阈值 {p1}）', {'p0': total, 'p1': threshold}));
    }
  }

  bool get _isInputEmpty => _inputCtrl.text.trim().isEmpty;

  /// v1.4.29：原生能力真机探测（Kotlin `agn/native` 通道 → 后端归一化）。
  /// 通道缺失 / 无真机 / 任意异常 → 如实返回 needs_device，绝不伪造 available。
  Future<Map<String, dynamic>> _nativeProbeV29() async {
    List<Map<String, dynamic>> probes = const <Map<String, dynamic>>[];
    try {
      const ch = MethodChannel('agn/native');
      final r = await ch.invokeListMethod<dynamic>('probeAll');
      if (r != null) {
        probes = r
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {
      // 无原生通道（桌面 / 测试 / 未接线）——交给后端按空探测归一化。
      probes = const <Map<String, dynamic>>[];
    }
    try {
      return await widget.api.nativeProbeV29(probes);
    } catch (_) {
      return <String, dynamic>{
        'ok': false,
        'probes': const <Map<String, dynamic>>[],
        'count': 0,
        'all_need_device': true,
        'disclaimer': '本机无 Android 原生能力通道或后端未连接；系统级执行需真机 + 用户授权',
      };
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _drawerKey,
      drawer: _buildDrawer(),
      // 点输入框以外的任何空白 → 输入框失焦（防止返回键先弹输入法）
      // v1.2.1：behavior 改 deferToChild —— translucent 会吞掉边缘手势，
      // 导致抽屉「用滑的滑不出来」
      body: GestureDetector(
        onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
        behavior: HitTestBehavior.deferToChild,
        child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (widget.backendError != null && widget.backendError!.isNotEmpty)
              _buildBackendErrorBanner(),
            _buildTopBar(),
            if (widget.backendError == null && (!_backendOnline || !_wsConnected))
              _buildOfflineBanner(),
            Expanded(
              child: Stack(
                children: [
                  // v4 需求清单 13-D（第一百零五批）：聊天背景层。
                  // 位于消息列表之下；无背景 / 文件失效时返回 SizedBox.shrink()
                  // ——布局与改动前零差异（不占位、不遮挡）。
                  if (_chatBgFile != null)
                    Positioned.fill(child: _buildChatBgLayer()),
                  Positioned.fill(child: _buildMessageList()),
                  // 附件面板打开时：点击消息区任意位置关闭面板
                  if (_attachmentPanelOpen)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () =>
                            setState(() => _attachmentPanelOpen = false),
                        child: Container(color: Colors.black38),
                      ),
                    ),
                ],
              ),
            ),
            if (_multiSelect) _buildMultiSelectBar(),
// v4 目标系统（第 94 批）：目标卡片（聊天框上方置顶；无目标不占位，
            // 与该区域其他批插入点的排序由主会话验收合并时统一处理）。
            _buildGoalCard(),
            // v4 审计批（第 97 批）：子代理条（生成期间的 delegate 工具卡片）。
            // v5 审计 P2-2：生成结束不再立即消失——保留 4 秒窗口（条区显示
            // 条件 = 生成中 || 保留窗口内），用户能看清每个子代理的成败。
            if ((_generatingOrStreaming || _subAgentStripHoldUntil != null) &&
                _subAgentRuns.isNotEmpty)
              _buildSubAgentStrip(),
            _buildChatInput(),
          ],
        ),
        ),
      ),
    );
  }

  // ================= v4 目标系统（第 94 批） =================
  /// 当前会话的目标快照；无目标 → null（卡片不占位）。
  /// v5 P1-10：三态 → 五态（active/paused/blocked/done；cleared REST 归一
  /// none 不下发）。paused/blocked 是用户可控的暂停语义。
  Map<String, dynamic>? get _activeGoal {
    final g = _goalState;
    if (g == null) return null;
    final status = (g['status'] ?? '').toString();
    if (status != 'active' && status != 'paused' && status != 'blocked' &&
        status != 'done') {
      return null;
    }
    final text = (g['text'] ?? '').toString();
    if (text.isEmpty) return null;
    return g;
  }
  /// 拉取当前会话 goal（切会话 / done 后刷新用）；后端不可达时保持原状。
  Future<void> _refreshGoal() async {
    final id = _currentConvId;
    if (id == null || id.isEmpty) {
      if (mounted) setState(() => _goalState = null);
      _goalDoneTimer?.cancel();
      _goalDoneTimer = null;
      return;
    }
    try {
      final g = await widget.api.getGoal(id);
      if (!mounted) return;
      if (_currentConvId != id) return; // 切换竞态：丢弃过期响应
      setState(() => _goalState = g);
      _scheduleGoalDoneAutoClear();
    } catch (_) {
      // 未连接 / 嵌入模式不可用：保持现状，不伪造目标
    }
  }
  /// done 态 2 秒后自动清除（spec 定稿）；Timer 挂字段，dispose 取消。
  void _scheduleGoalDoneAutoClear() {
    _goalDoneTimer?.cancel();
    final g = _activeGoal;
    if (g == null || g['status'] != 'done') return;
    _goalDoneTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      if (_activeGoal == null || _activeGoal!['status'] != 'done') return;
      setState(() => _goalState = null);
    });
  }
  /// UI 统一入口：设定 / 替换目标（需先有会话；无会话先建再设）。
  Future<void> _applyGoalFromUi(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    try {
      var id = _currentConvId;
      if (id == null || id.isEmpty) {
        final conv = await widget.api.createConversation(tr('新对话'));
        if (!mounted) return;
        setState(() {
          _conversations.insert(0, conv);
          _currentConvId = conv.id;
          _currentConv = conv;
        });
        id = conv.id;
      }
      final g = await widget.api.setGoal(id, t);
      if (!mounted) return;
      setState(() => _goalState = g);
      _snack(trParams('已设定会话目标：{p0}', {'p0': t}));
    } catch (e) {
      if (mounted) _snack(trParams('目标设定失败: {p0}', {'p0': e}), warn: true);
    }
  }
  /// 完成目标（卡片 ✓ 按钮）。
  Future<void> _completeGoalFromUi() async {
    final id = _currentConvId;
    final g = _activeGoal;
    if (id == null || g == null) return;
    try {
      final r = await widget.api.completeGoal(id);
      if (!mounted) return;
      setState(() => _goalState = r);
      _scheduleGoalDoneAutoClear();
      _snack(tr('目标已完成'));
    } catch (e) {
      if (mounted) _snack(trParams('目标完成失败: {p0}', {'p0': e}), warn: true);
    }
  }
  /// v5 P1-10：目标暂停 / 恢复 / 标记阻塞（卡片按钮；服务端白名单校验，
  /// 非法迁移 409 → 如实提示）。
  Future<void> _transitionGoalFromUi(String to) async {
    final id = _currentConvId;
    final g = _activeGoal;
    if (id == null || g == null) return;
    try {
      final r = await widget.api.transitionGoal(id, to);
      if (!mounted) return;
      setState(() => _goalState = r);
      _snack(to == 'paused'
          ? tr('目标已暂停（续轮引擎停止，可随时恢复）')
          : to == 'active'
              ? tr('目标已恢复（续轮引擎重新可用）')
              : tr('目标已标记为阻塞'));
    } catch (e) {
      if (mounted) {
        _snack(trParams('目标状态切换失败: {p0}', {'p0': e}), warn: true);
      }
    }
  }
  /// 清除目标（卡片 × 按钮）。
  Future<void> _clearGoalFromUi() async {
    final id = _currentConvId;
    if (id == null) return;
    try {
      await widget.api.clearGoal(id);
      if (!mounted) return;
      _goalDoneTimer?.cancel();
      _goalDoneTimer = null;
      setState(() => _goalState = null);
    } catch (e) {
      if (mounted) _snack(trParams('目标清除失败: {p0}', {'p0': e}), warn: true);
    }
  }
  /// 卡片编辑按钮 / 裸 /goal：弹目标编辑对话框（空 = 取消；清空 = 删除目标）。
  Future<void> _editGoalDialog() async {
    final ctrl = TextEditingController(
        text: (_activeGoal?['text'] ?? '').toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('编辑目标'), style: const TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            labelText: tr('目标内容'),
            hintText: tr('如：完成目标系统第 94 批'),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('保存'))),
          // 有既有目标时提供删除（与「保存空文本」等价，入口更显式）
          if (_activeGoal != null)
            TextButton(
                style: TextButton.styleFrom(foregroundColor: AppC.err),
                onPressed: () => Navigator.pop(ctx, null),
                child: Text(tr('清除'))),
        ],
      ),
    );
    if (!mounted) return;
    if (ok == null) {
      await _clearGoalFromUi();
    } else if (ok) {
      final t = ctrl.text.trim();
      if (t.isEmpty) {
        await _clearGoalFromUi();
      } else {
        await _applyGoalFromUi(t);
      }
    }
  }
  /// 目标卡片：active 品牌色描边 / done 绿色（2 秒自动清除）/ paused 灰 /
  /// blocked 橙；无目标返回 SizedBox（不占位）。
  Widget _buildGoalCard() {
    final g = _activeGoal;
    if (g == null) return const SizedBox.shrink();
    final status = (g['status'] ?? 'active').toString();
    final isDone = status == 'done';
    final isPaused = status == 'paused';
    final isBlocked = status == 'blocked';
    final borderColor = isDone
        ? AppC.okStrong
        : isPaused
            ? AppC.fgSoft
            : isBlocked
                ? Colors.orange
                : Brand.primary;
    final iconColor = borderColor;
    // v5 P1-10：五态文案（active=进行中 / paused=已暂停 / blocked=被阻塞 /
    // done=已完成）。
    String label() {
      switch (status) {
        case 'done':
          return tr('目标已完成');
        case 'paused':
          return tr('目标已暂停');
        case 'blocked':
          return tr('目标被阻塞');
        default:
          return tr('当前目标');
      }
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppC.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor, width: 1.2),
      ),
      child: Row(
        children: [
          Icon(
              isDone
                  ? Icons.check_circle_outline
                  : isPaused
                      ? Icons.pause_circle_outlined
                      : isBlocked
                          ? Icons.block_outlined
                          : Icons.flag_outlined,
              size: 16,
              color: iconColor),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label(),
                  style: TextStyle(
                      fontSize: 10.5,
                      color: isDone ? AppC.okStrong : Brand.primary,
                      fontWeight: FontWeight.w600),
                ),
                Text(
                  (g['text'] ?? '').toString(),
                  style: TextStyle(fontSize: 12.5, color: AppC.fg),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          // 编辑按钮（五态均可改写目标）
          _goalIconBtn(Icons.edit_outlined, tr('编辑'), _editGoalDialog),
          // v5 P1-10：active 态显示暂停 ⏸；paused/blocked 态显示恢复 ▶
          if (status == 'active')
            _goalIconBtn(Icons.pause_outlined, tr('暂停目标'),
                () => _transitionGoalFromUi('paused')),
          if (isPaused || isBlocked)
            _goalIconBtn(Icons.play_arrow_outlined, tr('恢复目标'),
                () => _transitionGoalFromUi('active')),
          // 完成按钮 ✓（active 态）
          if (!isDone)
            _goalIconBtn(Icons.check, tr('完成目标'), _completeGoalFromUi),
          // 清除按钮 ×
          _goalIconBtn(Icons.close, tr('清除目标'), _clearGoalFromUi),
        ],
      ),
    );
  }
  /// 卡片小图标按钮（tooltip 带 l10n；点击带 400ms 防抖，防连点重复请求）。
  Widget _goalIconBtn(
      IconData icon, String tooltip, Future<void> Function() onTap) {
    var last = 0;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () {
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - last < 400) return;
          last = now;
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Icon(icon, size: 16, color: AppC.fg2),
        ),
      ),
    );
  }

  // === Backend Error Banner ===
  Widget _buildBackendErrorBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: const Color(0xFFD32F2F),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: Colors.white, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.backendError!,
              style: const TextStyle(color: Colors.white, fontSize: 12),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (widget.onRetryBackend != null) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: widget.onRetryBackend,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              child: Text(tr('重试'), style: TextStyle(fontSize: 13)),
            ),
          ],
        ],
      ),
    );
  }

  // ================================================================
  // Top Bar — 当前聊天名 + 模型/角色卡副标题 + 操作按钮组
  // ================================================================
  Widget _buildTopBar() {
    // 小字：模型 / 角色卡名（如 "GLM-5.3 / 角色卡名字123"）
    final subtitle = [
      if (_selectedModel != null) _selectedModel!,
      if (_activePersona != null) _activePersona!['name'] as String,
    ].join(' / ');

    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.menu, size: 22),
            visualDensity: VisualDensity.compact,
            // v1.2.1：先收起输入法再开抽屉（否则点击会重新弹出键盘）
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              _drawerKey.currentState?.openDrawer();
            },
            tooltip: tr('对话列表'),
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _currentConv?.title ?? tr('新对话'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.bold),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10, color: Colors.grey[500]),
                  ),
              ],
            ),
          ),
          // 新对话（新会话时禁用；长按=带内容新建会话）
          GestureDetector(
            onLongPress: _isNewSession ? null : _newChatCarryOver,
            child: IconButton(
              icon: Icon(Icons.add, size: 22,
                  color: _isNewSession ? Colors.grey[700] : null),
              visualDensity: VisualDensity.compact,
              onPressed: _newChat,
              tooltip: _isNewSession ? tr('当前已是新会话') : tr('新对话（长按带内容新建）'),
            ),
          ),
          // 工作区（从三条杠释放）
          IconButton(
            icon: const Icon(Icons.folder_outlined, size: 20),
            visualDensity: VisualDensity.compact,
            onPressed: () async {
              await Navigator.push(context, MaterialPageRoute(
                  builder: (_) => WorkspaceScreen(api: widget.api)));
              // v1.4.8：返回后把该对话的工作区绑定**记到当前对话**，
              // 下次切回自动恢复（每对话独立记忆）
              await _rememberConvWorkspace();
              unawaited(_refreshWorkspaceState());
            },
            tooltip: tr('工作区'),
          ),
          // 终端（从三条杠释放）
          IconButton(
            icon: const Icon(Icons.terminal_outlined, size: 20),
            visualDensity: VisualDensity.compact,
            onPressed: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => TerminalScreen(api: widget.api))),
            tooltip: tr('终端'),
          ),
          // API Key 管理（Key 池状态已移至模型按钮边缘色）
          IconButton(
            icon: const Icon(Icons.key_outlined, size: 20),
            visualDensity: VisualDensity.compact,
            // v1.4.2：直达完整网关控制台（旧 push 旧 API Keys 独立页，
            // 还要再点一次才能进带底部导航的完整页——验收反馈）
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => GatewayScreen(api: widget.api)),
            ),
            tooltip: tr('网关'),
          ),
          // 设置
          IconButton(
            icon: const Icon(Icons.settings_outlined, size: 20),
            visualDensity: VisualDensity.compact,
            onPressed: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => SettingsScreen(api: widget.api))),
            tooltip: tr('设置'),
          ),
          // v4（第九十九批）：TopBar 按钮收纳——保留工作区/终端/网关/设置四个
          // 直达按钮，其余（MCP/扩展/高级/工具测试器）收进「更多」弹出菜单，
          // 主界面顶部一排按钮过多的问题（主人 2026-11-28 指示）。
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_horiz, size: 20),
            tooltip: tr('更多功能'),
            onSelected: (v) {
              switch (v) {
                case 'mcp':
                  Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const McpScreen()));
                  break;
                case 'extras':
                  Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const ExtrasScreen()));
                  break;
                case 'advanced':
                  Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const AdvancedScreen()));
                  break;
                // v5 S-1：工具箱（Operit toolbox 七屏对标入口）
                case 'toolbox':
                  Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => ToolboxScreen(api: widget.api)));
                  break;
                case 'tester':
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ToolTesterScreen(
                        onRun: (tool, args) async {
                          final r = await widget.api.runToolV28(tool, args);
                          if (r['ok'] == false || r['success'] == false) {
                            return '执行失败：${r['output'] ?? r['error'] ?? '未知原因'}';
                          }
                          return (r['output'] ?? r['result'] ?? '').toString();
                        },
                      ),
                    ),
                  );
                  break;
              }
            },
            itemBuilder: (ctx) => [
              PopupMenuItem(
                value: 'mcp',
                child: Row(children: [
                  const Icon(Icons.hub_outlined, size: 18),
                  const SizedBox(width: 10),
                  Text(tr('MCP 配置')),
                ]),
              ),
              PopupMenuItem(
                value: 'extras',
                child: Row(children: [
                  const Icon(Icons.extension_outlined, size: 18),
                  const SizedBox(width: 10),
                  Text(tr('扩展功能')),
                ]),
              ),
              PopupMenuItem(
                value: 'advanced',
                child: Row(children: [
                  const Icon(Icons.tune_outlined, size: 18),
                  const SizedBox(width: 10),
                  Text(tr('高级设置')),
                ]),
              ),
              PopupMenuItem(
                value: 'tester',
                child: Row(children: [
                  const Icon(Icons.science_outlined, size: 18),
                  const SizedBox(width: 10),
                  Text(tr('工具测试器')),
                ]),
              ),
              // v5 S-1：工具箱入口（Operit toolbox 对标）
              PopupMenuItem(
                value: 'toolbox',
                child: Row(children: [
                  const Icon(Icons.apps_outlined, size: 18),
                  const SizedBox(width: 10),
                  Text(tr('工具箱')),
                ]),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Key 池状态色（挂在模型按钮边缘）：有可用=绿；仅冷却=黄；全异常=红
  Color get _keyPoolColor => keyPoolColor(widget.api.apiKeys);

  Widget _buildOfflineBanner() {
    // v1.2.0：横幅真实反映后端状态——内嵌启动失败显示红色原因，否则黄色重连中
    final embedErr = widget.api.embeddedError;
    final red = embedErr != null;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
      color: (red ? StatusColors.red : StatusColors.yellow).withOpacity(0.12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 12, height: 12,
            child: red
                ? Icon(Icons.error_outline, size: 14, color: StatusColors.red)
                : CircularProgressIndicator(
                    strokeWidth: 2, color: StatusColors.yellow),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              red
                  ? trParams('后端未连接（内嵌启动失败：{p0}）', {'p0': embedErr})
                  : tr('连接后端中 / 重连中…'),
              style: TextStyle(
                  fontSize: 12,
                  color: red ? StatusColors.red : StatusColors.yellow),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: _initData,
            style: TextButton.styleFrom(
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(tr('重试'), style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  // === Message List ===
  Widget _buildMessageList() {
    // v1.2.1：状态条已移到输入框上方；这里在消息下方挂失败红框
    // v1.4.19：生成中内联提示条（替代 toast）挂在红框上方
    if (_genError != null || _inlineNotices.isNotEmpty) {
      return Column(children: [
        Expanded(child: _buildMessageListView()),
        _buildInlineNotices(),
        _buildGenError(),
      ]);
    }
    return _buildMessageListView();
  }

  Widget _buildMessageListView() {
    if (_currentConv == null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.chat_bubble_outline, size: 56, color: Colors.grey[700]),
            const SizedBox(height: 12),
            Text(tr('选择一个对话或创建新对话'),
              style: TextStyle(fontSize: 13, color: Colors.grey[600])),
          ],
        ),
      );
    }

    // v1.4.0：分支视图（锚点之后的消息可切换为归档分支内容）
    final msgs = _displayMessages;
    // v1.2.1：发送后（即使在「正在连接」、还没有首块内容时）也要立刻显示
    // 助手头像 + 名字的待回复气泡
    final hasPending = _pendingText.isNotEmpty ||
        (_sending &&
            _genStatus != null &&
            _genStatus!.state != 'error' &&
            _genStatus!.state != 'idle');
    // v4 第 101 批：dual 模式在列表顶部插一条可切换提示条
    //（零侵入：不插时不改变既有 index 语义；chat / code 恒为 false）。
    final hintCount = _chatStyle.showSwitchHint ? 1 : 0;
    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: msgs.length + (hasPending ? 1 : 0) + hintCount,
      itemBuilder: (ctx, i) {
        if (hintCount == 1) {
          if (i == 0) return _buildDualModeHint();
          i -= 1;
        }
        if (i < msgs.length) return _buildMessageItem(msgs[i]);
        return _buildPendingItem();
      },
    );
  }

  /// v4 第 101 批：dual 模式提示条（现状渲染 + 一句可切换说明）。
  Widget _buildDualModeHint() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppC.card2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppC.border, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.info_outline, size: 13, color: AppC.fg3),
            const SizedBox(width: 6),
            Flexible(
              child: Text(tr(dualSwitchHintText),
                  style: TextStyle(fontSize: 10.5, color: AppC.fg3)),
            ),
          ],
        ),
      ),
    );
  }

  // ================================================================
  // 消息渲染 — v0.7.0：
  // - 用户消息：右对齐气泡（超长折叠，双击展开）+ 复制/重发/编辑 快捷按钮
  // - AI 消息：撑满屏宽；🤖 模型名 → 思考卡片（可折叠）→ 正文 →
  //   工具调用卡片 → 复制/重新生成 图标行（重新生成需二次确认）
  // - 长按 → 右键菜单；左滑 → 引用（阈值 80px，上下滑不触发）
  // ================================================================
  static const _collapseChars = 300;
  final Set<String> _expandedMsg = {};
  double _msgDragDx = 0;

  /// v5 P1-25：上下文摘要卡片（type='summary' 消息专属渲染）。
  /// 可折叠展开 + 长按编辑（PATCH persistMessage，不改消息结构）。
  Widget _buildSummaryCard(ChatMessage msg) {
    final cs = Theme.of(context).colorScheme;
    final expanded = _expandedMsg.contains(msg.id);
    final long = msg.content.length > _collapseChars;
    return GestureDetector(
      onLongPress: () => _editSummary(msg),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.5)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_awesome, size: 14, color: cs.primary),
                const SizedBox(width: 6),
                Text(tr('上下文摘要'),
                    style: TextStyle(
                        color: cs.outline,
                        fontSize: 12,
                        fontWeight: FontWeight.w600)),
                const Spacer(),
                if (long)
                  GestureDetector(
                    onTap: () => setState(() {
                      expanded
                          ? _expandedMsg.remove(msg.id)
                          : _expandedMsg.add(msg.id);
                    }),
                    child: Row(
                      children: [
                        Text(expanded ? tr('收起') : tr('展开'),
                            style:
                                TextStyle(color: cs.primary, fontSize: 12)),
                        Icon(expanded ? Icons.expand_less : Icons.expand_more,
                            size: 16, color: cs.primary),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              long && !expanded
                  ? '${msg.content.substring(0, _collapseChars)}…'
                  : msg.content,
              style: TextStyle(color: cs.onSurface, fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 4),
            Text(
              tr('长按可编辑'),
              style: TextStyle(color: cs.outline, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  /// v5 P1-25：编辑摘要（PATCH persistMessage 保存，不删旧重发）。
  Future<void> _editSummary(ChatMessage msg) async {
    final ctrl = TextEditingController(text: msg.content);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surfaceContainer,
        title: Text(tr('编辑摘要'), style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          maxLines: null,
          autofocus: true,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
              hintText: tr('保存后立即生效（只改摘要内容，对话其余部分不变）'),
              isDense: true),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child:
                  Text(tr('保存'), style: TextStyle(color: Brand.primary))),
        ],
      ),
    );
    if (ok != true) return;
    final newText = ctrl.text.trim();
    if (newText.isEmpty) {
      _snack(tr('内容为空，未修改'));
      return;
    }
    if (newText == msg.content) return;
    final conv = _currentConv;
    if (conv == null) return;
    final saved = await widget.api
        .persistMessage(conv.id, msg.id, {'content': newText});
    if (!mounted) return;
    if (!saved) {
      _snack(tr('保存失败（消息可能已删除）'));
      return;
    }
    // 本地同步替换（避免整页重拉）
    setState(() {
      final idx = conv.messages.indexWhere((m) => m.id == msg.id);
      if (idx >= 0) {
        conv.messages[idx] = ChatMessage.fromJson({
          ...conv.messages[idx].toPersistJson(),
          'content': newText,
          'type': 'summary',
        });
      }
    });
    _snack(tr('摘要已更新'));
  }

  Widget _buildMessageItem(ChatMessage msg) {
    final isUser = msg.role == 'user';
    final selected = _selectedMsgIds.contains(msg.id);
    // v5 P1-25：上下文摘要消息（后端 type='summary'）——专属摘要卡片
    // （不是普通气泡/普通消息；可长按编辑，走 PATCH persistMessage）。
    if (msg.type == 'summary') return _buildSummaryCard(msg);
    // v4 第 101 批：chat 模式强制气泡（微信/QQ 风格左右分列）；
    // code / dual 及 mode 缺失时走下面原有渲染（零变化）。
    final bubbleMode = _chatStyle.forcedBubble;
    return GestureDetector(
      onLongPressStart: _multiSelect ? null : (d) => _showMsgMenu(msg, d.globalPosition),
      onTap: _multiSelect
          ? () => setState(() {
                if (!_selectedMsgIds.add(msg.id)) {
                  _selectedMsgIds.remove(msg.id);
                }
              })
          : null,
      onHorizontalDragUpdate: _multiSelect ? null : (d) => _msgDragDx += d.delta.dx,
      onHorizontalDragEnd: _multiSelect
          ? null
          : (_) {
              // 左滑引用（类似 QQ）：向左拖超过 80px；上下滑动由列表滚动接管，不会误触
              if (_msgDragDx < -80) _quoteMessage(msg);
              _msgDragDx = 0;
            },
      child: Row(
        children: [
          if (_multiSelect)
            Padding(
              padding: const EdgeInsets.only(left: 4, right: 6),
              child: Icon(
                selected
                    ? Icons.check_circle
                    : Icons.radio_button_unchecked,
                size: 18,
                color: selected ? Brand.primary : Colors.grey[600],
              ),
            ),
          Expanded(
            child: _msgAnimation
                ? TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    builder: (ctx, t, child) => Opacity(
                      opacity: t.clamp(0.0, 1.0),
                      child: Transform.translate(
                        offset: Offset(0, 8 * (1 - t)),
                        child: child,
                      ),
                    ),
                    child:
                        bubbleMode
                            ? _buildChatModeBubble(msg, isUser: isUser)
                            : (isUser
                                ? _buildUserMessage(msg)
                                : _buildAiMessage(msg)),
                  )
                : (bubbleMode
                    ? _buildChatModeBubble(msg, isUser: isUser)
                    : (isUser ? _buildUserMessage(msg) : _buildAiMessage(msg))),
          ),
        ],
      ),
    );
  }

  // ---------- v4 第 101 批：chat 模式强制双气泡 ----------
  /// 微信 / QQ 风格左右分列气泡：
  /// - 用户：右侧品牌色气泡 + 右侧首字圆标（'我'）；
  /// - AI：左侧浅色（卡片色）气泡 + 左侧首字圆标（persona 名 / 'AGN'）；
  /// - 时间戳走气泡内左下/右下小字，仍尊重「显示消息时间戳」开关；
  /// - 思考块默认隐藏（设置键 chat_show_thinking 可开）；
  /// - 工具卡折叠为单行灰字「已使用工具 N 次」，点击展开原卡；
  /// - 长按菜单 / 左滑引用 / 多选手势由外层 GestureDetector 保留，与 mode 无关。
  Widget _buildChatModeBubble(ChatMessage msg, {required bool isUser}) {
    final personaL = (_activePersona?['name'] ?? '').toString();
    final label = isUser ? '我' : avatarLabel(personaL.isNotEmpty ? personaL : 'AGN');
    final avatar = _chatBubbleAvatar(label, isUser: isUser);
    final time = compactTimestamp(msg.timestamp);
    final bubble = Flexible(
      child: Container(
        padding: const EdgeInsets.fromLTRB(11, 8, 11, 7),
        decoration: BoxDecoration(
          // 用户：品牌色（主题色 14% 叠底，保证亮暗两套都可读）；
          // AI：卡片色 + 细边框，与「浅色气泡」语义一致。
          color: isUser
              ? Brand.primary.withValues(alpha: 0.16)
              : AppC.card2,
          borderRadius: BorderRadius.only(
            // v5 P2-15：chat 模式气泡圆角参数化——此前 14/4 写死，
            // 设置页「聊天气泡样式」三档对 chat 模式完全不生效（设置被架空）。
            // 现与 code 模式同一 _userBubbleRadius 三档（直角 4 / 尾巴 / 圆角 16），
            // 用户气泡近边角收窄、AI 气泡保持对角小角——尾巴档对齐 Operit 范式。
            topLeft: Radius.circular(isUser ? _chatUserNearRadius : 4),
            topRight: Radius.circular(isUser ? 4 : _chatUserNearRadius),
            bottomLeft: _chatBubbleRadius,
            bottomRight: _chatBubbleRadius,
          ),
          border: isUser ? null : Border.all(color: AppC.border, width: 0.8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isUser)
              _isCollapsed(msg)
                  ? GestureDetector(
                      onDoubleTap: () => _toggleExpand(msg),
                      child: Text(msg.content,
                          maxLines: 8,
                          overflow: TextOverflow.fade,
                          style: TextStyle(
                              fontSize: 14, height: 1.5, color: AppC.fg)),
                    )
                  : Text(msg.content,
                      style:
                          TextStyle(fontSize: 14, height: 1.5, color: AppC.fg))
            else
              _buildChatBubbleAiBody(msg),
            if (isUser && _isCollapsed(msg))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(tr('双击展开'),
                    style: TextStyle(fontSize: 10, color: Colors.grey[600])),
              ),
            if (time.isNotEmpty && _showTimestamp)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(time,
                    style: TextStyle(fontSize: 9.5, color: Colors.grey[600])),
              ),
          ],
        ),
      ),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      child: Row(
        mainAxisAlignment:
            isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: isUser
            ? [bubble, const SizedBox(width: 6), avatar]
            : [avatar, const SizedBox(width: 6), bubble],
      ),
    );
  }

  /// chat 模式 AI 气泡正文：思考块（受设置开关控制）+ 正文 + 折叠工具卡。
  Widget _buildChatBubbleAiBody(ChatMessage msg) {
    final showThinking = _chatShowThinking;
    final parts = msg.parts ?? const <Map<String, dynamic>>[];
    // 统计整条消息的工具调用数（parts 内 tool 块 + 旧格式 toolCalls）
    final toolCount = parts.where((p) => (p['kind'] ?? '') == 'tool').length +
        (msg.toolCalls?.length ?? 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 思考块：chat 模式默认隐藏（chat_show_thinking 可开）
        if (showThinking) ...[
          if (parts.isEmpty && (msg.thinking ?? '').isNotEmpty) ...[
            _ThinkingCard(text: msg.thinking!, thinkingMs: msg.thinkingMs),
            const SizedBox(height: 6),
          ],
          if (parts.isNotEmpty)
            ...parts
                .where((p) => (p['kind'] ?? '') == 'thinking')
                .map((p) => Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: _ThinkingCard(
                        text: (p['text'] ?? '').toString(),
                        thinkingMs: (p['ms'] as num?)?.toInt(),
                      ),
                    )),
        ],
        // 正文：parts 里的 text 块拼接；无 parts 走原 content
        if (parts.isNotEmpty)
          _md(parts
              .where((p) => (p['kind'] ?? 'text') == 'text')
              .map((p) => (p['text'] ?? '').toString())
              .join())
        else
          _md(msg.content),
        // 工具卡：折叠为单行灰字，点击展开原卡
        if (toolCount > 0) ...[
          const SizedBox(height: 6),
          _ChatToolSummary(
            count: toolCount,
            child: parts.isNotEmpty
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final p in parts)
                        if ((p['kind'] ?? '') == 'tool' && p['call'] is ToolCall)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: _ToolCallsCard(
                                calls: [p['call'] as ToolCall]),
                          ),
                    ],
                  )
                // 旧格式：工具卡独立渲染（正文已在上方单次渲染，不重复）
                : _ToolCallsCard(calls: msg.toolCalls ?? const []),
          ),
        ],
      ],
    );
  }

  /// 首字圆标头像（chat 模式）：用户用 '我'，AI 用 persona 名首字 / 'AGN'。
  Widget _chatBubbleAvatar(String label, {required bool isUser}) {
    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isUser ? _userBubbleColor.withValues(alpha: 0.22) : AppC.card2,
        shape: BoxShape.circle,
        border: isUser ? null : Border.all(color: AppC.border, width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: label.length > 1 ? 9.5 : 13,
          fontWeight: FontWeight.w700,
          color: isUser ? Brand.primaryDeep : AppC.fg2,
        ),
      ),
    );
  }

  bool _isCollapsed(ChatMessage msg) =>
      msg.content.length > _collapseChars && !_expandedMsg.contains(msg.id);

  void _toggleExpand(ChatMessage msg) {
    setState(() {
      if (!_expandedMsg.add(msg.id)) _expandedMsg.remove(msg.id);
    });
  }

  // ---------- 用户消息 ----------
  Widget _buildUserMessage(ChatMessage msg) {
    final collapsed = _isCollapsed(msg);
    final time = _msgTime(msg);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // 气泡尾巴样式：左下角小三角
              if (_bubbleStyle == '气泡尾巴')
                Padding(
                  padding: const EdgeInsets.only(right: 2, bottom: 0),
                  child: CustomPaint(
                    size: const Size(8, 10),
                    painter: _BubbleTailPainter(
                        color: _userBubbleColor.withValues(alpha: 0.14),
                        flip: false),
                  ),
                ),
              Flexible(
                child: GestureDetector(
                  onDoubleTap: msg.content.length > _collapseChars
                      ? () => _toggleExpand(msg)
                      : null,
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _userBubbleColor.withValues(alpha: 0.14),
                      borderRadius: _userBubbleRadius,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          msg.content,
                          maxLines: collapsed ? 8 : null,
                          overflow: collapsed ? TextOverflow.fade : null,
                          style: TextStyle(
                              fontSize: 14, height: 1.5, color: AppC.fg),
                        ),
                        if (collapsed)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(tr('双击展开'),
                                style: TextStyle(
                                    fontSize: 10, color: Colors.grey[600])),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          // v1.4.22：附件显示在这条用户消息下方（不是输入框上方）。
          // 数据链路（发送 → 后端 appendUserTurn 落库 → fromJson）早已通，
          // 此前缺的只是渲染层这一块，导致 v1.4.17 反馈一直没闭环。
          if (msg.attachments != null && msg.attachments!.isNotEmpty)
            _buildMessageAttachments(msg.attachments!),
          // 时间戳（设置页开关真实生效）
          if (_showTimestamp && time.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3, right: 2),
              child: Text(time,
                  style:
                      TextStyle(fontSize: 9.5, color: Colors.grey[600])),
            ),
          // 快捷操作：复制 / 重发 / 编辑（v1.4.0：重发产生分支，锚点消息带切换器）
          Row(mainAxisSize: MainAxisSize.min, children: [
            _miniAction(Icons.copy_all_outlined, tr('复制'), () {
              Clipboard.setData(ClipboardData(text: msg.content));
              _snack(tr('已复制'));
            }),
            _miniAction(Icons.replay_outlined, tr('重发（分支）'),
                () => _resendMessage(msg)),
            _miniAction(Icons.edit_outlined, tr('编辑'),
                () => _editMessage(msg)),
            _buildBranchSwitch(msg),
          ]),
        ],
      ),
    );
  }

  // ---------- v1.4.22：用户消息下方的附件 ----------
  Widget _buildMessageAttachments(List<String> stored) {
    return Padding(
      padding: const EdgeInsets.only(top: 5, right: 2, bottom: 2),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 6,
        runSpacing: 5,
        children: [for (final s in stored) _messageAttachmentChip(s)],
      ),
    );
  }

  Widget _messageAttachmentChip(String stored) {
    final name = attachmentDisplayName(stored);
    final isImage = attachmentIsImage(name);
    return InkWell(
      onTap: () {
        _previewStoredAttachment(stored);
      },
      borderRadius: BorderRadius.circular(7),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 220),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: AppC.card2,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: AppC.border, width: 0.7),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(isImage ? Icons.image_outlined : Icons.attach_file,
              size: 13, color: Brand.secondary),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 175),
            child: Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: AppC.fgSoft)),
          ),
        ]),
      ),
    );
  }

  /// 点击历史消息附件：图片读原始字节预览，文本读前 4KB，其余如实提示。
  Future<void> _previewStoredAttachment(String stored) async {
    final name = attachmentDisplayName(stored);
    final isImage = attachmentIsImage(name);
    List<int>? bytes;
    String? textPreview;
    if (widget.api.useRemote) {
      bytes = await widget.api.attachmentBytes(stored);
      if (!isImage && bytes != null && !bytes.contains(0)) {
        try {
          textPreview = utf8.decode(
              bytes.length > 4000 ? bytes.sublist(0, 4000) : bytes,
              allowMalformed: true);
        } catch (_) {}
      }
    }
    if (!mounted) return;
    final imageBytes =
        (isImage && bytes != null) ? Uint8List.fromList(bytes) : null;
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: AppC.card,
        insetPadding: const EdgeInsets.all(16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(isImage ? Icons.image_outlined : Icons.attach_file,
                    size: 16, color: Brand.secondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppC.fg)),
                ),
                IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => Navigator.of(ctx).pop()),
              ]),
              const SizedBox(height: 8),
              if (imageBytes != null)
                ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(ctx).size.height * 0.6),
                  child: InteractiveViewer(
                      child: Image.memory(imageBytes, fit: BoxFit.contain)),
                )
              else if (textPreview != null && textPreview.isNotEmpty)
                Container(
                  constraints: const BoxConstraints(maxHeight: 360),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                      color: AppC.card2,
                      borderRadius: BorderRadius.circular(8)),
                  child: SingleChildScrollView(
                    child: SelectableText(textPreview,
                        style: TextStyle(
                            fontSize: 11,
                            color: AppC.fgMono,
                            fontFamily: 'monospace')),
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(tr('该附件暂不支持预览或已不在服务端'),
                      style:
                          TextStyle(fontSize: 12, color: Colors.grey[500])),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------- AI 消息（撑满屏宽）----------
  Widget _buildAiMessage(ChatMessage msg) {
    // v1.4.8：AI 回复不折叠（折叠只针对用户超长消息，验收反馈）
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 模型名行（🤖 商汤/gpt-5.2）+ 分支切换
          Row(
            children: [
              _buildAvatar(false),
              const SizedBox(width: 8),
              Text(
                _selectedModel != null
                    ? widget.api.modelLabel(_selectedModel!)
                    : 'AGN',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppC.fg2),
              ),
              const Spacer(),
              _buildBranchSwitch(msg),
            ],
          ),
          const SizedBox(height: 8),
          // v1.4.34 审计 R5：中断恢复提示——后端启动时从 stream_journal
          // 恢复出的半成品消息（interrupted: true），灰框提示已保留的内容
          // 因上次生成中途中断（退出 App/系统回收/崩溃），非错误、可继续。
          if (msg.interrupted) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.grey[850] ?? Colors.black26,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.history_toggle_off,
                      size: 13, color: Colors.grey[400]),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      tr('上次生成中途中断，已保留已生成的部分内容'),
                      style:
                          TextStyle(fontSize: 10.5, color: Colors.grey[400]),
                    ),
                  ),
                ],
              ),
            ),
          ],
          // v1.4.12：新格式消息（带有序内容块）按序渲染——思考/正文/工具
          // 严格按生成顺序排列，多块不覆盖；旧格式消息走原渲染路径
          if ((msg.parts ?? const []).isNotEmpty)
            ..._streamPartWidgets(msg.parts!)
          else ...[
            // 思考卡片（可折叠）
            if ((msg.thinking ?? '').isNotEmpty) ...[
              _ThinkingCard(text: msg.thinking!, thinkingMs: msg.thinkingMs),
              const SizedBox(height: 8),
            ],
            // 正文（v1.4.0：工具卡片按调用位置插入正文流中，而不是全部堆在末尾）
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              child: _buildContentWithTools(msg, false),
            ),
          ],
          // 底部操作：复制 / 重新生成（二次确认）
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _miniAction(Icons.copy_all_outlined, tr('复制'), () {
                Clipboard.setData(ClipboardData(text: msg.content));
                _snack(tr('已复制'));
              }),
              _miniAction(Icons.refresh, tr('重新生成'),
                  () => _confirmRegenerate(msg)),
            ],
          ),
          if (msg.usage != null) _buildNerdLine(msg.usage!),
          // 时间戳（设置页开关真实生效）
          if (_showTimestamp && _msgTime(msg).isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_msgTime(msg),
                  style:
                      TextStyle(fontSize: 9.5, color: Colors.grey[600])),
            ),
        ],
      ),
    );
  }

  /// v1.4.0：分支切换器（‹ i/n ›）——锚点消息有归档分支时显示。
  /// v1.4.5：显示"版本"字样（消息多版本语义：重发/编辑产生的
  /// 每个分支 = 消息的一个版本，‹ › 逐版本切换查看）
  Widget _buildBranchSwitch(ChatMessage msg) {
    final total = (msg.branchSnapshots?.length ?? 0) + 1;
    if (total < 2) return const SizedBox.shrink();
    final cur = (_altViewIdx[msg.id] ?? 0) + 1;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text(trParams('版本 {p0}/{p1}', {'p0': cur, 'p1': total}),
          style: TextStyle(fontSize: 10.5, color: Colors.grey[500])),
      GestureDetector(
        onTap: () => _switchAlt(msg, -1),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child:
              Icon(Icons.chevron_left, size: 16, color: Colors.grey[500]),
        ),
      ),
      GestureDetector(
        onTap: () => _switchAlt(msg, 1),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child:
              Icon(Icons.chevron_right, size: 16, color: Colors.grey[500]),
        ),
      ),
    ]);
  }

  /// v1.4.8：AI 正文 Markdown 渲染（标题/表格/代码块/列表，验收反馈）。
  Widget _md(String text) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    final cfg = _renderConfig;
    // v1.4.30 §4.2-21：渲染配置**前端真生效**（此前仅后端下发 / REST 写入）。
    // 含围栏代码块 / <think> / 行首引用 / $$ 公式时走 ConfigurableContentView：
    // 行号、折叠、引用高亮、字号、思考尾部、mermaid、latex 七个键在渲染层
    // 全部真实生效；纯文本仍走原 GptMarkdown（仅按 fontScale 缩放字号），
    // 保证既有 Markdown 体验零回归（G4）。
    final enhanced = text.contains('```') ||
        text.toLowerCase().contains('<think') ||
        RegExp(r'^\s*>', multiLine: true).hasMatch(text) ||
        text.contains(r'$$');
    if (enhanced) {
      return ConfigurableContentView(text: text, config: cfg);
    }
    return GptMarkdown(
      text,
      style: TextStyle(
          fontSize: 14 * cfg.fontScale, height: 1.55, color: AppC.fg),
    );
  }

  /// v1.4.0：正文 + 工具卡片按 at 位置穿插渲染。
  /// v1.4.8：同一插入位置（同一轮）的多个工具调用**合并为一张卡**；
  /// 正文走 Markdown 渲染。
  Widget _buildContentWithTools(ChatMessage msg, bool collapsed) {
    final tools = msg.toolCalls ?? const <ToolCall>[];
    if (tools.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _md(msg.content),
          if (collapsed)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(tr('双击展开全部'),
                  style:
                      TextStyle(fontSize: 10, color: Colors.grey[600])),
            ),
        ],
      );
    }
    // 按 at 排序并**按插入位置分组合并**：content[0:at1] 卡1(×n) content[at1:at2] 卡2 ...
    final sorted = [...tools]
      ..sort((a, b) => (a.at ?? 0).compareTo(b.at ?? 0));
    final groups = <List<ToolCall>>[];
    for (final t in sorted) {
      final at = t.at ?? msg.content.length;
      if (groups.isNotEmpty &&
          (groups.last.last.at ?? msg.content.length) == at) {
        groups.last.add(t);
      } else {
        groups.add([t]);
      }
    }
    final parts = <Widget>[];
    var cursor = 0;
    for (final g in groups) {
      final at = (g.first.at ?? msg.content.length).clamp(0, msg.content.length);
      if (at > cursor) {
        parts.add(_md(msg.content.substring(cursor, at)));
      }
      parts.add(_ToolCallsCard(calls: g));
      cursor = at;
    }
    if (cursor < msg.content.length) {
      parts.add(_md(msg.content.substring(cursor)));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final p in parts) ...[p, const SizedBox(height: 8)],
        if (collapsed)
          Text(tr('双击展开全部'),
              style: TextStyle(fontSize: 10, color: Colors.grey[600])),
      ],
    );
  }

  Widget _buildNerdLine(TokenUsage usage) {
    final color = Brand.secondary.withOpacity(0.55);
    // v1.4.9：用时 + token 速度（服务端实测 duration_ms/tokens_per_second）
    final String timePart;
    if (usage.durationMs != null && usage.durationMs! > 0) {
      final s = usage.durationMs! / 1000;
      timePart = s >= 100 ? '${s.round()}s' : '${s.toStringAsFixed(1)}s';
    } else {
      timePart = '—';
    }
    final String speedPart;
    if (usage.tokensPerSecond != null && usage.tokensPerSecond! > 0) {
      final tps = usage.tokensPerSecond!;
      speedPart = tps >= 100 ? '${tps.round()}' : tps.toStringAsFixed(1);
    } else {
      speedPart = '—';
    }
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.arrow_upward, size: 12, color: color),
          const SizedBox(width: 3),
          Text('${usage.promptTokens} tokens',
              style: TextStyle(fontSize: 11, color: color)),
          const SizedBox(width: 10),
          Icon(Icons.arrow_downward, size: 12, color: color),
          const SizedBox(width: 3),
          Text('${usage.completionTokens} tokens',
              style: TextStyle(fontSize: 11, color: color)),
          const SizedBox(width: 10),
          Icon(Icons.av_timer_outlined, size: 12, color: color),
          const SizedBox(width: 3),
          Text(timePart, style: TextStyle(fontSize: 11, color: color)),
          const SizedBox(width: 10),
          Icon(Icons.speed_outlined, size: 12, color: color),
          const SizedBox(width: 3),
          Text('$speedPart tok/s',
              style: TextStyle(fontSize: 11, color: color)),
        ],
      ),
    );
  }

  Widget _miniAction(IconData icon, String tip, VoidCallback onTap) {
    return IconButton(
      icon: Icon(icon, size: 15),
      color: Colors.grey[500],
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 30),
      tooltip: tip,
      onPressed: onTap,
    );
  }

  Widget _buildAvatar(bool isUser) {
    if (isUser) {
      return Container(
        width: 28, height: 28,
        decoration: BoxDecoration(
          color: Brand.primary.withOpacity(0.2),
          shape: BoxShape.circle,
        ),
        child: Icon(Icons.person, size: 16, color: Brand.primary),
      );
    }
    // AI 头像：v1.4.34 审计 R3：相册头像优先；emoji 分支已删（角色卡无
    // 头像时回退默认品牌图标）
    final pa = (_activePersona?['avatar'] ?? '') as String;
    if (pa.isNotEmpty && widget.api.dataDirPath != null) {
      final f = File('${widget.api.dataDirPath}/avatars/$pa');
      if (f.existsSync()) {
        return Container(
          width: 28, height: 28,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(8)),
          child: Image.file(f, fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => _defaultAiAvatar()),
        );
      }
    }
    return _defaultAiAvatar();
  }

  Widget _defaultAiAvatar() {
    // v1.4.13：按模型名自动匹配品牌图标（gpt→OpenAI / claude→Claude /
    // gemini→Gemini / deepseek→DeepSeek …），未命中回退首字母方块，
    // 不再一律显示机器人图标。
    return ModelIcon(name: _selectedModel ?? 'AGN', size: 28);
  }

  /// v4 第 101 批：chat 模式的流式待回复气泡（左侧，与历史 AI 气泡同构）。
  /// 复用 [_streamPartWidgets] 的时序块语义，但思考块受设置开关控制、
  /// 工具块统一折叠为单行灰字（流式过程中不逐条铺开原卡）。
  Widget _buildChatPendingBubble() {
    final personaL = (_activePersona?['name'] ?? '').toString();
    final label = avatarLabel(personaL.isNotEmpty ? personaL : 'AGN');
    final avatar = _chatBubbleAvatar(label, isUser: false);
    // 按设置过滤思考块（复制而非原地改，避免污染 _streamParts 状态）
    final items = _chatShowThinking
        ? _streamParts
        : _streamParts.where((p) => (p['kind'] ?? '') != 'thinking').toList();
    final toolCount =
        items.where((p) => (p['kind'] ?? '') == 'tool').length;
    // 无工具块时直接铺时序块；有工具块时把工具块收进折叠摘要
    final Widget body;
    if (toolCount == 0) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: _streamPartWidgets(items,
            live: true, lastThinkingMs: _pendingThinkingMs),
      );
    } else {
      final nonTool = items
          .where((p) => (p['kind'] ?? '') != 'tool')
          .toList();
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ..._streamPartWidgets(nonTool,
              live: true, lastThinkingMs: _pendingThinkingMs),
          _ChatToolSummary(
            count: toolCount,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final p in items)
                  if ((p['kind'] ?? '') == 'tool' && p['call'] is ToolCall)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child:
                          _ToolCallsCard(calls: [p['call'] as ToolCall]),
                    ),
              ],
            ),
          ),
        ],
      );
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          avatar,
          const SizedBox(width: 6),
          Flexible(
            child: Container(
              padding: const EdgeInsets.fromLTRB(11, 8, 11, 7),
              decoration: BoxDecoration(
                color: AppC.card2,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(4),
                  topRight: Radius.circular(14),
                  bottomLeft: Radius.circular(14),
                  bottomRight: Radius.circular(14),
                ),
                border: Border.all(color: AppC.border, width: 0.8),
              ),
              child: body,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPendingItem() {
    // v4 第 101 批：chat 模式下流式待回复同样走左侧气泡
    //（思考块按 chat_show_thinking 隐藏，工具块折叠为单行灰字）。
    if (_chatStyle.forcedBubble) return _buildChatPendingBubble();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildAvatar(false),
              const SizedBox(width: 8),
              Text(_selectedModel != null
                      ? widget.api.modelLabel(_selectedModel!)
                      : 'AGN',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppC.fg2)),
            ],
          ),
          const SizedBox(height: 8),
          // v1.4.12：流式内容全部走时序块渲染（思考/正文/工具各自独立成块、
          // 按到达顺序排列——多个思考块、工具卡不再互相覆盖）
          ..._streamPartWidgets(_streamParts,
              live: true, lastThinkingMs: _pendingThinkingMs),
        ],
      ),
    );
  }

  /// v1.4.18：按生成顺序**逐块穿插渲染**——思考卡、正文段、工具卡严格按
  /// parts 时间序排列（连续同类块合并为一段）：思考→正文→工具→思考→正文…
  /// 思考穿插在正文之间，不再全部堆进单个「过程」折叠卡（验收反馈：
  /// 「应该思考-显示正文-调用工具-思考-…穿插在正文里，不是都显示在一起」）。
  /// - 连续 thinking 合并为一个思考卡（末块无 ms 且 live 时显示计时动画）；
  /// - 连续 text 合并为一段 Markdown（避免高速流式逐 delta 渲染卡顿）；
  /// - tool 块渲染为独立工具卡（_ToolCallsCard），自然落在正文段之间。
  List<Widget> _streamPartWidgets(List<Map<String, dynamic>> items,
      {bool live = false, int? lastThinkingMs}) {
    final widgets = <Widget>[];
    var sawAny = false;
    var i = 0;
    final lastIdx = items.length - 1;
    while (i < items.length) {
      final kind = (items[i]['kind'] ?? 'text').toString();
      if (kind == 'thinking') {
        // 收集连续思考块 → 一个思考卡
        final buf = StringBuffer();
        int? ms;
        var isLive = false;
        while (i < items.length &&
            (items[i]['kind'] ?? 'text').toString() == 'thinking') {
          final t = (items[i]['text'] ?? '').toString();
          if (t.trim().isNotEmpty) {
            buf.write(t);
            if (items[i]['ms'] != null) {
              ms = (items[i]['ms'] as num).toInt();
              isLive = false;
            } else if (live) {
              // 无 ms 的思考块 = 仍在生成（仅流式；历史消息 ms 均已定格）
              isLive = i == lastIdx;
            }
          }
          i++;
        }
        if (buf.toString().trim().isNotEmpty) {
          widgets.add(_ThinkingCard(
              text: buf.toString(), thinkingMs: ms, live: isLive));
          widgets.add(const SizedBox(height: 8));
          sawAny = true;
        }
      } else if (kind == 'tool') {
        final c = items[i]['call'];
        if (c is ToolCall) {
          widgets.add(_ToolCallsCard(calls: [c]));
          widgets.add(const SizedBox(height: 8));
          sawAny = true;
        }
        i++;
      } else if (kind == 'confirm') {
        // v3 审计 §7.5（第七十三批）：授权卡气泡块（三按钮 + 30s 倒计时）。
        final s = items[i]['state'];
        if (s is ConfirmCardState) {
          widgets.add(_ConfirmCard(
            state: s,
            onDecide: (choice) => _answerConfirmRequest(s, choice),
          ));
          widgets.add(const SizedBox(height: 8));
          sawAny = true;
        }
        i++;
      } else {
        // 收集连续正文块 → 一段 Markdown
        final buf = StringBuffer();
        while (i < items.length &&
            (items[i]['kind'] ?? 'text').toString() == 'text') {
          buf.write((items[i]['text'] ?? '').toString());
          i++;
        }
        if (buf.toString().trim().isNotEmpty) {
          widgets.add(_md(buf.toString()));
          widgets.add(const SizedBox(height: 8));
          sawAny = true;
        }
      }
    }
    if (!sawAny && live) {
      // 尚无任何内容：只有一个极简 loading，不再显示浅色背景对话框
      widgets.add(const Padding(
        padding: EdgeInsets.symmetric(vertical: 4),
        child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2)),
      ));
    }
    return widgets;
  }

  /// 服务端 parts（JSON）→ 本地渲染格式（tool.call 转 ToolCall，保留 ms）
  List<Map<String, dynamic>> _convertServerParts(List<dynamic> raw) => [
        for (final p in raw)
          if (p is Map)
            {
              'kind': (p['kind'] ?? 'text').toString(),
              'text': (p['text'] ?? '').toString(),
              // v1.4.13：逐块思考时长（「已思考 x 秒」历史也能显示）
              if (p['ms'] != null) 'ms': (p['ms'] as num).toInt(),
              if (p['call'] is Map)
                'call': ToolCall.fromJson(
                    Map<String, dynamic>.from(p['call'] as Map)),
            }
      ];

  // ============ 消息操作 ============
  /// v1.4.0：重发 = 真分支。
  /// 该消息保留、其后所有消息归档为分支 → 重新发送该消息生成新回复；
  /// 该消息出现 ‹ i/n › 切换器（新回复为主分支，归档内容为分支 2..n）。
  /// v1.4.5 修复：
  /// 1. 归档**立即挂载到锚点并 persistMessage 落库**——旧实现延迟到 done 后
  ///    _selectConv 挂载，生成失败（error 而非 done）时归档丢失，
  ///    表现为"重发后没有 ‹ › 切换器"；
  /// 2. 重发走 resend 模式——本地不再新建一条重复的 user 消息（旧实现
  ///    重发后消息变两条），后端也跳过用户消息落库。
  Future<void> _resendMessage(ChatMessage msg) async {
    if (_sending) {
      setState(() => _pendingQueue.add(msg.content));
      _snack(tr('已加入待发送队列'));
      return;
    }
    final conv = _currentConv;
    if (conv == null) return;
    final idx = conv.messages.indexWhere((m) => m.id == msg.id);
    if (idx < 0) return;
    // 该消息之后的所有消息归档（含跨分支内容）
    final archived = conv.messages.sublist(idx + 1).toList();
    for (final m in archived) {
      await widget.api.deleteMessage(conv.id, m.id);
    }
    setState(() {
      conv.messages.removeRange(idx + 1, conv.messages.length);
      if (archived.isNotEmpty) {
        msg.branchSnapshots ??= [];
        msg.branchSnapshots!.add([...archived]);
        _altViewIdx[msg.id] = 0; // 显示主分支（新回复占位）
        // 立即落库：服务端保存分支，失败也不影响本会话内切换
        unawaited(widget.api.persistMessage(conv.id, msg.id, {
          'branch_snapshots': [
            for (final b in msg.branchSnapshots!)
              [for (final m in b) m.toPersistJson()],
          ],
        }));
      }
    });
    await _sendText(msg.content, resend: true);
    _snack(tr('已从该消息重新生成（旧内容归档为分支，可用 ‹ › 切换查看）'));
  }

  /// v1.4.0：编辑 = 弹窗修改文字 → 该消息及其后全部归档为分支 → 重发修正后
  /// 的文字（原附件随消息重传，文件已在服务端 uploads/ 无需重新选择）。
  /// 编辑后的新消息挂归档分支（新消息 id 由服务端生成，分支为内存级显示）。
  Future<void> _editMessage(ChatMessage msg) async {
    if (_sending) {
      _snack(tr('正在生成中，请先停止或稍候'));
      return;
    }
    final ctrl = TextEditingController(text: msg.content);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surfaceContainer,
        title: Text(tr('编辑消息'), style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          maxLines: null,
          autofocus: true,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
              hintText: tr('修改后保存，此消息及之后的内容会被替换（旧内容保留为分支）'),
              isDense: true),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('保存并重发'),
                  style: TextStyle(color: Brand.primary))),
        ],
      ),
    );
    if (ok != true) return;
    final newText = ctrl.text.trim();
    if (newText.isEmpty) {
      _snack(tr('内容为空，未修改'));
      return;
    }
    // v1.4.5：去掉"内容未变化"检测（验收：编辑并重发不检测内容有没有变化，
    // 内容相同也允许重发）
    final conv = _currentConv;
    if (conv == null) return;
    final idx = conv.messages.indexWhere((m) => m.id == msg.id);
    if (idx < 0) return;
    // 该消息及其后所有消息归档为分支（含原消息旧内容）
    final archived = conv.messages.sublist(idx).toList();
    for (final m in archived) {
      await widget.api.deleteMessage(conv.id, m.id);
    }
    setState(() {
      conv.messages.removeRange(idx, conv.messages.length);
      _pendingEditBranch = archived;
    });
    // 原附件随消息重传（存储名不变，文件已在服务端 uploads/）
    final atts = msg.attachments ?? const <String>[];
    setState(() {
      _attachments
        ..clear()
        ..addAll([
          for (final a in atts)
            _Attachment(
                name: a,
                icon: Icons.insert_drive_file_outlined,
                storedName: a),
        ]);
    });
    await _sendText(newText);
  }

  void _quoteMessage(ChatMessage msg) {
    final c = msg.content.replaceAll('\n', ' ');
    final quote = c.length > 60 ? '${c.substring(0, 60)}…' : c;
    final quoted = '「$quote」\n';
    _inputCtrl.text = '$quoted${_inputCtrl.text}';
    _inputCtrl.selection = TextSelection.collapsed(offset: quoted.length);
    _snack(tr('已引用该消息'));
  }

  /// v1.4.0：重新生成 = 真分支。旧回复及其后消息归档为分支，
  /// 重新发送触发该回复的用户消息；锚点 user 消息出现 ‹ i/n ›。
  /// v1.4.5：归档立即挂载+落库（同 _resendMessage），且走 resend 模式
  /// （不再新建重复的 user 消息）。
  Future<void> _confirmRegenerate(ChatMessage msg) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).colorScheme.surfaceContainer,
        title: Text(tr('重新生成这条回复？'), style: TextStyle(fontSize: 15)),
        content: Text(tr('该回复及其后的内容会归档为分支，并基于原问题重新生成（可用 ‹ › 切换查看）。'),
            style: TextStyle(fontSize: 12, color: Colors.grey)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('重新生成'),
                style: TextStyle(color: Brand.primary)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final conv = _currentConv;
    if (conv == null) return;
    final idx = conv.messages.indexWhere((m) => m.id == msg.id);
    if (idx < 0) return;
    // 找到触发该回复的用户消息（向前找最近一条 user）
    int? userIdx;
    for (var i = idx - 1; i >= 0; i--) {
      if (conv.messages[i].role == 'user') {
        userIdx = i;
        break;
      }
    }
    if (userIdx == null) {
      _snack(tr('找不到对应的提问，无法重新生成'));
      return;
    }
    final userText = conv.messages[userIdx].content;
    // 该回复及其后所有消息归档为分支（锚点 = 触发它的 user 消息）
    final archived = conv.messages.sublist(idx).toList();
    for (final m in archived) {
      await widget.api.deleteMessage(conv.id, m.id);
    }
    setState(() {
      conv.messages.removeRange(idx, conv.messages.length);
      final anchor = conv.messages[userIdx!];
      anchor.branchSnapshots ??= [];
      anchor.branchSnapshots!.add([...archived]);
      _altViewIdx[anchor.id] = 0;
      unawaited(widget.api.persistMessage(conv.id, anchor.id, {
        'branch_snapshots': [
          for (final b in anchor.branchSnapshots!)
            [for (final m in b) m.toPersistJson()],
        ],
      }));
    });
    await _sendText(userText, resend: true);
    _snack(tr('已重新生成（旧回复归档为分支，可用 ‹ › 切换）'));
  }

  // ============ v4 需求清单 12-A（第九十二批）：语音（长按说话 + 朗读） ============
  /// 订阅语音通道事件（ASR partial/final + TTS 完成回调）。
  void _ensureVoiceSubscription() {
    _voiceSub ??= VoiceChannel.events.listen((ev) {
      if (!mounted) return;
      final method = (ev['__method'] ?? '') as String;
      if (method == 'onAsrPartial') {
        // partial 结果：实时显示在输入栏 hint（识别中的语音预览）。
        _lastAsrPartial = (ev['text'] ?? '') as String;
        if (_asrSession) setState(() {});
      } else if (method == 'onAsrFinal') {
        final text = (ev['text'] ?? '') as String;
        if (!_asrSession) return;
        _asrSession = false;
        _listening = false;
        setState(() {
          if (text.trim().isNotEmpty) {
            // 追加到输入框已有内容后（微信风格：语音填入输入框待确认）。
            final cur = _inputCtrl.text;
            _inputCtrl.text =
                cur.isEmpty ? text : '$cur$text'.replaceAll(RegExp(r'\s+$'), '');
            _inputCtrl.selection = TextSelection.fromPosition(
                TextPosition(offset: _inputCtrl.text.length));
          }
        });
      } else if (method == 'onAsrError') {
        if (!_asrSession) return;
        _asrSession = false;
        _listening = false;
        setState(() {});
        _snack(tr('语音识别失败：') + ((ev['message'] ?? '') as String),
            warn: true);
      } else if (method == 'onAsrReady') {
        // 引擎就绪（识别即将开始）。
        if (_asrSession) setState(() {});
      } else if (method == 'onTtsDone') {
        // v5 审计 P1-3：朗读完成事件（Kotlin UtteranceProgressListener
        // onDone/onStop/onError 三合一推送）——事件驱动清 SnackBar，
        // 替代 _pollTtsDone 2 秒轮询（最长滞后 2s + 10 分钟空转）。
        if (!_ttsActive) return;
        _ttsActive = false;
        if (mounted) {
          setState(() {});
          ScaffoldMessenger.of(context).clearSnackBars();
        }
      } else if (method == 'onTtsStart') {
        // 朗读开始（引擎已接手 utterance）。
        if (_ttsActive) setState(() {});
      }
    });
  }

  String _lastAsrPartial = '';

  /// 长按说话开始：请求权限 → asrStart；失败如实提示。
  Future<void> _startVoiceInput() async {
    _ensureVoiceSubscription();
    // 先确认运行时权限（既有先例：MainActivity requestPermission）。
    final granted =
        await SystemChannel.requestAndroidPermission('microphone');
    if (!mounted) return;
    if (!granted) {
      _snack(tr('需要麦克风权限才能语音输入'), warn: true);
      return;
    }
    // v5 审计 P1-5：识别语言跟随设置（config.voice.lang，默认 zh-CN）。
    final vs = normalizeVoiceSettings(
        widget.api.configSnapshot['voice']);
    // v5 审计 P0-5：Provider 决策 + 如实降级——sherpa 模型缺失/云 Key
    // 缺失时回退系统引擎并提示（不硬撑；决策链可离线单测）。
    final (asrProvider, fallbackReason) = _resolveAsrProvider(vs);
    if (fallbackReason != null) {
      if (fallbackReason == 'sherpa_model_missing') {
        _snack(tr('本地离线模型未下载，已回退系统引擎（模型目录：Download/sherpa）'));
      } else if (fallbackReason == 'asr_key_missing') {
        _snack(tr('云识别 Key 缺失，已回退系统引擎'));
      }
    }
    final r = await VoiceChannel.asrStart(vs.lang);
    if (!mounted) return;
    if (r['ok'] != true) {
      _snack(tr('语音识别不可用：') + ((r['error'] ?? '') as String),
          warn: true);
      return;
    }
    setState(() {
      _listening = true;
      _asrSession = true;
      _lastAsrPartial = '';
    });
  }

  /// 长按说话结束（松手）：asrStop 取 final 结果（由 onAsrFinal 事件填入）。
  Future<void> _endVoiceInput() async {
    if (!_asrSession) return;
    final r = await VoiceChannel.asrStop();
    if (!mounted) return;
    if (r['ok'] != true) {
      // stop 失败：取消识别，如实提示。
      _asrSession = false;
      _listening = false;
      setState(() {});
      _snack(tr('语音识别不可用：') + ((r['error'] ?? '') as String),
          warn: true);
      return;
    }
    // final 结果由 onAsrFinal 事件到达后填入输入框；超时兜底 3.5s。
    // v5 审计 P2-5：超时不再静默吞结果——有 partial 时落框（识别引擎
    // 已听到内容但 final 迟到），无 partial 时提示「识别超时请重试」，
    // 绝不再无声重置。
    Timer(const Duration(milliseconds: 3500), () {
      if (!mounted || !_asrSession) return;
      _asrSession = false;
      _listening = false;
      final partial = _lastAsrPartial.trim();
      setState(() {
        if (partial.isNotEmpty) {
          // final 迟到但 partial 有内容：按 partial 落框（内容不丢）。
          final cur = _inputCtrl.text;
          _inputCtrl.text =
              cur.isEmpty ? partial : '$cur$partial'.replaceAll(RegExp(r'\s+$'), '');
          _inputCtrl.selection = TextSelection.fromPosition(
              TextPosition(offset: _inputCtrl.text.length));
          _lastAsrPartial = '';
        }
      });
      if (partial.isNotEmpty) {
        _snack(tr('识别超时，已填入识别中的部分结果'));
      } else {
        _snack(tr('识别超时，请重试'), warn: true);
      }
    });
  }

    /// v5 审计 P0-5：sherpa 模型搜索目录（按序探测；files 沙盒 → 公共
  /// Download → 应用 files/sherpa 子目录；dsh-go 下载管线同源落位）。
  static const List<String> kSherpaSearchDirs = <String>[
    '/storage/emulated/0/Android/data/com.zaxver.agn_app/files/sherpa',
    '/storage/emulated/0/Download/sherpa',
    '/storage/emulated/0/Download',
  ];
/// v5 审计 P0-5：ASR Provider 决策 + 如实降级链（纯决策，可测）。
  /// 返回 (provider, fallbackReason)：
  /// - sherpa：模型目录四文件齐全时选中（断网可用）；
  /// - dashscope/volcengine：Key 池有可用 Key 时选中；
  /// - 任一不满足 → system + 原因（调用方提示后走系统引擎，不硬撑）。
  (String, String?) _resolveAsrProvider(VoiceSettings vs) {
    if (vs.asrProvider == 'sherpa') {
      // 本地离线档：模型目录检测（dsh-go 同款四文件）。
      final dir = detectSherpaModelDir(kSherpaSearchDirs,
          fileExists: (p) => File(p).existsSync());
      if (dir != null) return ('sherpa', null);
      return ('system', 'sherpa_model_missing');
    }
    if (vs.asrProvider == 'dashscope' || vs.asrProvider == 'volcengine') {
      final has = widget.api.apiKeys.any((k) =>
          k.prov == vs.asrProvider &&
          k.status == 'available' &&
          k.realKey.isNotEmpty);
      if (has) return (vs.asrProvider, null);
      return ('system', 'asr_key_missing');
    }
    return (vs.asrProvider, null);
  }
  /// 消息菜单「朗读」：Markdown 剥离 → TTS 播放；SnackBar 可中断。
  Future<void> _speakMessage(ChatMessage msg) async {
    final text = stripMarkdownForSpeech(msg.content);
    if (text.isEmpty) {
      _snack(tr('该消息没有可朗读的文本'));
      return;
    }
    _ensureVoiceSubscription();
    final vs =
        normalizeVoiceSettings(widget.api.configSnapshot['voice']);
    if (vs.ttsProvider != 'system') {
      // 云 Provider：失败（含 Key 缺失）→ 降级系统引擎继续读。
      final ok = await _speakCloudTts(text, vs);
      if (ok) {
        setState(() => _ttsActive = true);
        _showSpeakingSnackBar();
        _pollTtsDone();
        return;
      }
    }
    final r = await VoiceChannel.ttsSpeak(text,
        lang: vs.lang, rate: vs.rate, pitch: vs.pitch);
    if (!mounted) return;
    if (r['ok'] != true) {
      _snack(tr('朗读不可用：') + ((r['error'] ?? '') as String), warn: true);
      return;
    }
    setState(() => _ttsActive = true);
    _showSpeakingSnackBar();
    _pollTtsDone();
  }
  /// 「正在朗读… 点击停止」SnackBar（系统/云端朗读共用）。
  void _showSpeakingSnackBar() {
    final snackBar = SnackBar(
      content: Text(tr('正在朗读… 点击停止')),
      duration: const Duration(days: 1),
      action: SnackBarAction(
        label: tr('停止'),
        onPressed: _stopSpeaking,
      ),
    );
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(snackBar);
  }

  /// v5 审计 P0-4：云 TTS 执行（Provider 分派 + 失败降级系统引擎）。
  /// 返回 true = 云端朗读已发起（含降级成功的情形），false = 全部失败
  /// （调用方 _speakMessage 走原路提示）。
  Future<bool> _speakCloudTts(String text, VoiceSettings vs) async {
    // Key 池预检：找该 Provider 的可用 Key（status available + realKey
    // 非空；没 Key → 如实报 unavailable，不硬撑）。
    final keys = widget.api.apiKeys;
    ApiKeyInfo? key;
    for (final k in keys) {
      if (k.prov == vs.ttsProvider &&
          k.status == 'available' &&
          k.realKey.isNotEmpty) {
        key = k;
        break;
      }
    }
    if (key == null) {
      _snack(tr('云朗读不可用：未找到该 Provider 的可用 Key，已回退系统引擎'));
      return false; // 调用方降级系统引擎（P0-5 fallback 链第一环）
    }
    // 请求构造（voice_providers.dart 纯函数层）。
    final (url, body, headers) = _buildTtsRequest(vs, key.realKey, text);
    final fetch = await CloudVoiceChannel.ttsFetch(
        url: url, body: body, headers: headers);
    if (!mounted) return true;
    if (fetch['ok'] != true) {
      // 下载失败 → 如实提示 + 降级系统引擎（P0-5）。
      _snack(tr('云朗读下载失败：') + ((fetch['error'] ?? '') as String), warn: true);
      return false;
    }
    final play = await CloudVoiceChannel.ttsPlay(fetch['path'] as String);
    if (!mounted) return true;
    if (play['ok'] != true) {
      _snack(tr('云朗读播放失败：') + ((play['error'] ?? '') as String), warn: true);
      return false;
    }
    return true;
  }

  /// 云 TTS 请求三元组（url / JSON body / headers）——按 vs.ttsProvider
  /// 分派到 voice_providers.dart 的请求构造类（openai/qwen/minimax）。
  (String, String, Map<String, String>) _buildTtsRequest(
      VoiceSettings vs, String apiKey, String text) {
    switch (vs.ttsProvider) {
      case 'openai':
        final r = OpenAiTtsRequest(
            baseUrl: 'https://api.openai.com/v1', apiKey: apiKey, text: text);
        return (r.url(), jsonEncode(r.body()), r.headers());
      case 'qwen':
        final r = QwenTtsRequest(apiKey: apiKey, text: text);
        return (r.url(), jsonEncode(r.body()), r.headers());
      case 'minimax':
        final r = MinimaxTtsRequest(apiKey: apiKey, text: text);
        // MiniMax：JSON 响应里 hex 音频 → 解析后落盘播放（两段式）。
        return (r.url(), jsonEncode(r.body()), r.headers());
      default:
        // 未知 Provider：绝不硬撑，返回空（调用方按失败处理）。
        return ('', '', const <String, String>{});
    }
  }

  /// v5 审计 P1-4：回复完成自动朗读（开关 config.voice.auto_read）。
  /// 关（默认）时零行为；开启时朗读本轮回复正文（同一份剥离管线），
  /// 失败静默（自动朗读不弹打扰提示——用户开开关即知情）。
  Future<void> _autoSpeakReply(String bodyText) async {
    final vs =
        normalizeVoiceSettings(widget.api.configSnapshot['voice']);
    if (!vs.autoRead) return;
    final text = stripMarkdownForSpeech(bodyText);
    if (text.isEmpty) return;
    await VoiceChannel.ttsSpeak(text,
        lang: vs.lang, rate: vs.rate, pitch: vs.pitch);
  }

  /// 停止朗读（SnackBar 按钮 / 新朗读打断旧朗读）。
  Future<void> _stopSpeaking() async {
    await VoiceChannel.ttsStop();
    await CloudVoiceChannel.ttsStop(); // 云端播放也一并停（幂等）
    if (!mounted) return;
    setState(() => _ttsActive = false);
    ScaffoldMessenger.of(context).clearSnackBars();
  }

  /// TTS 完成兜底扫描：主检测为 onTtsDone 事件（见
  /// _ensureVoiceSubscription，v5 审计 P1-3 改事件驱动）。
  /// 本兜底从 2s 轮询放宽到 30s 一次，仅在事件丢失（onTtsDone
  /// 未到达，如引擎异常）时收尾 SnackBar；最多 20 次（10 分钟防泄漏）。
  void _pollTtsDone() {
    Future<void>(() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(seconds: 30));
        if (!mounted || !_ttsActive) return;
        final st = await VoiceChannel.ttsStatus();
        if (!mounted) return;
        if (st['ok'] == true && st['speaking'] != true) {
          await _stopSpeaking();
          return;
        }
      }
    });
  }

  /// v5 P1-27：插件消息菜单项（GET /api/plugins/msgmenu 注册表）。
  /// 拉取失败静默保持硬编码基础菜单（后端旧版无端点不致命）。
  List<Map<String, dynamic>> _pluginMenuEntries =
      <Map<String, dynamic>>[];
  bool _pluginMenuLoaded = false;
  Future<void> _loadPluginMenuEntries() async {
    if (_pluginMenuLoaded) return;
    try {
      final r = await widget.api.pluginMsgMenu();
      final entries = r['entries'] is List ? r['entries'] as List : const [];
      final list = <Map<String, dynamic>>[
        for (final e in entries)
          if (e is Map) Map<String, dynamic>.from(e),
      ];
      _pluginMenuEntries = list;
    } catch (_) {
      _pluginMenuEntries = <Map<String, dynamic>>[];
    }
    _pluginMenuLoaded = true;
  }
  /// v5 P1-27：执行插件消息菜单项——pluginInvoke(pkg, tool=id,
  /// args={message: 消息文本})。结果以 SnackBar 如实展示（插件可返回
  /// 任意 JSON，不吞错不伪造）。
  Future<void> _runPluginMsgAction(
      Map<String, dynamic> entry, ChatMessage msg) async {
    final pkg = entry['pkg']?.toString() ?? '';
    final id = entry['id']?.toString() ?? '';
    final label = entry['label']?.toString() ?? id;
    if (pkg.isEmpty || id.isEmpty) return;
    _snack('${tr('执行中…')}：$label');
    try {
      final r = await widget.api.pluginInvoke(
          pkg, id, <String, dynamic>{
        'message': msg.content,
        'role': msg.role,
        'messageId': msg.id,
      });
      if (!mounted) return;
      if (r['ok'] == true) {
        final out = r['result']?.toString();
        _snack(out == null || out.isEmpty ? '$label OK' : out);
      } else {
        _snack('${tr('插件执行失败')}：${r['error'] ?? r['stage'] ?? '未知错误'}');
      }
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('插件执行失败')}：$e');
    }
  }
  /// 长按消息 → 右键菜单（经典风格）
  void _showMsgMenu(ChatMessage msg, Offset pos) {
    final isUser = msg.role == 'user';
    final items = <(String, String)>[
      ('copy', tr('复制')),
      if (isUser) ('resend', tr('重发')) else ('regen', tr('重新生成')),
      ('edit', tr('编辑')),
      ('rollback', isUser ? tr('回滚到此处') : tr('回滚到此')),
      ('delete', tr('删除')),
      ('branch', tr('创建分支')),
      ('summary', tr('生成总结')),
      ('multiselect', tr('多选')),
      if (!isUser) ('quote', tr('引用')),
      // v3 报告 B8（第六十批）：消息收藏（跨会话收藏 + 备注，REST 已有）。
      ('favorite', tr('收藏')),
      // v4 需求清单 12-A（第九十二批）：消息朗读（系统 TTS）。
      ('speak', tr('朗读')),
      // v5 P1-28：WebView Markdown 预览（rikkahub mark.html 移植）。
      ('preview', tr('Markdown 预览')),
    ];
    showMenu(
      context: context,
      position: RelativeRect.fromLTRB(
          pos.dx, pos.dy, MediaQuery.of(context).size.width - pos.dx,
          MediaQuery.of(context).size.height - pos.dy),
      color: AppC.sheet,
      items: [
        for (final it in items)
          PopupMenuItem(
            value: it.$1,
            height: 40,
            child: Text(
              it.$2,
              style: TextStyle(
                  fontSize: 13,
                  color: it.$1 == 'delete'
                      ? AppC.err
                      : AppC.fg),
            ),
          ),
        // v5 P1-27：插件贡献的 msgmenu 项（注册表动态合并；拉取失败或
        // 无插件时静默为空，基础菜单不受影响）。
        for (final e in _pluginMenuEntries)
          PopupMenuItem<Map<String, dynamic>>(
            value: e,
            height: 40,
            child: Text(
              e['label']?.toString() ?? '',
              style: TextStyle(fontSize: 13, color: AppC.fg),
            ),
          ),
      ],
    ).then((action) {
      if (!mounted || action == null) return;
      // 插件项（Map value）优先分流，再走基础菜单字符串 value。
      if (action is Map) {
        _runPluginMsgAction(
            Map<String, dynamic>.from(action), msg);
        return;
      }
      switch (action) {
        case 'copy':
          Clipboard.setData(ClipboardData(text: msg.content));
          _snack(tr('已复制'));
        case 'resend':
          _resendMessage(msg);
        case 'regen':
          _confirmRegenerate(msg);
        case 'edit':
          _editMessage(msg);
        case 'quote':
          _quoteMessage(msg);
        case 'rollback':
          _rollbackTo(msg);
        case 'delete':
          _deleteMessage(msg);
        case 'branch':
          _branchFromMessage(msg);
        case 'summary':
          _summarizeConversation(msg);
        case 'multiselect':
          setState(() {
            _multiSelect = true;
            _selectedMsgIds.clear();
          });
        case 'favorite':
          // v3 报告 B8（第六十批）：跨会话收藏（幂等，已收藏时如实提示）。
          _favoriteMessage(msg);
        case 'speak':
          // v4 需求清单 12-A（第九十二批）：消息朗读（系统 TTS）。
          _speakMessage(msg);
        case 'preview':
          // v5 P1-28：WebView Markdown 预览（rikkahub mark.html 移植）。
          Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => MarkdownPreviewScreen(
                      markdown: _plainTextOf(msg))));
      }
    });
  }

  /// v5 P1-28：预览取纯文本（parts 有序块取 text 块拼接，兜底 msg.content）。
  String _plainTextOf(ChatMessage msg) {
    if (msg.parts == null || msg.parts!.isEmpty) return msg.content;
    final sb = StringBuffer();
    for (final p in msg.parts!) {
      if (p['kind'] == 'text' && p['text'] is String) {
        sb.writeln(p['text']);
      }
    }
    final t = sb.toString().trim();
    return t.isEmpty ? msg.content : t;
  }

  /// v3 报告 B8（第六十批）：收藏消息（跨会话）。
  Future<void> _favoriteMessage(ChatMessage msg) async {
    final conv = _currentConv;
    if (conv == null) {
      _snack(tr('当前无会话，无法收藏'));
      return;
    }
    final r = await widget.api.addMessageFavorite(conv.id, msg.id);
    if (!mounted) return;
    if (!r.ok) {
      _snack(tr('收藏失败（服务端未就绪或消息已删除）'));
      return;
    }
    _snack(r.already ? tr('已在收藏夹中') : tr('已收藏'));
  }

  /// 回滚到某条消息：删除该消息之后的全部消息（本地 + 服务端同步）
  Future<void> _rollbackTo(ChatMessage msg) async {
    final conv = _currentConv;
    if (conv == null) return;
    final idx = conv.messages.indexWhere((m) => m.id == msg.id);
    if (idx < 0) return;
    final after = conv.messages.sublist(idx + 1);
    for (final m in after) {
      await widget.api.deleteMessage(conv.id, m.id);
    }
    setState(() => conv.messages.removeRange(idx + 1, conv.messages.length));
    _snack(tr('已回滚，此消息之后的内容已删除'));
  }

  /// 创建分支：从该消息处分叉，复制前序消息到新会话并打开。
  /// v3 B7（第六十一批）：改走后端 REST fork——附件文件本体随 fork 复制
  /// （删源附件后分支引用不失效）；此前前端逐条 appendMessage 旁路
  /// 丢附件引用+丢工具调用+慢（N 次请求）。
  Future<void> _branchFromMessage(ChatMessage msg) async {
    final conv = _currentConv;
    if (conv == null) return;
    final idx = conv.messages.indexWhere((m) => m.id == msg.id);
    if (idx < 0) return;
    try {
      final branch = await widget.api.forkConversation(conv.id, msg.id);
      if (!mounted) return;
      setState(() {
        _conversations.insert(0, branch);
        _currentConvId = branch.id;
        _currentConv = branch;
        _pendingText = '';
      });
      final copied =
          branch.messages.take(idx + 1).where((m) => m.attachments != null && m.attachments!.isNotEmpty).length;
      _snack(trParams('已创建分支（含前 {p0} 条消息）', {'p0': branch.messages.length}) +
          (copied > 0 ? trParams('（附件已复制 {p0} 个）', {'p0': copied}) : ''));
    } catch (e) {
      if (mounted) _snack(trParams('创建分支失败: {p0}', {'p0': e}));
    }
  }

  /// 生成总结：提取本会话要点写入记忆库（真实落库）
  Future<void> _summarizeConversation(ChatMessage msg) async {
    final conv = _currentConv;
    if (conv == null || conv.messages.isEmpty) {
      _snack(tr('会话为空，无法总结'));
      return;
    }
    final points = <String>[];
    for (final m in conv.messages) {
      if (m.role != 'user') continue;
      final c = m.content.trim();
      if (c.isEmpty) continue;
      points.add(c.length > 40 ? '${c.substring(0, 40)}…' : c);
      if (points.length >= 6) break;
    }
    final content = trParams('【对话总结】会话「{p0}」', {'p0': conv.title}) +
        trParams('（共 {p0} 条）：\n{p1}', {'p0': conv.messages.length, 'p1': points.join('\n')});
    final ok = await widget.api.addMemory(content, source: tr('对话总结'));
    _snack(ok ? tr('已生成总结并存入记忆库') : tr('总结保存失败（后端未连接）'));
  }

  /// 多选模式：批量复制 / 删除所选消息
  Widget _buildMultiSelectBar() {
    final n = _selectedMsgIds.length;
    return Container(
      color: AppC.card2,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          Text(trParams('已选 {p0} 条', {'p0': n}),
              style: TextStyle(fontSize: 12, color: AppC.fgSoft)),
          const Spacer(),
          TextButton(
            onPressed: n == 0
                ? null
                : () {
                    final conv = _currentConv;
                    if (conv == null) return;
                    final picked = conv.messages
                        .where((m) => _selectedMsgIds.contains(m.id))
                        .toList();
                    if (picked.isEmpty) return;
                    Clipboard.setData(ClipboardData(
                        text: picked.map((m) => m.content).join('\n\n———\n\n')));
                    _snack(trParams('已复制 {p0} 条消息', {'p0': n}));
                  },
            child: Text(tr('复制所选'), style: TextStyle(fontSize: 12)),
          ),
          TextButton(
            onPressed: n == 0 ? null : () => _deleteSelectedMessages(),
            child: Text(tr('删除所选'),
                style: TextStyle(fontSize: 12, color: AppC.err)),
          ),
          TextButton(
            onPressed: () => setState(() {
              _multiSelect = false;
              _selectedMsgIds.clear();
            }),
            child: Text(tr('取消'), style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteSelectedMessages() async {
    final conv = _currentConv;
    if (conv == null) return;
    final ids = _selectedMsgIds.toList();
    for (final id in ids) {
      await widget.api.deleteMessage(conv.id, id);
    }
    setState(() {
      conv.messages.removeWhere((m) => ids.contains(m.id));
      _selectedMsgIds.clear();
      if (_selectedMsgIds.isEmpty) _multiSelect = false;
    });
    _snack(trParams('已删除 {p0} 条消息', {'p0': ids.length}));
  }

  void _deleteMessage(ChatMessage msg) {
    if (_currentConvId == null) return;
    widget.api.deleteMessage(_currentConvId!, msg.id);
    setState(() => _currentConv!.messages.removeWhere((m) => m.id == msg.id));
    _snack(tr('已删除'));
  }

  // ================================================================
  /// v1.2.1：生成状态条（输入框上方那一小块）。
  /// 文案：正在连接... → 正在接收回复 → 正在生成总结...；
  /// Key 冷却重试 = 黄色「重试中…[i/n]（已试 x/y 个 Key）」；
  /// 网络重试 = 红色「重试中[i/5]」。转圈持续到会话结束或出错。
  Widget _buildGenStatusBar() {
    final s = _genStatus;
    if (s == null || s.state == 'error' || s.state == 'idle') {
      return const SizedBox.shrink();
    }
    final retrying = s.state == 'retrying' || s.state == 'network';
    final isNet = s.retryKind == 'net';
    final color = retrying
        ? (isNet ? AppC.errStrong : Color(0xFFFFC107))
        : Colors.grey[400]!;
    final text = switch (s.state) {
      'connecting' => tr('正在连接...'),
      'summary' => tr('正在生成总结...'),
      'searching' => tr('正在联网搜索…'),
      _ => s.message ?? tr('正在接收回复'),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 2, color: color),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: color),
            ),
          ),
        ],
      ),
    );
  }

  /// v1.4.19：生成中的内联提示条（替代 toast，绿=普通 / 黄=警告）
  Widget _buildInlineNotices() {
    if (_inlineNotices.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final n in _inlineNotices)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 4),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            color: (n['warn'] as bool? ?? false)
                ? const Color(0xFF4D3B12)
                : const Color(0xFF12351E),
            child: Row(
              children: [
                Icon(
                  (n['warn'] as bool? ?? false)
                      ? Icons.warning_amber_rounded
                      : Icons.check_circle_outline,
                  size: 14,
                  color: (n['warn'] as bool? ?? false)
                      ? const Color(0xFFF2C94C)
                      : const Color(0xFF6FCF97),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text((n['text'] ?? '').toString(),
                      style: TextStyle(
                          fontSize: 11.5,
                          height: 1.35,
                          color: (n['warn'] as bool? ?? false)
                              ? const Color(0xFFF2C94C)
                              : const Color(0xFF9BE3B0))),
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// v1.2.1：生成失败红框（消息下方，挤满屏幕宽度）
  Widget _buildGenError() {
    final err = _genError;
    if (err == null) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      color: const Color(0xFFB3261E),
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 16, color: Colors.white),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(tr('消息生成失败'),
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white)),
                const SizedBox(height: 2),
                Text(err,
                    style: const TextStyle(
                        fontSize: 11.5, color: Color(0xFFFFE0E0), height: 1.4)),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16, color: Colors.white),
            tooltip: tr('关闭'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            onPressed: () => setState(() => _genError = null),
          ),
        ],
      ),
    );
  }

  // ================= v4 审计批（第 97 批）：子代理条 =================
  /// 聊天框上方子代理条：生成期间的 delegate_agent / delegate_parallel
  /// 工具运行卡片（一子代理一卡片），超出高度纵向滚动（对齐待发送附件条
  /// 先例：maxHeight 约束 + ListView.builder + shrinkWrap）。点击卡片弹
  /// 详情（角色 / 任务描述 / 所用工具 / 进度 / 输出全文）。
  Widget _buildSubAgentStrip() {
    final runs = sortSubAgentRuns(_subAgentRuns);
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 0),
      constraints: const BoxConstraints(maxHeight: kSubAgentStripMaxH),
      child: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 2),
        itemCount: runs.length,
        itemBuilder: (ctx, i) => _buildSubAgentCard(ctx, runs[i]),
      ),
    );
  }

  Widget _buildSubAgentCard(BuildContext context, SubAgentRun run) {
    final spec = _specOfAgent(run.agentId);
    final label = spec != null
        ? subAgentDisplayName(spec)
        : (run.agentId.isNotEmpty ? run.agentId : tr('自动匹配'));
    final icon = subAgentStatusIcon(run.status);
    final colorName = subAgentStatusColor(run.status);
    final color = colorName == 'green'
        ? StatusColors.green
        : colorName == 'red'
            ? StatusColors.red
            : Brand.primary;
    final leading = icon == 'spinner'
        ? const SizedBox(
            width: 15,
            height: 15,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(icon == 'check' ? Icons.check_circle : Icons.cancel,
            size: 15, color: color);
    return InkWell(
      onTap: () => showSubAgentDetailSheet(context, run: run, spec: spec),
      child: Container(
        height: kSubAgentCardH,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            leading,
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppC.fg)),
                  const SizedBox(height: 2),
                  Text(run.task,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: AppC.fgSoft)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 注册表匹配：agent_id 精确 → name 精确 → null（自动匹配/多目标）。
  Map<String, dynamic>? _specOfAgent(String agentId) {
    final id = agentId.trim();
    if (id.isEmpty) return null;
    for (final s in _agentSpecs) {
      if ((s['id'] ?? '').toString() == id) return s;
    }
    for (final s in _agentSpecs) {
      if ((s['name'] ?? '').toString() == id) return s;
    }
    return null;
  }

  /// 子代理运行记录 → 状态色（绿=完成 / 红=失败 / 主题色=运行中）。
  Color _runStatusColor(SubAgentRun run) {
    final name = subAgentStatusColor(run.status);
    if (name == 'green') return StatusColors.green;
    if (name == 'red') return StatusColors.red;
    return Brand.primary;
  }

  /// 生成开始时拉一次 /api/agents 注册表（详情页角色/工具列表数据源）。
  /// 失败静默（详情页如实显示「自动匹配」，注册表缺失不阻塞主流程）。
  void _loadAgentSpecs() {
    unawaited(() async {
      try {
        final d = await widget.api.listSubAgents();
        final list = d['agents'];
        if (!mounted || list is! List) return;
        setState(() => _agentSpecs =
            list.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList());
      } catch (_) {
        // 后端不可达 / 未注册：详情页走 agentId 文本路径，如实展示。
      }
    }());
  }

  Widget _buildChatInput() {
    final showStop = _sending && _isInputEmpty;

    return SafeArea(
      top: false,
      child: Container(
        color: Colors.black,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // —— v1.2.1：生成状态条（输入框上方，转圈 + 文案/重试进度）——
            _buildGenStatusBar(),
            // —— 待发送队列面板（编辑 / 清除 / 暂停+继续）——
            if (_pendingQueue.isNotEmpty) _buildQueuePanel(),
            // —— 附件面板（DeepSeek 风格：顶起占输入法位 + 全宽按钮）——
            if (_attachmentPanelOpen) _buildAttachmentPanel(),
            // —— 附件 chips ——
            if (_attachments.isNotEmpty) _buildAttachmentChips(),
            // —— 输入盒（= 屏宽）——
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              padding: const EdgeInsets.fromLTRB(6, 2, 4, 4),
              decoration: BoxDecoration(
                color: AppC.card2,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: _isInputEmpty
                      ? const Color(0xFF3A3A3A)
                      : Brand.primary.withOpacity(0.45),
                  width: 1,
                ),
              ),
              child: Column(
                children: [
                  // —— 第 1 行：输入消息… + 全屏（最右）——
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _inputCtrl,
                          maxLines: 5,
                          minLines: 1,
                          textInputAction: _enterToSend
                              ? TextInputAction.send
                              : TextInputAction.newline,
                          // v4 需求清单六章（第 102 批）：用户动手输入 → 建议 chip
                          // 已过时立即清除（程序化赋值时 _suggestChips 已空，幂等）
                          onChanged: (_) => _clearSuggestChipsOnInput(),
                          onSubmitted: _enterToSend
                              ? (_) {
                                  if (!_isInputEmpty) _sendMessage();
                                }
                              : null,
                          style: TextStyle(
                              fontSize: 14, color: AppC.fg),
                          decoration: InputDecoration(
                            // v4 12-A：识别中显示 partial 实时预览（无 partial
                            // 时显示「正在聆听…」）。
                            hintText: _listening
                                ? (_lastAsrPartial.trim().isNotEmpty
                                    ? _lastAsrPartial
                                    : tr('正在聆听…（松开结束）'))
                                : _attachmentPanelOpen
                                    ? tr('输入消息，可附带附件…')
                                    : tr('输入消息…'),
                            hintStyle: TextStyle(
                                color: Colors.grey[600], fontSize: 14),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 8),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                          ),
                        ),
                      ),
                      // 全屏按钮（文本行最右，与文字同顶对齐，不再留白）
                      SizedBox(
                        height: 36,
                        width: 36,
                        child: IconButton(
                          icon: Icon(Icons.open_in_full,
                              size: 17, color: AppC.fg2),
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          tooltip: tr('全屏输入'),
                          onPressed: _openFullscreenInput,
                        ),
                      ),
                    ],
                  ),
                  // —— 第 2 行：左=模型/角色卡；右=搜索/思考/附件/发送 ——
                  // SizedBox 强制满宽，确保右侧按钮组贴到输入盒右缘
                  SizedBox(
                    width: double.infinity,
                    child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    // spaceBetween：剩余空隙落在左右组之间，右侧按钮钉死在输入盒右缘
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      // 左组：模型选择 + 角色卡
                      // v1.4.1：工作区/终端按钮删除（顶栏已有同功能入口，
                      // 输入区重复占位）——工作区进顶栏文件夹、终端进顶栏
                      Flexible(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // v4 需求清单 12-A（第九十二批）：麦克风——
                            // 长按说话（onLongPressStart 开始 ASR →
                            // onLongPressEnd 结束取 final 填入输入框；
                            // 微信风格贴合现有交互）。
                            _buildMicButton(),
                            _buildModelPickerButton(),
                            _buildPersonaButton(),
                          ],
                        ),
                      ),
                      // 右组：搜索 / 思考 / 附件 / 发送 —— 紧凑贴着发送按钮，
                      // 整体一个子项参与 spaceBetween，空隙只会落在左右组之间
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          // 搜索开关（思考深度左边）
                          _inputCornerIcon(
                            Icons.search,
                            tip: _searchEnabled ? tr('搜索：已开启') : tr('搜索：已关闭'),
                            active: _searchEnabled,
                            onTap: () {
                              // v1.2.1：开关状态由图标高亮表达，不再弹提示
                              setState(() => _searchEnabled = !_searchEnabled);
                            },
                          ),
                          // v1.4.34 审计 v3 #14（第六十五批）：快捷消息入口——
                          // 当前助手（角色卡）有 quickMessageIds 绑定时优先展示
                          // 绑定短语（RikkaHub 式每助手独立绑定面板）。
                          _inputCornerIcon(
                            Icons.bolt_outlined,
                            tip: _activePersonaBoundQuickMessages()
                                    .isNotEmpty
                                ? tr('快捷消息（当前助手已绑定）')
                                : tr('快捷消息'),
                            active:
                                _quickPanelOpen || _hasActiveQuickBinding,
                            onTap: () => _showQuickMessagesPanel(),
                          ),
                          // 思考深度（ 风格面板）
                          // v1.4.0：off 档时按钮"灭掉"（不亮）
                          KeyedSubtree(
                            key: _effortBtnKey,
                            child: _inputCornerIcon(
                              Icons.psychology_outlined,
                              tip: trParams('思考深度：{p0}', {'p0': _effortLevel}),
                              active: _effortLevel != 'off',
                              onTap: _showEffortPanel,
                            ),
                          ),
                          // v1.4.1：终端按钮删除（顶栏已有终端入口）
                          // 添加附件（发送左边）
                          _inputCornerIcon(
                            Icons.add_circle_outline,
                            tip: tr('添加附件'),
                            active: _attachmentPanelOpen,
                            onTap: () {
                              final opening = !_attachmentPanelOpen;
                              setState(() => _attachmentPanelOpen = opening);
                              if (opening && _recentImages.isEmpty) {
                                _loadRecentImages(); // 真实加载相册
                              }
                            },
                          ),
                          // 发送（右下角，外圈上下文圆环；长按=待发送队列）
                          _buildSendButton(showStop),
                        ],
                      ),
                    ],
                    ),
                  ),
                ],
              ),
            ),
            // —— v4 需求清单六章（第 102 批）：chat 模式三预设回答 chip
            // （AI 回复完成后在输入框下方横排，点击填入输入框不直接发送）——
            _buildSuggestChips(),
// —— token 统计行 ——
            _buildTokenCounter(),
          ],
        ),
      ),
    );
  }

  // ============ 待发送队列面板 ============
  Widget _buildQueuePanel() {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 4, 8, 0),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      decoration: BoxDecoration(
        color: AppC.card2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: _queuePaused
                ? StatusColors.yellow.withOpacity(0.5)
                : Brand.primary.withOpacity(0.25),
            width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.low_priority,
                  size: 13,
                  color: _queuePaused ? StatusColors.yellow : Brand.primary),
              const SizedBox(width: 6),
              Text(
                _queuePaused
                    ? trParams('队列已暂停 · 待发送队列 {p0} 条', {'p0': _pendingQueue.length})
                    : trParams('待发送队列 {p0} 条', {'p0': _pendingQueue.length}),
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color:
                        _queuePaused ? StatusColors.yellow : Brand.primary),
              ),
              const Spacer(),
              if (_queuePaused) ...[
                Text(tr('主对话已中断，不自动发送'),
                    style: TextStyle(
                        fontSize: 10, color: StatusColors.yellow)),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: _resumeQueue,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 3),
                    decoration: BoxDecoration(
                      color: StatusColors.yellow.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                          color: StatusColors.yellow.withOpacity(0.5),
                          width: 0.8),
                    ),
                    child: Text(tr('继续'),
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: StatusColors.yellow)),
                  ),
                ),
              ],
            ],
          ),
          for (var i = 0; i < _pendingQueue.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Row(
                children: [
                  Text('${i + 1}',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey[600])),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(_pendingQueue[i],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11, color: AppC.fgSoft)),
                  ),
                  const SizedBox(width: 8),
                  _queueAction(tr('编辑'), () => _queueEdit(i)),
                  const SizedBox(width: 8),
                  _queueAction(tr('清除'), () => _queueRemove(i),
                      color: AppC.err),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _queueAction(String label, VoidCallback onTap,
      {Color? color}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: (color ?? Colors.grey[500])!.withOpacity(0.10),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
              color: (color ?? Colors.grey[500])!.withOpacity(0.35),
              width: 0.8),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: color ?? Colors.grey[400])),
      ),
    );
  }

  /// 真实选择附件：拍照/图片（image_picker）、文件（file_picker），
  /// 远程模式真实上传到后端 workspace/uploads/。
  Future<void> _pickAttachment(IconData kind) async {
    String? path;
    String? name;
    bool isImage = kind != Icons.insert_drive_file_outlined;
    try {
      if (kind == Icons.camera_alt_outlined) {
        final x = await ImagePicker()
            .pickImage(source: ImageSource.camera, imageQuality: 85);
        path = x?.path;
        name = x?.name;
      } else if (kind == Icons.image_outlined) {
        final x = await ImagePicker()
            .pickImage(source: ImageSource.gallery, imageQuality: 85);
        path = x?.path;
        name = x?.name;
      } else {
        final f = await FilePicker.pickFile();
        path = f?.path;
        name = f?.name;
      }
    } catch (e) {
      // v1.2.2：取消返回 null 不抛；抛出的都是真失败，必须可见
      if (mounted) _snack(trParams('选择失败: {p0}', {'p0': e}));
      return;
    }
    if (path == null || !mounted) return;
    // v1.2.1：大附件读取放入后台 isolate（此前主线程读大文件会卡死数秒）
    final filePath = path;
    Uint8List bytes;
    try {
      bytes = await Isolate.run(() => File(filePath).readAsBytesSync());
    } catch (e) {
      // 部分 ROM/内容 URI 无法在子 isolate 读 → 回退主 isolate 再试一次
      try {
        bytes = await File(filePath).readAsBytes();
      } catch (e2) {
        if (mounted) _snack(trParams('读取文件失败: {p0}', {'p0': e2}));
        return;
      }
    }
    String? stored;
    try {
      stored = await widget.api.attachmentUpload(name ?? tr('附件'), bytes);
    } catch (e) {
      if (!mounted) return;
      _snack(trParams('附件上传失败：{p0}', {'p0': e}));
      return;
    }
    if (!mounted) return;
    setState(() {
      _attachments.add(_Attachment(
          name: name ?? tr('附件'),
          icon: kind,
          storedName: stored,
          isImage: isImage,
          localPath: path));
      _attachmentPanelOpen = false;
    });
    _snack(trParams('附件已上传（{p0} KB）', {'p0': (bytes.length / 1024).toStringAsFixed(1)}));
  }

  /// 输入盒内的小圆角图标钮（v0.6.0：整体调大一档）
  Widget _inputCornerIcon(IconData icon,
      {required String tip,
      required bool active,
      required VoidCallback onTap}) {
    return Tooltip(
      message: tip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
          width: 34, height: 34,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active
                ? Brand.primary.withOpacity(0.15)
                : Colors.transparent,
          ),
          child: Icon(icon,
              size: 19,
              color: active ? Brand.primary : Colors.grey[500]),
        ),
      ),
    );
  }

  /// v4 需求清单 12-A（第九十二批）：麦克风按钮——长按说话
  /// （onLongPressStart 开始 ASR → onLongPressEnd 结束取最终结果
  /// 填入输入框；识别中高亮 + 输入框 hint「正在聆听…」）。
  Widget _buildMicButton() {
    return Tooltip(
      message: tr('长按说话'),
      child: GestureDetector(
        onLongPressStart: (_) => _startVoiceInput(),
        onLongPressEnd: (_) => _endVoiceInput(),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _listening
                ? Brand.primary.withValues(alpha: 0.15)
                : Colors.transparent,
          ),
          child: Icon(
            Icons.mic,
            size: 19,
            color: _listening ? Brand.primary : Colors.grey[500],
          ),
        ),
      ),
    );
  }

  /// 模型选择按钮：🤖 提供商/模型名；**边缘色 = Key 池状态**
  /// （绿=有可用 Key / 黄=仅冷却重试 / 红=全部异常）
  Widget _buildModelPickerButton() {
    final label = _selectedModel != null
        ? widget.api.modelLabel(_selectedModel!)
        : tr('选择模型');
    return GestureDetector(
      onTap: _showModelPicker,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: AppC.card,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: _keyPoolColor, width: 1.2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ModelIcon(name: _selectedModel ?? label, size: 18),
            const SizedBox(width: 4),
            Flexible(
              child: Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12, color: AppC.fgSoft)),
            ),
            const SizedBox(width: 2),
            Icon(Icons.expand_more,
                size: 13, color: Colors.grey[600]),
          ],
        ),
      ),
    );
  }

  /// 经典风格模型选择列表
  void _showModelPicker() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppC.sheet2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(tr('选择模型'),
                  style: TextStyle(
                      fontSize: 14, fontWeight: FontWeight.bold)),
            ),
            for (final m in widget.api.models)
              ListTile(
                dense: true,
                leading: ModelIcon(name: m['id'] as String, size: 22),
                title: Text(widget.api.modelLabel(m['id'] as String),
                    style: const TextStyle(fontSize: 13)),
                subtitle: Text(
                    trParams('上下文 {p0}k', {'p0': ((m['ctx'] as int) / 1000).toStringAsFixed(0)}) +
                    trParams(' · 输入 ¥{p0} · {p1}', {'p0': m['pIn'], 'p1': m['on'] == true ? tr('启用') : tr('禁用')}),
                    style: TextStyle(fontSize: 10, color: Colors.grey[600])),
                trailing: _selectedModel == m['id']
                    ? Icon(Icons.check,
                        size: 16, color: Brand.primary)
                    : null,
                onTap: () {
                  setState(() => _selectedModel = m['id'] as String);
                  // v5 审计 P2-37：记录上次使用模型（'last' 策略数据源）
                  ResumeStore.saveLastModelId(m['id'] as String);
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// 角色卡按钮（头像 + 名字；点击选择/新建/管理）
  // ================================================================
  // v1.4.34 审计 v3 #14（第六十五批）：快捷消息面板（RikkaHub 式
  // 助手绑定）。当前助手（角色卡）有 quickMessageIds 绑定 → 面板
  // 优先展示绑定短语；无绑定 → 展示全部快捷消息（零绑定面板同款）。
  // 短语表来自服务端 /api/quick-phrases（对象模型 {id, content}），
  // 打开面板时真实拉取；失败如实展示错误，绝不冒充空列表。
  // ================================================================
  /// 当前助手绑定的快捷消息解析结果（ghost id 如实过滤；无绑定 = 空表）。
  List<Map<String, dynamic>> _activePersonaBoundQuickMessages() {
    final r = AgnApi.resolveBoundQuickMessages(
        _activePersona, widget.api.quickMessages);
    return (r['resolved'] as List)
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  /// 当前助手是否绑定过快捷消息（绑定按钮图标常亮的依据；
  /// ghost 绑定也视为已配置——如实展示绑定意图）。
  bool get _hasActiveQuickBinding =>
      _activePersona != null &&
      _activePersona!['quickMessageIds'] is List &&
      (_activePersona!['quickMessageIds'] as List).isNotEmpty;

  void _showQuickMessagesPanel() {
    if (_quickPanelOpen) {
      setState(() => _quickPanelOpen = false);
      return;
    }
    setState(() {
      _quickPanelOpen = true;
      _quickLoading = true;
      _quickError = null;
    });
    widget.api.loadQuickMessages().then((_) {
      if (!mounted) return;
      setState(() => _quickLoading = false);
    }).catchError((e) {
      if (!mounted) return;
      setState(() {
        _quickLoading = false;
        _quickError = e.toString();
      });
    });
    showModalBottomSheet(
      context: context,
      backgroundColor: AppC.sheet2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: 380,
          child: _buildQuickMessagesSheet(),
        ),
      ),
    ).whenComplete(() {
      if (mounted) setState(() => _quickPanelOpen = false);
    });
  }

  /// 面板骨架：标题（助手绑定态）+ 绑定区（优先）+ 全部快捷消息。
  Widget _buildQuickMessagesSheet() {
    final bound = _activePersonaBoundQuickMessages();
    final unknown =
        (AgnApi.resolveBoundQuickMessages(
                _activePersona, widget.api.quickMessages)['unknown']
            as int?) ??
        0;
    final all = widget.api.quickMessages;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: [
              Icon(Icons.bolt_outlined, size: 15, color: Brand.primary),
              const SizedBox(width: 6),
              Text(tr('快捷消息'),
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.bold)),
              const Spacer(),
              if (bound.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Brand.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                      trParams('当前助手：{p0}', {
                        'p0': (_activePersona?['name'] ?? 'default')
                            .toString()
                      }),
                      style: TextStyle(
                          fontSize: 10, color: Brand.primary)),
                ),
            ],
          ),
        ),
        if (unknown > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 2),
            child: Text(
                trParams('{p0} 条绑定短语已不存在（已如实隐藏）', {'p0': unknown}),
                style:
                    TextStyle(fontSize: 10, color: Colors.grey[600])),
          ),
        Expanded(
          child: _quickError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(trParams('快捷消息加载失败：{p0}', {'p0': _quickError}),
                        textAlign: TextAlign.center,
                        style:
                            TextStyle(fontSize: 12, color: AppC.err)),
                  ),
                )
              : _quickLoading
                  ? const Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : (bound.isEmpty && all.isEmpty)
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(
                                tr('暂无快捷消息，可在「扩展功能 → 快捷消息」添加'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey[600])),
                          ),
                        )
                      : ListView(
                          padding: const EdgeInsets.only(bottom: 12),
                          children: [
                            if (bound.isNotEmpty) ...[
                              _quickSheetHeader(tr('本助手绑定')),
                              for (final m in bound)
                                _quickSheetItem(m, bound: true),
                            ],
                            // 全部快捷消息：零绑定时是主列表；有绑定时折叠为
                            // 「其他快捷消息」，方便临时取用未绑定的短语。
                            if (all.isNotEmpty &&
                                bound.isNotEmpty) ...[
                              _quickSheetHeader(tr('其他快捷消息')),
                              for (final m in all)
                                if (!_isQuickBound(m))
                                  _quickSheetItem(m, bound: false),
                            ] else if (bound.isEmpty && all.isNotEmpty) ...[
                              _quickSheetHeader(tr('全部快捷消息')),
                              for (final m in all) _quickSheetItem(m, bound: false),
                            ],
                          ],
                        ),
        ),
      ],
    );
  }

  /// 短语是否已被当前助手绑定。
  bool _isQuickBound(Map<String, dynamic> m) {
    return _activePersonaBoundQuickMessages()
        .any((x) => x['id'] == m['id']);
  }

  Widget _quickSheetHeader(String label) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
        child: Text(label,
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Colors.grey[500])),
      );

  /// 单条快捷消息：点击插入输入框（不自动发送，与全屏输入常用语一致）。
  Widget _quickSheetItem(Map<String, dynamic> m, {required bool bound}) {
    final content = (m['content'] ?? '').toString();
    return InkWell(
      onTap: () => _insertQuickMessage(content),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        child: Row(
          children: [
            Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: bound
                    ? Brand.primary
                    : Colors.grey[600],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(content,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13,
                      height: 1.35,
                      color: AppC.fgSoft)),
            ),
            const SizedBox(width: 6),
            Icon(Icons.north_west_outlined, size: 14, color: Colors.grey[600]),
          ],
        ),
      ),
    );
  }

  /// 点击快捷消息 → 插入输入框光标处（不自动发送；用户确认后手动发送）。
  void _insertQuickMessage(String content) {
    final ctrl = _inputCtrl;
    final sel = ctrl.selection;
    final pos = ((sel.isValid && sel.baseOffset >= 0)
            ? sel.baseOffset
            : ctrl.text.length)
        .clamp(0, ctrl.text.length);
    ctrl.text = ctrl.text.replaceRange(pos, pos, content);
    ctrl.selection =
        TextSelection.collapsed(offset: (pos + content.length));
    Navigator.pop(context);
  }

  Widget _buildPersonaButton() {
    final p = _activePersona;
    final name = p != null ? (p['name'] as String) : tr('角色');
    // v1.4.34 审计 R3：emoji 头像已删——相册头像优先，无则首字母方块
    Widget avatarWidget;
    final av = p != null ? ((p['avatar'] ?? '') as String) : '';
    if (av.isNotEmpty && widget.api.dataDirPath != null &&
        File('${widget.api.dataDirPath}/avatars/$av').existsSync()) {
      avatarWidget = ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.file(
            File('${widget.api.dataDirPath}/avatars/$av'),
            width: 18,
            height: 18,
            fit: BoxFit.cover),
      );
    } else {
      avatarWidget = Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          color: (p != null
                  ? Color(p['color'] as int)
                  : Brand.primary)
              .withOpacity(0.2),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Center(
          child: Text(
            name.isNotEmpty ? name.characters.first : 'A',
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: p != null
                    ? Color(p['color'] as int)
                    : Brand.primary),
          ),
        ),
      );
    }
    return GestureDetector(
      onTap: _showPersonaPicker,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3, horizontal: 2),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: p != null
              ? Brand.primary.withOpacity(0.12)
              : AppC.card,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            avatarWidget,
            const SizedBox(width: 5),
            Flexible(
              child: Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12, color: AppC.fgSoft)),
            ),
          ],
        ),
      ),
    );
  }

  /// 角色卡小头像（v1.4.34 审计 R3：相册头像优先，无则首字母方块；
  /// emoji 头像功能已删）。
  Widget _personaTileAvatar(Map<String, dynamic> p) {
    final av = (p['avatar'] ?? '') as String;
    if (av.isNotEmpty && widget.api.dataDirPath != null) {
      final f = File('${widget.api.dataDirPath}/avatars/$av');
      if (f.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.file(f,
              width: 28, height: 28, fit: BoxFit.cover),
        );
      }
    }
    final name = (p['name'] ?? '') as String;
    final c = Color((p['color'] ?? 0xFFA5B4FC) as int);
    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: c.withOpacity(0.16),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Center(
        child: Text(
          name.isNotEmpty ? name.characters.first : 'A',
          style: TextStyle(
              fontSize: 13, fontWeight: FontWeight.w700, color: c),
        ),
      ),
    );
  }
  /// 角色卡选择（经典风格：可选 / 新建 / 管理）
  void _showPersonaPicker() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppC.sheet2,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(tr('选择角色卡'),
                  style: TextStyle(
                      fontSize: 14, fontWeight: FontWeight.bold)),
            ),
for (final p in widget.api.personas)
              ListTile(
                dense: true,
                leading: _personaTileAvatar(p),
                title: Text(p['name'] as String,
                    style: TextStyle(fontSize: 13)),
                subtitle: Text(p['desc'] as String,
                    style: TextStyle(fontSize: 10, color: Colors.grey[600])),
                trailing: _activePersona?['id'] == p['id']
                    ? Icon(Icons.check,
                        size: 16, color: Brand.primary)
                    : null,
                onTap: () {
                  setState(() => _activePersona = p);
                  Navigator.pop(ctx);
                },
              ),
            ListTile(
              dense: true,
              leading: Icon(Icons.add, size: 18, color: Brand.primary),
              title: Text(tr('新建角色卡'),
                  style: TextStyle(fontSize: 13)),
              onTap: () {
                Navigator.pop(ctx);
                _createPersona();
              },
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.settings_outlined,
                  size: 18, color: Colors.grey),
              title: Text(tr('管理角色卡'),
                  style: TextStyle(fontSize: 13)),
              onTap: () async {
                Navigator.pop(ctx);
                // 跳转独立管理页（经典风格），返回后同步「使用中」角色卡
                await Navigator.push(context, MaterialPageRoute(
                    builder: (_) => PersonaManageScreen(
                        api: widget.api,
                        activePersona: _activePersona)));
                final match = widget.api.personas
                    .where((p) => p['id'] == _activePersona?['id']);
                setState(() {
                  _activePersona = match.isNotEmpty
                      ? match.first
                      : (widget.api.personas.isNotEmpty
                          ? null
                          : _activePersona);
                });
              },
            ),
          ],
        ),
      ),
    );
  }

  void _createPersona() {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final promptCtrl = TextEditingController();
    // v1.4.34 审计 R3：emoji 头像输入框已删（头像在管理页用相册设置）
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('新建角色卡'), style: TextStyle(fontSize: 15)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                    labelText: tr('角色名'), hintText: tr('如：小雪')),
              ),
              TextField(
                controller: descCtrl,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                    labelText: tr('一句话描述'), hintText: tr('如：温柔耐心的编程助手')),
              ),
              TextField(
                controller: promptCtrl,
                maxLines: 4,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                    labelText: tr('系统提示词'), hintText: tr('如：你是小雪，一位温柔耐心的编程助手。')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消'))),
          TextButton(
            onPressed: () async {
              final name = nameCtrl.text.trim();
              if (name.isEmpty) return;
              final p = await widget.api.addPersona(
                name: name,
                desc: descCtrl.text.trim(),
                prompt: promptCtrl.text.trim().isEmpty
                    ? trParams('你是{p0}。', {'p0': name})
                    : promptCtrl.text.trim(),
              );
              if (!mounted) return;
              Navigator.pop(ctx);
              if (p != null) {
                setState(() => _activePersona = p);
                _snack(trParams('角色卡「{p0}」已创建并启用', {'p0': name}));
              } else {
                _snack(tr('角色卡创建失败（后端未连接）'));
              }
            },
            child: Text(tr('创建'),
                style: TextStyle(color: Brand.primary)),
          ),
        ],
      ),
    );
  }

  // ================================================================
  // 推理等级面板 —— 抄 yuhub233/（无玻璃特效）：
  // 锚定浮层 + 能量滑条四档（low/medium/high/Ultra）+ 闪电模式开关
  // + 车队 tok/s 读数；Ultra 实际写回最高真实档（high）。
  // ================================================================
  void _showEffortPanel() {
    final box = _effortBtnKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final screenH = MediaQuery.of(context).size.height;
    final btnTop = box.localToGlobal(Offset.zero).dy;
    final bottomInset = screenH - btnTop + 8;

    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => Stack(
        children: [
          // 点击面板外任意区域关闭
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => entry.remove(),
              child: const SizedBox.expand(),
            ),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: bottomInset,
            child: EffortPanel(
              supported:
                  widget.api.modelSupportsEffort(_selectedModel ?? ''),
              initial: _effortLevel,
              modelLabel: _selectedModel != null
                  ? widget.api.modelLabel(_selectedModel!)
                  : '-',
              tps: _lastTps,
              onChanged: (v) {
                if (mounted) setState(() => _effortLevel = v);
              },
              // v5 审计 P1-2/P1-22：闪电开关真接线（initialLightning 回显 +
              // onLightningChanged 持有到 State，发送时携带 lightning 键）。
              initialLightning: _lightningMode,
              onLightningChanged: (v) {
                if (mounted) setState(() => _lightningMode = v);
              },
              // v5 审计 P2-36：皮肤持久化——初始读 config.ui.effort_skin，
              // 切换写回（PATCH /api/config 同一真源，App 重启后皮肤保留）。
              initialSkinId: ((widget.api.configSnapshot['ui']
                          as Map?)?['effort_skin'] as String?) ??
                  'fluid',
              onSkinChanged: (id) {
                widget.api.patchConfig({
                  'ui': {'effort_skin': id}
                });
              },
            ),
          ),
        ],
      ),
    );
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  Widget _buildSendButton(bool showStop) {
    final hasText = !_isInputEmpty;
    final Color bg;
    final Color fg;
    if (showStop) {
      bg = const Color(0xFFB34545); // error
      fg = Colors.white;
    } else if (hasText) {
      bg = Brand.primary;
      fg = Colors.black;
    } else {
      bg = const Color(0xFF242424);
      fg = Colors.grey[600]!;
    }
    final ringColor = _contextRatio < 0.5
        ? StatusColors.green
        : _contextRatio < 0.8
            ? StatusColors.yellow
            : StatusColors.red;
    // v1.4.13：新对话/当前没有任何消息时不显示发送按钮周围的轮廓
    // （旧实现即使空会话也按「800 字符基线」画出一小段绿色圆环）
    final showRing = _displayMessages.isNotEmpty || _sending;

    // 注意：不用 Tooltip（3.47 Tooltip 基于 OverlayPortal 延迟布局，
    // 测试环境首帧点击坐标会失效）；语义提示走 Semantics.tooltip。
    return Semantics(
      tooltip: showStop ? tr('停止') : tr('发送（长按加入待发送队列）'),
      button: true,
      child: GestureDetector(
        key: const ValueKey('sendButton'),
        // 注意：回调恒挂载（判空在回调内部）。若以 hasText 门控 null，
        // 输入后的重建未泵帧前 recognizers 不存在，首次点击/长按会无效。
        onTap: showStop ? _snackStop : _sendMessage,
        onLongPress: _enqueuePending,
        child: Padding(
          padding: const EdgeInsets.all(2.5), // 圆环与按钮的边距
          child: CustomPaint(
            painter: showRing
                ? _ContextRingPainter(
                    ratio: _contextRatio,
                    color: ringColor,
                  )
                : null,
            child: Container(
              width: 36, height: 36,
              decoration: BoxDecoration(shape: BoxShape.circle, color: bg),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Icon(showStop ? Icons.stop : Icons.arrow_upward,
                      size: 19, color: fg),
                  if (_pendingQueue.isNotEmpty)
                    Positioned(
                      top: 1, right: 1,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Brand.secondary),
                        child: Text('${_pendingQueue.length}',
                            style: const TextStyle(
                                fontSize: 8, color: Colors.black)),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 长按发送：当前输入加入待发送队列；空闲且在线时立即连发
  void _enqueuePending() {
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;
    // 编辑中 → 长按发送 = 插到第 1 位
    final editIdx = _editingQueueIdx;
    if (editIdx != null) {
      setState(() {
        _editingQueueIdx = null;
        _pendingQueue.insert(0, text);
        _inputCtrl.clear();
      });
      _snack(tr('已插到队列第 1 位'));
      return;
    }
    setState(() {
      _pendingQueue.add(text);
      _inputCtrl.clear();
    });
    _snack(trParams('已加入待发送队列（第 {p0} 条），将在当前回复完成后按序发送', {'p0': _pendingQueue.length}));
    // 断网入队 → 显示「队列已暂停 + 继续」
    if (!_backendOnline || !_wsConnected) {
      setState(() => _queuePaused = true);
    }
  }

  /// DeepSeek 风格附件面板：顶起占输入法位置，**全宽按钮**（撑满整行），
  /// 上方最近图片横滑（真实系统相册）。
  Widget _buildAttachmentPanel() {
    final options = <(IconData, String, String)>[
      (Icons.camera_alt_outlined, tr('拍照'), tr('使用相机拍摄照片')),
      (Icons.image_outlined, tr('图片'), tr('从相册选择图片')),
      (Icons.insert_drive_file_outlined, tr('文件'), tr('文档 / 代码 / 任意文件')),
    ];
    return Container(
      height: 300, // ≈ 输入法高度：面板顶起后正好占键盘位
      decoration: BoxDecoration(
        color: AppC.card2,
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        border: Border(
          top: BorderSide(color: Color(0xFF2A2A2A), width: 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Row(
              children: [
                Text(tr('最近的图片'),
                    style: TextStyle(fontSize: 11, color: Colors.grey[500])),
                const Spacer(),
                if (_recentImagesLoading)
                  const SizedBox(
                      width: 12, height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                if (!_recentImagesLoading && _recentImages.isEmpty)
                  GestureDetector(
                    onTap: _loadRecentImages,
                    child: Text(_recentImagesTried ? tr('重新加载') : tr('加载相册'),
                        style: TextStyle(
                            fontSize: 11, color: Brand.primary)),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // —— 最近图片（真实相册，左右滑动）——
          SizedBox(
            height: 88,
            child: _recentImages.isEmpty
                ? Center(
                    child: Text(
                      _recentImagesLoading
                          ? tr('正在读取相册…')
                          : _recentImagesTried
                              ? tr('未获取到相册图片（可授予权限后重试，或用下方「图片」选择）')
                              : tr('点击右侧「加载相册」查看最近图片'),
                      style: TextStyle(
                          fontSize: 11, color: Colors.grey[600]),
                    ),
                  )
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _recentImages.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (ctx, i) => _RecentImageTile(
                      asset: _recentImages[i],
                      onPicked: (file) => _attachPickedFile(file,
                          icon: Icons.image_outlined, isImage: true),
                    ),
                  ),
          ),
          const Divider(color: Color(0xFF2A2A2A), height: 14),
          // —— 拍照 / 图片 / 文件（横向并列，等宽三格）——
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Row(
              children: [
                for (final o in options)
                  Expanded(
                    child: GestureDetector(
                      onTap: () => _pickAttachment(o.$1),
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E1E22),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: AppC.border, width: 0.7),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(o.$1, size: 22, color: Brand.primary),
                            const SizedBox(height: 6),
                            Text(o.$2,
                                style: TextStyle(
                                    fontSize: 12.5, color: AppC.fg)),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 加载系统相册最近图片（真实读取，需相册权限）
  /// v1.4.14：① Android 14「部分照片访问」(limited) 也视为可用；
  /// ② 授权对话框从系统设置返回后自动重试一次（autoRetry 防循环弹框）；
  /// ③ 聚合相册内容为空时逐相册回退；④ 空结果给出明确提示，不再静默。
  Future<void> _loadRecentImages({bool autoRetry = false}) async {
    if (_recentImagesLoading) return;
    setState(() {
      _recentImagesLoading = true;
      _recentImagesTried = true;
    });
    try {
      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.isAuth) {
        if (mounted) {
          setState(() => _recentImagesLoading = false);
          if (autoRetry) {
            _snack(tr('相册权限未开启：请在系统设置的「权限」中允许访问照片'));
            return;
          }
          // v1.4.13：无权限时弹出授权对话框，而不是只提示「未授权」
          await _askPermission(
            tr('需要相册权限'),
            tr('读取系统相册需要相册/存储权限。请授权后重试，也可以改用下方「图片」按钮手动选择。'),
            () => PhotoManager.openSetting(),
          );
          if (mounted) _loadRecentImages(autoRetry: true);
        }
        return;
      }
      // v1.2.1：取「最近图片」相册（各 ROM 首相册不一定是最近添加的），
      // 并强制按创建时间降序 + 只取已包含在相册库里的有效图片
      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.image,
        onlyAll: true, // 聚合「全部照片」相册，才是真正的"最近"
        // 创建时间倒序 = 真正的"最近"（相册实体自带此过滤）
        filterOption: FilterOptionGroup(
          orders: [OrderOption(type: OrderOptionType.createDate, asc: false)],
        ),
      );
      var gallery = paths.isNotEmpty ? paths.first : null;
      // v1.2.2：部分 ROM onlyAll 聚合相册拿不到内容 → 回退普通相册列表
      if (gallery == null && paths.isNotEmpty) gallery = paths.first;
      if (gallery == null || !mounted) {
        setState(() => _recentImagesLoading = false);
        return;
      }
      var list = await gallery.getAssetListPaged(page: 0, size: 30);
      // v1.4.14：聚合相册列得出但内容为空（部分 ROM）→ 逐相册回退
      if (list.isEmpty) {
        final all =
            await PhotoManager.getAssetPathList(type: RequestType.image);
        for (final g in all) {
          final l2 = await g.getAssetListPaged(page: 0, size: 30);
          if (l2.isNotEmpty) {
            list = l2;
            break;
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _recentImages = list;
        _recentImagesLoading = false;
      });
      if (list.isEmpty) _snack(tr('未读取到相册图片'));
    } catch (e) {
      if (mounted) {
        setState(() => _recentImagesLoading = false);
        _snack(trParams('相册读取失败: {p0}', {'p0': e}));
      }
    }
  }

  /// 把选中的图片文件加入附件（真实上传）
  Future<void> _attachPickedFile(File file,
      {required IconData icon, required bool isImage}) async {
    if (!mounted) return;
    final name = file.path.split('/').last;
    // v1.2.1：大图片读取放入后台 isolate，避免 UI 卡顿
    // v1.2.3：Isolate 读取失败（部分 ROM/受限路径）回退主线程再试，仍失败则提示
    Uint8List bytes;
    try {
      bytes = await Isolate.run(() => file.readAsBytesSync());
    } catch (_) {
      try {
        bytes = await file.readAsBytes();
      } catch (e) {
        if (!mounted) return;
        _snack(trParams('图片读取失败：{p0}', {'p0': e}));
        return;
      }
    }
    String? stored;
    try {
      stored = await widget.api
          .attachmentUpload(name.isEmpty ? tr('图片') : name, bytes);
    } catch (e) {
      if (!mounted) return;
      _snack(trParams('图片上传失败：{p0}', {'p0': e}));
      return;
    }
    if (!mounted) return;
    setState(() {
      _attachments.add(_Attachment(
          name: name.isEmpty ? tr('图片') : name,
          icon: icon,
          storedName: stored,
          isImage: isImage,
          localPath: file.path));
      _attachmentPanelOpen = false;
    });
    _snack(trParams('图片已上传（{p0} KB）', {'p0': (bytes.length / 1024).toStringAsFixed(1)}));
  }


  Widget _buildAttachmentChips() {
    // v1.4.13：输入框上方**纵向**列表，一条一条列出，最多显示 5 条，
    // 其余滚动查看；每条可删除、点击可预览。
    const rowH = 36.0;
    final visible = _attachments.length.clamp(0, 5);
    final maxH = visible * rowH + 8.0;
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 0),
      decoration: BoxDecoration(
        color: AppC.card2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppC.border, width: 0.7),
      ),
      constraints: BoxConstraints(maxHeight: maxH),
      child: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: _attachments.length,
        itemBuilder: (ctx, i) {
          final a = _attachments[i];
          final thumb = a.isImage && a.localPath != null
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Image.file(File(a.localPath!),
                      width: 24,
                      height: 24,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) =>
                          Icon(a.icon, size: 15, color: Colors.grey[400])),
                )
              : Icon(a.icon, size: 15, color: Colors.grey[400]);
          return SizedBox(
            height: rowH,
            child: InkWell(
              onTap: () => _previewAttachment(a),
              child: Row(children: [
                const SizedBox(width: 8),
                thumb,
                const SizedBox(width: 8),
                Expanded(
                  child: Text(a.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(fontSize: 11.5, color: AppC.fgSoft)),
                ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _attachments.remove(a)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 8),
                    child: Icon(Icons.close,
                        size: 14, color: Colors.grey[400]),
                  ),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  /// v1.4.13：点击附件预览（图片全屏、文本前 4KB、其他显示提示）
  void _previewAttachment(_Attachment a) {
    final p = a.localPath;
    final f = (p == null) ? null : File(p);
    String preview = '';
    if (f != null && f.existsSync() && !a.isImage) {
      try {
        final bytes = f.readAsBytesSync();
        if (!bytes.contains(0)) {
          preview = utf8.decode(
              bytes.length > 4000 ? bytes.sublist(0, 4000) : bytes,
              allowMalformed: true);
        }
      } catch (_) {}
    }
    showDialog(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: AppC.card,
        insetPadding: const EdgeInsets.all(16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(a.icon, size: 16, color: Brand.secondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(a.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppC.fg)),
                ),
                IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => Navigator.of(context).pop()),
              ]),
              const SizedBox(height: 8),
              if (a.isImage && f != null && f.existsSync())
                ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(context).size.height * 0.6),
                  child: InteractiveViewer(
                      child: Image.file(f, fit: BoxFit.contain)),
                )
              else if (preview.isNotEmpty)
                Container(
                  constraints: const BoxConstraints(maxHeight: 360),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                      color: AppC.card2,
                      borderRadius: BorderRadius.circular(8)),
                  child: SingleChildScrollView(
                    child: SelectableText(preview,
                        style: TextStyle(
                            fontSize: 11,
                            color: AppC.fgMono,
                            fontFamily: 'monospace')),
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(tr('该附件暂不支持预览'),
                      style:
                          TextStyle(fontSize: 12, color: Colors.grey[500])),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // —— Token 数量级格式化：B / M / K ——
  static String _fmtTokens(int n) {
    if (n >= 1000000000) {
      return n % 1000000000 == 0
          ? '${n ~/ 1000000000}B'
          : '${(n / 1000000000).toStringAsFixed(1)}B';
    }
    if (n >= 1000000) {
      return n % 1000000 == 0
          ? '${n ~/ 1000000}M'
          : '${(n / 1000000).toStringAsFixed(1)}M';
    }
    if (n >= 1000) {
      return n % 1000 == 0
          ? '${n ~/ 1000}K'
          : '${(n / 1000).toStringAsFixed(1)}K';
    }
    return '$n';
  }

  static String _fmtDuration(int sec) {
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    final s = sec % 60;
    if (h > 0) return '${h}h${m}m${s}s';
    if (m > 0) return '${m}m${s}s';
    return '${s}s';
  }

  /// v4 需求清单六章（第 102 批）：三预设回答 chip 区。
  ///
  /// 位置：输入框下方、token 统计行上方（规格「输入框下方弹出」）。
  /// 显示条件（全部满足）：非 code 模式、非生成中、有归属当前会话的条目。
  /// 点击 = 填入输入框（不直接发送，用户可再编辑）。
  Widget _buildSuggestChips() {
    if (_isCodeModeConv()) return const SizedBox.shrink();
    if (_sending) return const SizedBox.shrink();
    if (_suggestChips.isEmpty) return const SizedBox.shrink();
    // 归属校验：切会话后旧会话的 chip 不再显示（即便 _selectConv 清理遗漏）
    if (_suggestChipsConvId != null &&
        _currentConvId != null &&
        _suggestChipsConvId != _currentConvId) {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 2, 10, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 3),
            child: Text(
              tr('建议回复'),
              style: TextStyle(fontSize: 10, color: Colors.grey[600]),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final chip in _suggestChips)
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 2),
                    child: GestureDetector(
                      onTap: () => _applySuggestChip(chip),
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 220),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: AppC.card2,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Brand.primary.withValues(alpha: 0.35),
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          chip,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: AppC.fg),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
  Widget _buildTokenCounter() {
    // 真实统计：来自最近一次生成的 usage / 实测计时；无数据显示 —
    final cfg = (widget.api.configSnapshot['agent'] ?? const {})
        as Map<String, dynamic>;
    final ctxMax = ((cfg['max_context_length'] ?? 65536) as num).toInt();
    final hasGen = _lastPromptTokens > 0 || _lastCompletionTokens > 0;
    final up = _lastPromptTokens;
    final down = _lastCompletionTokens;
    final ctxNow = hasGen ? up : ((_currentConv?.messages ?? const [])
        .fold<int>(0, (s, m) => s + m.content.length) ~/ 2);
    final ctxPct = (ctxNow / ctxMax * 100).clamp(0, 999).toStringAsFixed(0);
    final tps = _lastTps > 0 ? _lastTps.toStringAsFixed(1) : '—';
    final totalSec = _lastTotalMs ~/ 1000;
    final tftt = _lastTtftMs > 0
        ? (_lastTtftMs < 1000
            ? '${_lastTtftMs}ms'
            : '${(_lastTtftMs / 1000).toStringAsFixed(1)}s')
        : '—';

    final grey10 = TextStyle(fontSize: 10, color: Colors.grey[600]);
    Widget icon(IconData i) => Icon(i, size: 9, color: Colors.grey[600]);
    String val(int n) => hasGen ? _fmtTokens(n) : '—';

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        reverse: true,
        child: Row(
          children: [
            icon(Icons.north_east), // 输出（最近一次回复）
            const SizedBox(width: 2),
            Text(val(down), style: grey10),
            const SizedBox(width: 8),
            icon(Icons.south_west), // 输入（最近一次请求）
            const SizedBox(width: 2),
            Text(val(up), style: grey10),
            const SizedBox(width: 8),
            icon(Icons.flash_on_outlined), // 速率（实测 tok/s）
            const SizedBox(width: 2),
            Text('$tps tok/s', style: grey10),
            const SizedBox(width: 8),
            icon(Icons.timer_outlined), // 生成总用时（实测）
            const SizedBox(width: 2),
            Text(hasGen ? _fmtDuration(totalSec) : '—', style: grey10),
            const SizedBox(width: 8),
            icon(Icons.av_timer_outlined), // 首 token 延迟（实测）
            const SizedBox(width: 2),
            Text(tftt, style: grey10),
            const SizedBox(width: 14),
            icon(Icons.donut_large_outlined), // 上下文占用
            const SizedBox(width: 2),
            Text(
                '${_fmtTokens(ctxNow)} / ${_fmtTokens(ctxMax)} $ctxPct%',
                style: grey10),
          ],
        ),
      ),
    );
  }

  void _openFullscreenInput() {
    // 独立全屏页：点击空白不退出；返回键/X 连点两次；底部工具栏 + 常用语浮窗
    unawaited(Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => FullscreenInputPage(
        api: widget.api,
        initialText: _inputCtrl.text,
        onDone: (t) {
          if (t != _inputCtrl.text) _inputCtrl.text = t;
        },
      ),
    )));
  }

  // === Drawer ===
  Widget _buildDrawer() {
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            // —— 头部：亮色 logo（闪电用图标字体，颜色跟随文字）——
            Container(
              padding: const EdgeInsets.all(16),
              width: double.infinity,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.bolt, size: 19, color: Brand.blue),
                  const SizedBox(width: 5),
                  Expanded(
                    child: ShaderMask(
                      shaderCallback: (b) =>
                          Brand.logoGradient.createShader(b),
                      child: const Text('AGN Studios',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Colors.white)),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: FilledButton.icon(
                onPressed: _newChat,
                icon: const Icon(Icons.add, size: 18),
                label: Text(_isNewSession ? tr('当前已是新会话') : tr('新对话')),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(double.infinity, 40),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  backgroundColor: _isNewSession ? const Color(0xFF2A2A2A) : Brand.primary,
                  foregroundColor: _isNewSession ? Colors.grey[600] : Colors.black,
                ),
              ),
            ),
            // —— v4 第 96 批（13-H #11）：侧栏会话搜索（本地过滤标题，
            // 实时刷新，不打后端）+ 筛选栏（全部/收藏/归档 + 文件夹下拉）——
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: TextField(
                controller: _drawerSearchCtrl,
                style: TextStyle(fontSize: 13, color: Colors.grey[300]),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: tr('搜索会话'),
                  hintStyle: TextStyle(fontSize: 12, color: Colors.grey[600]),
                  prefixIcon: Icon(Icons.search,
                      size: 16, color: Colors.grey[600]),
                  suffixIcon: _drawerQuery.isEmpty
                      ? null
                      : IconButton(
                          icon: Icon(Icons.close,
                              size: 16, color: Colors.grey[600]),
                          onPressed: () {
                            _drawerSearchCtrl.clear();
                          },
                        ),
                  contentPadding:
                      const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                  enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: Color(0xFF2A2A2A))),
                  focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide:
                          const BorderSide(color: Color(0xFF2A2A2A))),
                ),
              ),
            ),
            // —— v5 P1-9：tag 筛选 chip 条（会话聚合出的 tag 集，点击切换
            // tag 档；再点同 tag 取消回到全部。无 tag 会话时整条隐藏）——
            Builder(builder: (_) {
              final tags = <String>{};
              for (final c in _conversations) {
                tags.addAll(c.tags);
              }
              final tagList = tags.toList()..sort();
              if (tagList.isEmpty) return const SizedBox.shrink();
              return SizedBox(
                height: 30,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: tagList.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 6),
                  itemBuilder: (ctx, i) {
                    final t = tagList[i];
                    final selected = _drawerFilter ==
                        '${ConvMetaUi.filterTagPrefix}$t';
                    return FilterChip(
                      label: Text(t,
                          style: TextStyle(
                              fontSize: 11,
                              color: selected
                                  ? Colors.black
                                  : Colors.grey[300])),
                      selected: selected,
                      showCheckmark: false,
                      onSelected: (_) {
                        setState(() {
                          _drawerFilter =
                              selected ? ConvMetaUi.filterAll : 'tag:$t';
                        });
                        _persistDrawerPrefs();
                      },
                      backgroundColor: const Color(0xFF202020),
                      selectedColor: Brand.primary,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize:
                          MaterialTapTargetSize.shrinkWrap,
                    );
                  },
                ),
              );
            }),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: SegmentedButton<String>(
                      segments: [
                        ButtonSegment(
                            value: ConvMetaUi.filterAll,
                            label: Text(tr('全部'),
                                style: const TextStyle(fontSize: 11))),
                        ButtonSegment(
                            value: ConvMetaUi.filterFavorite,
                            icon: const Icon(Icons.star,
                                size: 12, color: Color(0xFFF5C518)),
                            label: Text(tr('收藏'),
                                style: const TextStyle(fontSize: 11))),
                        ButtonSegment(
                            value: ConvMetaUi.filterArchived,
                            label: Text(tr('归档'),
                                style: const TextStyle(fontSize: 11))),
                      ],
                      selected: {_drawerFilter},
                      showSelectedIcon: false,
                      onSelectionChanged: (s) {
                        setState(() => _drawerFilter = s.first);
                        _persistDrawerPrefs();
                      },
                      style: SegmentedButton.styleFrom(
                        selectedBackgroundColor: AppC.sheet2,
                        backgroundColor: const Color(0xFF202020),
                        foregroundColor: Colors.grey[500],
                        selectedForegroundColor: Colors.white,
                        padding:
                            const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // —— 文件夹下拉（v4 第 96 批：本地聚合现有文件夹）——
            Builder(builder: (_) {
              final folders = ConvMetaUi.knownFolders(
                  _conversations.map(_convMetaMap).toList());
              // 归档档下文件夹过滤意义有限（归档会话仍保留文件夹标记），
              // 但保持一致行为：下拉始终可用。
              if (folders.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    isDense: true,
                    value: _drawerFolder.isNotEmpty &&
                            folders.contains(_drawerFolder)
                        ? _drawerFolder
                        : null,
                    hint: Text(tr('全部文件夹'),
                        style: TextStyle(fontSize: 12, color: Colors.grey[500])),
                    dropdownColor: AppC.sheet,
                    items: [
                      DropdownMenuItem(
                        value: '',
                        child: Text(tr('全部文件夹'),
                            style:
                                TextStyle(fontSize: 12, color: Colors.grey[300])),
                      ),
                      ...folders.map((f) => DropdownMenuItem(
                            value: f,
                            child: Text(f,
                                style: TextStyle(
                                    fontSize: 12, color: Colors.grey[300])),
                          )),
                    ],
                    onChanged: (v) {
                      setState(() => _drawerFolder = v ?? '');
                      _persistDrawerPrefs();
                    },
                  ),
                ),
              );
            }),
            Expanded(
              // v4 第 96 批：排序（置顶优先）+ 过滤（档位/文件夹/关键词）
              // 全部走 ConvMetaUi 纯函数；空态区分「无会话」与「筛选无结果」。
              child: Builder(builder: (_) {
                if (_conversations.isEmpty) {
                  return Center(
                      child: Text(tr('没有对话记录'),
                          style:
                              TextStyle(color: Colors.grey[600], fontSize: 13)));
                }
                final maps =
                    _conversations.map(_convMetaMap).toList();
                final visible = ConvMetaUi.filterDrawerConvs(maps,
                    filter: _drawerFilter,
                    folder: _drawerFolder,
                    query: _drawerQuery,
                    matchedIds: _contentMatchedIds);
                if (visible.isEmpty) {
                  return Center(
                      child: Text(tr('没有符合条件的会话'),
                          style:
                              TextStyle(color: Colors.grey[600], fontSize: 13)));
                }
                visible.sort((a, b) => ConvMetaUi.compareDrawerConvs(a, b,
                    pinnedIds: _pinnedIds));
                // 过滤/排序在 Map 视图上完成后，映射回原 Conversation 对象
                // （保持引用一致，长按菜单 indexOf 不失效）。
                final idToConv = {
                  for (final c in _conversations) c.id: c,
                };
                final ordered = [
                  for (final m in visible) idToConv[m['id']?.toString() ?? ''],
                ].whereType<Conversation>().toList();
                return ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: ordered.length,
                  itemBuilder: (ctx, i) {
                    final c = ordered[i];
// v4 审计批（第 97 批）：内存运行记录（当前生成中的实时态）。
                    final memRuns = c.id == _subAgentRunsConvId
                        ? sortSubAgentRuns(_subAgentRuns)
                        : const <SubAgentRun>[];
                    // v5 审计 P0-2：落库子会话树（历史委派记录——重启后
                    // 仍在；parent=当前会话 + meta.sub_agent 判定）。与内存
                    // 运行中记录合并：内存记录 id（callId/callId#i）与子会话
                    // id（sub-…）天然不撞，双源并集 = 运行中实时 + 历史。
                    final subConvs = _conversations
                        .where((sc) =>
                            sc.parent == c.id && sc.isSubAgentConv)
                        .toList()
                      ..sort((a, b) =>
                          ConvMetaUi.timeKey({'createdAt': a.createdAt})
                              .compareTo(
                                  ConvMetaUi.timeKey({'createdAt': b.createdAt})));
                    final childRuns = <SubAgentRun>[
                      ...memRuns,
                      for (final sc in subConvs)
                        SubAgentRun(
                          id: sc.id,
                          agentId: (sc.subAgentMeta?['agent_id'] ?? '')
                              .toString(),
                          task: sc.title,
                          status: switch (
                              (sc.subAgentMeta?['status'] ?? 'running')
                                  .toString()) {
                            'done' => SubAgentRunStatus.done,
                            'failed' => SubAgentRunStatus.failed,
                            _ => SubAgentRunStatus.running,
                          },
                          output: sc.messages.isNotEmpty
                              ? sc.messages.last.content
                              : '',
                          startedAtMs: ConvMetaUi.timeKey(
                              {'createdAt': sc.createdAt}),
                        ),
                    ];
                    final isActive = c.id == _currentConvId;
                    final isNew = widget.api.isNewConversation(c);
                    final pinned = _pinnedIds.contains(c.id);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                      GestureDetector(
                      // v1.4.2：长按菜单跟手——onLongPressStart 带手指坐标
                      // （ListTile 无此参数，包 GestureDetector）
                      onLongPressStart: (d) =>
                          _showConvMenu(c, d.globalPosition),
                      child: ListTile(
                        dense: true,
                        selected: isActive,
                        selectedTileColor: AppC.sheet2,
                        // v4 第 96 批：收藏星标 + 置顶图钉角标（Stack 定位，
                        // 不改 ListTile 结构）。
                        leading: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Icon(
                              isNew
                                  ? Icons.chat_outlined
                                  : Icons.chat_bubble,
                              size: 16,
                              color: isActive
                                  ? Brand.primary
                                  : Colors.grey[600],
                            ),
                            // 右下角微偏移，两角标错开：星标右下、图钉左上。
                            if (c.favorite)
                              const Positioned(
                                right: -4,
                                bottom: -4,
                                child: Icon(Icons.star,
                                    size: 10, color: Color(0xFFF5C518)),
                              ),
                            if (pinned)
                              Positioned(
                                left: -4,
                                top: -4,
                                child: Icon(Icons.push_pin,
                                    size: 10,
                                    color: Colors.grey[400]),
                              ),
                          ],
                        ),
                        title: Text(c.title, maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: isActive ? Colors.white : Colors.grey[400])),
                        onTap: () {
                          _selectConv(c.id);
                          Navigator.pop(context);
                        },
                      ),
                      ),
                      // v4 第 97 批：子代理子会话项（↵ 图标 + 缩进，点击进详情）。
                      for (final run in childRuns)
                        Padding(
                          padding: EdgeInsets.only(
                              left: subAgentIndent(1) + 34, right: 8),
                          child: InkWell(
                            onTap: () =>
                                showSubAgentDetailSheet(context,
                                    run: run,
                                    spec: _specOfAgent(run.agentId)),
                            child: Row(
                              children: [
                                Icon(Icons.keyboard_return,
                                    size: 14,
                                    color: _runStatusColor(run)),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    run.agentId.isNotEmpty
                                        ? run.agentId
                                        : run.task,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: _runStatusColor(run)),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                );
              }),
            ),
            // —— 底部：记忆库 / 调试器条状按钮（移到设置上方）——
            // v5 P2-19 修复：S-6 加第 6 个条状按钮（年度报告）后固定内容
            // 在小视口（600px 测试视口）下溢出 48px——六按钮改两列网格
            // （3 行 × 2 列），纵向省约 230px，根治 RenderFlex 溢出。
            Divider(color: Colors.grey[900], height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Column(
                children: [
                  Row(children: [
                    Expanded(
                        child: _drawerStripButton(
                            Icons.auto_awesome_outlined,
                            tr('记忆库'),
                            tr('自动与手动记忆 · DevLog'),
                            () => Navigator.push(context,
                                MaterialPageRoute(builder: (_) =>
                                    MemoryScreen(api: widget.api))))),
                    const SizedBox(width: 6),
                    Expanded(
                        child: _drawerStripButton(
                            Icons.bug_report_outlined,
                            tr('调试器'),
                            // v1.4.1：进入真正的四 tab 调试器
                            // （权限/工作模式/电池/终端）
                            tr('权限 · 工作模式 · 电池 · 终端'),
                            () => Navigator.push(context,
                                MaterialPageRoute(builder: (_) =>
                                    DebugScreen(api: widget.api))))),
                  ]),
                  const SizedBox(height: 6),
                  Row(children: [
                    // v1.4.29：原生能力矩阵（P1 第二层 8 项 + B 类 10 项）。
                    // 诚实骨架页：系统级真执行需真机 + 用户授权，本页不显示假 ✅。
                    // loadSummary 走后端真实能力矩阵；loadProbe 真机探测经后端
                    // 归一化，通道缺失 / 异常一律如实 needs_device，绝不伪造。
                    Expanded(
                        child: _drawerStripButton(
                            Icons.developer_board_outlined,
                            tr('原生能力'),
                            tr('能力骨架状态 · 需真机授权'),
                            () => Navigator.push(context,
                                MaterialPageRoute(builder: (_) =>
                                    NativeCapabilitiesScreen(
                                      loadSummary: () =>
                                          widget.api.nativeCapabilitiesV29(),
                                      loadProbe: () => _nativeProbeV29(),
                                    ))))),
                    const SizedBox(width: 6),
                    // v1.4.30：会话编排与创作（并行任务 / 群聊 / 角色卡 / 代码 Diff）。
                    // 四段全部真实调用后端 REST，失败如实显示，不本地伪造结果。
                    // 文案走独立词条 os()，不碰主字典 tr()，避免 i18n 断言冲突。
                    Expanded(
                        child: _drawerStripButton(
                            Icons.account_tree_outlined,
                            os('会话编排与创作'),
                            os('并行任务') +
                                ' · ' +
                                os('多角色群聊') +
                                ' · ' +
                                os('角色卡') +
                                ' · ' +
                                os('代码 Diff'),
                            () => Navigator.push(context,
                                MaterialPageRoute(builder: (_) =>
                                    OrchestrationScreen(
                                        api: widget.api))))),
                  ]),
                  const SizedBox(height: 6),
                  Row(children: [
                    // v3 报告 B8（第六十批）：消息收藏夹（跨会话收藏 + 备注）。
                    Expanded(
                        child: _drawerStripButton(
                            Icons.star_border,
                            tr('收藏夹'),
                            tr('长按消息收藏 · 跨会话 · 可备注'),
                            () => Navigator.push(context,
                                MaterialPageRoute(builder: (_) =>
                                    MessageFavoritesScreen(
                                        api: widget.api,
                                        // v5 P2-21：跳转源会话——
                                        // 切换当前会话并关抽屉回聊天页。
                                        onJumpToConv: (convId) {
                                          if (convId.isEmpty) return;
                                          _selectConv(convId);
                                          Navigator.pop(context);
                                        }))))),
                    const SizedBox(width: 6),
                    // v5 S-6：年度报告（数据契约 13 段 · 年份切换）。
                    Expanded(
                        child: _drawerStripButton(
                            Icons.auto_graph,
                            tr('年度报告'),
                            tr('这一年的对话 · Token · 工具全记录'),
                            () => Navigator.push(context,
                                MaterialPageRoute(builder: (_) =>
                                    AnnualReportScreen(
                                        api: widget.api))))),
                  ]),
                ],
              ),
            ),
            // —— 底部：关于 / 设置（对调：关于左、设置右）——
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.grey[400],
                        side: const BorderSide(color: Color(0xFF2A2A2A)),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                      onPressed: () => _showAboutDialog(),
                      icon: const Icon(Icons.info_outline, size: 15),
                      label: Text(tr('关于'), style: TextStyle(fontSize: 12)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.grey[400],
                        side: const BorderSide(color: Color(0xFF2A2A2A)),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                      onPressed: () => Navigator.push(context,
                          MaterialPageRoute(builder: (_) => SettingsScreen(api: widget.api))),
                      icon: const Icon(Icons.settings_outlined, size: 15),
                      label: Text(tr('设置'), style: TextStyle(fontSize: 12)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _drawerStripButton(
      IconData icon, String title, String subtitle, VoidCallback onTap) {
    return Material(
      color: AppC.card2,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              Icon(icon, size: 17, color: Brand.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w500)),
                    Text(subtitle,
                        style: TextStyle(
                            fontSize: 10, color: Colors.grey[600])),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 14, color: Colors.grey[700]),
            ],
          ),
        ),
      ),
    );
  }

  void _showAboutDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bolt, size: 20, color: Brand.blue),
            const SizedBox(width: 6),
            ShaderMask(
              shaderCallback: (b) => Brand.logoGradient.createShader(b),
              child: const Text('AGN Studios',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.white)),
            ),
          ],
        ),
        content: Text(
            tr('AGN Studios v1.1.0\n\n自给自足的 AI 助手：Flutter 前端 + 进程内嵌真实后端（agn-server），\n单 APK 即为完整可用应用，数据本地 JSON 持久化。\n\nAGN Studios 原创 UI'),
            style: TextStyle(fontSize: 13, height: 1.6)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('关闭'),
                  style: TextStyle(color: Brand.primary))),
        ],
      ),
    );
  }

  /// v1.4.0：长按会话 → 右键样式菜单（归档 / 分支复制 / 删除+确认），
  /// 不再使用屏幕底部弹层。
  /// v1.4.2：菜单跟手——出现在长按手指附近（旧实现固定在右侧区域），
  /// 按屏幕边界夹紧防止溢出。
  void _showConvMenu(Conversation c, Offset pressPos) {
    final size = MediaQuery.of(context).size;
    // v4 第 96 批：锁定会话菜单切换态文案。
    final isPinned = _pinnedIds.contains(c.id);
    final isFav = c.favorite;
    final isLocked = c.locked;
    // 菜单约 200×150，显示在手指左上方偏移一点；贴边时翻转到另一侧
    final dx = pressPos.dx > size.width - 230 ? pressPos.dx - 210 : pressPos.dx;
    final dy = pressPos.dy > size.height - 190 ? pressPos.dy - 170 : pressPos.dy;
    showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(dx, dy, 8, 8),
      color: AppC.sheet,
      items: [
        // v4 第 96 批（13-H #4/#5）：置顶/收藏/锁定/文件夹（追加，
        // 不破坏既有项；归档已有）。删除仍排最后（危险区）。
        PopupMenuItem(
            value: 'pin',
            height: 42,
            child: Row(children: [
              Icon(isPinned ? Icons.push_pin : Icons.push_pin_outlined,
                  size: 16, color: AppC.fg),
              const SizedBox(width: 10),
              Text(isPinned ? tr('取消置顶') : tr('置顶'),
                  style: TextStyle(fontSize: 13, color: AppC.fg)),
            ])),
        PopupMenuItem(
            value: 'favorite',
            height: 42,
            child: Row(children: [
              Icon(isFav ? Icons.star : Icons.star_border,
                  size: 16, color: AppC.fg),
              const SizedBox(width: 10),
              Text(isFav ? tr('取消收藏') : tr('收藏'),
                  style: TextStyle(fontSize: 13, color: AppC.fg)),
            ])),
        PopupMenuItem(
            value: 'lock',
            height: 42,
            child: Row(children: [
              Icon(isLocked ? Icons.lock : Icons.lock_open,
                  size: 16, color: AppC.fg),
              const SizedBox(width: 10),
              Text(isLocked ? tr('解锁') : tr('锁定'),
                  style: TextStyle(fontSize: 13, color: AppC.fg)),
            ])),
        PopupMenuItem(
            value: 'folder',
            height: 42,
            child: Row(children: [
              Icon(Icons.folder_outlined, size: 16, color: AppC.fg),
              const SizedBox(width: 10),
              Text(tr('移入文件夹'),
                  style: TextStyle(fontSize: 13, color: AppC.fg)),
            ])),
        // v4 需求清单六章（第一百批）：会话模式子菜单入口（三选）。
        // 已有消息的会话模式已锁定——入口仍显示（灰化 + 提示），点开弹提示。
        PopupMenuItem(
            value: 'convMode',
            height: 42,
            child: Row(children: [
              Icon(Icons.tune, size: 16, color: AppC.fg),
              const SizedBox(width: 10),
              Expanded(
                child: Text(tr('会话模式'),
                    style: TextStyle(fontSize: 13, color: AppC.fg)),
              ),
              Text(
                  tr(_convModeLabel(c.mode)),
                  style: TextStyle(fontSize: 11, color: Colors.grey[500])),
            ])),
        // v5 P1-9：tag 编辑入口（逗号分隔输入对话框）。
        PopupMenuItem(
            value: 'tags',
            height: 42,
            child: Row(children: [
              Icon(Icons.label_outline, size: 16, color: AppC.fg),
              const SizedBox(width: 10),
              Expanded(
                child: Text(tr('标签'),
                    style: TextStyle(fontSize: 13, color: AppC.fg)),
              ),
              Text(
                  c.tags.isEmpty ? tr('未设置') : c.tags.take(2).join(','),
                  style: TextStyle(fontSize: 11, color: Colors.grey[500])),
            ])),
        PopupMenuItem(
            value: 'archive',
            height: 42,
            child: Row(children: [
              Icon(
                  // v5 P2-6：归档态切换图标/文案（双写语义）。
                  c.archived || c.group == '归档'
                      ? Icons.unarchive_outlined
                      : Icons.inventory_2_outlined,
                  size: 16,
                  color: AppC.fg),
              SizedBox(width: 10),
              Text(
                  c.archived || c.group == '归档' ? tr('取消归档') : tr('归档'),
                  style: TextStyle(fontSize: 13, color: AppC.fg)),
            ])),
        PopupMenuItem(
            value: 'exportPng',
            height: 42,
            child: Row(children: [
              Icon(Icons.image_outlined, size: 16, color: AppC.fg),
              SizedBox(width: 10),
              Text(tr('导出图片'),
                  style: TextStyle(fontSize: 13, color: AppC.fg)),
            ])),
        PopupMenuItem(
            value: 'branch',
            height: 42,
            child: Row(children: [
              Icon(Icons.account_tree_outlined, size: 16, color: AppC.fg),
              SizedBox(width: 10),
              Text(tr('分支（复制当前对话）'),
                  style: TextStyle(fontSize: 13, color: AppC.fg)),
            ])),
        PopupMenuItem(
            value: 'delete',
            height: 42,
            child: Row(children: [
              Icon(Icons.delete_outline, size: 16, color: AppC.err),
              SizedBox(width: 10),
              Text(tr('删除'), style: TextStyle(fontSize: 13, color: AppC.err)),
            ])),
      ],
    ).then((action) async {
      if (!mounted || action == null) return;
      switch (action) {
        case 'pin':
          await _togglePin(c);
          if (mounted) {
            _snack(_pinnedIds.contains(c.id) ? tr('已置顶') : tr('已取消置顶'));
          }
          break;
        case 'favorite':
          await _patchConvMeta(c, {'favorite': !isFav});
          if (mounted) {
            _snack(!isFav ? tr('已收藏') : tr('已取消收藏'));
          }
          break;
        case 'lock':
          await _patchConvMeta(c, {'locked': !isLocked});
          if (mounted) {
            _snack(!isLocked ? tr('已锁定') : tr('已解锁'));
          }
          break;
        case 'folder':
          await _pickFolder(c);
          break;
        // v4 第一百批：会话模式选择——空会话可选，有消息则锁定提示。
        case 'convMode':
          if (isConvModeLocked(c.messages)) {
            _snack(tr('已有消息，模式已锁定'));
            break;
          }
          await _pickConvMode(c);
          break;
        // v5 P1-9：tag 编辑（逗号分隔多 tag；空 = 清除全部）。
        case 'tags':
          await _editConvTags(c);
          break;
        case 'archive':
          // v5 P2-6：归档双写语义统一——归档 = archived:true + group:'归档'
          // 双写（此前只写 group，服务端 archived bool 双轨并存语义混乱：
          // 侧栏 hiddenInDrawer 双读、旧数据只占一个也能显示）。取消归档 =
          // 双清（archived:false + group 回退原组）。
          if (c.archived || c.group == '归档') {
            // 取消归档：双清 + 恢复前组（无法追溯原组 → 默认空 = 全部）。
            final restoreGroup = c.group == '归档' ? '' : c.group;
            try {
              await widget.api.updateConversationMeta(
                  c.id, {'archived': false});
              await widget.api.updateGroup(c.id, restoreGroup);
            } catch (_) {/* 双写失败静默——本地状态仍更新 */}
            if (!mounted) return;
            setState(() {
              _conversations[_conversations.indexOf(c)] = c.copyWith(
                  archived: false, group: restoreGroup);
            });
            _snack(tr('已取消归档'));
          } else {
            try {
              await widget.api.updateConversationMeta(
                  c.id, {'archived': true});
              await widget.api.updateGroup(c.id, '归档');
            } catch (_) {/* 双写失败静默——本地状态仍更新 */}
            if (!mounted) return;
            setState(() {
              _conversations[_conversations.indexOf(c)] = c.copyWith(
                  archived: true, group: '归档');
            });
            _snack(tr('已归档（侧滑栏列表已隐藏）'));
          }
          break;
        case 'exportPng':
          // v1.4.34 审计 L4：会话导出 PNG 长图。
          try {
            final full = await widget.api.getConversation(c.id);
            final png = await exportConversationPng(
                title: c.title, messages: full.messages);
            final stamp = DateTime.now();
            final name =
                'agn-${stamp.month}${stamp.day}-${stamp.hour}${stamp.minute}${stamp.second}.png';
            final dir = await getApplicationDocumentsDirectory();
            final path = await savePngFile(png, '${dir.path}/$name');
            if (!mounted) return;
            _snack(png.notes.isEmpty
                ? trParams('已导出图片：{p0}', {'p0': path})
                : trParams('已导出（{p0}）：{p1}', {'p0': png.notes.first, 'p1': path}));
          } catch (e) {
            if (!mounted) return;
            _snack(trParams('导出失败: {p0}', {'p0': e}));
          }
          break;
        case 'branch':
          try {
            final full = await widget.api.getConversation(c.id);
            final branch =
                await widget.api.createConversation(trParams('分支：{p0}', {'p0': c.title}));
            for (final m in full.messages) {
              await widget.api.appendMessage(branch.id, m);
            }
            if (!mounted) return;
            await _loadData();
            _snack(tr('已复制当前对话为新分支'));
          } catch (e) {
            _snack(trParams('分支创建失败: {p0}', {'p0': e}));
          }
          break;
        case 'delete':
          // v4 第 96 批：锁定会话删除拦截（meta.locked → 拒绝删除/清空）。
          if (ConvMetaUi.shouldBlockDeletion(_convMetaMap(c))) {
            _snack(tr('已锁定，请先解锁再删除'));
            break;
          }
          final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: AppC.card,
              title: Text(tr('删除对话？'), style: TextStyle(fontSize: 15)),
              content: Text(trParams('「{p0}」将被永久删除，不可恢复。', {'p0': c.title}),
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text(tr('取消'))),
                TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(tr('删除'),
                        style: TextStyle(color: AppC.err))),
              ],
            ),
          );
          if (ok != true) return;
          await widget.api.deleteConversation(c.id);
          if (!mounted) return;
          setState(() => _conversations.removeWhere((e) => e.id == c.id));
          if (_currentConvId == c.id) {
            _currentConvId = null;
            _currentConv = null;
          }
          _snack(tr('已删除'));
          break;
      }
    });
  }
}

class _Attachment {
  final String name;
  final IconData icon;
  final String? storedName; // 后端存储名（远程模式真实上传后返回）
  final bool isImage;
  final String? localPath; // 本地文件路径（图片预览用）
  _Attachment({required this.name, required this.icon,
      this.storedName, this.isImage = false, this.localPath});
}

// ================================================================
// 最近图片磁贴（真实相册缩略图；点击 → 取原图上传为附件）
// ================================================================
class _RecentImageTile extends StatefulWidget {
  final AssetEntity asset;
  // v1.2.3：异步签名——此前为 void Function，_attachPickedFile 里的任何
  // 异常（Isolate 读取/上传）都变成无人 await 的 Future，被静默吞掉，
  // 表现为"点了没反应"
  final Future<void> Function(File file) onPicked;
  const _RecentImageTile({required this.asset, required this.onPicked});

  @override
  State<_RecentImageTile> createState() => _RecentImageTileState();
}

class _RecentImageTileState extends State<_RecentImageTile> {
  Uint8List? _thumb;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadThumb();
  }

  Future<void> _loadThumb() async {
    try {
      final data = await widget.asset.thumbnailDataWithSize(
        const ThumbnailSize(220, 220),
        quality: 80,
      );
      if (mounted && data != null) setState(() => _thumb = data);
    } catch (_) {}
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      // photo_manager 3.x：优先取原始文件，退化到字节流落临时文件
      File? file = await widget.asset.file;
      // v1.2.3：部分 ROM 的 asset.file 返回 content:// URI——File API 读不了
      // （File读取/Isolate.run 都会炸），统一改走字节流落临时文件
      if (file != null && file.path.startsWith('content://')) {
        file = null;
      }
      if (file == null) {
        // originBytes 是唯一跨 ROM 稳定的字节源（loadAsync 在 3.12 已移除）
        final bytes = await widget.asset.originBytes;
        if (bytes == null) throw Exception(tr('无法读取图片数据（相册权限或文件已移动）'));
        final tmp = File(
            '${Directory.systemTemp.path}/agn-pick-${DateTime.now().millisecondsSinceEpoch}.jpg');
        await tmp.writeAsBytes(bytes);
        file = tmp;
      }
      // await：读取/上传链路的失败会被下方 catch 捕获并提示
      await widget.onPicked(file);
    } catch (e) {
      if (mounted) {
        TopToast.show(context, trParams('图片添加失败: {p0}', {'p0': e}));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _pick,
      child: Container(
        width: 88, height: 88,
        decoration: BoxDecoration(
          color: const Color(0xFF242424),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppC.border, width: 0.7),
        ),
        clipBehavior: Clip.antiAlias,
        child: _busy
            ? const Center(
                child: SizedBox(
                    width: 18, height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2)))
            : _thumb != null
                ? Image.memory(_thumb!, fit: BoxFit.cover)
                : const Center(
                    child: Icon(Icons.image_outlined,
                        size: 22, color: Colors.white38)),
      ),
    );
  }
}

// ================================================================
// 发送按钮外圈 —— 上下文占用圆环（越满越红，参考  压缩历史旁小圆环）
// ================================================================
class _ContextRingPainter extends CustomPainter {
  final double ratio; // 0~1
  final Color color;

  _ContextRingPainter({required this.ratio, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;
    // 底环（暗）
    final bgPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..color = Colors.white.withOpacity(0.10);
    canvas.drawCircle(c, r, bgPaint);
    // 进度环（从顶部顺时针）
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r),
      -3.14159 / 2, // 顶部起点
      3.14159 * 2 * ratio.clamp(0.02, 1.0),
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(_ContextRingPainter old) =>
      old.ratio != ratio || old.color != color;
}

// ================================================================
// 推理等级面板（锚定浮层）—— 抄 ：
// 能量滑条四档 low/medium/high/Ultra（可点可拖）+ 闪电模式开关
// （默认关）+ 车队 tok/s 读数；无玻璃特效。
// Ultra 不出现在模型目录：选中时实际写回最高真实档（high）。
// ================================================================
/// 聊天气泡「尾巴」小三角（用户气泡左下 / AI 气泡左上）
class _BubbleTailPainter extends CustomPainter {
  final Color color;
  final bool flip; // true = AI 侧（朝左），false = 用户侧（朝右）
  const _BubbleTailPainter({required this.color, required this.flip});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final path = Path();
    if (flip) {
      path.moveTo(size.width, 0);
      path.lineTo(size.width, size.height);
      path.lineTo(0, size.height);
    } else {
      path.moveTo(0, 0);
      path.lineTo(size.width, 0);
      path.lineTo(0, size.height);
    }
    path.close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_BubbleTailPainter old) =>
      old.color != color || old.flip != flip;
}

// ================================================================
// 思考卡片 — 方框边缘样式（折叠态只显示「思考（用时x秒）」标题行）
// ================================================================
class _ThinkingCard extends StatefulWidget {
  final String text;
  final int? thinkingMs; // 实测思考耗时（无则隐藏时长）
  // v1.4.18：思考进行中（流式）——标题显示「思考中 · x 秒」并每秒刷新；
  // 结束后由父级传入定格 ms 自动转静态。
  final bool live;
  const _ThinkingCard({required this.text, this.thinkingMs, this.live = false});

  @override
  State<_ThinkingCard> createState() => _ThinkingCardState();
}

class _ThinkingCardState extends State<_ThinkingCard> {
  bool _open = false;
  Timer? _tick; // v1.4.18：live 计时驱动（上游不吐 token 时时间也在走）
  late final DateTime _liveStart = DateTime.now();

  @override
  void initState() {
    super.initState();
    if (widget.live) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void didUpdateWidget(covariant _ThinkingCard old) {
    super.didUpdateWidget(old);
    // 思考结束（live → 静态）：停表
    if (!widget.live && _tick != null) {
      _tick!.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// v1.4.19：取文本最后 [n] 行（思考流式时自动跟随最新内容）
  String _tailLines(String text, int n) {
    final lines = text.split('\n');
    return lines.length <= n ? text : lines.sublist(lines.length - n).join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final ms = widget.thinkingMs;
    final seconds = ms == null ? null : (ms / 1000);
    final title = widget.live
        ? trParams('思考中 · {p0} 秒',
            {'p0': DateTime.now().difference(_liveStart).inSeconds})
        : seconds != null
            ? trParams('思考（用时 {p0} 秒）', {
                'p0':
                    seconds < 10 ? seconds.toStringAsFixed(1) : seconds.round()
              })
            : tr('思考');
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppC.card2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppC.border, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  Icon(Icons.psychology_outlined,
                      size: 13, color: Brand.secondary),
                  const SizedBox(width: 6),
                  Text(title,
                      style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFB9A8F9))),
                  const Spacer(),
                  Icon(
                    _open
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 15,
                    color: Colors.grey[600],
                  ),
                ],
              ),
            ),
          ),
          if (widget.live || _open)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: Text(
                // v1.4.19：思考进行中默认自动展开**最后五行**（滚动跟随最新
                // 思考），点击标题切换为完整全文；结束后回到默认折叠态
                widget.live && !_open
                    ? _tailLines(widget.text, 5)
                    : widget.text,
                style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: Colors.grey[500],
                    fontStyle: FontStyle.italic),
              ),
            ),
        ],
      ),
    );
  }
}

// ================================================================
// 工具调用卡片 — 「工具调用(n)」+ 每条调用名称/参数/结果
// ================================================================
/// v4 第 101 批：chat 模式工具卡折叠为单行灰字「已使用工具 N 次」，
/// 点击展开原卡（[child] 即完整工具卡渲染产物）。展开状态归本组件内部管理，
/// 不污染消息级状态。
class _ChatToolSummary extends StatefulWidget {
  final int count;
  final Widget child;
  const _ChatToolSummary({required this.count, required this.child});
  @override
  State<_ChatToolSummary> createState() => _ChatToolSummaryState();
}

class _ChatToolSummaryState extends State<_ChatToolSummary> {
  bool _open = false;
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.build_outlined, size: 12, color: AppC.fg3),
                const SizedBox(width: 5),
                Text(tr(toolUsageLabel(widget.count)),
                    style: TextStyle(fontSize: 10.5, color: AppC.fg3)),
                const SizedBox(width: 2),
                Icon(
                  _open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                  size: 13,
                  color: AppC.fg3,
                ),
              ],
            ),
          ),
        ),
        if (_open) ...[const SizedBox(height: 4), widget.child],
      ],
    );
  }
}

class _ToolCallsCard extends StatefulWidget {
  final List<ToolCall> calls;
  const _ToolCallsCard({required this.calls});
  @override
  State<_ToolCallsCard> createState() => _ToolCallsCardState();
}

class _ToolCallsCardState extends State<_ToolCallsCard> {
  bool _collapsed = false; // v1.4.0：点击卡片头可折叠

  String _argsSummary(ToolCall tc) {
    final a = tc.arguments;
    if (a is Map) {
      return a.values.map((v) => '$v').join(' · ');
    }
    return '$a';
  }

  @override
  Widget build(BuildContext context) {
    final calls = widget.calls;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppC.card2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppC.border, width: 0.8),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: InkWell(
        onTap: () => setState(() => _collapsed = !_collapsed),
        borderRadius: BorderRadius.circular(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.build_outlined,
                    size: 13, color: Brand.primaryDeep),
                const SizedBox(width: 6),
                Text(trParams('工具调用({p0})', {'p0': calls.length}),
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppC.link)),
                const Spacer(),
                Icon(
                  _collapsed
                      ? Icons.keyboard_arrow_down
                      : Icons.keyboard_arrow_up,
                  size: 14,
                  color: Colors.grey[600],
                ),
              ],
            ),
            if (!_collapsed) ...[
              const SizedBox(height: 6),
              for (final tc in calls)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        tc.success == false
                            ? Icons.error_outline
                            : tc.success == null
                                ? Icons.hourglass_top
                                : Icons.check_circle_outline,
                        size: 12,
                        color: tc.success == false
                            ? AppC.err
                            : tc.success == null
                                ? AppC.warn
                                : AppC.ok,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${tc.name}  ${_argsSummary(tc)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5,
                              height: 1.4,
                              color: AppC.fgMono,
                              fontFamily: 'monospace'),
                        ),
                      ),
                    ],
                  ),
                ),
              // v1.4.0：工具输出全文可展开查看（不截断显示）
              for (final tc in calls)
                if ((tc.result ?? '').isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, left: 18),
                    child: Text(
                      tc.result!,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 10.5,
                          height: 1.4,
                          color: Color(0xFF9CA3AF),
                          fontFamily: 'monospace'),
                    ),
                  ),
            ],
          ],
        ),
      ),
    );
  }
}

class _GenStats {
  final int promptTokens;
  final int completionTokens;
  final int ttftMs;
  final int totalMs;
  final double tps;
  const _GenStats({
    required this.promptTokens,
    required this.completionTokens,
    required this.ttftMs,
    required this.totalMs,
    required this.tps,
  });
}

/// v3 审计 §7.5（第七十三批）：授权卡「允许」按钮字体（顶层 const，
/// l10n tr() 非 const——样式抽离保 const 语义，零 analyze 新增）。
const TextStyle _kAllowBtnStyle =
    TextStyle(fontSize: 12, color: Colors.black);

/// v3 审计 §7.5（第七十三批）：工具确认门授权卡气泡。
///
/// - 三按钮：允许 / 本任务不再询问（allow_always）/ 拒绝；
/// - 倒计时进度条 + 秒文案（后端事件 timeout_sec 初始化，1s 刷新）；
/// - 超时自动变拒绝态（本地倒计时到 0；后端同时按超时=拒绝兜底——
///   即使本地错过（息屏/卡顿），后端 30s 无回传也会如实拒绝，不阻塞生成）；
/// - 已决定后按钮禁用（防重复回传）。
class _ConfirmCard extends StatefulWidget {
  final ConfirmCardState state;
  final void Function(ConfirmChoice) onDecide;
  const _ConfirmCard({required this.state, required this.onDecide});
  @override
  State<_ConfirmCard> createState() => _ConfirmCardState2();
}

class _ConfirmCardState2 extends State<_ConfirmCard> {
  late int _remainingMs;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _remainingMs = widget.state.remainingMs;
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (t) {
      if (!mounted || widget.state.settled) {
        t.cancel();
        return;
      }
      setState(() => _remainingMs -= 250);
      if (_remainingMs <= 0) {
        // 前端本地超时定格为拒绝态（后端同口径兜底）。
        setState(() => _remainingMs = 0);
        t.cancel();
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final settled = s.settled || _remainingMs <= 0;
    final total = s.remainingMs <= 0 ? 1 : s.remainingMs;
    final prog = progressValue(_remainingMs, total);
    // 参数摘要（首 4 项，每项截 60 字——与既有确认弹窗同口径）。
    final argDesc = s.args.entries.take(4).map((e) {
      final v = e.value.toString();
      return '${e.key}: ${v.length > 60 ? '${v.substring(0, 60)}…' : v}';
    }).join('\n');
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppC.card2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: s.timedOut || s.choice == ConfirmChoice.deny
                ? AppC.err
                : AppC.border,
            width: 0.8),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.verified_user_outlined,
                size: 13, color: Brand.primaryDeep),
            const SizedBox(width: 6),
            Text(tr('AI 请求执行工具'),
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppC.link)),
            const Spacer(),
            if (settled)
              Icon(
                s.timedOut || s.choice == ConfirmChoice.deny
                    ? Icons.block_outlined
                    : Icons.check_circle_outline,
                size: 13,
                color: s.timedOut || s.choice == ConfirmChoice.deny
                    ? AppC.err
                    : AppC.ok,
              ),
          ]),
          const SizedBox(height: 6),
          Text(trParams('工具：{p0}', {'p0': s.tool}),
              style: const TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w600)),
          if (argDesc.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppC.sheet2,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(argDesc,
                  style:
                      TextStyle(fontSize: 11, color: AppC.fg2, height: 1.5)),
            ),
          ],
          const SizedBox(height: 8),
          if (!settled) ...[
            // 倒计时进度条 + 秒文案
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: SizedBox(
                height: 4,
                width: double.infinity,
                child: LinearProgressIndicator(
                  value: prog,
                  minHeight: 4,
                  backgroundColor: AppC.sheet2,
                  valueColor: AlwaysStoppedAnimation(
                      prog < 0.25 ? AppC.warn : Brand.primary),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              countdownText(_remainingMs, tr),
              style: TextStyle(fontSize: 10.5, color: AppC.fg2),
            ),
            const SizedBox(height: 8),
            // 三按钮：拒绝 / 本任务不再询问 / 允许
            Row(children: [
              Expanded(
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 34),
                  ),
                  onPressed: () => widget.onDecide(ConfirmChoice.deny),
                  child: Text(tr('拒绝'),
                      style: TextStyle(
                          fontSize: 12, color: AppC.err)),
                ),
              ),
              Expanded(
                flex: 2,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 34),
                  ),
                  onPressed: () => widget.onDecide(ConfirmChoice.allowAlways),
                  child: Text(tr('本任务不再询问'),
                      style: TextStyle(
                          fontSize: 11, color: AppC.fg2)),
                ),
              ),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: Brand.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 34)),
                  onPressed: () => widget.onDecide(ConfirmChoice.allow),
                  child: Text(tr('允许'), style: _kAllowBtnStyle),
                ),
              ),
            ]),
          ] else ...[
            // 已决定/超时态：状态文案定格
            Text(
              s.settled
                  ? tr(settledStateTextKey(s))
                  : tr('确认超时，已自动拒绝'),
              style: TextStyle(
                  fontSize: 11,
                  color: s.timedOut || s.choice == ConfirmChoice.deny
                      ? AppC.err
                      : AppC.ok),
            ),
          ],
        ],
      ),
    );
  }
}

/// 调试器页面 —— 权限 / 调试 / 电池优化 / 终端 四个 tab。
///
/// - 权限：存储/悬浮窗/位置/相机/麦克风/通知的检测与申请（permission_handler
///   + 原生悬浮窗通道）
/// - 调试：调试器等级（Normal / Shizuku / Dhizuku/Owner / ROOT）状态与授权
/// - 电池优化：自启动（厂商适配跳转）/ 无限制电池用量
/// - 终端：Termux（RUN_COMMAND 协议连接）/ 内置 Ubuntu 终端（rootfs 下载安装）
///
/// 状态持久化在 api.config（debugger.level / terminal.kind），对话工具调用
/// 按等级提权（root → su -c）。
library;

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart' as pm;
import '../services/agn_api.dart';
import '../services/crash_channel.dart';
import '../services/agn_theme.dart';
import '../services/brand.dart';
import '../services/floating_chat_channel.dart';
// v5 审计 S-5：浮窗语音通话（ASR 事件 + 设置读取）。
import '../services/voice_service.dart';
import '../services/voice_settings.dart';
import '../services/system_channel.dart';
import '../widgets/top_toast.dart';
import '../l10n/app_strings.dart';

class DebugScreen extends StatefulWidget {
  final AgnApi api;
  const DebugScreen({super.key, required this.api});

  @override
  State<DebugScreen> createState() => _DebugScreenState();
}

class _DebugScreenState extends State<DebugScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final TabController _tab =
      TabController(length: 4, vsync: this);

  // —— 调试 tab 状态 ——
  String _level = 'normal'; // normal / shizuku / dhizuku / root
  bool _shizukuInstalled = false;
  bool _shizukuRunning = false; // server binder 存活
  bool _shizukuGranted = false; // v1.4.6：已授权（与"服务运行"分开判定）
  bool _dhizukuInstalled = false;
  bool _dhizukuRunning = false;
  bool _dhizukuGranted = false;
  bool _deviceOwner = false;
  String? _rootManager; // magisk / kernelsu / apatch / null
  bool _hasRoot = false;
  bool _checkingDebug = true;

  // —— 电池 tab 状态 ——
  bool _batteryIgnore = false;

  // —— 终端 tab 状态 ——
  String _termKind = 'termux'; // termux / builtin
  bool _termuxInstalled = false;
  bool _builtinInstalled = false;
  bool _installingRootfs = false;
  double? _rootfsProgress; // null = 未知进度
  String? _rootfsError; // v1.4.2：安装失败完整原因（持久显示，可复制）

  @override
  void initState() {
    super.initState();
    // v1.4.6：页面生命周期监听——从 Shizuku/Dhizuku 授权弹窗（或对方应用）
    // 返回本页时立即重新检测，不再需要手动刷新。
    WidgetsBinding.instance.addObserver(this);
    final cfg = widget.api.configSnapshot;
    final dbg = Map<String, dynamic>.from(
        (cfg['debugger'] ?? <String, dynamic>{}) as Map);
    _level = (dbg['level'] ?? 'normal').toString();
    final term = Map<String, dynamic>.from(
        (cfg['terminal'] ?? <String, dynamic>{}) as Map);
    _termKind = (term['kind'] ?? 'termux').toString();
    _builtinInstalled = term['builtin_installed'] == true;
    _refreshAll();
  }

  Future<void> _saveCfg(String section, String key, Object value) async {
    await widget.api.patchConfig({
      section: {key: value},
    });
  }

  Future<void> _refreshAll() async {
    await _refreshDebug();
    await _refreshBattery();
    await _refreshTerminal();
  }

  Future<void> _refreshDebug() async {
    _shizukuInstalled =
        await SystemChannel.isAppInstalled('moe.shizuku.privileged.api');
    _shizukuRunning =
        _shizukuInstalled && await SystemChannel.shizukuServerRunning();
    // v1.4.6：授权状态独立检测（官方 checkSelfPermission）——旧实现 Dhizuku
    // 还误用了 Shizuku 的探测器，且两者都因反射 hidden API 恒为 false。
    _shizukuGranted = _shizukuRunning &&
        await SystemChannel.shizukuPermissionGranted();
    _dhizukuInstalled = await SystemChannel.isAppInstalled('com.rosan.dhizuku');
    _dhizukuRunning =
        _dhizukuInstalled && await SystemChannel.dhizukuServerRunning();
    _dhizukuGranted =
        _dhizukuRunning && await SystemChannel.dhizukuPermissionGranted();
    _deviceOwner = await SystemChannel.isDeviceOwner();
    _rootManager = await SystemChannel.rootManagerType();
    _hasRoot = await SystemChannel.hasRoot();
    if (mounted) setState(() => _checkingDebug = false);
  }

  Future<void> _refreshBattery() async {
    _batteryIgnore = await SystemChannel.isIgnoringBatteryOptimizations();
    if (mounted) setState(() {});
  }

  Future<void> _refreshTerminal() async {
    _termuxInstalled = await SystemChannel.isAppInstalled('com.termux');
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // v1.4.6：授权弹窗点击后回到本页 → 立即重检授权状态
    if (state == AppLifecycleState.resumed) {
      _refreshDebug();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tab.dispose();
    super.dispose();
  }

  // ================================================================
  // 通用小组件
  // ================================================================

  Widget _statusLine(String text,
      {required _St st, String? detail}) {
    final (icon, color) = switch (st) {
      _St.ok => ('✓', StatusColors.green),
      _St.warn => ('⚠️', StatusColors.yellow),
      _St.err => ('✕', StatusColors.red),
      _St.info => ('·', Colors.grey),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(icon, style: TextStyle(fontSize: 13, color: color)),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(TextSpan(children: [
              TextSpan(text: text,
                  style: TextStyle(fontSize: 13, color: color)),
              if (detail != null)
                TextSpan(text: '  $detail',
                    style: TextStyle(fontSize: 11, color: Colors.grey[600])),
            ])),
          ),
        ],
      ),
    );
  }

  Widget _actionBtn(String label, VoidCallback onTap, {Color? color}) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          foregroundColor: color ?? Brand.primary,
          side: BorderSide(color: color ?? Brand.primary.withOpacity(0.5)),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Text(label, style: const TextStyle(fontSize: 12)),
      ),
    );
  }

  Widget _card(String title, List<Widget> children) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1B1B1B),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF2A2A2E), width: 0.7),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  // ================================================================
  // Tab 1：权限
  // ================================================================

  Future<pm.PermissionStatus> _permStatus(pm.Permission p) =>
      p.status;

  Widget _permRow(String title, pm.Permission perm,
      {bool isOverlay = false}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF222226),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(title, style: const TextStyle(fontSize: 13)),
          ),
          FutureBuilder<pm.PermissionStatus>(
            future: isOverlay
                ? SystemChannel.canDrawOverlays()
                    .then((ok) => ok
                        ? pm.PermissionStatus.granted
                        : pm.PermissionStatus.denied)
                : _permStatus(perm),
            builder: (ctx, snap) {
              final s = snap.data;
              final ok = s == pm.PermissionStatus.granted ||
                  s == pm.PermissionStatus.limited;
              return Text(ok ? '✓' : '✕',
                  style: TextStyle(
                      fontSize: 15,
                      color: ok ? StatusColors.green : StatusColors.red));
            },
          ),
          const SizedBox(width: 10),
          GestureDetector(
            onTap: () => _requestPerm(perm, isOverlay: isOverlay),
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Brand.primary.withOpacity(0.14),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(tr('申请'),
                  style:
                      TextStyle(fontSize: 11.5, color: Brand.primary)),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _requestPerm(pm.Permission perm, {bool isOverlay = false}) async {
    if (isOverlay) {
      await SystemChannel.requestOverlayPermission();
      if (mounted) {
        TopToast.show(context, tr('已跳转悬浮窗设置，授权后返回本页刷新状态'));
      }
      return;
    }
    var r = await perm.request();
    // 「所有文件访问」等永久拒绝 → 引导到应用详情
    if (r.isPermanentlyDenied || r.isRestricted) {
      await pm.openAppSettings();
      if (mounted) TopToast.show(context, tr('权限被拒绝，请在应用设置中手动开启'));
    } else if (mounted) {
      TopToast.show(context, r.isGranted ? tr('已授权') : trParams('未授权（{p0}）', {'p0': r.name}));
    }
    if (mounted) setState(() {});
  }

  /// v1.4.34 审计 H3（第四十一批）：打开悬浮聊天窗。
  /// 会话列表取最近 4 个；回调把浮层输入送主应用聊天链路发送，
  /// 完成后拉取该会话最近消息回推浮层刷新。
  Future<void> _openFloatingChat() async {
    if (!await FloatingChatChannel.canDrawOverlays()) {
      if (mounted) {
        TopToast.show(context, tr('缺少悬浮窗权限，请先在上方申请'));
      }
      return;
    }
    try {
      final convs = await widget.api.getConversations();
      final sessions = convs
          .take(4)
          .map((c) => {'id': c.id, 'title': c.title})
          .toList();
      final firstId = sessions.isNotEmpty ? sessions.first['id']! : '';
      // v5 审计 S-5：语音按钮回调——按下 asrStart（跟随 config.voice.lang），
      // partial 实时落浮层输入框（updateInput append），松手 asrStop，
      // final 到达追加落框。识别文本停留输入框：用户确认后点发送（与主
      // 聊天页微信式追加一致，不自动发送）。回复到达后按 auto_read
      // 开关自动朗读（TTS 全链路）。
      var voiceSession = false;
      StreamSubscription<Map<String, dynamic>>? voiceSub;
      void startVoice() {
        voiceSub?.cancel();
        voiceSession = true;
        final vs =
            normalizeVoiceSettings(widget.api.configSnapshot['voice']);
        VoiceChannel.asrStart(vs.lang).then((r) {
          if (r['ok'] != true) {
            voiceSession = false;
            if (mounted) {
              TopToast.show(
                  context, tr('语音识别不可用：') + ((r['error'] ?? '') as String));
            }
          }
        });
      }
      void endVoice() {
        if (!voiceSession) return;
        VoiceChannel.asrStop();
      }
      voiceSub = VoiceChannel.events.listen((e) {
        if (!voiceSession) return;
        final m = e['__method'] as String? ?? '';
        if (m == 'onAsrPartial') {
          final t = (e['text'] ?? '').toString();
          if (t.trim().isNotEmpty) {
            FloatingChatChannel.updateInput(t.trim());
          }
        } else if (m == 'onAsrFinal') {
          final t = (e['text'] ?? '').toString().trim();
          if (t.isNotEmpty) {
            FloatingChatChannel.updateInput(t);
          }
          voiceSession = false;
        } else if (m == 'onAsrError') {
          voiceSession = false;
        }
      });
      // 回调：浮层输入 → 主应用聊天链路发送 → 回推浮层消息刷新
      //（S-5：发送完成 = 本轮回复生成，auto_read 开启时自动朗读）。
      FloatingChatChannel.install(
        onMessage: (text, conversationId) async {
          try {
            final convId = conversationId.isEmpty ? firstId : conversationId;
            await widget.api.httpRaw('POST', '/api/chat/text',
                {'conversation_id': convId, 'content': text});
            await _pushFloatingMessages(convId);
            // v5 审计 S-5：语音通话闭环——回复送达后自动朗读（开关
            // config.voice.auto_read，与主聊天页 P1-4 同源钩子）。
            final vs =
                normalizeVoiceSettings(widget.api.configSnapshot['voice']);
            if (vs.autoRead) {
              final conv = await widget.api.getConversation(convId);
              final last = conv.messages.isNotEmpty
                  ? conv.messages.last
                  : null;
              if (last != null && last.role == 'assistant') {
                final body = stripMarkdownForSpeech(last.content);
                if (body.isNotEmpty) {
                  VoiceChannel.ttsSpeak(body,
                      lang: vs.lang, rate: vs.rate, pitch: vs.pitch);
                }
              }
            }
          } catch (_) {
            if (mounted) {
              TopToast.show(context, tr('悬浮聊天发送失败（后端未连接）'));
            }
          }
        },
        onConversationSelected: (conversationId) =>
            _pushFloatingMessages(conversationId),
        onVoiceTouch: (action, conversationId) {
          if (action == 'down') {
            startVoice();
          } else if (action == 'up') {
            endVoice();
          } else if (action == 'cancel') {
            voiceSession = false;
            VoiceChannel.asrCancel();
          }
        },
      );
      final r = await FloatingChatChannel.showChat(sessions: sessions);
      if (mounted) {
        TopToast.show(context, r?['ok'] == true
            ? tr('悬浮聊天窗已打开')
            : tr('悬浮聊天窗打开失败'));
      }
      if (firstId.isNotEmpty) await _pushFloatingMessages(firstId);
    } catch (e) {
      if (mounted) {
        TopToast.show(context, tr('悬浮聊天初始化失败'));
      }
    }
  }

  /// 拉取会话最近消息并回推浮层（最近 12 条）。
  Future<void> _pushFloatingMessages(String conversationId) async {
    if (conversationId.isEmpty) return;
    try {
      final conv = await widget.api.getConversation(conversationId);
      final msgs = conv.messages
          .map((m) => FloatingChatMessage(role: m.role, content: m.content))
          .toList()
          .reversed
          .take(12)
          .toList()
          .reversed
          .toList();
      await FloatingChatChannel.updateMessages(conversationId, msgs);
    } catch (_) {
      // 后端未就绪 / 会话不存在：静默（浮层保留旧内容）
    }
  }

  Widget _buildPermTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _card(tr('应用权限'), [
          _permRow(tr('存储权限（所有文件）'), pm.Permission.manageExternalStorage),
          _permRow(tr('悬浮窗权限'), pm.Permission.unknown, isOverlay: true),
          _permRow(tr('位置权限'), pm.Permission.locationWhenInUse),
          _permRow(tr('相机权限'), pm.Permission.camera),
          _permRow(tr('麦克风权限'), pm.Permission.microphone),
          _permRow(tr('通知权限'), pm.Permission.notification),
]),
        // v1.4.34 审计 H3（第四十一批）：悬浮聊天入口（调试页）
        _card(tr('悬浮聊天（H3 审计）'), [
          FutureBuilder<bool>(
            future: FloatingChatChannel.canDrawOverlays(),
            builder: (c, snap) => _statusLine(
              snap.data == true
                  ? tr('悬浮窗权限已授予，可打开悬浮聊天')
                  : tr('悬浮窗权限未授予，请先在上方申请'),
              st: snap.data == true ? _St.ok : _St.err,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ElevatedButton(
              onPressed: _openFloatingChat,
              child: Text(tr('打开悬浮聊天窗')),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              tr('浮层含拖动标题栏、最近 4 会话切换、消息列表与输入框；'
                  '发送经主应用聊天链路，真机行为归 K4 验证。'),
              style: const TextStyle(fontSize: 11.5, color: Colors.grey),
            ),
          ),
        ]),
        // v1.4.34 审计 I5（第四十二批）：崩溃自愈（捕获 + 落盘 + 查看）
        _card(tr('崩溃自愈（I5 审计）'), [
          _statusLine(tr('JVM 崩溃捕获已启用（AgnApplication），'
              'Dart 三层防护已安装（crash_guard）'), st: _St.ok),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: CrashChannel.list(),
            builder: (c, snap) {
              final items = snap.data ?? const [];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _statusLine(
                    items.isEmpty
                        ? tr('暂无崩溃记录')
                        : trParams('最近 {p0} 条崩溃记录（新→旧）',
                            {'p0': '${items.length}'}),
                    st: items.isEmpty ? _St.ok : _St.warn,
                  ),
                  for (final it in items.take(5))
                    Padding(
                      padding: const EdgeInsets.only(top: 4, left: 8),
                      child: Text(
                        '${it['name']} (${it['size']}B)',
                        style: const TextStyle(
                            fontSize: 11.5, color: Colors.grey),
                      ),
                    ),
                  if (items.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: OutlinedButton(
                        onPressed: () async {
                          final latest = items.first['name'] as String?;
                          if (latest == null) return;
                          final txt = await CrashChannel.read(latest);
                          if (!mounted || txt == null) return;
                          await showDialog<void>(
                            context: context,
                            builder: (c) => AlertDialog(
                              title: Text(latest),
                              content: SingleChildScrollView(
                                child: Text(txt,
                                    style: const TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 11)),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.of(c).pop(),
                                  child: const Text('OK'),
                                ),
                              ],
                            ),
                          );
                        },
                        child: Text(tr('查看最近一条')),
                      ),
                    ),
                ],
              );
            },
          ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton(
              onPressed: () async {
                await CrashChannel.clear();
                setState(() {});
              },
              child: Text(tr('清空崩溃记录')),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              tr('JVM 未捕获异常原子落盘 crash/（保留 10）；Dart 层异常同目录；'
                  '数据文件损坏时自动回退 .prev 快照自愈。'),
              style: const TextStyle(fontSize: 11.5, color: Colors.grey),
            ),
          ),
        ]),
        _card(tr('后台运行'), [
          _batteryIgnore
              ? _statusLine(tr('电池优化白名单'), st: _St.ok)
              : _statusLine(tr('未加入电池优化白名单'), st: _St.err,
                  detail: tr('后台可能被杀（后端掉线常见原因）')),
          _actionBtn(tr('申请加入电池优化白名单'), () async {
            await SystemChannel.requestIgnoreBatteryOptimizations();
            await Future.delayed(const Duration(milliseconds: 600));
            await _refreshBattery();
            if (mounted) {
              TopToast.show(context, _batteryIgnore ? tr('已加入白名单') : tr('请在弹窗中允许'));
            }
          }, color: _batteryIgnore ? StatusColors.green : StatusColors.red),
          _actionBtn(tr('自启动设置（厂商适配跳转）'), () async {
            final ok = await SystemChannel.openAutostartSettings();
            if (mounted) {
              TopToast.show(context, ok ? tr('已跳转自启动设置') : tr('未找到自启动设置，已打开应用详情'));
            }
          }),
        ]),
        Text(tr('存储权限用于终端/工作区读写；悬浮窗用于调试浮层；电池白名单/自启动保证后端后台存活。'),
            style: TextStyle(fontSize: 11, color: Colors.grey[600])),
      ],
    );
  }

  // ================================================================
  // Tab 2：调试
  // ================================================================

  Widget _levelDropdown() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF222226),
        borderRadius: BorderRadius.circular(8),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _level,
          isExpanded: true,
          dropdownColor: const Color(0xFF26262A),
          style: const TextStyle(fontSize: 13, color: Colors.white),
          items: const [
            DropdownMenuItem(value: 'normal', child: Text('Normal')),
            DropdownMenuItem(value: 'shizuku', child: Text('Shizuku')),
            DropdownMenuItem(
                value: 'dhizuku', child: Text('Dhizuku / Owner')),
            DropdownMenuItem(value: 'root', child: Text('ROOT')),
          ],
          onChanged: (v) {
            if (v == null) return;
            setState(() => _level = v);
            _saveCfg('debugger', 'level', v);
            if (v != 'normal') _refreshDebug();
          },
        ),
      ),
    );
  }

  /// Shizuku/Dhizuku 四态行 + 授权/安装按钮
  /// v1.4.6：授权状态与服务运行状态分开判定——旧版"服务在跑"即显示已连接、
  /// 否则一律"未授权"，授权成功后检测仍是 false（反射 hidden API 被拦），
  /// 文字永远停在"未授权"。现在：未安装 / 服务未运行 / 已运行未授权 / 已授权。
  List<Widget> _shizukuBlock(String name, String pkg, bool installed,
      bool running, bool granted) {
    final w = <Widget>[];
    if (!installed) {
      w.add(_statusLine(trParams('未安装 {p0}', {'p0': name}), st: _St.err,
          detail: tr('安装后可用于免 root 提权执行')));
      w.add(_actionBtn(tr('安装（打开官网/商店指引）'), () async {
        // Shizuku：GitHub releases；Dhizuku：GitHub releases
        final url = pkg == 'moe.shizuku.privileged.api'
            ? 'https://shizuku.rikka.app/download/'
            : 'https://github.com/RikkaApps/Dhizuku/releases';
        await SystemChannel.openApp('com.android.vending'); // 先试商店
        if (mounted) {
          TopToast.show(context, trParams('请从官网安装 {p0}：{p1}', {'p0': name, 'p1': url}));
        }
      }, color: StatusColors.red));
    } else if (running && granted) {
      w.add(_statusLine(trParams('已连接并授权 {p0}', {'p0': name}), st: _St.ok));
      w.add(_actionBtn(tr('重新授权 / 检查'), () => _requestPrivileged(name, pkg),
          color: StatusColors.green));
    } else if (running) {
      w.add(_statusLine(trParams('{p0} 服务运行中，尚未授权', {'p0': name}), st: _St.warn,
          detail: trParams('点「授权」由 {p0} 弹出授权窗口', {'p0': name})));
      w.add(_actionBtn(tr('授权（弹出授权窗口）'), () => _requestPrivileged(name, pkg),
          color: StatusColors.yellow));
    } else {
      w.add(_statusLine(trParams('{p0} 服务未运行', {'p0': name}), st: _St.warn,
          detail: trParams('在 {p0} 应用内启动服务（无线调试或 Root 方式）', {'p0': name})));
      w.add(_actionBtn(trParams('打开 {p0}', {'p0': name}), () async {
        final ok = await SystemChannel.openApp(pkg);
        if (mounted) {
          TopToast.show(context,
              ok ? trParams('已打开 {p0}：请先点「启动」运行服务，回来后再点授权', {'p0': name})
                 : trParams('打开 {p0} 失败，请手动启动', {'p0': name}));
        }
      }, color: StatusColors.yellow));
    }
    return w;
  }

  /// 调起 Shizuku/Dhizuku 官方授权弹窗；server 未运行时自动打开对应
  /// 应用引导启动服务（这一步只能用户在对方应用里完成）
  Future<void> _requestPrivileged(String name, String pkg) async {
    final r = pkg == 'moe.shizuku.privileged.api'
        ? await SystemChannel.requestShizukuPermission()
        : await SystemChannel.requestDhizukuPermission();
    if (!mounted) return;
    switch (r) {
      case 'granted':
        TopToast.show(context, trParams('✓ {p0} 授权成功', {'p0': name}));
        await _refreshDebug();
        return;
      case 'denied':
        TopToast.show(context, tr('已在弹窗中拒绝，可重新点「授权」'), error: true);
        return;
      case 'server_not_running':
        await SystemChannel.openApp(pkg);
        if (mounted) {
          TopToast.show(context,
              trParams('{p0} 服务未运行，授权弹窗弹不出来：已打开 {p1}，请点「启动」（无线调试或 Root 方式）后回来重试', {'p0': name, 'p1': name}),
              error: true);
        }
        return;
      default:
        await SystemChannel.openApp(pkg);
        if (mounted) {
          TopToast.show(context,
              trParams('无法调起 {p0} 授权弹窗（{p1}）：已打开 {p2}，确认其运行中后重试', {'p0': name, 'p1': r, 'p2': name}),
              error: true);
        }
    }
  }

  /// v1.4.0：Device Owner 申请（参考 Dhizuku 委托思路）——
  /// 优先用 Root/Shizuku 权限直接执行 dpm set-device-owner（原生通道
  /// activateDeviceOwner），成功即完成授权；失败再退回 adb 指引。
  Future<void> _activateOwner() async {
    final err = await SystemChannel.activateDeviceOwner();
    if (!mounted) return;
    if (err == null) {
      TopToast.show(context, tr('Device Owner 激活成功'));
      await _refreshDebug();
      return;
    }
    // 失败 → adb 指引对话框
    showDialog(context: context, builder: (ctx) {
      final cmd = 'adb shell dpm set-device-owner '
          'com.zaxver.agn_app/.DebugDeviceAdmin';
      return AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('无法自动激活'), style: TextStyle(fontSize: 15)),
        content: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(trParams('自动激活失败（{p0}）。可通过 adb 手动设置（设备无账户时）：', {'p0': err}),
              style: const TextStyle(fontSize: 12.5, height: 1.5)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
                color: AppC.card2,
                borderRadius: BorderRadius.circular(6)),
            child: SelectableText(cmd,
                style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('知道了'))),
        ],
      );
    });
  }

  void _showOwnerDialog() {
    showDialog(context: context, builder: (ctx) {
      final cmd = 'adb shell dpm set-device-owner '
          'com.zaxver.agn_app/.DebugDeviceAdmin';
      return AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('申请为所有者'), style: TextStyle(fontSize: 15)),
        content: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('点击「尝试直接申请」将用 Root/Shizuku 权限执行 dpm 指令（参考 Dhizuku 委托）；无 Root 时需 adb：'),
              style: TextStyle(fontSize: 12.5, height: 1.5)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
                color: AppC.card2,
                borderRadius: BorderRadius.circular(6)),
            child: SelectableText(cmd,
                style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
          ),
          const SizedBox(height: 8),
          Text(tr('执行后返回本页刷新状态。若提示 Not allowed to set the device owner because there are already some accounts on the device，请先移除设备上的全部账户。'),
              style: TextStyle(fontSize: 11, color: Colors.grey[600])),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('知道了'))),
          TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                _activateOwner();
              },
              child: Text(tr('尝试直接申请'))),
        ],
      );
    });
  }

  Widget _buildDebugTab() {
    Widget body;
    switch (_level) {
      case 'shizuku':
        body = _card('Shizuku', [
          ..._shizukuBlock('Shizuku', 'moe.shizuku.privileged.api',
              _shizukuInstalled, _shizukuRunning, _shizukuGranted),
        ]);
      case 'dhizuku':
        // Dhizuku 与 Owner 互斥显示：任一完全授权就隐藏另一个的提示
        final dhizukuOk = _dhizukuRunning && _dhizukuGranted;
        final ownerOk = _deviceOwner;
        body = Column(children: [
          if (!ownerOk)
            _card('Dhizuku', [
              ..._shizukuBlock('Dhizuku', 'com.rosan.dhizuku',
                  _dhizukuInstalled, _dhizukuRunning, _dhizukuGranted),
            ]),
          if (!dhizukuOk)
            _card('Device Owner', [
              if (ownerOk)
                _statusLine('Device Owner', st: _St.ok)
              else if (_dhizukuInstalled)
                _statusLine('Device Manager', st: _St.warn,
                    detail: tr('已安装 Dhizuku，可委托激活'))
              else
                _statusLine(tr('不是所有者'), st: _St.err),
              _actionBtn(tr('申请为所有者'), _showOwnerDialog,
                  color: ownerOk ? StatusColors.green : StatusColors.red),
            ]),
          if (dhizukuOk || ownerOk)
            _statusLine(trParams('调试器就绪（{p0}）', {'p0': ownerOk ? "Device Owner" : "Dhizuku"}),
                st: _St.ok),
        ]);
      case 'root':
        final managerLabel = switch (_rootManager) {
          'magisk' => tr('Magisk类'),
          'kernelsu' => tr('KernelSU类'),
          'apatch' => tr('APatch类'),
          _ => null,
        };
        body = _card('ROOT', [
          if (_hasRoot && managerLabel != null)
            _statusLine(trParams('{p0} 已授权', {'p0': managerLabel}), st: _St.ok)
          else if (managerLabel != null)
            _statusLine(trParams('{p0} 未授权', {'p0': managerLabel}), st: _St.warn,
                detail: tr('在管理器中授予本应用超级用户权限'))
          else
            _statusLine(tr('没有检测到 ROOT'), st: _St.err,
                detail: tr('未安装 Magisk / KernelSU / APatch')),
          if (managerLabel != null && !_hasRoot)
            _actionBtn(tr('授权'), () async {
              final out = await SystemChannel.runSuCommand('id');
              if (!mounted) return;
              if (out != null && out.contains('uid=0')) {
                TopToast.show(context, tr('ROOT 授权成功'));
              } else {
                TopToast.show(context, tr('授权弹窗已发出，请在管理器中允许本应用'));
              }
              await _refreshDebug();
            }, color: StatusColors.yellow),
        ]);
      default:
        body = _card('Normal', [
          _statusLine(tr('当前无需操作'), st: _St.ok,
              detail: tr('工具调用以普通应用权限执行')),
        ]);
    }
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _card(tr('调试器等级'), [
          _levelDropdown(),
          const SizedBox(height: 10),
          Text(tr('等级决定对话中工具调用的执行方式：Normal=应用权限；Shizuku/Dhizuku=免 root 提权；ROOT=su 执行。'),
              style: TextStyle(fontSize: 11, color: Colors.grey[600])),
        ]),
        _checkingDebug
            ? const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
            : body,
      ],
    );
  }

  // ================================================================
  // Tab 3：电池优化
  // ================================================================

  Widget _buildBatteryTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _card(tr('自启动'), [
          _statusLine(tr('自启动'), st: _St.warn,
              detail: tr('系统不提供查询接口，请在厂商设置中确认')),
          _actionBtn(tr('授予自启动权限按钮（厂商适配）'), () async {
            final ok = await SystemChannel.openAutostartSettings();
            if (mounted) {
              TopToast.show(context, ok ? tr('已跳转自启动设置') : tr('未找到自启动设置，已打开应用详情'));
            }
          }),
        ]),
        _card(tr('无限制电池用量'), [
          _batteryIgnore
              ? _statusLine(tr('无限制电池用量'), st: _St.ok)
              : _statusLine(tr('未豁免电池优化'), st: _St.err,
                  detail: tr('后台可能被杀（后端掉线的常见原因）')),
          _actionBtn(tr('授予无限制电池用量权限'), () async {
            await SystemChannel.requestIgnoreBatteryOptimizations();
            await Future.delayed(const Duration(milliseconds: 600));
            await _refreshBattery();
            if (mounted) {
              TopToast.show(context, _batteryIgnore ? tr('已授予') : tr('请在弹窗中允许'));
            }
          }, color: _batteryIgnore ? StatusColors.green : StatusColors.red),
        ]),
        Text(tr('后端在后台持续运行；若被系统杀掉会表现为「后端未连接」。建议同时开启自启动与无限制电池用量（小米/华为等厂商尤其需要）。'),
            style: TextStyle(fontSize: 11, color: Colors.grey[600])),
      ],
    );
  }

  // ================================================================
  // Tab 4：终端
  // ================================================================

  Widget _termKindDropdown() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFF222226),
        borderRadius: BorderRadius.circular(8),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _termKind,
          isExpanded: true,
          dropdownColor: const Color(0xFF26262A),
          style: const TextStyle(fontSize: 13, color: Colors.white),
          items: [
            DropdownMenuItem(value: 'termux', child: Text('Termux')),
            DropdownMenuItem(value: 'builtin', child: Text(tr('内置 Ubuntu 终端'))),
          ],
          onChanged: (v) {
            if (v == null) return;
            setState(() => _termKind = v);
            _saveCfg('terminal', 'kind', v);
          },
        ),
      ),
    );
  }

  Widget _buildTermTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _card(tr('终端选项'), [_termKindDropdown()]),
        if (_termKind == 'termux')
          _card('Termux', [
            _termuxInstalled
                ? _statusLine(tr('已连接 Termux'), st: _St.ok)
                : _statusLine(tr('未安装 Termux'), st: _St.err),
            if (_termuxInstalled) _statusLine(tr('保活'), st: _St.ok),
            _actionBtn(_termuxInstalled ? tr('连接 Termux') : tr('安装后重试'), () async {
              if (!_termuxInstalled) {
                final ok = await SystemChannel.openApp('com.android.vending');
                if (mounted) {
                  TopToast.show(context, ok
                      ? tr('请从商店/F-Droid 安装 Termux（推荐 F-Droid 版）')
                      : tr('请从 F-Droid 安装 Termux：https://f-droid.org/packages/com.termux/'));
                }
                return;
              }
              final ok = await SystemChannel.sendTermuxCommand(
                  tr('echo AGN 已连接 Termux && date'));
              if (mounted) {
                TopToast.show(context, ok ? tr('已向 Termux 发送连接测试命令') : tr('连接失败（需 Termux:API 与存储授权）'));
              }
            }),
            Text(tr('说明：通过 Termux 官方 RUN_COMMAND 协议通信；首次使用需在 Termux 内执行 termux-setup-storage 并允许自启动。'),
                style: TextStyle(fontSize: 11, color: Colors.grey[600])),
          ])
        else
          _card(tr('内置 Ubuntu 终端'), [
            _builtinInstalled
                ? _statusLine(tr('已安装'), st: _St.ok)
                : _statusLine(tr('未安装'), st: _St.err),
            if (_installingRootfs) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                  value: _rootfsProgress,
                  color: Brand.primary,
                  backgroundColor: const Color(0xFF2A2A2E)),
              const SizedBox(height: 4),
              Text(_rootfsProgress == null
                      ? tr('下载中…')
                      : trParams('下载中 {p0}%', {'p0': (_rootfsProgress! * 100).toStringAsFixed(0)}),
                  style: TextStyle(fontSize: 11, color: Colors.grey[500])),
            ],
            // v1.4.2：安装失败原因持久显示（验收：toast 太短根本看不见原因）
            if (_rootfsError != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.withOpacity(0.35)),
                ),
                child: SelectableText(trParams('安装失败：{p0}', {'p0': _rootfsError}),
                    style: const TextStyle(
                        fontSize: 11.5, color: Colors.redAccent, height: 1.5)),
              ),
            ],
            _actionBtn(
                _builtinInstalled ? tr('重新下载安装') : tr('下载并安装终端'),
                _installingRootfs ? () {} : _installRootfs,
                color: _builtinInstalled ? StatusColors.green : null),
            Text(tr('安装后终端页可切换到 Ubuntu 环境（rootfs 约 30MB，存于应用目录）。\nv1.4.2：下载自动在 清华/中科大/阿里/官方 镜像间回退。'),
                style: TextStyle(fontSize: 11, color: Colors.grey[600])),
          ]),
      ],
    );
  }

  /// 下载 Ubuntu base rootfs 并解压（后端 /api/tools/install-rootfs 一条龙；
  /// v1.4.2：不传 url → 后端按 清华→中科大→阿里→官方 多镜像自动回退）
  Future<void> _installRootfs() async {
    setState(() {
      _installingRootfs = true;
      _rootfsProgress = null;
      _rootfsError = null; // 新一轮安装清掉上次失败详情
    });
    try {
      // 1. 触发后端安装任务（多镜像由后端默认候选提供）
      await widget.api.httpRaw('POST', '/api/tools/install-rootfs', {});
      // 2. 轮询进度
      while (mounted) {
        await Future.delayed(const Duration(milliseconds: 800));
        final st = await widget.api.httpRaw('GET',
            '/api/tools/install-rootfs', null) as Map<String, dynamic>?;
        final status = (st?['status'] ?? '') as String;
        final prog = (st?['progress'] as num?)?.toDouble();
        if (mounted) {
          setState(() {
            _rootfsProgress = prog;
            // 下载中实时显示当前镜像回退信息（某源失败时能看见在切源）
            final err = (st?['error'] ?? '') as String;
            if (status == 'downloading' && err.isNotEmpty) {
              _rootfsError = trParams('正在切换镜像…（{p0}）', {'p0': err});
            }
          });
        }
        if (status == 'done') {
          _builtinInstalled = true;
          await _saveCfg('terminal', 'builtin_installed', true);
          if (mounted) {
            setState(() => _rootfsError = null);
            TopToast.show(context, tr('内置 Ubuntu 终端安装完成'));
          }
          break;
        }
        if (status == 'error') {
          // v1.4.2：错误详情存 state 持久显示（SelectableText 可长按复制），
          // toast 只做即时提醒
          if (mounted) {
            setState(() => _rootfsError = (st?['error'] ?? tr('未知错误')) as String);
            TopToast.show(context, tr('安装失败（详情见下方红框）'), error: true);
          }
          break;
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _rootfsError = '$e');
        TopToast.show(context, tr('安装失败（详情见下方红框）'), error: true);
      }
    } finally {
      if (mounted) setState(() => _installingRootfs = false);
    }
  }

  // ================================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppC.card2,
      appBar: AppBar(
        backgroundColor: AppC.card2,
        title: Text(tr('调试器'), style: TextStyle(fontSize: 16)),
        bottom: TabBar(
          controller: _tab,
          indicatorColor: Brand.primary,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.grey,
          labelStyle: TextStyle(fontSize: 13),
          tabs: [
            Tab(text: tr('权限')),
            Tab(text: tr('调试')),
            Tab(text: tr('电池优化')),
            Tab(text: tr('终端')),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tab,
        children: [
          _buildPermTab(),
          _buildDebugTab(),
          _buildBatteryTab(),
          _buildTermTab(),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'debugRefresh',
        backgroundColor: Brand.primary,
        onPressed: _refreshAll,
        icon: const Icon(Icons.refresh, size: 18),
        label: Text(tr('刷新'), style: TextStyle(fontSize: 12)),
      ),
    );
  }
}

enum _St { ok, warn, err, info }

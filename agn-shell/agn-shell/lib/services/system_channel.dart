/// 原生系统通道封装（agn/system → MainActivity.kt）。
///
/// 调试器页面（debug_screen）用：包安装检测 / Root / Device Owner / Shizuku
/// server / 悬浮窗 / 电池优化 / 自启动厂商适配 / Termux RUN_COMMAND。
/// 所有方法在插件缺失环境（测试/桌面）安全返回兜底值，绝不抛异常。
library;

import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';

class SystemChannel {
  static const _ch = MethodChannel('agn/system');

  static Future<T?> _safe<T>(Future<T?> Function() body) async {
    try {
      return await body();
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 包是否已安装（Shizuku/Dhizuku/Termux/Root 管理器）
  static Future<bool> isAppInstalled(String pkg) async =>
      await _safe(() => _ch.invokeMethod<bool>('isAppInstalled', pkg)) ?? false;

  /// 打开第三方 App（Shizuku/Dhizuku 授权、Termux）
  static Future<bool> openApp(String pkg) async =>
      await _safe(() => _ch.invokeMethod<bool>('openApp', pkg)) ?? false;

  /// 设备是否有可用 root（su 可执行且 uid=0）
  static Future<bool> hasRoot() async =>
      await _safe(() => _ch.invokeMethod<bool>('hasRoot')) ?? false;

  /// Root 管理器类型：magisk / kernelsu / apatch / null
  static Future<String?> rootManagerType() async =>
      await _safe(() => _ch.invokeMethod<String>('rootManagerType'));

  /// 本 app 是否 Device Owner（Dhizuku/Owner 模式）
  static Future<bool> isDeviceOwner() async =>
      await _safe(() => _ch.invokeMethod<bool>('isDeviceOwner')) ?? false;

  /// Shizuku server 是否在运行（v1.4.6：官方 SDK pingBinder，替代旧反射探测）
  static Future<bool> shizukuServerRunning() async =>
      await _safe(() => _ch.invokeMethod<bool>('shizukuServerRunning')) ?? false;

  /// v1.4.6：Shizuku 是否已授权（binder 存活 + checkSelfPermission）
  /// ——修复"授权成功后仍显示未授权"：旧检测是反射 hidden API，恒 false。
  static Future<bool> shizukuPermissionGranted() async =>
      await _safe(() => _ch.invokeMethod<bool>('shizukuPermissionGranted')) ??
          false;

  /// v1.4.6：Dhizuku provider 是否可用（init 成功 = binder 通道就绪）
  static Future<bool> dhizukuServerRunning() async =>
      await _safe(() => _ch.invokeMethod<bool>('dhizukuServerRunning')) ?? false;

  /// v1.4.6：Dhizuku 是否已授权
  static Future<bool> dhizukuPermissionGranted() async =>
      await _safe(() => _ch.invokeMethod<bool>('dhizukuPermissionGranted')) ??
          false;

  /// v1.4.4：真正调起 Shizuku 的授权弹窗（"是否允许 xxx 使用 Shizuku"）。
  /// 前提：Shizuku server 已运行；未运行时原生端返回 'server_not_running'。
  /// 返回：'granted' / 'denied' / 'server_not_running' / 'unavailable'
  static Future<String> requestShizukuPermission() async =>
      await _safe(() => _ch.invokeMethod<String>('requestShizukuPermission')) ??
          'unavailable';

  /// v1.4.4：真正调起 Dhizuku 的授权弹窗。返回同上。
  static Future<String> requestDhizukuPermission() async =>
      await _safe(() => _ch.invokeMethod<String>('requestDhizukuPermission')) ??
          'unavailable';

  static Future<bool> canDrawOverlays() async =>
      await _safe(() => _ch.invokeMethod<bool>('canDrawOverlays')) ?? false;

  static Future<void> requestOverlayPermission() =>
      _safe(() => _ch.invokeMethod('requestOverlayPermission'));

  static Future<bool> isIgnoringBatteryOptimizations() async =>
      await _safe(() =>
          _ch.invokeMethod<bool>('isIgnoringBatteryOptimizations')) ??
      false;

  static Future<void> requestIgnoreBatteryOptimizations() =>
      _safe(() => _ch.invokeMethod('requestIgnoreBatteryOptimizations'));

  /// 自启动设置（小米/华为/OPPO/vivo/三星/一加逐个适配，失败回退应用详情）
  static Future<bool> openAutostartSettings() async =>
      await _safe(() => _ch.invokeMethod<bool>('openAutostartSettings')) ??
      false;

  /// 申请 root：执行 su id 触发管理器授权弹窗（Magisk/KernelSU）
  static Future<String?> runSuCommand(String cmd) async =>
      await _safe(() => _ch.invokeMethod<String>('runSuCommand', cmd));

  /// 向 Termux 发 RUN_COMMAND（协议见 Termux 官方文档）
  static Future<bool> sendTermuxCommand(String cmd) async =>
      await _safe(() => _ch.invokeMethod<bool>('sendTermuxCommand', cmd)) ??
      false;

  // ================= v1.4.0：工具调用桥接（后端 → 前端原生执行） =================

  /// 通用桥接执行：AI 工具调用（device_info/clipboard/toast/notify/...）
  /// 经此下发到原生层，返回 {output, success}
  static Future<Map<String, dynamic>> bridge(
      String tool, Map<String, dynamic> args) async {
    final r = await _safe(() => _ch.invokeMethod<dynamic>('bridgeTool', {
          'tool': tool,
          'args': args,
        }));
    if (r is Map) {
      return {
        'output': (r['output'] ?? '').toString(),
        'success': r['success'] == true,
      };
    }
    return {'output': tr('桥接不可用（当前环境无原生通道）'), 'success': false};
  }
  // v3 审计报告 7.8（第七十五批）：不打扰模式——特权通道四态检测
  //（Shizuku / Sui / Root / 自连 ADB + Android 14+ 门槛）。
  // 返回 {shizuku, sui, root, adb, root_manager, sdk_int, android_14_plus}；
  // 通道不可用（桌面/测试环境）时如实返回空 Map。
  static Future<Map<String, dynamic>> channelStatus() async {
    final r = await _safe(() => _ch.invokeMethod<dynamic>('channel_status'));
    if (r is Map) {
      return Map<String, dynamic>.from(r);
    }
    return <String, dynamic>{};
  }

  /// v1.4.0：Dhizuku 式 Device Owner 激活——用 root（su -c dpm set-device-owner）
  /// 把本 app 提升为设备管理员。返回 null=成功，否则为错误说明。
  static Future<String?> activateDeviceOwner() async =>
      await _safe(() => _ch.invokeMethod<String>('activateDeviceOwner'));

  /// 申请运行时权限（通知/存储/相机等），返回是否授予
  static Future<bool> requestAndroidPermission(String name) async =>
      await _safe(() =>
          _ch.invokeMethod<bool>('requestPermission', name)) ??
      false;
  /// 跳转系统应用详情页
  static Future<void> openAppDetails() =>
      _safe(() => _ch.invokeMethod('openAppDetails'));

  // ───── v1.4.34 审计 M1：系统分享接入（ACTION_SEND / PROCESS_TEXT） ─────

  /// 拉取冷启动时的分享文本（一次性消费；null = 无分享 / 通道不可用）。
  static Future<String?> getPendingShareText() =>
      _safe(() => _ch.invokeMethod<String>('getPendingShareText'));
  // v1.4.34 审计 H2：agn/system 是单槽 handler——sharedText 与
  // openConversation 用静态回调注册表 + 统一安装，互不覆盖。
  static void Function(String text)? _onSharedText;
  static void Function(String convId)? _onOpenConv;
  // v4 审计 P0（第九十批）：防起火装置——内存熔断杀任务事件
  //（Kotlin MemoryFireguard → invokeMethod("fireguard_kill")）。
  static void Function(String taskId, String reason)? _onFireguardKill;

  static void _installSystemHandler() {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'sharedText') {
        final m = call.arguments;
        final text = m is Map ? (m['text']?.toString() ?? '') : '';
        if (text.isNotEmpty) _onSharedText?.call(text);
      } else if (call.method == 'openConversation') {
        final id = (call.arguments as Map?)?['conversation_id'];
        if (id is String && id.isNotEmpty) _onOpenConv?.call(id);
      } else if (call.method == 'fireguard_kill') {
        // v4 审计 P0（第九十批）：原生层熔断杀了后台任务 → 通知 Flutter。
        final m = call.arguments;
        if (m is Map) {
          final taskId = m['taskId']?.toString() ?? '';
          final reason = m['reason']?.toString() ?? 'memory';
          if (taskId.isNotEmpty) _onFireguardKill?.call(taskId, reason);
        }
      }
      return null;
    });
  }

  /// 订阅热启动分享文本事件（onNewIntent → sharedText）。
  /// 返回取消订阅函数。插件缺失环境（测试/桌面）安全 no-op。
  static void Function() listenSharedText(void Function(String text) onText) {
    _onSharedText = onText;
    _installSystemHandler();
    return () {
      _onSharedText = null;
    };
  }

  /// 深链会话推送监听：小组件点击会话行 → Kotlin openConversation → Dart。
  /// 与 listenSharedText 共享单槽 handler（注册表分发，互不覆盖）。
  static void Function() listenOpenConversation(
      void Function(String convId) onOpen) {
    _onOpenConv = onOpen;
    _installSystemHandler();
    return () {
      _onOpenConv = null;
    };
  }

  /// v4 审计 P0（第九十批）：订阅内存熔断杀任务事件。
  ///
  /// Kotlin MemoryFireguard 熔断杀掉后台 shell 后经 agn/system 推
  /// {taskId, reason}；订阅方（main_screen）负责系统气泡 + 转发后端。
  /// 与 listenSharedText / listenOpenConversation 共享单槽 handler。
  static void Function() listenFireguardKill(
      void Function(String taskId, String reason) onKill) {
    _onFireguardKill = onKill;
    _installSystemHandler();
    return () {
      _onFireguardKill = null;
    };
  }

  // ───── v1.4.34 审计 I1：外部触发（Tasker/Intent/开机广播）─────

  /// 外部触发通道（专用 channel，不与 agn/system 的 handler 互抢）。
  static const _triggerCh = MethodChannel('agn/external_trigger');
  // v1.4.34 审计 H2：桌面小组件通道（agn/widget）+ 深链会话（agn/system）。
  static const _widgetCh = MethodChannel('agn/widget');

  /// 桌面小组件：推送最近会话列表（JSON：[{id,title,updatedAt}]）。
  /// 插件缺失环境（测试/桌面）静默失败，绝不抛异常。
  static Future<void> pushWidgetSessions(String sessionsJson) async =>
      await _safe(() => _widgetCh.invokeMethod<void>(
          'saveSessions', {'sessions_json': sessionsJson}));

  /// 桌面小组件：请求刷新（数据源为 Kotlin 侧缓存）。
  static Future<void> refreshWidget() async =>
      await _safe(() => _widgetCh.invokeMethod<void>('refresh'));

  /// 拉取冷启动时的小组件深链会话 id（一次性消费）。
  static Future<String?> getPendingConversation() async =>
      await _safe(() => _ch.invokeMethod<String>('getPendingConversation'));

  /// 订阅外部触发事件（ExternalTriggerReceiver → Dart）。
  ///
  /// 回调收到 {trigger_id, source, title, body, at}；
  /// 订阅方自行把事件 POST 到后端 `/api/triggers/external`
  /// 落收件箱。返回取消订阅函数；通道缺失环境安全 no-op。
  static void Function() listenExternalTrigger(
      void Function(Map<String, String> event) onEvent) {
    void handler(MethodCall call) {
      if (call.method == 'external_trigger') {
        final m = call.arguments;
        if (m is Map) {
          final event = <String, String>{};
          for (final k in const [
            'trigger_id', 'source', 'title', 'body', 'at'
          ]) {
            final v = m[k]?.toString();
            if (v != null && v.isNotEmpty) event[k] = v;
          }
          if (event.isNotEmpty) onEvent(event);
        }
      }
    }
    _triggerCh.setMethodCallHandler((call) async {
      handler(call);
      return null;
    });
    return () {
      _triggerCh.setMethodCallHandler(null);
    };
  }
}

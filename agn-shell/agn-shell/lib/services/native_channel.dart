/// v1.4.29 原生能力平台通道封装（agn/native → NativeCapabilities.kt）。
///
/// 与 system_channel.dart（agn/system）风格一致：所有调用经 _safe 兜底，
/// MissingPluginException / 任意异常一律安全降级（null 或 false），绝不抛异常，
/// 保证桌面 / 测试 / 插件缺失环境下调用方不崩。
///
/// 对应契约 10 个 Kotlin 方法；真实能力探测与系统设置跳转由平台侧实现，
/// 这里只做通道封装，不冒充能力已实现。
library;

import 'package:flutter/services.dart';

class NativeChannel {
  static const _ch = MethodChannel('agn/native');

  static Future<T?> _safe<T>(Future<T?> Function() body) async {
    try {
      return await body();
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 真实能力探测（Kotlin probeAll 返回 List<Map> 或 Map）。
  /// 插件缺失时返回诚实兜底（available:false / state:needs_device），绝不冒充完成。
  static Future<Map<String, dynamic>> probeAll() async {
    final r = await _safe(() => _ch.invokeMethod<dynamic>('probeAll'));
    if (r is Map) {
      return Map<String, dynamic>.from(r);
    }
    if (r is List) {
      return <String, dynamic>{
        'available': false,
        'state': 'needs_device',
        'items': List<dynamic>.from(r),
      };
    }
    return <String, dynamic>{
      'available': false,
      'state': 'needs_device',
      'detail': 'native channel unavailable',
      'items': <dynamic>[],
    };
  }

  static Future<bool> openAccessibilitySettings() async =>
      await _safe<bool>(
          () => _ch.invokeMethod<bool>('openAccessibilitySettings')) ??
      false;

  static Future<bool> openNotificationAccessSettings() async =>
      await _safe<bool>(
          () => _ch.invokeMethod<bool>('openNotificationAccessSettings')) ??
      false;

  static Future<bool> openUsageAccessSettings() async =>
      await _safe<bool>(
          () => _ch.invokeMethod<bool>('openUsageAccessSettings')) ??
      false;

  static Future<bool> openBatterySettings() async =>
      await _safe<bool>(() => _ch.invokeMethod<bool>('openBatterySettings')) ??
      false;

  static Future<bool> openOverlaySettings() async =>
      await _safe<bool>(() => _ch.invokeMethod<bool>('openOverlaySettings')) ??
      false;

  static Future<bool> openDeveloperOptions() async =>
      await _safe<bool>(
          () => _ch.invokeMethod<bool>('openDeveloperOptions')) ??
      false;

  /// ACTION_OPEN_DOCUMENT_TREE；真机交互结果需用户选择，这里只如实回传。
  static Future<Map<String, dynamic>?> pickDocumentTree() async {
    final r = await _safe(() => _ch.invokeMethod<dynamic>('pickDocumentTree'));
    return r is Map ? Map<String, dynamic>.from(r) : null;
  }

  /// 申请运行时权限，返回是否授予；插件缺失返回 false。
  static Future<bool> requestPermission(String permission) async =>
      await _safe<bool>(
          () => _ch.invokeMethod<bool>('requestPermission', permission)) ??
      false;

  /// 设备静态信息（Build / SDK / 特性）；插件缺失返回 null。
  static Future<Map<String, dynamic>?> deviceInfo() async {
    final r = await _safe(() => _ch.invokeMethod<dynamic>('deviceInfo'));
    return r is Map ? Map<String, dynamic>.from(r) : null;
  }
}

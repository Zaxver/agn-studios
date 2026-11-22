/// v1.4.34 审计 I5（第四十二批）：崩溃通道 Dart 封装。
///
/// Kotlin 端（CrashChannel.kt）：`agn/crash` MethodChannel。
/// - report：Dart 崩溃上报 Kotlin 统一落盘（filesDir/crash/）
/// - list/read/clear：崩溃报告查看（调试页「崩溃自愈」卡片）
/// 远端模式/测试环境通道不存在时静默（MissingPluginException 回退），
/// 绝不因通道故障影响主流程（crash path 上不能 crash）。
library;

import 'package:flutter/services.dart';

class CrashChannel {
  static const _ch = MethodChannel('agn/crash');

  /// 上报崩溃（fire-and-forget，失败静默）。
  static Future<void> report(
      {required String error, required String stack}) async {
    try {
      await _ch.invokeMethod('report', {'error': error, 'stack': stack});
    } on MissingPluginException {
      // 通道不存在（远端模式/桌面测试）：静默
    } catch (_) {
      // 上报路径上任何失败都必须静默（不能再抛）
    }
  }

  /// 列出最近崩溃（新→旧，至多 20 条：{name, size}）。
  static Future<List<Map<String, dynamic>>> list() async {
    try {
      final r = await _ch.invokeMethod('list');
      if (r is List) {
        return r
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
      }
    } on MissingPluginException {
      // 静默
    } catch (_) {}
    return const [];
  }

  /// 读取单个崩溃报告内容；失败返回 null。
  static Future<String?> read(String name) async {
    try {
      final r = await _ch.invokeMethod('read', {'name': name});
      return r is String ? r : null;
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 清空崩溃目录；失败静默。
  static Future<void> clear() async {
    try {
      await _ch.invokeMethod('clear');
    } on MissingPluginException {
      // 静默
    } catch (_) {}
  }
}
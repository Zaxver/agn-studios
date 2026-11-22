/// v1.4.34 审计 M2（第四十四批）：生成中前台服务 Dart 封装。
///
/// Kotlin 端（AgnForegroundService.kt）：`agn/fgservice` 通道。
/// - start(title)：启动 dataSync 前台服务 + 常驻通知「正在生成…」
/// - update(text)：实时刷新通知文本（流式进度）
/// - stop：停止服务 + 移除通知
/// 远端模式/测试环境通道不存在时静默（MissingPluginException 回退），
/// 不影响聊天主流程。
library;

import 'package:flutter/services.dart';

class FgServiceChannel {
  static const _ch = MethodChannel('agn/fgservice');

  /// 启动生成中前台服务（fire-and-forget，失败静默）。
  static void start({String title = 'AGN'}) {
    _ch.invokeMethod('start', {'title': title}).then((_) {},
        onError: (_) {/* 静默：不影响聊天 */});
  }

  /// 刷新通知文本（流式进度）。
  static void update(String text) {
    _ch.invokeMethod('update', {'text': text}).then((_) {},
        onError: (_) {});
  }

  /// 停止服务 + 移除通知。
  static void stop() {
    _ch.invokeMethod('stop').then((_) {}, onError: (_) {});
  }
}
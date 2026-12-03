// v1.4.34 · 审计 H3（第四十一批）：悬浮聊天通道 Dart 封装。
//
// 对接 Kotlin FloatingChatChannel（agn/floating_chat）：
// - showChat(x, y, w, h, sessions)：显示悬浮聊天窗（标题栏可拖动 +
//   会话选择条 + 消息列表 + 输入框）；
// - updateMessages(conversationId, messages)：推送最近消息更新浮层内容；
// - dismissChat / isChatShowing / canDrawOverlays；
// - Kotlin → Dart 回调：onChatMessage（用户在浮层输入发送）与
//   onConversationSelected（会话 chip 切换）。
//
// 发送链路：浮层输入 → onChatMessage 回调 → 调用方用 AgnApi 走既有
// 聊天链路发送 → 完成后 updateMessages 刷新浮层（不重复造轮子）。
library;
import 'package:flutter/services.dart';

/// 悬浮聊天消息（浮层显示用的精简结构）。
class FloatingChatMessage {
  const FloatingChatMessage({required this.role, required this.content});

  final String role; // user / assistant / system
  final String content;

  Map<String, dynamic> toMap() => {'role': role, 'content': content};
}

class FloatingChatChannel {
  static const _ch = MethodChannel('agn/floating_chat');
  static bool _installed = false;
  static void Function(String text, String conversationId)? _onMessage;
  static void Function(String conversationId)? _onConversationSelected;
  // v5 审计 S-5：语音按钮触摸回调（action=down/up/cancel + 会话 id）。
  static void Function(String action, String conversationId)? _onVoiceTouch;
  /// 安装 Kotlin→Dart 回调（幂等；重复调用会覆盖回调）。
  static void install({
    void Function(String text, String conversationId)? onMessage,
    void Function(String conversationId)? onConversationSelected,
    void Function(String action, String conversationId)? onVoiceTouch,
  }) {
    if (onMessage != null) _onMessage = onMessage;
    if (onConversationSelected != null) {
      _onConversationSelected = onConversationSelected;
    }
    if (onVoiceTouch != null) _onVoiceTouch = onVoiceTouch;
    if (_installed) return;
    _installed = true;
    _ch.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onChatMessage':
          final args = call.arguments;
          final text = (args is Map ? args['text'] : null)?.toString() ?? '';
          final convId =
              (args is Map ? args['conversationId'] : null)?.toString() ?? '';
          if (text.isNotEmpty) _onMessage?.call(text, convId);
          break;
        case 'onConversationSelected':
          final args = call.arguments;
          final id = (args is Map ? args['id'] : null)?.toString() ?? '';
          if (id.isNotEmpty) _onConversationSelected?.call(id);
          break;
        case 'onVoiceTouch':
          // v5 审计 S-5：语音按钮按下/松手（ASR start/stop 由调用方接线）。
          final args = call.arguments;
          final action = (args is Map ? args['action'] : null)?.toString() ?? '';
          final convId =
              (args is Map ? args['conversationId'] : null)?.toString() ?? '';
          _onVoiceTouch?.call(action, convId);
          break;
      }
      return null;
    });
  }

  /// 退订回调（浮层关闭后调用，防止泄漏引用）。
  static void uninstall() {
    _onMessage = null;
    _onConversationSelected = null;
  }

  static Future<T?> _safe<T>(Future<T?> Function() body) async {
    try {
      return await body();
    } on MissingPluginException {
      return null; // 非 Android 平台 / 通道未注册
    } catch (_) {
      return null;
    }
  }

  /// 悬浮窗权限是否已授予。
  static Future<bool> canDrawOverlays() async =>
      await _safe(() => _ch.invokeMethod<bool>('canDrawOverlays')) ?? false;

  /// 悬浮聊天窗是否显示中。
  static Future<bool> isChatShowing() async =>
      await _safe(() => _ch.invokeMethod<bool>('isChatShowing')) ?? false;

  /// 显示悬浮聊天窗。sessions：[{id, title}]（最近会话）。
  /// 返回 Kotlin 侧结果 Map（含 ok/conversationId/error 等），失败为 null。
  static Future<Map<String, dynamic>?> showChat({
    double x = 60,
    double y = 120,
    double w = 520,
    double h = 640,
    List<Map<String, dynamic>> sessions = const [],
  }) async {
    final r = await _safe(() => _ch.invokeMethod<Map<dynamic, dynamic>>(
          'showChat',
          {'x': x, 'y': y, 'w': w, 'h': h, 'sessions': sessions},
        ));
    return r == null ? null : Map<String, dynamic>.from(r);
  }

  /// 推送最近消息更新浮层内容（非当前会话时 Kotlin 侧跳过）。
  static Future<Map<String, dynamic>?> updateMessages(
      String conversationId, List<FloatingChatMessage> messages) async {
    final r = await _safe(() => _ch.invokeMethod<Map<dynamic, dynamic>>(
          'updateMessages',
          {
            'conversationId': conversationId,
            'messages': messages.map((m) => m.toMap()).toList(),
          },
        ));
    return r == null ? null : Map<String, dynamic>.from(r);
  }

  /// 关闭悬浮聊天窗（返回 Kotlin 侧结果，失败 null）。
  static Future<Map<String, dynamic>?> dismissChat() async {
    final r = await _safe(() => _ch.invokeMethod<Map<dynamic, dynamic>>(
          'dismissChat',
        ));
    return r == null ? null : Map<String, dynamic>.from(r);
  }

  /// 关闭悬浮聊天窗（简单版，忽略返回结构）。
  static Future<void> dismiss() async {
    await _safe(() => _ch.invokeMethod('dismissChat'));
  }
  /// v5 审计 S-5：向浮层输入框写入文本（ASR final 结果落框用；
  /// append=true 时在现有文本后追加）。
  static Future<Map<String, dynamic>?> updateInput(String text,
      {bool append = false}) async {
    final r = await _safe(() => _ch.invokeMethod<Map<dynamic, dynamic>>(
          'updateInput', {'text': text, 'append': append},
        ));
    return r == null ? null : Map<String, dynamic>.from(r);
  }
}
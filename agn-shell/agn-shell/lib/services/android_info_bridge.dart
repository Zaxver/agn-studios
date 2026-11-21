// v1.4.34 审计 B2/B3/B4/I2/I3（第十九批）：Android 信息通道的 Dart 封装。
// Kotlin 侧 AndroidInfoChannel（"agn/android_info"）的真实现封装；
// 每个方法独立 try/catch（通道缺失 / 原生异常 → ok:false + error，绝不崩溃）。
// 真机行为（授权引导 / 数据形状）由 Kotlin 返回值如实反映，本层零伪造。
library;

import 'package:flutter/services.dart';

const MethodChannel _ch = MethodChannel('agn/android_info',
    StandardMethodCodec());

Map<String, dynamic> _asMap(dynamic v) =>
    v is Map ? v.map((k, e) => MapEntry(k.toString(), e)) : <String, dynamic>{};

/// B2：读取最近通知（需用户在系统设置 → 通知访问 开启 AGN）。
/// 返回 {ok, notifications:[{package,title,text,post_time,post_time_text}], error?}。
Future<Map<String, dynamic>> readNotifications({int limit = 20}) async {
  try {
    return _asMap(await _ch.invokeMethod<dynamic>(
        'readNotifications', {'limit': limit}));
  } on PlatformException catch (e) {
    return {'ok': false, 'error': e.message ?? e.code};
  } on MissingPluginException {
    return {'ok': false, 'error': '通道不可用（非 Android 环境）'};
  }
}

/// B3：应用用量统计（需系统设置 → 使用情况访问）。
/// 返回 {ok, usage:[{package,label,foreground_ms,last_used}], hours}。
Future<Map<String, dynamic>> queryAppUsage({int hours = 24}) async {
  try {
    return _asMap(
        await _ch.invokeMethod<dynamic>('queryAppUsage', {'hours': hours}));
  } on PlatformException catch (e) {
    return {'ok': false, 'error': e.message ?? e.code};
  } on MissingPluginException {
    return {'ok': false, 'error': '通道不可用（非 Android 环境）'};
  }
}

/// B4：查询接下来 [days] 天日历事件（需 READ_CALENDAR 运行时权限）。
Future<Map<String, dynamic>> queryCalendar({int days = 7}) async {
  try {
    return _asMap(
        await _ch.invokeMethod<dynamic>('queryCalendar', {'days': days}));
  } on PlatformException catch (e) {
    return {'ok': false, 'error': e.message ?? e.code};
  } on MissingPluginException {
    return {'ok': false, 'error': '通道不可用（非 Android 环境）'};
  }
}

/// B4：创建日历事件（需 WRITE_CALENDAR 运行时权限）。
Future<Map<String, dynamic>> createCalendarEvent({
  required String title,
  required int beginMs,
  int? endMs,
  String description = '',
  bool allDay = false,
}) async {
  try {
    return _asMap(await _ch.invokeMethod<dynamic>('createCalendarEvent', {
      'title': title,
      'begin_ms': beginMs,
      if (endMs != null) 'end_ms': endMs,
      'description': description,
      'all_day': allDay,
    }));
  } on PlatformException catch (e) {
    return {'ok': false, 'error': e.message ?? e.code};
  } on MissingPluginException {
    return {'ok': false, 'error': '通道不可用（非 Android 环境）'};
  }
}

/// I2：精确闹钟（setExactAndAllowWhileIdle；Android 12+ 需用户授权精确闹钟）。
Future<Map<String, dynamic>> scheduleExactAlarm({
  required int triggerAtMs,
  int? id,
  String label = 'AGN 定时任务',
}) async {
  try {
    return _asMap(await _ch.invokeMethod<dynamic>('scheduleExactAlarm', {
      'trigger_at_ms': triggerAtMs,
      if (id != null) 'id': id,
      'label': label,
    }));
  } on PlatformException catch (e) {
    return {'ok': false, 'error': e.message ?? e.code};
  } on MissingPluginException {
    return {'ok': false, 'error': '通道不可用（非 Android 环境）'};
  }
}

/// I3：Keystore 加密写入（AES-256-GCM，密钥常驻 AndroidKeyStore）。
Future<Map<String, dynamic>> securePut(String key, String value) async {
  try {
    return _asMap(await _ch
        .invokeMethod<dynamic>('securePut', {'key': key, 'value': value}));
  } on PlatformException catch (e) {
    return {'ok': false, 'error': e.message ?? e.code};
  } on MissingPluginException {
    return {'ok': false, 'error': '通道不可用（非 Android 环境）'};
  }
}

/// I3：Keystore 加密读取（解密失败 / 不存在返回 missing:true）。
Future<Map<String, dynamic>> secureGet(String key) async {
  try {
    return _asMap(await _ch.invokeMethod<dynamic>('secureGet', {'key': key}));
  } on PlatformException catch (e) {
    return {'ok': false, 'error': e.message ?? e.code};
  } on MissingPluginException {
    return {'ok': false, 'error': '通道不可用（非 Android 环境）'};
  }
}
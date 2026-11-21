// v1.4.34 审计 B2/B3/B4/I2/I3（第十九批）：后端工具声明一致性测试。
// 验证 device_tool_schemas 的 7 个新工具：名称集合、required 参数、
// 描述里含授权提示（不冒充默认可用）。
import 'dart:convert';


import 'package:test/test.dart' as t;
import 'package:test/test.dart' show expect, contains;
import 'package:matcher/matcher.dart' show greaterThan;

import 'package:agn_server/device_tool_schemas.dart';

void main() {
  t.test('S1 kDeviceToolNames 含 7 个新工具', () {
    for (final n in [
      'read_notifications',
      'app_usage',
      'calendar_query',
      'calendar_create',
      'exact_alarm',
      'secure_put',
      'secure_get',
    ]) {
      expect(kDeviceToolNames.contains(n), true, reason: n);
    }
  });

  t.test('S2 deviceToolSchemas 覆盖全部 kDeviceToolNames', () {
    final names = deviceToolSchemas()
        .map((s) => (s['function'] as Map)['name'] as String)
        .toSet();
    for (final n in kDeviceToolNames) {
      expect(names.contains(n), true, reason: n);
    }
  });

  t.test('S3 required 参数：calendar_create 需 title+begin_ms，exact_alarm 需 trigger_at_ms', () {
    final byName = <String, Map<String, dynamic>>{};
    for (final s in deviceToolSchemas()) {
      byName[(s['function'] as Map)['name'] as String] =
          (s['function'] as Map<String, dynamic>);
    }
    expect(
        (byName['calendar_create']!['parameters']
                as Map<String, dynamic>)['required'],
        ['title', 'begin_ms']);
    expect(
        (byName['exact_alarm']!['parameters']
                as Map<String, dynamic>)['required'],
        ['trigger_at_ms']);
    expect(
        (byName['secure_put']!['parameters']
                as Map<String, dynamic>)['required'],
        ['key', 'value']);
  });

  t.test('S4 描述含授权提示（不冒充默认可用）', () {
    final byDesc = <String, String>{};
    for (final s in deviceToolSchemas()) {
      byDesc[(s['function'] as Map)['name'] as String] =
          ((s['function'] as Map)['description'] ?? '') as String;
    }
    expect(byDesc['read_notifications'], contains('通知访问'));
    expect(byDesc['app_usage'], contains('使用情况访问'));
    expect(byDesc['calendar_query'], contains('READ_CALENDAR'));
    expect(byDesc['exact_alarm'], contains('精确闹钟'));
    expect(byDesc['secure_put'], contains('AndroidKeyStore'));
  });

  t.test('S5 jsonEncode 可序列化（WS 传输安全）', () {
    final encoded = jsonEncode(deviceToolSchemas());
    expect(encoded.length, greaterThan(1000));
    expect(encoded, contains('read_notifications'));
  });
}

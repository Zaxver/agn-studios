// v1.4.34 审计 B2/B3/B4/I2/I3（第十九批）：Android 信息通道测试。
// 覆盖：路由分发（7 工具 → androidInfo 通道）、DeviceToolExecutor 注入
// 执行（参数透传 + ok/失败归一化）、既有工具零回归（system 路由不变）。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/services/device_tool_router.dart';

void main() {
  group('B19. 路由分发', () {
    test('R1 七个新工具全部路由到 androidInfo', () {
      for (final t in [
        'read_notifications',
        'app_usage',
        'calendar_query',
        'calendar_create',
        'exact_alarm',
        'secure_put',
        'secure_get',
      ]) {
        expect(routeDeviceTool(t), DeviceChannel.androidInfo, reason: t);
      }
    });

    test('R2 既有工具路由零回归', () {
      expect(routeDeviceTool('tap'), DeviceChannel.a11y);
      expect(routeDeviceTool('screenshot'), DeviceChannel.screenCapture);
      expect(routeDeviceTool('js_eval'), DeviceChannel.quickjs);
      expect(routeDeviceTool('device_info'), DeviceChannel.system);
      expect(routeDeviceTool('notify'), DeviceChannel.system);
    });
  });

  group('B19. 注入执行', () {
    test('E1 read_notifications 参数透传 + 成功归一化', () async {
      final calls = <(String, String, Map<String, dynamic>)>[];
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        calls.add((channel, method, args));
        return {'ok': true, 'notifications': <dynamic>[]};
      });
      final r = await exec.execute('read_notifications', {'limit': 5});
      expect(calls.length, 1);
      expect(calls[0].$1, 'agn/android_info');
      expect(calls[0].$2, 'readNotifications');
      expect(calls[0].$3['limit'], 5);
      expect(r['success'], true);
      expect(r['via'], 'androidInfo');
      // output 是 jsonEncode 的完整结果
      final decoded = jsonDecode(r['output'] as String) as Map<String, dynamic>;
      expect(decoded['ok'], true);
    });

    test('E2 未授权 → success:false + error 透传', () async {
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        return {
          'ok': false,
          'error': '通知读取未授权：请在系统设置 → 通知访问 中开启 AGN',
          'needsPermission': true,
        };
      });
      final r = await exec.execute('read_notifications', {});
      expect(r['success'], false);
      expect((r['output'] as String), contains('通知读取未授权'));
    });

    test('E3 calendar_create 必填参数转换（begin_ms int）', () async {
      final calls = <(String, String, Map<String, dynamic>)>[];
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        calls.add((channel, method, args));
        return {'ok': true, 'event_id': '42'};
      });
      final r = await exec.execute('calendar_create', {
        'title': '测试事件',
        'begin_ms': 1735689600000,
      });
      expect(calls[0].$2, 'createCalendarEvent');
      expect(calls[0].$3['title'], '测试事件');
      expect(calls[0].$3['begin_ms'], 1735689600000);
      expect(calls[0].$3['end_ms'], null);
      expect(r['success'], true);
    });

    test('E4 secure_put / secure_get 参数形状', () async {
      final calls = <(String, String, Map<String, dynamic>)>[];
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        calls.add((channel, method, args));
        return {'ok': true};
      });
      await exec.execute('secure_put', {'key': 'k1', 'value': 'v1'});
      await exec.execute('secure_get', {'key': 'k1'});
      expect(calls[0].$2, 'securePut');
      expect(calls[0].$3['value'], 'v1');
      expect(calls[1].$2, 'secureGet');
      expect(calls[1].$3['key'], 'k1');
    });

    test('E5 通道异常 → output 如实含异常、不崩溃', () async {
      final exec = DeviceToolExecutor(
          call: (channel, method, args) async => throw Exception('插件缺失'));
      final r = await exec.execute('app_usage', {});
      expect(r['success'], false);
      expect((r['output'] as String), contains('插件缺失'));
    });

    test('E6 exact_alarm 触发时间透传', () async {
      final calls = <(String, String, Map<String, dynamic>)>[];
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        calls.add((channel, method, args));
        return {'ok': true, 'alarm_id': 7, 'trigger_at_ms': 123456};
      });
      await exec.execute('exact_alarm', {'trigger_at_ms': 123456});
      expect(calls[0].$2, 'scheduleExactAlarm');
      expect(calls[0].$3['trigger_at_ms'], 123456);
      expect(calls[0].$3['label'], 'AGN 定时任务'); // 缺省 label
    });
  });
}
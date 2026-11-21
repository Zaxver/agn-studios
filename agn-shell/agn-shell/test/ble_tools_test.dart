// v1.4.34 审计 B5（第三十五批）：蓝牙 BLE 工具族前端测试。
// 覆盖：路由分发（10 工具 → ble 通道）、DeviceToolExecutor 注入执行
//（参数透传 + ok/失败归一化）、既有工具零回归（system/a11y 路由不变）。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/device_tool_router.dart';

void main() {
  group('B35. 路由分发', () {
    test('R1 十个 BLE 工具全部路由到 ble 通道', () {
      for (final t in [
        'ble_scan',
        'ble_status',
        'ble_connect',
        'ble_disconnect',
        'ble_discover',
        'ble_read',
        'ble_write',
        'ble_subscribe',
        'ble_unsubscribe',
        'ble_notifications',
      ]) {
        expect(routeDeviceTool(t), DeviceChannel.ble, reason: t);
      }
    });

    test('R2 既有工具路由零回归', () {
      expect(routeDeviceTool('tap'), DeviceChannel.a11y);
      expect(routeDeviceTool('screenshot'), DeviceChannel.screenCapture);
      expect(routeDeviceTool('js_eval'), DeviceChannel.quickjs);
      expect(routeDeviceTool('read_notifications'), DeviceChannel.androidInfo);
      expect(routeDeviceTool('device_info'), DeviceChannel.system);
      expect(routeDeviceTool('notify'), DeviceChannel.system);
      // 未知工具仍走 system（不破坏既有兜底）
      expect(routeDeviceTool('unknown_tool'), DeviceChannel.system);
    });
  });

  group('B35. 注入执行', () {
    test('E1 ble_scan 参数透传 + 成功归一化', () async {
      final calls = <(String, String, Map<String, dynamic>)>[];
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        calls.add((channel, method, args));
        return {
          'ok': true,
          'devices': <dynamic>[
            {
              'device_id': 'AA:BB:CC:DD:EE:FF',
              'name': 'MyDevice',
              'rssi': -60,
            }
          ],
          'count': 1,
        };
      });
      final r = await exec.execute(
          'ble_scan', {'name': 'MyDevice', 'duration_ms': 3000});
      expect(calls.length, 1);
      expect(calls[0].$1, 'agn/ble');
      expect(calls[0].$2, 'scan');
      expect(calls[0].$3['name'], 'MyDevice');
      expect(calls[0].$3['duration_ms'], 3000);
      expect(r['success'], true);
      expect(r['via'], 'ble');
      final decoded = jsonDecode(r['output'] as String) as Map<String, dynamic>;
      expect(decoded['count'], 1);
      expect((decoded['devices'] as List).length, 1);
    });

    test('E2 ble_connect 参数透传（缺省 device_id 兜底空串）', () async {
      final calls = <(String, String, Map<String, dynamic>)>[];
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        calls.add((channel, method, args));
        return {'ok': true, 'device_id': 'AA:BB:CC:DD:EE:FF'};
      });
      final r = await exec.execute('ble_connect', {'device_id': 'AA:BB'});
      expect(calls[0].$1, 'agn/ble');
      expect(calls[0].$2, 'connect');
      expect(calls[0].$3['device_id'], 'AA:BB');
      expect(r['success'], true);
    });

    test('E3 ble_write hex 参数透传', () async {
      final calls = <(String, String, Map<String, dynamic>)>[];
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        calls.add((channel, method, args));
        return {'ok': true, 'written': 2};
      });
      final r = await exec.execute('ble_write', {
        'device_id': 'AA:BB',
        'service_uuid': '0000ffe0-0000-1000-8000-00805f9b34fb',
        'characteristic_uuid': '0000ffe1-0000-1000-8000-00805f9b34fb',
        'value_hex': '0100',
      });
      expect(calls[0].$2, 'write');
      expect(calls[0].$3['value_hex'], '0100');
      expect(r['success'], true);
    });

    test('E4 通道失败如实归一化（success:false）', () async {
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        return {'ok': false, 'error': '蓝牙适配器不可用或未开启'};
      });
      final r = await exec.execute('ble_scan', {});
      expect(r['success'], false);
      expect(r['via'], 'ble');
      // 失败时 output 为纯 error 文本（非 JSON）
      expect(r['output'].toString(), contains('蓝牙适配器'));
    });

    test('E5 通道异常被兜底捕获（不向上穿透崩溃）', () async {
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        throw Exception('boom');
      });
      final r = await exec.execute('ble_status', {});
      expect(r['success'], false);
      expect(r['via'], 'ble');
      expect(r['output'].toString(), contains('boom'));
    });

    test('E6 ble_scan duration_ms 缺省兜底 8000', () async {
      final calls = <(String, String, Map<String, dynamic>)>[];
      final exec = DeviceToolExecutor(call: (channel, method, args) async {
        calls.add((channel, method, args));
        return {'ok': true, 'devices': <dynamic>[], 'count': 0};
      });
      await exec.execute('ble_scan', {});
      expect(calls[0].$3['duration_ms'], 8000);
      expect(calls[0].$3['name'], '');
      expect(calls[0].$3['address'], '');
    });
  });
}
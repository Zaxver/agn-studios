// v1.4.33 · P0-2/3/5 前端桥接分发回归（全离线，注入 fake 通道）。
//
// 验证：5 个原生 MethodChannel 真被路由、a11y 失败只让既有工具回落 su、
// 新增工具失败如实上报、browser_* 找到活跃 WebView、既有工具零回归。
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/bridge_dispatch.dart';
import 'package:agn_app/services/browser_bridge.dart';
import 'package:agn_app/services/device_tool_router.dart'
    show routeDeviceTool, DeviceChannel;

class _Calls {
  final List<String> device = <String>[];
  final List<String> system = <String>[];
  final List<String> browser = <String>[];
  Map<String, dynamic> deviceReply = <String, dynamic>{'ok': true, 'v': 1};
  Map<String, dynamic> systemReply = <String, dynamic>{
    'output': 'SU_OK',
    'success': true,
  };
  Map<String, dynamic> browserReply = <String, dynamic>{
    'output': 'WEB_OK',
    'success': true,
  };
  bool deviceThrows = false;

  Future<Map<String, dynamic>> deviceCall(
      String ch, String method, Map<String, dynamic> args) async {
    device.add('$ch.$method');
    if (deviceThrows) throw StateError('channel boom');
    return Map<String, dynamic>.from(deviceReply);
  }

  Future<Map<String, dynamic>> systemCall(
      String tool, Map<String, dynamic> args) async {
    system.add(tool);
    return Map<String, dynamic>.from(systemReply);
  }

  Future<Map<String, dynamic>> browserCall(
      String tool, Map<String, dynamic> args) async {
    browser.add(tool);
    return Map<String, dynamic>.from(browserReply);
  }

  BridgeDispatcher dispatcher({bool withBrowser = true}) => BridgeDispatcher(
        deviceCall: deviceCall,
        systemCall: systemCall,
        browserCall: withBrowser ? browserCall : null,
      );
}

void main() {
  setUp(() => browserBridgeRegistry.unregister());
  tearDown(() => browserBridgeRegistry.unregister());

  group('R. 路由纯函数', () {
    test('R1 设备工具 → device', () {
      for (final t in <String>[
        'tap',
        'swipe',
        'press_key',
        'ui_tree_dump',
        'ui_click_text',
        'ui_scroll',
        'screenshot',
        'overlay_show',
        'overlay_hide',
        'overlay_update',
        'js_eval',
      ]) {
        expect(routeBridge(t), BridgeRoute.device, reason: t);
      }
    });

    test('R2 browser_* → browser', () {
      for (final t in <String>[
        'browser_navigate',
        'browser_click',
        'browser_scroll',
        'browser_extract',
        'browser_screenshot',
        'browser_unknown_future',
      ]) {
        expect(routeBridge(t), BridgeRoute.browser, reason: t);
      }
    });

    test('R3 既有工具 / 未知工具一律 system（别修坏）', () {
      for (final t in <String>[
        'device_info',
        'battery_status',
        'clipboard_read',
        'clipboard_write',
        'show_toast',
        'notify',
        'open_app',
        'list_installed_apps',
        'input_text',
        'termux_exec',
        'tool_confirm',
        'totally_unknown',
      ]) {
        expect(routeBridge(t), BridgeRoute.system, reason: t);
      }
      expect(routeDeviceTool('input_text'), DeviceChannel.system);
    });
  });

  group('S. 既有 system 路径', () {
    test('S1 未知工具逐字走 systemCall，参数与结果不变', () async {
      final c = _Calls();
      final r = await c.dispatcher().execute('device_info', <String, dynamic>{});
      expect(r['output'], 'SU_OK');
      expect(r['success'], true);
      expect(c.system, <String>['device_info']);
      expect(c.device, isEmpty);
      expect(c.browser, isEmpty);
    });
  });

  group('D. 原生设备通道', () {
    test('D1 a11y 成功 → 不回落 su，via 标明通道', () async {
      final c = _Calls();
      final r = await c.dispatcher().execute(
          'tap', <String, dynamic>{'x': 10, 'y': 20});
      expect(r['success'], true);
      expect(r['via'], 'a11y');
      expect(c.device, <String>['agn/a11y.gestureClick']);
      expect(c.system, isEmpty);
    });

    test('D2 tap 通道未就绪 → 回落既有 su 链路', () async {
      final c = _Calls()
        ..deviceReply = <String, dynamic>{
          'ok': false,
          'error': 'a11y_not_connected',
        };
      final r = await c.dispatcher().execute(
          'tap', <String, dynamic>{'x': 1, 'y': 2});
      expect(r['success'], true);
      expect(r['via'], 'a11y->su');
      expect(c.system, <String>['tap']);
    });

    test('D3 press_key 无对应全局动作 → 回落 su', () async {
      final c = _Calls();
      final r = await c.dispatcher().execute(
          'press_key', <String, dynamic>{'key': 'VOLUME_UP'});
      expect(r['success'], true);
      expect(c.system, <String>['press_key']);
      expect(c.device, isEmpty, reason: 'a11y 无此动作，不应发通道调用');
    });

    test('D4 press_key BACK → 走 a11y globalAction，不回落', () async {
      final c = _Calls();
      final r = await c.dispatcher().execute(
          'press_key', <String, dynamic>{'key': 'BACK'});
      expect(r['success'], true);
      expect(c.device, <String>['agn/a11y.globalAction']);
      expect(c.system, isEmpty);
    });

    test('D5 screenshot 失败 → 如实上报，绝不回落伪造', () async {
      final c = _Calls()
        ..deviceReply = <String, dynamic>{
          'ok': false,
          'error': 'media_projection_denied',
        };
      final r = await c.dispatcher().execute('screenshot', <String, dynamic>{});
      expect(r['success'], false);
      expect(r['output'], 'media_projection_denied');
      expect(c.system, isEmpty);
    });

    test('D6 ui_tree_dump / js_eval 分别命中正确通道', () async {
      final c = _Calls();
      await c.dispatcher().execute('ui_tree_dump', <String, dynamic>{});
      await c.dispatcher().execute(
          'js_eval', <String, dynamic>{'code': '1+2'});
      expect(c.device, <String>[
        'agn/a11y.getFlatTree',
        'agn/quickjs.evalOneShot',
      ]);
    });

    test('D7 overlay_* 失败如实上报，不回落', () async {
      final c = _Calls()
        ..deviceReply = <String, dynamic>{
          'ok': false,
          'error': 'overlay_permission_missing',
        };
      final r = await c.dispatcher().execute(
          'overlay_show', <String, dynamic>{'text': 'hi'});
      expect(r['success'], false);
      expect(c.device, <String>['agn/overlay.show']);
      expect(c.system, isEmpty);
    });

    test('D8 通道异常不让 bridge 卡死，既有工具仍可回落 su', () async {
      final c = _Calls()..deviceThrows = true;
      final r = await c.dispatcher().execute(
          'swipe', <String, dynamic>{'x1': 0, 'y1': 0, 'x2': 1, 'y2': 1});
      expect(r['success'], true, reason: '异常后回落 su');
      expect(c.system, <String>['swipe']);
    });
  });

  group('B. 浏览器 Agent', () {
    test('B1 注入活跃页面 → browser_navigate 真调用', () async {
      final c = _Calls();
      final r = await c.dispatcher().execute(
          'browser_navigate', <String, dynamic>{'url': 'https://example.com'});
      expect(r['success'], true);
      expect(r['output'], 'WEB_OK');
      expect(c.browser, <String>['browser_navigate']);
      expect(c.system, isEmpty);
      expect(c.device, isEmpty);
    });

    test('B2 未激活页面 → 如实失败，不伪造', () async {
      final c = _Calls();
      final r = await c.dispatcher(withBrowser: false).execute(
          'browser_extract', <String, dynamic>{});
      expect(r['success'], false);
      expect(r['via'], 'browser');
      expect(r['output'].toString(), contains('未激活'));
      expect(c.system, isEmpty);
    });

    test('B3 注册表 register / unregister / 异常兜底', () async {
      expect(browserBridgeRegistry.isActive, isFalse);
      final before = await browserBridgeRegistry.call(
          'browser_extract', <String, dynamic>{});
      expect(before['success'], false);

      browserBridgeRegistry.register((tool, args) async =>
          <String, dynamic>{'output': 'from:$tool', 'success': true});
      expect(browserBridgeRegistry.isActive, isTrue);
      final ok = await browserBridgeRegistry.call(
          'browser_extract', <String, dynamic>{});
      expect(ok['success'], true);
      expect(ok['output'], 'from:browser_extract');

      browserBridgeRegistry.register((tool, args) async => throw 'boom');
      final bad = await browserBridgeRegistry.call(
          'browser_click', <String, dynamic>{});
      expect(bad['success'], false);
      expect(bad['output'].toString(), contains('异常'));

      browserBridgeRegistry.unregister();
      expect(browserBridgeRegistry.isActive, isFalse);
    });
  });
}

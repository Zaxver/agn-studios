// v1.4.33 · P0-2/P0-3 前端路由单测。
// DeviceToolExecutor 通过 ChannelCall 注入 fake，因此全部用例在离线环境
// 即可完整验证「工具→通道→方法→参数」映射与如实降级，不需要真机 / 插件。
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/device_tool_router.dart';

/// 记录每次平台调用，便于断言路由与参数。
class _Recorder {
  final List<_Call> calls = <_Call>[];
  Map<String, dynamic> reply = <String, dynamic>{'ok': true, 'value': 1};

  Future<Map<String, dynamic>> call(
      String channel, String method, Map<String, dynamic> args) async {
    calls.add(_Call(channel, method, args));
    return Map<String, dynamic>.from(reply);
  }
}

class _Call {
  final String channel;
  final String method;
  final Map<String, dynamic> args;
  _Call(this.channel, this.method, this.args);
}

void main() {
  group('routeDeviceTool 纯路由', () {
    test('设备操控工具优先走无障碍通道', () {
      for (final t in <String>[
        'tap', 'swipe', 'press_key', 'ui_tree_dump', 'ui_click_text', 'ui_scroll'
      ]) {
        expect(routeDeviceTool(t), DeviceChannel.a11y, reason: t);
      }
    });

    test('截屏 / 悬浮窗 / JS 分别走各自通道', () {
      expect(routeDeviceTool('screenshot'), DeviceChannel.screenCapture);
      expect(routeDeviceTool('overlay_show'), DeviceChannel.overlay);
      expect(routeDeviceTool('overlay_hide'), DeviceChannel.overlay);
      expect(routeDeviceTool('overlay_update'), DeviceChannel.overlay);
      expect(routeDeviceTool('js_eval'), DeviceChannel.quickjs);
    });

    test('未知 / 既有工具一律回落 system（别修坏既有 su 链路）', () {
      for (final t in <String>[
        'device_info', 'clipboard_read', 'show_toast', 'termux_exec',
        'input_text', 'open_app', 'list_installed_apps', 'unknown_xyz', ''
      ]) {
        expect(routeDeviceTool(t), DeviceChannel.system, reason: t);
      }
    });
  });

  group('globalActionForKey 映射', () {
    test('支持的全局动作返回 AccessibilityService 常量', () {
      expect(globalActionForKey('BACK'), 1);
      expect(globalActionForKey('home'), 2);
      expect(globalActionForKey('RECENTS'), 3);
      expect(globalActionForKey('notifications'), 4);
      expect(globalActionForKey('QUICK_SETTINGS'), 5);
    });

    test('无障碍无法完成的按键返回 null（交回 su，绝不伪造）', () {
      expect(globalActionForKey('VOLUME_UP'), isNull);
      expect(globalActionForKey('ENTER'), isNull);
      expect(globalActionForKey(''), isNull);
    });
  });

  group('DeviceToolExecutor 参数映射', () {
    test('tap → agn/a11y.gestureClick(x,y)', () async {
      final rec = _Recorder();
      final ex = DeviceToolExecutor(call: rec.call);
      final r = await ex.execute('tap', <String, dynamic>{'x': 12, 'y': 34});
      expect(r['success'], true);
      expect(r['via'], 'a11y');
      expect(rec.calls.single.channel, 'agn/a11y');
      expect(rec.calls.single.method, 'gestureClick');
      expect(rec.calls.single.args['x'], 12.0);
      expect(rec.calls.single.args['y'], 34.0);
    });

    test('swipe → gestureSwipe 四点 + 默认 300ms', () async {
      final rec = _Recorder();
      final ex = DeviceToolExecutor(call: rec.call);
      await ex.execute('swipe', <String, dynamic>{
        'x1': 1, 'y1': 2, 'x2': 3, 'y2': 4,
      });
      final c = rec.calls.single;
      expect(c.method, 'gestureSwipe');
      expect(c.args['x1'], 1.0);
      expect(c.args['y2'], 4.0);
      expect(c.args['duration'], 300);
    });

    test('press_key 映射 HOME → globalAction(2)', () async {
      final rec = _Recorder();
      final ex = DeviceToolExecutor(call: rec.call);
      await ex.execute('press_key', <String, dynamic>{'key': 'HOME'});
      expect(rec.calls.single.method, 'globalAction');
      expect(rec.calls.single.args['action'], 2);
    });

    test('press_key 不支持的键不调通道，标记 su_fallback', () async {
      final rec = _Recorder();
      final ex = DeviceToolExecutor(call: rec.call);
      final r = await ex.execute(
          'press_key', <String, dynamic>{'key': 'VOLUME_UP'});
      expect(rec.calls, isEmpty);
      expect(r['success'], false);
      expect(r['su_fallback'], true);
    });

    test('ui_tree_dump / ui_click_text / ui_scroll 走 a11y 对应方法', () async {
      final rec = _Recorder();
      final ex = DeviceToolExecutor(call: rec.call);
      await ex.execute('ui_tree_dump', <String, dynamic>{});
      await ex.execute('ui_click_text',
          <String, dynamic>{'text': '登录', 'partial': true});
      await ex.execute('ui_scroll', <String, dynamic>{'direction': 'down'});
      expect(rec.calls.length, 3);
      expect(rec.calls[0].method, 'getFlatTree');
      expect(rec.calls[1].method, 'clickByText');
      expect(rec.calls[1].args['text'], '登录');
      expect(rec.calls[1].args['partial'], true);
      expect(rec.calls[2].method, 'performScroll');
      expect(rec.calls[2].args['direction'], 'down');
    });

    test('screenshot → agn/screen_capture.captureScreen', () async {
      final rec = _Recorder();
      final ex = DeviceToolExecutor(call: rec.call);
      await ex.execute('screenshot', <String, dynamic>{});
      expect(rec.calls.single.channel, 'agn/screen_capture');
      expect(rec.calls.single.method, 'captureScreen');
    });

    test('overlay_show/hide/update → agn/overlay', () async {
      final rec = _Recorder();
      final ex = DeviceToolExecutor(call: rec.call);
      await ex.execute('overlay_show', <String, dynamic>{'text': 'AGN'});
      await ex.execute('overlay_update', <String, dynamic>{'text': '新'});
      await ex.execute('overlay_hide', <String, dynamic>{});
      expect(rec.calls.map((c) => c.method).toList(),
          <String>['show', 'update', 'dismiss']);
      expect(rec.calls.first.channel, 'agn/overlay');
      expect(rec.calls.first.args['text'], 'AGN');
    });

    test('js_eval → agn/quickjs.evalOneShot（一次性，不残留 runtime）', () async {
      final rec = _Recorder();
      final ex = DeviceToolExecutor(call: rec.call);
      await ex.execute('js_eval', <String, dynamic>{'code': '1+2'});
      expect(rec.calls.single.channel, 'agn/quickjs');
      expect(rec.calls.single.method, 'evalOneShot');
      expect(rec.calls.single.args['source'], '1+2');
    });
  });

  group('如实降级', () {
    test('Kotlin 返回 ok:false → success=false 且 output 是真实 error', () async {
      final rec = _Recorder()
        ..reply = <String, dynamic>{
          'ok': false,
          'error': 'accessibility_service_not_connected',
        };
      final ex = DeviceToolExecutor(call: rec.call);
      final r = await ex.execute('tap', <String, dynamic>{'x': 1, 'y': 1});
      expect(r['success'], false);
      expect(r['output'], 'accessibility_service_not_connected');
    });

    test('注入通道抛异常 → execute 层兜底归一化失败，不崩溃不伪造成功', () async {
      final ex = DeviceToolExecutor(
        call: (String c, String m, Map<String, dynamic> a) async =>
            throw StateError('plugin crashed'),
      );
      final r = await ex.execute('screenshot', <String, dynamic>{});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('plugin crashed'));
    });

    test('system 路由的工具不执行任何通道调用', () async {
      final rec = _Recorder();
      final ex = DeviceToolExecutor(call: rec.call);
      final r = await ex.execute('device_info', <String, dynamic>{});
      expect(rec.calls, isEmpty);
      expect(r['success'], false);
      expect(r['via'], 'system');
    });
  });

  group('回退集合', () {
    test('既有设备工具可回退 su，新工具不在集合内', () {
      expect(kDeviceToolSuFallback.containsAll(
          <String>['tap', 'swipe', 'press_key', 'input_text']), isTrue);
      expect(kDeviceToolSuFallback.contains('screenshot'), isFalse);
      expect(kDeviceToolSuFallback.contains('js_eval'), isFalse);
    });
  });
}

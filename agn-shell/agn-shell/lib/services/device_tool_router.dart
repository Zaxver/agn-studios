// v1.4.33 · P0-2 / P0-3：把 v1.4.32 真机上已挂载、但 Dart 侧零调用的
// 5 个原生 MethodChannel 接进 Agent 工具链。
//
// 背景（见仓库根 Function-Phase-Task-Analysis.md / Latest-check.md §2）：
//   Kotlin 侧 AgnAccessibilityService / ScreenCaptureChannel / OverlayChannel /
//   QuickJsRuntime 已是真实现，MainActivity.configureFlutterEngine 也已挂载，
//   但 Dart 侧只有 agn/native 封装，设备工具仍全部走 agn/system.bridgeTool
//   → runSuCommand("input ...")，无 root 即失效。
//
// 本文件的职责（只做「路由 + 归一化」，不冒充真机验证）：
//   1) routeDeviceTool()：纯函数，工具名 → 应优先使用的原生通道。
//   2) DeviceToolExecutor：把工具调用翻译成对应 MethodChannel 方法与参数，
//      并把 Kotlin 的 {ok,...} / bool 结果归一化为 WS 桥接约定的
//      {output, success}。执行器通过 ChannelCall 注入，因而**可离线完整单测**。
//   3) a11y 未连接 / 插件缺失时如实 ok:false，由调用方决定是否回退 su，
//      绝不伪造「已点击 / 已截屏」。
//
// 如实边界：本文件不验证无障碍服务是否已在真机开启、MediaProjection 是否已授权、
// QuickJS .so 是否加载成功——这些由 Kotlin 侧返回的 ok / error 如实反映。
library;

import 'dart:convert';

import 'package:flutter/services.dart';

/// 设备类工具应优先使用的原生通道；[system] 表示沿用既有
/// `agn/system.bridgeTool`（su input 回退链路），不改动既有行为。
enum DeviceChannel { a11y, screenCapture, overlay, quickjs, androidInfo, ble, screenPick, voice, system }
/// 纯函数：工具名 → 目标通道。未知工具一律回落 [DeviceChannel.system]，
/// 保证「别修坏」——所有既有工具（device_info / clipboard / termux / ...）
/// 仍走原来的 SystemChannel.bridge 路径，逐字不变。
DeviceChannel routeDeviceTool(String tool) {
  switch (tool) {
    case 'tap':
    case 'swipe':
    case 'press_key':
    case 'ui_tree_dump':
    case 'ui_click_text':
    case 'ui_scroll':
      return DeviceChannel.a11y;
    case 'screenshot':
      return DeviceChannel.screenCapture;
    // v1.4.34 审计 B12（第四十六批）：圈选识屏（悬浮圈选 + 局部 OCR）。
    case 'screen_pick':
      return DeviceChannel.screenPick;
    case 'overlay_show':
    case 'overlay_hide':
    case 'overlay_update':
      return DeviceChannel.overlay;
    case 'js_eval':
      return DeviceChannel.quickjs;
    // v1.4.34 审计 B2/B3/B4/I2/I3（第十九批）：Android 信息工具族。
    case 'read_notifications':
    case 'app_usage':
    case 'calendar_query':
    case 'calendar_create':
    case 'exact_alarm':
    case 'secure_get':
    case 'secure_put':
      return DeviceChannel.androidInfo;
    // v1.4.34 审计 B5（第三十五批）：蓝牙 BLE 工具族。
    case 'ble_scan':
    case 'ble_status':
    case 'ble_connect':
    case 'ble_disconnect':
    case 'ble_discover':
    case 'ble_read':
    case 'ble_write':
    case 'ble_subscribe':
    case 'ble_unsubscribe':
    case 'ble_notifications':
      return DeviceChannel.ble;
    // v4 需求清单 12-A（第九十二批）：语音 ASR/TTS（系统引擎方案）。
    case 'speech_transcribe':
    case 'speech_speak':
      return DeviceChannel.voice;
    default:
      return DeviceChannel.system;
  }
}

/// 走 a11y 的既有工具，通道失败时可回退 su（保持无 root 之外的兼容路径）。
/// 新增工具（ui_* / screenshot / overlay_* / js_eval）**不回退**，失败如实上报。
const Set<String> kDeviceToolSuFallback = <String>{
  'tap',
  'swipe',
  'press_key',
  'input_text',
};

/// GLOBAL_ACTION_* 常量（AccessibilityService）。只映射无障碍真正支持的
/// 全局动作；VOLUME_UP 等 a11y 无法完成的按键返回 null → 回退 su，如实。
int? globalActionForKey(String key) {
  switch (key.trim().toUpperCase()) {
    case 'BACK':
      return 1; // GLOBAL_ACTION_BACK
    case 'HOME':
      return 2; // GLOBAL_ACTION_HOME
    case 'RECENTS':
    case 'OVERVIEW':
      return 3; // GLOBAL_ACTION_RECENTS
    case 'NOTIFICATIONS':
      return 4; // GLOBAL_ACTION_NOTIFICATIONS
    case 'QUICK_SETTINGS':
      return 5; // GLOBAL_ACTION_QUICK_SETTINGS
    default:
      return null;
  }
}

/// 注入点：一次平台通道调用。测试时注入 fake，即可在不依赖真机/插件的
/// 情况下完整验证路由、参数映射、降级与回退逻辑。
typedef ChannelCall = Future<Map<String, dynamic>> Function(
    String channel, String method, Map<String, dynamic> args);

class DeviceToolExecutor {
  DeviceToolExecutor({ChannelCall? call}) : _call = call ?? _platformCall;

  final ChannelCall _call;

  static const Map<DeviceChannel, String> _channelNames =
      <DeviceChannel, String>{
    DeviceChannel.a11y: 'agn/a11y',
    DeviceChannel.screenCapture: 'agn/screen_capture',
    DeviceChannel.overlay: 'agn/overlay',
    DeviceChannel.quickjs: 'agn/quickjs',
    DeviceChannel.androidInfo: 'agn/android_info',
    DeviceChannel.ble: 'agn/ble',
    DeviceChannel.screenPick: 'agn/screen_pick',
    DeviceChannel.voice: 'agn/voice',
  };

  static final Map<String, MethodChannel> _channels =
      <String, MethodChannel>{
    for (final name in _channelNames.values)
      name: MethodChannel(name),
  };

  /// 真实平台调用：MissingPluginException / 任意异常一律如实降级，
  /// 绝不冒充成功（与既有 NativeChannel._safe 口径一致）。
  // v3 审计报告不完整#3（第七十批）：QuickJS tools 沙箱的工作区根目录。
  // Dart 后端 workspaceRoot 与 llm.dart workspaceDir 同一口径：
  // config.workspace.bind_path（存在则优先）→ dataDir/workspace。
  // 由后端 llm 桥接时填进 args（js_eval → agn/quickjs evalOneShot）；
  // 单元测试可注入 fake 验证参数映射，真机路径有效性归 K4。
  static String quickjsWorkspaceDir = '';
  static Future<Map<String, dynamic>> _platformCall(
      String channel, String method, Map<String, dynamic> args) async {
    try {
      // tools 沙箱透传工作区根（Kotlin 侧防穿越以此为根）。
      if (channel == 'agn/quickjs' &&
          method == 'evalOneShot' &&
          args['sandbox'] == 'tools' &&
          quickjsWorkspaceDir.isNotEmpty &&
          !args.containsKey('workspace')) {
        args['workspace'] = quickjsWorkspaceDir;
      }
      final ch = _channels[channel];
      if (ch == null) {
        return <String, dynamic>{'ok': false, 'error': 'unknown_channel'};
      }
      final r = await ch.invokeMethod<dynamic>(method, args);
      if (r is Map) return Map<String, dynamic>.from(r);
      if (r is bool) return <String, dynamic>{'ok': r};
      return <String, dynamic>{'ok': false, 'error': 'invalid_channel_result'};
    } on MissingPluginException {
      return <String, dynamic>{'ok': false, 'error': 'channel_unavailable'};
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': e.toString()};
    }
  }
  /// 带兜底包装的通道调用：注入的 call（如测试桩）没有自带 try/catch，
  /// 在 execute 层统一兜底，异常一律如实归一化，绝不向上穿透崩溃。
  Future<Map<String, dynamic>> _callWithGuard(
      String channel, String method, Map<String, dynamic> args) async {
    try {
      return await _call(channel, method, args);
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': e.toString()};
    }
  }

  // v3 审计报告 7.6（第七十四批）：应用名单精细权限——
  // 策略表推送。把 config.extras.app_policies {包名: block|confirm|allow}
  // 推给 Kotlin AgnAccessibilityService（setAppPolicies 通道方法），
  // Kotlin 侧在每次 ui_* 操作前按前台包名过策略门。
  //
  // 纯函数：策略表规范化（非法值剔除、allow 不下发——缺省即 allow）。
  static Map<String, String> normalizeAppPolicies(Map raw) {
    final out = <String, String>{};
    for (final e in raw.entries) {
      final pkg = e.key.toString().trim();
      if (pkg.isEmpty) continue;
      final v = e.value.toString().trim();
      if (v == 'block' || v == 'confirm') out[pkg] = v;
    }
    return out;
  }

  /// 推送策略表到原生层。channelCall 可注入（测试桩验证方法名与参数）。
  static Future<Map<String, dynamic>> pushAppPolicies(
      Map raw, {
      ChannelCall? channelCall,
    }) async {
    final policies = normalizeAppPolicies(raw);
    final call = channelCall ?? _platformCall;
    try {
      return await call('agn/a11y', 'setAppPolicies', {
        'policies': policies,
      });
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': e.toString()};
    }
  }
  double _num(Map<String, dynamic> a, String k) {
    final v = a[k];
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0.0;
  }

  /// 执行一个设备工具，返回 WS 桥接约定的 `{output, success, via}`。
  /// `via` 标明实际通道（供测试/诊断），main_screen 只取 output/success。
  Future<Map<String, dynamic>> execute(
      String tool, Map<String, dynamic> args) async {
    final route = routeDeviceTool(tool);
    if (route == DeviceChannel.system) {
      return <String, dynamic>{
        'output': '工具 $tool 不属于设备通道路由',
        'success': false,
        'via': 'system',
      };
    }
    final channel = _channelNames[route]!;

    late String method;
    late Map<String, dynamic> callArgs;
    switch (tool) {
      case 'tap':
        method = 'gestureClick';
        callArgs = <String, dynamic>{
          'x': _num(args, 'x'),
          'y': _num(args, 'y'),
        };
        break;
      case 'swipe':
        method = 'gestureSwipe';
        callArgs = <String, dynamic>{
          'x1': _num(args, 'x1'),
          'y1': _num(args, 'y1'),
          'x2': _num(args, 'x2'),
          'y2': _num(args, 'y2'),
          'duration': (args['duration'] is num)
              ? (args['duration'] as num).toInt()
              : 300,
        };
        break;
      case 'press_key':
        final action = globalActionForKey((args['key'] ?? '').toString());
        if (action == null) {
          // a11y 无此全局动作，交回调用方走 su input keyevent（如实、不伪造）。
          return <String, dynamic>{
            'output': '按下 ${args['key']} 需 su input（无障碍无对应全局动作）',
            'success': false,
            'via': 'a11y',
            'su_fallback': true,
          };
        }
        method = 'globalAction';
        callArgs = <String, dynamic>{'action': action};
        break;
      case 'ui_tree_dump':
        method = 'getFlatTree';
        callArgs = <String, dynamic>{};
        break;
      case 'ui_click_text':
        method = 'clickByText';
        callArgs = <String, dynamic>{
          'text': (args['text'] ?? '').toString(),
          'partial': args['partial'] == true,
        };
        break;
      case 'ui_scroll':
        method = 'performScroll';
        callArgs = <String, dynamic>{
          'direction': (args['direction'] ?? 'down').toString(),
        };
        break;
      case 'screenshot':
        method = 'captureScreen';
        callArgs = <String, dynamic>{};
        break;
      // v1.4.34 审计 B12（第四十六批）：圈选识屏——工具 1/2 悬浮圈选。
      case 'screen_pick':
        method = 'pick';
        callArgs = <String, dynamic>{
          'timeoutMs': (args['timeout_ms'] is num)
              ? (args['timeout_ms'] as num).toDouble()
              : 60000.0,
        };
        break;
      // v1.4.34 审计 B12（第四十六批）：圈选识屏——工具 2/2 区域截图
      // （x/y/w/h 由 screen_pick 拿到或 AI 直接给出）。
      case 'screen_ocr':
        method = 'captureRegion';
        callArgs = <String, dynamic>{
          'x': _num(args, 'x'),
          'y': _num(args, 'y'),
          'w': (args['w'] is num) ? _num(args, 'w') : 0.0,
          'h': (args['h'] is num) ? _num(args, 'h') : 0.0,
        };
        break;
      case 'overlay_show':
        method = 'show';
        callArgs = <String, dynamic>{
          'text': (args['text'] ?? '').toString(),
          'x': _num(args, 'x'),
          'y': _num(args, 'y'),
          'w': (args['w'] is num) ? _num(args, 'w') : 400.0,
          'h': (args['h'] is num) ? _num(args, 'h') : 120.0,
        };
        break;
      case 'overlay_hide':
        method = 'dismiss';
        callArgs = <String, dynamic>{};
        break;
      case 'overlay_update':
        method = 'update';
        callArgs = <String, dynamic>{
          'text': (args['text'] ?? '').toString(),
        };
        break;
      case 'js_eval':
        // 一次性 create→eval→destroy，避免残留 runtime 指针。
        // v3 审计报告不完整#3（第七十批）：sandbox 参数透传——
        // 'pure'（默认）不注入任何全局，行为与旧版逐字一致（零回归）；
        // 'tools' 注入 fetch + Tools.Files（Kotlin 侧执行，回放协议见
        // QuickJsRuntime.kt）。未传 / 非法值一律归一化为 pure。
        final sbx = args['sandbox']?.toString() ?? '';
        method = 'evalOneShot';
        callArgs = <String, dynamic>{
          'source': (args['code'] ?? args['source'] ?? '').toString(),
          if (sbx == 'tools') 'sandbox': 'tools',
        };
        break;
      // ── v1.4.34 审计 B2/B3/B4/I2/I3（第十九批）：Android 信息工具族 ──
      case 'read_notifications':
        method = 'readNotifications';
        callArgs = <String, dynamic>{
          'limit': (args['limit'] is num) ? (args['limit'] as num).toInt() : 20,
        };
        break;
      case 'app_usage':
        method = 'queryAppUsage';
        callArgs = <String, dynamic>{
          'hours': (args['hours'] is num) ? (args['hours'] as num).toInt() : 24,
        };
        break;
      case 'calendar_query':
        method = 'queryCalendar';
        callArgs = <String, dynamic>{
          'days': (args['days'] is num) ? (args['days'] as num).toInt() : 7,
        };
        break;
      case 'calendar_create':
        method = 'createCalendarEvent';
        callArgs = <String, dynamic>{
          'title': (args['title'] ?? '').toString(),
          'description': (args['description'] ?? '').toString(),
          'begin_ms': (args['begin_ms'] is num)
              ? (args['begin_ms'] as num).toInt()
              : 0,
          'end_ms': (args['end_ms'] is num) ? (args['end_ms'] as num).toInt() : null,
          'all_day': args['all_day'] == true,
        };
        break;
      case 'exact_alarm':
        method = 'scheduleExactAlarm';
        callArgs = <String, dynamic>{
          'trigger_at_ms': (args['trigger_at_ms'] is num)
              ? (args['trigger_at_ms'] as num).toInt()
              : 0,
          'label': (args['label'] ?? 'AGN 定时任务').toString(),
        };
        break;
      case 'secure_put':
        method = 'securePut';
        callArgs = <String, dynamic>{
          'key': (args['key'] ?? '').toString(),
          'value': (args['value'] ?? '').toString(),
        };
        break;
      case 'secure_get':
        method = 'secureGet';
        callArgs = <String, dynamic>{
          'key': (args['key'] ?? '').toString(),
        };
        break;
      // v1.4.34 审计 B5（第三十五批）：蓝牙 BLE 工具族 → agn/ble 通道。
      case 'ble_scan':
        method = 'scan';
        callArgs = <String, dynamic>{
          'name': (args['name'] ?? '').toString(),
          'address': (args['address'] ?? '').toString(),
          'duration_ms': (args['duration_ms'] is num)
              ? (args['duration_ms'] as num).toInt()
              : 8000,
        };
        break;
      case 'ble_status':
        method = 'status';
        callArgs = const <String, dynamic>{};
        break;
      case 'ble_connect':
        method = 'connect';
        callArgs = <String, dynamic>{
          'device_id': (args['device_id'] ?? '').toString(),
        };
        break;
      case 'ble_disconnect':
        method = 'disconnect';
        callArgs = <String, dynamic>{
          'device_id': (args['device_id'] ?? '').toString(),
        };
        break;
      case 'ble_discover':
        method = 'discover';
        callArgs = <String, dynamic>{
          'device_id': (args['device_id'] ?? '').toString(),
        };
        break;
      case 'ble_read':
        method = 'read';
        callArgs = <String, dynamic>{
          'device_id': (args['device_id'] ?? '').toString(),
          'service_uuid': (args['service_uuid'] ?? '').toString(),
          'characteristic_uuid': (args['characteristic_uuid'] ?? '').toString(),
        };
        break;
      case 'ble_write':
        method = 'write';
        callArgs = <String, dynamic>{
          'device_id': (args['device_id'] ?? '').toString(),
          'service_uuid': (args['service_uuid'] ?? '').toString(),
          'characteristic_uuid': (args['characteristic_uuid'] ?? '').toString(),
          'value_hex': (args['value_hex'] ?? '').toString(),
        };
        break;
      case 'ble_subscribe':
        method = 'subscribe';
        callArgs = <String, dynamic>{
          'device_id': (args['device_id'] ?? '').toString(),
          'service_uuid': (args['service_uuid'] ?? '').toString(),
          'characteristic_uuid': (args['characteristic_uuid'] ?? '').toString(),
        };
        break;
      case 'ble_unsubscribe':
        method = 'unsubscribe';
        callArgs = <String, dynamic>{
          'device_id': (args['device_id'] ?? '').toString(),
          'service_uuid': (args['service_uuid'] ?? '').toString(),
          'characteristic_uuid': (args['characteristic_uuid'] ?? '').toString(),
        };
        break;
      case 'ble_notifications':
        method = 'notifications';
        callArgs = <String, dynamic>{
          'device_id': (args['device_id'] ?? '').toString(),
        };
        break;
      // v4 需求清单 12-A（第九十二批）：语音 ASR/TTS → agn/voice 通道。
      // speech_transcribe：一次性识别（asrOnce：启动 → 阻塞等 final →
      // 同步返回 {ok, text}，单次调用语义贴合 Agent 工具调用）。
      case 'speech_transcribe':
        method = 'asrOnce';
        callArgs = <String, dynamic>{
          'lang': (args['lang'] ?? 'zh-CN').toString(),
          'timeout_ms': (args['timeout_ms'] is num)
              ? (args['timeout_ms'] as num).toInt()
              : 15000,
        };
        break;
      case 'speech_speak':
        // v5 审计 P1-3b：text=='stop' 短路映射 ttsStop——此前 'stop' 被
        // 当作要朗读的文本读出（schema 描述与路由行为不一致的文档谎言）。
        if ((args['text'] ?? '').toString().trim().toLowerCase() == 'stop') {
          method = 'ttsStop';
          callArgs = <String, dynamic>{};
          break;
        }
        method = 'ttsSpeak';
        callArgs = <String, dynamic>{
          'text': (args['text'] ?? '').toString(),
          'lang': (args['lang'] ?? 'zh-CN').toString(),
          'rate': (args['rate'] is num) ? (args['rate'] as num).toDouble() : 1.0,
          'pitch': (args['pitch'] is num)
              ? (args['pitch'] as num).toDouble()
              : 1.0,
        };
        break;
      default:
        return <String, dynamic>{
          'output': '未实现的设备工具 $tool',
          'success': false,
          'via': route.name,
        };
    }

    final r = await _callWithGuard(channel, method, callArgs);
    final ok = r['ok'] == true;
    return <String, dynamic>{
      'output': ok ? jsonEncode(r) : (r['error'] ?? 'channel_not_ready').toString(),
      'success': ok,
      'via': route.name,
      if (r.containsKey('su_fallback')) 'su_fallback': r['su_fallback'],
    };
  }
}

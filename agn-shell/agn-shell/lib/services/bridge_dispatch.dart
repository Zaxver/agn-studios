// v1.4.33 · P0-2 / P0-3 / P0-5：WS bridge 的统一分发层。
//
// 断点：main_screen._handleBridge() 此前除 tool_confirm 外一律走
// SystemChannel.bridge(tool,args) → agn/system.bridgeTool → su input，
// 导致 v1.4.32 已挂载的 5 个原生 MethodChannel 与 WebView 浏览器页
// 在 Agent 工具链里完全够不到。
//
// 本文件三条路由：
//   device  → DeviceToolExecutor（a11y/截屏/悬浮窗/QuickJS 优先）；
//             tap/swipe/press_key 失败时回落既有 su，保证「别修坏」；
//             新增工具失败如实上报，绝不伪造。
//   browser → 当前活跃的 WebView 页面（未激活如实失败）。
//   system  → 逐字沿用 SystemChannel.bridge（既有全部工具零回归）。
//
// 所有通道均可注入，因而能离线完整单测，不依赖真机/插件。
library;

import 'browser_bridge.dart' show browserBridgeRegistry;
import 'device_tool_router.dart'
    show
        ChannelCall,
        DeviceChannel,
        DeviceToolExecutor,
        kDeviceToolSuFallback,
        routeDeviceTool;
import 'system_channel.dart' show SystemChannel;

enum BridgeRoute { device, browser, system }

/// 纯函数：WS 下发的工具名 → 分发路由。未知工具一律 system，
/// 保证所有既有工具（device_info / clipboard / termux / ...）逐字不变。
BridgeRoute routeBridge(String tool) {
  if (tool.startsWith('browser_')) return BridgeRoute.browser;
  if (routeDeviceTool(tool) != DeviceChannel.system) return BridgeRoute.device;
  return BridgeRoute.system;
}

typedef SystemCall = Future<Map<String, dynamic>> Function(
    String tool, Map<String, dynamic> args);
typedef BrowserCall = Future<Map<String, dynamic>> Function(
    String tool, Map<String, dynamic> args);

class BridgeDispatcher {
  BridgeDispatcher({
    ChannelCall? deviceCall,
    SystemCall? systemCall,
    BrowserCall? browserCall,
  })  : _deviceCall = deviceCall,
        _systemCall = systemCall ?? SystemChannel.bridge,
        _browserCall = browserCall ?? browserBridgeRegistry.call;

  final ChannelCall? _deviceCall;
  final SystemCall _systemCall;
  final BrowserCall _browserCall;

  /// 执行并归一化为 WS bridge_result 约定的 {output, success, via}。
  Future<Map<String, dynamic>> execute(
      String tool, Map<String, dynamic> args) async {
    switch (routeBridge(tool)) {
      case BridgeRoute.system:
        return _systemCall(tool, args);
      case BridgeRoute.browser:
        return _browserCall(tool, args);
      case BridgeRoute.device:
        late Map<String, dynamic> r;
        try {
          r = await DeviceToolExecutor(call: _deviceCall).execute(tool, args);
        } catch (e) {
          // 注入通道/插件异常时如实降级，不让一条 bridge 消息卡死 WS 回传。
          r = <String, dynamic>{
            'output': '设备通道执行异常：$e',
            'success': false,
            'via': routeDeviceTool(tool).name,
          };
        }
        if (r['success'] == true) return r;
        // 仅既有 a11y 工具在通道未就绪/插件缺失时回落 su；
        // 新增工具（ui_*/screenshot/overlay_*/js_eval）失败如实上报。
        if (r['su_fallback'] == true ||
            kDeviceToolSuFallback.contains(tool)) {
          final su = await _systemCall(tool, args);
          return <String, dynamic>{
            'output': su['output'],
            'success': su['success'],
            'via': '${r['via']}->su',
          };
        }
        return r;
    }
  }
}

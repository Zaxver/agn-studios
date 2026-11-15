// v1.4.33 · P0-5：浏览器 Agent 页面 ←→ WS 桥接的进程内注册表。
//
// 断点（Latest-check.md §3.5）：BrowserAgentScreen 已有真 WebView，但页面
// 动作不经过 /api/browser/*，Agent 工具链里也没有 browser_* 工具。后端把
// browser_* 经 WS bridge 下发到 main_screen 后，需要找到「当前活跃的
// WebView 页面」才能真执行——本文件就是这个可注册/可注销的单一入口。
//
// 如实边界：没有活跃页面时 call() 返回 success:false，绝不伪造已渲染/已点击。
library;

typedef BrowserAction = Future<Map<String, dynamic>> Function(
    String tool, Map<String, dynamic> args);

class BrowserBridgeRegistry {
  BrowserAction? _active;

  bool get isActive => _active != null;

  void register(BrowserAction action) => _active = action;

  void unregister() => _active = null;

  Future<Map<String, dynamic>> call(
      String tool, Map<String, dynamic> args) async {
    final action = _active;
    if (action == null) {
      return <String, dynamic>{
        'output': '浏览器 Agent 页面未激活：请先在「设置 → 浏览器 Agent」'
            '打开页面并保持其处于前台，再让模型调用 browser_* 工具。',
        'success': false,
        'via': 'browser',
      };
    }
    try {
      final r = await action(tool, args);
      return <String, dynamic>{
        'output': r['output'],
        'success': r['success'] == true,
        'via': 'browser',
      };
    } catch (e) {
      return <String, dynamic>{
        'output': '浏览器动作执行异常：$e',
        'success': false,
        'via': 'browser',
      };
    }
  }
}

/// 全局单例：BrowserAgentScreen 注册，main_screen 的 BridgeDispatcher 调用。
final BrowserBridgeRegistry browserBridgeRegistry = BrowserBridgeRegistry();

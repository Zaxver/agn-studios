// v3 审计报告 7.7（第七十五批）：A11yKeeper 无障碍自愈——常驻看守器。
//
// 职责（对标 dsh-go A11yKeeper）：
//  - 每 2 秒 tick 检查无障碍服务连接态（agn/a11y isConnected）；
//  - 断连且用户开启「保持通道」（config.extras.a11y_keep == true）时，
//    经 a11y_keep 桥接工具 heal 动作自动重绑
//    （Kotlin 侧 remove 1 秒后 add，走 Shizuku/su 特权通道）；
//  - App 启动时检查一次（start() 即查）；
//  - 自愈失败（无特权通道）如实停止重试（不无限循环刷 settings put）。
//
// 可注入性：check / heal 两个函数由构造注入（测试桩即可完整验证
// 状态机：断连→自愈→再断连→退避→停止），不依赖真机通道。
library;
import 'dart:async';
import 'package:flutter/services.dart';

/// A11yKeeper 常驻看守器：2 秒 tick + 断连自愈。
class A11yKeeper {
  A11yKeeper({
    required this.check,
    required this.heal,
    this.interval = const Duration(seconds: 2),
    this.maxConsecutiveFailures = 3,
  });

  /// 检测无障碍服务是否已连接（真机：agn/a11y isConnected；
  /// 返回 false = 断连，需要自愈）。
  final Future<bool> Function() check;

  /// 执行一次自愈（真机：a11y_keep {action: heal} 桥接；
  /// 返回 true = 自愈命令已写出）。
  final Future<bool> Function() heal;

  /// tick 间隔（v3 要求 2 秒；测试可注入 Duration.zero）。
  final Duration interval;

  /// 连续自愈失败上限：达到后停止自动重试（用户需手动接通道），
  /// 只保留检测——下一 tick 再断连时重新计数，避免永久自闭锁。
  final int maxConsecutiveFailures;

  Timer? _timer;
  bool _healing = false;
  int _consecutiveFailures = 0;
  bool _started = false;

  /// 自愈是否启用（config.extras.a11y_keep == true 时才动真格）。
  bool enabled = false;

  /// 已启动（start 后），dispose 前保持 true。
  bool get started => _started;

  /// 累计自愈成功次数（诊断用/测试断言用）。
  int healCount = 0;

  /// 累计自愈失败次数（连续失败达上限后停止动真格）。
  int get consecutiveFailures => _consecutiveFailures;

  /// 启动看守器：立即检查一次 + 周期 tick。
  void start() {
    if (_started) return;
    _started = true;
    _tick(); // App 启动时检查一次（v3 要求）
    _timer = Timer.periodic(interval, (_) => _tick());
  }

  /// 停止看守器（App 退出/页面销毁）。
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _started = false;
  }

  Future<void> _tick() async {
    if (_healing) return; // 自愈中（含 1 秒重绑等待），跳过本 tick
    bool connected;
    try {
      connected = await check();
    } catch (_) {
      return; // 检测通道异常：本 tick 放弃，如实等下一个周期
    }
    if (connected) {
      _consecutiveFailures = 0; // 恢复即清零（不自闭锁）
    } else if (enabled) {
      // 断连且用户开启「保持通道」→ 自动自愈。
      // 连续失败达上限：停止动真格（保护：无特权通道时不无限刷 settings put）。
      if (_consecutiveFailures >= maxConsecutiveFailures) return;
      _healing = true;
      try {
        final ok = await heal();
        if (ok) {
          healCount++;
        } else {
          _consecutiveFailures++;
        }
      } catch (_) {
        _consecutiveFailures++;
      } finally {
        _healing = false;
      }
    }
  }
}

/// 全局实例（main_screen 启动；extras_screen 开关读写 config.extras.a11y_keep
/// 后同步 keeper.enabled）。真机接线：check = agn/a11y isConnected；
/// heal = a11y_keep {action: heal} 桥接（Kotlin remove 1s 后 add 重绑）。
final A11yKeeper globalA11yKeeper = A11yKeeper(
  check: () async {
    // agn/a11y 通道直查 isConnected（MissingPlugin 时如实 false）。
    try {
      final r = await const MethodChannel('agn/a11y')
          .invokeMethod<dynamic>('isConnected');
      if (r is Map) return r['ok'] == true;
      if (r is bool) return r;
      return false;
    } catch (_) {
      return false;
    }
  },
  heal: () async {
    // a11y_keep 桥接（agn/system.bridgeTool → Kotlin runBridgeTool）。
    try {
      final r = await const MethodChannel('agn/system')
          .invokeMethod<dynamic>('bridgeTool', {
        'tool': 'a11y_keep',
        'args': <String, dynamic>{'action': 'heal'},
      });
      if (r is Map) return r['success'] == true;
      return false;
    } catch (_) {
      return false;
    }
  },
);

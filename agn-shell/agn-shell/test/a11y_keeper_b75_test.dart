// v3 审计报告 7.7/7.8（第七十五批）：A11yKeeper 无障碍自愈回归测试。
//
// 纯函数直测（避开 fake-async × channel 坑）：注入 check/heal 桩，
// 验证状态机核心语义——断连→自愈→成功计数、连续失败上限停止、
// 恢复即清零。通道缺失（桌面/测试环境）时如实 false。
@Timeout(Duration(seconds: 240))
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/a11y_keeper.dart';

void main() {
  test('F1 断连且启用 → heal 被调且成功计数', () async {
    var calls = 0;
    var healCalls = 0;
    final k = A11yKeeper(
      check: () async => ++calls <= 3,
      // 第一次 check true（连接中），后三次 false（断连）→ 触发 heal。
      heal: () async {
        healCalls++;
        return true;
      },
      interval: const Duration(milliseconds: 5),
    );
    k.enabled = true;
    k.start();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    k.dispose();
    expect(healCalls, greaterThanOrEqualTo(1), reason: '断连时 heal 至少执行一次');
    expect(k.healCount, healCalls, reason: '成功 heal 全部计数');
  });

  test('F2 连续失败达上限 → 停止自动重试（不无限刷 settings）', () async {
    var checks = 0;
    var healCalls = 0;
    final k = A11yKeeper(
      check: () async {
        checks++;
        return false; // 永远断连
      },
      heal: () async {
        healCalls++;
        return false; // 永远失败（无特权通道）
      },
      interval: const Duration(milliseconds: 5),
      maxConsecutiveFailures: 3,
    );
    k.enabled = true;
    k.start();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    k.dispose();
    expect(healCalls, 3, reason: '达到连续失败上限后不再动真格（恰好 3 次）');
    expect(k.consecutiveFailures, 3);
    expect(checks, greaterThan(3), reason: '检测继续（不永久自闭锁）');
  });

  test('F3 恢复即清零：断连自愈失败后重连，再次断连重新计数', () async {
    var checks = 0;
    var healCalls = 0;
    final k = A11yKeeper(
      check: () async {
        checks++;
        // 前 4 次断连，4-7 次连接，之后断连。
        return checks > 4 && checks <= 7;
      },
      heal: () async {
        healCalls++;
        return false;
      },
      interval: const Duration(milliseconds: 5),
      maxConsecutiveFailures: 2,
    );
    k.enabled = true;
    k.start();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    k.dispose();
    expect(healCalls, greaterThan(2), reason: '恢复清零后二次断连轮次重新触发 heal');
    expect(k.healCount, 0, reason: '全部 heal 失败不计成功');
  });

  test('F4 disabled（「保持通道」关）时断连不自愈', () async {
    var healCalls = 0;
    final k = A11yKeeper(
      check: () async => false,
      heal: () async {
        healCalls++;
        return true;
      },
      interval: const Duration(milliseconds: 5),
    );
    k.enabled = false; // 开关关闭
    k.start();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    k.dispose();
    expect(healCalls, 0, reason: '关闭时绝不自愈（尊重用户开关）');
  });

  test('F5 check 抛异常 → 本 tick 放弃，不计数不崩溃', () async {
    var healCalls = 0;
    final k = A11yKeeper(
      check: () async => throw Exception('channel gone'),
      heal: () async {
        healCalls++;
        return true;
      },
      interval: const Duration(milliseconds: 5),
    );
    k.enabled = true;
    k.start();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    k.dispose();
    expect(healCalls, 0, reason: '检测异常时如实等待下一周期，不盲目 heal');
    expect(k.consecutiveFailures, 0);
  });

  test('F6 globalA11yKeeper 真机接线存在且字段齐备', () async {
    // 缺插件环境：MissingPluginException → 如实 false（不冒充）。
    expect(globalA11yKeeper.enabled, isFalse);
    expect(globalA11yKeeper.started, isFalse);
    expect(globalA11yKeeper.healCount, 0);
    // globalA11yKeeper.start() 不启动（避免测试环境周期 timer 挂起）。
  });
}
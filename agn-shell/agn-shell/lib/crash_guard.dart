/// v1.4.34 审计 I5（第四十二批）：Flutter/Dart 层崩溃防护。
///
/// 三层防线：
/// 1. `FlutterError.onError`：框架（Widget 构建/布局/绘制）异常；
/// 2. `ErrorWidget.builder`：build 抛错时降级为错误占位 Widget（替换默认
///    灰屏），App 其余部分继续可用——「带伤运行」而非整页灰掉；
/// 3. `PlatformDispatcher.instance.onError`：async/await 未处理异常
///    （官方推荐的 runZonedGuarded 替代，覆盖任意 zone 的异步回调）。
/// 捕获到的异常经 `agn/crash` MethodChannel 上报 Kotlin 落盘
/// （filesDir/crash/，与 JVM 崩溃同目录），滚动保留最近 10 个。
/// 通道不可用（远端模式/桌面测试）时静默降级，绝不因上报失败二次崩溃。
library;

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'services/crash_channel.dart';

/// 安装崩溃防护（main 中 runApp 之前调用一次；幂等）。
void installCrashGuard() {
  FlutterError.onError = (FlutterErrorDetails details) {
    reportCrash(details.exception, details.stack, zone: 'framework');
    // 框架自身仍需把错误送到 debugPrint/控制台（release 下为 no-op）
    FlutterError.presentError(details);
  };
  ErrorWidget.builder = (FlutterErrorDetails details) {
    reportCrash(details.exception, details.stack, zone: 'widget');
    return CrashFallback(details: details);
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    reportCrash(error, stack, zone: 'platform');
    return true; // 已处理，抑制系统级崩溃上报
  };
}

/// 上报一次崩溃（fire-and-forget；上报失败静默）。
void reportCrash(Object error, StackTrace? stack, {String zone = 'async'}) {
  final err = error.toString();
  final st = stack?.toString() ?? '';
  CrashChannel.report(error: err, stack: '$zone\n$st').then((_) {},
      onError: (_) {/* 上报失败静默 */});
}

/// Widget build 失败时的降级占位（替换默认灰屏）：App 其余部分继续可用。
class CrashFallback extends StatelessWidget {
  const CrashFallback({super.key, required this.details});
  final FlutterErrorDetails details;
  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF111318),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.bug_report_outlined,
                  size: 48, color: Color(0xFFF59E0B)),
              const SizedBox(height: 12),
              const Text('页面渲染出现异常，已拦截',
                  style: TextStyle(color: Colors.white, fontSize: 15)),
              const SizedBox(height: 6),
              Text(
                kReleaseMode ? details.exception.toString() : details.summary.toString(),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                // 提示重启 App（子树已损坏，盲目重建可能再次抛错；实际由
                // 平台层热重启/冷启动接管恢复）
                onPressed: () {},
                child: const Text('页面已降级，其余功能不受影响'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
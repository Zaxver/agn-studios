// v5 P1-10 / P2-25：goal 五态卡片 + done 通知 outcome 三态（前端侧）。
//
// 纯 test() 静态断言（与 107 批 notif_test 同范式，不 pumpWidget）：
//   G1) doneOutcomeTitleSuffix 三态文案分流 + 未知值回退 done；
//   G2) buildNotifyPayload titleOverride：done + max_tokens/interrupted
//       标注文案；不传 titleOverride 零变化（既有调用点零回归）；
//   G3) main_screen 源码级静态断言：goal 卡片五态分支（paused/blocked
//       图标、暂停/恢复按钮）+ _transitionGoalFromUi + agn_api.transitionGoal
//       PATCH 请求体 {status}；
//   G4) NotifyBridge.kt 大括号配对自查（Kotlin 无编译验证，本批硬要求）；
//   G5) ic_agn_notify.xml 存在且为合法 vector drawable；
//   G6) NotifyBridge.kt P1-7/P2-24 改造点静态断言（IMPORTANCE_HIGH、
//       setOnlyAlertOnce、VISIBILITY_PRIVATE、publicVersion、ic_agn_notify）。
// Kotlin 侧真机行为（通知渠道升级、图标渲染）归 K4 验证项。
library;

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/notify_service.dart';

String _findSourceRoot() {
  var d = Directory.current;
  while (true) {
    if (File('${d.path}/pubspec.yaml').existsSync() &&
        Directory('${d.path}/android/app/src/main/kotlin').existsSync()) {
      return d.path;
    }
    final p = d.parent;
    if (p.path == d.path) return d.path;
    d = p;
  }
}

void main() {
  final root = _findSourceRoot();

  group('G. goal 五态 / done outcome 三态（纯函数）', () {
    test('G1 doneOutcomeTitleSuffix 三态 + 未知回退', () {
      expect(AgentNotify.doneOutcomeTitleSuffix('done'), '回复完成');
      expect(AgentNotify.doneOutcomeTitleSuffix('max_tokens'),
          '回复完成（长度上限截断）');
      expect(AgentNotify.doneOutcomeTitleSuffix('interrupted'),
          '回复完成（连接中断，内容可能不完整）');
      expect(AgentNotify.doneOutcomeTitleSuffix('weird'), '回复完成');
    });
    test('G2a titleOverride 非空 → 标注文案（前缀会话名保留）', () {
      final p = buildNotifyPayload(
        kind: NotifyKind.done,
        convTitle: '审计会话',
        convId: 'c-1',
        detail: '第 1 段',
        titleOverride: AgentNotify.doneOutcomeTitleSuffix('max_tokens'),
      );
      expect(p.title, contains('审计会话'));
      expect(p.title, contains('长度上限截断'));
    });
    test('G2b 不传 titleOverride → 既有文案零变化', () {
      final p = buildNotifyPayload(
        kind: NotifyKind.done,
        convTitle: '审计会话',
        convId: 'c-1',
        detail: '第 1 段',
      );
      expect(p.title, contains('回复完成'));
      expect(p.title, isNot(contains('截断')));
    });
  });

  group('G3. main_screen goal 五态卡片（源码级静态断言）', () {
    final src = File('$root/lib/screens/main_screen.dart').readAsStringSync();
    test('G3a _activeGoal 五态放行（paused/blocked 新增）', () {
      expect(src, contains("status != 'paused'"));
      expect(src, contains("status != 'blocked'"));
    });
    test('G3b 暂停/恢复按钮接线 _transitionGoalFromUi', () {
      expect(src, contains("_transitionGoalFromUi('paused')"));
      expect(src, contains("_transitionGoalFromUi('active')"));
      expect(src, contains('Icons.pause_circle_outlined'));
      expect(src, contains('Icons.play_arrow_outlined'));
    });
    test('G3c agn_api.transitionGoal PATCH {status}', () {
      final api = File('$root/lib/services/agn_api.dart').readAsStringSync();
      expect(api, contains('Future<Map<String, dynamic>> transitionGoal'));
      expect(api, contains("{'status': status}"));
    });
  });

  group('K. Kotlin 静态自查（无编译验证）', () {
    final kt = File(
            '$root/android/app/src/main/kotlin/com/zaxver/agn_app/NotifyBridge.kt')
        .readAsStringSync();
    test('G4 大括号 / 圆括号配对', () {
      final open = '('.allMatches(kt).length;
      final close = ')'.allMatches(kt).length;
      final ob = '{'.allMatches(kt).length;
      final cb = '}'.allMatches(kt).length;
      expect(open, close, reason: '圆括号不平衡');
      expect(ob, cb, reason: '大括号不平衡');
    });
    test('G5 ic_agn_notify.xml 存在且合法 vector', () {
      final f = File('$root/android/app/src/main/res/drawable/ic_agn_notify.xml');
      expect(f.existsSync(), isTrue, reason: 'ic_agn_notify.xml 缺失');
      final x = f.readAsStringSync();
      expect(x, contains('<vector'));
      expect(x, contains('fillType="evenOdd"'));
    });
    test('G6 P1-7/P2-24 改造点', () {
      // P1-7：confirm/question 渠道 IMPORTANCE_HIGH + 删除重建 + 三件套
      expect(kt, contains('IMPORTANCE_HIGH'));
      expect(kt, contains('deleteNotificationChannel'));
      expect(kt, contains('setOnlyAlertOnce(true)'));
      expect(kt, contains('VISIBILITY_PRIVATE'));
      expect(kt, contains('setPublicVersion'));
      // P2-24：专用图标替换 ic_dialog_info（注释提及不算 API 引用——
      // 断言 setSmallIcon 全部走 ic_agn_notify）
      expect(kt, contains('R.drawable.ic_agn_notify'));
      expect('setSmallIcon(android.R.drawable.ic_dialog_info)'.allMatches(kt).isEmpty,
          isTrue,
          reason: 'setSmallIcon 仍引用系统问号图标');
    });
  });
}
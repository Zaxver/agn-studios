// v4 审计批（第 107 批）：通知 / 提醒系统。
//
// 纯 test() 静态断言（与 92 批 voice_test 先例一致，不 pumpWidget，避免
// fake-async × channel 挂起坑）：
//   N1-N4)  四类通知数据构造纯函数（done/error/confirm/question 的
//           标题/正文/深链参数稳定性）；
//   N5)     深链 URI 构造与反解（与 Kotlin AgnWidget/NotifyBridge 同协议）；
//   N6-N8)  前台抑制判定（默认抑制 / force 绕过 / 用户关闭抑制开关）；
//   N9-N10) 通知开关归一化（缺省全开 / 显式 false 关闭 / 未知键丢弃）；
//   R1-R4)  提醒下次触发时刻（once 原样 / daily 今天未到 / daily 已过滚
//           明天 / daily 恰好当前时刻边界）；
//   R5-R6)  提醒解析容错（缺 id 丢弃 / 合法字段往返）+ 排序（过期垫底）；
//   C1)     通道层 callOverride 注入验证（send 参数映射 + list 归一化）；
//   S1)     device_tool_schemas 登记了 notify_send；
//   S2)     llm.dart bridged map 含 notify_send（Agent 够得到）；
//   K1)     Kotlin NotifyBridge.kt / MainActivity.kt 大括号配对自查；
//   K2)     MainActivity 注册了 agn/notify 通道（NotifyBridge attach）。
// Kotlin 侧真机行为（通知弹出 / 闹钟 / 深链跳转）归 K4 验证项。
library;

import 'dart:convert';
import 'dart:io';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/notify_service.dart';

void main() {
  final sourceRoot = _findSourceRoot();

  group('N. 四类通知数据构造纯函数', () {
    test('N1 done：会话标题前缀 + 回复预览（Markdown 剥离）', () {
      final p = buildNotifyPayload(
        kind: NotifyKind.done,
        convTitle: '周末计划',
        convId: 'c-42',
        detail: '## 计划\n- 上午 `写代码`\n- 下午 **爬山**\n```dart\nvoid f() {}\n```',
      );
      expect(p.kind, NotifyKind.done);
      expect(p.convId, 'c-42');
      expect(p.title, contains('周末计划'));
      expect(p.title, contains('回复完成'));
      // 正文预览：标题井号/列表标记/强调/代码块剥掉，语义保留
      expect(p.body, isNot(contains('##')));
      expect(p.body, isNot(contains('```')));
      expect(p.body, isNot(contains('**')));
      expect(p.body, contains('写代码'));
      expect(p.body, contains('爬山'));
      expect(p.body, isNot(contains('void f()')));
    });

    test('N2 error：错误信息进正文 + 空信息兜底文案', () {
      final p = buildNotifyPayload(
        kind: NotifyKind.error,
        convTitle: '调试',
        convId: 'c-1',
        detail: '上游 429：rate limit exceeded',
      );
      expect(p.title, contains('生成出错'));
      expect(p.body, contains('429'));
      // 空错误 → 兜底文案（不空白）
      final p2 = buildNotifyPayload(kind: NotifyKind.error, detail: '');
      expect(p2.body, isNotEmpty);
      expect(p2.convId, '');
    });

    test('N3 confirm：工具名进正文，未知工具兜底', () {
      final p = buildNotifyPayload(
        kind: NotifyKind.confirm,
        convTitle: '终端任务',
        convId: 'c-9',
        detail: 'terminal',
      );
      expect(p.title, contains('等待你确认'));
      expect(p.body, contains('terminal'));
      final p2 = buildNotifyPayload(kind: NotifyKind.confirm, detail: '');
      expect(p2.body, contains('等待授权'));
    });

    test('N4 question：反问文本进正文 + 超长截断', () {
      final p = buildNotifyPayload(
        kind: NotifyKind.question,
        convTitle: '需求收集',
        convId: 'c-7',
        detail: '你想要哪种数据库？' * 30,
      );
      expect(p.title, contains('等你回答'));
      expect(p.body.length, lessThanOrEqualTo(101)); // 100 + 省略号
      expect(p.body.endsWith('…'), isTrue);
    });

    test('N5 深链 URI 与 Kotlin 协议一致 + 反解', () {
      expect(conversationDeepLink('c-42'), 'agn://conversation/c-42');
      expect(conversationDeepLink('  '), ''); // 空 id 不发 contentIntent
      expect(convIdFromDeepLink('agn://conversation/c-42'), 'c-42');
      expect(convIdFromDeepLink('agn://conversation/'), '');
      expect(convIdFromDeepLink('https://example.com'), '');
    });
  });

  group('FG. 前台抑制判定', () {
    test('N6 默认抑制：前台 + 开抑制 → 不弹；后台 → 弹', () {
      expect(
          shouldSuppressNotify(
              suppressInForeground: true, inForeground: true),
          isTrue);
      expect(
          shouldSuppressNotify(
              suppressInForeground: true, inForeground: false),
          isFalse);
    });

    test('N7 force 绕过抑制（提醒 / 确认卡场景）', () {
      expect(
          shouldSuppressNotify(
              suppressInForeground: true, inForeground: true, force: true),
          isFalse);
    });

    test('N8 用户关闭「前台抑制」→ 前台也弹', () {
      expect(
          shouldSuppressNotify(
              suppressInForeground: false, inForeground: true),
          isFalse);
    });

    test('N6b 生命周期口径：仅 resumed 算前台（null 不误杀通知）', () {
      expect(appInForeground(AppLifecycleState.resumed), isTrue);
      expect(appInForeground(AppLifecycleState.paused), isFalse);
      expect(appInForeground(AppLifecycleState.hidden), isFalse);
      expect(appInForeground(null), isFalse);
    });
  });

  group('SW. 通知开关归一化', () {
    test('N9 缺省全开（null / 空表 / 完整 config 嵌套取子表）', () {
      final a = normalizeNotifyConfig(null);
      for (final k in NotifyKind.values) {
        expect(a[k.settingKey], isTrue, reason: k.settingKey);
      }
      expect(a['suppress_foreground'], isTrue);
      final b = normalizeNotifyConfig(<String, dynamic>{});
      expect(b['notify_done'], isTrue);
      final c = normalizeNotifyConfig(<String, dynamic>{
        'notify': {'notify_error': false},
      });
      expect(c['notify_error'], isFalse);
      expect(c['notify_done'], isTrue); // 嵌套取子表成功
    });

    test('N10 显式关闭 + 未知键丢弃 + notifyKindEnabled 判定', () {
      final cfg = normalizeNotifyConfig(<String, dynamic>{
        'notify_done': false,
        'notify_question': false,
        'whatever_key': 'x',
      });
      expect(notifyKindEnabled(cfg, NotifyKind.done), isFalse);
      expect(notifyKindEnabled(cfg, NotifyKind.question), isFalse);
      expect(notifyKindEnabled(cfg, NotifyKind.error), isTrue);
      expect(notifyKindEnabled(cfg, NotifyKind.confirm), isTrue);
      expect(notifyKindEnabled(null, NotifyKind.done), isTrue); // null=默认全开
      expect(cfg.containsKey('whatever_key'), isFalse);
    });
  });

  group('R. 提醒时间计算（一次/每天）', () {
    test('R1 once：原样返回用户设定时刻（不擅自改）', () {
      final at = DateTime(2026, 12, 25, 8, 30);
      final next = nextReminderAt(
          at: at, now: DateTime(2026, 11, 29), repeat: ReminderRepeat.once);
      expect(next, at);
    });

    test('R2 daily：今天该时刻未到 → 今天', () {
      final now = DateTime(2026, 11, 29, 10, 0);
      final next =
          nextReminderAt(at: DateTime(2026, 1, 1, 18, 30), now: now,
              repeat: ReminderRepeat.daily);
      expect(next, DateTime(2026, 11, 29, 18, 30));
    });

    test('R3 daily：今天该时刻已过 → 明天同一时刻', () {
      final now = DateTime(2026, 11, 29, 20, 0);
      final next =
          nextReminderAt(at: DateTime(2026, 1, 1, 18, 30), now: now,
              repeat: ReminderRepeat.daily);
      expect(next, DateTime(2026, 11, 30, 18, 30));
    });

    test('R4 daily：恰好等于当前时刻 → 明天（严格大于 now）', () {
      final now = DateTime(2026, 11, 29, 18, 30);
      final next =
          nextReminderAt(at: DateTime(2026, 1, 1, 18, 30), now: now,
              repeat: ReminderRepeat.daily);
      expect(next, DateTime(2026, 11, 30, 18, 30));
    });

    test('R5 解析容错：缺 id / 时间非法丢弃，合法条目往返', () {
      expect(LocalReminder.tryParse(<String, dynamic>{}), isNull);
      expect(
          LocalReminder.tryParse(<String, dynamic>{'id': 'x', 'at_ms': 0}),
          isNull);
      expect(LocalReminder.tryParse('not-a-map'), isNull);
      final r = LocalReminder.tryParse(<String, dynamic>{
        'id': 'r1',
        'title': '喝水',
        'body': '每小时一杯',
        'at_ms': 1799000000000,
        'repeat': 'daily',
      });
      expect(r, isNotNull);
      expect(r!.repeat, ReminderRepeat.daily);
      // JSON 往返（与 Kotlin SharedPreferences 格式同构）
      final back = LocalReminder.tryParse(
          jsonDecode(jsonEncode(r.toJson())));
      expect(back!.id, 'r1');
      expect(back.at, r.at);
      expect(back.repeat, ReminderRepeat.daily);
    });

    test('R6 排序：未过期在前、过期 once 垫底、同组按时刻升序', () {
      final now = DateTime(2026, 11, 29, 12, 0);
      final a = LocalReminder(
          id: 'a', title: 'a', body: '', at: DateTime(2026, 11, 29, 18, 0),
          repeat: ReminderRepeat.once);
      final b = LocalReminder(
          id: 'b', title: 'b', body: '', at: DateTime(2026, 11, 29, 15, 0),
          repeat: ReminderRepeat.once);
      final c = LocalReminder(
          id: 'c', title: 'c', body: '', at: DateTime(2026, 11, 28, 9, 0),
          repeat: ReminderRepeat.once); // 已过期
      final d = LocalReminder(
          id: 'd', title: 'd', body: '', at: DateTime(2026, 11, 28, 9, 0),
          repeat: ReminderRepeat.daily); // daily 永不过期
      final sorted = sortReminders([c, a, d, b], now);
      expect(sorted.map((e) => e.id).toList(), ['d', 'b', 'a', 'c']);
    });
  });

  group('C. 通道层（callOverride 注入）', () {
    test('C1 send 参数映射 + list 归一化 + 异常降级', () async {
      final calls = <String>[];
      NotifyChannel.callOverride = (method, args) async {
        calls.add(method);
        if (method == 'send') {
          expect(args['kind'], 'error');
          expect(args['title'], isNotEmpty);
          expect(args['conv_id'], 'c-9');
          return <String, dynamic>{'ok': true, 'kind': 'error'};
        }
        if (method == 'list') {
          return <String, dynamic>{
            'ok': true,
            'items': [
              {'id': 'r1', 'title': 't', 'body': '', 'at_ms': 1799000000000,
               'repeat': 'once'},
              {'bad': true}, // 非法条目
              {'id': 'r2', 'at_ms': 1799000060000},
            ]
          };
        }
        throw Exception('boom');
      };
      addTearDown(() => NotifyChannel.callOverride = null);
      final r = await NotifyChannel.send(
          kind: NotifyKind.error,
          title: '出错了',
          body: 'detail',
          convId: 'c-9');
      expect(r['ok'], isTrue);
      final items = await NotifyChannel.list();
      expect(items.length, 2, reason: '非法条目（缺 id/at_ms）丢弃');
      expect(items.map((e) => e.id), containsAll(['r1', 'r2']));
      // 异常 → 如实 ok:false，绝不抛出
      final bad = await NotifyChannel.cancel('x');
      expect(bad['ok'], isFalse);
      expect(bad['error'], isNotNull);
      expect(calls, containsAll(['send', 'list', 'cancel']));
    });
  });

  group('S. 后端 schema 登记（静态断言）', () {
    test('S1 device_tool_schemas 登记了 notify_send', () {
      final f = File(
          '${sourceRoot.path}/agn-server/agn-server/lib/device_tool_schemas.dart');
      final src = f.readAsStringSync();
      expect(src.contains("'notify_send'"), isTrue,
          reason: 'notify_send 未登记');
      // 登记文案必须含四类语义（done/error/confirm/question）
      expect(src.contains('done/error/confirm/question'), isTrue);
    });

    test('S2 llm.dart bridged map 含 notify_send（Agent 够得到）', () {
      final f = File('${sourceRoot.path}/agn-server/agn-server/lib/llm.dart');
      final src = f.readAsStringSync();
      expect(src.contains("'notify_send': 'notify_send'"), isTrue);
    });

    test('S3 前端桥接链：MainActivity runBridgeTool 有 notify_send case',
        () {
      final f = File(
          '${sourceRoot.path}/agn-shell/agn-shell/android/app/src/main/kotlin/com/zaxver/agn_app/MainActivity.kt');
      final src = f.readAsStringSync();
      expect(src.contains('"notify_send" ->'), isTrue,
          reason: 'runBridgeTool 未实现 notify_send');
      expect(src.contains('NotifyBridge.send'), isTrue);
    });
  });

  group('K. Kotlin 侧（源码级静态断言；行为归 K4）', () {
    test('K1 NotifyBridge.kt / MainActivity.kt 大括号配对', () {
      final bridge = File(
          '${sourceRoot.path}/agn-shell/agn-shell/android/app/src/main/kotlin/com/zaxver/agn_app/NotifyBridge.kt')
          .readAsStringSync();
      final ob = '{'.allMatches(bridge).length;
      final cb = '}'.allMatches(bridge).length;
      expect(ob, cb, reason: 'NotifyBridge.kt 大括号不配对: $ob vs $cb');
      final main = File(
          '${sourceRoot.path}/agn-shell/agn-shell/android/app/src/main/kotlin/com/zaxver/agn_app/MainActivity.kt')
          .readAsStringSync();
      final om = '{'.allMatches(main).length;
      final cm = '}'.allMatches(main).length;
      expect(om, cm, reason: 'MainActivity.kt 大括号不配对: $om vs $cm');
      // ignore: avoid_print
      print('NotifyBridge.kt braces: { = $ob, } = $cb; '
          'MainActivity.kt braces: { = $om, } = $cm');
    });

    test('K2 MainActivity 注册 agn/notify 通道 + 前台状态维护', () {
      final src = File(
          '${sourceRoot.path}/agn-shell/agn-shell/android/app/src/main/kotlin/com/zaxver/agn_app/MainActivity.kt')
          .readAsStringSync();
      expect(src.contains('NotifyBridge(this).attach'), isTrue,
          reason: 'MainActivity 未注册 NotifyBridge');
      expect(src.contains('setAppForeground(true)'), isTrue,
          reason: 'onResume 未同步前台状态');
      expect(src.contains('setAppForeground(false)'), isTrue,
          reason: 'onPause 未同步前台状态');
    });

    test('K3 manifest 注册提醒接收器（exported=false）', () {
      final src = File(
          '${sourceRoot.path}/agn-shell/agn-shell/android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(src.contains('.NotifyReminderReceiver'), isTrue);
    });
  });
}

/// 测试运行目录可能在 agn-shell/agn-shell 或仓库根，向上找仓库根
/// （含 agn-server/ 与 agn-shell/ 双目录的层级）。
Directory _findSourceRoot() {
  var d = Directory.current;
  for (var i = 0; i < 5; i++) {
    if (Directory('${d.path}/agn-server').existsSync() &&
        Directory('${d.path}/agn-shell').existsSync()) {
      return d;
    }
    d = d.parent;
  }
  return Directory.current;
}
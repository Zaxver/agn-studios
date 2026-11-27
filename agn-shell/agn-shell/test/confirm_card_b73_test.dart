// v3 审计报告 §7.5（第七十三批）：前端授权卡纯函数测试。
//
// 覆盖（纯函数直测，无 Widget 挂载——按本批约束避免 fake-async 挂死）：
//   C1) parseConfirmChoice：allow / allow_always / deny 三值合法；
//       非法值（yes / 空 / null / 大小写不同）→ null；
//   C2) confirmChoiceName 往返：enum ↔ REST decision 字符串；
//   C3) ConfirmCardState.fromEvent：confirm_request 事件负载解析
//       （id/tool/args/convId/remainingMs=timeout_sec*1000；缺省 30s）；
//   C4) copyWith / settled 交互锁（choice 或 timedOut 置位后锁定）；
//   C5) remainingSeconds 向上取整（29999ms → 30s；1ms → 1s；0 → 0）；
//   C6) progressValue（满额 1.0；线性递减；钳制 0..1；totalMs=0 容错）；
//   C7) countdownText 文案（tr 恒等注入下 '{p0} 秒后自动拒绝' 替换）；
//   C8) settledStateTextKey：三决定 + 超时各自的状态文案键。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/models/confirm_card.dart';

void main() {
  test('C1 parseConfirmChoice 三态 + 非法值', () {
    expect(parseConfirmChoice('allow'), ConfirmChoice.allow);
    expect(parseConfirmChoice('allow_always'), ConfirmChoice.allowAlways);
    expect(parseConfirmChoice('deny'), ConfirmChoice.deny);
    // 非法：yes / 空 / null / Allow（大小写敏感）。
    expect(parseConfirmChoice('yes'), isNull);
    expect(parseConfirmChoice(''), isNull);
    expect(parseConfirmChoice(null), isNull);
    expect(parseConfirmChoice('Allow'), isNull);
  });

  test('C2 confirmChoiceName 往返', () {
    for (final c in ConfirmChoice.values) {
      expect(parseConfirmChoice(confirmChoiceName(c)), c);
    }
    expect(confirmChoiceName(ConfirmChoice.allowAlways), 'allow_always');
  });

  test('C3 ConfirmCardState.fromEvent 事件解析', () {
    final s = ConfirmCardState.fromEvent({
      'type': 'confirm_request',
      'id': 'cf-1',
      'tool': 'write_file',
      'args': {'path': '/tmp/a.txt', 'content': 'hello'},
      'conversation_id': 'conv-9',
      'timeout_sec': 30,
    });
    expect(s.id, 'cf-1');
    expect(s.tool, 'write_file');
    expect(s.args['path'], '/tmp/a.txt');
    expect(s.convId, 'conv-9');
    expect(s.remainingMs, 30000);
    expect(s.choice, isNull);
    expect(s.timedOut, isFalse);
    expect(s.settled, isFalse);
    // 缺省 timeout_sec → 30s；args 缺失 → 空 map。
    final s2 = ConfirmCardState.fromEvent({'id': 'cf-2', 'tool': 'x'});
    expect(s2.remainingMs, 30000);
    expect(s2.args, isEmpty);
    expect(s2.convId, '');
  });

  test('C4 copyWith + settled 交互锁', () {
    final s = ConfirmCardState.fromEvent({
      'id': 'cf-3',
      'tool': 't',
      'timeout_sec': 10,
    });
    expect(s.settled, isFalse);
    // 选择后锁定。
    final allowed = s.copyWith(choice: ConfirmChoice.allow);
    expect(allowed.settled, isTrue);
    expect(allowed.remainingMs, 10000, reason: 'copyWith 不影响其余字段');
    // 超时锁定。
    final timedOut = s.copyWith(timedOut: true);
    expect(timedOut.settled, isTrue);
    expect(timedOut.choice, isNull);
  });

  test('C5 remainingSeconds 向上取整', () {
    expect(remainingSeconds(29999), 30);
    expect(remainingSeconds(30000), 30);
    expect(remainingSeconds(1), 1);
    expect(remainingSeconds(0), 0);
    expect(remainingSeconds(-5), 0, reason: '负数钳 0');
  });

  test('C6 progressValue 线性 + 钳制', () {
    expect(progressValue(30000, 30000), 1.0);
    expect(progressValue(15000, 30000), closeTo(0.5, 0.001));
    expect(progressValue(0, 30000), 0.0);
    expect(progressValue(99999, 30000), 1.0, reason: '超钳 1');
    expect(progressValue(-1, 30000), 0.0);
    expect(progressValue(5000, 0), 0.0, reason: 'totalMs=0 容错不崩');
  });

  test('C7 countdownText 文案替换', () {
    String identity(String s) => s;
    expect(countdownText(30000, identity), '30 秒后自动拒绝');
    expect(countdownText(2000, identity), '2 秒后自动拒绝');
    expect(countdownText(0, identity), '0 秒后自动拒绝');
    // tr 注入时经翻译层（zh 原文恒等）。
    expect(countdownText(15000, identity), '15 秒后自动拒绝');
  });

  test('C8 settledStateTextKey 状态文案键', () {
    final base = {
      'id': 'x',
      'tool': 't',
      'timeout_sec': 1,
    };
    expect(
        settledStateTextKey(ConfirmCardState.fromEvent(base)
            .copyWith(choice: ConfirmChoice.allow)),
        '已允许');
    expect(
        settledStateTextKey(ConfirmCardState.fromEvent(base)
            .copyWith(choice: ConfirmChoice.allowAlways)),
        '已允许（本任务不再询问）');
    expect(
        settledStateTextKey(ConfirmCardState.fromEvent(base)
            .copyWith(choice: ConfirmChoice.deny)),
        '已拒绝');
    expect(
        settledStateTextKey(ConfirmCardState.fromEvent(base)
            .copyWith(timedOut: true)),
        '确认超时，已自动拒绝');
    // 未决定 → 空串。
    expect(settledStateTextKey(ConfirmCardState.fromEvent(base)), '');
  });
}
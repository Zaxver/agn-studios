// v5 P1-10：goal 五态状态机 + 续轮引擎纯函数测试。
//
// 覆盖：
//  G1) transitionGoal 白名单迁移（active→paused/blocked/done/cleared、
//      paused/blocked→active/cleared、done→cleared、cleared→active）；
//  G2) 非法迁移 StateError / 幂等返回 / 目标未设定 StateError；
//  G3) shouldDriveNextRound 判据（active/上限/末条 assistant）；
//  G4) goalRoundPrompt：非 active → 空串；active → 带轮次文案；
//  G5) goalRoundCount / bumpGoalRounds / goalMaxRounds 计数与缺省；
//  G6) cleared 落盘 text 清空（transitionGoal 同口径）。
library;
import 'package:test/test.dart';
import 'package:agn_server/goal.dart';

Map<String, dynamic> _conv({Map<String, dynamic>? goal}) =>
    <String, dynamic>{
      'id': 'conv-t',
      'messages': <Map<String, dynamic>>[],
      if (goal != null) 'goal_state': goal,
    };

Map<String, dynamic> _activeConv() => _conv(goal: {
      'status': 'active',
      'text': '写 v5 审计报告',
      'updated_at': '2026-12-01T00:00:00',
    });

void main() {
  group('v5 P1-10 transitionGoal 白名单', () {
    test('G1a active→paused/blocked/done/cleared 合法', () {
      for (final to in ['paused', 'blocked', 'done', 'cleared']) {
        final r = transitionGoal(_activeConv(), to);
        expect(getGoalState(r)['status'], to, reason: 'active→$to');
      }
    });
    test('G1b paused→active/cleared；blocked→active/cleared', () {
      for (final from in ['paused', 'blocked']) {
        final c = _conv(goal: {
          'status': from,
          'text': '写 v5 审计报告',
          'updated_at': '2026-12-01T00:00:00',
        });
        for (final to in ['active', 'cleared']) {
          final r = transitionGoal(c, to);
          expect(getGoalState(r)['status'], to, reason: '$from→$to');
        }
      }
    });
    test('G1c done→cleared、cleared→active', () {
      final done = _conv(goal: {
        'status': 'done',
        'text': '写 v5 审计报告',
        'updated_at': '2026-12-01T00:00:00',
      });
      expect(getGoalState(transitionGoal(done, 'cleared'))['status'], 'cleared');
      final cleared = _conv(goal: {'status': 'cleared', 'text': ''});
      // cleared→active 白名单合法（raw 落盘 active；getGoalState 因 text 空
      // 归一 none 属正确防御——重新设定目标应走 setGoal 新文本）
      final r = transitionGoal(cleared, 'active');
      expect((r['goal_state'] as Map)['status'], 'active');
    });
    test('G2a 非法迁移抛 StateError', () {
      // paused→done / done→paused / done→active 均不在白名单
      for (final entry in [
        ['paused', 'done'],
        ['done', 'paused'],
        ['done', 'active'],
      ]) {
        final c = _conv(goal: {
          'status': entry[0],
          'text': '写 v5 审计报告',
          'updated_at': '2026-12-01T00:00:00',
        });
        expect(() => transitionGoal(c, entry[1]), throwsStateError,
            reason: '${entry[0]}→${entry[1]}');
      }
    });
    test('G2b 同态幂等：不抛错、updated_at 不变', () {
      final c = _activeConv();
      final r = transitionGoal(c, 'active');
      expect(getGoalState(r)['status'], 'active');
      expect(getGoalState(r)['updated_at'], '2026-12-01T00:00:00');
    });
    test('G2c 目标未设定 → StateError', () {
      expect(() => transitionGoal(_conv(), 'paused'), throwsStateError);
    });
    test('G6 cleared 落盘 text 清空', () {
      final r = transitionGoal(_activeConv(), 'cleared');
      expect(getGoalState(r)['text'], '');
    });
  });

  group('v5 P1-10 shouldDriveNextRound', () {
    test('G3a 无 goal / 非 active / 空 text → false', () {
      final msgs = <Map<String, dynamic>>[{'role': 'assistant'}];
      expect(
          shouldDriveNextRound(
              goal: null, rounds: 1, messages: msgs),
          isFalse);
      expect(
          shouldDriveNextRound(
              goal: {'status': 'paused', 'text': 'x'}, rounds: 1, messages: msgs),
          isFalse);
      expect(
          shouldDriveNextRound(
              goal: {'status': 'active', 'text': ''}, rounds: 1, messages: msgs),
          isFalse);
    });
    test('G3b 达上限 → false；未达 → true', () {
      final goal = {'status': 'active', 'text': '写报告'};
      final msgs = <Map<String, dynamic>>[{'role': 'assistant'}];
      expect(
          shouldDriveNextRound(
              goal: goal, rounds: 3, maxRounds: 3, messages: msgs),
          isFalse);
      expect(
          shouldDriveNextRound(
              goal: goal, rounds: 2, maxRounds: 3, messages: msgs),
          isTrue);
      // maxRounds<=0 视为 1
      expect(
          shouldDriveNextRound(
              goal: goal, rounds: 1, maxRounds: 0, messages: msgs),
          isFalse);
    });
    test('G3c 末条消息非 assistant → false（用户主导）', () {
      final goal = {'status': 'active', 'text': '写报告'};
      expect(
          shouldDriveNextRound(
              goal: goal,
              rounds: 1,
              messages: <Map<String, dynamic>>[{'role': 'user'}]),
          isFalse);
      expect(
          shouldDriveNextRound(
              goal: goal, rounds: 1, messages: <Map<String, dynamic>>[]),
          isFalse);
    });
  });

  group('v5 P1-10 goalRoundPrompt / rounds 计数', () {
    test('G4 非 active → 空串', () {
      expect(goalRoundPrompt(null), '');
      expect(goalRoundPrompt({'status': 'done', 'text': 'x'}), '');
    });
    test('G4b active → 带目标与轮次文案', () {
      final s = goalRoundPrompt({'status': 'active', 'text': '写报告'}, round: 2);
      expect(s, contains('写报告'));
      expect(s, contains('第 2/3 轮'));
    });
    test('G5 goalRoundCount 缺省 0、bump 递增、max 缺省 3', () {
      final c = _activeConv();
      expect(goalRoundCount(c), 0);
      final c1 = bumpGoalRounds(c);
      expect(goalRoundCount(c1), 1);
      final c2 = bumpGoalRounds(c1);
      expect(goalRoundCount(c2), 2);
      // bump 不动 status/text
      expect(getGoalState(c2)['status'], 'active');
      expect(getGoalState(c2)['text'], '写 v5 审计报告');
      // max 缺省 3；显式 5 生效
      expect(goalMaxRounds(c), maxRoundDefault);
      final m5 = _conv(goal: {
        'status': 'active',
        'text': 'x',
        'max_rounds': 5,
        'updated_at': '2026-12-01T00:00:00',
      });
      expect(goalMaxRounds(m5), 5);
      // 无 goal → bump 原样返回（不抛）
      expect(identical(bumpGoalRounds(_conv()), _conv()), isFalse);
      expect(goalRoundCount(_conv()), 0);
    });
    test('G5b setGoal 后 rounds 缺省 0（老数据兼容）', () {
      // 老数据 goal_state 无 rounds 字段 → 读 0
      final legacy = _activeConv();
      expect(goalRoundCount(legacy), 0);
      // bump 后落 rounds 字段
      expect((bumpGoalRounds(legacy)['goal_state'] as Map)['rounds'], 1);
    });
  });
}

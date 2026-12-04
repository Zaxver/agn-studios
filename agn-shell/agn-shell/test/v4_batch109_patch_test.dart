/// v4 需求清单 13-F（第 109 批）：Patch 高权限包管理 —— 前端纯函数测试。
///
/// 覆盖：
///  C1) 倒计时状态机：3→2→1→0 序列、期间不可确认、到 0 后可确认、
///      tick 到底不再变负、label 文案；
///  D1) 动画参数常量断言（时长 / 曲线名 / 停留 3 秒 / 图标旋转 45° /
///      红底白字配色 / 黑屏背景 / 双进度条高度）；
///  S1) 断点续跑判定 isResumingPatch / hasPendingPatch；
///  P1) patchProgressFromState 进度换算（含边界）；
///  M1) PatchPkgView.fromMap 容错解析；
///  W1) widget 静态结构：执行页黑底 + 双进度条存在 + 断点续跑提示文案。
@Timeout(Duration(seconds: 240))
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/screens/patch_run_screen.dart';
import 'package:agn_app/services/patch_ui.dart';

void main() {
  // ---------- C1：3 秒确认倒计时 ----------
  group('C1: 3 秒确认倒计时状态机', () {
    test('初始 3 秒且不可确认', () {
      const cd = PatchCountdown.start();
      expect(cd.remaining, 3);
      expect(cd.canConfirm, isFalse);
      expect(cd.label, '3');
      expect(kPatchConfirmCountdownSeconds, 3);
    });

    test('完整序列 3 → 2 → 1 → 0（0 才可确认）', () {
      expect(PatchCountdown.sequence(), [3, 2, 1, 0]);
    });

    test('逐格 tick 期间按钮始终禁用，到 0 才启用', () {
      var cd = const PatchCountdown.start();
      expect(cd.canConfirm, isFalse, reason: '3 秒时不可点');
      cd = cd.tick();
      expect(cd.remaining, 2);
      expect(cd.canConfirm, isFalse, reason: '2 秒时不可点');
      cd = cd.tick();
      expect(cd.remaining, 1);
      expect(cd.canConfirm, isFalse, reason: '1 秒时不可点');
      cd = cd.tick();
      expect(cd.remaining, 0);
      expect(cd.canConfirm, isTrue, reason: '倒计时结束才可点');
    });

    test('到 0 后继续 tick 不变负（不可跳过/不可回退）', () {
      var cd = const PatchCountdown(0);
      for (var i = 0; i < 5; i++) {
        cd = cd.tick();
        expect(cd.remaining, 0);
      }
      expect(cd.canConfirm, isTrue);
    });

    test('label：倒计时中显示秒数，结束后为空（UI 换「确认启用」）', () {
      expect(const PatchCountdown(3).label, '3');
      expect(const PatchCountdown(1).label, '1');
      expect(const PatchCountdown(0).label, '');
    });

    test('负初始值也视为可确认（防御性）', () {
      expect(const PatchCountdown(-2).canConfirm, isTrue);
    });

    test('自定义秒数序列（6 秒 → 6..0 共 7 项）', () {
      final seq = PatchCountdown.sequence(6);
      expect(seq.length, 7);
      expect(seq.first, 6);
      expect(seq.last, 0);
    });
  });

  // ---------- D1：动画/视觉参数常量 ----------
  group('D1: 完成动画与视觉参数常量', () {
    test('横幅推入时长与曲线（规格：easeOutCubic）', () {
      expect(kPatchBannerDurationMs, 700);
      expect(kPatchBannerCurveName, 'easeOutCubic');
      expect(Curves.easeOutCubic, isNotNull);
    });

    test('横幅停留 3 秒后进入主界面', () {
      expect(kPatchBannerHoldMs, 3000);
    });

    test('创可贴图标旋转 45°（pi/4）', () {
      expect(kPatchIconRotationRadians, closeTo(0.7853981633974483, 1e-12));
      expect(kPatchIconRotationRadians, closeTo(3.141592653589793 / 4, 1e-12),
          reason: '45° = pi/4，两个 Icon 叠加交叉');
    });

    test('红底白字 + 全屏黑背景', () {
      expect(kPatchBannerBgArgb, 0xFFE53935, reason: '红底');
      expect(kPatchBannerFgArgb, 0xFFFFFFFF, reason: '白字');
      expect(kPatchBackgroundArgb, 0xFF000000, reason: '黑屏');
    });

    test('双进度条：总进度条比单步进度条粗', () {
      expect(kPatchTotalBarHeight, 6);
      expect(kPatchStepBarHeight, 3);
      expect(kPatchTotalBarHeight, greaterThan(kPatchStepBarHeight));
    });

    test('单步进度条动画时长合理（正数且短）', () {
      expect(kPatchStepBarAnimMs, greaterThan(0));
      expect(kPatchStepBarAnimMs, lessThan(1000));
    });
  });

  // ---------- S1：断点续跑判定 ----------
  group('S1: 断点续跑 / 待执行判定', () {
    test('running + current_step>0 → 续跑中（上次未完成）', () {
      expect(
          isResumingPatch(
              <String, dynamic>{'status': 'running', 'current_step': 2}),
          isTrue);
    });

    test('pending + current_step==0 → 不是续跑（首次激活）', () {
      expect(
          isResumingPatch(
              <String, dynamic>{'status': 'pending', 'current_step': 0}),
          isFalse);
      expect(
          hasPendingPatch(
              <String, dynamic>{'status': 'pending', 'current_step': 0}),
          isTrue,
          reason: '待执行仍有 pending patch');
    });

    test('pending + current_step>0（激活后被中断）→ 不是续跑但待执行', () {
      final st = <String, dynamic>{'status': 'pending', 'current_step': 1};
      expect(isResumingPatch(st), isFalse);
      expect(hasPendingPatch(st), isTrue);
    });

    test('done / aborted / null → 不续跑也不待执行；failed 断点续跑（v5 P2-29）', () {
      for (final s in const ['done', 'aborted']) {
        final st = <String, dynamic>{'status': s, 'current_step': 3};
        expect(isResumingPatch(st), isFalse, reason: '$s 不续跑');
        expect(hasPendingPatch(st), isFalse, reason: '$s 不待执行');
      }
      // v5 P2-29：failed 断点也续跑（step>0 的失败态从断点恢复）。
      expect(
          isResumingPatch(<String, dynamic>{
            'status': 'failed',
            'current_step': 2
          }),
          isTrue,
          reason: 'failed + step>0 从断点续跑');
      expect(isResumingPatch(null), isFalse);
      expect(hasPendingPatch(null), isFalse);
    });

    test('缺字段容错（无 status / 无 current_step）', () {
      expect(isResumingPatch(<String, dynamic>{}), isFalse);
      expect(hasPendingPatch(<String, dynamic>{}), isFalse);
      expect(isResumingPatch(<String, dynamic>{'status': 'running'}), isFalse,
          reason: 'current_step 缺失按 0 处理 → 不算续跑');
    });
  });

  // ---------- P1：进度换算 ----------
  group('P1: patchProgressFromState', () {
    test('current_step / totalSteps', () {
      expect(
          patchProgressFromState(
              <String, dynamic>{'current_step': 0}, 4),
          0.0);
      expect(
          patchProgressFromState(<String, dynamic>{'current_step': 2}, 4), 0.5);
      expect(
          patchProgressFromState(<String, dynamic>{'current_step': 4}, 4), 1.0);
    });

    test('边界：null state / totalSteps<=0 → 0；超额 clamp 到 1', () {
      expect(patchProgressFromState(null, 4), 0.0);
      expect(patchProgressFromState(<String, dynamic>{'current_step': 2}, 0),
          0.0);
      expect(
          patchProgressFromState(<String, dynamic>{'current_step': 9}, 4), 1.0);
    });

    test('非 int current_step → 按 0', () {
      expect(
          patchProgressFromState(
              <String, dynamic>{'current_step': 'x'}, 4),
          0.0);
    });
  });

  // ---------- M1：包视图解析 ----------
  group('M1: PatchPkgView.fromMap', () {
    test('完整字段', () {
      final v = PatchPkgView.fromMap(<String, dynamic>{
        'id': 'demo',
        'name': '演示',
        'version': '1.0.0',
        'description': '说明',
        'steps': 5,
      });
      expect(v.id, 'demo');
      expect(v.name, '演示');
      expect(v.version, '1.0.0');
      expect(v.description, '说明');
      expect(v.stepCount, 5);
    });

    test('缺字段/类型异常容错（不抛）', () {
      final v = PatchPkgView.fromMap(<String, dynamic>{'steps': 'x'});
      expect(v.id, '');
      expect(v.name, '');
      expect(v.stepCount, 0, reason: '非 int steps 按 0');
    });
  });

  // ---------- W1：执行页 widget 结构 ----------
  group('W1: PatchRunScreen 静态结构', () {
    testWidgets('黑底 + 双进度条 + 步骤计数 + 断点续跑提示', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: PatchRunScreen(
          state: const <String, dynamic>{
              'status': 'running', 'current_step': 1},
          patchName: '演示补丁',
          patchId: 'demo',
          totalSteps: 3,
          stepNames: const ['第一步', '第二步', '第三步'],
          autoStart: false, // 静态结构断言，不驱动进度
          onFinished: () async {},
        ),
      ));
      await tester.pump();

      // 全屏黑背景
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, const Color(kPatchBackgroundArgb));

      // 双进度条（总 + 单步）
      final bars = tester
          .widgetList<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator))
          .toList();
      expect(bars.length, 2, reason: '总进度条 + 单步进度条');
      expect(bars[0].minHeight, kPatchTotalBarHeight);
      expect(bars[1].minHeight, kPatchStepBarHeight);
      // 总进度 = 1/3
      expect(bars[0].value, closeTo(1 / 3, 1e-9));

      // 断点续跑提示
      expect(find.text('上次未完成，继续中'), findsOneWidget);
      // 当前步骤名（current_step=1 → 第二步）
      expect(find.text('第二步'), findsOneWidget);
      // 步骤计数
      expect(find.text('步骤 1/3'), findsOneWidget);
    });

    testWidgets('非续跑状态不显示「上次未完成」', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: PatchRunScreen(
          state: const <String, dynamic>{
              'status': 'pending', 'current_step': 0},
          patchName: '演示补丁',
          patchId: 'demo',
          totalSteps: 2,
          stepNames: const ['甲', '乙'],
          autoStart: false,
          onFinished: () async {},
        ),
      ));
      await tester.pump();
      expect(find.text('上次未完成，继续中'), findsNothing);
      expect(find.text('甲'), findsOneWidget);
    });
  });
}
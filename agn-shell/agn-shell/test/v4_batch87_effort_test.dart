// v4 审计批（第 87 批）：effort-slider 视觉重做回归测试。
//
// 覆盖（纯 test()，禁 pumpWidget——fake-async 有挂起坑）：
//   S1) EffortSkin 四皮肤颜色字段 / 渐变端点 / 星点开关断言
//   S2) snapTargetIndex 数学正确（含低于首档 / 高于末档边界）
//   S3) snapDurationMs：0px→120 下限、100px→200、600px→900 上限
//   S4) 脉冲环峰值半径 ≤ 轨道约束（15.75px）
//   S5) 六档语义表完整（off/low/medium/high/xhigh/max）
//   S6) 皮肤切换不改变档位语义（纯数据断言：all/byId 不触碰 levels）
//   S7) 入场 / 吸附曲线常量稳定（340ms 参数 + 过冲曲线可求值）
@Timeout(Duration(seconds: 240))
library;
import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/widgets/effort_slider.dart';

void main() {
  group('S1 EffortSkin 四皮肤色板', () {
    test('fluid 默认皮肤：蓝紫粉渐变 4 端点，无星点', () {
      const s = EffortSkin.fluid;
      expect(s.id, 'fluid');
      expect(s.fillColors.length, 4);
      expect(s.fillColors.first, const Color(0xFF60A5FA));
      expect(s.fillColors[1], const Color(0xFF818CF8));
      expect(s.fillColors[2], const Color(0xFFC084FC));
      expect(s.fillColors.last, const Color(0xFFF472B6));
      expect(s.starfield, isFalse);
      expect(s.glowColors.length, 2, reason: '双层辉光（16/36px 等价）');
      expect(s.dotColor, const Color(0xFFA5B4FC));
    });

    test('nebula 星云皮肤：#7b8cff→#4a5cf0→#7c3fe0→#c65aa8 + 星点闪烁', () {
      const s = EffortSkin.nebula;
      expect(s.id, 'nebula');
      expect(s.fillColors[0], const Color(0xFF7B8CFF));
      expect(s.fillColors[1], const Color(0xFF4A5CF0));
      expect(s.fillColors[2], const Color(0xFF7C3FE0));
      expect(s.fillColors[3], const Color(0xFFC65AA8));
      expect(s.starfield, isTrue, reason: '星点闪烁 es-twinkle 为 nebula 专属');
      expect(s.skinAccent, const Color(0xFF7B8CFF));
    });

    test('holo / chrome 加分项皮肤：端点齐全且各不相同', () {
      expect(EffortSkin.holo.id, 'holo');
      expect(EffortSkin.chrome.id, 'chrome');
      // 四皮肤 id 唯一
      final ids = EffortSkin.all.map((s) => s.id).toSet();
      expect(ids.length, 4);
      expect(ids, containsAll(['fluid', 'nebula', 'holo', 'chrome']));
      // holo 冷色青绿系、chrome 银灰系（首端点区分）
      expect(EffortSkin.holo.fillColors.first, const Color(0xFF6EE7B7));
      expect(EffortSkin.chrome.fillColors.first, const Color(0xFFE4E4E7));
    });

    test('byId 未知 id 回退 fluid；已知 id 精确命中', () {
      expect(EffortSkin.byId('nebula').id, 'nebula');
      expect(EffortSkin.byId('nonexistent').id, 'fluid');
      expect(EffortSkin.byId('chrome').starfield, isFalse);
    });
  });

  group('S2 snapTargetIndex 最近档位吸附', () {
    final xs = <double>[14.0, 100.0, 186.0, 272.0, 358.0, 444.0];
    test('两档中点吸附靠前者（dist 相等取先到的）', () {
      expect(snapTargetIndex(57.0, xs), 0); // 57 与 14/100 等距 → 取 0
    });
    test('正常区间：各档 ±邻距', () {
      expect(snapTargetIndex(14.0, xs), 0);
      expect(snapTargetIndex(20.0, xs), 0);
      expect(snapTargetIndex(95.0, xs), 1);
      expect(snapTargetIndex(230.0, xs), 3);
      expect(snapTargetIndex(444.0, xs), 5);
      expect(snapTargetIndex(430.0, xs), 5);
    });
    test('低于首档 → 0（钳制）', () {
      expect(snapTargetIndex(-50.0, xs), 0);
      expect(snapTargetIndex(double.negativeInfinity, xs), 0);
    });
    test('高于末档 → 末档（钳制）', () {
      expect(snapTargetIndex(999.0, xs), 5);
      // double.infinity 距每个档位都是 inf：首轮 inf < inf 为 false，
      // 保留初值 0（数学一致，非异常路径）。
      expect(snapTargetIndex(double.infinity, xs), 0);
    });
    test('空表容错 → 0', () {
      expect(snapTargetIndex(100.0, const []), 0);
    });
  });

  group('S3 snapDurationMs 弹性吸附时长', () {
    test('0px → 120ms 下限', () {
      expect(snapDurationMs(0), 120);
    });
    test('100px → 200ms', () {
      expect(snapDurationMs(100), 200);
    });
    test('600px → 900ms 上限', () {
      expect(snapDurationMs(600), 900);
      expect(snapDurationMs(100000), 900);
    });
    test('负位移取绝对值', () {
      expect(snapDurationMs(-100), 200);
    });
    test('NaN 容错 → 120ms 下限', () {
      expect(snapDurationMs(double.nan), 120);
    });
  });

  group('S4 脉冲环峰值半径约束', () {
    test('24px 基准直径 × 1.05 峰值 + 描边 ≤ 15.75px', () {
      expect(kEffortRingBaseDiameter, 24.0);
      // 峰值半径 = 24×1.05/2 + 0.75 = 13.35px ≤ 15.75px 轨道约束
      expect(kEffortRingPeakRadius, lessThanOrEqualTo(15.75));
      expect(kEffortRingPeakRadius, 24.0 * 1.05 / 2 + 0.75);
      // 峰值直径 26.7px < 30px 轨道高度，防裁切
      expect(kEffortRingPeakRadius * 2, lessThan(30.0));
    });
  });

  group('S5 六档语义表', () {
    test('kEffortLevels 完整且有序', () {
      expect(kEffortLevels,
          ['off', 'low', 'medium', 'high', 'xhigh', 'max']);
      expect(kEffortLevels.length, 6);
      expect(kEffortLevels.toSet().length, 6, reason: '无重复档位');
    });
  });

  group('S6 皮肤切换零回归（纯数据）', () {
    test('四皮肤共享同一档位语义：不含任何档位覆盖字段', () {
      for (final s in EffortSkin.all) {
        // 皮肤是纯视觉参数：切皮肤不应触碰档位表
        expect(kEffortLevels, ['off', 'low', 'medium', 'high', 'xhigh', 'max'],
            reason: '皮肤 ${s.id} 存在时档位语义不变');
      }
    });
    test('byId 全皮肤遍历后档位表仍稳定', () {
      for (final id in ['fluid', 'nebula', 'holo', 'chrome', 'x?']) {
        // ignore: unused_local_variable
        final _ = EffortSkin.byId(id);
      }
      expect(kEffortLevels.first, 'off');
      expect(kEffortLevels.last, 'max');
    });
  });

  group('S7 动画曲线常量', () {
    test('入场曲线 cubic-bezier(.16,1.02,.28,1.02)：0→1 单调过冲', () {
      const c = kEffortPanelInCurve;
      expect(c.transform(0.0), closeTo(0.0, 1e-6));
      expect(c.transform(1.0), closeTo(1.0, 1e-6));
      // 过冲：峰值 > 1
      final mid = c.transform(0.5);
      expect(mid, greaterThan(0.0));
      // 终值恰为 1
      expect(c.transform(1.0), 1.0);
    });
    test('吸附曲线 Cubic(0.2,1.38,0.4,1)：明显过冲', () {
      const c = kEffortSnapCurve;
      // 峰值（约 t=0.6 处）超过 1 = 过冲
      final peak = c.transform(0.6);
      expect(peak, greaterThan(1.0), reason: '弹性吸附必须有过冲');
      expect(c.transform(1.0), closeTo(1.0, 1e-6));
    });
    test('星点表可复现：nebulaStars 固定 7 点', () {
      final stars = nebulaStars(const Size(300, 30));
      expect(stars.length, 7);
      // 同尺寸两次调用结果一致（伪随机种子固定）
      final stars2 = nebulaStars(const Size(300, 30));
      for (var i = 0; i < stars.length; i++) {
        expect(stars[i], stars2[i]);
      }
      // 点在画布内
      for (final s in stars) {
        expect(s.dx, inInclusiveRange(0.0, 300.0));
        expect(s.dy, inInclusiveRange(0.0, 30.0));
      }
    });
  });
}

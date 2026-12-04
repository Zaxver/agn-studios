// v5 审计批：P2-35 思考档位六档统一（后端侧）。
//
// 接线前：后端 validThinkingLevels 四档（off/low/medium/high），
// 前端 effort_slider kEffortLevels 已六档（off/low/medium/high/xhigh/max），
// 发送链 'effort' 键同样六档——模型级 thinking_level 四档与两者互不相认：
// 用户在滑条选了 xhigh/max 后再进模型设置，思考档位下拉没有对应档，
// 保存时四档校验还会把 xhigh/max 判成非法值。
//
// 接线后（本文件断言的修复）：
//   T1 validThinkingLevels 六档（与滑条/发送链统一口径）。
//   T2 modelThinkingLevel 别名归一：ultra→xhigh / maximum→max
//      （历史别名 none/minimal/auto 语义不变）。
//   T3 normalizeModelConfigFields 接受 xhigh/max 并原样保留。
//   T4 别名归一：ultra/maximum 保存时归一为 xhigh/max。
//   T5 非法档位仍被拒绝（校验不放松）。

import 'package:test/test.dart';
import 'package:agn_server/model_config.dart' as mc;

void main() {
  test('T1 validThinkingLevels 为六档（与滑条统一口径）', () {
    expect(mc.validThinkingLevels,
        equals(['off', 'low', 'medium', 'high', 'xhigh', 'max']));
  });

  test('T2 modelThinkingLevel 别名归一（含 ultra/maximum 新别名）', () {
    expect(mc.modelThinkingLevel({'thinking_level': 'ultra'}), 'xhigh');
    expect(mc.modelThinkingLevel({'thinking_level': 'maximum'}), 'max');
    // 历史别名语义不变
    expect(mc.modelThinkingLevel({'thinking_level': 'none'}), 'off');
    expect(mc.modelThinkingLevel({'thinking_level': 'auto'}), 'off');
    expect(mc.modelThinkingLevel({'thinking_level': 'minimal'}), 'low');
    // 六档原样
    expect(mc.modelThinkingLevel({'thinking_level': 'xhigh'}), 'xhigh');
    expect(mc.modelThinkingLevel({'thinking_level': 'max'}), 'max');
    // 未知值回落 off（读取端容错语义不变）
    expect(mc.modelThinkingLevel({'thinking_level': 'super'}), 'off');
    expect(mc.modelThinkingLevel(null), 'off');
  });

  test('T3 normalizeModelConfigFields 接受 xhigh/max 并原样保留', () {
    final (out, errs) = mc.normalizeModelConfigFields({
      'thinking_level': 'xhigh',
    });
    expect(errs, isEmpty);
    expect(out['thinking_level'], 'xhigh');

    final (out2, errs2) = mc.normalizeModelConfigFields({
      'thinking_level': 'max',
    });
    expect(errs2, isEmpty);
    expect(out2['thinking_level'], 'max');
  });

  test('T4 别名归一：ultra/maximum → xhigh/max', () {
    final (out, errs) = mc.normalizeModelConfigFields({
      'thinking_level': 'ultra',
    });
    expect(errs, isEmpty);
    expect(out['thinking_level'], 'xhigh');

    final (out2, _) = mc.normalizeModelConfigFields({
      'thinking_level': 'maximum',
    });
    expect(out2['thinking_level'], 'max');
  });

  test('T5 非法档位仍被拒绝（校验不放松）', () {
    final (_, errs) = mc.normalizeModelConfigFields({
      'thinking_level': 'super',
    });
    expect(errs, isNotEmpty);
    expect(errs.first, contains('xhigh/max'));
  });
}
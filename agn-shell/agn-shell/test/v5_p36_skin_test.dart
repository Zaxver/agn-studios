// v5 审计批：P2-36 皮肤持久化。
//
// 审计判定：EffortPanel.initialSkinId 形参存在（188/206 行）但 State
// 硬编码 fluid、main_screen 调用不传——换肤仅会话内有效，重启丢失。
// 本批接线：
//   1) EffortPanel._skin 初始读 widget.initialSkinId（byId 回退 fluid）；
//   2) 新增 onSkinChanged 回调，切换即通知父层；
//   3) main_screen 调用点：initialSkinId 读 config.ui.effort_skin，
//      onSkinChanged 落 PATCH /api/config（同一真源，重启保留）。
@Timeout(Duration(seconds: 240))
library;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/widgets/effort_slider.dart';

void main() {
  final slider = File('lib/widgets/effort_slider.dart').readAsStringSync();
  final main = File('lib/screens/main_screen.dart').readAsStringSync();

  group('P2-36 皮肤持久化', () {
    test('构造参数 onSkinChanged 存在', () {
      expect(slider.contains('this.onSkinChanged'), isTrue);
      expect(slider.contains('final ValueChanged<String>? onSkinChanged;'),
          isTrue);
    });
    test('_skin 初始读 initialSkinId（不再硬编码 fluid）', () {
      expect(slider.contains('EffortSkin.byId(widget.initialSkinId ?? \'fluid\')'),
          isTrue);
      expect(RegExp(r'EffortSkin _skin = EffortSkin\.fluid;').hasMatch(slider),
          isFalse);
    });
    test('皮肤点按通知父层（onSkinChanged 回调）', () {
      expect(slider.contains('widget.onSkinChanged?.call(s.id)'), isTrue);
    });
    test('main_screen 初始皮肤读 config.ui.effort_skin', () {
      expect(main.contains("configSnapshot['ui']"), isTrue);
      expect(main.contains("['effort_skin'] as String?"), isTrue);
    });
    test('切换写回 PATCH /api/config（patchConfig ui.effort_skin）', () {
      expect(main.contains("'ui': {'effort_skin': id}"), isTrue);
    });
  });
}
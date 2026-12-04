// v5 审计批：P1-2 / P1-22 闪电模式真接线（前端）。
//
// 接线前 EffortPanel._lightning 是纯本地 State（开关只影响装饰，发送链
// 无感）。本批接线：
//   1) EffortPanel 构造参数 initialLightning / onLightningChanged；
//   2) main_screen 持有 _lightningMode State、面板初始态回显 +
//      开关回调持有；
//   3) chat 发送 payload 携带 lightning: true（仅开启时）。
// 本文件用源码级断言（读 ../../agn-server 与自身 lib 源码）——与
// v4_batch93_searchui_test 同一模式，不 pumpWidget（fake-async 挂起坑）。
@Timeout(Duration(seconds: 240))
library;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final lib = File('lib/widgets/effort_slider.dart').readAsStringSync();
  final main = File('lib/screens/main_screen.dart').readAsStringSync();

  group('P1-2/P1-22 EffortPanel 闪电接线', () {
    test('EffortPanel 构造参数：initialLightning + onLightningChanged',
        () {
      expect(lib.contains('this.initialLightning'), isTrue);
      expect(lib.contains('this.onLightningChanged'), isTrue);
      expect(lib.contains('final bool initialLightning;'), isTrue);
      expect(lib.contains('final ValueChanged<bool>? onLightningChanged;'),
          isTrue);
    });
    test('初始态从 widget.initialLightning 读取（不再硬编码 false）', () {
      expect(lib.contains('widget.initialLightning'), isTrue);
      expect(RegExp(r'bool _lightning = false;').hasMatch(lib), isFalse);
    });
    test('开关切换通知父层（onLightningChanged 回调）', () {
      expect(lib.contains('widget.onLightningChanged?.call(_lightning)'), isTrue);
    });
    test('main_screen 持有 _lightningMode State 字段', () {
      expect(main.contains('bool _lightningMode = false;'), isTrue);
    });
    test('面板调用点传 initialLightning + onLightningChanged', () {
      expect(main.contains('initialLightning: _lightningMode,'), isTrue);
      expect(main.contains('onLightningChanged: (v)'), isTrue);
      expect(
          main.contains('setState(() => _lightningMode = v)'), isTrue);
    });
    test('chat 发送 payload 开启闪电时携带 lightning 键', () {
      expect(main.contains(r"if (_lightningMode) 'lightning': true,"), isTrue);
    });
  });
}
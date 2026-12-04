// v5 审计批：P2-35 思考档位六档统一（前端侧）。
//
//   T6 settings_screen 思考档位下拉六项（含 超高/极限 两项）。
//   T7 l10n 字典登记 超高/极限（en/ja，防未翻译 key）。

@Timeout(Duration(seconds: 240))
library;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final settings = File('lib/screens/settings_screen.dart').readAsStringSync();
  final l10n = File('lib/l10n/app_strings.dart').readAsStringSync();

  group('P2-35 前端六档下拉与 l10n', () {
    test('T6 思考档位下拉含 超高/极限 两项（六档完整）', () {
      expect(
          settings.contains(
              "value: 'off', child: Text(tr('关闭（不发送推理等级）'))"),
          isTrue);
      expect(settings.contains("value: 'low', child: Text(tr('低'))"), isTrue);
      expect(
          settings.contains("value: 'medium', child: Text(tr('中'))"), isTrue);
      expect(settings.contains("value: 'high', child: Text(tr('高'))"), isTrue);
      expect(
          settings.contains("value: 'xhigh', child: Text(tr('超高'))"), isTrue,
          reason: '六档下拉应有 xhigh（超高）');
      expect(
          settings.contains("value: 'max', child: Text(tr('极限'))"), isTrue,
          reason: '六档下拉应有 max（极限）');
    });

    test('T7 l10n 字典登记 超高/极限（en/ja）', () {
      expect(l10n.contains("'超高': 'Extra High',"), isTrue);
      expect(l10n.contains("'极限': 'Max',"), isTrue);
      expect(l10n.contains("'超高': '超高',"), isTrue);
      expect(l10n.contains("'极限': '極限',"), isTrue);
    });
  });
}
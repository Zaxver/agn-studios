// v3 审计报告 7.2（第七十八批）：插件生态 AGNP v1 前端回归。
//
// 纯静态结构断言（无真机依赖，不 pumpWidget——与 74 批先例一致）：
//   F1) extras_screen 插件 tab 挂载（插件 tab 第 7 位：Tab + TabBarView +
//       length 8 —— v4 第 107 批新增通知提醒 tab 后共 8 个）；
//   F2) 插件设置面板四型控件（toggle SwitchListTile / select DropdownButton /
//       number 数字键盘 TextField / text TextEditingController）齐全；
//   F3) agn_api 三端点客户端方法（pluginSettingsGet/Set/pluginInvoke）真实
//       存在且方法体带正确路径；
//   F4) dispose 清理插件 controllers（防泄漏）；
//   F5) l10n extras_tab_plugins 词条八语言齐全。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final src = File('lib/screens/extras_screen.dart').readAsStringSync();
  final api = File('lib/services/agn_api.dart').readAsStringSync();
  final l10n = File('lib/l10n/app_strings_extra.dart').readAsStringSync();

  test('F1: 插件 tab 挂载（插件 tab 第 7 位，107 批通知 tab 后共 8）', () {
    expect(src.contains("length: 8,"), isTrue); // v4 第 107 批：通知提醒 tab 后共 8 个 tab
    expect(src.contains("_buildNotifyTab(),"), isTrue); // 107 批新增断言
    expect(src.contains("tr('extras_tab_plugins')"), isTrue);
    expect(src.contains('_buildPluginsTab(),'), isTrue);
  });

  test('F2: 设置面板四型控件齐全', () {
    expect(src.contains("case 'toggle':"), isTrue);
    expect(src.contains('SwitchListTile('), isTrue);
    expect(src.contains("case 'select':"), isTrue);
    expect(src.contains("case 'number':"), isTrue);
    expect(src.contains('TextInputType.number'), isTrue);
    expect(src.contains('TextEditingController'), isTrue);
  });

  test('F3: agn_api 三端点客户端方法', () {
    expect(api.contains('pluginSettingsGet'), isTrue);
    expect(api.contains('pluginSettingsSet'), isTrue);
    expect(api.contains('pluginInvoke'), isTrue);
    expect(api.contains("'/api/plugins/\$name/settings'"), isTrue);
    expect(api.contains("'/api/plugins/\$name/invoke'"), isTrue);
  });

  test('F4: dispose 清理插件 controllers', () {
    expect(src.contains('for (final m in _pluginCtrls.values)'), isTrue);
    expect(src.contains('_invokeArgsCtrl.dispose();'), isTrue);
  });

  test('F5: l10n extras_tab_plugins 八语言', () {
    final count = "'extras_tab_plugins'".allMatches(l10n).length;
    expect(count, 8);
    expect(l10n.contains("'extras_tab_plugins': '插件'"), isTrue);
  });
}

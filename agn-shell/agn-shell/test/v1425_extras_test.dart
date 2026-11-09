/// v1.4.25 聚合扩展功能页回归：extrasStrings 八语覆盖 / 键集合一致 /
/// fr·de·es 真实翻译 / extrasTr 回退链 / mcpStrings 不回归 / 空 locale 安全。
/// 纯 Dart 逻辑测试，无 widget、无网络。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/l10n/app_strings.dart';
import 'package:agn_app/l10n/app_strings_extra.dart';

/// 与 ExtrasScreen.tr 同构的查表实现（回退：当前语言 → en → zh → key）。
String extrasScreenTr(String key) {
  final loc = AgnStrings.locale;
  return extrasStrings[loc]?[key] ??
      extrasStrings['en']?[key] ??
      extrasStrings['zh']?[key] ??
      key;
}

void main() {
  tearDown(() {
    AgnStrings.locale = 'zh';
  });

  const locales = <String>[
    'zh', 'en', 'ja', 'ko', 'zh_hant', 'fr', 'de', 'es',
  ];
  final zhKeys = extrasStrings['zh']!.keys.toSet();

  group('extrasStrings 词条表', () {
    test('8 种语言全部存在', () {
      for (final loc in locales) {
        expect(extrasStrings.containsKey(loc), isTrue,
            reason: '缺少语言 $loc');
      }
    });

    test('每种语言键集合与 zh 完全一致', () {
      for (final loc in locales) {
        expect(extrasStrings[loc]!.keys.toSet(), zhKeys,
            reason: '$loc 键集合与 zh 不一致');
      }
    });

    test('每种语言至少 40 键且无空串', () {
      expect(zhKeys.length, greaterThanOrEqualTo(40),
          reason: 'zh 键数不足 40');
      for (final loc in locales) {
        for (final k in zhKeys) {
          final v = extrasStrings[loc]![k];
          expect(v, isNotNull, reason: '$loc 缺少 $k');
          expect(v!.trim().isNotEmpty, isTrue, reason: '$loc 的 $k 为空串');
        }
      }
    });

    test('fr / de / es 至少 3 条与 zh 明显不同且非中文占位', () {
      final cjk = RegExp(r'[\u4e00-\u9fff]');
      for (final loc in const <String>['fr', 'de', 'es']) {
        var diff = 0;
        for (final k in zhKeys) {
          if ((extrasStrings[loc]![k] ?? '') !=
              (extrasStrings['zh']![k] ?? '')) {
            diff++;
          }
        }
        expect(diff, greaterThanOrEqualTo(3),
            reason: '$loc 与 zh 不同的词条不足 3 条');
        for (final k in const <String>[
          'extras_title',
          'extras_tab_permissions',
          'extras_perm_note',
        ]) {
          final v = extrasStrings[loc]![k] ?? '';
          expect(cjk.hasMatch(v), isFalse,
              reason: '$loc 的 $k 疑似中文占位: $v');
        }
      }
    });
  });

  group('extrasTr 回退链', () {
    test('命中当前语言返回真实翻译', () {
      expect(extrasTr('extras_title', 'ja'), '拡張機能');
      expect(extrasTr('extras_title', 'zh_hant'), '擴充功能');
      expect(extrasTr('extras_title', 'de'), 'Erweiterte Funktionen');
      expect(extrasTr('extras_title', 'es'), 'Funciones ampliadas');
    });

    test('未收录语言回退 en', () {
      expect(extrasTr('extras_title', 'xx'), 'Extended Features');
      expect(extrasTr('extras_save', 'pt_BR'), 'Save');
    });

    test('未知 key 回退 key 本身', () {
      expect(extrasTr('extras_not_exist_xyz', 'zh'),
          'extras_not_exist_xyz');
      expect(extrasTr('extras_not_exist_xyz', 'fr'),
          'extras_not_exist_xyz');
    });

    test('空 locale 不抛异常并回退 en', () {
      expect(() => extrasTr('extras_title', ''), returnsNormally);
      expect(extrasTr('extras_title', ''), 'Extended Features');
    });
  });

  group('ExtrasScreen 自建查表', () {
    test('随 AgnStrings.locale 切换语言', () {
      AgnStrings.locale = 'fr';
      expect(extrasScreenTr('extras_title'), 'Fonctions étendues');
      AgnStrings.locale = 'es';
      expect(extrasScreenTr('extras_title'), 'Funciones ampliadas');
      AgnStrings.locale = 'zh';
      expect(extrasScreenTr('extras_title'), '扩展功能');
    });

    test('未收录 locale 与未知 key 均安全回退', () {
      AgnStrings.locale = '';
      expect(extrasScreenTr('extras_title'), 'Extended Features');
      expect(extrasScreenTr('extras_not_exist_xyz'),
          'extras_not_exist_xyz');
    });
  });

  group('v1.4.24 既有字典不回归', () {
    test('mcpStrings 五语完整且关键值未变', () {
      const mcpLocales = <String>['zh', 'en', 'ja', 'ko', 'zh_hant'];
      const mcpKeys = <String>[
        'mcp_title', 'mcp_add', 'mcp_delete', 'mcp_name', 'mcp_transport',
        'mcp_command', 'mcp_args', 'mcp_url', 'mcp_headers', 'mcp_tools',
        'mcp_enable', 'mcp_stdio_note', 'mcp_retry', 'mcp_empty',
        'mcp_confirm_delete', 'mcp_saved', 'mcp_failed', 'mcp_load_error',
        'mcp_cancel', 'mcp_servers', 'mcp_save', 'mcp_required',
      ];
      for (final loc in mcpLocales) {
        expect(mcpStrings.containsKey(loc), isTrue,
            reason: 'mcpStrings 缺少 $loc');
        for (final k in mcpKeys) {
          final v = mcpStrings[loc]![k];
          expect(v, isNotNull, reason: '$loc 缺少 $k');
          expect(v!.trim().isNotEmpty, isTrue);
        }
      }
      expect(mcpStrings['zh']!['mcp_title'], 'MCP 配置');
      expect(mcpStrings['en']!['mcp_title'], 'MCP Settings');
    });

    test('koStrings / zhHantStrings 高频词条仍在', () {
      expect(koStrings['设置'], '설정');
      expect(zhHantStrings['设置'], '設定');
      expect(koStrings.isNotEmpty, isTrue);
      expect(zhHantStrings.isNotEmpty, isTrue);
    });
  });
}

/// v1.4.26 高级设置页回归：advancedStrings 八语覆盖 / 键集合一致 /
/// fr·de·es 真实翻译 / advancedTr 回退链 / 配置解析纯函数 / 本地预览 /
/// AdvancedScreen widget 可 pump 且不崩 / 既有字典不回归。
/// 纯逻辑 + 最小 widget 测试；不依赖真实后端（BackendNotConnected 直接进
/// 错误视图，绝不触发网络）、不写文件。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/l10n/app_strings.dart';
import 'package:agn_app/l10n/app_strings_extra.dart';
import 'package:agn_app/screens/advanced_screen.dart';

const List<String> kAdvancedLocales = <String>[
  'zh', 'en', 'ja', 'ko', 'zh_hant', 'fr', 'de', 'es',
];

void main() {
  tearDown(() {
    AgnStrings.locale = 'zh';
  });

  final zhKeys = advancedStrings['zh']!.keys.toSet();

  group('advancedStrings 词条表', () {
    test('8 种语言全部存在', () {
      for (final loc in kAdvancedLocales) {
        expect(advancedStrings.containsKey(loc), isTrue,
            reason: '缺少语言 $loc');
      }
      expect(advancedStrings.length, kAdvancedLocales.length);
    });

    test('每种语言键集合与 zh 完全一致', () {
      for (final loc in kAdvancedLocales) {
        expect(advancedStrings[loc]!.keys.toSet(), zhKeys,
            reason: '$loc 键集合与 zh 不一致');
      }
    });

    test('每语至少 30 键且无空串', () {
      expect(zhKeys.length, greaterThanOrEqualTo(30),
          reason: 'zh 键数不足 30');
      for (final loc in kAdvancedLocales) {
        for (final k in zhKeys) {
          final v = advancedStrings[loc]![k];
          expect(v, isNotNull, reason: '$loc 缺少 $k');
          expect(v!.trim().isNotEmpty, isTrue, reason: '$loc 的 $k 为空串');
        }
      }
    });

    test('fr / de / es 与 zh 明显不同且非中文占位', () {
      final cjk = RegExp(r'[\u4e00-\u9fff]');
      for (final loc in const <String>['fr', 'de', 'es']) {
        var diff = 0;
        for (final k in zhKeys) {
          if (advancedStrings[loc]![k] != advancedStrings['zh']![k]) {
            diff++;
          }
        }
        expect(diff, greaterThanOrEqualTo(3),
            reason: '$loc 与 zh 不同的词条不足 3 条');
        for (final k in const <String>[
          'advanced_title',
          'advanced_preview_note',
          'advanced_credential_note',
        ]) {
          final v = advancedStrings[loc]![k] ?? '';
          expect(cjk.hasMatch(v), isFalse,
              reason: '$loc 的 $k 疑似中文占位: $v');
        }
      }
    });
  });

  group('advancedTr 回退链', () {
    test('命中当前语言返回真实翻译（八语）', () {
      expect(advancedTr('advanced_title', 'zh'), '高级设置');
      expect(advancedTr('advanced_title', 'en'), 'Advanced Settings');
      expect(advancedTr('advanced_title', 'ja'), '高度な設定');
      expect(advancedTr('advanced_title', 'ko'), '고급 설정');
      expect(advancedTr('advanced_title', 'zh_hant'), '進階設定');
      expect(advancedTr('advanced_title', 'fr'), 'Paramètres avancés');
      expect(advancedTr('advanced_title', 'de'),
          'Erweiterte Einstellungen');
      expect(advancedTr('advanced_title', 'es'),
          'Configuración avanzada');
    });

    test('八语各自命中本语言值', () {
      for (final loc in kAdvancedLocales) {
        for (final k in const <String>[
          'advanced_save',
          'advanced_preview_note',
          'advanced_error',
        ]) {
          expect(advancedTr(k, loc), advancedStrings[loc]![k],
              reason: '$loc 未命中本语言的 $k');
        }
      }
    });

    test('未收录语言回退 en', () {
      expect(advancedTr('advanced_title', 'xx'), 'Advanced Settings');
      expect(advancedTr('advanced_save', 'pt_BR'), 'Save');
    });

    test('未知 key 回退 key 本身', () {
      expect(advancedTr('advanced_not_exist_xyz', 'zh'),
          'advanced_not_exist_xyz');
      expect(advancedTr('advanced_not_exist_xyz', 'fr'),
          'advanced_not_exist_xyz');
    });

    test('空 locale 不抛异常并回退 en', () {
      expect(() => advancedTr('advanced_title', ''), returnsNormally);
      expect(advancedTr('advanced_title', ''), 'Advanced Settings');
    });
  });

  group('AdvancedScreen 自建查表', () {
    String screenTr(String key) => advancedTr(key, AgnStrings.locale);

    test('随 AgnStrings.locale 切换语言', () {
      AgnStrings.locale = 'fr';
      expect(screenTr('advanced_title'), 'Paramètres avancés');
      AgnStrings.locale = 'es';
      expect(screenTr('advanced_title'), 'Configuración avanzada');
      AgnStrings.locale = 'zh';
      expect(screenTr('advanced_title'), '高级设置');
    });

    test('未收录 locale 与未知 key 均安全回退', () {
      AgnStrings.locale = '';
      expect(screenTr('advanced_title'), 'Advanced Settings');
      expect(screenTr('advanced_not_exist_xyz'),
          'advanced_not_exist_xyz');
    });
  });

  group('配置解析纯函数', () {
    test('parseRuleList 兼容 List / {rules} / 脏数据', () {
      expect(parseRuleList(<dynamic>[
        <String, dynamic>{'type': 'trim'},
        <String, dynamic>{'type': 'regex', 'pattern': 'a'},
      ]), hasLength(2));
      expect(parseRuleList(<String, dynamic>{
        'rules': <dynamic>[
          <String, dynamic>{'type': 'trim'},
        ],
      }), hasLength(1));
      expect(parseRuleList(null), isEmpty);
      expect(parseRuleList('oops'), isEmpty);
      expect(parseRuleList(<dynamic>[
        <String, dynamic>{'type': 'trim'},
        42,
        'x',
        <String, dynamic>{'type': 'regex'},
      ]), hasLength(2));
    });

    test('parseMapList 兼容 List / 脏数据', () {
      expect(parseMapList(<dynamic>[
        <String, dynamic>{'a': 1},
        <String, dynamic>{'b': 2},
      ]), hasLength(2));
      expect(parseMapList(null), isEmpty);
      expect(parseMapList(<String, dynamic>{'spaces': <dynamic>[]}),
          isEmpty);
      expect(parseMapList(<dynamic>[
        <String, dynamic>{'a': 1},
        7,
      ]), hasLength(1));
    });

    test('normalizeAdvancedConfig 完整解析与非 Map 兜底', () {
      final r = normalizeAdvancedConfig(<String, dynamic>{
        'ok': true,
        'transformers': <String, dynamic>{
          'rules': <dynamic>[
            <String, dynamic>{'type': 'trim', 'enabled': false},
          ],
        },
        'render_config': <String, dynamic>{
          'strip_think': true,
          'max_chars': 100,
        },
        'tool_runtime': <String, dynamic>{
          'pre_hooks': <dynamic>['a', 'b'],
          'per_tool': <String, dynamic>{'terminal': 'allow'},
        },
        'memory_spaces': <String, dynamic>{
          'spaces': <dynamic>[
            <String, dynamic>{'name': 'main'},
          ],
        },
      });
      expect(r['ok'], isTrue);
      expect(r['transformers'], hasLength(1));
      expect((r['render_config'] as Map)['strip_think'], isTrue);
      expect((r['tool_runtime'] as Map)['pre_hooks'],
          <String>['a', 'b']);
      expect(r['memory_spaces'], hasLength(1));

      final empty = normalizeAdvancedConfig(null);
      expect(empty['ok'], isFalse);
      expect(empty['transformers'], isEmpty);
      expect(empty['render_config'], isEmpty);
      expect(empty['tool_runtime'], isEmpty);
      expect(empty['memory_spaces'], isEmpty);
    });

    test('applyLocalPreview 基本规则生效', () {
      expect(
          applyLocalPreview('  hi  ', <Map<String, dynamic>>[
            <String, dynamic>{'type': 'trim', 'enabled': true},
          ]),
          'hi');
      expect(
          applyLocalPreview('<think>secret</think>ok',
              <Map<String, dynamic>>[
                <String, dynamic>{
                  'type': 'strip_think',
                  'enabled': true,
                },
              ]),
          'ok');
      expect(
          applyLocalPreview('a1b2', <Map<String, dynamic>>[
            <String, dynamic>{
              'type': 'regex',
              'pattern': r'\d',
              'replacement': '#',
              'enabled': true,
            },
          ]),
          'a#b#');
      expect(
          applyLocalPreview('Hello {{name}}', <Map<String, dynamic>>[
            <String, dynamic>{
              'type': 'template',
              'vars': 'name=World',
              'enabled': true,
            },
          ]),
          'Hello World');
      expect(
          applyLocalPreview('body', <Map<String, dynamic>>[
            <String, dynamic>{
              'type': 'doc_to_prompt',
              'documents': 'DOC',
              'enabled': true,
            },
          ]),
          'DOC\n\nbody');
    });

    test('applyLocalPreview 边界：禁用 / 非法正则 / 空规则 / 顺序叠加', () {
      expect(
          applyLocalPreview('  hi  ', <Map<String, dynamic>>[
            <String, dynamic>{'type': 'trim', 'enabled': false},
          ]),
          '  hi  ');
      final bad = <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'regex',
          'pattern': '[',
          'replacement': 'x',
          'enabled': true,
        },
      ];
      expect(() => applyLocalPreview('abc', bad), returnsNormally);
      expect(applyLocalPreview('abc', bad), 'abc');
      expect(
          applyLocalPreview('abc', <Map<String, dynamic>>[
            <String, dynamic>{'type': 'mystery', 'enabled': true},
          ]),
          'abc');
      expect(applyLocalPreview('abc', <Map<String, dynamic>>[]), 'abc');
      expect(
          applyLocalPreview('  <think>x</think>  ', <Map<String, dynamic>>[
            <String, dynamic>{'type': 'strip_think', 'enabled': true},
            <String, dynamic>{'type': 'trim', 'enabled': true},
          ]),
          '');
    });

    test('displayValue 处理 scalar / List / Map / null', () {
      expect(displayValue(null), '');
      expect(displayValue('x'), 'x');
      expect(displayValue(42), '42');
      expect(displayValue(<dynamic>['a', 'b']), 'a\nb');
      expect(displayValue(<String, dynamic>{'k': 'v', 'n': 2}),
          'k: v\nn: 2');
      expect(displayValue(<dynamic>[
        <String, dynamic>{'a': 1},
        'b',
      ]), 'a: 1\nb');
    });
  });

  group('widget 与 const 构造', () {
    test('AdvancedScreen 为 StatefulWidget 且支持 const 构造', () {
      const w = AdvancedScreen();
      expect(w, isA<StatefulWidget>());
      expect(w.key, isNull);
    });

    testWidgets('AdvancedScreen 可 pump 且不崩', (tester) async {
      // 后端未连接时 initState 的并发拉取会立即抛 BackendNotConnected，
      // 进入错误视图，绝不触发真实网络；用 takeException 断言无未捕获异常。
      await tester.pumpWidget(const MaterialApp(home: AdvancedScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(find.byType(AdvancedScreen), findsOneWidget);
    });
  });

  group('既有字典不回归', () {
    test('extrasTr / mcpStrings / koStrings 仍完整', () {
      expect(extrasTr('extras_title', 'zh'), '扩展功能');
      expect(extrasStrings.containsKey('fr'), isTrue);
      expect(mcpStrings['zh']!['mcp_title'], 'MCP 配置');
      expect(koStrings['设置'], '설정');
    });
  });
}

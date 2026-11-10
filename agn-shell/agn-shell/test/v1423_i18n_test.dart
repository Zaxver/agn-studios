/// v1.4.23 第 3 期多语言回归：5 语 tr / 回退链 / trParams / zh-en-ja 不回归。
/// 纯 Dart 逻辑测试（无 widget、无 Flutter binding）。
///
/// v1.4.28 维护说明：koStrings / zhHantStrings 由「渐进补全 168 条」升级为主字典
/// 全量 918 条。原 3 个依赖「字典仅 120~200 条 / 某些主字典 key 未覆盖需回退」的
/// 断言已随产品决策失效，本版更新为新事实（全量覆盖 + 真译文命中）；回退链鲁棒性
/// 改由「真正不存在的 key」用例继续保证。全量译文质量由
/// test/v1428_i18n_full_test.dart 单独严格校验（韩文字符 / 繁体特征字 / tr 行为）。
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/l10n/app_strings.dart';
import 'package:agn_app/l10n/app_strings_extra.dart';

void main() {
  // AgnStrings.locale 是全局静态，每个用例结束后复位，避免互相污染。
  tearDown(() {
    AgnStrings.locale = 'zh';
  });

  const locales = ['zh', 'en', 'ja', 'ko', 'zh_hant'];

  group('5 种 locale 的 tr 返回', () {
    test('zh 返回中文原文', () {
      AgnStrings.locale = 'zh';
      expect(tr('设置'), '设置');
      expect(tr('保存'), '保存');
    });

    test('en 返回英文', () {
      AgnStrings.locale = 'en';
      expect(tr('设置'), 'Settings');
      expect(tr('保存'), 'Save');
    });

    test('ja 返回日文', () {
      AgnStrings.locale = 'ja';
      expect(tr('设置'), '設定');
      expect(tr('删除'), '削除');
    });

    test('ko 命中核心词条返回韩语', () {
      AgnStrings.locale = 'ko';
      expect(tr('设置'), '설정');
      expect(tr('保存'), '저장');
      expect(tr('语言'), '언어');
    });

    test('zh_hant 命中核心词条返回繁中', () {
      AgnStrings.locale = 'zh_hant';
      expect(tr('设置'), '設定');
      expect(tr('保存'), '儲存');
      expect(tr('语言'), '語言');
    });
  });

  group('未知 key 与回退链（不抛异常、不空白）', () {
    const unknown = '这是一个完全不存在的测试键XYZ_不会进字典';

    test('未知 key 在 5 种 locale 下原样返回', () {
      for (final l in locales) {
        AgnStrings.locale = l;
        expect(tr(unknown), unknown, reason: 'locale=$l');
      }
    });

    test('全量字典后主字典长 key 在 ko 下命中韩语译文（v1.4.28）', () {
      // v1.4.23 时此长串仅在 _en/_ja 主字典、koStrings 未覆盖 → 回退 ja；
      // v1.4.28 起 koStrings 覆盖主字典全量，此 key 已收录真韩语译文（含韩文）。
      const key =
          'AGN Studios Terminal — 后端未连接：命令无法执行，请到「设置 → 后端」检查';
      expect(koStrings.containsKey(key), isTrue);
      AgnStrings.locale = 'ko';
      final koResult = tr(key);
      expect(koResult.trim(), isNotEmpty);
      expect(koResult, isNot(key), reason: '不应回落简体中文原文');
      expect(RegExp(r'[\uAC00-\uD7A3]').hasMatch(koResult), isTrue,
          reason: '应含韩文字符而非 ja/中文照抄');
    });

    test('ko 完全未知 key → 回落中文原文', () {
      expect(koStrings.containsKey(unknown), isFalse);
      AgnStrings.locale = 'ko';
      expect(tr(unknown), unknown);
    });

    test('全量字典后主字典长 key 在 zh_hant 下命中繁体（v1.4.28）', () {
      // v1.4.23 时此长串未覆盖 → 回落简体；v1.4.28 全量后返回繁体译文。
      const key =
          'AGN Studios Terminal — 后端未连接：命令无法执行，请到「设置 → 后端」检查';
      expect(zhHantStrings.containsKey(key), isTrue);
      AgnStrings.locale = 'zh_hant';
      final r = tr(key);
      expect(r.trim(), isNotEmpty);
      expect(r, isNot(key), reason: '不应回落简体中文原文');
      expect(RegExp(r'[後連無執請設檢]').hasMatch(r), isTrue,
          reason: '应含繁体特征字');
    });

    test('en / ja 字典缺失 key 回退中文原文', () {
      const missing = '这个键在 en 与 ja 字典里都不存在_qwerty';
      AgnStrings.locale = 'en';
      expect(tr(missing), missing);
      AgnStrings.locale = 'ja';
      expect(tr(missing), missing);
    });
  });

  group('trParams 参数替换', () {
    test('5 种 locale 下 {p0} 均被替换且无残留', () {
      for (final l in locales) {
        AgnStrings.locale = l;
        final s = trParams('已添加 {p0} 个 Key', {'p0': 3});
        expect(s, contains('3'), reason: 'locale=$l');
        expect(s, isNot(contains('{p0}')), reason: 'locale=$l');
      }
    });

    test('多参数 {p0}~{p3} 全部替换（5 语）', () {
      const tpl = 'Key 池：可用 {p0} · 冷却 {p1} · 异常 {p2}（共 {p3}）';
      for (final l in locales) {
        AgnStrings.locale = l;
        final s = trParams(tpl, {'p0': 1, 'p1': 2, 'p2': 0, 'p3': 5});
        expect(s, contains('1'), reason: 'locale=$l');
        expect(s, contains('2'), reason: 'locale=$l');
        expect(s, contains('0'), reason: 'locale=$l');
        expect(s, contains('5'), reason: 'locale=$l');
        expect(s.contains(RegExp(r'\{p\d\}')), isFalse, reason: 'locale=$l');
      }
    });

    test('null 参数替换为空、非 String 参数走 toString', () {
      AgnStrings.locale = 'ko';
      expect(trParams('保存失败: {p0}', {'p0': null}), '저장 실패: ');
      AgnStrings.locale = 'en';
      expect(trParams('下载中 {p0}%', {'p0': 42}), 'Downloading 42%');
    });
  });

  group('zh / en / ja 三种现有语言行为不回归', () {
    test('zh 抽样 key 保持中文原文', () {
      AgnStrings.locale = 'zh';
      for (final k in [
        '设置', '语言', '主题和外观', '保存', '取消', '删除', '后端', '记忆库'
      ]) {
        expect(tr(k), k, reason: k);
      }
    });

    test('en 抽样 key 保持既有英文翻译', () {
      AgnStrings.locale = 'en';
      const pairs = {
        '设置': 'Settings',
        '语言': 'Language',
        '保存': 'Save',
        '取消': 'Cancel',
        '新建': 'New',
        '删除': 'Delete',
        '确定': 'OK',
        '后端': 'Backend',
        '已保存': 'Saved',
        '模型设置': 'Model Settings',
      };
      pairs.forEach((k, v) => expect(tr(k), v, reason: k));
    });

    test('ja 抽样 key 保持既有日文翻译', () {
      AgnStrings.locale = 'ja';
      const pairs = {
        '设置': '設定',
        '语言': '言語',
        '删除': '削除',
        '取消': 'キャンセル',
        '后端': 'バックエンド',
        '复制': 'コピー',
        '已保存': '保存しました',
        '新建': '新規作成',
        '添加': '追加',
        '确定': '確定',
      };
      pairs.forEach((k, v) => expect(tr(k), v, reason: k));
    });

    test('en / ja 的 trParams 仍按原字典模板替换', () {
      AgnStrings.locale = 'en';
      expect(trParams('已添加 {p0} 个 Key', {'p0': 7}), 'Added 7 keys');
      AgnStrings.locale = 'ja';
      final ja = trParams('已添加 {p0} 个 Key', {'p0': 7});
      expect(ja, contains('7'));
      expect(ja, isNot(contains('{p0}')));
    });
  });

  group('新语言字典覆盖（v1.4.28 全量）', () {
    test('koStrings / zhHantStrings 覆盖主字典全量（≥900 条且 key 集合一致）', () {
      // v1.4.23 渐进补全为 120~200 条；v1.4.28 起补齐到主字典全量（918 条）。
      expect(koStrings.length, greaterThanOrEqualTo(900),
          reason: 'koStrings.length=${koStrings.length}');
      expect(zhHantStrings.length, koStrings.length);
      expect(koStrings.keys.toSet(), zhHantStrings.keys.toSet());
    });

    test('核心词条在 5 语下均非空命中（抽样）', () {
      for (final k in [
        '设置', '保存', '取消', '确定', '删除', '语言', '后端', '已保存'
      ]) {
        for (final l in locales) {
          AgnStrings.locale = l;
          expect(tr(k).trim(), isNotEmpty, reason: 'key=$k locale=$l');
        }
      }
      // 新语言核心词条确实是本地化后的文本（非中文原文硬塞）。
      AgnStrings.locale = 'ko';
      expect(tr('保存'), isNot('保存'));
      AgnStrings.locale = 'zh_hant';
      expect(tr('保存'), isNot('保存'));
    });
  });
}

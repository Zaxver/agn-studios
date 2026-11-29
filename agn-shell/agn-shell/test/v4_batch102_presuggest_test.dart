// v4 需求清单六章（第一百零二批）：chat 模式三预设回答前端纯逻辑回归。
//
// 覆盖：
// U1) parseSuggestChips —— 合法事件 / items 缺失 / 非字符串 / 超长截断 /
//     条数上限 / 去重 / 引号与空白归一
// U2) suggestEventForConv —— 会话隔离（无 id / 当前无会话 / 匹配 / 不匹配）
// U3) shouldShowSuggestChips —— code 模式 / 生成中 / 空列表门禁
// U4) composeInputAfterChipTap —— 空输入覆盖 / 已有内容追加 / 空白输入
// U5) shouldClearSuggestChips —— 发送 / 切会话 / 手改输入 / code 模式
// U6) l10n 词条（建议回复）多语言命中
//
// 纯 Dart 逻辑测试（无 widget、无 Flutter binding）。
library;
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/suggest_replies_ui.dart';
import 'package:agn_app/l10n/app_strings.dart';

void main() {
  // ───────────── U1. parseSuggestChips ─────────────
  group('U1 parseSuggestChips 事件解析', () {
    test('U1a 合法事件 → 3 条', () {
      expect(
        parseSuggestChips({
          'type': 'suggest_replies',
          'conversation_id': 'c1',
          'items': ['好的我试试', '能再详细说说吗', '明白了谢谢'],
        }),
        ['好的我试试', '能再详细说说吗', '明白了谢谢'],
      );
    });

    test('U1b items 缺失 / 非 List → 空（不伪造 chip）', () {
      expect(parseSuggestChips({'type': 'suggest_replies'}), isEmpty);
      expect(parseSuggestChips({'items': 'not-a-list'}), isEmpty);
      expect(parseSuggestChips({'items': 42}), isEmpty);
      expect(parseSuggestChips(const {}), isEmpty);
      expect(parseSuggestChips({'items': <dynamic>[]}), isEmpty);
    });

    test('U1c 非字符串元素丢弃、空白丢弃', () {
      expect(
        parseSuggestChips({
          'items': ['有效', 1, {'a': 1}, null, '  ', '也有效'],
        }),
        ['有效', '也有效'],
      );
    });

    test('U1d 超长条目按 20 字截断（runes）', () {
      final long = '这' * 40;
      final r = parseSuggestChips({
        'items': [long],
      });
      expect(r.single.runes.length, kSuggestChipMaxChars);
      expect(r.single, '这' * kSuggestChipMaxChars);
    });

    test('U1e 超过 3 条只取前 3 条 + 去重保序', () {
      expect(
        parseSuggestChips({
          'items': ['1号', '2号', '3号', '4号'],
        }),
        ['1号', '2号', '3号'],
      );
      expect(
        parseSuggestChips({
          'items': ['重复', '重复', '唯一', '唯一2'],
        }),
        ['重复', '唯一', '唯一2'],
      );
    });

    test('U1f 引号包裹与多余空白归一', () {
      expect(
        parseSuggestChips({
          'items': ['“带引号的”', '  多  空格  '],
        }),
        ['带引号的', '多 空格'],
      );
    });

    test('U1g 常量契约', () {
      expect(kSuggestChipMaxChars, 20);
      expect(kSuggestChipMaxCount, 3);
      expect(kSuggestRepliesEventType, 'suggest_replies');
    });
  });

  // ───────────── U2. suggestEventForConv ─────────────
  group('U2 suggestEventForConv 会话隔离', () {
    test('U2a 事件无 conversation_id → 属于当前（旧后端不拦）', () {
      expect(suggestEventForConv({'items': []}, 'c1'), isTrue);
      expect(suggestEventForConv({'conversation_id': ''}, 'c1'), isTrue);
    });

    test('U2b 当前无会话 → 不拦', () {
      expect(
        suggestEventForConv({'conversation_id': 'c9'}, null),
        isTrue,
      );
      expect(suggestEventForConv({'conversation_id': 'c9'}, ''), isTrue);
    });

    test('U2c id 匹配 → true；不匹配 → false', () {
      expect(
        suggestEventForConv({'conversation_id': 'c1'}, 'c1'),
        isTrue,
      );
      expect(
        suggestEventForConv({'conversation_id': 'c2'}, 'c1'),
        isFalse,
      );
    });
  });

  // ───────────── U3. shouldShowSuggestChips ─────────────
  group('U3 shouldShowSuggestChips 显示门禁', () {
    test('U3a 正常 chat 非生成中有条目 → true', () {
      expect(
        shouldShowSuggestChips(chips: ['a'], codeMode: false),
        isTrue,
      );
    });

    test('U3b code 模式 → false（规格：code 模式不显示）', () {
      expect(
        shouldShowSuggestChips(chips: ['a'], codeMode: true),
        isFalse,
      );
    });

    test('U3c 生成中 → false', () {
      expect(
        shouldShowSuggestChips(
            chips: ['a'], codeMode: false, sending: true),
        isFalse,
      );
    });

    test('U3d 空列表 → false', () {
      expect(
        shouldShowSuggestChips(chips: const [], codeMode: false),
        isFalse,
      );
    });
  });

  // ───────────── U4. composeInputAfterChipTap ─────────────
  group('U4 composeInputAfterChipTap 点击填入决策', () {
    test('U4a 输入框为空 → 直接填入（不覆盖成多余换行）', () {
      expect(composeInputAfterChipTap('', '建议文本'), '建议文本');
      expect(composeInputAfterChipTap('   ', '建议文本'), '建议文本');
    });

    test('U4b 输入框已有内容 → 换行追加，绝不覆盖用户正在写的东西', () {
      expect(
        composeInputAfterChipTap('我刚写到一半', '建议文本'),
        '我刚写到一半\n建议文本',
      );
    });

    test('U4c 已有内容以换行结尾 → 不再重复加换行', () {
      expect(
        composeInputAfterChipTap('已有内容\n', '建议文本'),
        '已有内容\n建议文本',
      );
    });

    test('U4d 空 chip / 空白 chip → 输入框原样不变', () {
      expect(composeInputAfterChipTap('原内容', ''), '原内容');
      expect(composeInputAfterChipTap('原内容', '   '), '原内容');
      expect(composeInputAfterChipTap('', ''), '');
    });

    test('U4e chip 首尾空白被裁掉', () {
      expect(composeInputAfterChipTap('', '  建议  '), '建议');
    });
  });

  // ───────────── U5. shouldClearSuggestChips ─────────────
  group('U5 shouldClearSuggestChips 清除时机', () {
    test('U5a 无任何触发 → 不清', () {
      expect(shouldClearSuggestChips(), isFalse);
    });

    test('U5b 发送新消息 → 清', () {
      expect(shouldClearSuggestChips(sending: true), isTrue);
    });

    test('U5c 切换会话 → 清', () {
      expect(shouldClearSuggestChips(convChanged: true), isTrue);
    });

    test('U5d 用户手动改输入框 → 清', () {
      expect(shouldClearSuggestChips(inputDirty: true), isTrue);
    });

    test('U5e 进入 code 模式 → 清', () {
      expect(shouldClearSuggestChips(codeMode: true), isTrue);
    });

    test('U5f 多条件叠加 → 仍为 true（或语义）', () {
      expect(
        shouldClearSuggestChips(sending: true, convChanged: true),
        isTrue,
      );
    });
  });

  // ───────────── U6. l10n ─────────────
  group('U6 l10n 词条', () {
    tearDown(() {
      AgnStrings.locale = 'zh';
    });

    test('U6a zh / en / ja 三语命中「建议回复」', () {
      AgnStrings.locale = 'zh';
      expect(tr('建议回复'), '建议回复');
      AgnStrings.locale = 'en';
      expect(tr('建议回复'), 'Suggested replies');
      AgnStrings.locale = 'ja';
      expect(tr('建议回复'), '返信候補');
    });

    test('U6b 未翻译的 locale 回退不空白（ko / zh_hant / fr / de / es）', () {
      for (final loc in ['ko', 'zh_hant', 'fr', 'de', 'es']) {
        AgnStrings.locale = loc;
        final v = tr('建议回复');
        expect(v, isNotEmpty, reason: loc);
      }
      // zh_hant 未收录该条目 → 按回退链（zh_hant → zh）显示简体原文
      AgnStrings.locale = 'zh_hant';
      expect(tr('建议回复'), '建议回复');
      // ko 未收录 → 回退链 ko → ja → en → zh 命中日文
      AgnStrings.locale = 'ko';
      expect(tr('建议回复'), '返信候補');
      // fr / de / es 未收录 → 回退链（→ en）命中英文
      for (final loc in ['fr', 'de', 'es']) {
        AgnStrings.locale = loc;
        expect(tr('建议回复'), 'Suggested replies', reason: loc);
      }
    });
  });
}
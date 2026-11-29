// v4 审计批（第 101 批）：chat 模式气泡界面 —— 纯函数回归。
//
// 需求来源：v4 需求清单第六章（chat 模式界面，P1）+ 13-H#10
// （CURSOR / BUBBLE 双样式并入第六章）。
//
// 纯 test() 直测（无 UI / 无网络 / 无 widget，避开 fake-async 挂起坑）：
//   T1) chatModeBubbleStyle 三态：chat→气泡强制 / code→现状 / dual→现状+提示条
//   T2) normalizeChatMode 防御归一：大小写、空白、未知值、null 一律回落 code
//   T3) avatarLabel 首字母提取：空名 / 超长 / 拉丁大写 / rune 边界
//   T4) toolUsageLabel 折叠文案：N=0 / N=1 / N>1 / 负值
//   T5) chat_show_thinking 设置键默认值与容错读取（缺省 false）
//   T6) compactTimestamp 时间戳精简（ISO / HH:mm / 不可识别）
@Timeout(Duration(seconds: 240))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/chat_mode_ui.dart';

void main() {
  group('T1 chatModeBubbleStyle 三态', () {
    test("chat → 强制气泡 + 隐藏思考默认（不需要切换提示条）", () {
      final s = chatModeBubbleStyle('chat');
      expect(s.mode, ChatRenderMode.chat);
      expect(s.forcedBubble, isTrue, reason: 'chat 模式必须强制双气泡');
      expect(s.showSwitchHint, isFalse);
      expect(s.hideThinkingDefault, isTrue);
    });

    test("code → 现状渲染（不强制气泡、无提示条）", () {
      final s = chatModeBubbleStyle('code');
      expect(s.mode, ChatRenderMode.code);
      expect(s.forcedBubble, isFalse, reason: 'code 模式保持既有消息形态');
      expect(s.showSwitchHint, isFalse);
      expect(s.hideThinkingDefault, isFalse);
    });

    test("dual → 现状渲染 + 可切换提示条", () {
      final s = chatModeBubbleStyle('dual');
      expect(s.mode, ChatRenderMode.dual);
      expect(s.forcedBubble, isFalse, reason: 'dual 不改变既有形态，仅加提示');
      expect(s.showSwitchHint, isTrue, reason: 'dual 需要一句可切换提示');
      expect(s.hideThinkingDefault, isFalse);
    });
  });

  group('T2 normalizeChatMode 防御归一', () {
    test('已知三值原样归一', () {
      expect(normalizeChatMode('chat'), ChatRenderMode.chat);
      expect(normalizeChatMode('code'), ChatRenderMode.code);
      expect(normalizeChatMode('dual'), ChatRenderMode.dual);
    });

    test('大小写与首尾空白容错', () {
      expect(normalizeChatMode('  CHAT  '), ChatRenderMode.chat);
      expect(normalizeChatMode('Dual'), ChatRenderMode.dual);
      expect(normalizeChatMode('\tCode\n'), ChatRenderMode.code);
    });

    test('null / 空串 / 未知值 → code（100 批未落地时 mode 为空串）', () {
      expect(normalizeChatMode(null), ChatRenderMode.code);
      expect(normalizeChatMode(''), ChatRenderMode.code);
      expect(normalizeChatMode('   '), ChatRenderMode.code);
      expect(normalizeChatMode('waifu'), ChatRenderMode.code);
      expect(normalizeChatMode('123'), ChatRenderMode.code);
    });

    test('chatModeBubbleStyle 对 null / 空串同样回落 code 形态', () {
      for (final raw in <String?>[null, '', '  ', 'unknown']) {
        final s = chatModeBubbleStyle(raw);
        expect(s.mode, ChatRenderMode.code, reason: 'raw=$raw');
        expect(s.forcedBubble, isFalse, reason: 'raw=$raw 不应改变现有渲染');
        expect(s.showSwitchHint, isFalse, reason: 'raw=$raw');
      }
    });
  });

  group('T3 avatarLabel 首字母提取', () {
    test('空名 / null / 全空白 → 回退 AGN', () {
      expect(avatarLabel(null), 'AGN');
      expect(avatarLabel(''), 'AGN');
      expect(avatarLabel('   '), 'AGN');
      expect(avatarLabel('\n\t'), 'AGN');
    });

    test('自定义回退文案生效', () {
      expect(avatarLabel('', fallback: '?'), '?');
      expect(avatarLabel(null, fallback: 'AI'), 'AI');
    });

    test('普通中文名取首字', () {
      expect(avatarLabel('亚托莉'), '亚');
      expect(avatarLabel('  亚托莉  '), '亚');
    });

    test('拉丁字母转大写', () {
      expect(avatarLabel('claude'), 'C');
      expect(avatarLabel('gpt-5.2'), 'G');
      expect(avatarLabel('Atri'), 'A');
    });

    test('超长名只取前 N 个字符', () {
      const long = '来自深渊的白发少女';
      expect(avatarLabel(long), '来');
      expect(avatarLabel(long, maxChars: 2), '来自');
      expect(avatarLabel(long, maxChars: 3), '来自深');
      // maxChars 超过实际长度 → 全取
      expect(avatarLabel('AB', maxChars: 5), 'AB');
    });

    test('maxChars < 1 兜底为 1（不会返回空串）', () {
      expect(avatarLabel('亚托莉', maxChars: 0), '亚');
      expect(avatarLabel('亚托莉', maxChars: -3), '亚');
    });

    test('代理对（emoji）不被劈成半个字符', () {
      final label = avatarLabel('🤖机器人');
      expect(label.runes.length, 1, reason: '应只取 1 个 rune');
      expect(label, '🤖');
    });
  });

  group('T4 toolUsageLabel 折叠文案', () {
    test('N = 0 → 未使用工具', () {
      expect(toolUsageLabel(0), '未使用工具');
    });

    test('N = 1 → 已使用工具 1 次（单数不多写）', () {
      expect(toolUsageLabel(1), '已使用工具 1 次');
    });

    test('N > 1 → 已使用工具 N 次', () {
      expect(toolUsageLabel(2), '已使用工具 2 次');
      expect(toolUsageLabel(17), '已使用工具 17 次');
    });

    test('负值等异常入参 → 未使用工具（不产出负次数文案）', () {
      expect(toolUsageLabel(-1), '未使用工具');
      expect(toolUsageLabel(-99), '未使用工具');
    });
  });

  group('T5 chat_show_thinking 设置键', () {
    test('键名常量与设置页/渲染层共用一致', () {
      expect(kChatShowThinkingKey, 'chat_show_thinking');
    });

    test('默认值为 false（chat 模式默认不展示思考）', () {
      expect(kChatShowThinkingDefault, isFalse);
    });

    test('配置缺失 / null / 非 Map → 回落 false', () {
      expect(readChatShowThinking(null), isFalse);
      expect(readChatShowThinking(<String, dynamic>{}), isFalse);
      expect(readChatShowThinking({'other_key': true}), isFalse);
    });

    test('bool 值直读', () {
      expect(readChatShowThinking({kChatShowThinkingKey: true}), isTrue);
      expect(readChatShowThinking({kChatShowThinkingKey: false}), isFalse);
    });

    test('num / 字符串容错（后端 JSON 类型漂移不致误判）', () {
      expect(readChatShowThinking({kChatShowThinkingKey: 1}), isTrue);
      expect(readChatShowThinking({kChatShowThinkingKey: 0}), isFalse);
      expect(readChatShowThinking({kChatShowThinkingKey: 'true'}), isTrue);
      expect(readChatShowThinking({kChatShowThinkingKey: ' TRUE '}), isTrue);
      expect(readChatShowThinking({kChatShowThinkingKey: 'on'}), isTrue);
      expect(readChatShowThinking({kChatShowThinkingKey: 'false'}), isFalse);
      expect(readChatShowThinking({kChatShowThinkingKey: 'off'}), isFalse);
    });

    test('不可识别类型 → 回落默认 false（绝不抛异常）', () {
      expect(readChatShowThinking({kChatShowThinkingKey: <String>[]}), isFalse);
      expect(readChatShowThinking({kChatShowThinkingKey: {'a': 1}}), isFalse);
      expect(readChatShowThinking({kChatShowThinkingKey: 'maybe'}), isFalse);
    });
  });

  group('T6 compactTimestamp 时间戳精简', () {
    test('空 / null → 空串（不渲染时间行）', () {
      expect(compactTimestamp(null), '');
      expect(compactTimestamp(''), '');
      expect(compactTimestamp('   '), '');
    });

    test('已是 HH:mm → 原样返回', () {
      expect(compactTimestamp('09:05'), '09:05');
      expect(compactTimestamp('23:59'), '23:59');
    });

    test('ISO8601 → 取时分（补零）', () {
      expect(compactTimestamp('2026-11-29T09:05:33Z'), isNotEmpty);
      final r = compactTimestamp('2026-11-29T07:03:00');
      expect(r, '07:03');
    });

    test('不可识别且长度不足 → 空串', () {
      expect(compactTimestamp('abc'), '');
      expect(compactTimestamp('unknown'), '');
    });

    test('长度足够但非 ISO → 取 [11,16) 段（与既有 _msgTime 同构）', () {
      const raw = '2026-11-29 13:45:00';
      expect(compactTimestamp(raw), '13:45');
    });
  });

  group('T7 dual 提示条文案', () {
    test('文案非空且给出切换入口', () {
      expect(dualSwitchHintText.trim(), isNotEmpty);
      expect(dualSwitchHintText, contains('dual'));
      expect(dualSwitchHintText, contains('主题和外观'));
    });
  });
}

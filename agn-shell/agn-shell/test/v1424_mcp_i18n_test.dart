/// v1.4.24 MCP 配置页回归：词条五语覆盖、stdio 平台提示、查表回退链，
/// 以及主界面新增入口文案的 en/ja 本地化。纯 Dart 逻辑测试，无 widget。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/l10n/app_strings.dart';
import 'package:agn_app/l10n/app_strings_extra.dart';

/// 与 McpScreen.tr 同构的查表实现（回退：当前语言 → en → zh → key）。
String mcpTr(String key) {
  final loc = AgnStrings.locale;
  return mcpStrings[loc]?[key] ??
      mcpStrings['en']?[key] ??
      mcpStrings['zh']?[key] ??
      key;
}

void main() {
  tearDown(() {
    AgnStrings.locale = 'zh';
  });

  const locales = ['zh', 'en', 'ja', 'ko', 'zh_hant'];
  const keys = [
    'mcp_title', 'mcp_add', 'mcp_delete', 'mcp_name', 'mcp_transport',
    'mcp_command', 'mcp_args', 'mcp_url', 'mcp_headers', 'mcp_tools',
    'mcp_enable', 'mcp_stdio_note', 'mcp_retry', 'mcp_empty',
    'mcp_confirm_delete', 'mcp_saved', 'mcp_failed', 'mcp_load_error',
    'mcp_cancel', 'mcp_servers', 'mcp_save', 'mcp_required',
  ];

  group('MCP 词条表', () {
    test('5 种语言全部存在', () {
      for (final loc in locales) {
        expect(mcpStrings.containsKey(loc), isTrue, reason: '缺少语言 $loc');
      }
    });

    test('每种语言都覆盖全部键且无空串', () {
      for (final loc in locales) {
        for (final k in keys) {
          final v = mcpStrings[loc]?[k];
          expect(v, isNotNull, reason: '$loc 缺少 $k');
          expect(v!.trim().isNotEmpty, isTrue, reason: '$loc 的 $k 为空');
        }
      }
    });

    test('stdio 平台提示在每种语言都点明 SSE 替代方案', () {
      for (final loc in locales) {
        final note = mcpStrings[loc]?['mcp_stdio_note'] ?? '';
        expect(note, contains('SSE'), reason: '$loc 的平台提示未给出 SSE 替代方案');
        expect(note, contains('stdio'));
      }
    });

    test('zh / en 的标题是真实翻译而非占位', () {
      expect(mcpStrings['zh']?['mcp_title'], 'MCP 配置');
      expect(mcpStrings['en']?['mcp_title'], 'MCP Settings');
    });
  });

  group('McpScreen 查表回退链', () {
    test('当前语言命中时返回对应文案', () {
      AgnStrings.locale = 'en';
      expect(mcpTr('mcp_title'), 'MCP Settings');
      AgnStrings.locale = 'zh';
      expect(mcpTr('mcp_title'), 'MCP 配置');
    });

    test('未知 key 回退到 key 本身，不抛异常、不空白', () {
      AgnStrings.locale = 'ja';
      expect(mcpTr('mcp_not_exist_xyz'), 'mcp_not_exist_xyz');
    });

    test('未收录语言（回退 en）', () {
      AgnStrings.locale = 'fr';
      expect(mcpTr('mcp_title'), 'MCP Settings');
    });
  });

  group('主界面 MCP 入口文案', () {
    test('tr(MCP 配置) 的 en / ja 已补齐', () {
      AgnStrings.locale = 'en';
      expect(tr('MCP 配置'), 'MCP Settings');
      AgnStrings.locale = 'ja';
      expect(tr('MCP 配置'), 'MCP 設定');
      AgnStrings.locale = 'zh';
      expect(tr('MCP 配置'), 'MCP 配置');
    });
  });
}

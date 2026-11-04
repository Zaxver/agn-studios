// v1.4.1 回归：defaultConfig 嵌套 map 类型必须为 Map<String, dynamic>。
// 根因：`Map<String, dynamic> f() => {'a': {...}}` 的内层字面量在 dynamic
// 上下文推断为 Map<String, Object>，`as Map<String, dynamic>` 在全新安装
// （未走 JSON round-trip）首次聊天时崩（实测：上游失败 type cast）。
import 'dart:io';

import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  test('defaultConfig 所有嵌套 map 均为 Map<String, dynamic>', () {
    final c = Store.defaultConfig();
    void check(Map<String, dynamic> m, String path) {
      for (final e in m.entries) {
        final v = e.value;
        // 仅校验"是 Map 的值"必须可安全 as Map<String, dynamic>；
        // 字符串/数字/列表等标量值不校验。
        if (v is Map) {
          expect(v, isA<Map<String, dynamic>>(),
              reason: '$path[${e.key}] 应为 Map<String, dynamic>');
          check(Map<String, dynamic>.from(v), '$path[${e.key}]');
        }
      }
    }

    check(c, 'config');
  });

  test('gatewayConfig getter 在全新 seed（无 JSON round-trip）下安全', () {
    final dir = Directory.systemTemp.createTempSync('agn-cast-smoke');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    final g = s.gatewayConfig;
    expect(g, isA<Map<String, dynamic>>());
    expect(g['cooldown'], 30);
    // 写回路径（PATCH config merge）也不抛
    g['max_retry'] = 4;
    expect(s.gatewayConfig['max_retry'], 4);
  });

  test('LlmService.buildSystem 在全新 seed 下不抛 cast（注入链读取 config）',
      () {
    final dir = Directory.systemTemp.createTempSync('agn-cast-llm');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    final llm = LlmService(s);
    // buildSystem 触碰 agent/prompts/general/waifu 段（此前全部 as 崩溃点）
    final sys = llm.buildSystem(model: 'any-model');
    expect(sys, isA<String>());
  });
}

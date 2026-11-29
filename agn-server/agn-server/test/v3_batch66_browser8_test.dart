// v3 审计报告不完整#2（第六十六批）：浏览器 Agent 补 8 工具——后端注册面回归。
//
// 验证：
//   T1) 8 个新工具名全部在 kBrowserToolNames（Agent 才拿得到工具）；
//   T2) browserToolSchemas 8 项 schema 声明齐全且 description 非空；
//   T3) v1433_device_tools_test 的 T2/T3 数量断言同步口径：
//       T1 41 不变（新工具全在浏览器族），T3 byName 53 → 61；
//   T4) 必填参数声明（run_code 必填 code、wait_for 必填 condition、
//       fill_form 必填 fields、select_option 必填 selector+value）。
library;
import 'package:agn_server/device_tool_schemas.dart';
import 'package:test/test.dart';

void main() {
  const newTools = <String>[
    'browser_fill_form',
    'browser_select_option',
    'browser_file_upload',
    'browser_run_code',
    'browser_wait_for',
    'browser_resize',
    'browser_network_requests',
    'browser_tabs',
  ];
  group('B66 浏览器补 8 工具注册面', () {
    test('T1 8 个新工具名全部在 kBrowserToolNames', () {
      for (final t in newTools) {
        expect(kBrowserToolNames.contains(t), isTrue,
            reason: '$t 必须已注册（否则 Agent 拿不到工具）');
      }
    });

    test('T2 schema 声明齐全且 description 非空', () {
      final decls = browserToolSchemas()
          .where((d) => newTools.contains(d['function']['name']))
          .toList();
      expect(decls.length, 8, reason: '8 个新工具的 schema 声明必须齐全');
      for (final d in decls) {
        final fn = d['function'] as Map<String, dynamic>;
        expect((fn['description'] as String).isNotEmpty, isTrue,
            reason: '${fn['name']} 描述不能为空');
      }
    });

    test('T3 数量断言口径同步：T1 45（含 A11yKeeper + 92 批语音 2 + 107 批通知 1）、T3 byName 65', () {
      // 与 v1433_device_tools_test.dart 的 T1/T3 断言完全同口径：
      // 8 个新工具全部属于浏览器族（kBrowserToolNames），deviceToolSchemas
      // 总数 41 不变；T3 byName（设备 29 + 浏览器 12→20）53 → 61。
      final s = deviceToolSchemas();
      expect(s.length, 45,
          reason: '41（v3 第六十六批基线，B66 新增全在浏览器族）'
              ' + A11yKeeper 1（v3 第七十五批）+ 语音 2（v4 第九十二批）'
              ' + 通知 1（v4 12-D 第一百零七批）');
      expect(browserToolSchemas().length, 20,
          reason: 'B10 后 12 个 + B66 新增 8 个');
      final byName = <String>{};
      for (final d in [...deviceToolSchemas(), ...browserToolSchemas()]) {
        byName.add((d['function'] as Map<String, dynamic>)['name'] as String);
      }
      expect(byName.length, 65,
          reason: '29 设备 + 20 浏览器（B10 +7、B5 +10、I6 +3、M3 +3、'
              'C1部分 +1、B12 +2、K3 +1、音乐 +6、B66 +8（v3 第六十六批）、'
              'A11yKeeper +1（v3 第七十五批）、语音 +2（v4 第九十二批）、'
              '通知 +1（v4 12-D 第一百零七批））');
      // schemaNames 集合与声明一一对应（无重复注册）
      final browserNames = browserToolSchemas()
          .map((d) => (d['function'] as Map<String, dynamic>)['name'] as String)
          .toSet();
      expect(browserNames.length, 20, reason: '浏览器 20 项工具名无重复');
      expect(browserNames.containsAll(newTools), isTrue);
    });

    test('T4 必填参数声明（run_code/wait_for/fill_form/select_option）', () {
      Map<String, dynamic> declOf(String name) => browserToolSchemas().firstWhere(
          (d) => (d['function'] as Map<String, dynamic>)['name'] == name);
      List requiredOf(String name) =>
          ((declOf(name)['function'] as Map<String, dynamic>)
                  ['parameters'] as Map<String, dynamic>)['required'] as List;
      expect(requiredOf('browser_run_code'), contains('code'));
      expect(requiredOf('browser_wait_for'), contains('condition'));
      expect(requiredOf('browser_fill_form'), contains('fields'));
      expect(requiredOf('browser_select_option'),
          allOf(contains('selector'), contains('value')));
      expect(requiredOf('browser_file_upload'), contains('selector'));
    });
  });
}

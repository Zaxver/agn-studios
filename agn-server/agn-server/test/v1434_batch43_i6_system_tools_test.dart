// v1.4.34 审计 I6（第四十三批）：系统工具测试。
//
// I1：3 个新工具 schema 注册（deviceToolSchemas 含 system_setting_put/get
//     + send_broadcast，required 字段齐备）
// I2：send_broadcast schema 的 extras 参数可选（required 只有 action）
// I3：reservedToolNames / 已注册工具名不与既有工具冲突（含 1427 不重复断言兼容）
library;

import 'package:agn_server/device_tool_schemas.dart';
import 'package:test/test.dart';

void main() {
  final schemas = deviceToolSchemas();
  test('I1 三个新工具 schema 注册', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names, containsAll(
        ['system_setting_put', 'system_setting_get', 'send_broadcast']));
    // required 字段齐备
    final put = schemas
        .firstWhere((s) => s['function']['name'] == 'system_setting_put');
    expect(put['function']['parameters']['required'],
        containsAll(['key', 'value']));
    final get = schemas
        .firstWhere((s) => s['function']['name'] == 'system_setting_get');
    expect(get['function']['parameters']['required'], ['key']);
    final bc = schemas
        .firstWhere((s) => s['function']['name'] == 'send_broadcast');
    expect(bc['function']['parameters']['required'], ['action']);
    // extras 可选（不在 required 里）
    expect(bc['function']['parameters']['required'], isNot(contains('extras')));
  });

  test('I2 工具描述含权限/白名单提示（引导 AI 正确使用）', () {
    final put = schemas
        .firstWhere((s) => s['function']['name'] == 'system_setting_put');
    final desc = put['function']['description'] as String;
    expect(desc.contains('global.'), isTrue, reason: '应说明前缀路由');
    expect(desc.contains('修改系统设置'), isTrue, reason: '应说明权限入口');

    final bc = schemas
        .firstWhere((s) => s['function']['name'] == 'send_broadcast');
    expect((bc['function']['description'] as String).contains('白名单'), isTrue,
        reason: '应说明白名单约束');
  });

  test('I3 工具名不与既有注册冲突（全局唯一）', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names.toSet().length, names.length, reason: 'deviceToolSchemas 内不重复');
    // 与审计批次新名隔离：不撞 secure_get/put、ble_* 等
    expect(names.where((n) => n.startsWith('system_')).length, 2);
    expect(names.where((n) => n == 'send_broadcast').length, 1);
  });
}
// v5 审计 P0-10：预设下拉消费回归。
// 此前 88 批 presets 端点存在但三处建渠道入口全手填，前端零消费。
//
// 验证（纯静态源码断言，无真机依赖——与 78 批先例同款）：
//  T1) agn_api 封装：providerPresets() 拉取 /api/providers/presets，
//      失败返回空列表（如实降级，不伪造数据）；
//  T2) gateway 建渠道对话框消费：presets 非空渲染下拉，
//      选中即填 name/base/proto（setDialog 内填充）；
//  T3) 协议映射：anthropic_messages → anthropic，其余 → openai；
//  T4) 后端端点存在（源码级）：GET /api/providers/presets 返回
//      builtinProviderPresets。
library;

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final api = File('lib/services/agn_api.dart').readAsStringSync();
  final gateway = File('lib/screens/gateway_screen.dart').readAsStringSync();
  // 后端源码：仓库根 = agn-shell/agn-shell 向上两级（../../agn-server）。
  final backendExtras =
      File('../../agn-server/agn-server/lib/api_extras.dart')
          .readAsStringSync();

  test('T1: providerPresets 封装（含空降级）', () {
    expect(api.contains('Future<List<Map<String, dynamic>>> providerPresets()'),
        isTrue);
    expect(api.contains("'/api/providers/presets'"), isTrue);
    expect(api.contains('return const [];'), isTrue,
        reason: '拉取失败必须空列表降级，不伪造预设');
  });

  test('T2: 建渠道对话框消费预设下拉', () {
    expect(gateway.contains('await widget.api.providerPresets()'), isTrue);
    expect(gateway.contains("tr('从预设选择（可选）')"), isTrue);
    expect(gateway.contains('if (presets.isNotEmpty)'), isTrue,
        reason: '空预设不渲染下拉（手填路径零回归）');
    expect(gateway.contains('nameCtrl.text = (p[\'name\'] ?? \'\').toString();'),
        isTrue);
    expect(gateway.contains('urlCtrl.text = (p[\'base\'] ?? \'https://\').toString();'),
        isTrue);
  });

  test('T3: 协议映射（后端规范名 → 对话框两选）', () {
    expect(
        gateway.contains(
            "proto = pr.startsWith('anthropic') ? 'anthropic' : 'openai';"),
        isTrue);
  });

  test('T4: 后端端点源码级存在', () {
    expect(backendExtras.contains("'/api/providers/presets', _getPresets"),
        isTrue);
    expect(
        backendExtras
            .contains('builtinProviderPresets.map((p) => p.toJson()).toList()'),
        isTrue);
  });
}
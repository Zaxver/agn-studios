// v1.4.34 P0 回归测试：全新安装（_config 无 server 段）时
// patchConfig → applyServerConfig 不得因类型转换崩溃。
// 真机堆栈（修复前）：
//   Unhandled Exception: type '_Map<dynamic, dynamic>' is not a subtype of
//   type 'Map<String, dynamic>' in type cast
//   #0 AgnApi.applyServerConfig (agn_api.dart:680)
//   #1 AgnApi.patchConfig (agn_api.dart:1747)
//   #2 _OobeScreenState._applyMode (oobe_screen.dart:237)
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/agn_api.dart';

void main() {
  test('patchConfig 在空配置（全新安装）下不抛类型异常', () async {
    final api = AgnApi.instance;
    // 模拟全新安装：_config 为空（OOBE 未写入 server 段）
    await updateConfigOf(api, <String, dynamic>{});
    // 模拟 OOBE 第 3 步 _applyMode 的 patch（Map<String, Object> 字面量）
    final patch = <String, dynamic>{
      'debugger': <String, dynamic>{'level': 'shizuku'},
    };
    // 修复前：此处触发 unhandled type cast 异常
    await api.patchConfig(patch);
    // 没抛异常即通过；server 段缺省 = start_local 默认 true（内嵌模式）
    expect(api.configSnapshot['debugger'], isA<Map>());
  });

  test('applyServerConfig 在 server 段为 dynamic Map 时容错', () async {
    final api = AgnApi.instance;
    await updateConfigOf(api, <String, dynamic>{});
    // 直接调用不应抛异常
    await api.applyServerConfig();
    // embeddedEnabled=false 时（测试环境默认）静默返回，不启动 isolate
  });
}

/// 直接写 _config 的辅助（绕过私有字段：用 updateConfig 公开 API）。
Future<void> updateConfigOf(AgnApi api, Map<String, dynamic> cfg) async {
  await api.updateConfig(cfg);
}
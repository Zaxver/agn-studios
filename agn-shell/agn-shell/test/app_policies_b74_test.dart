// v3 审计报告 7.6（第七十四批）：应用名单精细权限前端回归。
//
// 纯函数直测 + 通道注入桩（无真机依赖）：
//   F1) normalizeAppPolicies：合法三态保留（allow 也保留用于回显）/
//       非法值剔除 / 空包名剔除 / trim；
//   F2) pushAppPolicies：注入桩验证通道名（agn/a11y）、方法名
//       （setAppPolicies）、参数只含 block/confirm 策略（allow 不下发，
//       Kotlin 侧缺省即 allow）；
//   F3) 桩抛异常 → 如实 {ok:false} 不崩。
library;
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/device_tool_router.dart';

void main() {
  test('F1: normalizeAppPolicies 三态/非法/空包名/trim', () {
    final raw = <String, dynamic>{
      'com.tencent.mm': 'confirm',
      'com.bank.app': 'block',
      'com.normal.app': 'allow',
      'com.bad.app': 'whatever',
      '': 'block',
      '  com.spaced.app  ': 'block',
    };
    final out = DeviceToolExecutor.normalizeAppPolicies(raw);
    expect(out['com.tencent.mm'], 'confirm');
    expect(out['com.bank.app'], 'block');
    expect(out['com.spaced.app'], 'block'); // trim 生效
    // 非法值剔除；空包名剔除；allow 不下发（缺省即 allow）。
    expect(out.containsKey('com.bad.app'), isFalse);
    expect(out.containsKey(''), isFalse);
    expect(out.containsKey('com.normal.app'), isFalse);
    expect(out.length, 3);
  });

  test('F2: pushAppPolicies 通道名/方法名/参数形态（注入桩）', () async {
    String? gotChannel;
    String? gotMethod;
    Map<String, dynamic>? gotArgs;
    final r = await DeviceToolExecutor.pushAppPolicies(<String, dynamic>{
      'com.tencent.mm': 'confirm',
      'com.bank.app': 'block',
      'com.normal.app': 'allow',
    }, channelCall: (channel, method, args) async {
      gotChannel = channel;
      gotMethod = method;
      gotArgs = args;
      return <String, dynamic>{'ok': true, 'count': 2};
    });
    expect(gotChannel, 'agn/a11y');
    expect(gotMethod, 'setAppPolicies');
    final policies = gotArgs!['policies'] as Map<String, dynamic>;
    expect(policies['com.tencent.mm'], 'confirm');
    expect(policies['com.bank.app'], 'block');
    expect(policies.containsKey('com.normal.app'), isFalse);
    expect(r['ok'], isTrue);
    expect((r['count'] as num).toInt(), 2);
  });

  test('F3: 桩抛异常 → 如实 {ok:false} 不上抛', () async {
    final r = await DeviceToolExecutor.pushAppPolicies(<String, dynamic>{
      'com.x': 'block',
    }, channelCall: (channel, method, args) async {
      throw Exception('boom');
    });
    expect(r['ok'], isFalse);
    expect((r['error'] as String).contains('boom'), isTrue);
  });
}
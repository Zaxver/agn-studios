// v1.4.19：冷却超限自愈回归——历史版本巨值 cdUntil / ipLimitedUntil
// （21 亿秒 ≈ 68 年）不再死等，运行期直接恢复/清除。
import 'dart:io';

import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  late Store store;
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('agn-selfheal-test');
    addTearDown(() => dir.deleteSync(recursive: true));
    store = Store(dir.path)..seed();
    // seed 不造 Key——手动添加一个测试 Key
    store.keys.add({
      'kid': 'sk-test-1',
      'realKey': 'sk-test-1',
      'prov': '测试提供商',
      'dname': 'test-key',
      'status': 'available',
      'cdDur': 30,
      'cdUntil': null,
      'fail': 0,
      'ok': 0,
    });
  });

  test('cdUntil 超限（巨值）→ recoverCooledKeys 直接恢复可用', () {
    final k = store.keys.first;
    k['status'] = 'cooling';
    k['cdUntil'] =
        DateTime.now().millisecondsSinceEpoch + 2147483639 * 1000; // 68 年
    k['lastErr'] = '检测到按 IP 限流（同源 Key 同步触发），全提供商冷却 10s';

    final changed = store.recoverCooledKeys();

    expect(changed, isTrue);
    expect(k['status'], 'available');
    expect(k['cdUntil'], isNull);
  });

  test('cdUntil 正常冷却中 → 不误恢复', () {
    final k = store.keys.first;
    k['status'] = 'cooling';
    k['cdUntil'] = DateTime.now().millisecondsSinceEpoch + 8 * 1000; // 8s

    store.recoverCooledKeys();

    expect(k['status'], 'cooling');
    expect(k['cdUntil'], isNotNull);
  });

  test('ipLimitedUntil 超限（巨值）→ isIpLimited 返回 false 并清除', () {
    final prov = store.keys.first['prov'] as String;
    store.ipLimitedUntil[prov] =
        DateTime.now().millisecondsSinceEpoch + 2147483639 * 1000;

    expect(store.isIpLimited(prov), isFalse);
    expect(store.ipLimitedUntil.containsKey(prov), isFalse);
  });

  test('ipLimitedUntil 正常冷却中 → isIpLimited 仍为 true', () {
    final prov = store.keys.first['prov'] as String;
    store.ipLimitedUntil[prov] =
        DateTime.now().millisecondsSinceEpoch + 10 * 1000;

    expect(store.isIpLimited(prov), isTrue);
  });
}

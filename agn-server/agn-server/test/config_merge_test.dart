import 'dart:io';
import 'package:test/test.dart';

import 'package:agn_server/store.dart';

/// v1.4.6 回归：api.dart 的 _mergeInto 旧实现递归时把 base[key] 转成临时
/// 副本合并后丢弃——设置页两层 patch {'section': {key: value}} 的深合并
/// 结果全部丢失，store.config 纹丝不动（"设置不保存也不应用"的真因）。
/// 这里直接复刻旧 bug 与新实现的语义对比，并验证 Store 持久化后重启仍在。
void main() {
  // 旧实现（复刻 bug）：递归进副本，原 map 不变
  void brokenMergeInto(Map<String, dynamic> base, Map<String, dynamic> patch) {
    for (final e in patch.entries) {
      if (e.value is Map && base[e.key] is Map) {
        brokenMergeInto(Map<String, dynamic>.from(base[e.key] as Map),
            Map<String, dynamic>.from(e.value as Map));
      } else {
        base[e.key] = e.value;
      }
    }
  }

  // 新实现（api.dart 修复版）：原地递归 / 副本合并后回写
  void fixedMergeInto(Map<String, dynamic> base, Map<String, dynamic> patch) {
    patch.forEach((k, v) {
      if (v is Map && base[k] is Map) {
        final sub = Map<String, dynamic>.from(base[k] as Map);
        fixedMergeInto(sub, Map<String, dynamic>.from(v));
        base[k] = sub;
      } else {
        base[k] = v;
      }
    });
  }

  test('旧实现对两层 patch 丢失数据（bug 复现）', () {
    final base = <String, dynamic>{
      'agent': {'stream': true, 'system_prompt': 'hi'},
    };
    brokenMergeInto(base, {
      'agent': {'stream': false},
    });
    expect(base['agent']['stream'], true); // 证明旧实现确实不动原值
  });

  test('新实现深合并两层 patch 且保留兄弟字段', () {
    final base = <String, dynamic>{
      'agent': {'stream': true, 'system_prompt': 'hi'},
    };
    fixedMergeInto(base, {
      'agent': {'stream': false},
    });
    expect(base['agent']['stream'], false);
    expect(base['agent']['system_prompt'], 'hi'); // 兄弟字段不被整段替换
  });

  test('config patch 落盘后新 Store 读取仍在（保存语义）', () async {
    final dir = await Directory.systemTemp.createTemp('agn-merge-t');
    addTearDown(() => dir.delete(recursive: true));
    final s1 = Store(dir.path)..seed();
    s1.config['agent'] ??= <String, dynamic>{};
    (s1.config['agent'] as Map)['stream'] = false;
    (s1.config['agent'] as Map)['system_prompt'] = 'patched';
    s1.flush();
    final s2 = Store(dir.path)..load();
    expect((s2.config['agent'] as Map)['stream'], false);
    expect((s2.config['agent'] as Map)['system_prompt'], 'patched');
  });
}

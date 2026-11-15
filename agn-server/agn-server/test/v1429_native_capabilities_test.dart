// v1.4.29 后端原生能力矩阵单测（子任务 3 独占）。
// 只 import native_capabilities.dart 自身，不依赖主 agent 并行改动的其它 lib。
// 运行：dart test test/v1429_native_capabilities_test.dart -r compact
import 'package:agn_server/native_capabilities.dart';
import 'package:test/test.dart';

/// 契约 §四：18 个 id，严格顺序。
const List<String> kExpectedIds = <String>[
  'proot_exec',
  'a11y_automation',
  'media_projection',
  'local_inference',
  'media_generation_silent',
  'browser_agent',
  'visual_workflow',
  'storage_migration',
  'shizuku_adb',
  'overlay_window',
  'tasker_intent',
  'native_tool_family',
  'saf_filesystem',
  'foreground_service',
  'js_runtime',
  'pty_multi_session',
  'widget_assistant',
  'mcp_stdio',
];

/// 契约 §四：11 个 Rust op（去重全集）。
const Set<String> kExpectedRustOps = <String>{
  'a11y.tree.flatten',
  'a11y.tree.find',
  'screen.frame.rle',
  'screen.frame.diff',
  'pty.ansi.strip',
  'pty.line.feed',
  'workflow.dag.topo',
  'workflow.dag.validate',
  'store.patch.merge',
  'proot.cmd.check',
  'gguf.header.parse',
};

/// 契约 §四：10 个 Kotlin 平台通道方法名。
const Set<String> kExpectedChannelMethods = <String>{
  'probeAll',
  'openAccessibilitySettings',
  'openNotificationAccessSettings',
  'openUsageAccessSettings',
  'openBatterySettings',
  'openOverlaySettings',
  'openDeveloperOptions',
  'pickDocumentTree',
  'requestPermission',
  'deviceInfo',
  // v1.4.33 P0-1：Kotlin 真通道方法（3 项状态升级为 skeleton 的依据）。
  'getFlatTree',
  'captureScreen',
  'evalOneShot',
};

const Map<NativeCapabilityStatus, String> kStatusStrings =
    <NativeCapabilityStatus, String>{
  NativeCapabilityStatus.primitiveReady: 'primitive_ready',
  NativeCapabilityStatus.skeleton: 'skeleton',
  NativeCapabilityStatus.needsPermission: 'needs_permission',
  NativeCapabilityStatus.needsDevice: 'needs_device',
};

/// 从 validateProbeResult 结果里取出归一化 probes。
List<Map<String, dynamic>> probesOf(Map<String, dynamic> result) =>
    (result['probes'] as List).cast<Map<String, dynamic>>();

void main() {
  group('矩阵完整性', () {
    test('1. kNativeCapabilities 恰好 18 项', () {
      expect(kNativeCapabilities.length, 18);
    });

    test('2. 18 个 id 顺序严格符合契约', () {
      expect(
        kNativeCapabilities.map((c) => c.id).toList(),
        equals(kExpectedIds),
      );
    });

    test('3. 所有 id 唯一', () {
      final ids = kNativeCapabilities.map((c) => c.id).toList();
      expect(ids.toSet().length, 18);
    });

    test('4. group 取值仅 P1 / B', () {
      for (final c in kNativeCapabilities) {
        expect(<String>{'P1', 'B'}.contains(c.group), isTrue,
            reason: '${c.id} 的 group=${c.group} 非法');
        expect(c.id, isNotEmpty);
        expect(c.title, isNotEmpty);
        expect(c.notes, isNotEmpty);
      }
    });

    test('5. 分组计数 P1=8 / B=10', () {
      expect(capabilitiesByGroup('P1').length, 8);
      expect(capabilitiesByGroup('B').length, 10);
      expect(capabilitiesByGroup('P1').length +
              capabilitiesByGroup('B').length,
          18);
    });
  });

  group('状态分布与诚实性', () {
    test('6. v1.4.33 状态分布 primitive_ready=6 / skeleton=11 / '
        'needs_permission=0 / needs_device=1', () {
      // a11y_automation / media_projection / js_runtime 已从「仅原语 / 占位」
      // 升级为 skeleton（Kotlin 真通道 + Dart 路由已接线），但仍非完成态。
      final byStatus =
          capabilitySummary()['by_status'] as Map<String, int>;
      expect(byStatus['primitive_ready'], 6);
      expect(byStatus['skeleton'], 11);
      expect(byStatus['needs_permission'], 0);
      expect(byStatus['needs_device'], 1);
      // 四个键都显式存在
      expect(byStatus.keys.toSet(), equals(kNativeCapabilityStatusStrings.toSet()));
    });

    test('7. 无任何「已完成/已实现」状态字符串', () {
      const forbidden = <String>{
        'done',
        'implemented',
        'complete',
        'completed',
        'finished',
        'ok_done',
      };
      for (final s in kNativeCapabilityStatusStrings) {
        expect(forbidden.contains(s), isFalse, reason: '出现完成态字符串 $s');
      }
      for (final c in kNativeCapabilities) {
        expect(forbidden.contains(c.toJson()['status']), isFalse,
            reason: '${c.id} 状态被标为完成态');
      }
    });

    test('8. 所有 18 项 needsDevice == true', () {
      for (final c in kNativeCapabilities) {
        expect(c.needsDevice, isTrue, reason: '${c.id} 未标记需真机');
      }
      expect(kNativeCapabilities.every((c) => c.needsDevice), isTrue);
    });

    test('9. primitiveReady 恰 6 项、id 精确、均带 rustOps', () {
      final ready = kNativeCapabilities
          .where((c) => c.status == NativeCapabilityStatus.primitiveReady)
          .toList();
      expect(ready.length, 6);
      expect(ready.map((c) => c.id).toSet(), equals(<String>{
        'proot_exec',
        'local_inference',
        'visual_workflow',
        'storage_migration',
        'pty_multi_session',
        'mcp_stdio',
      }));
      for (final c in ready) {
        expect(c.rustOps, isNotEmpty, reason: '${c.id} 缺 rustOps 依据');
      }
    });

    test('10. skeleton 恰 11 项、id 精确、均带 channelMethods', () {
      final skeleton = kNativeCapabilities
          .where((c) => c.status == NativeCapabilityStatus.skeleton)
          .toList();
      expect(skeleton.length, 11);
      expect(skeleton.map((c) => c.id).toSet(), equals(<String>{
        'browser_agent',
        'shizuku_adb',
        'overlay_window',
        'tasker_intent',
        'native_tool_family',
        'saf_filesystem',
        'foreground_service',
        'widget_assistant',
        'a11y_automation',
        'media_projection',
        'js_runtime',
      }));
      for (final c in skeleton) {
        expect(c.channelMethods, isNotEmpty,
            reason: '${c.id} 缺 channelMethods 依据');
      }
    });

    test('11. needsDevice 状态恰 1 项：media_generation_silent', () {
      final nd = kNativeCapabilities
          .where((c) => c.status == NativeCapabilityStatus.needsDevice)
          .map((c) => c.id)
          .toList();
      expect(nd.length, 1);
      expect(nd.toSet(), equals(<String>{'media_generation_silent'}));
    });

    test('12. implemented_on_device 默认 0（非写死，未登记证据时如实为 0）', () {
      // v1.4.33 P0-1：默认无真机证据 → 0；真回填后按 ledger 计数变化，
      // 由 v1433_capability_wiring_test.dart 覆盖，本测试钉死默认值。
      expect(capabilitySummary()['implemented_on_device'], 0);
      expect(isHonestMatrix(), isTrue);
    });

    test('13. summary 携带契约免责声明且文案正确', () {
      final d = capabilitySummary()['disclaimer'];
      expect(d, isA<String>());
      expect(d, kHonestMatrixDisclaimer);
      expect(d, contains('Rust 可验证原语'));
      expect(d, contains('真机'));
      expect(d, contains('未冒充完成'));
    });

    test('14. summary 结构键齐全且类型正确', () {
      final s = capabilitySummary();
      expect(s['total'], 18);
      expect(s['by_status'], isA<Map<String, int>>());
      expect(s['by_group'], isA<Map<String, int>>());
      final byGroup = s['by_group'] as Map<String, int>;
      expect(byGroup['P1'], 8);
      expect(byGroup['B'], 10);
      expect(s['implemented_on_device'], isA<int>());
      expect(s['disclaimer'], isA<String>());
    });

    test('15. isHonestMatrix() 为 true', () {
      expect(isHonestMatrix(), isTrue);
    });
  });

  group('全集汇总', () {
    test('16. allRustOps() 恰好 11 个且与 Rust OPS 全集一致', () {
      final ops = allRustOps();
      expect(ops.length, 11);
      expect(ops.toSet(), equals(kExpectedRustOps));
    });

    test('17. allRustOps() 无重复', () {
      final ops = allRustOps();
      expect(ops.toSet().length, ops.length);
    });

    test('18. allChannelMethods() 包含契约 10 个 + v1.4.33 真通道 3 个', () {
      final methods = allChannelMethods();
      expect(methods.toSet(), equals(kExpectedChannelMethods));
      expect(methods.length, 13);
    });

    test('19. allChannelMethods() 无重复', () {
      final methods = allChannelMethods();
      expect(methods.toSet().length, methods.length);
    });

    test('20. 每项 rustOps / channelMethods 均出现在对应全集中', () {
      final ops = allRustOps().toSet();
      final methods = allChannelMethods().toSet();
      for (final c in kNativeCapabilities) {
        for (final op in c.rustOps) {
          expect(ops.contains(op), isTrue, reason: '${c.id} 的 $op 未进全集');
        }
        for (final m in c.channelMethods) {
          expect(methods.contains(m), isTrue,
              reason: '${c.id} 的 $m 未进全集');
        }
      }
    });
  });

  group('查询与序列化', () {
    test('21. findCapability 命中返回正确对象', () {
      final c = findCapability('a11y_automation');
      expect(c, isNotNull);
      expect(c!.id, 'a11y_automation');
      expect(c.group, 'P1');
      // v1.4.33 P0-1：Kotlin 通道 + Dart 路由已接线 → skeleton（仍非完成态）。
      expect(c.status, NativeCapabilityStatus.skeleton);
      expect(c.channelMethods, contains('getFlatTree'));
      expect(c.rustOps, contains('a11y.tree.flatten'));
    });

    test('22. findCapability 未命中返回 null', () {
      expect(findCapability('not_exist'), isNull);
      expect(findCapability(''), isNull);
      expect(findCapability('PROOT_EXEC'), isNull);
    });

    test('23. capabilitiesByGroup(P1)/(B) 正确、未知组返回空', () {
      final p1 = capabilitiesByGroup('P1');
      final b = capabilitiesByGroup('B');
      expect(p1.every((c) => c.group == 'P1'), isTrue);
      expect(b.every((c) => c.group == 'B'), isTrue);
      expect(p1.map((c) => c.id).toList(), equals(kExpectedIds.sublist(0, 8)));
      expect(b.map((c) => c.id).toList(), equals(kExpectedIds.sublist(8)));
      expect(capabilitiesByGroup('X'), isEmpty);
    });

    test('24. toJson 结构键齐全', () {
      const keys = <String>{
        'id',
        'title',
        'group',
        'status',
        'requiredPermissions',
        'needsDevice',
        'rustOps',
        'channelMethods',
        'notes',
      };
      for (final c in kNativeCapabilities) {
        final j = c.toJson();
        expect(j.keys.toSet(), equals(keys), reason: '${c.id} 的 toJson 键不齐');
        expect(j['id'], c.id);
        expect(j['group'], c.group);
        expect(j['needsDevice'], true);
      }
    });

    test('25. toJson status 字符串映射正确', () {
      for (final c in kNativeCapabilities) {
        expect(c.toJson()['status'], equals(kStatusStrings[c.status]!));
        expect(kNativeCapabilityStatusStrings.contains(c.toJson()['status']),
            isTrue);
      }
    });

    test('26. toJson 字段类型正确（List / bool / String）', () {
      for (final c in kNativeCapabilities) {
        final j = c.toJson();
        expect(j['requiredPermissions'], isA<List<String>>());
        expect(j['rustOps'], isA<List<String>>());
        expect(j['channelMethods'], isA<List<String>>());
        expect(j['needsDevice'], isA<bool>());
        expect(j['status'], isA<String>());
        expect(j['notes'], isA<String>());
      }
    });
  });

  group('validateProbeResult 归一化降级', () {
    test('27. null 降级：ok=false / probes 空 / all_need_device=true / 带 disclaimer',
        () {
      final r = validateProbeResult(null);
      expect(r['ok'], false);
      expect(probesOf(r), isEmpty);
      expect(r['count'], 0);
      expect(r['all_need_device'], true);
      expect(r['disclaimer'], kHonestMatrixDisclaimer);
      expect(r.keys.toSet(),
          equals(<String>{'ok', 'probes', 'count', 'all_need_device', 'disclaimer'}));
    });

    test('28. 空列表降级', () {
      final r = validateProbeResult(<dynamic>[]);
      expect(r['ok'], false);
      expect(probesOf(r), isEmpty);
      expect(r['count'], 0);
      expect(r['all_need_device'], true);
    });

    test('29. 非列表（String / int / 无 probes 的 Map）一律降级', () {
      for (final raw in <dynamic>['abc', 123, true, <String, dynamic>{'x': 1}]) {
        final r = validateProbeResult(raw);
        expect(r['ok'], false, reason: '$raw 不应被认作有效数据');
        expect(probesOf(r), isEmpty);
        expect(r['all_need_device'], true);
      }
    });

    test('30. 伪造 available:true 降级为 available:false + state=needs_device', () {
      final r = validateProbeResult(<dynamic>[
        <String, dynamic>{
          'id': 'overlay',
          'available': true,
          'state': 'granted',
          'detail': '已开启',
        },
      ]);
      final p = probesOf(r).single;
      expect(p['available'], false, reason: '伪造 available 必须降级');
      expect(p['state'], 'needs_device');
      expect(r['all_need_device'], true);
      expect(r['ok'], true);
      expect(r['count'], 1);
    });

    test('31. 非法 state 降级为 needs_device', () {
      final r = validateProbeResult(<dynamic>[
        <String, dynamic>{
          'id': 'x',
          'available': false,
          'state': 'implemented_done',
          'detail': 'fake',
        },
      ]);
      expect(probesOf(r).single['state'], 'needs_device');
      expect(probesOf(r).single['available'], false);
    });

    test('32. 缺字段（空 Map / 非 Map 条目）补 needs_device，绝不补 available:true', () {
      final r = validateProbeResult(<dynamic>[
        <String, dynamic>{},
        42,
        'junk',
        <String, dynamic>{'id': 7, 'detail': null},
      ]);
      final ps = probesOf(r);
      expect(ps.length, 4);
      for (final p in ps) {
        expect(p['available'], false);
        expect(p['state'], 'needs_device');
        expect(p['id'], isA<String>());
        expect(p['detail'], isA<String>());
      }
    });

    test('33. Map 包装 {"probes": [...]} 也能归一化', () {
      final r = validateProbeResult(<String, dynamic>{
        'probes': <dynamic>[
          <String, dynamic>{
            'id': 'battery',
            'available': false,
            'state': 'needs_device',
            'detail': '未忽略',
          },
        ],
      });
      expect(r['ok'], true);
      expect(r['count'], 1);
      expect(probesOf(r).single['state'], 'needs_device');
    });

    test('34. 合法探测项结构正确 + count/ok/all_need_device/disclaimer', () {
      final r = validateProbeResult(<dynamic>[
        <String, dynamic>{
          'id': 'shizuku',
          'available': false,
          'state': 'needs_device',
          'detail': '未安装',
        },
        <String, dynamic>{
          'id': 'overlay',
          'available': false,
          'state': 'needs_device',
          'detail': 'needs_device',
        },
      ]);
      expect(r['ok'], true);
      expect(r['count'], 2);
      expect(r['all_need_device'], true);
      expect(r['disclaimer'], kHonestMatrixDisclaimer);
      expect(probesOf(r).first['id'], 'shizuku');
      expect(probesOf(r).first['detail'], '未安装');
      expect(probesOf(r).first.keys.toSet(),
          equals(<String>{'id', 'available', 'state', 'detail'}));
    });

    test('35. 合法非 needs_device 的 state 被保留，但 available 仍恒为 false', () {
      final r = validateProbeResult(<dynamic>[
        <String, dynamic>{
          'id': 'battery',
          'available': false,
          'state': 'granted',
          'detail': '已忽略电池优化',
        },
      ]);
      final p = probesOf(r).single;
      expect(p['state'], 'granted');
      expect(p['available'], false, reason: '本版仍不认定系统级能力已可用');
      expect(r['all_need_device'], false);
    });

    test('36. 任意输入都不抛异常且 count == probes.length', () {
      final inputs = <dynamic>[
        null,
        0,
        'x',
        <dynamic>[],
        <dynamic>[null, <dynamic>{}, 1, 's'],
        <String, dynamic>{'probes': 'bad'},
        <String, dynamic>{'probes': <dynamic>[null, null, null]},
      ];
      for (final raw in inputs) {
        final r = validateProbeResult(raw);
        expect(r, isA<Map<String, dynamic>>());
        expect(r['count'], probesOf(r).length);
        expect(r['disclaimer'], isA<String>());
      }
    });

    test('37. 输出中绝不出现任何 available:true', () {
      final r = validateProbeResult(<dynamic>[
        <String, dynamic>{'id': 'a', 'available': true, 'state': 'granted'},
        <String, dynamic>{'id': 'b', 'available': true},
        <String, dynamic>{'available': true, 'state': 'denied', 'detail': 'd'},
      ]);
      for (final p in probesOf(r)) {
        expect(p['available'], false);
        expect(p['state'], 'needs_device');
      }
      expect(r['all_need_device'], true);
      expect(r['ok'], true);
    });
  });
}

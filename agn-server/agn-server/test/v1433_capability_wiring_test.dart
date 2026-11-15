// v1.4.33 · P0-1：能力矩阵契约升级回归。
//
// 验证报告点名的两处过时口径被修正，同时全部诚实护栏保留：
//  1) implemented_on_device 不再写死 0 —— 默认 0，收到带合法 source 的
//     真机证据后如实回填；
//  2) isHonestMatrix() 不再断言 == 0 —— 改为校验证据计数自洽；
//  3) 4 种诚实状态 / needsDevice / 免责声明 / validateProbeResult 降级
//     护栏全部保留，静态 status 永不因接线或登记而改变（绝不冒充真机）。
import 'dart:convert';

import 'package:agn_server/api_v1429.dart';
import 'package:agn_server/native_capabilities.dart';
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart' show Router;
import 'package:test/test.dart';

void main() {
  setUp(() => deviceImplementationLedger.clear());
  tearDown(() => deviceImplementationLedger.clear());

  Future<Map<String, dynamic>> callApi(String method, String path,
      [Map<String, dynamic> body = const <String, dynamic>{}]) async {
    final router = Router();
    ApiV1429().register(router);
    final resp = await router.call(Request(
      method,
      Uri.parse('http://localhost$path'),
      body: jsonEncode(body),
    ));
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  group('C. 代码接线清单', () {
    test('C1 5 项接线能力全部存在于矩阵，且状态仍非完成态', () {
      expect(kCodeWiredCapabilities.length, 5);
      for (final id in kCodeWiredCapabilities) {
        final c = findCapability(id);
        expect(c, isNotNull, reason: '$id 不在矩阵里');
        expect(c!.needsDevice, isTrue, reason: '$id 接线后仍需真机');
        expect(
            <String>{
              'primitive_ready',
              'skeleton',
              'needs_permission',
              'needs_device',
            }.contains(c.toJson()['status']),
            isTrue);
      }
    });

    test('C2 接线方法表与清单一一对应，且都是真通道/工具名', () {
      expect(kCodeWiredMethods.keys.toSet(), kCodeWiredCapabilities);
      for (final e in kCodeWiredMethods.entries) {
        expect(e.value, isNotEmpty, reason: e.key);
        for (final m in e.value) {
          expect(m.trim().isNotEmpty, isTrue);
        }
      }
      expect(kCodeWiredMethods['a11y_automation'],
          contains('agn/a11y.gestureClick'));
      expect(kCodeWiredMethods['js_runtime'], contains('agn/quickjs.evalOneShot'));
    });

    test('C3 4 项状态如实升级但仍全需真机', () {
      expect(findCapability('a11y_automation')!.status,
          NativeCapabilityStatus.skeleton);
      expect(findCapability('media_projection')!.status,
          NativeCapabilityStatus.skeleton);
      expect(findCapability('js_runtime')!.status,
          NativeCapabilityStatus.skeleton);
      expect(findCapability('overlay_window')!.status,
          NativeCapabilityStatus.skeleton);
      for (final id in <String>[
        'a11y_automation',
        'media_projection',
        'js_runtime',
        'overlay_window',
      ]) {
        expect(findCapability(id)!.channelMethods, isNotEmpty, reason: id);
      }
    });
  });

  group('L. 真机证据 ledger', () {
    test('L1 默认无证据 → implemented_on_device = 0，矩阵仍诚实', () {
      final s = capabilitySummary();
      expect(s['implemented_on_device'], 0);
      expect(s['code_wired_count'], 5);
      expect(s['code_wired_ids'], isA<List>());
      expect(s['device_evidence'], isEmpty);
      expect(s['disclaimer'], kHonestMatrixDisclaimer);
      expect(isHonestMatrix(), isTrue);
    });

    test('L2 summary 新增键齐全且类型正确', () {
      final s = capabilitySummary();
      for (final k in <String>[
        'total',
        'by_status',
        'by_group',
        'implemented_on_device',
        'code_wired_count',
        'code_wired_ids',
        'device_evidence',
        'disclaimer',
      ]) {
        expect(s.containsKey(k), isTrue, reason: '缺键 $k');
      }
      expect(s['total'], 18);
      expect(s['disclaimer'], isA<String>());
    });

    test('L3 非接线能力 / 非法 source 一律拒绝登记', () {
      expect(deviceImplementationLedger.record('proot_exec',
          source: 'kotlin_channel'), isFalse);
      expect(deviceImplementationLedger.record('a11y_automation',
          source: 'made_up'), isFalse);
      expect(deviceImplementationLedger.record('a11y_automation',
          source: '  '), isFalse);
      expect(deviceImplementationLedger.count, 0);
      expect(capabilitySummary()['implemented_on_device'], 0);
    });

    test('L4 合法证据回填 → 计数与 summary 同步，矩阵仍诚实', () {
      final beforeStatus = findCapability('a11y_automation')!.toJson()['status'];
      final beforeNeedsDevice =
          findCapability('a11y_automation')!.needsDevice;
      expect(deviceImplementationLedger.record('a11y_automation',
          source: 'kotlin_channel', detail: '真机 a11y 通道回传 ok:true'),
          isTrue);
      expect(deviceImplementationLedger.count, 1);
      expect(deviceImplementationLedger.has('a11y_automation'), isTrue);
      final s = capabilitySummary();
      expect(s['implemented_on_device'], 1, reason: '不再写死 0');
      final ev = (s['device_evidence'] as List).single as Map<String, dynamic>;
      expect(ev['id'], 'a11y_automation');
      expect(ev['source'], 'kotlin_channel');
      expect(ev['server_verified'], false, reason: '服务端不冒充校验真伪');
      expect(ev['static_status_changed'], false);
      expect(ev['detail'], contains('真机'));
      expect(isHonestMatrix(), isTrue, reason: '回填后自检仍通过');
      // 静态矩阵状态 / needsDevice 绝不因登记改变
      expect(findCapability('a11y_automation')!.toJson()['status'],
          beforeStatus);
      expect(findCapability('a11y_automation')!.needsDevice, beforeNeedsDevice);
    });

    test('L5 重复登记同一 id 不虚增计数', () {
      deviceImplementationLedger.record('overlay_window',
          source: 'manual_device_test');
      deviceImplementationLedger.record('overlay_window',
          source: 'device_execution');
      expect(deviceImplementationLedger.count, 1);
      expect(capabilitySummary()['implemented_on_device'], 1);
      expect(isHonestMatrix(), isTrue);
    });

    test('L6 revoke / clear 后如实回落 0', () {
      deviceImplementationLedger.record('js_runtime',
          source: 'autotest_handoff');
      deviceImplementationLedger.record('browser_agent',
          source: 'device_execution');
      expect(capabilitySummary()['implemented_on_device'], 2);
      expect(deviceImplementationLedger.revoke('js_runtime'), isTrue);
      expect(capabilitySummary()['implemented_on_device'], 1);
      deviceImplementationLedger.clear();
      expect(capabilitySummary()['implemented_on_device'], 0);
      expect(isHonestMatrix(), isTrue);
    });

    test('L7 登记证据不改变 validateProbeResult 降级护栏', () {
      deviceImplementationLedger.record('js_runtime',
          source: 'kotlin_channel');
      final r = validateProbeResult(<dynamic>[
        <String, dynamic>{
          'id': 'js_runtime',
          'available': true,
          'state': 'granted',
          'detail': '伪造',
        },
      ]);
      final p = (r['probes'] as List).single as Map<String, dynamic>;
      expect(p['available'], false, reason: '伪造 available 仍须降级');
      expect(p['state'], 'needs_device');
      expect(r['disclaimer'], kHonestMatrixDisclaimer);
    });
  });

  group('R. REST 端点', () {
    test('R1 GET /api/native/summary 暴露新键且默认 0', () async {
      final j = await callApi('GET', '/api/native/summary');
      expect(j['total'], 18);
      expect(j['implemented_on_device'], 0);
      expect(j['code_wired_count'], 5);
      expect(j['device_evidence'], isEmpty);
    });

    test('R2 GET /api/native/wiring 只给代码接线事实，不冒充真机', () async {
      final j = await callApi('GET', '/api/native/wiring');
      expect(j['ok'], true);
      expect(j['code_wired_count'], 5);
      expect((j['code_wired_ids'] as List).length, 5);
      expect(j['methods'], isA<Map>());
      expect(j['implemented_on_device'], 0);
      expect(j['matrix_honest'], true);
      expect(j['note'].toString(), contains('未登记即为未验证'));
    });

    test('R3 POST /api/native/evidence 非法请求被拒', () async {
      final badId = await callApi('POST', '/api/native/evidence',
          <String, dynamic>{'id': 'proot_exec', 'source': 'kotlin_channel'});
      expect(badId['ok'], false);
      final badSource = await callApi('POST', '/api/native/evidence',
          <String, dynamic>{'id': 'js_runtime', 'source': 'fake'});
      expect(badSource['ok'], false);
      expect(capabilitySummary()['implemented_on_device'], 0);
    });

    test('R4 合法证据经 REST 回填，health/summary 同步且声明未校验', () async {
      final j = await callApi('POST', '/api/native/evidence',
          <String, dynamic>{
            'id': 'a11y_automation',
            'source': 'device_execution',
            'detail': '真机点击回传 ok:true',
          });
      expect(j['ok'], true);
      expect(j['stored'], true);
      expect(j['implemented_on_device'], 1);
      expect(j['matrix_honest'], true);
      expect(j['server_verified'], false);
      expect(j['static_status_changed'], false);

      final h = await callApi('GET', '/api/native/health');
      expect(h['implemented_on_device'], 1, reason: 'health 不再写死 0');
      expect(h['matrix_honest'], true);
      expect(h['code_wired_count'], 5);

      final s = await callApi('GET', '/api/native/summary');
      expect(s['implemented_on_device'], 1);
      expect((s['device_evidence'] as List).length, 1);
    });

    test('R5 revoke 端点让计数回落 0', () async {
      await callApi('POST', '/api/native/evidence', <String, dynamic>{
        'id': 'overlay_window',
        'source': 'manual_device_test',
      });
      expect(capabilitySummary()['implemented_on_device'], 1);
      final j = await callApi('POST', '/api/native/evidence/revoke',
          <String, dynamic>{'id': 'overlay_window'});
      expect(j['revoked'], true);
      expect(j['implemented_on_device'], 0);
      expect(j['matrix_honest'], true);
    });

    test('R6 旧 probe 端点零回归（伪造 available 仍降级）', () async {
      final j = await callApi('POST', '/api/native/probe', <String, dynamic>{
        'probes': <dynamic>[
          <String, dynamic>{
            'id': 'overlay',
            'available': true,
            'state': 'granted',
          },
        ],
      });
      expect(j['ok'], true);
      final p = (j['probes'] as List).single as Map<String, dynamic>;
      expect(p['available'], false);
      expect(p['state'], 'needs_device');
    });
  });
}

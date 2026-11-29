// v1.4.33 · P0-2/3/5：原生通道 + 浏览器 Agent 工具「真接线」回归。
//
// 只验证两件报告点名的断点：
//  1) _toolSchemas() 是否真包含这 13 个工具（Agent 看得见）；
//  2) _runTool() 是否真把它们下发到 WS bridge（Agent 够得到）。
// 权限门控与未知工具回落一并钉死，保证「别修坏」。
import 'dart:io';

import 'package:agn_server/device_tool_schemas.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-v1433-tools-');
    addTearDown(() => dir.deleteSync(recursive: true));
    return Store(dir.path)..seed();
  }

  void disableConfirm(Store s) {
    final agent = Map<String, dynamic>.from(s.config['agent'] as Map);
    agent['tool_confirm'] = false;
    s.config['agent'] = agent;
  }

  Set<String> schemaNames(List<Map<String, dynamic>> schemas) =>
      schemas
          .map((s) => ((s['function'] as Map)['name'] ?? '').toString())
          .toSet();

  void assertSchemaShape(List<Map<String, dynamic>> schemas) {
    for (final s in schemas) {
      expect(s['type'], 'function');
      final fn = s['function'] as Map;
      expect(fn['name'], isA<String>());
      expect((fn['name'] as String).isNotEmpty, isTrue);
      expect(fn['description'], isA<String>());
      expect((fn['description'] as String).isNotEmpty, isTrue);
      final params = fn['parameters'] as Map;
      expect(params['type'], 'object');
      expect(params['properties'], isA<Map>());
    }
  }

  group('T. 工具声明', () {
    test('T1 deviceToolSchemas 15 项结构合法且名称唯一', () {
      final s = deviceToolSchemas();
      expect(s.length, 45, reason: '15 基础 + 10 BLE（B5）+ 3 系统工具（I6）+ 4 后台 Shell（M3+C1部分）+ 2 圈选识屏（B12）+ 1 本地 OCR（K3）+ 6 音乐控制（v3 第六十二批）+ 1 A11yKeeper（v3 第七十五批）+ 2 语音（v4 12-A 第九十二批）+ 1 通知（v4 12-D 第一百零七批）');
      assertSchemaShape(s);
      expect(schemaNames(s), kDeviceToolNames);
    });

    test('T2 browserToolSchemas 20 项结构合法且名称唯一', () {
      final s = browserToolSchemas();
      expect(s.length, 20, reason: 'B10 后 12 个 + B66 新增 8 个（v3 第六十六批）');
      assertSchemaShape(s);
      expect(schemaNames(s), kBrowserToolNames);
    });

    test('T3 必需参数声明与工具名一一对应', () {
      final byName = <String, Map<String, dynamic>>{
        for (final s in <Map<String, dynamic>>[
          ...deviceToolSchemas(),
          ...browserToolSchemas(),
        ])
          (s['function'] as Map)['name'] as String:
              ((s['function'] as Map)['parameters'] as Map)
                  .cast<String, dynamic>(),
      };
      expect(byName.length, 65, reason: '29 设备 + 20 浏览器（B10 +7、B5 +10、I6 +3、M3 +3、C1部分 +1、B12 +2、K3 +1、音乐 +6、B66 +8（v3 第六十六批）、A11yKeeper +1（v3 第七十五批）、语音 +2（v4 12-A 第九十二批）、通知 +1（v4 12-D 第一百零七批））');
      expect((byName['ui_click_text']!['required'] as List),
          contains('text'));
      expect((byName['js_eval']!['required'] as List), contains('code'));
      expect((byName['browser_navigate']!['required'] as List),
          contains('url'));
      expect((byName['ui_tree_dump']!['required'] ?? <String>[]), isEmpty);
    });

    test('T4 _toolSchemas() 真包含全部 13 个新工具（接线断点 1）', () {
      final llm = LlmService(seedStore());
      final names = schemaNames(llm.toolSchemasForTest());
      for (final n in allDeviceToolNames()) {
        expect(names.contains(n), isTrue, reason: '$n 未进入 Agent 工具声明');
      }
      // 既有设备工具仍在，且没有重复注册
      for (final n in <String>['tap', 'swipe', 'press_key', 'input_text']) {
        expect(names.contains(n), isTrue);
      }
      expect(names.length, greaterThan(13));
    });
  });

  group('W. _runTool 真下发 bridge', () {
    test('W1 13 个新工具全部真下发（接线断点 2）', () async {
      final seen = <String>[];
      final llm = LlmService(seedStore());
      llm.bridge = (tool, args) async {
        seen.add(tool);
        if (tool == 'screen_ocr') {
          // B12（第四十六批）：返回 JSON 假截图，让链路走 b64 提取 →
          // 视觉模型环节；测试环境无上游视觉模型，最终如实报 OCR 失败。
          return <String, dynamic>{
            'success': true,
            'output': '{"ok": true, "b64": "aGVsbG8=", "format": "png"}',
          };
        }
        return <String, dynamic>{'success': true, 'output': 'DEVICE_OK'};
      };
      for (final n in allDeviceToolNames()) {
        final r = await llm.runToolForTest(n, <String, dynamic>{});
        if (n == 'screen_ocr') {
          // B12：screen_ocr 桥接后走视觉模型链，测试环境无上游视觉
          // 模型，断言「已真下发 + 如实报 OCR 失败」而非整体 success
          // （绝不伪造成功）。
          expect(seen.contains(n), isTrue, reason: '$n 未下发');
          expect((r['output'] ?? '').toString().contains('OCR 失败'), isTrue,
              reason: '$n 桥接成功后应如实报视觉模型缺失');
          continue;
        }
        if (n == 'ocr_local') {
          // K3：ocr_local 传空 args 缺 name，断言「已注册 + 如实报缺参」
          // 而非整体 success（绝不伪造成功）。
          expect((r['output'] ?? '').toString().contains('缺少 name'), isTrue,
              reason: '$n 空参数应如实报缺参');
          continue;
        }
        expect(r['success'], true, reason: '$n 未成功下发');
}
      expect(seen.toSet(), allDeviceToolNames().difference({'ocr_local'}),
          reason: 'ocr_local 空参数在缺参处提前返回（未到桥接）');
      // K3（第四十七批）：恰好一次断言按「实到数」对账——screen_ocr 已到
      // （特殊 mock），ocr_local 未到（缺参路径），成功路径下发验证补在
      // v1434_batch47_k3_ocr_local_test.dart 的 K3(W6)。
      expect(seen.length, allDeviceToolNames().length - 1,
          reason: '除 ocr_local 缺参路径外，每工具恰好下发一次');
    });

    test('W2 参数原样透传到 bridge', () async {
      final seenArgs = <Map<String, dynamic>>[];
      final llm = LlmService(seedStore());
      llm.bridge = (tool, args) async {
        seenArgs.add(args);
        return <String, dynamic>{'success': true, 'output': 'ok'};
      };
      await llm.runToolForTest('browser_navigate',
          <String, dynamic>{'url': 'https://example.com'});
      await llm.runToolForTest('ui_click_text',
          <String, dynamic>{'text': '确定', 'partial': true});
      expect(seenArgs.first['url'], 'https://example.com');
      expect(seenArgs.last['text'], '确定');
      expect(seenArgs.last['partial'], true);
    });

    test('W3 既有 tap/swipe/press_key 仍走 bridge（零回归）', () async {
      final seen = <String>[];
      final s = seedStore();
      disableConfirm(s);
      final llm = LlmService(s);
      llm.bridge = (tool, args) async {
        seen.add(tool);
        return <String, dynamic>{'success': true, 'output': 'SU_OK'};
      };
      for (final n in <String>['tap', 'swipe', 'press_key', 'device_info']) {
        final r = await llm.runToolForTest(n, <String, dynamic>{});
        expect(r['success'], true, reason: n);
      }
      expect(seen, <String>['tap', 'swipe', 'press_key', 'device_info']);
    });

    test('W4 未知工具不下发 bridge，如实返回未知', () async {
      var called = false;
      final llm = LlmService(seedStore());
      llm.bridge = (tool, args) async {
        called = true;
        return <String, dynamic>{'success': true, 'output': 'ok'};
      };
      final r = await llm.runToolForTest(
          'no_such_tool_xyz', <String, dynamic>{});
      expect(r['success'], false);
      expect(called, isFalse);
    });

    test('W5 deny 策略对新工具生效，不执行桥接', () async {
      final s = seedStore();
      final agent = Map<String, dynamic>.from(s.config['agent'] as Map);
      agent['tool_permissions'] = <String, dynamic>{
        'per_tool': <String, dynamic>{'screenshot': 'deny'},
      };
      s.config['agent'] = agent;
      var called = false;
      final llm = LlmService(s);
      llm.bridge = (tool, args) async {
        called = true;
        return <String, dynamic>{'success': true, 'output': 'ok'};
      };
      final r = await llm.runToolForTest('screenshot', <String, dynamic>{});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('禁止'));
      expect(called, isFalse);
    });
  });
}

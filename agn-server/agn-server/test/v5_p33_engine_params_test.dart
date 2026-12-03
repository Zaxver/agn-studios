// v5 审计批：P2-33 引擎参数白名单扩充。
//
// 审计判定：白名单仅 6 项，但 tool_rounds / soft_threshold_pct /
// tools_enabled / 并行上限在后端有真实消费处（llm.dart:1816 clamp 1..20、
// soft_compress.dart:556 clamp 20..hard-1、llm.dart tools_enabled、
// ParallelChatRegistry.setMaxConcurrent 1..8），引擎页不可配。
// 本批补 4 项规格 + REST 全流程：
//   config 型 3 项（agent.tool_rounds / agent.tools_enabled /
//   agent.auto_compress.soft_threshold_pct）走既有深合并落库；
//   运行时型 1 项（runtime.parallel.max_concurrent）分流转发
//   registry.setMaxConcurrent（不落 config 假持久键），GET 读注册表真值。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api_engine.dart';
import 'package:agn_server/engine_params.dart';
import 'package:agn_server/parallel_chat.dart' show ParallelChatRegistry;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  late ParallelChatRegistry registry;
  late shelf_router.Router router;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v5-p33-');
    store = Store(tmp.path)..seed();
    registry = ParallelChatRegistry();
    router = shelf_router.Router();
    ApiEngine(store, registry: registry).register(router);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  Future<Map<String, dynamic>> post(Map<String, dynamic> body) async {
    final res = await router(shelf.Request(
      'POST',
      Uri.parse('http://localhost:11828/api/engine/params'),
      body: jsonEncode(body),
      headers: {'content-type': 'application/json'},
    ));
    return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
  }
  Future<Map<String, dynamic>> get_() async {
    final res = await router(shelf.Request(
        'GET', Uri.parse('http://localhost:11828/api/engine/params')));
    return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
  }

  group('P2-33 白名单扩充', () {
    test('规格表含 4 个新参数且范围对齐消费处', () {
      final tr = engineParamSpecOf('agent.tool_rounds')!;
      expect(tr.min, 1);
      expect(tr.max, 20);
      expect(tr.defaultValue, 4);
      final te = engineParamSpecOf('agent.tools_enabled')!;
      expect(te.type, 'bool');
      expect(te.defaultValue, isTrue);
      final st = engineParamSpecOf('agent.auto_compress.soft_threshold_pct')!;
      expect(st.min, 20);
      expect(st.max, 79);
      expect(st.defaultValue, 50);
      final mc = engineParamSpecOf('runtime.parallel.max_concurrent')!;
      expect(mc.min, 1);
      expect(mc.max, 8);
      expect(mc.defaultValue, 3);
    });
    test('config 型 3 项写入落库（llm/soft_compress 真实消费键）', () async {
      final r = await post({
        'params': {
          'agent.tool_rounds': 8,
          'agent.tools_enabled': false,
          'agent.auto_compress.soft_threshold_pct': 40,
        }
      });
      expect(r['ok'], isTrue);
      final agent = store.config['agent'] as Map<String, dynamic>;
      expect(agent['tool_rounds'], 8);
      expect(agent['tools_enabled'], isFalse);
      final ac = agent['auto_compress'] as Map<String, dynamic>;
      expect(ac['soft_threshold_pct'], 40);
    });
    test('runtime.parallel.max_concurrent 转发注册表，不落 config', () async {
      final r = await post({
        'params': {'runtime.parallel.max_concurrent': 5}
      });
      expect(r['ok'], isTrue);
      expect(registry.maxConcurrent, 5);
      // 不写 config（运行时型，重启回默认）
      final cfgStr = jsonEncode(store.config);
      expect(cfgStr.contains('runtime.'), isFalse);
    });
    test('runtime 越界（9）被拒且不修改注册表', () async {
      final before = registry.maxConcurrent;
      final r = await post({
        'params': {'runtime.parallel.max_concurrent': 9}
      });
      expect(r['ok'], isFalse);
      expect(registry.maxConcurrent, before);
    });
    test('GET 读注册表真值（不显示假 defaultValue）', () async {
      registry.setMaxConcurrent(6);
      final r = await get_();
      final params = (r['params'] as List).cast<Map<String, dynamic>>();
      final mc = params.firstWhere(
          (p) => p['key'] == 'runtime.parallel.max_concurrent');
      expect(mc['value'], 6);
    });
  });
}
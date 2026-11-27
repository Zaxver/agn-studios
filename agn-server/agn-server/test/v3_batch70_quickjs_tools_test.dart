// v3 审计报告不完整#3（第七十批）：QuickJS tools 沙箱——Dart 侧验证。
//
// 覆盖（自包含，纯本地；真机 QuickJS 行为归 K4）：
//  S1) js_eval schema：sandbox 参数声明（enum pure/tools）且 required 仍只含 code；
//  S2) llm.jsEvalBridgeArgsForTest 纯函数：pure / 缺省 / 非法值 → 只透传 code
//      （零回归口径）；tools → code + sandbox:'tools' + workspace；
//  S3) _runTool 真透传：args 原样经 bridged 表下发（sandbox:'tools' 与任意
//      extra 参数逐字到达 bridge，不做任何剪裁）；
//  S4) tool_pkg_runtime.buildExecRequest：script_hint 提示 sandbox:'tools'
//      能力（文件/网络注入说明升级）；
//  S5) device_tool_schemas 全集仍精确 = kDeviceToolNames（第七十批不加新工具，
//      只改 js_eval 描述，schema 计数断言不变）。
library;
@Timeout(Duration(seconds: 240))
import 'dart:io';
import 'package:agn_server/device_tool_schemas.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/tool_pkg_runtime.dart';
import 'package:test/test.dart';

void main() {
  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-v3-b70-quickjs-');
    addTearDown(() => dir.deleteSync(recursive: true));
    return Store(dir.path)..seed();
  }

  Map<String, Map<String, dynamic>> schemasByName() {
    final s = deviceToolSchemas();
    return <String, Map<String, dynamic>>{
      for (final e in s)
        (e['function'] as Map)['name'] as String:
            ((e['function'] as Map)['parameters'] as Map)
                .cast<String, dynamic>(),
    };
  }

  group('S. js_eval schema 与参数透传（第七十批）', () {
    test('S1 js_eval schema 含 sandbox 参数（enum pure/tools），required 不变', () {
      final byName = schemasByName();
      final js = byName['js_eval'];
      expect(js, isNotNull, reason: 'js_eval 必须仍在设备工具 schema 里');
      final props = js!['properties'] as Map;
      expect(props['code'], isNotNull);
      // 新增 sandbox 参数：enum 两档。
      expect(props['sandbox'], isNotNull,
          reason: '第七十批 sandbox 参数必须声明');
      final sbx = props['sandbox'] as Map;
      expect(sbx['type'], 'string');
      expect(sbx['enum'], containsAll(<String>['pure', 'tools']));
      expect(sbx['description']?.toString().contains('tools'), isTrue);
      // required 仍只含 code（sandbox 可选，默认 pure）。
      expect(js['required'] as List, contains('code'));
      expect(js['required'] as List, isNot(contains('sandbox')));
    });

    test('S2 jsEvalBridgeArgsForTest 纯函数：pure/缺省/非法 → 仅 code（零回归）',
        () {
      final llm = LlmService(seedStore());
      // pure 显式。
      expect(llm.jsEvalBridgeArgsForTest('1+1', 'pure'),
          <String, dynamic>{'code': '1+1'});
      // 缺省参数位（空串 = 未传）。
      expect(llm.jsEvalBridgeArgsForTest('2+2', ''),
          <String, dynamic>{'code': '2+2'});
      // 非法值：不透传 sandbox（归一化为 pure）。
      expect(llm.jsEvalBridgeArgsForTest('3+3', 'TOOLZ'),
          <String, dynamic>{'code': '3+3'});
    });

    test('S2b jsEvalBridgeArgsForTest：tools → 透传 sandbox + workspace', () {
      final llm = LlmService(seedStore());
      final a = llm.jsEvalBridgeArgsForTest('fetch("http://x")', 'tools',
          workspace: '/data/workspace');
      expect(a['code'], 'fetch("http://x")');
      expect(a['sandbox'], 'tools');
      expect(a['workspace'], '/data/workspace');
      // workspace 缺省：不透传空串。
      final b = llm.jsEvalBridgeArgsForTest('Tools.Files.list(".")', 'tools');
      expect(b['sandbox'], 'tools');
      expect(b.containsKey('workspace'), isFalse);
    });

    test('S3 _runTool 真透传：sandbox:' 'tools 参数逐字到达 bridge', () async {
      final llm = LlmService(seedStore());
      final seen = <Map<String, dynamic>>[];
      llm.bridge = (tool, args) async {
        seen.add(<String, dynamic>{'tool': tool, ...args});
        return <String, dynamic>{'success': true, 'output': 'BRIDGE_OK'};
      };
      final r = await llm.runToolForTest('js_eval', <String, dynamic>{
        'code': 'Tools.Files.read("a.txt")',
        'sandbox': 'tools',
      });
      expect(r['success'], isTrue, reason: '桥接成功路径');
      expect(seen.length, 1);
      expect(seen.first['tool'], 'js_eval');
      expect(seen.first['code'], 'Tools.Files.read("a.txt")');
      // sandbox 参数逐字透传（bridged 表原样转发，无剪裁）。
      expect(seen.first['sandbox'], 'tools',
          reason: '第七十批：sandbox 必须经 bridged 表透传到前端');
    });

    test('S3b 未传 sandbox 时零回归：只透传 code', () async {
      final llm = LlmService(seedStore());
      final seen = <Map<String, dynamic>>[];
      llm.bridge = (tool, args) async {
        seen.add(<String, dynamic>{'tool': tool, ...args});
        return <String, dynamic>{'success': true, 'output': 'ok'};
      };
      await llm.runToolForTest('js_eval', <String, dynamic>{'code': '1+1'});
      expect(seen.first['code'], '1+1');
      expect(seen.first.containsKey('sandbox'), isFalse,
          reason: '未传 sandbox 不注入（pure 零回归）');
    });

    test('S4 buildExecRequest：script_hint 说明 tools 沙箱能力', () {
      // 直接构造 ToolPkgRuntime 并注册一个包，再取 exec 请求。
      final rt = ToolPkgRuntime();
      rt.install(<String, dynamic>{
        'name': 'demo-pkg',
        'version': '1.0.0',
        'description': 'demo',
        'tools': ['demo_tool'],
        'providers': <String>[],
        'hooks': <String>[],
        'permissions': <String>[],
        'scripts': <String>[],
      });
      final req = rt.buildExecRequest('demo_tool', <String, dynamic>{});
      expect(req['ok'], isTrue);
      expect(req['exec_method'], 'js_eval');
      final hint = req['script_hint']?.toString() ?? '';
      expect(hint.contains("sandbox:'tools'") || hint.contains('sandbox:"tools"'),
          isTrue,
          reason: '提示文案必须说明 sandbox:tools 可获得文件/网络能力');
      expect(hint.contains('fetch'), isTrue,
          reason: '提示 fetch 注入（对标 RikkaHub injectFetch）');
      expect(hint.contains('Tools.Files'), isTrue,
          reason: '提示 Tools.Files 注入（对标 Operit JsTools）');
    });

    test('S5 deviceToolSchemas 全集不变（第七十批不新增工具）', () {
      final s = deviceToolSchemas();
      final names = s.map((e) => (e['function'] as Map)['name']).toSet();
      expect(names, kDeviceToolNames,
          reason: '第七十批只改 js_eval 描述，工具集合零变化');
    });
  });
}

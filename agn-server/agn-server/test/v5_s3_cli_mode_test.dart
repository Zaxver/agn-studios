// v5 S-3：CLI 工具模式回归测试。
//
// 覆盖：纯函数层（公共声明/目录构建/检索打分/格式化/保留目标）+
// llm.dart 接线层（声明收窄/隐藏工具拦截/proxy 真转发/零回归缺省）。
library;

import 'dart:io';
import 'package:test/test.dart';
import 'package:agn_server/cli_mode.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';

void main() {
  group('S-3 cli_mode 纯函数', () {
    test('T1: 公共工具声明 = search + proxy 两个，schema 结构完整', () {
      final schemas = cliPublicToolSchemas();
      expect(schemas.length, 2);
      final names = schemas
          .map((s) => ((s['function'] as Map)['name'] as String).trim())
          .toList();
      expect(names, containsAll(<String>['search', 'proxy']));
      for (final s in schemas) {
        final fn = s['function'] as Map;
        expect(fn['parameters'], isA<Map>());
        expect((fn['parameters'] as Map)['properties'], isA<Map>());
        expect((fn['parameters'] as Map)['required'], isA<List>());
        expect(s['type'], 'function');
      }
    });

    test('T2: buildHiddenToolCatalog 保留目标不入目录 + 参数提示生成', () {
      final schemas = <Map<String, dynamic>>[
        {
          'type': 'function',
          'function': {
            'name': 'read_file',
            'description': '读取文件内容',
            'parameters': {
              'type': 'object',
              'properties': {
                'path': {'type': 'string', 'description': '文件路径'},
              },
              'required': ['path'],
            },
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'search',
            'description': '保留目标',
            'parameters': {'type': 'object', 'properties': {}},
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'package_proxy',
            'description': '保留目标',
            'parameters': {'type': 'object', 'properties': {}},
          },
        },
      ];
      final catalog = buildHiddenToolCatalog(schemas);
      expect(catalog.length, 1, reason: 'search/package_proxy 是保留目标');
      final entry = catalog.first;
      expect(entry.targetToolName, 'read_file');
      expect(entry.displayName, 'read_file');
      expect(entry.description, '读取文件内容');
      expect(entry.parameterHints, ['path [string, required]: 文件路径']);
    });

    test('T3: searchHiddenToolCatalog 打分排序 + limit 夹取', () {
      final catalog = <HiddenToolCatalogEntry>[
        const HiddenToolCatalogEntry(
            targetToolName: 'read_file', displayName: 'read_file', description: 'read file content'),
        const HiddenToolCatalogEntry(
            targetToolName: 'write_file', displayName: 'write_file', description: 'write file content'),
        const HiddenToolCatalogEntry(
            targetToolName: 'calculate', displayName: 'calculate', description: 'math calculate'),
      ];
      // 完全命中最高分，排第一
      final r1 = searchHiddenToolCatalog(catalog, 'read_file');
      expect(r1.first.targetToolName, 'read_file');
      // 多词查询 + 全词命中加成
      final r2 = searchHiddenToolCatalog(catalog, 'write file');
      expect(r2.first.targetToolName, 'write_file');
      // 无命中返回空
      expect(searchHiddenToolCatalog(catalog, 'zzz'), isEmpty);
      // limit 夹取（1..20）
      final r3 = searchHiddenToolCatalog(catalog, 'file', limit: 1);
      expect(r3.length, 1);
      // 空查询返回空
      expect(searchHiddenToolCatalog(catalog, '  '), isEmpty);
    });

    test('T4: formatSearchResults 编号 + 引导文案', () {
      final catalog = const <HiddenToolCatalogEntry>[
        HiddenToolCatalogEntry(
            targetToolName: 'read_file',
            displayName: 'read_file',
            description: 'read file',
            parameterHints: ['path [string, required]: 文件路径']),
      ];
      final out = formatSearchResults('file', catalog);
      expect(out, contains('Hidden tool search results for "file"'));
      expect(out, contains('1. `read_file` [built-in]'));
      expect(out, contains('Target: `read_file`'));
      expect(out, contains('path [string, required]: 文件路径'));
      final empty = formatSearchResults('zzz', const []);
      expect(empty, contains('No hidden tools matched "zzz"'));
    });

    test('T5: cliToolModeEnabled 缺省 false（零回归）', () {
      expect(cliToolModeEnabled(<String, dynamic>{}), isFalse);
      expect(cliToolModeEnabled(<String, dynamic>{'cli_tool_mode': false}),
          isFalse);
      expect(cliToolModeEnabled(<String, dynamic>{'cli_tool_mode': true}),
          isTrue);
    });
  });

  group('S-3 llm.dart 接线', () {
    late Store store;
    late LlmService engine;

    setUp(() {
      final tmp = Directory.systemTemp.createTempSync('agn_s3_cli_');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      store = Store(tmp.path)..seed();
      engine = LlmService(store);
    });

    test('I1: 缺省（cli_tool_mode 未设）工具声明含 read_file（零回归）',
        () async {
      final schemas = engine.toolSchemasForTest();
      final names = schemas
          .map((s) => ((s['function'] as Map)['name'] as String).trim())
          .toSet();
      expect(names.contains('read_file'), isTrue);
      expect(names.contains('search'), isFalse,
          reason: 'CLI 模式关闭时 search/proxy 不出现在声明里');
      expect(names.contains('proxy'), isFalse);
    });

    test('I2: CLI 模式开启 → 声明收窄为 search+proxy', () async {
      store.config['agent'] = <String, dynamic>{
        'cli_tool_mode': true,
        'tools_enabled': true,
      };
      final schemas = engine.toolSchemasForTest();
      final names = schemas
          .map((s) => ((s['function'] as Map)['name'] as String).trim())
          .toSet();
      expect(names, <String>{'search', 'proxy'});
    });

    test('I3: CLI 模式隐藏工具直调 → 引导信息（不冒充执行）', () async {
      store.config['agent'] = <String, dynamic>{'cli_tool_mode': true};
      final r = await engine.runToolForTest('calculate', <String, dynamic>{
        'expression': '1+1',
      });
      expect(r['success'], isFalse);
      expect((r['output'] as String).contains('hidden in CLI tool mode'),
          isTrue);
    });

    test('I4: CLI 模式 proxy 真转发（calculate → 3）', () async {
      store.config['agent'] = <String, dynamic>{'cli_tool_mode': true};
      final r = await engine.runToolForTest('proxy', <String, dynamic>{
        'tool_name': 'calculate',
        'params': <String, dynamic>{'expression': '1+2'},
      });
      expect(r['success'], isTrue);
      expect((r['output'] as String).contains('3'), isTrue);
    });

    test('I5: proxy 保留目标拒绝 + 未知目标拒绝 + 非对象 params 容错',
        () async {
      store.config['agent'] = <String, dynamic>{'cli_tool_mode': true};
      // 保留目标（proxy 套 proxy）
      final r1 = await engine.runToolForTest('proxy', <String, dynamic>{
        'tool_name': 'proxy',
        'params': <String, dynamic>{},
      });
      expect(r1['success'], isFalse);
      expect((r1['output'] as String).contains('reserved'), isTrue);
      // 未知目标
      final r2 = await engine.runToolForTest('proxy', <String, dynamic>{
        'tool_name': 'definitely_not_a_tool',
        'params': <String, dynamic>{},
      });
      expect(r2['success'], isFalse);
      expect((r2['output'] as String).contains('unavailable'), isTrue);
      // 空 tool_name
      final r3 = await engine.runToolForTest('proxy', <String, dynamic>{
        'tool_name': '',
        'params': <String, dynamic>{},
      });
      expect(r3['success'], isFalse);
    });

    test('I6: CLI 模式关闭时 search/proxy 直调兜底拒绝（不冒充）', () async {
      // 缺省关闭
      final r1 = await engine.runToolForTest('search', <String, dynamic>{
        'query': 'file',
      });
      expect(r1['success'], isFalse);
      final r2 = await engine.runToolForTest('proxy', <String, dynamic>{
        'tool_name': 'calculate',
        'params': <String, dynamic>{'expression': '1+1'},
      });
      expect(r2['success'], isFalse);
    });

    test('I7: CLI 模式 search 真检索（calculate 数学 → 命中 calculate）',
        () async {
      store.config['agent'] = <String, dynamic>{'cli_tool_mode': true};
      final r = await engine.runToolForTest('search', <String, dynamic>{
        'query': 'calculate math',
        'limit': 5,
      });
      expect(r['success'], isTrue);
      expect((r['output'] as String).contains('calculate'), isTrue);
    });

    test('I8: 非 CLI 模式下既有工具照常执行（零回归抽查）', () async {
      final r = await engine.runToolForTest('calculate', <String, dynamic>{
        'expression': '2*3',
      });
      expect(r['success'], isTrue);
      expect((r['output'] as String).contains('6'), isTrue);
    });
  });
}
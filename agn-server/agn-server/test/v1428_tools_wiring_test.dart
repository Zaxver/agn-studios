// v1.4.28 主循环工具层单测：回调注入，验证参数校验、输出裁剪、失败如实。
import 'package:agn_server/agent_tools_v1428.dart';
import 'package:test/test.dart';

Future<String> _run(
  String name,
  Map<String, dynamic> args, {
  Map<String, dynamic> delegateResult = const {'ok': true, 'agentId': 'a1', 'output': 'done'},
  Map<String, dynamic> graph = const {
    'graph': {
      'nodes': [
        {'id': 'A'},
        {'id': 'B'},
        {'id': 'C'}
      ],
      'edges': [
        {'from': 'A', 'to': 'B'},
        {'from': 'B', 'to': 'C'}
      ],
    },
    'stats': {'by_kind': {'note': 3}},
  },
  List<Map<String, dynamic>> catalog = const [
    {'provider': 'openai', 'id': 'gpt-4o', 'name': 'GPT-4o', 'contextWindow': 128000},
  ],
  Map<String, dynamic> validate = const {'ok': true, 'errors': [], 'warnings': []},
  Map<String, dynamic> qr = const {'ok': true, 'size': 21, 'ecc': 'L', 'version': 1},
  Map<String, dynamic> render = const {'mermaid': true, 'code_line_numbers': true},
  Map<String, dynamic> parallelResult = const {
    'ok': true,
    'succeeded': 1,
    'total': 1,
    'keys_reused': false,
    'summary': '[0] agent: done',
  },
}) {
  return runV1428Tool(
    name,
    args,
    delegate: (agentId, task, depth, chain, context) async => delegateResult,
    delegateParallel: (tasks) async => parallelResult,
    memoryGraph: () => graph,
    catalogSearch: (q) => catalog,
    validatePkg: (m) => validate,
    qr: (text, ecc) => qr,
    renderConfig: () => render,
  );
}

void main() {
  group('v1428ToolSchemas', () {
    test('7 个工具声明结构合法且名字在集合内', () {
      final schemas = v1428ToolSchemas();
      expect(schemas.length, 7);
      for (final s in schemas) {
        expect(s['type'], 'function');
        final f = s['function'] as Map<String, dynamic>;
        expect(v1428ToolNames.contains(f['name']), isTrue,
            reason: '${f['name']} 未在 v1428ToolNames 中');
        final p = f['parameters'] as Map<String, dynamic>;
        expect(p['type'], 'object');
        expect(p['properties'], isA<Map<String, dynamic>>());
      }
    });

    test('delegate_agent / qr_matrix / tool_pkg_validate 必填参数正确', () {
      final byName = <String, Map<String, dynamic>>{
        for (final s in v1428ToolSchemas())
          (s['function'] as Map)['name'] as String:
              (s['function'] as Map)['parameters'] as Map<String, dynamic>
      };
      expect(byName['delegate_agent']!['required'], contains('task'));
      expect(byName['qr_matrix']!['required'], contains('text'));
      expect(byName['tool_pkg_validate']!['required'], contains('manifest'));
      expect(byName['memory_graph_query']!['required'], contains('action'));
    });
  });

  group('delegate_agent', () {
    test('缺少 task 明确报错', () async {
      expect(await _run('delegate_agent', {}), contains('错误'));
    });
    test('委派成功输出含 agentId 与结果', () async {
      final out = await _run('delegate_agent', {'task': '写个摘要'});
      expect(out, contains('a1'));
      expect(out, contains('done'));
    });
    test('委派失败如实透传原因，不伪造', () async {
      final out = await _run('delegate_agent', {'task': 'x'},
          delegateResult: {'ok': false, 'error': '无可用模型 / Key'});
      expect(out, contains('无可用模型 / Key'));
      expect(out, startsWith('错误'));
    });
    test('chain / depth / context 透传不抛异常', () async {
      String? seenCtx;
      int seenDepth = -1;
      List<String> seenChain = const [];
      final out = await runV1428Tool(
        'delegate_agent',
        {'task': 't', 'depth': 2, 'chain': ['root', 'a1'], 'context': 'ctx'},
        delegate: (id, task, depth, chain, ctx) async {
          seenDepth = depth;
          seenChain = chain;
          seenCtx = ctx;
          return {'ok': true, 'agentId': id, 'output': 'ok'};
        },
        delegateParallel: (tasks) async => {'ok': true, 'summary': ''},
        memoryGraph: () => {},
        catalogSearch: (_) => [],
        validatePkg: (_) => {},
        qr: (_, __) => {},
        renderConfig: () => {},
      );
      expect(out, contains('ok'));
      expect(seenDepth, 2);
      expect(seenChain, ['root', 'a1']);
      expect(seenCtx, 'ctx');
    });
  });

  group('memory_graph_query', () {
    test('stats 输出节点/关系数', () async {
      final out = await _run('memory_graph_query', {'action': 'stats'});
      expect(out, contains('3 节点'));
      expect(out, contains('2 关系'));
    });
    test('clusters 输出聚类', () async {
      expect(await _run('memory_graph_query', {'action': 'clusters'}),
          contains('note'));
    });
    test('neighbors 双向邻居', () async {
      final out = await _run('memory_graph_query', {'action': 'neighbors', 'id': 'B'});
      expect(out, contains('A'));
      expect(out, contains('C'));
    });
    test('neighbors 缺 id 报错', () async {
      expect(await _run('memory_graph_query', {'action': 'neighbors'}), contains('错误'));
    });
    test('path BFS 找到 A→C', () async {
      final out = await _run('memory_graph_query',
          {'action': 'path', 'from': 'A', 'to': 'C'});
      expect(out, contains('A → B → C'));
    });
    test('path 无路径如实说明', () async {
      final out = await _run('memory_graph_query',
          {'action': 'path', 'from': 'A', 'to': 'Z'});
      expect(out, contains('无关联路径'));
    });
    test('path 缺参数报错', () async {
      expect(await _run('memory_graph_query', {'action': 'path'}), contains('错误'));
    });
    test('未知 action 报错', () async {
      expect(await _run('memory_graph_query', {'action': '???'}), contains('未知 action'));
    });
    test('图谱不可用报错', () async {
      expect(await _run('memory_graph_query', {'action': 'stats'}, graph: {}),
          contains('不可用'));
    });
  });

  group('model_catalog_search', () {
    test('命中输出条数与 provider', () async {
      final out = await _run('model_catalog_search', {'query': 'gpt'});
      expect(out, contains('1 条'));
      expect(out, contains('openai/gpt-4o'));
      expect(out, contains('非实时快照'));
    });
    test('空命中如实说明', () async {
      expect(await _run('model_catalog_search', {'query': 'zzz'}, catalog: []),
          contains('未伪造实时数据'));
    });
  });

  group('tool_pkg_validate', () {
    test('通过', () async {
      expect(await _run('tool_pkg_validate', {'manifest': {'name': 'x'}}),
          contains('通过'));
    });
    test('拒绝时列出原因与 G8 红线', () async {
      final out = await _run('tool_pkg_validate', {'manifest': {'name': 'x'}},
          validate: {
            'ok': false,
            'errors': ['含远程下载字段'],
            'warnings': [],
          });
      expect(out, contains('拒绝'));
      expect(out, contains('含远程下载字段'));
      expect(out, contains('G8'));
    });
    test('缺 manifest 报错', () async {
      expect(await _run('tool_pkg_validate', {}), contains('错误'));
    });
  });

  group('qr_matrix', () {
    test('成功输出尺寸与版本', () async {
      final out = await _run('qr_matrix', {'text': 'hello'});
      expect(out, contains('21 × 21'));
      expect(out, contains('version=1'));
    });
    test('缺 text 报错', () async {
      expect(await _run('qr_matrix', {}), contains('错误'));
    });
    test('ecc 越界钳到 0..3 不抛异常', () async {
      expect(await _run('qr_matrix', {'text': 'x', 'ecc': 99}), contains('QR 编码成功'));
    });
    test('引擎不可用如实报错，不伪造二维码', () async {
      final out = await _run('qr_matrix', {'text': 'x'},
          qr: {'ok': false, 'error': 'Rust QR 引擎不可用'});
      expect(out, contains('未伪造二维码'));
      expect(out, contains('Rust QR 引擎不可用'));
    });
  });

  group('render_config_get / 未知工具', () {
    test('渲染配置 JSON 输出', () async {
      expect(await _run('render_config_get', {}), contains('code_line_numbers'));
    });
    test('未知工具报错', () async {
      expect(await _run('no_such_tool', {}), contains('未知'));
    });
    test('回调抛异常被捕获且不泄漏堆栈', () async {
      final out = await runV1428Tool(
        'render_config_get',
        {},
        delegate: (_, __, ___, ____, _____) async => {},
        delegateParallel: (tasks) async => {'ok': true, 'summary': ''},
        memoryGraph: () => {},
        catalogSearch: (_) => [],
        validatePkg: (_) => {},
        qr: (_, __) => {},
        renderConfig: () => throw StateError('boom'),
      );
      expect(out, startsWith('错误'));
      expect(out, contains('boom'));
    });
  });
}

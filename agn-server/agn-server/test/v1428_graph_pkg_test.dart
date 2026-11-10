/// v1.4.28「记忆图谱 + 本地插件包」纯逻辑层回归（P2-13 / P2-14）：
/// graph 增删 / BFS / 自环 / 孤立点 / fromMemories 容错 / JSON 往返，
/// ToolPkg 合法与各类非法 manifest / 远程 URL 拒绝 / 权限裁剪 / 保留名冲突。
/// 全部为纯逻辑测试，不依赖网络、不写文件、不触碰既有业务代码。
library;

import 'dart:convert';

import 'package:test/test.dart';
import 'package:agn_server/memory_graph.dart';
import 'package:agn_server/tool_pkg.dart';

const GraphNode _a = GraphNode(id: 'a');
const GraphNode _b = GraphNode(id: 'b');
const GraphNode _c = GraphNode(id: 'c');

MemoryGraph _chain() => MemoryGraph()
  ..addEdge(const GraphEdge(from: 'a', to: 'b'))
  ..addEdge(const GraphEdge(from: 'b', to: 'c'));

ToolPkgManifest _pkg() => const ToolPkgManifest(
      name: 'my_pkg',
      version: '1.2.3',
      description: '本地工具包',
      tools: <String>['alpha', 'beta'],
      providers: <String>['p1'],
      hooks: <String>['h1'],
      permissions: <String>['file_read', 'memory_write'],
    );

void main() {
  // -------------------------------------------------------------------------
  group('GraphNode / GraphEdge 容错解析', () {
    test('GraphNode.tryParse 正常字段', () {
      final n = GraphNode.tryParse(<String, dynamic>{
        'id': 'n1',
        'label': '节点一',
        'kind': 'fact',
        'props': <String, dynamic>{'score': 3},
      });
      expect(n, isNotNull);
      expect(n!.id, 'n1');
      expect(n.label, '节点一');
      expect(n.kind, 'fact');
      expect(n.props['score'], 3);
    });

    test('GraphNode label/kind 回落链与默认值', () {
      final a = GraphNode.tryParse(
          <String, dynamic>{'id': 'a', 'title': '标题', 'type': 'T'});
      expect(a!.label, '标题');
      expect(a.kind, 'T');
      final b = GraphNode.tryParse(<String, dynamic>{'id': 'b', 'name': '名'});
      expect(b!.label, '名');
      final c = GraphNode.tryParse(<String, dynamic>{'id': 'c'});
      expect(c!.label, 'c');
      expect(c.kind, 'memory');
      expect(c.props, isEmpty);
    });

    test('GraphNode 非法输入安全返回 null，不抛异常', () {
      expect(GraphNode.tryParse(null), isNull);
      expect(GraphNode.tryParse(42), isNull);
      expect(GraphNode.tryParse('x'), isNull);
      expect(GraphNode.tryParse(<String, dynamic>{}), isNull);
      expect(GraphNode.tryParse(<String, dynamic>{'id': '  '}), isNull);
      expect(() => GraphNode.fromJson(null), returnsNormally);
      expect(GraphNode.fromJson(<String, dynamic>{'label': 'x'}), isNull);
    });

    test('GraphNode JSON 往返幂等且可 jsonEncode', () {
      final n = GraphNode(
        id: 'n1',
        label: '节点',
        kind: 'fact',
        props: <String, dynamic>{
          'a': 1,
          'b': <String>['x', 'y'],
        },
      );
      final j = n.toJson();
      expect(jsonEncode(j), isA<String>());
      final back = GraphNode.tryParse(jsonDecode(jsonEncode(j)));
      expect(back, isNotNull);
      expect(back!.id, n.id);
      expect(back.label, n.label);
      expect(back.kind, n.kind);
      expect(back.props['a'], 1);
      expect(jsonEncode(back.toJson()), jsonEncode(j));
    });

    test('GraphNode 空 label 的 toJson 规范化回落', () {
      final n = GraphNode.tryParse(const GraphNode(id: 'z').toJson());
      expect(n!.label, 'z');
    });

    test('GraphEdge.tryParse 正常字段 / 别名 / weight 字符串', () {
      final e = GraphEdge.tryParse(<String, dynamic>{
        'source': 'a',
        'target': 'b',
        'rel': 'knows',
        'weight': '0.75',
      });
      expect(e, isNotNull);
      expect(e!.from, 'a');
      expect(e.to, 'b');
      expect(e.relation, 'knows');
      expect(e.weight, closeTo(0.75, 1e-9));
      final d = GraphEdge.tryParse(<String, dynamic>{'from': 'a', 'to': 'b'});
      expect(d!.relation, 'related');
      expect(d.weight, 1.0);
    });

    test('GraphEdge 非法输入安全返回 null，不抛异常', () {
      expect(GraphEdge.tryParse(null), isNull);
      expect(GraphEdge.tryParse('x'), isNull);
      expect(GraphEdge.tryParse(<String, dynamic>{'from': 'a'}), isNull);
      expect(GraphEdge.tryParse(<String, dynamic>{'to': 'b'}), isNull);
      expect(
          GraphEdge.tryParse(<String, dynamic>{'from': '', 'to': 'b'}), isNull);
      expect(GraphEdge.fromJson('nope'), isNull);
    });

    test('GraphEdge 非有限 weight 回落且 toJson 可 jsonEncode', () {
      final e = GraphEdge(from: 'a', to: 'b', weight: double.nan);
      expect(e.toJson()['weight'], 1.0);
      expect(jsonEncode(e.toJson()), isA<String>());
      final inf = GraphEdge.tryParse(<String, dynamic>{
        'from': 'a',
        'to': 'b',
        'weight': double.infinity,
      });
      expect(inf!.weight, 1.0);
    });
  });

  // -------------------------------------------------------------------------
  group('MemoryGraph 节点 / 边增删', () {
    test('addNode 同 id 覆盖，空 id 忽略', () {
      final g = MemoryGraph()
        ..addNode(_a)
        ..addNode(const GraphNode(id: 'a', label: 'A2', kind: 'fact'))
        ..addNode(const GraphNode(id: ''));
      expect(g.stats()['nodes'], 1);
      expect(g.stats()['by_kind'], isA<Map<String, int>>());
      expect((g.stats()['by_kind'] as Map)['fact'], 1);
    });

    test('removeNode 删除节点并删除其全部关联边', () {
      final g = MemoryGraph()
        ..addNode(_a)
        ..addNode(_b)
        ..addNode(_c)
        ..addEdge(const GraphEdge(from: 'a', to: 'b'))
        ..addEdge(const GraphEdge(from: 'b', to: 'c'));
      expect(g.stats()['edges'], 2);
      expect(g.removeNode('b'), isTrue);
      expect(g.stats()['nodes'], 2);
      expect(g.stats()['edges'], 0);
      expect(g.neighbors('a'), isEmpty);
      expect(g.shortestPath('a', 'c'), isEmpty);
    });

    test('removeNode 不存在的 id 返回 false', () {
      expect(MemoryGraph().removeNode('zzz'), isFalse);
    });

    test('addEdge 端点不存在时自动补建占位节点', () {
      final g = MemoryGraph()
        ..addEdge(const GraphEdge(from: 'x', to: 'y', relation: 'r'));
      expect(g.stats()['nodes'], 2);
      expect(g.stats()['edges'], 1);
      expect(g.neighbors('x'), hasLength(1));
      expect(g.neighbors('x').first.kind, 'placeholder');
      expect(g.clustersByKind()['placeholder']?.length, 2);
    });

    test('addEdge 端点为空则忽略整条边', () {
      final g = MemoryGraph()
        ..addEdge(const GraphEdge(from: '', to: 'y'));
      expect(g.stats()['nodes'], 0);
      expect(g.stats()['edges'], 0);
    });

    test('neighbors 无向、去重、按边顺序；不存在返回空', () {
      final g = MemoryGraph()
        ..addNode(_a)
        ..addNode(_b)
        ..addNode(_c)
        ..addEdge(const GraphEdge(from: 'a', to: 'b'))
        ..addEdge(const GraphEdge(from: 'c', to: 'a'))
        ..addEdge(const GraphEdge(from: 'a', to: 'b'));
      expect(g.neighbors('a').map((n) => n.id).toSet(), <String>{'b', 'c'});
      expect(g.neighbors('a'), hasLength(2));
      expect(g.neighbors('zzz'), isEmpty);
    });

    test('edgesOf 含自环且返回副本，不影响内部', () {
      final g = MemoryGraph()
        ..addNode(_a)
        ..addEdge(const GraphEdge(from: 'a', to: 'a', relation: 'self'))
        ..addEdge(const GraphEdge(from: 'a', to: 'b'));
      expect(g.edgesOf('a'), hasLength(2));
      expect(g.edgesOf('a').first.relation, 'self');
      g.edgesOf('a').clear();
      expect(g.edgesOf('a'), hasLength(2));
      expect(g.edgesOf('zzz'), isEmpty);
    });
  });

  // -------------------------------------------------------------------------
  group('MemoryGraph BFS / 自环 / 孤立点', () {
    test('shortestPath 直连', () {
      final g = MemoryGraph()..addEdge(const GraphEdge(from: 'a', to: 'b'));
      expect(g.shortestPath('a', 'b'), <String>['a', 'b']);
    });

    test('shortestPath 多级 BFS 走最短路径', () {
      final g = _chain()
        ..addEdge(const GraphEdge(from: 'a', to: 'd'))
        ..addEdge(const GraphEdge(from: 'd', to: 'e'))
        ..addEdge(const GraphEdge(from: 'e', to: 'c'));
      expect(g.shortestPath('a', 'c'), <String>['a', 'b', 'c']);
    });

    test('shortestPath 无路径返回空列表', () {
      final g = MemoryGraph()
        ..addEdge(const GraphEdge(from: 'a', to: 'b'))
        ..addNode(_c);
      expect(g.shortestPath('a', 'c'), isEmpty);
    });

    test('shortestPath from==to 返回单点，节点不存在返回空', () {
      final g = MemoryGraph()..addNode(_a);
      expect(g.shortestPath('a', 'a'), <String>['a']);
      expect(g.shortestPath('zzz', 'zzz'), isEmpty);
    });

    test('shortestPath 端点不存在 / 空串一律空', () {
      final g = _chain();
      expect(g.shortestPath('a', 'zzz'), isEmpty);
      expect(g.shortestPath('', 'a'), isEmpty);
      expect(g.shortestPath('b', ''), isEmpty);
    });

    test('shortestPath 无向：反向同样可达', () {
      expect(_chain().shortestPath('c', 'a'), <String>['c', 'b', 'a']);
    });

    test('自环：一条边、邻居为自身、不算孤立点', () {
      final g = MemoryGraph()
        ..addEdge(const GraphEdge(from: 's', to: 's'));
      expect(g.stats()['nodes'], 1);
      expect(g.stats()['edges'], 1);
      expect(g.neighbors('s').map((n) => n.id), <String>['s']);
      expect(g.shortestPath('s', 's'), <String>['s']);
      expect(g.stats()['isolated'], 0);
    });

    test('clustersByKind 按 kind 分组', () {
      final g = MemoryGraph()
        ..addNode(const GraphNode(id: 'a', kind: 'fact'))
        ..addNode(const GraphNode(id: 'b', kind: 'fact'))
        ..addNode(const GraphNode(id: 'c', kind: 'tag'));
      final c = g.clustersByKind();
      expect(c['fact'], <String>['a', 'b']);
      expect(c['tag'], <String>['c']);
    });

    test('stats 孤点数 / 边数 / by_kind 计数', () {
      final g = MemoryGraph()
        ..addNode(_a)
        ..addNode(_b)
        ..addNode(_c)
        ..addNode(const GraphNode(id: 'd', kind: 'fact'))
        ..addEdge(const GraphEdge(from: 'a', to: 'b'))
        ..addEdge(const GraphEdge(from: 'c', to: 'c'));
      final s = g.stats();
      expect(s['nodes'], 4);
      expect(s['edges'], 2);
      expect(s['isolated'], 1); // 仅 d
      expect(s['by_kind'], isA<Map<String, int>>());
      expect((s['by_kind'] as Map)['fact'], 1);
    });
  });

  // -------------------------------------------------------------------------
  group('MemoryGraph JSON 往返 / fromMemories 容错', () {
    test('toJson → fromJson 往返节点、边、路径一致', () {
      final g = MemoryGraph()
        ..addNode(const GraphNode(id: 'a', label: 'A', kind: 'fact'))
        ..addNode(const GraphNode(id: 'b', label: 'B', kind: 'tag'))
        ..addEdge(const GraphEdge(
            from: 'a', to: 'b', relation: 'r', weight: 0.5));
      final j = g.toJson();
      expect(jsonEncode(j), isA<String>());
      final back = MemoryGraph.fromJson(jsonDecode(jsonEncode(j)));
      expect(back.stats()['nodes'], 2);
      expect(back.stats()['edges'], 1);
      expect(back.neighbors('a').map((n) => n.id), <String>['b']);
      expect(back.shortestPath('a', 'b'), <String>['a', 'b']);
      expect(jsonEncode(back.toJson()), jsonEncode(j));
    });

    test('fromJson 非 Map/List 返回空图且不抛', () {
      for (final bad in <dynamic>[null, 42, 'x', true]) {
        expect(() => MemoryGraph.fromJson(bad), returnsNormally);
        expect(MemoryGraph.fromJson(bad).stats()['nodes'], 0);
      }
      expect(MemoryGraph.fromJson(<dynamic>[1, null, 'z']).stats()['nodes'],
          0);
      expect(MemoryGraph.fromJson(<String, dynamic>{}).stats()['nodes'], 0);
    });

    test('fromJson 跳过脏节点 / 脏边', () {
      final g = MemoryGraph.fromJson(<String, dynamic>{
        'nodes': <dynamic>[
          <String, dynamic>{'id': 'a'},
          null,
          <String, dynamic>{'label': 'no-id'},
          7,
        ],
        'edges': <dynamic>[
          <String, dynamic>{'from': 'a', 'to': 'b'},
          <String, dynamic>{'from': '', 'to': 'a'},
          'bad',
        ],
      });
      expect(g.stats()['nodes'], 2); // a + 自动补建的 b
      expect(g.stats()['edges'], 1);
    });

    test('fromJson 顶层为节点数组时兼容', () {
      final g = MemoryGraph.fromJson(<dynamic>[
        <String, dynamic>{'id': 'a'},
        <String, dynamic>{'id': 'b'},
      ]);
      expect(g.stats()['nodes'], 2);
      expect(g.stats()['edges'], 0);
    });

    test('fromMemories 正常：记忆节点 + tag 节点 + 共享 tag 连通', () {
      final g = MemoryGraph.fromMemories(<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'm1',
          'title': '喜欢 Dart',
          'content': '用户喜欢 Dart',
          'tags': <String>['lang', 'pref'],
          'space': 'default',
        },
        <String, dynamic>{
          'id': 'm2',
          'title': '住北京',
          'content': '用户住在北京',
          'tags': <String>['pref', 'geo'],
          'space': 'default',
        },
      ]);
      expect(g.stats()['nodes'], 5); // m1,m2 + tag:lang/pref/geo
      expect(g.stats()['edges'], 4);
      expect(g.neighbors('m1').map((n) => n.id).toSet(),
          <String>{'tag:lang', 'tag:pref'});
      expect(g.shortestPath('m1', 'm2'), isNotEmpty);
      expect(g.clustersByKind().containsKey('tag'), isTrue);
    });

    test('fromMemories 容错：脏元素 / tags 字符串 / 缺 id / links', () {
      final g = MemoryGraph.fromMemories(<Map<String, dynamic>>[
        <String, dynamic>{
          'title': '无 id',
          'content': '内容',
          'tags': 'a,b，c',
          'space': 's1',
        },
        <String, dynamic>{'id': 'm2', 'tags': <dynamic>[null, 3, 'ok']},
        <String, dynamic>{
          'id': 'm3',
          'links': <String>['m2'],
        },
        <String, dynamic>{
          'id': 'm4',
          'kind': 'fact',
          'content': 42,
          'tags': 42,
        },
      ]);
      expect(g.stats()['nodes'], greaterThanOrEqualTo(7));
      expect(g.shortestPath('m3', 'm2'), <String>['m3', 'm2']);
      expect(g.clustersByKind().containsKey('fact'), isTrue);
    });

    test('fromMemories 空列表返回空图', () {
      final g = MemoryGraph.fromMemories(<Map<String, dynamic>>[]);
      expect(g.stats()['nodes'], 0);
      expect(g.stats()['edges'], 0);
    });

    test('fromMemories label 回落 content、kind 回落 space、props 保留', () {
      final g = MemoryGraph.fromMemories(<Map<String, dynamic>>[
        <String, dynamic>{'id': 'm', 'content': '很长的内容', 'space': 'work'},
      ]);
      final nodes = g.toJson()['nodes'] as List;
      expect(nodes, hasLength(1));
      final n = nodes.first as Map;
      expect(n['label'], '很长的内容');
      expect(n['kind'], 'work');
      final props = n['props'] as Map;
      expect(props['content'], '很长的内容');
      expect(props['space'], 'work');
      expect(props['tags'], isEmpty);
    });
  });

  // -------------------------------------------------------------------------
  group('ToolPkgManifest 解析', () {
    test('tryParse 正常字段 + 分隔字符串数组 + JSON 往返', () {
      final m = ToolPkgManifest.tryParse(<String, dynamic>{
        'name': 'my_pkg',
        'version': '1.2.3',
        'description': '本地工具包',
        'tools': <String>['alpha', 'beta'],
        'providers': 'p1,p2',
        'hooks': <String>['h1'],
        'permissions': <String>['file_read'],
      });
      expect(m, isNotNull);
      expect(m!.name, 'my_pkg');
      expect(m.version, '1.2.3');
      expect(m.tools, <String>['alpha', 'beta']);
      expect(m.providers, <String>['p1', 'p2']);
      expect(m.hooks, <String>['h1']);
      expect(m.permissions, <String>['file_read']);
      final back =
          ToolPkgManifest.tryParse(jsonDecode(jsonEncode(m.toJson())));
      expect(back, isNotNull);
      expect(jsonEncode(back!.toJson()), jsonEncode(m.toJson()));
    });

    test('tryParse 非 Map 返回 null，不抛异常', () {
      for (final bad in <dynamic>[null, 'x', 7, <dynamic>[1]]) {
        expect(() => ToolPkgManifest.tryParse(bad), returnsNormally);
        expect(ToolPkgManifest.tryParse(bad), isNull);
      }
    });

    test('tryParse 字段错类型 / 缺失全兜底为空', () {
      final m = ToolPkgManifest.tryParse(<String, dynamic>{
        'name': 42,
        'version': null,
        'tools': 3,
      });
      expect(m, isNotNull);
      expect(m!.name, '42');
      expect(m.version, '');
      expect(m.tools, isEmpty);
      expect(m.description, '');
    });
  });

  // -------------------------------------------------------------------------
  group('validateToolPkg 校验', () {
    test('合法 manifest → ok=true 且 errors/warnings 均空', () {
      final v = validateToolPkg(<String, dynamic>{
        'name': 'my_pkg',
        'version': '1.2.3',
        'description': 'x',
        'tools': <String>['alpha'],
        'permissions': <String>['file_read'],
      });
      expect(v['ok'], isTrue);
      expect(v['errors'], isEmpty);
      expect(v['warnings'], isEmpty);
    });

    test('① 空 name / version → errors', () {
      final v =
          validateToolPkg(<String, dynamic>{'name': '', 'version': ''});
      expect(v['ok'], isFalse);
      final errs = (v['errors'] as List).join();
      expect(errs, contains('name'));
      expect(errs, contains('version'));
    });

    test('② version 非 x.y.z 一律拒绝', () {
      for (final bad in <String>[
        '1.0',
        'v1.0.0',
        '1.0.0-beta',
        'a.b.c',
        '1.2.3.4'
      ]) {
        final v = validateToolPkg(
            <String, dynamic>{'name': 'ok', 'version': bad});
        expect(v['ok'], isFalse, reason: bad);
        expect((v['errors'] as List).join(), contains('x.y.z'),
            reason: bad);
      }
    });

    test('③ 名称非法字符一律拒绝', () {
      for (final bad in <String>['my pkg', '-lead', '中文名', 'a/b', 'a:b']) {
        final v = validateToolPkg(
            <String, dynamic>{'name': bad, 'version': '1.0.0'});
        expect(v['ok'], isFalse, reason: bad);
        expect((v['errors'] as List).join(), contains('非法字符'),
            reason: bad);
      }
    });

    test('④ 工具名与内置保留名冲突 → error', () {
      final v = validateToolPkg(<String, dynamic>{
        'name': 'ok',
        'version': '1.0.0',
        'tools': <String>['alpha', 'read_file', 'deep_research'],
      });
      expect(v['ok'], isFalse);
      final errs = (v['errors'] as List).join();
      expect(errs, contains('read_file'));
      expect(errs, contains('deep_research'));
      expect(errs.contains('alpha'), isFalse);
      expect(reservedToolNames.contains('read_file'), isTrue);
    });

    test('⑤ 远程 URL 字段一律拒绝，error 明确写「在线市场/远程下载永久排除」',
        () {
      for (final key in <String>[
        'url',
        'downloadUrl',
        'remoteUrl',
        'download_url',
        'remote-url',
        'URL'
      ]) {
        final v = validateToolPkg(<String, dynamic>{
          'name': 'ok',
          'version': '1.0.0',
          key: '', // 即使值为空也拒绝（红线从严）
        });
        expect(v['ok'], isFalse, reason: key);
        expect((v['errors'] as List).join(),
            contains('在线市场/远程下载永久排除'),
            reason: key);
      }
    });

    test('validateToolPkg 非 Map 输入 ok=false 且不抛', () {
      for (final bad in <dynamic>[null, 42, 'x', <dynamic>[1]]) {
        late Map<String, dynamic> v;
        expect(() => v = validateToolPkg(bad), returnsNormally);
        expect(v['ok'], isFalse);
        expect((v['errors'] as List).isNotEmpty, isTrue);
        expect(v['warnings'], isEmpty);
      }
    });

    test('⑥ 白名单外权限给 warning 但 ok 仍为 true', () {
      final v = validateToolPkg(<String, dynamic>{
        'name': 'ok',
        'version': '1.0.0',
        'permissions': <String>['file_read', 'root_access', 'net_all'],
      });
      expect(v['ok'], isTrue);
      expect(v['errors'], isEmpty);
      final warns = (v['warnings'] as List).join();
      expect(warns, contains('root_access'));
      expect(warns, contains('net_all'));
      expect(warns.contains('file_read'), isFalse);
      expect(knownPermissions.contains('file_read'), isTrue);
    });

    test('多条错误可同时出现', () {
      final v = validateToolPkg(<String, dynamic>{
        'name': 'bad name',
        'version': 'x',
        'tools': <String>['read_file'],
        'downloadUrl': 'https://example.invalid/x',
      });
      expect(v['ok'], isFalse);
      expect((v['errors'] as List).length, greaterThanOrEqualTo(4));
    });
  });

  // -------------------------------------------------------------------------
  group('toolPkgInstallPlan / filterPermissions / toolPkgSummary', () {
    test('installPlan 五键结构 + 纯本地 runtime', () {
      final plan = toolPkgInstallPlan(_pkg());
      expect(plan.keys.toSet(), <String>{
        'tools',
        'providers',
        'hooks',
        'runtime',
        'skipped',
      });
      expect(plan['tools'], <String>['alpha', 'beta']);
      expect(plan['providers'], <String>['p1']);
      expect(plan['hooks'], <String>['h1']);
      expect(plan['skipped'], isEmpty);
      final rt = plan['runtime'] as Map<String, dynamic>;
      expect(rt['mode'], 'local');
      expect(rt['online'], isFalse);
      expect(rt['package'], 'my_pkg');
      expect(rt['version'], '1.2.3');
      expect(rt['tool_count'], 2);
      expect(rt['permissions'], <String>['file_read', 'memory_write']);
    });

    test('enabledTools 非空时只注册交集，其余进 skipped', () {
      final plan = toolPkgInstallPlan(_pkg(),
          enabledTools: <String>['beta', 'zzz']);
      expect(plan['tools'], <String>['beta']);
      expect(plan['skipped'], containsAll(<String>['alpha']));
      expect((plan['runtime'] as Map)['tool_count'], 1);
    });

    test('enabledTools 为空时全量注册', () {
      final plan = toolPkgInstallPlan(_pkg(), enabledTools: <String>[]);
      expect(plan['tools'], <String>['alpha', 'beta']);
      expect(plan['skipped'], isEmpty);
    });

    test('installPlan 跳过保留名工具', () {
      final m = ToolPkgManifest(
        name: 'p',
        version: '1.0.0',
        tools: <String>['ok_tool', 'read_file'],
      );
      final plan = toolPkgInstallPlan(m);
      expect(plan['tools'], <String>['ok_tool']);
      expect(plan['skipped'], contains('read_file'));
    });

    test('filterPermissions 裁剪到交集（以 manifest 顺序为准）', () {
      final m = ToolPkgManifest(
        name: 'p',
        version: '1.0.0',
        permissions: <String>['file_read', 'memory_write', 'ui_render'],
      );
      expect(
          filterPermissions(m,
              <String>['memory_write', 'file_read', 'extra']),
          <String>['file_read', 'memory_write']);
    });

    test('filterPermissions 无交集 / granted 空 / manifest 去重', () {
      final m = ToolPkgManifest(
        name: 'p',
        version: '1.0.0',
        permissions: <String>['file_read', 'memory_write'],
      );
      expect(filterPermissions(m, <String>[]), isEmpty);
      expect(filterPermissions(m, <String>['none']), isEmpty);
      final dup = ToolPkgManifest(
        name: 'p',
        version: '1.0.0',
        permissions: <String>['file_read', 'file_read'],
      );
      expect(filterPermissions(dup, <String>['file_read']),
          <String>['file_read']);
    });

    test('toolPkgSummary 单行含名称/版本/描述/计数', () {
      final s = toolPkgSummary(_pkg());
      expect(s, contains('my_pkg@1.2.3'));
      expect(s, contains('本地工具包'));
      expect(s.contains('\n'), isFalse);
      expect(s, contains('工具 2'));
      expect(s, contains('Provider 1'));
      expect(s, contains('Hook 1'));
      expect(s, contains('权限 2'));
    });

    test('toolPkgSummary 无描述 / 描述含换行均回落为单行', () {
      final m = ToolPkgManifest(
        name: 'p',
        version: '0.0.1',
        description: '第一行\n第二行',
      );
      expect(toolPkgSummary(m).contains('\n'), isFalse);
      final empty =
          toolPkgSummary(const ToolPkgManifest(name: 'p', version: '0.0.1'));
      expect(empty, contains('（无描述）'));
    });
  });
}

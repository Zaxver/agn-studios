// v1.4.28 · 第 2 期「主循环可自主调用」工具层。
//
// 设计原则（G7 不冒充完成 / G1 rust+flutter / G8 在线市场永久排除）：
//  - 这一层只做「工具声明 + 参数校验 + 结果格式化」，所有真实能力通过回调注入，
//    由 llm.dart 接到真实实现（上游委派 / Rust QR / 本地 REST），不伪造结果。
//  - 与 v1.4.27 的 agent_tools.dart 同构：纯函数、零 IO、零外部依赖，便于单测。
//  - 子 Agent 委派带深度/循环防护（sub_agent.dart 的 validateDelegation 由
//    llm.dart 接真实校验）；本层只做参数归一化与输出裁剪。
library;

import 'dart:convert';

/// v1.4.28 注册进主循环的工具名集合（llm.dart default 分支据此分派）。
const Set<String> v1428ToolNames = <String>{
  'delegate_agent',
  'delegate_parallel',
  'memory_graph_query',
  'model_catalog_search',
  'tool_pkg_validate',
  'qr_matrix',
  'render_config_get',
};

/// v1.4.28 追加到 `_toolSchemas()` 末尾的 function calling 声明。
List<Map<String, dynamic>> v1428ToolSchemas() {
  Map<String, dynamic> fn(String name, String desc,
          Map<String, dynamic> props,
          {List<String>? req}) =>
      <String, dynamic>{
        'type': 'function',
        'function': <String, dynamic>{
          'name': name,
          'description': desc,
          'parameters': <String, dynamic>{
            'type': 'object',
            'properties': props,
            if (req != null) 'required': req,
          },
        },
      };
  return <Map<String, dynamic>>[
    fn(
        'delegate_agent',
        '把子任务委派给一个已注册的子 Agent 独立执行（真实上游调用，带深度与循环防护）。'
        '无可用模型/Key 或触发防护时如实失败，不伪造结果。',
        <String, dynamic>{
          'task': {'type': 'string', 'description': '要委派的子任务'},
          'agent_id': {
            'type': 'string',
            'description': '目标子 Agent id；留空则按任务关键词自动匹配'
          },
          'context': {'type': 'string', 'description': '可选的精简上下文摘要'},
        },
        req: <String>['task']),
    fn(
        'delegate_parallel',
        '把多个子任务并行委派给多个子 Agent 同时执行（每个子 Agent 默认绑定不同的 '
        'API Key，适配免费站每 Key 独立限流：Key 足够时各持一 Key 互不冲突，'
        'Key 不足时自动循环复用）。适合可拆分且互不依赖的批量任务（如多主题检索、'
        '多文件分析）。单项失败不影响其他任务，结果逐项归并返回。',
        <String, dynamic>{
          'tasks': {
            'type': 'array',
            'description': '子任务数组；每项含 task（必填）与 agent_id / '
                'context（可选，agent_id 留空自动匹配）',
            'items': {
              'type': 'object',
              'properties': {
                'task': {'type': 'string'},
                'agent_id': {'type': 'string'},
                'context': {'type': 'string'},
              },
            },
          },
        },
        req: <String>['tasks']),
    fn(
        'memory_graph_query',
        '查询本地记忆图谱：节点数、按类型聚类、指定节点的邻居或两点间最短关联路径',
        <String, dynamic>{
          'action': {
            'type': 'string',
            'description': 'stats | clusters | neighbors | path',
          },
          'id': {'type': 'string', 'description': 'neighbors 用'},
          'from': {'type': 'string', 'description': 'path 起点'},
          'to': {'type': 'string', 'description': 'path 终点'},
        },
        req: <String>['action']),
    fn(
        'model_catalog_search',
        '检索内置 models.dev 目录快照（非实时），按 provider / 模型名 / 能力关键词匹配',
        <String, dynamic>{
          'query': {'type': 'string', 'description': '搜索关键词，可留空返回全部'},
        }),
    fn(
        'tool_pkg_validate',
        '校验一个本地 ToolPkg manifest（仅本地包；含远程下载/在线分发字段一律拒绝）',
        <String, dynamic>{
          'manifest': {'type': 'object', 'description': '本地包 manifest'},
        },
        req: <String>['manifest']),
    fn(
        'qr_matrix',
        '用 Rust QR 引擎把文本编码成真实二维码矩阵（返回尺寸与 0/1 模块）。'
        '.so 不可用或超长时如实返回 ok:false，不伪造二维码',
        <String, dynamic>{
          'text': {'type': 'string', 'description': '要编码的文本'},
          'ecc': {
            'type': 'integer',
            'description': '纠错级别 0=L 1=M 2=Q 3=H，默认 0'
          },
        },
        req: <String>['text']),
    fn('render_config_get', '读取当前渲染配置（mermaid / 引用高亮 / 代码行号 / 思考展开行数等）',
        <String, dynamic>{}),
  ];
}

/// v1.4.28 工具执行器：全部真实能力由回调注入，失败如实写进输出。
///
/// 返回给主循环的文本（与 v1.4.27 `runAdvancedTool` 一致：以 `错误：` 开头
/// 表示失败）。llm.dart 的 `_runTool` 会包装成 `{success, output}`。
Future<String> runV1428Tool(
  String name,
  Map<String, dynamic> args, {
  required Future<Map<String, dynamic>> Function(
          String agentId, String task, int depth, List<String> chain,
          String? context)
      delegate,
  required Future<Map<String, dynamic>> Function(
          List<Map<String, dynamic>> tasks)
      delegateParallel,
  required Map<String, dynamic> Function() memoryGraph,
  required List<Map<String, dynamic>> Function(String query) catalogSearch,
  required Map<String, dynamic> Function(dynamic manifest) validatePkg,
  required Map<String, dynamic> Function(String text, int ecc) qr,
  required Map<String, dynamic> Function() renderConfig,
}) async {
  String clip(String s) => s.length > 6000 ? '${s.substring(0, 6000)}\n…（已裁剪）' : s;
  try {
    switch (name) {
      case 'delegate_parallel':
        // v1.4.34 审计 R1：多-Key 并行委派（delegateParallel 回调注入）。
        final rawTasks = args['tasks'];
        if (rawTasks is! List || rawTasks.isEmpty) {
          return '错误：缺少参数「tasks」（非空数组）';
        }
        final tasks = <Map<String, dynamic>>[
          for (final t in rawTasks)
            if (t is Map) Map<String, dynamic>.from(t),
        ];
        if (tasks.isEmpty) return '错误：tasks 数组中无有效条目';
        final r = await delegateParallel(tasks);
        if (r['ok'] != true) {
          return '错误：并行委派失败：${r['error'] ?? '全部任务失败（详见 summary）'}';
        }
        return clip('并行委派完成：${r['succeeded']}/${r['total']} 成功'
            '${r['keys_reused'] == true ? '（Key 不足已复用）' : ''}：\n'
            '${r['summary'] ?? ''}');
      case 'delegate_agent':
        final task = (args['task'] ?? '').toString().trim();
        if (task.isEmpty) return '错误：缺少参数「task」';
        final r = await delegate(
          (args['agent_id'] ?? '').toString(),
          task,
          int.tryParse((args['depth'] ?? 0).toString()) ?? 0,
          ((args['chain'] as List?) ?? const <dynamic>[])
              .map((x) => x.toString())
              .toList(),
          args['context']?.toString(),
        );
        if (r['ok'] != true) {
          return '错误：子 Agent 委派失败：${r['error'] ?? r['output'] ?? '未知原因'}';
        }
        return clip('子 Agent ${r['agentId'] ?? '-'} 完成任务'
            '${r['elapsedMs'] != null ? '（${r['elapsedMs']} ms）' : ''}：\n'
            '${r['output'] ?? ''}');

      case 'memory_graph_query':
        final g = memoryGraph();
        final action = (args['action'] ?? 'stats').toString().toLowerCase();
        final graph = g['graph'];
        if (graph is! Map) return '错误：记忆图谱不可用';
        final nodes = (graph['nodes'] as List?) ?? const <dynamic>[];
        final edges = (graph['edges'] as List?) ?? const <dynamic>[];
        switch (action) {
          case 'stats':
            return clip('记忆图谱：${nodes.length} 节点 / ${edges.length} 关系。'
                '统计：${jsonEncode(g['stats'] ?? {})}');
          case 'clusters':
            return clip('按类型聚类：${jsonEncode(g['stats']?['by_kind'] ?? {})}');
          case 'neighbors':
            final id = (args['id'] ?? '').toString();
            if (id.isEmpty) return '错误：neighbors 需要 id';
            final n = <String>{};
            for (final e in edges) {
              if (e is! Map) continue;
              if (e['from'] == id) n.add((e['to'] ?? '').toString());
              if (e['to'] == id) n.add((e['from'] ?? '').toString());
            }
            return clip('节点 $id 的邻居（${n.length}）：${n.join(', ')}');
          case 'path':
            final from = (args['from'] ?? '').toString();
            final to = (args['to'] ?? '').toString();
            if (from.isEmpty || to.isEmpty) return '错误：path 需要 from 与 to';
            // BFS 由本层完成（纯数据），与 memory_graph.dart 的算法一致。
            final adj = <String, List<String>>{};
            for (final e in edges) {
              if (e is! Map) continue;
              final a = (e['from'] ?? '').toString();
              final b = (e['to'] ?? '').toString();
              if (a.isEmpty || b.isEmpty) continue;
              (adj.putIfAbsent(a, () => <String>[])).add(b);
              (adj.putIfAbsent(b, () => <String>[])).add(a);
            }
            final q = <String>[from];
            final prev = <String, String?>{from: null};
            while (q.isNotEmpty && !prev.containsKey(to)) {
              final cur = q.removeAt(0);
              for (final nx in adj[cur] ?? const <String>[]) {
                if (prev.containsKey(nx)) continue;
                prev[nx] = cur;
                q.add(nx);
              }
            }
            if (!prev.containsKey(to)) return '节点 $from 与 $to 之间无关联路径';
            final path = <String>[];
            String? c = to;
            while (c != null) {
              path.insert(0, c);
              c = prev[c];
            }
            return clip('关联路径：${path.join(' → ')}');
          default:
            return '错误：未知 action「$action」，可用 stats/clusters/neighbors/path';
        }

      case 'model_catalog_search':
        final q = (args['query'] ?? '').toString().trim();
        final hits = catalogSearch(q);
        if (hits.isEmpty) return '目录快照中无匹配（未伪造实时数据）';
        return clip('内置目录命中 ${hits.length} 条（非实时快照）：\n'
            '${hits.take(20).map((m) => '- ${m['provider']}/${m['id']} ${m['name'] ?? ''}'
                '${m['contextWindow'] != null ? ' ctx=${m['contextWindow']}' : ''}').join('\n')}');

      case 'tool_pkg_validate':
        final m = args['manifest'];
        if (m == null) return '错误：缺少 manifest';
        final v = validatePkg(m);
        final ok = v['ok'] == true;
        final errs = (v['errors'] as List?) ?? const <dynamic>[];
        final warns = (v['warnings'] as List?) ?? const <dynamic>[];
        return clip('ToolPkg 校验：${ok ? '通过' : '拒绝'}\n'
            '错误：${errs.isEmpty ? '无' : errs.join(' / ')}\n'
            '警告：${warns.isEmpty ? '无' : warns.join(' / ')}'
            '${ok ? '' : '\n（在线分发/远程下载字段按 G8 永久排除）'}');

      case 'qr_matrix':
        final text = (args['text'] ?? '').toString().trim();
        if (text.isEmpty) return '错误：缺少 text';
        final ecc = (int.tryParse((args['ecc'] ?? 0).toString()) ?? 0).clamp(0, 3);
        final r = qr(text, ecc);
        if (r['ok'] != true) {
          return '错误：QR 编码不可用：${r['error'] ?? 'Rust 引擎未就绪'}（未伪造二维码）';
        }
        final size = r['size'];
        return 'QR 编码成功：$size × $size 矩阵，ecc=${r['ecc'] ?? 'L'}，'
            'version=${r['version'] ?? '-'}（模块矩阵见 /api/qr/matrix，前端 QrCodeView 渲染）';

      case 'render_config_get':
        return clip('当前渲染配置：${jsonEncode(renderConfig())}');

      default:
        return '错误：未知 v1.4.28 工具「$name」';
    }
  } catch (e) {
    return '错误：执行异常 $e';
  }
}

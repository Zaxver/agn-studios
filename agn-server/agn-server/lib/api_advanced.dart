/// v1.4.26 高级设置 REST 聚合层：transformer 链 / 渲染配置 / 工具运行时
/// （Hook、沙箱、计划）/ 工具统计 / 后台任务板 / 深度搜索 / 记忆 / 辅助工具。
///
/// 与 ApiExtras 同构：配置统一落在 store.config['advanced']，写入后
/// markDirty() 落盘；精确路由注册在 /api/ 通配 mount 之前。
/// 所有「未配置」路径返回真实默认值或明确错误，绝不伪造结果。
library;

import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'llm.dart';
import 'research_kit.dart';
import 'search_service.dart';
import 'store.dart';
import 'tool_runtime.dart';
import 'transformers.dart';
import 'version.dart';
/// v5 审计 P1-20：WebUI 参数页 effort 下拉六档（与前端 effort_slider
/// kEffortLevels / model_config 思考档位语义对齐；P2-35 统一后同源）。
const List<String> kWebUiEffortLevels = [
  'off',
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
];
class ApiAdvanced {
  ApiAdvanced(this.store, {this.llm, this.workspaceDir = ''});

  final Store store;
  final LlmService? llm;
  final String workspaceDir;

  // ---------------- 注册 ----------------

  void register(Router root) {
    root.get('/api/advanced/config', _getConfig);
    // 审计 2026-11 §二.11：同会话多模型对比（同一 prompt 发给多个模型）。
    root.post('/api/advanced/compare', _compareModels);
    root.get('/api/advanced/transformers', _getTransformers);
    root.post('/api/advanced/transformers', _setTransformers);
    root.get('/api/advanced/render-config', _getRenderConfig);
    root.post('/api/advanced/render-config', _setRenderConfig);
    root.get('/api/advanced/tool-runtime', _getToolRuntime);
    root.post('/api/advanced/tool-runtime', _setToolRuntime);
    root.get('/api/advanced/tool-stats', _getToolStats);
    root.get('/api/advanced/tasks', _getTasks);
    root.post('/api/advanced/tasks', _addTask);
    root.delete('/api/advanced/tasks/<id>', _deleteTask);
    root.post('/api/advanced/research', _research);
    root.get('/api/advanced/memory/spaces', _getMemorySpaces);
    root.post('/api/advanced/memory/spaces', _setMemorySpaces);
    root.post('/api/advanced/memory/consolidate', _consolidateMemories);
    root.post('/api/advanced/assist', _assist);
  }

  // ---------------- 通用辅助 ----------------

  Response _json(Object? obj, [int status = 200]) => Response(status,
      body: jsonEncode(obj),
      headers: {'content-type': 'application/json; charset=utf-8'});

  Future<Map<String, dynamic>> _body(Request req) async {
    try {
      final txt = await req.readAsString();
      if (txt.isEmpty) return <String, dynamic>{};
      final j = jsonDecode(txt);
      return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  Map<String, dynamic> _advanced() {
    final cur = store.config['advanced'];
    if (cur is Map) return Map<String, dynamic>.from(cur);
    final fresh = <String, dynamic>{};
    store.config['advanced'] = fresh;
    return fresh;
  }

  void _write(Map<String, dynamic> a) {
    store.config['advanced'] = a;
    store.markDirty();
  }

  List<Map<String, dynamic>> _rules(String key) {
    final v = store.config['advanced'];
    if (v is! Map || v[key] is! List) return <Map<String, dynamic>>[];
    return (v[key] as List)
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  /// 工具运行时默认配置（真实缺省值，不是伪造数据）。
  /// 不含 tool_cancellable：缺省时 runtimePlanFor 视为「全部可取消」。
  Map<String, dynamic> _defaultToolRuntimeCfg() => <String, dynamic>{
        'tool_timeouts': <String, dynamic>{},
        'tool_retries': <String, dynamic>{},
        'tool_backoff_ms': 300,
        'tool_hooks': <Map<String, dynamic>>[],
        'sandbox_roots': <String>[],
        'permissions': <String, dynamic>{},
      };

  Map<String, dynamic> _toolRuntimeCfg() {
    final a = store.config['advanced'];
    if (a is! Map || a['tool_runtime'] is! Map) {
      return _defaultToolRuntimeCfg();
    }
    return <String, dynamic>{
      ..._defaultToolRuntimeCfg(),
      ...Map<String, dynamic>.from(a['tool_runtime'] as Map),
    };
  }

  static const List<String> _previewTools = <String>[
    'terminal', 'execute_shell', 'read_file', 'write_file', 'delete_file',
    'http_request', 'web_search', 'parse_document', 'message_search',
  ];

  // ---------------- 聚合配置 ----------------

  /// 审计 2026-11 §二.11：同会话多模型对比。
  /// body: {prompt: string, models?: [modelId...]}（models 省略 = 全部启用模型）
  /// 返回逐模型 {model, ok, content, duration_ms, error?}（独立容错）。
  Future<Response> _compareModels(Request req) async {
    final b = await _body(req);
    final prompt = (b['prompt'] ?? '').toString();
    if (prompt.trim().isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '缺少 prompt',
      }, 400);
    }
    final svc = llm;
    if (svc == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'LLM 服务未初始化',
      }, 503);
    }
    final models = (b['models'] as List? ?? const [])
        .map((e) => e.toString())
        .toList();
    final results = await svc.compareModels(prompt, models);
    return _json(<String, dynamic>{
      'ok': true,
      'prompt': prompt,
      'results': results,
    });
  }

  Response _getConfig(Request req) {
    final a = _advanced();
    final spaces = a['memory_spaces'] is List
        ? (a['memory_spaces'] as List)
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList()
        : <Map<String, dynamic>>[];
    // renderConfigSummary 形参是 Map<String, dynamic>（非 dynamic），
    // 必须先归一化再传，未配置时 a['render_config'] 为 null 会触发类型错误。
    final renderCfg = normalizeRenderConfig(a['render_config']);
    // v5 审计 P1-20：WebUI 参数页三死控件接线——effortSelect /
    // sysPromptSelect / streamToggle 一直读不到数据（本响应此前无
    // efforts / system_prompts / stream 键），下拉恒空、开关恒默认。
    final efforts = kWebUiEffortLevels;
    final prompts = store.personas
        .map((p) => (p['name'] ?? '').toString())
        .where((n) => n.isNotEmpty)
        .toList();
    final g = store.config['general'] is Map
        ? Map<String, dynamic>.from(store.config['general'] as Map)
        : <String, dynamic>{};
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'transformers': _rules('transformers'),
      'default_transformers': defaultTransformers(),
      'render_config': renderCfg,
      'render_config_summary': renderConfigSummary(renderCfg),
      'tool_runtime': _toolRuntimeCfg(),
      'memory_spaces': spaces,
      'assist_kinds': _assistKinds,
      // P1-20：三控件数据源（web_ui_js.dart loadAdvancedConfig 读取）
      'efforts': efforts,
      'system_prompts': prompts,
      'stream': g['stream'] != false,
    });
  }

  // ---------------- Transformer 链 ----------------

  Response _getTransformers(Request req) => _json(<String, dynamic>{
        'ok': true,
        'rules': _rules('transformers'),
        'defaults': defaultTransformers(),
      });

  Future<Response> _setTransformers(Request req) async {
    final b = await _body(req);
    final rules = b['rules'];
    if (rules is! List) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'rules 必须是数组',
      }, 400);
    }
    final a = _advanced();
    a['transformers'] = rules
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
    _write(a);
    return _json(<String, dynamic>{
      'ok': true,
      'rules': a['transformers'],
      'note': '规则将在下一次生成 system 提示词时生效，不改写历史消息',
    });
  }

  // ---------------- 渲染配置 ----------------

  Response _getRenderConfig(Request req) {
    final cfg = normalizeRenderConfig(_advanced()['render_config']);
    return _json(<String, dynamic>{
      'ok': true,
      'config': cfg,
      'summary': renderConfigSummary(cfg),
      'note': '渲染配置由前端消费；后端仅在 done 事件中透传归一化结果',
    });
  }

  Future<Response> _setRenderConfig(Request req) async {
    final b = await _body(req);
    final raw = b['config'] ?? b;
    final cfg = normalizeRenderConfig(raw);
    final a = _advanced();
    a['render_config'] = cfg;
    _write(a);
    return _json(<String, dynamic>{
      'ok': true,
      'config': cfg,
      'summary': renderConfigSummary(cfg),
    });
  }

  // ---------------- 工具运行时（Hook / 沙箱 / 计划） ----------------

  Response _getToolRuntime(Request req) {
    final cfg = _toolRuntimeCfg();
    return _json(<String, dynamic>{
      'ok': true,
      'config': cfg,
      'plans': _previewTools
          .map((t) => runtimePlanFor(t, cfg).toJson())
          .toList(),
    });
  }

  Future<Response> _setToolRuntime(Request req) async {
    final b = await _body(req);
    final raw = b['config'] ?? b;
    if (raw is! Map) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'config 必须是对象',
      }, 400);
    }
    final cfg = <String, dynamic>{
      ..._defaultToolRuntimeCfg(),
      ...Map<String, dynamic>.from(raw),
    };
    // Hook / 沙箱根须为数组，避免脏配置让工具循环抛异常。
    if (cfg['tool_hooks'] is! List) cfg['tool_hooks'] = <Map<String, dynamic>>[];
    if (cfg['sandbox_roots'] is! List) cfg['sandbox_roots'] = <String>[];
    final a = _advanced();
    a['tool_runtime'] = cfg;
    // 兼容 llm.dart 直接读取 advanced.tool_hooks / advanced.sandbox_roots
    // 的接线路径：两处同源，保存后立刻生效。
    a['tool_hooks'] = cfg['tool_hooks'];
    a['sandbox_roots'] = cfg['sandbox_roots'];
    _write(a);
    return _json(<String, dynamic>{
      'ok': true,
      'config': cfg,
      'plans': _previewTools
          .map((t) => runtimePlanFor(t, cfg).toJson())
          .toList(),
    });
  }

  // ---------------- 工具统计 ----------------

  Response _getToolStats(Request req) {
    final snap = llm?.toolStats.snapshot() ?? ToolStats().snapshot();
    final byTool = snap['by_tool'] is Map
        ? Map<String, dynamic>.from(snap['by_tool'] as Map)
        : <String, dynamic>{};
    final stats = byTool.entries
        .map((e) => <String, dynamic>{
              'tool': e.key,
              if (e.value is Map)
                ...Map<String, dynamic>.from(e.value as Map),
            })
        .toList();
    return _json(<String, dynamic>{
      'ok': true,
      'stats': stats,
      'total': snap['total'] ?? 0,
      'success': snap['success'] ?? 0,
      'failed': snap['failed'] ?? 0,
      'avg_ms': snap['avg_ms'] ?? 0,
      'note': '进程内实时统计，服务重启后归零；未产生工具调用时为空列表',
    });
  }

  // ---------------- 后台任务板 ----------------

  Response _getTasks(Request req) => _json(<String, dynamic>{
        'ok': true,
        'tasks': llm?.taskBoard.list() ?? <Map<String, dynamic>>[],
        'note': '任务由工具调用自动登记；也可在本页手动登记外部任务',
      });

  Future<Response> _addTask(Request req) async {
    final b = await _body(req);
    final tool = (b['tool'] ?? '').toString();
    if (tool.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '缺少 tool',
      }, 400);
    }
    final board = llm?.taskBoard;
    if (board == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '任务板未初始化（后端未启动聊天服务）',
      }, 503);
    }
    final task = board.start(tool);
    final state = (b['state'] ?? '').toString();
    if (state == 'done' || state == 'failed' || state == 'cancelled') {
      board.finish(task.id, state, (b['output'] ?? '').toString());
    }
    return _json(<String, dynamic>{
      'ok': true,
      'task': board.get(task.id)?.toJson() ?? task.toJson(),
    });
  }

  Response _deleteTask(Request req, String id) {
    final board = llm?.taskBoard;
    if (board == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '任务板未初始化（后端未启动聊天服务）',
      }, 503);
    }
    if (!board.remove(id)) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '任务不存在',
      }, 404);
    }
    return _json(<String, dynamic>{'ok': true});
  }

  // ---------------- 深度搜索与引用标注（C 模块） ----------------

  Future<Response> _research(Request req) async {
    final b = await _body(req);
    final query = (b['query'] ?? '').toString().trim();
    if (query.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '缺少 query',
      }, 400);
    }
    final rounds = int.tryParse((b['rounds'] ?? 3).toString()) ?? 3;
    final maxResults =
        (int.tryParse((b['max_results'] ?? 12).toString()) ?? 12)
            .clamp(1, 50)
            .toInt();
    final queries = buildDeepSearchQueries(query, rounds: rounds);

    // 默认只生成多轮检索查询，绝不伪造命中；显式 online=true 才真实联网。
    if (b['online'] != true) {
      return _json(<String, dynamic>{
        'ok': true,
        'queries': queries,
        'hits': <Map<String, dynamic>>[],
        'citations': '',
        'note': '已生成 ${queries.length} 轮检索查询；未执行真实联网搜索'
            '（需显式 online:true 且已配置搜索服务）。空的命中列表是真实结果，'
            '不是占位或伪造数据。',
      });
    }

    final sc = store.config['search'] is Map
        ? Map<String, dynamic>.from(store.config['search'] as Map)
        : <String, dynamic>{};
    final perRound =
        (int.tryParse((sc['max_results'] ?? 5).toString()) ?? 5)
            .clamp(1, 20)
            .toInt();
    final gathered = <List<Map<String, dynamic>>>[];
    final errors = <String>[];
    for (final q in queries) {
      // 审计 2026-11 §二.8 + bug #4：深度搜索同样走 fallback 链
      // （单 provider 畸形响应不再让本轮搜索突然空了）。
      final outcome = await performSearchWithFallback(
        query: q,
        searchCfg: sc,
        maxResults: perRound,
        log: (level, msg) => store.log(level, 'research', msg),
      );
      if (!outcome.ok) {
        errors.add('「$q」：${outcome.error}');
        continue;
      }
      gathered.add(outcome.hits
          .map((h) => <String, dynamic>{
                'title': h.title,
                'snippet': h.snippet,
                'url': h.url,
              })
          .toList());
    }
    if (gathered.isEmpty && errors.isNotEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '多轮联网搜索全部失败：${errors.join('；')}',
        'queries': queries,
      }, 502);
    }
    final hits = mergeSearchRounds(gathered, maxResults: maxResults);
    return _json(<String, dynamic>{
      'ok': true,
      'queries': queries,
      'hits': hits,
      'citations': formatCitations(hits),
      'cited_text': citeInText((b['text'] ?? query).toString(), hits),
      if (errors.isNotEmpty) 'errors': errors,
    });
  }

  // ---------------- 记忆增强（C 模块） ----------------

  Response _getMemorySpaces(Request req) {
    final a = store.config['advanced'];
    final raw = a is Map ? a['memory_spaces'] : null;
    return _json(<String, dynamic>{
      'ok': true,
      'spaces': parseMemorySpaces(raw).map((s) => s.toJson()).toList(),
      'search_config':
          memorySearchConfig(a is Map ? a['memory_search'] : null),
    });
  }

  Future<Response> _setMemorySpaces(Request req) async {
    final b = await _body(req);
    final raw = b['spaces'] ?? b['config'];
    if (raw is! List) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'spaces 必须是数组',
      }, 400);
    }
    final spaces = parseMemorySpaces(raw).map((s) => s.toJson()).toList();
    final a = _advanced();
    a['memory_spaces'] = spaces;
    if (b['memory_search'] is Map) {
      a['memory_search'] = memorySearchConfig(b['memory_search']);
    }
    _write(a);
    return _json(<String, dynamic>{'ok': true, 'spaces': spaces});
  }

  Future<Response> _consolidateMemories(Request req) async {
    final b = await _body(req);
    final List<Map<String, dynamic>> items;
    if (b['memories'] is List) {
      items = (b['memories'] as List)
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    } else {
      items = store.memories
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    }
    final result = consolidateMemories(items);
    final out = <String, dynamic>{
      'ok': true,
      'memories': result['merged'] ?? <Map<String, dynamic>>[],
      'removed': result['removed'] ?? 0,
      'source_count': items.length,
    };
    final doc = (b['document'] ?? '').toString();
    if (doc.isNotEmpty) {
      out['chunks'] = chunkDocument(doc,
          chunkChars:
              int.tryParse((b['chunk_chars'] ?? 800).toString()) ?? 800,
          overlap: int.tryParse((b['overlap'] ?? 80).toString()) ?? 80);
      out['candidates'] = extractMemoryCandidates(doc,
          maxCandidates:
              int.tryParse((b['max_candidates'] ?? 6).toString()) ?? 6);
    }
    return _json(out);
  }

  // ---------------- 辅助工具集（C 模块） ----------------

  static const List<String> _assistKinds = <String>[
    'chart', 'calendar', 'ask_user', 'share', 'share_encode', 'share_decode',
    'template', 'git', 'time', 'mode', 'chunk', 'cite', 'refresh_check',
    'memory_config', 'filter_space',
  ];

  Map<String, dynamic> _mapBody(dynamic v) => v is Map
      ? Map<String, dynamic>.from(v)
      : <String, dynamic>{};

  List<Map<String, dynamic>> _mapList(dynamic v) => v is List
      ? v.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
      : <Map<String, dynamic>>[];

  Future<Response> _assist(Request req) async {
    final b = await _body(req);
    final kind = (b['kind'] ?? '').toString().trim().toLowerCase();
    if (kind.isEmpty || !_assistKinds.contains(kind)) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '未知 kind，可用：${_assistKinds.join(', ')}',
        'kinds': _assistKinds,
      }, 400);
    }
    final now = DateTime.now();
    dynamic result = '';
    switch (kind) {
      case 'chart':
        {
          result = chartAsMarkdown(
              (b['type'] ?? 'table').toString(), _mapList(b['data']));
        }
      case 'calendar':
        {
          result = calendarInfo(now);
        }
      case 'ask_user':
        {
          final opts = b['options'] is List
              ? (b['options'] as List).map((e) => e.toString()).toList()
              : <String>[];
          result = askUserCard((b['question'] ?? '').toString(), opts);
        }
      case 'share':
        {
          // 兼容前端单一下拉项：带 text 视为解码分享串，否则编码当前配置。
          final text = (b['text'] ?? '').toString();
          result = text.isNotEmpty
              ? parseProviderShareText(text)
              : providerConfigShareText(_mapBody(b['config']));
        }
      case 'share_encode':
        {
          result = providerConfigShareText(_mapBody(b['config']));
        }
      case 'share_decode':
        {
          result = parseProviderShareText((b['text'] ?? '').toString());
        }
      case 'template':
        {
          result = projectTemplate((b['template'] ?? 'blank').toString());
        }
      case 'git':
        {
          result = gitStatusHint((b['raw'] ?? '').toString());
        }
      case 'time':
        {
          result = timeInfoLine(now);
        }
      case 'mode':
        {
          result = modeInjection(
              (b['mode'] ?? '').toString(), _mapBody(b['config']));
        }
      case 'chunk':
        {
          result = chunkDocument((b['text'] ?? '').toString(),
              chunkChars:
                  int.tryParse((b['chunk_chars'] ?? 800).toString()) ?? 800,
              overlap: int.tryParse((b['overlap'] ?? 80).toString()) ?? 80);
        }
      case 'cite':
        {
          result = citeInText((b['text'] ?? '').toString(), _mapList(b['hits']));
        }
      case 'refresh_check':
        {
          result = <String, dynamic>{
            'etag': parseETag(b['headers']),
            'should_refresh': shouldRefreshModels(
              int.tryParse((b['last_ms'] ?? 0).toString()) ?? 0,
              int.tryParse((b['now_ms'] ?? now.millisecondsSinceEpoch)
                      .toString()) ??
                  now.millisecondsSinceEpoch,
              intervalHours:
                  int.tryParse((b['interval_hours'] ?? 24).toString()) ?? 24,
              remoteETag: b['remote_etag']?.toString(),
              localETag: b['local_etag']?.toString(),
            ),
          };
        }
      case 'memory_config':
        {
          result = memorySearchConfig(b['config']);
        }
      case 'filter_space':
        {
          result = filterBySpace(
              _mapList(b['items']), (b['space'] ?? 'default').toString());
        }
    }
    return _json(<String, dynamic>{
      'ok': true,
      'kind': kind,
      'result': result,
    });
  }
}

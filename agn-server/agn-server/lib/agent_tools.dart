// v1.4.27「假 ✅ 清零」独立纯函数层：把 v1.4.26 research_kit.dart 里仅在 REST
// 端点被调用、模型无法自主调用的工具，补成可注入 llm.dart _toolSchemas() 的
// OpenAI function calling 定义，并提供统一的执行入口。
//
// 本文件不接线（不 import api.dart / llm.dart / store.dart），主 agent 负责：
//   1) 把 advancedToolSchemas() 的返回值追加进 llm.dart _toolSchemas()；
//   2) 在工具分发处用真实闭包调用 runAdvancedTool(...)。
// 依赖全部通过闭包注入，便于测试；无对应闭包的 5 个工具直接复用同层纯函数
// research_kit.dart（零业务依赖），保证结果真实、绝不伪造。
library;
import 'dart:convert';
// v1.4.34 审计 L9（batch37）：图表卡片（chart_display）的独立纯函数层。
// schema 声明与执行分派都以 chart_tool.dart 为唯一定义源；research_kit.dart
// 的同名旧入口已委托本模块，保留旧调用点零回归。
import 'chart_tool.dart'
    show chartDisplayFromArgs, chartFence, kChartTypes, kMaxChartPoints;
import 'research_kit.dart'
    show
        calendarInfo,
        gitStatusHint,
        modeInjection,
        projectTemplate,
        timeInfoLine;

// ---------------------------------------------------------------------------
// 内部容错小工具（与 research_kit.dart 同风格，零异常外泄）
// ---------------------------------------------------------------------------

String _s(dynamic v) => v == null ? '' : v.toString();

Map<String, dynamic> _asMap(dynamic v) {
  if (v is! Map) return <String, dynamic>{};
  final out = <String, dynamic>{};
  v.forEach((dynamic k, dynamic val) => out[_s(k)] = val);
  return out;
}

List<Map<String, dynamic>> _asMapList(dynamic v) {
  if (v is! List) return <Map<String, dynamic>>[];
  final out = <Map<String, dynamic>>[];
  for (final dynamic e in v) {
    if (e is Map) out.add(_asMap(e));
  }
  return out;
}

List<String> _asStringList(dynamic v) {
  if (v is! List) return <String>[];
  return v.map(_s).toList();
}

int _toInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

String _listToText(List<String> items, String emptyNote) {
  if (items.isEmpty) return emptyNote;
  final buf = StringBuffer();
  for (var i = 0; i < items.length; i++) {
    buf.writeln('${i + 1}. ${items[i]}');
  }
  return buf.toString().trimRight();
}

// ---------------------------------------------------------------------------
// 工具定义（OpenAI function calling 格式）
// ---------------------------------------------------------------------------

/// 每个工具的必填参数；advancedToolSchemas() 的 required 与 runAdvancedTool()
/// 的缺参校验共用此表，保证声明与实现严格一致（测试会验证）。
const Map<String, List<String>> _kToolRequiredArgs = <String, List<String>>{
  'deep_research': <String>['query'],
  'cite_text': <String>['hits'],
  'memory_candidates': <String>['conversation'],
  'consolidate_memories': <String>['items'],
  'chunk_document': <String>['text'],
  'render_chart': <String>['data'],
  // v1.4.34 审计 L9：图表显示工具（chart_display：生成结构化图表卡片块）。
  // v3 报告 §二-5：data / series 二选一（多系列时 series 替代 data），
  // 「至少提供一个」的校验下沉到 chartDisplayFromArgs（错误文本同源）。
  'chart_display': <String>['type'],
  'calendar_info': <String>[],
  'ask_user_card': <String>['question'],
  'share_provider_config': <String>['config'],
  'project_template': <String>['template'],
  'git_status_hint': <String>['raw'],
  'mode_injection': <String>['mode'],
  'time_info': <String>[],
};

List<String>? _required(String name) {
  final r = _kToolRequiredArgs[name] ?? const <String>[];
  return r.isEmpty ? null : r;
}

/// 「必填参数 → 等价别名」表（可选）。
///
/// v1.4.34 审计 L9：chart_display 的 `chart_type` 与 `type` 语义等价
/// （上游同款工具用 chart_type，AGN 历史声明用 type）；任一非空即视为
/// 该必填项已提供，避免模型换用别名就被误判缺参。
const Map<String, Map<String, List<String>>> _kToolAliasArgs =
    <String, Map<String, List<String>>>{
  'chart_display': <String, List<String>>{
    'type': <String>['chart_type'],
  },
};

/// 必填项是否已提供（含等价别名）。
bool _argMissing(Map<String, dynamic> args, String key, String name) {
  bool empty(dynamic v) =>
      v == null ||
      (v is String && v.trim().isEmpty) ||
      (v is List && v.isEmpty);
  if (!empty(args[key])) return false;
  final aliases = _kToolAliasArgs[name]?[key];
  if (aliases == null) return true;
  for (final a in aliases) {
    if (!empty(args[a])) return false;
  }
  return true;
}

/// 返回要追加进 llm.dart _toolSchemas() 的工具定义列表。
///
/// 元素与 llm.dart 内部 `fn()` 完全同构：
///   {'type': 'function', 'function': {'name', 'description', 'parameters'}}
/// 因此主 agent 可直接 `...advancedToolSchemas()` 追加，无需任何转换。
/// 工具名 / 描述 / 参数说明均为中文，避免污染既有英文工具集。
List<Map<String, dynamic>> advancedToolSchemas() {
  Map<String, dynamic> fn(
    String name,
    String description,
    Map<String, dynamic> properties, {
    List<String>? req,
  }) =>
      <String, dynamic>{
        'type': 'function',
        'function': <String, dynamic>{
          'name': name,
          'description': description,
          'parameters': <String, dynamic>{
            'type': 'object',
            'properties': properties,
            if (req != null) 'required': req,
          },
        },
      };

  Map<String, dynamic> str(String desc, {String? extra}) =>
      <String, dynamic>{'type': 'string', 'description': extra ?? desc};
  Map<String, dynamic> integer(String desc) =>
      <String, dynamic>{'type': 'integer', 'description': desc};
  Map<String, dynamic> arr(String desc, {String items = 'string'}) =>
      <String, dynamic>{
        'type': 'array',
        'description': desc,
        'items': <String, dynamic>{'type': items},
      };
  Map<String, dynamic> obj(String desc) =>
      <String, dynamic>{'type': 'object', 'description': desc};

  return <Map<String, dynamic>>[
    fn('deep_research', '对问题做多轮深度检索，合并去重并生成带编号的引用清单；'
        'plan=llm 时由模型根据上一轮命中动态规划下一轮查询',
        <String, dynamic>{
          'query': str('检索问题'),
          'rounds': integer('检索轮数，默认 3'),
          'max_results': integer('最多保留结果数，默认 12'),
          // v1.4.33 P1-12：LLM 驱动多轮（可选，默认确定性后缀，别修坏）。
          'plan': str('规划模式：deterministic（默认，固定后缀多轮）或 llm'
              '（模型根据上一轮命中动态规划下一轮查询）'),
        },
        req: _required('deep_research')),
    fn('cite_text', '把检索命中格式化为带编号的引用文本，便于在回答中标注来源',
        <String, dynamic>{
          'hits': arr('检索命中列表，每项含 title / url / snippet / citation',
              items: 'object'),
        },
        req: _required('cite_text')),
    fn('memory_candidates', '从对话抽取值得长期记忆的候选句（含线索词、去重截断）',
        <String, dynamic>{
          'conversation': str('原始对话文本'),
          'max_candidates': integer('最多候选条数，默认 6'),
        },
        req: _required('memory_candidates')),
    fn('consolidate_memories', '按标题归一化合并记忆条目，返回合并结果与去重数量',
        <String, dynamic>{
          'items': arr('记忆条目列表，每项含 title / content',
              items: 'object'),
        },
        req: _required('consolidate_memories')),
    fn('chunk_document', '把长文档按段落优先、带重叠地切成块，返回 index/text/chars',
        <String, dynamic>{
          'text': str('文档原文'),
          'chunk_chars': integer('每块目标字符数，默认 800'),
          'overlap': integer('相邻块重叠字符数，默认 80'),
        },
        req: _required('chunk_document')),
    fn('render_chart', '把结构化数据渲染成 Markdown 表格 / 条形图 / 列表',
        <String, dynamic>{
          'type': str('图表类型：table / bar / list，默认 table'),
          'data': arr('数据行列表，每项为 label / value 等字段的对象',
              items: 'object'),
        },
        req: _required('render_chart')),
    // v1.4.34 审计 L9（batch37）：图表显示工具——AI 生成结构化图表卡片
    // （对标 上游同款图表工具）。输出 ```chart fenced JSON 块，前端
    // Markdown 管线（chart_view.dart）解析后自绘真图表，无需 fl_chart。
    // 数据校验在 chart_tool.dart：非法点列入 invalid_points 如实回灌，
    // 空数据不伪造，未知类型归一到 bar 并带 note 标注。
    fn('chart_display',
        '生成一张图表卡片（```chart 结构化 JSON 块，前端渲染为真图表）。'
        'chart_type 支持 ${kChartTypes.join(' / ')}；data 为 [{label, value}] '
        '对象数组（value 必须是数字，最多 $kMaxChartPoints 点，超出截断并标注）。'
        'scatter 散点图时 data 点可加 x（横轴数值，缺省按索引布点）；'
        'x_log / y_log 可设对数轴底数（2 或 10，<=1 按线性）；'
        'series 提供多系列（[{name, data:[{label, value, x?}]}]，'
        '与 data 二选一，各系列独立配色）。'
        '适合数据对比、占比、趋势、分布等可视化场景；纯文本表格用 render_chart。',
        <String, dynamic>{
          'chart_type': str('图表类型：bar（条形对比）/ pie（占比）/ '
              'line（折线趋势）/ scatter（散点分布，v3 新增）；'
              '未知值按 bar 渲染并标注'),
          'type': str('chart_type 的兼容别名（旧调用方使用，二者等价）'),
          'title': str('图表标题（显示在卡片顶部，可省略）'),
          'data': arr('数据点列表，每项 {label, value, x?}；'
              'label 非空、value 需为数字；scatter 时 x 为横轴数值',
              items: 'object'),
          'series': arr('多系列数据，[{name, data:[{label, value, x?}]}]；'
              '与 data 二选一，提供时替代 data（各系列独立配色）',
              items: 'object'),
          'unit': str('数值单位后缀（可选，如「次」「%」「MB」）'),
          'x_log': str('x 轴对数轴底数（可选，如 2 或 10；<=1 按线性轴）'),
          'y_log': str('y 轴对数轴底数（可选，如 2 或 10；<=1 按线性轴）'),
        },
        req: _required('chart_display')),
    fn('calendar_info', '返回当前日期、星期、周数、季度、月天数与是否周末',
        <String, dynamic>{}),
    fn('ask_user_card', '生成让用户选择的选择题卡片文本（纯文本，不自动发给模型）',
        <String, dynamic>{
          'question': str('要询问用户的问题'),
          'options': arr('可选项列表', items: 'string'),
        },
        req: _required('ask_user_card')),
    fn('share_provider_config', '把提供商配置编码为可分享文本（会剔除密钥字段）',
        <String, dynamic>{
          'config': obj('含 name / base / protocol / models 的配置对象'),
        },
        req: _required('share_provider_config')),
    fn('project_template', '返回最小项目骨架模板（flutter/dart/python/web/node/blank）',
        <String, dynamic>{
          'template': str('模板类型：flutter / dart / python / web / node / blank'),
        },
        req: _required('project_template')),
    fn('git_status_hint', '把 git status --short 原文转成中文改动统计与分支提示',
        <String, dynamic>{
          'raw': str('git status --short 原始输出'),
        },
        req: _required('git_status_hint')),
    fn('mode_injection', '按配置中的 modes 映射返回对应模式的注入提示文本',
        <String, dynamic>{
          'mode': str('模式名'),
          'config': obj('含 modes 映射的配置对象'),
        },
        req: _required('mode_injection')),
    fn('time_info', '返回当前本地时间的可读描述行（日期、周几、季度）',
        <String, dynamic>{}),
  ];
}

// ---------------------------------------------------------------------------
// 工具执行入口
// ---------------------------------------------------------------------------

/// 按工具名执行；返回给模型的文本结果。
///
/// - 未知名字返回明确错误，不伪造成功；
/// - 缺少必填参数返回「缺少 xxx」明确错误，不抛异常；
/// - 任何闭包抛异常都兜底为错误文本，绝不向外抛，也绝不编造结果；
/// - 9 个闭包由主 agent 注入真实实现；calendar_info / project_template /
///   git_status_hint / mode_injection / time_info 无对应闭包，直接调用
///   research_kit.dart 的同层纯函数（真实结果，非伪造）。
String runAdvancedTool(
  String name,
  Map<String, dynamic> args, {
  required List<Map<String, dynamic>> Function(String query, int rounds)
      deepSearch,
  required List<Map<String, dynamic>> Function(
          List<List<Map<String, dynamic>>> rounds, int maxResults)
      mergeRounds,
  required String Function(List<Map<String, dynamic>> hits) formatCites,
  required String Function(String text, List<Map<String, dynamic>> args) chart,
  required String Function(String question, List<String> options) askUser,
  required Map<String, dynamic> Function(Map<String, dynamic> cfg) share,
  required List<Map<String, dynamic>> Function(
      String text, int chunkChars, int overlap) chunk,
  required List<String> Function(String conversation, int maxCandidates)
      memoryCandidates,
  required Map<String, dynamic> Function(List<Map<String, dynamic>> items)
      consolidate,
}) {
  final required = _kToolRequiredArgs[name];
  if (required == null) {
    return '错误：未知工具「$name」，可用工具：${_kToolRequiredArgs.keys.join(', ')}';
  }
  for (final key in required) {
    if (_argMissing(args, key, name)) {
      return '错误：工具「$name」缺少参数「$key」';
    }
  }

  try {
    switch (name) {
      case 'deep_research':
        final query = _s(args['query']);
        final rounds = _toInt(args['rounds'], 3);
        final maxResults = _toInt(args['max_results'], 12);
        final primary = deepSearch(query, rounds);
        final hits = mergeRounds(
            <List<Map<String, dynamic>>>[primary], maxResults);
        final cites = formatCites(hits);
        return cites.isEmpty
            ? '深度搜索完成：共 ${hits.length} 条命中，无可格式化引用。'
            : cites;

      case 'cite_text':
        return formatCites(_asMapList(args['hits']));

      case 'memory_candidates':
        final conversation = _s(args['conversation']);
        final maxCandidates = _toInt(args['max_candidates'], 6);
        return _listToText(memoryCandidates(conversation, maxCandidates),
            '未抽取到记忆候选。');

      case 'consolidate_memories':
        return jsonEncode(consolidate(_asMapList(args['items'])));

      case 'chunk_document':
        final text = _s(args['text']);
        final chunkChars = _toInt(args['chunk_chars'], 800);
        final overlap = _toInt(args['overlap'], 80);
        final chunks = chunk(text, chunkChars, overlap);
        return jsonEncode(<String, dynamic>{
          'count': chunks.length,
          'chunks': chunks,
        });

      case 'render_chart':
        final type = _s(args['type']).isEmpty ? 'table' : _s(args['type']);
        return chart(type, _asMapList(args['data']));
      // v1.4.34 审计 L9（batch37）：图表显示卡片——统一走 chart_tool.dart
      // 的校验/归一化（type / chart_type 等价，unit 可选），输出
      // ```chart fenced JSON 块；参数形态误用返回「错误：」文本（判失败）。
      case 'chart_display':
        final chartArgs = <String, dynamic>{...args};
        if ((chartArgs['chart_type'] ?? '').toString().trim().isNotEmpty &&
            (chartArgs['type'] ?? '').toString().trim().isEmpty) {
          chartArgs['type'] = chartArgs['chart_type'];
        }
        final r = chartDisplayFromArgs(chartArgs);
        if (r.error != null) return r.error!;
        return chartFence(r.spec!);
      case 'calendar_info':
        return jsonEncode(calendarInfo(DateTime.now()));

      case 'ask_user_card':
        return askUser(_s(args['question']), _asStringList(args['options']));

      case 'share_provider_config':
        return jsonEncode(share(_asMap(args['config'])));

      case 'project_template':
        return jsonEncode(projectTemplate(_s(args['template'])));

      case 'git_status_hint':
        return gitStatusHint(_s(args['raw']));

      case 'mode_injection':
        final mode = _s(args['mode']);
        final injected = modeInjection(mode, _asMap(args['config']));
        return injected.isEmpty
            ? '模式「$mode」未配置注入文本。'
            : injected;

      case 'time_info':
        return timeInfoLine(DateTime.now());
    }
  } catch (e) {
    return '错误：工具「$name」执行失败：$e';
  }
  // switch 已覆盖 _kToolRequiredArgs 全部键，理论不可达；保底仍不伪造成功。
  return '错误：工具「$name」未实现';
}

// ---------------------------------------------------------------------------
// 后台任务结束通知 → system 注入文本
// ---------------------------------------------------------------------------

/// 把 BackgroundTaskBoard.pendingNotifications() 的待通知项转为可注入下一轮
/// 对话的 system 文本；空列表（或 maxItems <= 0）返回空串。
/// 字段缺失时如实标注「未知」，不编造任务名或输出；超出上限会注明剩余条数。
String renderPendingNotifications(
  List<Map<String, dynamic>> pending, {
  int maxItems = 5,
}) {
  if (pending.isEmpty || maxItems <= 0) return '';
  final shown = pending.take(maxItems).toList();
  final buf = StringBuffer();
  buf.writeln('【系统注入·后台任务结束通知】以下条目来自后台任务板，'
      '请如实转达，不要编造未列出的任务：');
  for (var i = 0; i < shown.length; i++) {
    final m = _asMap(shown[i]);
    final tool = _s(m['tool']).trim();
    final state = _s(m['state']).trim();
    final title = _s(m['title']).trim();
    final body = _s(m['body']).trim();
    final output = _s(m['output']).trim();
    final line = title.isNotEmpty
        ? title
        : '后台任务「${tool.isEmpty ? '未知工具' : tool}」已结束';
    final detail = body.isNotEmpty
        ? body
        : '状态：${state.isEmpty ? '未知' : state}'
            '${output.isEmpty ? '' : '，输出：$output'}';
    buf.writeln('${i + 1}. $line');
    buf.writeln('   $detail');
  }
  if (pending.length > shown.length) {
    buf.writeln('（另有 ${pending.length - shown.length} 条通知未展示）');
  }
  return buf.toString().trimRight();
}

// ---------------------------------------------------------------------------
// models.dev 风格快照解析
// ---------------------------------------------------------------------------

/// 解析含 models 数组的 models.dev 风格快照 JSON，返回按 provider 分组的能力
/// 映射：{ok:true, providers:{provider:{count, models:[{id,name,capabilities}]}},
///       model_count, provider_count}。
/// 非法 JSON / 根节点非对象 / 缺 models 数组 → providers 为空 Map 且带 error
/// 字段（ok:false），全程不抛异常、不伪造数据。
Map<String, dynamic> parseModelsDevSnapshot(String jsonText) {
  Map<String, dynamic> failure(String reason) => <String, dynamic>{
        'ok': false,
        'error': reason,
        'providers': <String, dynamic>{},
        'model_count': 0,
        'provider_count': 0,
      };
  try {
    final dynamic decoded = jsonDecode(jsonText);
    if (decoded is! Map) return failure('快照根节点不是对象');
    final root = _asMap(decoded);
    final dynamic rawModels = root['models'];
    if (rawModels is! List) return failure('缺少或无效的 models 数组');

    const capabilityKeys = <String>[
      'tool_call',
      'reasoning',
      'vision',
      'attachment',
      'temperature',
      'context',
      'max_output',
      'max_tokens',
      'knowledge',
      'release_date',
      'modalities',
      'open_weights',
    ];
    final providers = <String, Map<String, dynamic>>{};
    var valid = 0;
    for (final dynamic item in rawModels) {
      if (item is! Map) continue;
      final m = _asMap(item);
      final id = _s(m['id']);
      var provider = _s(m['provider']).trim();
      if (provider.isEmpty && id.contains('/')) {
        provider = id.split('/').first.trim();
      }
      if (provider.isEmpty) provider = 'unknown';
      final caps = <String, dynamic>{};
      for (final key in capabilityKeys) {
        if (m.containsKey(key)) caps[key] = m[key];
      }
      final group = providers.putIfAbsent(
        provider,
        () => <String, dynamic>{
          'count': 0,
          'models': <Map<String, dynamic>>[],
        },
      );
      (group['models'] as List<Map<String, dynamic>>).add(<String, dynamic>{
        'id': id,
        'name': _s(m['name']),
        'capabilities': caps,
      });
      group['count'] = (group['count'] as int) + 1;
      valid++;
    }
    return <String, dynamic>{
      'ok': true,
      'providers': providers,
      'model_count': valid,
      'provider_count': providers.length,
    };
  } catch (e) {
    return failure('解析失败：$e');
  }
}

// ---------------------------------------------------------------------------
// 快照刷新判定（纯函数）
// ---------------------------------------------------------------------------

/// 依据 ETag 与上次刷新时间决定是否该刷新；与 research_kit.dart 的
/// shouldRefreshModels 同构（间隔单位由小时改为毫秒），纯函数便于测试。
///
/// 规则：从未刷新（lastRefreshMs<=0）→ 刷新；距上次刷新 >= intervalMs → 刷新；
/// 新 ETag 非空且与旧值不同 → 刷新；其余不刷新。时钟回拨不因时间触发。
bool shouldRefreshSnapshot(
  String? newEtag,
  String? oldEtag,
  int lastRefreshMs,
  int nowMs, {
  int intervalMs = 86400000,
}) {
  if (lastRefreshMs <= 0) return true;
  if (nowMs - lastRefreshMs >= intervalMs) return true;
  if (newEtag != null && newEtag.isNotEmpty && newEtag != oldEtag) {
    return true;
  }
  return false;
}

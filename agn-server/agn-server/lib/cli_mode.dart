// v5 S-3：CLI 工具模式（Operit CliToolModeSupport.kt 源码级移植）。
//
// 模式语义（对照 operit core/tools/climode/CliToolModeSupport.kt）：
//  - CLI 模式只把 `search` / `proxy` 两个公共工具暴露给模型；
//  - 其余全部工具（内置 + v1428 + advanced + 设备/浏览器/MCP 动态）**不进入
//    工具声明**，模型经 `search` 检索隐藏工具目录（名称/描述/参数形态），
//    再经 `proxy` 转发执行；
//  - `package_proxy` / `search` / `proxy` 本身是保留目标，不得经 proxy 再入
//    （递归代理防线，与 Operit RESERVED_PROXY_TARGETS 一致）；
//  - 目录条目带参数提示（name [type, required]: description 形态），
//    供模型不读 schema 就能组装 proxy 调用参数（对标 buildParameterHints）。
//
// 触发方式（AGN 化改造）：agent.cli_tool_mode = true 显式开启；
// 缺省 false → 工具声明/执行零变化（既有 900+ 工具行为零回归）。
// 触发后由 llm.dart 在三处消费：_toolSchemas() 只出公共工具、_runTool()
// 对隐藏工具返回明确引导信息、隐藏工具经 proxy 真执行（完整门控链保留）。
library;

/// 公共工具名（模型唯一直接可见的两个工具）。
const String kCliSearchTool = 'search';
const String kCliProxyTool = 'proxy';

/// 保留的 proxy 目标（不得经 proxy 二次转发的工具名）。
const Set<String> kCliReservedProxyTargets = <String>{
  kCliSearchTool,
  kCliProxyTool,
  'package_proxy',
};

/// search 默认返回条数上限（对标 Operit DEFAULT_SEARCH_LIMIT = 8）。
const int kCliDefaultSearchLimit = 8;

/// search 结果条数上限（1..20 夹取，对标 coerceIn(1, 20)）。
const int kCliMaxSearchLimit = 20;

/// 隐藏目录条目来源。
enum HiddenToolSourceKind {
  builtin,
  dynamic,
  mcp;

  /// 展示标签（对标 HiddenToolSourceKind.label）。
  String get label => switch (this) {
        builtin => 'built-in',
        dynamic => 'dynamic',
        mcp => 'mcp',
      };
}

/// 隐藏工具目录条目：模型经 search 检索、经 proxy 执行的元数据。
class HiddenToolCatalogEntry {
  /// proxy 的 target_tool_name（真实工具名）。
  final String targetToolName;

  /// 展示名（与 targetToolName 一致；保留字段对齐 Operit displayName）。
  final String displayName;

  final String description;

  /// 参数提示（`name [type, required]: description` 形态）。
  final List<String> parameterHints;

  final HiddenToolSourceKind sourceKind;

  /// 检索关键词（加分项：分类名/前缀）。
  final List<String> keywords;

  const HiddenToolCatalogEntry({
    required this.targetToolName,
    required this.displayName,
    required this.description,
    this.parameterHints = const <String>[],
    this.sourceKind = HiddenToolSourceKind.builtin,
    this.keywords = const <String>[],
  });
}

/// CLI 模式系统提示注入段（对标 buildCliModePrompt 的 intro 部分）。
String cliModePromptIntro() {
  return 'CLI TOOL MODE\n'
      '- Only two public tools are available: `search` and `proxy`.\n'
      '- `search` only searches the hidden tool catalog. It does not read files,'
      ' search code, or browse the web.\n'
      '- All real capabilities are hidden behind `proxy`.\n'
      '- Do not call hidden tools directly. Use `search` first, then call'
      ' `proxy` with the discovered target tool name and JSON params.';
}

/// 公共工具声明（search + proxy，OpenAI function-calling schema 形态，
/// 与 llm.dart _toolSchemas() 的 fn() 结构完全一致，保证上游兼容）。
List<Map<String, dynamic>> cliPublicToolSchemas() {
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
        kCliSearchTool,
        'Search the hidden tool catalog only. Use this first to discover '
        'hidden tool names and parameter shapes.',
        <String, dynamic>{
          'query': <String, dynamic>{
            'type': 'string',
            'description': 'tool capability or hidden tool name to search for',
          },
          'limit': <String, dynamic>{
            'type': 'integer',
            'description': 'optional, max results to return',
          },
        },
        req: <String>['query']),
    fn(
        kCliProxyTool,
        'Execute a hidden tool after you discover its target tool name and '
        'parameter shape via search.',
        <String, dynamic>{
          'tool_name': <String, dynamic>{
            'type': 'string',
            'description': 'hidden target tool name, e.g. read_file',
          },
          'params': <String, dynamic>{
            'type': 'object',
            'description': 'JSON object of parameters to forward to the '
                'hidden target tool',
          },
        },
        req: <String>['tool_name', 'params']),
  ];
}

/// 从完整工具声明列表构建隐藏目录（内置 + 动态注入的全量工具）。
///
/// - search/proxy/package_proxy 自身不入目录（保留目标）；
/// - 参数提示从 schema properties + required 生成（对标
///   buildParameterHints 的 `name [type, required]: description`）。
List<HiddenToolCatalogEntry> buildHiddenToolCatalog(
    List<Map<String, dynamic>> schemas) {
  final entries = <HiddenToolCatalogEntry>[];
  for (final s in schemas) {
    final fn = s['function'];
    if (fn is! Map) continue;
    final name = (fn['name'] ?? '').toString().trim();
    if (name.isEmpty) continue;
    if (kCliReservedProxyTargets.contains(name)) continue;
    final desc = (fn['description'] ?? '').toString();
    final params = fn['parameters'];
    final hints = <String>[];
    if (params is Map) {
      final props = params['properties'];
      final requiredNames = <String>{};
      final req = params['required'];
      if (req is List) {
        for (final r in req) {
          final rs = r.toString().trim();
          if (rs.isNotEmpty) requiredNames.add(rs);
        }
      }
      if (props is Map) {
        props.forEach((k, v) {
          final type = v is Map
              ? ((v['type'] ?? 'string').toString())
              : 'string';
          final d = v is Map ? ((v['description'] ?? '').toString()) : '';
          hints.add(buildParameterHint(
              k.toString(), d, type, requiredNames.contains(k.toString())));
        });
      }
    }
    entries.add(HiddenToolCatalogEntry(
      targetToolName: name,
      displayName: name,
      description: desc,
      parameterHints: hints,
      sourceKind: HiddenToolSourceKind.builtin,
    ));
  }
  return entries;
}

/// 单参数提示（对标 buildParameterHint：`name [type, required]: description`）。
String buildParameterHint(
    String name, String description, String type, bool required) {
  final requiredText = required ? 'required' : 'optional';
  return '$name [$type, $requiredText]: $description';
}

/// 归一化（对标 normalize：小写 + 非字母数字符号压成空格）。
String _normalize(String value) {
  return value
      .toLowerCase()
      .replaceAll(RegExp(r'[^\w:./-]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// 目录检索（打分排序，对标 searchHiddenToolCatalog + scoreEntry）。
///
/// 打分规则（对齐 Operit scoreEntry）：
///  - 展示名/目标名完全命中 +300；前缀 +140；包含 +100；
///  - 描述/关键词包含 +40；参数提示包含 +25；
///  - 查询按空格分词后逐词命中再加权（名 +40 / 关键词 +16 / 描述 +12 /
///    参数 +8），全部词命中再 +30；
///  - 结果按分数降序、名称升序；limit 夹 1..20（默认 8）。
List<HiddenToolCatalogEntry> searchHiddenToolCatalog(
    List<HiddenToolCatalogEntry> catalog, String query,
    {int limit = kCliDefaultSearchLimit}) {
  final normalizedQuery = _normalize(query);
  if (normalizedQuery.isEmpty) return const <HiddenToolCatalogEntry>[];
  final terms = normalizedQuery
      .split(' ')
      .where((t) => t.trim().isNotEmpty)
      .toList();
  final scored = <(int, HiddenToolCatalogEntry)>[];
  for (final entry in catalog) {
    final displayName = _normalize(entry.displayName);
    final targetName = _normalize(entry.targetToolName);
    final description = _normalize(entry.description);
    final params = _normalize(entry.parameterHints.join(' '));
    final keywords = _normalize(entry.keywords.join(' '));
    var score = 0;
    if (displayName == normalizedQuery || targetName == normalizedQuery) {
      score += 300;
    }
    if (displayName.startsWith(normalizedQuery) ||
        targetName.startsWith(normalizedQuery)) {
      score += 140;
    }
    if (displayName.contains(normalizedQuery) ||
        targetName.contains(normalizedQuery)) {
      score += 100;
    }
    if (description.contains(normalizedQuery) ||
        keywords.contains(normalizedQuery)) {
      score += 40;
    }
    if (params.contains(normalizedQuery)) {
      score += 25;
    }
    var matchedTerms = 0;
    for (final term in terms) {
      var termMatched = false;
      if (displayName.contains(term) || targetName.contains(term)) {
        score += 40;
        termMatched = true;
      }
      if (keywords.contains(term)) {
        score += 16;
        termMatched = true;
      }
      if (description.contains(term)) {
        score += 12;
        termMatched = true;
      }
      if (params.contains(term)) {
        score += 8;
        termMatched = true;
      }
      if (termMatched) matchedTerms++;
    }
    if (terms.isNotEmpty && matchedTerms == terms.length) {
      score += 30;
    }
    if (score > 0) scored.add((score, entry));
  }
  scored.sort((a, b) {
    final c = b.$1.compareTo(a.$1);
    if (c != 0) return c;
    final c2 = a.$2.targetToolName.compareTo(b.$2.targetToolName);
    if (c2 != 0) return c2;
    return a.$2.displayName.compareTo(b.$2.displayName);
  });
  final n = limit.clamp(1, kCliMaxSearchLimit);
  return scored.take(n).map((e) => e.$2).toList();
}

/// 检索结果格式化（对标 formatSearchResults：编号 + 来源标签 + 参数提示）。
String formatSearchResults(
    String query, List<HiddenToolCatalogEntry> results) {
  if (results.isEmpty) {
    return 'No hidden tools matched "$query". Try a broader capability '
        'keyword, then call proxy with a discovered target tool name.';
  }
  final sb = StringBuffer();
  sb.writeln('Hidden tool search results for "$query":');
  for (var i = 0; i < results.length; i++) {
    final entry = results[i];
    sb.writeln('${i + 1}. `${entry.displayName}` [${entry.sourceKind.label}]');
    sb.writeln('   ${entry.description.isEmpty ? 'No description.' : entry.description}');
    sb.writeln('   Target: `${entry.targetToolName}`');
    if (entry.parameterHints.isNotEmpty) {
      sb.writeln('   Params: ${entry.parameterHints.join('; ')}');
    }
  }
  return sb.toString().trimRight();
}

/// CLI 模式下模型直接调用隐藏工具时的引导信息
/// （对标 buildCliTopLevelRestrictionErrorMessage）。
String cliTopLevelRestrictionMessage(String attemptedToolName) {
  return "Tool '$attemptedToolName' is hidden in CLI tool mode. "
      "Use 'search' to find the hidden target tool, then call 'proxy'.";
}

/// proxy 目标不可用信息（对标 buildProxyTargetUnavailableMessage）。
String cliProxyTargetUnavailableMessage(String targetToolName) {
  return "Hidden target tool '$targetToolName' is unavailable. "
      "Use 'search' first to discover a valid hidden tool name and params.";
}

/// 保留目标信息（对标 buildReservedProxyTargetMessage）。
String cliReservedProxyTargetMessage(String targetToolName) {
  return "Hidden target tool '$targetToolName' is reserved and cannot be "
      'called through proxy.';
}

/// CLI 模式开启判定（agent.cli_tool_mode，缺省 false → 零回归）。
bool cliToolModeEnabled(Map<String, dynamic> agent) {
  return agent['cli_tool_mode'] == true;
}

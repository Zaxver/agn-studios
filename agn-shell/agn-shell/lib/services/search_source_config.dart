/// v4 需求清单十章（第九十三批）：联网搜索源配置模型 + 纯函数。
///
/// 与后端 `agn-server/lib/search_providers.dart` 的 19 个 [SearchProvider]
/// 枚举一一镜像；纯 Dart，不依赖 flutter、不接全局 tr()、不修改任何
/// l10n 字典。key 需求分三层镜像自 buildApiSearchSpec 各分支的认证头：
/// 强制 Key（认证头无条件拼接）/ 可选 Key（jina：if (apiKey.isNotEmpty)）
/// / 无需 Key（ddg/bing/custom/js/searxng：请求头不消费 api_key）。
/// 后端没有具名 searchProviderNeedsKey 函数，事实来源是请求规格构造层。
library;

/// 后端 search_providers.dart 支持的 19 个搜索源（顺序对齐枚举声明）。
const List<String> kSearchSourceIds = <String>[
  'ddg', 'bing', 'tavily', 'exa', 'jina', 'brave', 'searxng',
  'firecrawl', 'perplexity', 'linkup', 'zhipu', 'custom', 'js',
  'bocha', 'metaso', 'serper', 'ollama', 'tinyfish', 'rikkahub',
  // v5 审计 P0-8：98 批后端新增三家此前 UI 缺失，配置页无法选到——
  // bing_rss（免 Key）/ serpapi（≠ serper）/ bing_api（v7 订阅 API）。
  'bing_rss', 'serpapi', 'bing_api',
];

/// 需要配置 API Key 的搜索源（buildApiSearchSpec 镜像：
/// tavily/exa/brave/firecrawl/perplexity/linkup/zhipu/bocha/metaso/
/// serper/ollama/tinyfish/rikkahub 消费 cfg['api_key']，认证头无条件拼接）。
const Set<String> kSearchSourcesNeedingKey = <String>{
  'tavily', 'exa', 'brave', 'firecrawl', 'perplexity', 'linkup',
  'zhipu', 'bocha', 'metaso', 'serper', 'ollama', 'tinyfish',
  'rikkahub',
  // v5 审计 P0-8：serpapi（Key 走 Query）与 bing_api（v7，Key 走 Header）
  // 均消费 cfg['api_key']；bing_rss 免 Key 不入此表。
  'serpapi', 'bing_api',
};

/// 「可选 Key」源：后端把认证头包在 `if (apiKey.isNotEmpty)` 里——
/// 匿名可用（限流），填 Key 可提额。UI 对这类源也展示 Key 输入框，
/// 但不强制填写。
const Set<String> kSearchSourcesOptionalKey = <String>{'jina'};

/// 需要「自定义端点」输入的搜索源：custom（{q} 占位符 HTML 抓取）与
/// searxng（custom_endpoint 缺省回落官方 searx.be，实例地址建议填写）。
const Set<String> kSearchSourcesWithEndpoint = <String>{'custom', 'searxng'};

/// 是否需要 API Key。
bool searchSourceNeedsKey(String id) =>
    kSearchSourcesNeedingKey.contains(id.trim().toLowerCase());

/// 是否展示 API Key 输入框：强制 Key 源或可选 Key 源都展示
/// （可选源不强制填写）。
bool searchSourceShowsKeyInput(String id) {
  final k = id.trim().toLowerCase();
  return kSearchSourcesNeedingKey.contains(k) ||
      kSearchSourcesOptionalKey.contains(k);
}

/// 是否显示自定义端点输入框。
bool searchSourceHasEndpoint(String id) =>
    kSearchSourcesWithEndpoint.contains(id.trim().toLowerCase());

/// 支持自定义 JS 脚本源（js_script / js_script_path）。
bool searchSourceIsJs(String id) =>
    id.trim().toLowerCase() == 'js';

/// 把 UI 输入的字符串规范化为合法搜索源 id：未知/空值如实返回 null
/// （调用方自行决定是否兜底，不替用户猜默认源）。别名映射镜像后端
/// resolveSearchProvider：sonar→perplexity、bigmodel/glm→zhipu、
/// javascript/script→js、rikka/rikka-search→rikkahub（大小写不敏感）。
String? normalizeSearchSourceId(String? raw) {
  final id = (raw ?? '').toString().trim().toLowerCase();
  if (id.isEmpty) return null;
  final aliased = kSearchSourceAliases[id] ?? id;
  return kSearchSourceIds.contains(aliased) ? aliased : null;
}

/// 后端 resolveSearchProvider 认的别名表（键已小写）。
const Map<String, String> kSearchSourceAliases = <String, String>{
  'sonar': 'perplexity',
  'bigmodel': 'zhipu',
  'glm': 'zhipu',
  'javascript': 'js',
  'script': 'js',
  'rikka': 'rikkahub',
  'rikka-search': 'rikkahub',
  // v5 审计 P0-8（连带 P2-9d）：98 批三家别名与后端 resolveSearchProvider
  // 同步（bing-rss/bingrss→bing_rss、serp-api→serpapi、bing-api/bingapi→
  // bing_api）——此前手输这些合法值会被 normalizeSearchSourceId 拒绝。
  'bing-rss': 'bing_rss',
  'bingrss': 'bing_rss',
  'serp-api': 'serpapi',
  'bing-api': 'bing_api',
  'bingapi': 'bing_api',
};

/// 组装要 PATCH 到 store.config['search'] 的节。字段写入规则：
/// - provider / api_key / custom_endpoint / max_results / fail_visible /
///   fallback_providers / aggregate / js_script / js_script_path / js_timeout
///   键名逐字对齐后端 search_service.dart / llm.dart 读取的键
/// - api_key 仅在 [keyShown] 为 true 时写入（UI 只在 key 型源显示该框，
///   不显示时不动既有值——切换源后旧 Key 由后端按 provider 分支自行忽略）
/// - custom_endpoint 仅在 custom / searxng 源写入，其余源不写（不覆盖
///   用户为其他源保留的端点配置）
/// - max_results 越界（<1 或 >20）按后端 _maxResults 语义自动 clamp
Map<String, dynamic> buildSearchConfigPatch({
  required String? providerId,
  bool keyShown = false,
  String apiKey = '',
  String customEndpoint = '',
  int? maxResults,
}) {
  // v5 审计 P1-11：默认搜索源从 ddg（HTML 抓取，反爬易失败）切换为
  // bing_rss（Bing RSS 免费源，免 Key 即可用），与后端
  // resolveSearchProvider 的 default 回落保持一致。
  final id = normalizeSearchSourceId(providerId) ?? 'bing_rss';
  final out = <String, dynamic>{'provider': id};
  if (keyShown) out['api_key'] = apiKey.trim();
  if (searchSourceHasEndpoint(id)) {
    out['custom_endpoint'] = customEndpoint.trim();
  }
  if (maxResults != null) {
    out['max_results'] =
        maxResults < 1 ? 1 : (maxResults > 20 ? 20 : maxResults);
  }
  return out;
}

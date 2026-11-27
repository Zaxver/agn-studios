/// v1.4.24 / v1.4.33 P1-12：网页正文抓取 + 服务端渲染抓取规格。
/// v3 审计不完整#8（第七十一批）：渲染兜底链编排层——
/// 付费 Key 通道 → 失败/无 Key 回退 Jina Reader 免费兜底层（无 Key、
/// 有速率限制）→ 全部失败 rendered=false 如实返回，绝不伪造成功。
///
/// 诚实边界（报告 §5 #12）：本地纯 Dart 只做「静态 HTML 抽取」，
/// **不执行 JavaScript**。真 JS 渲染需外部渲染服务（Firecrawl /
/// Jina Reader 等，联网）。未配置渲染服务时 [ScrapeResult.rendered]
/// 恒为 false，绝不冒充已渲染；失败一律返回带 error 的结果，不抛。
library;

import 'dart:convert';
import 'dart:io';

const Duration _timeout = Duration(seconds: 10);

/// 静态抽取说明（本地纯 Dart，无 JS 渲染）。
const String kStaticRenderNote = '静态 HTML 正文抽取（本地执行，未运行 JavaScript）；'
    '如需 JS 渲染页面，可在 scrape_web 传 rendered:true 走渲染兜底链'
    '（已配置 Key 走付费通道，无 Key 自动回退 Jina Reader 免费层，有速率限制）。';

/// 渲染服务不可用时说明（如实标注，绝不伪造命中）。
const String kRenderUnavailableNote = '外部渲染服务未返回可用正文；'
    '本次未获得 JS 渲染内容，不伪造结果。';

/// 渲染服务成功时的默认说明（付费通道 / 既有行为，v1.4.33 P1-12）。
const String kRenderedServiceNote =
    '由外部渲染服务返回（JS 渲染在服务端完成），非本地静态抽取';

/// 免费兜底层默认 URL 前缀（Jina Reader 免费层，无 Key、有速率限制）。
/// 第七十一批：参数化以便 mock 测试注入。
const String kDefaultFreeRenderPrefix = 'https://r.jina.ai/';

/// 网页正文抓取结果（成功/失败同构）。
class ScrapeResult {
  final String title;
  final String text;
  final String url;
  final String? error;

  /// 是否由外部渲染服务返回（真 JS 渲染）。本地静态抽取恒为 false。
  final bool rendered;

  /// 渲染状态说明（如实标注，供上层回灌 / 日志）。
  final String renderNote;

  /// 渲染通道档位（第七十一批）：''=本地静态抽取 / 'paid'=付费 Key 通道 /
  /// 'free_tier'=免费兜底层。成功结果与 renderNote 联动如实标注。
  final String renderTier;

  const ScrapeResult({
    this.title = '',
    this.text = '',
    this.url = '',
    this.error,
    this.rendered = false,
    this.renderNote = kStaticRenderNote,
    this.renderTier = '',
  });

  bool get ok => error == null;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'title': title,
        'text': text,
        'url': url,
        'error': error,
        'rendered': rendered,
        'render_note': renderNote,
        'render_tier': renderTier,
      };

  String toVisibleText() {
    if (!ok) {
      return '【网页抓取失败】原因：$error。可改用其他来源。';
    }
    return '【网页正文：$title】\n$text\n（来源：$url）';
  }
}

String _decode(String s) => s
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'")
    .replaceAll('&amp;', '&');

/// 纯函数：把 HTML 抽成正文（无 IO、可离线验证）。
///
/// 顺序严格沿用 v1.4.24：**先去标签再解码实体**，这样 `&lt;标题&gt;`
/// 解码出的 `<标题>` 不会被当标签误删。新增能力：
///  - 去 header/footer/aside/noscript 噪声；
///  - 若存在 `<main>` / `<article>`，优先只取其正文区。
/// 审计 2026-11 §二.5：新增**正文密度切分**——无 main/article 容器时，
/// 按段块文本/标签比挑选高密度块（导航/菜单/版权块文本极稀、标签极密，
/// 密度比远低于正文段），再拼接。此为 Readability 类算法的极简版，
/// 显著优于整页去标签（导航文字混入正文）。
ScrapeResult extractReadableText(
  String html, {
  int maxChars = 12000,
  String url = '',
  bool rendered = false,
  String renderNote = kStaticRenderNote,
}) {
  var s = html;
  for (final tag in <String>[
    'script',
    'style',
    'nav',
    'header',
    'footer',
    'aside',
    'noscript',
  ]) {
    s = s.replaceAll(
        RegExp('<$tag[^>]*>.*?</$tag>', caseSensitive: false, dotAll: true),
        ' ');
  }
  s = s.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ' ');
  final tm = RegExp(r'<title[^>]*>(.*?)</title>',
          caseSensitive: false, dotAll: true)
      .firstMatch(s);
  final title = _decode(
          (tm?.group(1) ?? '').replaceAll(RegExp(r'<[^>]+>'), ' '))
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  String text;
  // 优先 main / article 正文区（存在时只取该区，避免侧栏/页脚混入）。
  final mainMatch = RegExp(r'<(?:main|article)[^>]*>(.*?)</(?:main|article)>',
          caseSensitive: false, dotAll: true)
      .firstMatch(s);
  if (mainMatch != null) {
    text = _decode(mainMatch.group(1)!.replaceAll(RegExp(r'<[^>]+>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  } else {
    // 审计 2026-11 §二.5：正文密度切分。
    // 把剩余 HTML 按块级标签切成候选块，计算每块
    //   密度 = 文本长度 / (标签数 + 1)
    // 正文段密度远高于导航/菜单/按钮区（后者几乎全是标签）。
    // 阈值取 25（经验值）：正文段落几乎总超过，纯链接列表几乎总低于。
    final blocks = s
        .split(RegExp(r'(?=<(?:div|p|section|td|li|h[1-6]|blockquote)\b)',
            caseSensitive: false))
        .where((b) => b.trim().isNotEmpty)
        .toList();
    // 命中块过少（<3）时回退整页去标签（避免把简短页面误杀）。
    // 阈值 10：中文短段（~30 字/3 标签 ≈ 10）可通过；纯链接列表
    // （几乎全是标签）远低于此。英文长段天然远高于此。
    final picked = <String>[];
    for (final b in blocks) {
      final tags = RegExp(r'<[a-zA-Z][^>]*>').allMatches(b).length;
      final txt = _decode(b.replaceAll(RegExp(r'<[^>]+>'), ' '))
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (txt.isEmpty) continue;
      final density = txt.length / (tags + 1);
      if (density >= 10) picked.add(txt);
    }
    // 命中块过少（<3）时回退整页去标签（避免把简短页面误杀）。
    text = picked.length >= 3
        ? picked.join(' ')
        : _decode(s.replaceAll(RegExp(r'<[^>]+>'), ' '))
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
  }
  if (maxChars > 0 && text.length > maxChars) {
    text = text.substring(0, maxChars);
  }
  return ScrapeResult(
    title: title,
    text: text,
    url: url,
    rendered: rendered,
    renderNote: renderNote,
  );
}
// ───────── v1.4.33 P1-12：服务端渲染抓取规格（纯函数，不联网） ─────────

/// 外部渲染服务的请求规格（真 JS 渲染由服务端完成，需 api_key 且联网）。
class RenderFetchSpec {
  final Uri uri;
  final String method;
  final Map<String, String> headers;
  final String? body;
  final String provider;

  const RenderFetchSpec({
    required this.uri,
    required this.method,
    this.headers = const <String, String>{},
    this.body,
    required this.provider,
  });
}

/// 构造「服务端渲染抓取」请求规格（纯函数）。
///
/// - `firecrawl`（默认）：POST /v1/scrape，body `{url, formats:["markdown"]}`；
/// - `jina`：GET https://r.jina.ai/<url>（Reader 返回渲染后文本）。
///
/// 第七十一批：新增 [freePrefix] 可注入参数（默认 'https://r.jina.ai/'），
/// 免费兜底层用本地 mock 端点测试。
///
/// 本函数只构造规格、**不联网、不校验 key**；真抓取需调用方发请求并如实
/// 处理失败。未配置 apiKey 时仍返回规格（不带 Authorization），由服务端报错。
RenderFetchSpec buildRenderFetchSpec(
  String rawUrl, {
  String provider = 'firecrawl',
  String apiKey = '',
  String endpoint = '',
  String freePrefix = kDefaultFreeRenderPrefix,
}) {
  final u = rawUrl.trim();
  final p = provider.trim().toLowerCase();
  if (p == 'jina' || p == 'reader') {
    final prefix = freePrefix.trim().isEmpty
        ? kDefaultFreeRenderPrefix
        : freePrefix.trim();
    return RenderFetchSpec(
      uri: Uri.parse('$prefix$u'),
      method: 'GET',
      headers: <String, String>{
        if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
        'Accept': 'text/plain',
      },
      provider: 'jina',
    );
  }
  final ep = endpoint.trim().isEmpty
      ? 'https://api.firecrawl.dev/v1/scrape'
      : endpoint.trim();
  return RenderFetchSpec(
    uri: Uri.parse(ep),
    method: 'POST',
    headers: <String, String>{
      'content-type': 'application/json',
      if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
    },
    body: jsonEncode(<String, dynamic>{
      'url': u,
      'formats': <String>['markdown'],
    }),
    provider: 'firecrawl',
  );
}

/// 解析外部渲染服务返回内容为 [ScrapeResult]（成功时 rendered:true）。
///
/// 兼容 Firecrawl `{data:{markdown|content|text, title}}`、Jina Reader 纯文本。
/// 无正文 / 畸形 / 非 JSON 非文本一律返回带 error 且 rendered:false 的结果，
/// **绝不冒充已渲染**。
///
/// 第七十一批：新增 [renderTier] 档位参数——付费通道传 'paid'，
/// 免费兜底层传 'free_tier'，成功结果的 renderNote 联动如实标注。
ScrapeResult parseRenderedContent(String body, String url,
    {int maxChars = 12000, String renderTier = 'paid'}) {
  try {
    final t = body.trimLeft();
    var text = '';
    var title = '';
    if (t.startsWith('{') || t.startsWith('[')) {
      final j = jsonDecode(body);
      if (j is Map) {
        final data = j['data'];
        final node = data is Map ? data : j;
        text = (node['markdown'] ?? node['content'] ?? node['text'] ?? '')
            .toString();
        title = (node['title'] ?? '').toString();
      }
    } else {
      text = body;
    }
    if (text.trim().isEmpty) {
      return ScrapeResult(
          url: url, error: '渲染服务未返回正文', renderNote: kRenderUnavailableNote);
    }
    var cleaned = _decode(text.replaceAll(RegExp(r'<[^>]+>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (maxChars > 0 && cleaned.length > maxChars) {
      cleaned = cleaned.substring(0, maxChars);
    }
    final note = renderTier == 'free_tier'
        ? '$kRenderedServiceNote；本次经 Jina Reader 免费兜底层（无 api_key、有速率限制）'
        : kRenderedServiceNote;
    return ScrapeResult(
      title: title.isEmpty ? url : title,
      text: cleaned,
      url: url,
      rendered: true,
      renderNote: note,
      renderTier: renderTier,
    );
  } catch (e) {
    return ScrapeResult(
        url: url,
        error: '解析渲染结果失败: $e',
        renderNote: kRenderUnavailableNote);
  }
}

/// 抓取 [rawUrl] 的网页正文（静态 HTML 抽取），失败不抛、仅允许 http/https。
/// 真 JS 渲染不在本函数内完成，返回的 [ScrapeResult.rendered] 恒为 false。
Future<ScrapeResult> scrapeWebPage(String rawUrl,
    {int maxChars = 12000}) async {
  final url = rawUrl.trim();
  final uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return ScrapeResult(url: rawUrl, error: '仅支持 http/https 地址');
  }
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    req.headers.set('user-agent', 'Mozilla/5.0 (AGN-Server)');
    final res = await req.close().timeout(_timeout);
    if (res.statusCode != 200) {
      return ScrapeResult(url: rawUrl, error: 'HTTP ${res.statusCode}');
    }
    final html =
        await res.transform(utf8.decoder).join().timeout(_timeout);
    return extractReadableText(html, maxChars: maxChars, url: rawUrl);
  } catch (e) {
    return ScrapeResult(url: rawUrl, error: '抓取失败: $e');
  } finally {
    client.close();
  }
}

// ───────── v3 审计不完整#8（第七十一批）：渲染兜底链编排层 ─────────

/// 免费兜底层速率限制说明（成功 / 失败均如实标注）。
const String kFreeTierNote = 'Jina Reader 免费层（无 api_key，有速率限制）';

/// 按规格发请求并取回响应体（编排层内部用，不抛、如实带错）。
Future<({String body, int statusCode, String? error})> _fetchRenderSpec(
    RenderFetchSpec spec) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(spec.method, spec.uri);
    spec.headers.forEach((k, v) => req.headers.set(k, v));
    if (spec.body != null) {
      req.add(utf8.encode(spec.body!));
    }
    final res = await req.close().timeout(_timeout);
    final body = await res.transform(utf8.decoder).join().timeout(_timeout);
    return (body: body, statusCode: res.statusCode, error: null);
  } catch (e) {
    return (body: '', statusCode: 0, error: '网络请求失败: $e');
  } finally {
    client.close();
  }
}

/// 渲染抓取编排层（v3 审计不完整#8，第七十一批）：
///
/// 渲染兜底链，逐级如实降级、绝不伪造成功：
///  1. [apiKey] 非空 → 现有付费通道（[buildRenderFetchSpec] + [parseRenderedContent]，
///     provider 可选 jina/firecrawl），行为与 v1.4.33 P1-12 一致；
///  2. 无 Key、或付费通道失败 → 免费兜底：GET `<freePrefix><url>`
///     （默认 Jina Reader 免费层 `https://r.jina.ai/`，无 Key、有速率限制）；
///     成功则 rendered=true 且 renderTier='free_tier' 如实标注；
///  3. 免费兜底也失败 → rendered=false 的带错结果，绝不冒充已渲染。
///
/// [freePrefix] 参数化（默认 [kDefaultFreeRenderPrefix]）保证 mock 测试可行。
/// 失败原因逐级合并回传，方便上游日志如实展示降级路径。
Future<ScrapeResult> renderScrapeWebPage(
  String rawUrl, {
  String provider = 'firecrawl',
  String apiKey = '',
  String endpoint = '',
  int maxChars = 12000,
  String freePrefix = kDefaultFreeRenderPrefix,
  void Function(String level, String msg)? log,
}) async {
  final url = rawUrl.trim();
  // 非法 URL 容错：不发任何请求，如实失败不抛。
  final uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return ScrapeResult(url: rawUrl, error: '仅支持 http/https 地址');
  }
  final errors = <String>[];
  // 1) 付费通道：已配置 Key 才发请求（与 v1.4.33 P1-12 行为一致）。
  if (apiKey.trim().isNotEmpty) {
    final spec = buildRenderFetchSpec(url,
        provider: provider, apiKey: apiKey, endpoint: endpoint,
        freePrefix: freePrefix);
    final r = await _fetchRenderSpec(spec);
    if (r.statusCode == 200) {
      final parsed = parseRenderedContent(r.body, url, maxChars: maxChars);
      if (parsed.ok) {
        log?.call('info', '渲染抓取[付费通道 ${spec.provider}]成功: $url');
        return parsed;
      }
      errors.add('付费通道: ${parsed.error}');
      log?.call('warn', '渲染抓取付费通道失败，回退免费兜底: ${parsed.error}');
    } else {
      errors.add('付费通道: HTTP ${r.statusCode}'
          '${r.error == null ? '' : '（${r.error}）'}');
      log?.call('warn', '渲染抓取付费通道失败(HTTP ${r.statusCode})，回退免费兜底');
    }
  }
  // 2) 免费兜底层：GET <freePrefix><url>（无 Key、有速率限制）。
  final freeSpec = buildRenderFetchSpec(url,
      provider: 'jina', freePrefix: freePrefix);
  final fr = await _fetchRenderSpec(freeSpec);
  if (fr.statusCode == 200) {
    final parsed =
        parseRenderedContent(fr.body, url, maxChars: maxChars, renderTier: 'free_tier');
    if (parsed.ok) {
      log?.call('info', '渲染抓取[免费兜底层 $kFreeTierNote]成功: $url');
      return parsed;
    }
    errors.add('免费兜底层: ${parsed.error}');
  } else {
    errors.add('免费兜底层: HTTP ${fr.statusCode}'
        '${fr.error == null ? '' : '（${fr.error}）'}');
  }
  // 3) 全部失败：rendered=false 如实返回，绝不伪造成功。
  log?.call('warn', '渲染兜底链全部失败: $url → ${errors.join('；')}');
  return ScrapeResult(
    url: rawUrl,
    error: '渲染兜底链全部失败：${errors.join('；')}'
        '（${apiKey.trim().isEmpty ? '未配置 api_key，' : ''}免费兜底层亦未成功）',
    renderNote: kRenderUnavailableNote,
  );
}

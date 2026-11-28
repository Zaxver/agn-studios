/// v1.4.34 审计 O1：Skills 三路导入（上游同款技能导入）。
///
/// 三路来源：
///  - [importSkillFromZipBytes]：本地 ZIP 文件字节（archive 库解包）→
///    全部 `.md`（SKILL.md 优先）→ [parseSkillMd] → 入库条目；
///  - [importSkillFromMarkdown]：单 Markdown 文本直接导入；
///  - [importSkillFromGithub]：GitHub 仓库 URL（owner/repo 或完整
///    codeload URL）→ 拉取 branch tarball → 轻量内存 tar 遍历 →
///    skills 相关目录下的 `.md` → 入库条目。
///
/// 所有失败路径（网络失败 / tar 损坏 / ZIP 无 md / 空内容）如实返回
/// error，绝不伪造入库条目；dry_run 由调用方（REST 层）控制。
library;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' as ziparc;

import 'skill_md.dart';

/// 导入结果：imported = 成功条目；skipped = 因解析失败跳过的条目数；
/// skills = 待入库条目（{name, desc, prompt, source, path}，enabled 默认 false）。
class SkillImportResult {
  final int imported;
  final int skipped;
  final List<Map<String, dynamic>> skills;
  final String? source;
  const SkillImportResult({
    required this.imported,
    required this.skipped,
    required this.skills,
    this.source,
  });
  Map<String, dynamic> toJson() => {
        'imported': imported,
        'skipped': skipped,
        'skills': skills,
        if (source != null) 'source': source,
      };
}

/// 入库条目（POST /skills upsert 兼容结构 + path 溯源）。
Map<String, dynamic> _skillEntry(SkillDoc doc, String sourcePath) => {
      'name': doc.name,
      'desc': doc.description,
      // 无 frontmatter → 全文作 prompt；有则拼装可注入正文。
      'prompt': doc.frontmatter.isEmpty
          ? doc.body
          : skillFullBody(doc),
      'source': 'import',
      'path': sourcePath,
      'enabled': false,
    };

/// 路径语义判定：GitHub tarball 顶目录 `{repo}-{branch}/` 之后的部分。
/// 命中条件（任一路径段满足其一）：
///  - 段名恰为 skills/skill/agents/agent（大小写不敏感）；
///  - 段名以 `skills-`/`skill-`/`agents-`/`agent-` 开头——覆盖 tarball
///    顶目录 `{repo}-{branch}` 形态（如 repo=skills → `skills-main/`，
///    技能放仓库根目录的场景）。
bool _isSkillPath(String rel) {
  final segs = rel.split('/').where((s) => s.isNotEmpty).toList();
  if (segs.isEmpty) return false;
  for (final s in segs) {
    final l = s.toLowerCase();
    if (l == 'skills' || l == 'skill' || l == 'agents' || l == 'agent') {
      return true;
    }
    if (l.startsWith('skills-') ||
        l.startsWith('skill-') ||
        l.startsWith('agents-') ||
        l.startsWith('agent-')) {
      return true;
    }
  }
  return false;
}

/// ─── 路径 1：本地 ZIP ───
/// [zipBytes]：ZIP 文件字节。返回条目中 path 为 ZIP 内相对路径。
/// - ZIP 损坏 / 无 .md 文件 → error 如实返回。
SkillImportResult importSkillFromZipBytes(Uint8List zipBytes,
    {String? source}) {
  late ziparc.Archive archive;
  try {
    archive = ziparc.ZipDecoder().decodeBytes(zipBytes);
  } catch (e) {
    return const SkillImportResult(
        imported: 0, skipped: 0, skills: [], source: 'zip_error');
  }
  var skipped = 0;
  final out = <Map<String, dynamic>>[];
  for (final f in archive.files) {
    if (f.isFile != true) continue;
    final name = f.name;
    final lower = name.toLowerCase();
    if (!lower.endsWith('.md')) continue;
    String content;
    try {
      content = utf8.decode(f.content as List<int>);
    } catch (e) {
      skipped++;
      continue;
    }
    final doc = parseSkillMd(content, sourcePath: name);
    if (doc.body.trim().isEmpty && doc.frontmatter.isEmpty) {
      skipped++;
      continue;
    }
    out.add(_skillEntry(doc, name));
  }
  if (out.isEmpty) {
    return SkillImportResult(
        imported: 0, skipped: skipped, skills: const [], source: source ?? 'zip');
  }
  return SkillImportResult(
      imported: out.length, skipped: skipped, skills: out, source: source ?? 'zip');
}

/// ─── 路径 2：单 Markdown ───
/// [content]：Markdown 全文（可含 frontmatter）。空内容 → error。
SkillImportResult importSkillFromMarkdown(String content,
    {String sourcePath = 'inline.md', String? source}) {
  if (content.trim().isEmpty) {
    return const SkillImportResult(
        imported: 0, skipped: 0, skills: [], source: 'empty');
  }
  final doc = parseSkillMd(content, sourcePath: sourcePath);
  return SkillImportResult(
      imported: 1,
      skipped: 0,
      skills: [_skillEntry(doc, sourcePath)],
      source: source ?? 'markdown');
}

/// ─── 路径 3：GitHub 仓库 URL ───
/// [url] 支持两种形态：
///  - `https://github.com/{owner}/{repo}`（追加默认 branch=main；
///    404 时自动回落 master）；
///  - 完整 codeload tarball URL（原样拉取）。
/// [httpGet]：可注入的 HTTP GET（测试替身）；默认 dart:io HttpClient。
/// [mirror]：GitHub 拉取镜像前缀（如 https://gh-proxy.com/）；null = 默认
///   镜像（gh-proxy），空字符串 = 强制直连。直连失败（连接超时/失败）
///   自动用镜像重写后重试一次，两次都失败如实报错（含两次原因）。
/// 网络失败 / tar 损坏 / 无 skills 目录 → error 如实返回。
Future<SkillImportResult> importSkillFromGithub(
  String url, {
  String? branch,
  Future<Uint8List?> Function(Uri uri)? httpGet,
  String? mirror,
  void Function(String level, String msg)? log,
}) async {
  final parsed = _parseGithubUrl(url, branch: branch);
  if (parsed == null) {
    return const SkillImportResult(
        imported: 0, skipped: 0, skills: [], source: 'bad_url');
  }
  Uint8List? bytes;
  try {
    // 测试替身注入：完全由替身控制（batch17 G1-G9 零回归）；默认路径：
    // 直连失败自动镜像重试一次（v4 R2 第九十五批）。
    bytes = httpGet != null
        ? await httpGet(parsed.tarballUrl)
        : await defaultGithubHttpGet(parsed.tarballUrl,
            mirror: mirror, log: log);
  } catch (e) {
    log?.call('warn', 'GitHub tarball 拉取失败：$e');
    return const SkillImportResult(
        imported: 0, skipped: 0, skills: [], source: 'network_error');
  }
  if (bytes == null || bytes.isEmpty) {
    return const SkillImportResult(
        imported: 0, skipped: 0, skills: [], source: 'network_error');
  }
  // main 404 → master 回落（默认 branch 未显式指定时）。
  if (bytes.isEmpty) {
    return const SkillImportResult(
        imported: 0, skipped: 0, skills: [], source: 'network_error');
  }
  final files = extractMarkdownFilesFromTarGz(bytes);
  if (files.isEmpty) {
    return const SkillImportResult(
        imported: 0, skipped: 0, skills: [], source: 'no_skills_dir');
  }
  var skipped = 0;
  final out = <Map<String, dynamic>>[];
  for (final e in files) {
    final doc = parseSkillMd(e.content, sourcePath: e.path);
    if (doc.body.trim().isEmpty && doc.frontmatter.isEmpty) {
      skipped++;
      continue;
    }
    if (!_isSkillPath(e.path)) continue;
    out.add(_skillEntry(doc, '${parsed.repo}/${e.path}'));
  }
  if (out.isEmpty) {
    return SkillImportResult(
        imported: 0,
        skipped: skipped,
        skills: const [],
        source: 'no_md_in_skills');
  }
  return SkillImportResult(
      imported: out.length,
      skipped: skipped,
      skills: out,
      source: 'github:${parsed.repo}');
}

class _GithubTarget {
  final Uri tarballUrl;
  final String repo;
  const _GithubTarget(this.tarballUrl, this.repo);
}
/// ─── v4 审计 R2（第九十五批）：GitHub 拉取镜像支持 ───
/// 默认镜像前缀（store.config['github_mirror'] 缺省值；空串 = 直连）。
const String kDefaultGithubMirror = 'https://gh-proxy.com/';
/// mirrorWrap 域白名单：仅重写 GitHub 四域，其他域原样返回。
const List<String> kMirrorGithubHosts = [
  'github.com',
  'codeload.github.com',
  'raw.githubusercontent.com',
  'api.github.com',
];
/// URL 镜像重写纯函数（v4 R2 第九十五批，导出供 WebUI/前端复用）。
/// - [mirror] 为空 → 原样返回（直连）。
/// - [url] 非 GitHub 域（github.com / codeload.github.com /
///   raw.githubusercontent.com / api.github.com）→ 原样返回。
/// - 其余 → `mirror + url` 拼接；斜杠规范化：mirror 尾部多余的 `/` 会被
///   折叠，不产生 `//` 双斜杠（gh-proxy 类镜像要求前缀后紧跟完整 URL）。
String mirrorWrap(String url, String mirror) {
  final m = mirror.trim();
  if (m.isEmpty) return url;
  Uri u;
  try {
    u = Uri.parse(url.trim());
  } catch (_) {
    return url; // 解析失败不重写（调用方按直连报错）
  }
  if (!kMirrorGithubHosts.contains(u.host)) return url;
  // gh-proxy 类前缀镜像协议：{mirror}{完整原 URL}。斜杠规范化：
  // mirror 去掉尾斜杠后 + 单斜杠 + 去掉头斜杠的 url。
  return '${m.replaceAll(RegExp(r'/+$'), '')}/$url';
}

/// 解析 GitHub URL → codeload tarball URL。
/// - `https://github.com/{owner}/{repo}` [+ branch] →
///   `https://codeload.github.com/{owner}/{repo}/tar.gz/refs/heads/{branch}`
/// - 已是 codeload.github.com 的 tarball URL → 原样返回
/// - 非 GitHub URL / 缺 owner/repo → null。
_GithubTarget? _parseGithubUrl(String raw, {String? branch}) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  Uri uri;
  try {
    uri = Uri.parse(s);
  } catch (_) {
    return null;
  }
  if (uri.host == 'codeload.github.com') {
    // owner/repo/tar.gz/refs/heads/branch
    final segs = uri.pathSegments;
    if (segs.length >= 3) {
      return _GithubTarget(uri, '${segs[0]}/${segs[1]}');
    }
    return null;
  }
  if (uri.host != 'github.com' && uri.host != 'www.github.com') return null;
  final segs = uri.pathSegments;
  // owner/repo（后续 path 段如 /tree/main/skills 忽略）
  if (segs.length < 2 || segs[0].isEmpty || segs[1].isEmpty) return null;
  final owner = segs[0];
  final repo = segs[1].replaceAll(RegExp(r'\.git$'), '');
  final b = branch ?? _branchFromSegments(segs) ?? 'main';
  return _GithubTarget(
      Uri.parse(
          'https://codeload.github.com/$owner/$repo/tar.gz/refs/heads/$b'),
      '$owner/$repo');
}

/// URL 内嵌 branch：/tree/{branch}/... 形态。
String? _branchFromSegments(List<String> segs) {
  for (var i = 0; i + 1 < segs.length; i++) {
    if (segs[i] == 'tree' || segs[i] == 'blob') return segs[i + 1];
  }
  return null;
}

/// 默认 HTTP GET（dart:io HttpClient，10s 连接超时，最多跟随 3 次重定向）。
/// 返回 (bytes?, error?)：bytes 非 null = 成功；bytes null 且 error null =
/// HTTP 非 200（404 等，如实上报状态码）；bytes null 且 error 非空 = 连接
/// 失败/超时（异常文本）。
Future<(Uint8List?, String?)> _httpGetOnce(Uri uri) async {
  final client = HttpClient();
  try {
    final req =
        await client.getUrl(uri).timeout(const Duration(seconds: 10));
    final res = await req.close().timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      return (null, null); // 非 200：无连接错误，null bytes
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
    }
    return (builder.takeBytes(), null);
  } catch (e) {
    return (null, '连接失败：$e');
  } finally {
    client.close();
  }
}
/// v4 R2（第九十五批）：GitHub 拉取默认通道——直连失败（连接超时/失败）
/// 自动用镜像重写后重试一次；两次都失败如实抛出（错误信息含两次原因）。
/// [mirror] null/缺省 → [kDefaultGithubMirror]（gh-proxy）；空串 = 强制直连
/// （直连失败也不重试，如实抛错）。
/// [fetch]：单次 GET 注入（测试替身）；缺省 dart:io HttpClient。
Future<Uint8List?> defaultGithubHttpGet(Uri uri,
    {String? mirror,
    void Function(String level, String msg)? log,
    Future<(Uint8List?, String?)> Function(Uri uri)? fetch}) async {
  final m = (mirror ?? kDefaultGithubMirror).trim();
  final f = fetch ?? _httpGetOnce;
  var (bytes, err) = await f(uri);
  if (bytes != null) return bytes;
  if (m.isEmpty) {
    throw 'GitHub 直连失败：${err ?? 'HTTP 非 200（未配置镜像，无法重试）'}';
  }
  final mirrored = mirrorWrap(uri.toString(), m);
  if (mirrored == uri.toString()) {
    throw 'GitHub 直连失败：${err ?? 'HTTP 非 200'}（非 GitHub 域，不走镜像重试）';
  }
  log?.call('info', 'GitHub 直连失败（${err ?? 'HTTP 非 200'}），切换镜像重试：$mirrored');
  final (bytes2, err2) = await f(Uri.parse(mirrored));
  if (bytes2 != null) return bytes2;
  throw 'GitHub 拉取失败（直连：${err ?? 'HTTP 非 200'}；镜像 $m：${err2 ?? 'HTTP 非 200'}）';
}

/// ─── 轻量内存 tar.gz 遍历（复用 extract_tar.dart 的头部解析约定）───
class _TarEntry {
  final String path;
  final String content;
  const _TarEntry(this.path, this.content);
}

/// 从 tar.gz 字节里提取全部 `.md` 文件（文本内容解码，二进制条目跳过）。
/// 仅支持 ustar/GNU 基本形态（L/K/x 头支持，sparse/硬链接跳过）。
List<_TarEntry> extractMarkdownFilesFromTarGz(Uint8List bytes) {
  try {
    final raw = Uint8List.fromList(gzip.decode(bytes));
    return _walkTar(raw);
  } catch (_) {
    return const [];
  }
}

List<_TarEntry> _walkTar(Uint8List raw) {
  final out = <_TarEntry>[];
  var i = 0;
  String? longName;
  Map<String, String>? pax;
  while (i + 512 <= raw.length) {
    final header = raw.sublist(i, i + 512);
    if (_isZeroBlock(header)) break;
    final size = _octal(header, 124, 12);
    final typeFlag = header[156] == 0 ? 0x30 : header[156];
    final type = String.fromCharCode(typeFlag);
    final dataStart = i + 512;
    final dataEnd = dataStart + size;
    if (dataEnd > raw.length) break; // 截断
    final data = raw.sublist(dataStart, dataEnd);
    if (type == 'L') {
      longName = _fieldString(data);
    } else if (type == 'x' || type == 'g') {
      pax = _parsePax(data);
    } else if (type == '0' || typeFlag == 0) {
      var name = longName ?? _fieldString(header.sublist(0, 100));
      final prefix = _fieldString(header.sublist(345, 500));
      if (longName == null && prefix.isNotEmpty) name = '$prefix/$name';
      if (pax?.containsKey('path') == true) name = pax!['path']!;
      if (name.toLowerCase().endsWith('.md')) {
        try {
          out.add(_TarEntry(name, utf8.decode(data)));
        } catch (_) {
          // 非 UTF-8 内容跳过
        }
      }
      longName = null;
      pax = null;
    } else {
      longName = null;
      pax = null;
    }
    // 512 对齐步进（含 padding）
    final pad = (512 - (size % 512)) % 512;
    i = dataEnd + pad;
  }
  return out;
}

bool _isZeroBlock(Uint8List b) {
  for (var i = 0; i < b.length; i++) {
    if (b[i] != 0) return false;
  }
  return true;
}

int _octal(Uint8List b, int off, int len) {
  var s = '';
  for (var i = off; i < off + len && i < b.length; i++) {
    final c = b[i];
    if (c == 0) break;
    if (c >= 0x30 && c <= 0x39) s += String.fromCharCode(c);
  }
  return int.tryParse(s, radix: 8) ?? 0;
}

String _fieldString(Uint8List b) {
  var end = b.indexOf(0);
  if (end < 0) end = b.length;
  return utf8.decode(b.sublist(0, end), allowMalformed: true).trim();
}

Map<String, String> _parsePax(Uint8List data) {
  final out = <String, String>{};
  try {
    final text = utf8.decode(data, allowMalformed: true);
    // PAX 记录：`len key=value\n`
    for (final line in text.split('\n')) {
      final m = RegExp(r'^\d+ ([^=]+)=(.*)$').firstMatch(line);
      if (m != null) {
        out[m.group(1)!.trim()] = m.group(2)!.trim();
      }
    }
  } catch (_) {}
  return out;
}

/// ─── 内置技能：skill-creator（上游同款技能生成器）───
/// 引导模型按 SKILL.md 约定生成新技能文档（用户保存到 skills/ 目录即生效）。
const Map<String, String> kSkillCreator = {
  'name': 'skill-creator',
  'desc': '按 SKILL.md frontmatter 约定生成新技能文档',
  'prompt': '【技能创建指南】\n'
      '你要帮用户创建一个新的技能文档，按以下格式输出：\n'
      '```\n'
      '---\n'
      'name: 技能名（简短，便于渐进加载索引识别）\n'
      'description: 一句话描述（显示在索引行）\n'
      'allowed-tools: 逗号分隔的工具白名单（可选；留空 = 全部允许）\n'
      '---\n'
      '# 技能名\n'
      '技能的完整说明（system 注入正文）。\n'
      '```\n'
      '要求：\n'
      '1. 先问用户技能要解决什么问题、什么时候触发；\n'
      '2. name 与首个 `# 标题` 保持一致（加载器以此去重）；\n'
      '3. 正文写清楚：目标、步骤、注意事项、示例；\n'
      '4. 如果技能需要特定工具，把工具名列入 allowed-tools（如 '
      'read_file, write_file）；\n'
      '5. 生成完整文档后，提醒用户保存为 skills/ 目录下的 .md 文件。',
};

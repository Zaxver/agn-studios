/// AGN Server —— 本地 Skills 协议（SKILL.md / frontmatter / 渐进加载）
///
/// 纯解析/拼装工具，无 IO、无第三方依赖。SKILL.md 约定：
/// ```
/// ---
/// name: 翻译助手
/// description: 中英互译
/// allowed-tools: read_file, write_file
/// ---
/// # 翻译助手
/// 正文……
/// ```
/// 仅支持简单 `key: value`、`key: |` 多行块，忽略 `#` 注释行。
library;

import 'dart:convert';

/// 解析后的单个技能文档。
class SkillDoc {
  final String name;
  final String description;
  final String body;
  final String sourcePath;
  final Map<String, String> frontmatter;

  const SkillDoc({
    required this.name,
    required this.description,
    required this.body,
    required this.sourcePath,
    required this.frontmatter,
  });
}

class _Split {
  final Map<String, String> front;
  final String body;
  const _Split(this.front, this.body);
}

/// 把 [content] 拆成 frontmatter 与正文。无 frontmatter / 未闭合时 front 为空。
_Split _split(String content) {
  final lines = const LineSplitter().convert(content);
  final hasFm = lines.isNotEmpty && lines.first.trim() == '---';
  if (!hasFm) {
    return _Split(<String, String>{}, _joinBody(lines));
  }
  var end = -1;
  for (var i = 1; i < lines.length; i++) {
    if (lines[i].trim() == '---') {
      end = i;
      break;
    }
  }
  if (end < 0) {
    return _Split(<String, String>{}, _joinBody(lines));
  }
  return _Split(
    _parseFrontmatter(lines.sublist(1, end)),
    _joinBody(lines.sublist(end + 1)),
  );
}

/// 去掉前导空行后重组正文。
String _joinBody(List<String> lines) {
  var i = 0;
  while (i < lines.length && lines[i].trim().isEmpty) {
    i++;
  }
  return lines.sublist(i).join('\n');
}

Map<String, String> _parseFrontmatter(List<String> lines) {
  final out = <String, String>{};
  String? blockKey;
  var blockLines = <String>[];

  void commitBlock() {
    if (blockKey != null) {
      out[blockKey!] = blockLines.join('\n').trim();
      blockKey = null;
      blockLines = <String>[];
    }
  }

  for (final line in lines) {
    // 多行块收集中：缩进行 / 空行都并入块，直到遇到非缩进行
    if (blockKey != null) {
      final indented = line.startsWith(' ') || line.startsWith('\t');
      if (indented || line.trim().isEmpty) {
        blockLines.add(_stripIndent(line));
        continue;
      }
      commitBlock();
    }
    final t = line.trim();
    if (t.isEmpty || t.startsWith('#')) continue; // 空行 / 注释行
    final colon = t.indexOf(':');
    if (colon <= 0) continue;
    final key = t.substring(0, colon).trim();
    final value = t.substring(colon + 1).trim();
    if (value == '|' || value == '>') {
      blockKey = key;
      blockLines = <String>[];
      continue;
    }
    out[key] = _unquote(value);
  }
  commitBlock();
  return out;
}

String _stripIndent(String line) =>
    line.replaceFirst(RegExp(r'^[ \t]+'), '');

String _unquote(String v) {
  if (v.length >= 2) {
    final a = v.substring(0, 1);
    final b = v.substring(v.length - 1);
    if ((a == '"' && b == '"') || (a == "'" && b == "'")) {
      return v.substring(1, v.length - 1);
    }
  }
  return v;
}

String? _firstHeading(String body) {
  for (final line in const LineSplitter().convert(body)) {
    final m = RegExp(r'^\s*#+\s*(.+?)\s*$').firstMatch(line);
    if (m != null) return m.group(1)!.trim();
  }
  return null;
}

bool _hasSameNameHeading(String body, String name) {
  if (name.isEmpty) return false;
  for (final line in const LineSplitter().convert(body)) {
    final m = RegExp(r'^\s*#+\s*(.+?)\s*$').firstMatch(line);
    if (m != null) {
      final h = m.group(1)!.trim();
      if (h == name || h.contains(name)) return true;
    }
  }
  return false;
}

String _baseNameNoExt(String path) {
  var base = path.split(RegExp(r'[\\/]')).last;
  final dot = base.lastIndexOf('.');
  if (dot > 0) base = base.substring(0, dot);
  return base.trim();
}

/// 解析 SKILL.md（或任意含 frontmatter 的文本）。
///
/// [name] 回落顺序：frontmatter.name → 首个 `# 标题` → [sourcePath] 文件名
/// 去扩展名 → `'未命名技能'`。description 缺省 ''，其余 frontmatter 键
/// 原样保留在 [SkillDoc.frontmatter]。
SkillDoc parseSkillMd(String content, {String sourcePath = ''}) {
  final s = _split(content);
  var name = s.front['name'] ?? '';
  if (name.isEmpty) {
    name = _firstHeading(s.body) ?? '';
    if (name.isEmpty && sourcePath.isNotEmpty) {
      name = _baseNameNoExt(sourcePath);
    }
    if (name.isEmpty) name = '未命名技能';
  }
  return SkillDoc(
    name: name,
    description: s.front['description'] ?? '',
    body: s.body,
    sourcePath: sourcePath,
    frontmatter: s.front,
  );
}

/// 去掉 frontmatter 块后的正文（无 frontmatter 时 = 全文，去前导空行）。
String stripFrontmatter(String content) => _split(content).body;

/// 索引行：`«name»（description）`，无描述时 `«name»`。
String skillIndexLine(SkillDoc d) =>
    '«${d.name}»${d.description.isNotEmpty ? '（${d.description}）' : ''}';

/// 可注入的完整正文：`# name` + 描述行 + body；body 已含同名标题时不重复加。
String skillFullBody(SkillDoc d) {
  final parts = <String>[];
  if (!_hasSameNameHeading(d.body, d.name)) {
    parts.add('# ${d.name}');
  }
  if (d.description.isNotEmpty) parts.add(d.description);
  if (d.body.trim().isNotEmpty) parts.add(d.body.trim());
  return parts.join('\n\n');
}

/// v1.4.23 链路核心纯函数集（三）：记忆检索排序（关键词加权 + 同义词归一 +
/// 时间衰减，仍不引入向量库）。纯 Dart SDK、零业务依赖。
library;

import 'dart:math' as math;

/// 记忆条目（纯数据结构，不依赖 store.dart）。
class MemoryEntry {
  final String content;
  final String title;
  final List<String> tags;
  final int? timestampMs; // ms epoch；null = 无时间信息
  const MemoryEntry({
    required this.content,
    this.title = '',
    this.tags = const <String>[],
    this.timestampMs,
  });
}

class MemoryRankResult {
  final MemoryEntry entry;
  final double score;
  const MemoryRankResult(this.entry, this.score);
}

/// 小同义词表：规范词 -> 别名列表（命中任一别名即视为命中该概念）。
const Map<String, List<String>> kSynonyms = <String, List<String>>{
  '手机': <String>['手机', '移动电话', '电话', 'smartphone', 'phone'],
  '电脑': <String>['电脑', '计算机', '笔记本', 'pc', 'laptop', 'computer'],
  '名字': <String>['名字', '姓名', '称呼', 'name', '叫我'],
  '喜欢': <String>['喜欢', '爱好', '偏好', '最爱', 'like', 'love', 'favorite'],
  '工作': <String>['工作', '职业', '上班', '公司', 'job', 'work'],
  '地址': <String>['地址', '住址', '住在', '位置', 'address'],
};

/// 查询关键词：英文/数字词 + 中文连续串的 2-gram（bigram）。
List<String> _queryTerms(String q) {
  final terms = <String>{};
  for (final m in RegExp(r'[a-z0-9]{2,}').allMatches(q)) {
    terms.add(m.group(0)!);
  }
  for (final m in RegExp(r'[一-龥]{2,}').allMatches(q)) {
    final s = m.group(0)!;
    for (var i = 0; i + 2 <= s.length; i++) {
      terms.add(s.substring(i, i + 2));
    }
  }
  return terms.toList();
}

/// 关键词加权（标题/标签权重更高）+ 同义词归一 + 时间衰减 + n-gram 余弦
/// 语义相似（纯 Dart 近似，不引向量库），返回 topN。
/// [nowMs] 可注入以便测试确定性；[decayHalfLifeDays] 为时间衰减半衰期（天）。
/// 审计 2026-11 §二.7：语义层 = 查询与条目全文的 n-gram 余弦相似度
/// （中文 2-gram + 英文词），命中无直接关键词重叠但语汇相邻的记忆。
List<MemoryRankResult> rankMemories(
  List<MemoryEntry> memories,
  String query, {
  int topN = 5,
  int? nowMs,
  double titleWeight = 3.0,
  double tagWeight = 2.5,
  double contentWeight = 1.0,
  double decayHalfLifeDays = 30.0,
  double semanticWeight = 1.5,
}) {
  if (query.trim().isEmpty || memories.isEmpty) return <MemoryRankResult>[];
  final q = query.toLowerCase();

  // 同义词概念：query 命中某组任一别名 → 该组全部别名都算命中词。
  final concepts = <String, List<String>>{};
  for (final e in kSynonyms.entries) {
    if (e.value.any((a) => q.contains(a))) concepts[e.key] = e.value;
  }
  final synonymWords = <String>{for (final al in concepts.values) ...al};
  final terms = _queryTerms(q).where((t) => !synonymWords.contains(t)).toList();

  // 语义层：查询 n-gram 向量（与每条目目全文算余弦）。
  final qGrams = _ngramCounts(q);

  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final scored = <MemoryRankResult>[];
  for (final m in memories) {
    final title = m.title.toLowerCase();
    final content = m.content.toLowerCase();
    final tags = m.tags.map((t) => t.toLowerCase()).join(' ');
    var score = 0.0;

    for (final aliases in concepts.values) {
      final inTitle = aliases.any((a) => title.contains(a));
      final inTags = aliases.any((a) => tags.contains(a));
      final inContent = aliases.any((a) => content.contains(a));
      if (inTitle || inTags || inContent) {
        score += (inTitle ? titleWeight : 0.0) +
            (inTags ? tagWeight : 0.0) +
            (inContent ? contentWeight : 0.0);
      }
    }
    for (final w in terms) {
      final wl = math.min(w.length, 6) / 2.0;
      if (title.contains(w)) score += titleWeight * wl;
      if (tags.contains(w)) score += tagWeight * wl;
      if (content.contains(w)) score += contentWeight * wl;
    }
    // 语义相似层：无直接关键词重叠也能按语汇邻居得分（余弦 0~1）。
    if (semanticWeight > 0 && qGrams.isNotEmpty) {
      final dGrams = _ngramCounts('$title $tags $content');
      final sim = _cosine(qGrams, dGrams);
      if (sim > 0) score += semanticWeight * sim;
    }
    if (score <= 0) continue;

    // 时间衰减：越近权重越高（半衰期 decayHalfLifeDays，下限 0.05）。
    var decay = 1.0;
    if (m.timestampMs != null && m.timestampMs! > 0) {
      final ageDays = ((now - m.timestampMs!) / 86400000.0).clamp(0.0, 100000.0);
      final raw = math.pow(0.5, ageDays / decayHalfLifeDays).toDouble();
      decay = raw < 0.05 ? 0.05 : (raw > 1.0 ? 1.0 : raw);
    }
    scored.add(MemoryRankResult(m, score * decay));
  }
  scored.sort((a, b) => b.score.compareTo(a.score));
  return scored.take(topN).toList();
}

/// n-gram 词频向量：英文/数字整词 + 中文 2-gram（审计 §二.7 语义层）。
Map<String, int> _ngramCounts(String s) {
  final out = <String>{};
  for (final m in RegExp(r'[a-z0-9]{2,}').allMatches(s)) {
    out.add(m.group(0)!);
  }
  for (final m in RegExp(r'[一-龥]{2,}').allMatches(s)) {
    final t = m.group(0)!;
    for (var i = 0; i + 2 <= t.length; i++) {
      out.add(t.substring(i, i + 2));
    }
  }
  final counts = <String, int>{};
  for (final g in out) {
    counts[g] = (counts[g] ?? 0) + 1;
  }
  return counts;
}

/// 词频向量的余弦相似度（0~1；任意一方为空返回 0）。
double _cosine(Map<String, int> a, Map<String, int> b) {
  if (a.isEmpty || b.isEmpty) return 0.0;
  var dot = 0.0;
  for (final e in a.entries) {
    final bv = b[e.key];
    if (bv != null) dot += e.value * bv;
  }
  if (dot <= 0) return 0.0;
  var na = 0.0;
  for (final v in a.values) {
    na += v * v;
  }
  var nb = 0.0;
  for (final v in b.values) {
    nb += v * v;
  }
  if (na <= 0 || nb <= 0) return 0.0;
  return dot / (math.sqrt(na) * math.sqrt(nb));
}

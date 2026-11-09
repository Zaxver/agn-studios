/// v1.4.25 纯函数数据层（二）：会话消息全文倒排索引（中英文分词 +
/// 词长加权 + snippet 高亮）。纯 Dart SDK，零业务依赖。
library;

/// 停用词：中文虚词单字 + 英文常见虚词。
const Set<String> _stopWords = <String>{
  '的', '了', '和', '是', '在', '也', '就', '都', '而', '及', '与', '或',
  '这', '那', '之', '以', '于', '把', '被', '让',
  'the', 'a', 'an', 'is', 'are', 'was', 'were', 'be', 'been', 'being',
  'and', 'or', 'of', 'to', 'in', 'it', 'on', 'with', 'as', 'at', 'by',
  'for', 'from', 'this', 'that', 'these', 'those', 'not', 'no',
};

/// 归一化分词：英文/数字按 [a-z0-9]+ 小写词；中文按单字 + 相邻 2-gram；
/// 去停用词。返回词列表（倒排索引与搜索共用）。
List<String> _tokenize(String text) {
  final lower = text.toLowerCase();
  final tokens = <String>[];
  for (final m in RegExp(r'[a-z0-9]+').allMatches(lower)) {
    final w = m.group(0)!;
    if (!_stopWords.contains(w)) tokens.add(w);
  }
  for (final m in RegExp(r'[一-龥]+').allMatches(lower)) {
    final s = m.group(0)!;
    for (var i = 0; i < s.length; i++) {
      final c = s.substring(i, i + 1);
      if (!_stopWords.contains(c)) tokens.add(c);
      if (i + 2 <= s.length) {
        final bi = s.substring(i, i + 2);
        if (!_stopWords.contains(bi)) tokens.add(bi);
      }
    }
  }
  return tokens;
}

/// 供测试与复用：返回空格分隔的归一化词串。
String tokenizeForSearch(String text) => _tokenize(text).join(' ');

/// content 可能是 String 或 List(parts)；只抽取文本。
String _extractText(dynamic content) {
  if (content is String) return content;
  if (content is List) {
    final parts = <String>[];
    for (final p in content) {
      if (p is String) {
        parts.add(p);
      } else if (p is Map) {
        final t = p['text'] ?? p['content'] ?? p['value'];
        if (t is String) parts.add(t);
      }
    }
    return parts.join('\n');
  }
  return '';
}

/// 单条命中结果。
class MessageHit {
  final String conversationId;
  final String messageId;
  final String role;
  final String snippet;
  final int score;

  const MessageHit(this.conversationId, this.messageId, this.role,
      this.snippet, this.score);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'conversationId': conversationId,
        'messageId': messageId,
        'role': role,
        'snippet': snippet,
        'score': score,
      };
}

/// 一条已索引消息（内部）。
class _Doc {
  final String convId;
  final String msgId;
  final String role;
  final String text;
  const _Doc(this.convId, this.msgId, this.role, this.text);
}

/// 会话消息全文索引。
class MessageIndex {
  /// token -> convId -> msgId -> 命中次数。
  final Map<String, Map<String, Map<String, int>>> _postings =
      <String, Map<String, Map<String, int>>>{};

  /// convId -> (msgId -> doc)，用于 snippet / size / 重复索引清理。
  final Map<String, Map<String, _Doc>> _docs =
      <String, Map<String, _Doc>>{};

  MessageIndex();

  /// 索引一个会话；同一 convId 重复 index 先清旧数据。
  void indexConversation(String convId, List<dynamic> messages) {
    removeConversation(convId);
    final docs = <String, _Doc>{};
    var seq = 0;
    for (final m in messages) {
      seq++;
      if (m is! Map) continue;
      final rawId = m['id']?.toString() ?? '';
      final msgId = rawId.isEmpty ? 'm$seq' : rawId;
      final role = m['role']?.toString() ?? '';
      final text = _extractText(m['content']);
      final doc = _Doc(convId, msgId, role, text);
      docs[msgId] = doc;

      final freq = <String, int>{};
      for (final t in _tokenize(text)) {
        freq[t] = (freq[t] ?? 0) + 1;
      }
      for (final e in freq.entries) {
        _postings
            .putIfAbsent(e.key, () => <String, Map<String, int>>{})
            .putIfAbsent(convId, () => <String, int>{})[msgId] = e.value;
      }
    }
    _docs[convId] = docs;
  }

  /// 全文搜索：按命中词数 × 词长加权；同分按 messageId 倒序。
  List<MessageHit> search(String query, {int limit = 20, String? convId}) {
    final qSet = _tokenize(query).toSet();
    if (qSet.isEmpty) return <MessageHit>[];

    final scores = <_Doc, int>{};
    final matched = <_Doc, Set<String>>{};
    for (final t in qSet) {
      final byConv = _postings[t];
      if (byConv == null) continue;
      final weight = t.length; // 词越长权重越高
      for (final e in byConv.entries) {
        final cid = e.key;
        if (convId != null && cid != convId) continue;
        final docs = _docs[cid];
        if (docs == null) continue;
        for (final msgId in e.value.keys) {
          final doc = docs[msgId];
          if (doc == null) continue;
          scores[doc] = (scores[doc] ?? 0) + weight;
          (matched[doc] ??= <String>{}).add(t);
        }
      }
    }

    final hits = scores.keys.toList();
    hits.sort((a, b) {
      final c = scores[b]!.compareTo(scores[a]!);
      if (c != 0) return c;
      return b.msgId.compareTo(a.msgId); // 新的在前
    });

    return hits
        .take(limit)
        .map((d) => MessageHit(d.convId, d.msgId, d.role,
            _snippet(d.text, matched[d] ?? const <String>{}), scores[d]!))
        .toList();
  }

  /// 取前 120 字，命中词用 【】 包裹（最长不重叠匹配，最多 3 处）。
  String _snippet(String text, Set<String> matched) {
    final base = text.length > 120 ? text.substring(0, 120) : text;
    final words = matched.where((w) => w.isNotEmpty).toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final buf = StringBuffer();
    var i = 0;
    var highlights = 0;
    while (i < base.length && highlights < 3) {
      String? hit;
      for (final w in words) {
        if (i + w.length <= base.length &&
            base.substring(i, i + w.length).toLowerCase() == w) {
          hit = w;
          break;
        }
      }
      if (hit != null) {
        buf.write('【');
        buf.write(base.substring(i, i + hit.length));
        buf.write('】');
        i += hit.length;
        highlights++;
      } else {
        buf.write(base.substring(i, i + 1));
        i++;
      }
    }
    if (i < base.length) buf.write(base.substring(i));
    return buf.toString();
  }

  /// 移除某会话的全部索引数据。
  void removeConversation(String convId) {
    _docs.remove(convId);
    final emptyTokens = <String>[];
    for (final e in _postings.entries) {
      e.value.remove(convId);
      if (e.value.isEmpty) emptyTokens.add(e.key);
    }
    for (final t in emptyTokens) {
      _postings.remove(t);
    }
  }

  /// 已索引的消息总数。
  int get size => _docs.values.fold(0, (n, m) => n + m.length);

  void clear() {
    _docs.clear();
    _postings.clear();
  }
}

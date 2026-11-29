/// v1.4.25 纯函数数据层（三）：会话元数据（收藏/锁定/文件夹/分组/标签/
/// 归档）读写、过滤、汇总、批量迁移。纯 Dart SDK，零业务依赖。
library;

/// 从 conv 拷贝一份 meta（不 mutate 原对象）。
Map<String, dynamic> _readMetaRaw(Map<String, dynamic> conv) {
  final meta = <String, dynamic>{};
  final existing = conv['meta'];
  if (existing is Map) {
    existing.forEach((k, v) => meta[k.toString()] = v);
  }
  return meta;
}

/// v4 需求清单六章（第一百批）：会话模式三态（chat / code / dual）。
///
/// 语义：chat = 纯聊天（气泡强制、隐藏思考、预设回答，行为实现归 101/102 批）；
/// code = 编码/工具模式；dual = 双模式兼容，由模型自行取舍。
/// 缺省及非法值一律回退 [kDefaultConversationMode]（'code'）——与现状一致：
/// 本批之前所有会话的既有形态就是 code 形态，升级零感知。
const List<String> kConversationModes = <String>['chat', 'code', 'dual'];
const String kDefaultConversationMode = 'code';

/// 模式值归一：命中白名单返回规范化小写值，否则返回 null（调用方决定
/// 保留原值 / 回退默认）。纯函数，不抛异常。
String? normalizeConversationMode(dynamic v) {
  if (v == null) return null;
  final s = v.toString().trim().toLowerCase();
  return kConversationModes.contains(s) ? s : null;
}

bool? _asBool(dynamic v) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.toLowerCase().trim();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no') return false;
  }
  return null;
}

/// 应用 patch，返回新 Map（不改原 conv）。仅处理支持的键；bool 值容错；
/// meta 子 map 与顶层 favorite/locked/folder/tags/archived 双向镜像；
/// group 写顶层并保留。
Map<String, dynamic> applyConversationMeta(
    Map<String, dynamic> conv, Map<String, dynamic> patch) {
  final result = Map<String, dynamic>.from(conv);
  final meta = _readMetaRaw(conv);

  for (final key in const <String>['favorite', 'locked', 'archived']) {
    if (!patch.containsKey(key)) continue;
    final b = _asBool(patch[key]);
    if (b == null) continue;
    meta[key] = b;
    result[key] = b; // 镜像顶层
  }

  if (patch.containsKey('folder') && patch['folder'] != null) {
    final v = patch['folder'].toString();
    meta['folder'] = v;
    result['folder'] = v;
  }

  if (patch.containsKey('tags') && patch['tags'] is List) {
    final v = (patch['tags'] as List).map((e) => e.toString()).toList();
    meta['tags'] = v;
    result['tags'] = v;
  }
  if (patch.containsKey('group') && patch['group'] != null) {
    result['group'] = patch['group'].toString();
  }

  // v4 第一百批：会话模式——白名单三态，非法值忽略（不落库、不报错）。
  if (patch.containsKey('mode')) {
    final m = normalizeConversationMode(patch['mode']);
    if (m != null) {
      meta['mode'] = m;
      result['mode'] = m; // 镜像顶层（列表接口也带得到）
    }
  }


  // 字段不存在时不凭空写入 meta；有内容则整体替换为新拷贝。
  if (meta.isNotEmpty) result['meta'] = meta;
  return result;
}

/// 读取会话元数据（meta 优先，兼容顶层旧字段），带默认值。
Map<String, dynamic> readConversationMeta(Map<String, dynamic> conv) {
  final meta = _readMetaRaw(conv);
  dynamic pick(String key, dynamic fallback) {
    if (meta.containsKey(key)) return meta[key];
    if (conv.containsKey(key)) return conv[key];
    return fallback;
  }

  bool asBool(dynamic v, bool d) => _asBool(v) ?? d;
  List<String> asTags(dynamic v) => v is List
      ? v.map((e) => e.toString()).toList()
      : <String>[];

  return <String, dynamic>{
    'favorite': asBool(pick('favorite', false), false),
    'locked': asBool(pick('locked', false), false),
    'folder': (pick('folder', '') ?? '').toString(),
    'tags': asTags(pick('tags', <String>[])),
    'archived': asBool(pick('archived', false), false),
    'group': (conv['group'] ?? meta['group'] ?? '').toString(),
    // v4 第一百批：会话模式（meta 优先、顶层兼容、非法/缺失回退 code）。
    'mode': normalizeConversationMode(pick('mode', null)) ??
        kDefaultConversationMode,
  };
}

/// 逐项 AND 过滤；query 对 title/group/folder 做 contains（大小写不敏感）；
/// 返回原 Map 引用列表。
List<Map<String, dynamic>> filterConversations(
    List<Map<String, dynamic>> convs,
    {String? folder,
    bool? favorite,
    bool? locked,
    bool? archived,
    String? query}) {
  final out = <Map<String, dynamic>>[];
  for (final c in convs) {
    final m = readConversationMeta(c);
    if (folder != null && m['folder'] != folder) continue;
    if (favorite != null && m['favorite'] != favorite) continue;
    if (locked != null && m['locked'] != locked) continue;
    if (archived != null && m['archived'] != archived) continue;
    if (query != null && query.isNotEmpty) {
      final q = query.toLowerCase();
      final hay = <dynamic>[c['title'], m['group'], m['folder']]
          .map((e) => (e ?? '').toString().toLowerCase())
          .join(' ');
      if (!hay.contains(q)) continue;
    }
    out.add(c);
  }
  return out;
}

/// {folderName: count}，未分类归入 ''，含总数键 '__all__'。
Map<String, int> folderSummary(List<Map<String, dynamic>> convs) {
  final out = <String, int>{};
  for (final c in convs) {
    final f = readConversationMeta(c)['folder'].toString();
    out[f] = (out[f] ?? 0) + 1;
  }
  out['__all__'] = convs.length;
  return out;
}

/// 原地迁移命中 id 的 meta.folder / 顶层 folder；返回真正改动的 id 列表。
List<String> bulkMoveToFolder(
    List<Map<String, dynamic>> convs, List<String> ids, String folder) {
  final idSet = ids.toSet();
  final changed = <String>[];
  for (final c in convs) {
    final id = c['id']?.toString() ?? '';
    if (!idSet.contains(id)) continue;
    final meta = _readMetaRaw(c);
    meta['folder'] = folder;
    c['meta'] = meta;
    c['folder'] = folder;
    changed.add(id);
  }
  return changed;
}

/// 原地设置 favorite/locked/archived；返回改动的 id 列表。
List<String> bulkSetFlag(List<Map<String, dynamic>> convs, List<String> ids,
    String flag, bool value) {
  if (!const <String>['favorite', 'locked', 'archived'].contains(flag)) {
    return <String>[];
  }
  final idSet = ids.toSet();
  final changed = <String>[];
  for (final c in convs) {
    final id = c['id']?.toString() ?? '';
    if (!idSet.contains(id)) continue;
    final meta = _readMetaRaw(c);
    meta[flag] = value;
    c['meta'] = meta;
    c[flag] = value;
    changed.add(id);
  }
  return changed;
}

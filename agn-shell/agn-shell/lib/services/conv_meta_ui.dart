/// v4 审计批（第 96 批）：会话元数据 UI 纯函数层。
///
/// 会话长按菜单（置顶/收藏/锁定/移入文件夹/归档）+ 侧栏筛选栏
/// （全部/收藏/归档 + 文件夹下拉）+ 列表搜索共用的排序/过滤/锁定判断。
///
/// 设计边界：
/// - 服务端 conversation_meta.dart（v1.4.25）支持 favorite / locked /
///   folder / tags / archived / group，**没有 pinned 键**。本批为纯前端批，
///   置顶不改服务端——pinned 状态落本地偏好文件（[PinnedConvs]）。
/// - 归档沿用现有 group='归档' 机制（main_screen 长按菜单既有行为）。
/// - 本文件无 Flutter UI 依赖（服务层纯函数）；PinnedConvs 文件读写
///   通过 path_provider，测试用 [PinnedConvs.docDirProvider] 注入临时目录。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 会话元数据读取（meta 子对象优先，兼容顶层旧字段——与服务端
/// readConversationMeta 同构的容错读取）。
class ConvMetaUi {
  static bool asBool(dynamic v, [bool d = false]) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final s = v.toLowerCase().trim();
      if (s == 'true' || s == '1' || s == 'yes') return true;
      if (s == 'false' || s == '0' || s == 'no') return false;
    }
    return d;
  }

  /// favorite：meta 优先，顶层兼容。
  static bool isFavorite(Map<String, dynamic> conv) {
    final meta = conv['meta'];
    if (meta is Map && meta.containsKey('favorite')) {
      return asBool(meta['favorite']);
    }
    return asBool(conv['favorite']);
  }

  /// locked：meta 优先，顶层兼容。
  static bool isLocked(Map<String, dynamic> conv) {
    final meta = conv['meta'];
    if (meta is Map && meta.containsKey('locked')) {
      return asBool(meta['locked']);
    }
    return asBool(conv['locked']);
  }

  /// folder：meta 优先，顶层兼容；空串 = 未分类。
  static String folderOf(Map<String, dynamic> conv) {
    final meta = conv['meta'];
    if (meta is Map && meta['folder'] != null) {
      return meta['folder'].toString();
    }
    return (conv['folder'] ?? '').toString();
  }

  /// archived：meta 优先，顶层兼容。
  static bool isArchived(Map<String, dynamic> conv) {
    final meta = conv['meta'];
    if (meta is Map && meta.containsKey('archived')) {
      return asBool(meta['archived']);
    }
    return asBool(conv['archived']);
  }

  /// group（顶层既有字段，'归档' 判定沿用）。
  static String groupOf(Map<String, dynamic> conv) =>
      (conv['group'] ?? '').toString();

  /// 侧栏判定：归档会话不在默认列表显示（group='归档' 或 meta.archived）。
  static bool hiddenInDrawer(Map<String, dynamic> conv) =>
      groupOf(conv) == '归档' || isArchived(conv) ||
      // v5 审计 P0-2：子代理子会话（group='子代理'）从抽屉平铺列表隐藏——
      // 子会话以「主会话下的子项树」展示（侧栏派生层），平铺双显会混乱。
      groupOf(conv) == '子代理';

  /// 服务端时间戳（store._now()：'yyyy-MM-dd HH:mm'，字典序 = 时间序）
  /// 或 ISO 字符串 → 可比较毫秒。解析失败返回 0（稳定排序保底）。
  static int timeKey(Map<String, dynamic> conv,
      {String field = 'createdAt'}) {
    final raw = conv[field];
    if (raw is num) return raw.toInt();
    if (raw == null) return 0;
    final s = raw.toString();
    final iso = DateTime.tryParse(s);
    if (iso != null) return iso.millisecondsSinceEpoch;
    // 'yyyy-MM-dd HH:mm'（空格分隔）→ 补 T 成 ISO 可解析格式。
    final t = DateTime.tryParse('$s ');
    if (t != null) return t.millisecondsSinceEpoch;
    return 0;
  }

  /// 侧栏列表排序 comparator：pinned 优先（同为 pinned 按时间倒序），
  /// 非 pinned 保持原序（stable sort 由调用方 List.sort 保证）。
  ///
  /// [pinnedIds] 本地置顶集合；时间为负无穷时（解析失败/缺字段）
  /// 保持稳定。时间字段用 updatedAt（更新近的排前面），缺省回落 createdAt。
  static int compareDrawerConvs(
      Map<String, dynamic> a, Map<String, dynamic> b,
      {Set<String>? pinnedIds}) {
    final pa = pinnedIds?.contains(a['id']?.toString() ?? '') ?? false;
    final pb = pinnedIds?.contains(b['id']?.toString() ?? '') ?? false;
    if (pa != pb) return pa ? -1 : 1;
    if (pa && pb) {
      return _timeOf(b).compareTo(_timeOf(a)); // 时间倒序
    }
    return 0; // 非 pinned 区间稳定（不重排）
  }

  static int _timeOf(Map<String, dynamic> conv) {
    final u = timeKey(conv, field: 'updatedAt');
    return u != 0 ? u : timeKey(conv, field: 'createdAt');
  }

  /// 侧栏筛选档位。
  static const String filterAll = 'all';
  static const String filterFavorite = 'favorite';
  static const String filterArchived = 'archived';
  /// v5 P1-9：tag 筛选档（filter 值 = 'tag:<tag名>' 前缀约定）。
  static const String filterTagPrefix = 'tag:';
  /// v5 P1-9：filter 是否为 tag 档。
  static bool isTagFilter(String filter) => filter.startsWith(filterTagPrefix);
  /// v5 P1-9：tag 档的 tag 名（'tag:工作' → '工作'）。
  static String tagOfFilter(String filter) =>
      filter.substring(filterTagPrefix.length);
  /// v5 P1-9：会话 tags（meta 优先，顶层兼容；非 List 元素非字符串剔除）。
  static List<String> tagsOf(Map<String, dynamic> conv) {
    dynamic raw = conv['tags'];
    final meta = conv['meta'];
    if (meta is Map && meta['tags'] != null) {
      raw = meta['tags'];
    }
    if (raw is! List) return const <String>[];
    return raw
        .map((e) => e.toString().trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  /// 侧栏过滤纯函数：档位 + 文件夹 + 关键词（本地过滤，不打后端）。
  ///
  /// - all：显示未归档会话（group='归档' / archived 隐藏）
  /// - favorite：未归档且收藏
  /// - archived：仅 group='归档' / archived
  /// - folder 非空：按 folder 精确匹配（'' = 全部文件夹）
  /// - query 非空：标题 contains（大小写不敏感）；v5 P1-8：[matchedIds]
  ///   非空（后端内容搜索命中集）时标题∪内容——标题不中但内容命中也放行
  ///   （参照 Operit ChatHistorySelector：先标题匹配，无命中且 query≥2
  ///   字符才 400ms 防抖内容搜索；matchedIds 由调用方异步传入）。
  static List<Map<String, dynamic>> filterDrawerConvs(
      List<Map<String, dynamic>> convs,
      {String filter = filterAll,
      String folder = '',
      String query = '',
      Set<String>? matchedIds}) {
    final q = query.trim().toLowerCase();
    return convs.where((c) {
      final archived = hiddenInDrawer(c);
      if (filter == filterArchived) {
        if (!archived) return false;
      } else {
        if (archived) return false;
        if (filter == filterFavorite && !isFavorite(c)) return false;
      }
      if (folder.isNotEmpty && folderOf(c) != folder) return false;
      // v5 P1-9：tag 档（'tag:<名>' 前缀）——会话 tags 含该 tag 才放行。
      if (isTagFilter(filter) && !tagsOf(c).contains(tagOfFilter(filter))) {
        return false;
      }
      if (q.isNotEmpty) {
        final titleHit =
            (c['title'] ?? '').toString().toLowerCase().contains(q);
        final contentHit = matchedIds != null &&
            matchedIds.contains((c['id'] ?? '').toString());
        if (!titleHit && !contentHit) return false;
      }
      return true;
    }).toList();
  }

  /// 锁定拦截判断：true = 该会话禁止删除/清空（长按菜单/删除入口调用）。
  static bool shouldBlockDeletion(Map<String, dynamic> conv) =>
      isLocked(conv);

  /// 本地文件夹列表（从会话聚合，空 folder 归入「未分类」由 UI 处理）。
  static List<String> knownFolders(List<Map<String, dynamic>> convs) {
    final s = <String>{};
    for (final c in convs) {
      final f = folderOf(c);
      if (f.isNotEmpty) s.add(f);
    }
    return s.toList()..sort();
  }
}

/// 置顶会话本地偏好存储（agn_shell_settings.json 同目录独立文件，
/// 模式对齐 ConvWorkspaceStore：静态缓存 + 尽力持久化，失败静默）。
class PinnedConvs {
  PinnedConvs._();

  static const _fileName = 'agn_shell_pinned_convs.json';
  static Set<String>? _cache;
  static File? _file;

  /// 注入式文档目录获取（测试用）；null = 走 path_provider。
  static String? Function()? docDirProvider;

  static Future<File?> _docFile() async {
    try {
      if (docDirProvider != null) {
        final dir = docDirProvider!();
        return dir == null ? null : File('$dir/$_fileName');
      }
      final dir = await getApplicationDocumentsDirectory();
      return File('${dir.path}/$_fileName');
    } catch (_) {
      return null;
    }
  }

  static Future<Set<String>> load() async {
    if (_cache != null) return _cache!;
    final f = await _docFile();
    _file = f;
    try {
      if (f != null && f.existsSync()) {
        final j = jsonDecode(f.readAsStringSync());
        if (j is List) {
          _cache = {for (final e in j) e.toString()};
          return _cache!;
        }
      }
    } catch (_) {}
    _cache ??= {};
    return _cache!;
  }

  static Future<void> save(Set<String> ids) async {
    _cache = ids;
    try {
      final f = _file ?? await _docFile();
      _file = f;
      f?.writeAsStringSync(jsonEncode(ids.toList()));
    } catch (_) {}
  }
}

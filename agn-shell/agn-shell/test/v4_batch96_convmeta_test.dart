/// v4 审计批（第 96 批）：会话元数据 UI 纯函数测试。
///
/// - 排序 comparator：pinned 优先 + 时间倒序 + 非 pinned 原序（≥4）
/// - 过滤纯函数：关键词 / 收藏 / 文件夹 / 归档（≥5）
/// - 锁定拦截判断
/// - meta 读取容错（meta 子对象优先 / 顶层兼容）
/// - PinnedConvs 本地读写（注入临时目录）
@Timeout(Duration(seconds: 240))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/conv_meta_ui.dart';

Map<String, dynamic> conv(
  String id,
  String title, {
  String group = '最近',
  String? createdAt,
  String? updatedAt,
  String? folder,
  bool favorite = false,
  bool locked = false,
  bool archived = false,
}) =>
    <String, dynamic>{
      'id': id,
      'title': title,
      'group': group,
      'createdAt': createdAt ?? '2026-01-01 00:00',
      'updatedAt': updatedAt ?? createdAt ?? '2026-01-01 00:00',
      if (folder != null) 'folder': folder,
      if (favorite) 'favorite': true,
      if (locked) 'locked': true,
      if (archived) 'archived': true,
    };

void main() {
  group('排序 comparator（pinned 优先 + 时间倒序 + 非 pinned 原序）', () {
    test('T1: pinned 会话排在全部非 pinned 之前', () {
      final a = conv('a', 'A');
      final b = conv('b', 'B', updatedAt: '2026-05-01 10:00');
      final pinned = {'b'};
      expect(ConvMetaUi.compareDrawerConvs(a, b, pinnedIds: pinned), 1);
      expect(ConvMetaUi.compareDrawerConvs(b, a, pinnedIds: pinned), -1);
    });

    test('T2: 两个 pinned 之间按 updatedAt 倒序（新的在前）', () {
      final old = conv('old', '旧', updatedAt: '2026-01-01 00:00');
      final newC = conv('new', '新', updatedAt: '2026-02-01 00:00');
      const pinned = {'old', 'new'};
      expect(
          ConvMetaUi.compareDrawerConvs(old, newC, pinnedIds: pinned), isPositive);
      expect(
          ConvMetaUi.compareDrawerConvs(newC, old, pinnedIds: pinned), isNegative);
    });

    test('T2b: pinned 排序时间缺省回落 createdAt', () {
      final x = conv('x', 'X', createdAt: '2026-03-01 00:00'); // 无 updatedAt
      final y = conv('y', 'Y', updatedAt: '2026-02-01 00:00');
      const pinned = {'x', 'y'};
      // x 的 createdAt（3月）晚于 y 的 updatedAt（2月）→ x 在前
      expect(ConvMetaUi.compareDrawerConvs(x, y, pinnedIds: pinned), isNegative);
    });

    test('T3: 非 pinned 之间保持原序（comparator 恒 0，stable sort 保序）', () {
      final a = conv('a', 'A', updatedAt: '2026-01-01 00:00');
      final b = conv('b', 'B', updatedAt: '2026-06-01 00:00');
      expect(ConvMetaUi.compareDrawerConvs(a, b), 0);
      expect(ConvMetaUi.compareDrawerConvs(b, a), 0);
      // pinnedIds 为 null 时行为一致
      expect(ConvMetaUi.compareDrawerConvs(a, b, pinnedIds: null), 0);
    });

    test('T4: 整列表 sort 后 pinned 提到最前，非 pinned 保持相对顺序', () {
      final list = [
        conv('a', 'A', updatedAt: '2026-01-01 00:00'),
        conv('b', 'B', updatedAt: '2026-02-01 00:00'),
        conv('c', 'C', updatedAt: '2026-03-01 00:00'),
        conv('d', 'D', updatedAt: '2026-04-01 00:00'),
      ];
      const pinned = {'b'};
      list.sort((x, y) =>
          ConvMetaUi.compareDrawerConvs(x, y, pinnedIds: pinned));
      expect(list.map((e) => e['id']).toList(), ['b', 'a', 'c', 'd']);
    });
  });

  group('过滤纯函数（档位 / 文件夹 / 关键词）', () {
    test('F1: all 档显示未归档会话，归档会话隐藏', () {
      final convs = [
        conv('a', 'Alpha'),
        conv('arch', 'Archived', group: '归档'),
        conv('arch2', 'Archived2', archived: true),
      ];
      final out = ConvMetaUi.filterDrawerConvs(convs);
      expect(out.map((e) => e['id']).toList(), ['a']);
    });

    test('F2: favorite 档仅显示未归档且收藏的会话', () {
      final convs = [
        conv('a', 'Alpha', favorite: true),
        conv('b', 'Beta'), // 未收藏
        conv('c', 'Gamma', favorite: true, group: '归档'), // 收藏但归档
        conv('d', 'Delta', favorite: true, archived: true),
      ];
      final out = ConvMetaUi.filterDrawerConvs(convs,
          filter: ConvMetaUi.filterFavorite);
      expect(out.map((e) => e['id']).toList(), ['a']);
    });

    test('F3: archived 档仅显示归档会话（group / meta.archived 两来源）', () {
      final convs = [
        conv('a', 'Alpha'),
        conv('g', 'ByGroup', group: '归档'),
        conv('m', 'ByMeta', archived: true),
      ];
      final out = ConvMetaUi.filterDrawerConvs(convs,
          filter: ConvMetaUi.filterArchived);
      expect(out.map((e) => e['id']).toList(), ['g', 'm']);
    });

    test('F4: 文件夹过滤精确匹配（meta.folder 优先于顶层）', () {
      final convs = [
        conv('a', 'Alpha', folder: '工作'),
        conv('b', 'Beta', folder: '生活'),
        conv('c', 'Gamma'), // 无文件夹
      ];
      final out = ConvMetaUi.filterDrawerConvs(convs, folder: '工作');
      expect(out.map((e) => e['id']).toList(), ['a']);
      // 空字符串 = 不过滤
      expect(ConvMetaUi.filterDrawerConvs(convs).length, 3);
    });

    test('F5: 关键词过滤（大小写不敏感、trim、标题 contains）', () {
      final convs = [
        conv('a', 'Rust 性能优化'),
        conv('b', 'Flutter widgets'),
        conv('c', 'rust analyzer'),
      ];
      expect(
          ConvMetaUi.filterDrawerConvs(convs, query: 'rust')
              .map((e) => e['id'])
              .toList(),
          ['a', 'c']);
      expect(
          ConvMetaUi.filterDrawerConvs(convs, query: '  RUST  ')
              .map((e) => e['id'])
              .toList(),
          ['a', 'c']);
      expect(ConvMetaUi.filterDrawerConvs(convs, query: '不存在'), isEmpty);
      expect(
          ConvMetaUi.filterDrawerConvs(convs, query: '')
              .length, // 空查询 = 不过滤
          3);
    });

    test('F6: 档位 + 文件夹 + 关键词组合（AND 语义）', () {
      final convs = [
        conv('a', 'Rust 工作', favorite: true, folder: '工作'),
        conv('b', 'Rust 生活', favorite: true, folder: '生活'),
        conv('c', 'Go 工作', favorite: true, folder: '工作'),
        conv('d', 'Rust 工作', folder: '工作'), // 未收藏
      ];
      final out = ConvMetaUi.filterDrawerConvs(convs,
          filter: ConvMetaUi.filterFavorite, folder: '工作', query: 'rust');
      expect(out.map((e) => e['id']).toList(), ['a']);
    });

    test('F7: knownFolders 聚合去重排序，空 folder 不入列', () {
      final convs = [
        conv('a', 'A', folder: '工作'),
        conv('b', 'B', folder: '生活'),
        conv('c', 'C', folder: '工作'),
        conv('d', 'D'), // 无文件夹
      ];
      expect(ConvMetaUi.knownFolders(convs), ['工作', '生活']);
    });
  });

  group('锁定拦截判断', () {
    test('L1: locked 会话拦截删除', () {
      expect(
          ConvMetaUi.shouldBlockDeletion(conv('a', 'A', locked: true)), isTrue);
      expect(ConvMetaUi.shouldBlockDeletion(conv('a', 'A')), isFalse);
    });

    test('L2: meta 子对象优先，顶层兼容', () {
      expect(
          ConvMetaUi.shouldBlockDeletion(<String, dynamic>{
            'id': 'x',
            'locked': false,
            'meta': <String, dynamic>{'locked': true},
          }),
          isTrue);
      // 顶层 locked（meta 无该键）也能识别
      expect(
          ConvMetaUi.shouldBlockDeletion(<String, dynamic>{
            'id': 'x',
            'locked': true,
          }),
          isTrue);
    });
  });

  group('meta 读取容错（meta 优先 / 顶层兼容 / 类型容错）', () {
    test('M1: isFavorite / folderOf 的 meta 优先与顶层回落', () {
      final m1 = <String, dynamic>{
        'id': 'x',
        'favorite': false,
        'folder': '顶层',
        'meta': <String, dynamic>{'favorite': true, 'folder': 'meta层'},
      };
      expect(ConvMetaUi.isFavorite(m1), isTrue);
      expect(ConvMetaUi.folderOf(m1), 'meta层');

      final m2 = <String, dynamic>{
        'id': 'x',
        'favorite': true,
        'folder': '顶层',
      };
      expect(ConvMetaUi.isFavorite(m2), isTrue);
      expect(ConvMetaUi.folderOf(m2), '顶层');
    });

    test('M2: 字符串/数字容错（"true"/1 → true，其他 → false）', () {
      expect(ConvMetaUi.asBool('true'), isTrue);
      expect(ConvMetaUi.asBool(1), isTrue);
      expect(ConvMetaUi.asBool('false'), isFalse);
      expect(ConvMetaUi.asBool('乱码'), isFalse);
      expect(ConvMetaUi.asBool(null), isFalse);
    });

    test('M3: hiddenInDrawer 两判定（group=归档 / archived）', () {
      expect(ConvMetaUi.hiddenInDrawer(conv('a', 'A', group: '归档')), isTrue);
      expect(ConvMetaUi.hiddenInDrawer(conv('a', 'A', archived: true)), isTrue);
      expect(ConvMetaUi.hiddenInDrawer(conv('a', 'A')), isFalse);
    });
  });

  group('PinnedConvs 本地读写（注入临时目录）', () {
    test('P1: save → load 往返 + 文件落盘', () async {
      final tmp = await Directory.systemTemp.createTemp('agn96_');
      addTearDown(() => tmp.delete(recursive: true));
      PinnedConvs.docDirProvider = () => tmp.path;
      addTearDown(() => PinnedConvs.docDirProvider = null);
      // 静态缓存隔离：直接重置（测试内私有字段不可达，用新文件名场景）
      final saved = {'p1', 'p2'};
      await PinnedConvs.save(saved);
      // 文件确实落盘
      expect(File('${tmp.path}/agn_shell_pinned_convs.json').existsSync(),
          isTrue);
      // 同一缓存实例：save 已写 _cache → load 返回新集
      final loaded = await PinnedConvs.load();
      expect(loaded, saved);
    });
  });
}
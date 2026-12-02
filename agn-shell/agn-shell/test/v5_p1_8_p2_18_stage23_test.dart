/// v5 批次（P1-8/9/19、P2-6/15/16/17/18）：阶段二/三改动测试。
///
/// - P1-8：filterDrawerConvs matchedIds 标题∪内容搜索语义
/// - P1-9：tag 档（'tag:<名>' 前缀）+ Conversation.tags fromJson meta 优先
/// - P2-6：Conversation.archived fromJson meta 优先 + copyWith
/// - P2-17：ResumeStore no_resume_prompt 持久化 round-trip
/// - P1-19/P2-15/16：静态断言（源码级 grep——Kotlin 与 Widget 层无编译验证兜底）
@Timeout(Duration(seconds: 240))
library;

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/conv_meta_ui.dart';
import 'package:agn_app/services/resume_service.dart';
import 'package:agn_app/models/agn_models.dart';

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
  List<String>? tags,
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
      if (tags != null) 'tags': tags,
    };

void main() {
  group('G1 P1-8：filterDrawerConvs 标题∪内容搜索（matchedIds）', () {
    test('G1a: 标题命中即放行（无 matchedIds）', () {
      final cs = [conv('a', 'Flutter 入门'), conv('b', 'Rust 基础')];
      final r = ConvMetaUi.filterDrawerConvs(cs, query: 'flutter');
      expect(r.map((c) => c['id']).toList(), ['a']);
    });
    test('G1b: 标题不中但内容命中（matchedIds 含其 id）→ 放行', () {
      final cs = [conv('a', '标题一'), conv('b', '标题二')];
      final r = ConvMetaUi.filterDrawerConvs(cs,
          query: 'rust', matchedIds: {'b'});
      expect(r.map((c) => c['id']).toList(), ['b']);
    });
    test('G1c: 标题与内容都不中 → 过滤（matchedIds 也不含）', () {
      final cs = [conv('a', '标题一'), conv('b', '标题二')];
      final r = ConvMetaUi.filterDrawerConvs(cs,
          query: 'dart', matchedIds: {'x'});
      expect(r, isEmpty);
    });
    test('G1d: matchedIds null → 仅标题匹配（后端不可达回退）', () {
      final cs = [conv('a', '标题一'), conv('b', 'Rust 笔记')];
      final r = ConvMetaUi.filterDrawerConvs(cs, query: 'rust');
      expect(r.map((c) => c['id']).toList(), ['b']);
    });
  });

  group('G2 P1-9：tag 档过滤', () {
    test('G2a: tag 档放行含该 tag 的会话', () {
      final cs = [
        conv('a', '工作', tags: ['工作', '灵感']),
        conv('b', '杂记', tags: ['待办']),
        conv('c', '无标签'),
      ];
      final r = ConvMetaUi.filterDrawerConvs(cs, filter: 'tag:工作');
      expect(r.map((c) => c['id']).toList(), ['a']);
    });
    test('G2b: tag 档与其他 tag 不串', () {
      final cs = [
        conv('a', '工作', tags: ['工作']),
        conv('b', '杂记', tags: ['待办', '工作2']),
      ];
      final r = ConvMetaUi.filterDrawerConvs(cs, filter: 'tag:待办');
      expect(r.map((c) => c['id']).toList(), ['b']);
    });
    test('G2c: tagsOf 读取（trim + 空串剔除；数字 toString 归一保留）', () {
      expect(
          ConvMetaUi.tagsOf(<String, dynamic>{
            'id': 'a',
            'tags': <dynamic>[' a ', '', 3],
          }),
          ['a', '3']);
      expect(ConvMetaUi.tagsOf(conv('b', 'y')), isEmpty);
    });
    test('G2d: isTagFilter / tagOfFilter 前缀判定', () {
      expect(ConvMetaUi.isTagFilter('tag:工作'), isTrue);
      expect(ConvMetaUi.isTagFilter('all'), isFalse);
      expect(ConvMetaUi.tagOfFilter('tag:工作'), '工作');
    });
  });

  group('G3 P1-9：Conversation.tags fromJson（meta 优先）', () {
    test('G3a: meta.tags 优先', () {
      final c = Conversation.fromJson({
        'id': 'a',
        'tags': ['x'],
        'meta': {'tags': ['y', 'z']},
      });
      expect(c.tags, ['y', 'z']);
    });
    test('G3b: 无 meta → 顶层兼容；非 List → 空数组', () {
      expect(Conversation.fromJson({'id': 'a', 'tags': ['x']}).tags, ['x']);
      expect(Conversation.fromJson({'id': 'a', 'tags': 'x'}).tags, isEmpty);
    });
    test('G3c: copyWith tags 透传 / 原值保留', () {
      final c = Conversation.fromJson({'id': 'a', 'tags': ['x']});
      expect(c.copyWith(tags: ['y']).tags, ['y']);
      expect(c.copyWith().tags, ['x']);
    });
  });

  group('G4 P2-6：Conversation.archived fromJson + copyWith', () {
    test('G4a: meta.archived 优先、bool 与字符串归一', () {
      final c = Conversation.fromJson({
        'id': 'a',
        'archived': false,
        'meta': {'archived': true},
      });
      expect(c.archived, isTrue);
      final c2 = Conversation.fromJson({
        'id': 'a',
        'archived': 'true',
      });
      expect(c2.archived, isTrue);
    });
    test('G4b: 缺省 false + copyWith 透传', () {
      final c = Conversation.fromJson({'id': 'a'});
      expect(c.archived, isFalse);
      expect(c.copyWith(archived: true).archived, isTrue);
      expect(c.copyWith(archived: true).copyWith().archived, isTrue);
    });
    test('G4c: hiddenInDrawer 双读（group=归档 或 archived）', () {
      expect(ConvMetaUi.hiddenInDrawer(conv('a', 'x', group: '归档')), isTrue);
      expect(ConvMetaUi.hiddenInDrawer(conv('b', 'x', archived: true)), isTrue);
      expect(ConvMetaUi.hiddenInDrawer(conv('c', 'x')), isFalse);
    });
  });

  group('G5 P2-17：ResumeStore no_resume_prompt 持久化', () {
    test('G5a: 缺省 false（每次都问）', () async {
      final tmp = await Directory.systemTemp.createTemp('agn_v5_17a_');
      addTearDown(() => tmp.delete(recursive: true));
      ResumeStore.debugResetCache();
      ResumeStore.docDirProvider = () => tmp.path;
      addTearDown(() {
        ResumeStore.docDirProvider = null;
        ResumeStore.debugResetCache();
      });
      expect(await ResumeStore.loadNoResumePrompt(), isFalse);
    });
    test('G5b: save(true) → 跨读盘 round-trip（与 last_conv_id 共存）', () async {
      final tmp = await Directory.systemTemp.createTemp('agn_v5_17b_');
      addTearDown(() => tmp.delete(recursive: true));
      ResumeStore.debugResetCache();
      ResumeStore.docDirProvider = () => tmp.path;
      addTearDown(() {
        ResumeStore.docDirProvider = null;
        ResumeStore.debugResetCache();
      });
      await ResumeStore.saveLastConvId('conv-1');
      await ResumeStore.saveNoResumePrompt(true);
      ResumeStore.debugResetCache();
      expect(await ResumeStore.loadNoResumePrompt(), isTrue);
      expect(await ResumeStore.loadLastConvId(), 'conv-1'); // 不覆盖既有字段
    });
  });

  group('G6 静态断言：P1-19 / P2-15 / P2-16（源码级——Widget 层无编译验证兜底）', () {
    final src = () => File('lib/screens/main_screen.dart').readAsStringSync();
    test('G6a: P1-19 _pickNewChatMode 已定义且 _newChat 调用', () {
      final s = src();
      expect(s.contains('Future<String?> _pickNewChatMode()'), isTrue);
      expect(s.contains('await _pickNewChatMode()'), isTrue);
      // 创建后 PATCH mode（服务端 createConversation 不收 mode）
      expect(
          s.contains("updateConversationMeta(\n              conv.id, {'mode': mode})"),
          isTrue);
    });
    test('G6b: P2-15 chat 气泡圆角档位化（不再写死 14）', () {
      final s = src();
      expect(s.contains('_chatBubbleRadius'), isTrue);
      expect(s.contains('_chatUserNearRadius'), isTrue);
      // _buildChatModeBubble 内不再有写死 14 的圆角
      final bubble = s.substring(
          s.indexOf('Widget _buildChatModeBubble'),
          s.indexOf('Widget _buildChatModeBubble') + 2500);
      expect(bubble.contains('Radius.circular(isUser ? 14 : 4)'), isFalse);
    });
    test('G6c: P2-16 dual 提示条新文案如实（不再谎报「气泡样式切换」）', () {
      final s = File('lib/services/chat_mode_ui.dart').readAsStringSync();
      expect(s.contains('消息按标准样式渲染'), isTrue);
      expect(s.contains("气泡样式在「设置 → 主题和外观」里切换'"), isFalse);
    });
    test('G6d: P1-24 心跳无条件 ping + pong case', () {
      final s = src();
      expect(s.contains("jsonEncode({'type': 'ping'})"), isTrue);
      expect(s.contains('case \'pong\':'), isTrue);
      expect(s.contains('_lastPongAt'), isTrue);
    });
    test('G6e: P1-23 启动对 last_conv_id 会话 detectInterrupt', () {
      final s = src();
      expect(s.contains('resumeTarget'), isTrue);
      expect(s.contains('getConversation(lastId)'), isTrue);
    });
  });
}

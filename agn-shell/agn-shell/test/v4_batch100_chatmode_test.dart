// v4 需求清单六章（第一百批）：会话模式（chat / code / dual）数据层与
// 模式基础设施 —— 纯 test() 回归（无 UI / 无网络，避开 fake-async 挂起坑）。
//
// 覆盖：
//   M1) Conversation.fromJson 解析三态（meta.mode 优先 / 顶层兼容）；
//   M2) 缺省与非法值回退 code（meta 优先于顶层；非白名单字符串/数字忽略）；
//   M3) copyWith mode 可选参往返（不传保留原值，其他字段零破坏）；
//   M4) normalizeConvMode 归一（大小写/空白容错，非白名单如实 null）；
//   M5) isConvModeLocked 模式锁定判定（messages 非空 → 锁定）；
//   M6) _convFromRemote 等价读法：服务端 camelCase JSON 经 fromJson 归一；
//   B1) 后端 conversation_meta.dart 源码级断言：mode 白名单三态 + 默认 code
//       + applyConversationMeta 落 meta 并镜像顶层 + readConversationMeta
//       给出 mode 键；
//   B2) 前端 kConvModes 与后端 kConversationModes 字面集合一致（防漂移）。
@Timeout(Duration(seconds: 240))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/models/agn_models.dart';

void main() {
  group('M1/M2 Conversation.fromJson 解析 mode 三态与回退', () {
    test('M1a: meta.mode=chat 解析为 chat', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c1',
        'title': '聊天',
        'meta': <String, dynamic>{'mode': 'chat'},
      });
      expect(c.mode, 'chat');
    });

    test('M1b: meta.mode=code 解析为 code', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c2',
        'title': '编码',
        'meta': <String, dynamic>{'mode': 'code'},
      });
      expect(c.mode, 'code');
    });

    test('M1c: meta.mode=dual 解析为 dual', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c3',
        'title': '双模',
        'meta': <String, dynamic>{'mode': 'dual'},
      });
      expect(c.mode, 'dual');
    });

    test('M2a: 完全没有 mode（历史会话）回退 code', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c4',
        'title': '老会话',
      });
      expect(c.mode, kDefaultConvMode);
      expect(c.mode, 'code');
    });

    test('M2b: meta 为空 map 时回退 code', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c5',
        'title': 'x',
        'meta': <String, dynamic>{},
      });
      expect(c.mode, 'code');
    });

    test('M2c: 顶层 mode 兼容（无 meta 时读顶层）', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c6',
        'title': 'x',
        'mode': 'chat',
      });
      expect(c.mode, 'chat');
    });

    test('M2d: meta.mode 优先于顶层 mode', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c7',
        'title': 'x',
        'mode': 'chat',
        'meta': <String, dynamic>{'mode': 'dual'},
      });
      expect(c.mode, 'dual');
    });

    test('M2e: 非法值（非白名单字符串 / 数字 / null）回退 code', () {
      for (final bad in <dynamic>['nonsense', '', 42, true, null]) {
        final c = Conversation.fromJson(<String, dynamic>{
          'id': 'c8',
          'title': 'x',
          'meta': <String, dynamic>{'mode': bad},
        });
        expect(c.mode, 'code', reason: '非法值 $bad 应回退 code');
      }
    });

    test('M2f: 大小写/空白容错（" CHAT " → chat）', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c9',
        'title': 'x',
        'meta': <String, dynamic>{'mode': '  CHAT  '},
      });
      expect(c.mode, 'chat');
    });

    test('M2g: meta 内含其他既有键时不干扰 mode 解析', () {
      // 说明：fromJson 只解析 mode；folder/favorite/locked 的归一读法在
      // AgnApi._convFromRemote（第 96 批），本地 fromJson 保持轻量不越界。
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c10',
        'title': 'x',
        'meta': <String, dynamic>{
          'mode': 'chat',
          'folder': '工作',
          'favorite': true,
        },
        'messages': <dynamic>[],
      });
      expect(c.mode, 'chat');
      expect(c.messages, isEmpty);
      expect(isConvModeLocked(c.messages), isFalse);
    });
  });

  group('M3 copyWith mode 往返', () {
    test('M3a: 传 mode 覆盖、其余字段保持', () {
      final base = Conversation(
          id: 'c1', title: 'T', folder: 'F', favorite: true, locked: true);
      final out = base.copyWith(mode: 'chat');
      expect(out.mode, 'chat');
      expect(out.id, 'c1');
      expect(out.title, 'T');
      expect(out.folder, 'F');
      expect(out.favorite, isTrue);
      expect(out.locked, isTrue);
    });

    test('M3b: 不传 mode 保留原值（既有调用点零破坏）', () {
      final base = Conversation(id: 'c1', title: 'T', mode: 'dual');
      expect(base.copyWith().mode, 'dual');
      expect(base.copyWith(favorite: true).mode, 'dual');
      expect(base.copyWith(group: '归档').mode, 'dual');
    });

    test('M3c: 三态往返 code → chat → dual → code', () {
      var c = Conversation(id: 'c1', title: 'T');
      expect(c.mode, 'code');
      c = c.copyWith(mode: 'chat');
      expect(c.mode, 'chat');
      c = c.copyWith(mode: 'dual');
      expect(c.mode, 'dual');
      c = c.copyWith(mode: 'code');
      expect(c.mode, 'code');
    });

    test('M3d: messages 随 copyWith 保留（锁定判定不因拷贝丢失）', () {
      final base = Conversation(
          id: 'c1',
          title: 'T',
          messages: [
            ChatMessage.fromJson(
                const {'id': 'm1', 'role': 'user', 'content': 'hi'})
          ]);
      final out = base.copyWith(mode: 'chat');
      expect(out.messages.length, 1);
      expect(isConvModeLocked(out.messages), isTrue);
    });
  });

  group('M4 normalizeConvMode 归一', () {
    test('M4a: 白名单三态命中', () {
      expect(normalizeConvMode('chat'), 'chat');
      expect(normalizeConvMode('code'), 'code');
      expect(normalizeConvMode('dual'), 'dual');
    });

    test('M4b: 大小写 + 空白容错', () {
      expect(normalizeConvMode(' CHAT '), 'chat');
      expect(normalizeConvMode('Dual'), 'dual');
    });

    test('M4c: 非白名单 / null 如实 null（不抛异常）', () {
      expect(normalizeConvMode('chatmode'), isNull);
      expect(normalizeConvMode(''), isNull);
      expect(normalizeConvMode(null), isNull);
      expect(normalizeConvMode(1), isNull);
    });

    test('M4d: kConvModes 恰三态且默认值在白名单内', () {
      expect(kConvModes.length, 3);
      expect(kConvModes.toSet().length, 3);
      expect(kConvModes.contains(kDefaultConvMode), isTrue);
      expect(kDefaultConvMode, 'code');
    });
  });

  group('M5 模式锁定判定（六章：发起会话后不可更改）', () {
    test('M5a: 空会话（无消息）不锁定 → 可选模式', () {
      expect(isConvModeLocked(const []), isFalse);
    });

    test('M5b: 有消息即锁定', () {
      expect(isConvModeLocked(const ['m1']), isTrue);
      expect(isConvModeLocked(const ['m1', 'm2']), isTrue);
      // 真实消息对象形态
      final msgs = [
        ChatMessage.fromJson(
            const {'id': 'm1', 'role': 'user', 'content': 'hi'})
      ];
      expect(isConvModeLocked(msgs), isTrue);
    });

    test('M5c: 从 JSON 构造的有消息会话自动锁定', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'c1',
        'title': 'x',
        'meta': <String, dynamic>{'mode': 'chat'},
        'messages': <dynamic>[
          <String, dynamic>{'id': 'm1', 'role': 'user', 'content': 'hello'}
        ],
      });
      expect(isConvModeLocked(c.messages), isTrue);
      // 模式值本身仍是已锁定的那一个（读得到、改不了）
      expect(c.mode, 'chat');
    });
  });

  group('M6 服务端 camelCase JSON → 模型归一（_convFromRemote 同构读法）', () {
    test('M6a: 服务端列表接口形态（顶层 mode 镜像）', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'conv-1',
        'title': 'T',
        'createdAt': '2026-11-29 10:00',
        'updatedAt': '2026-11-29 10:00',
        'group': '最近',
        'mode': 'chat',
        'meta': <String, dynamic>{'mode': 'chat', 'favorite': false},
      });
      expect(c.mode, 'chat');
      expect(c.createdAt, '2026-11-29 10:00');
    });

    test('M6b: PATCH 返回的会话（只有 meta.mode，无顶层）', () {
      final c = Conversation.fromJson(const <String, dynamic>{
        'id': 'conv-2',
        'title': 'T',
        'meta': <String, dynamic>{'mode': 'dual'},
      });
      expect(c.mode, 'dual');
    });
  });

  group('B1 后端 conversation_meta.dart 源码级断言', () {
    late String src;

    setUpAll(() {
      src = _backendSource('conversation_meta.dart');
    });

    test('B1a: mode 白名单三态声明存在', () {
      expect(src.contains("kConversationModes"), isTrue);
      expect(src.contains("'chat'"), isTrue);
      expect(src.contains("'code'"), isTrue);
      expect(src.contains("'dual'"), isTrue);
    });

    test('B1b: 默认模式为 code', () {
      expect(src.contains("kDefaultConversationMode = 'code'"), isTrue,
          reason: '后端默认模式必须与前端 kDefaultConvMode 一致（code）');
    });

    test('B1c: applyConversationMeta 处理 mode 且写 meta + 镜像顶层', () {
      final start = src.indexOf('applyConversationMeta(');
      expect(start, greaterThan(0));
      final body = src.substring(start);
      final modeIdx = body.indexOf("patch.containsKey('mode')");
      expect(modeIdx, greaterThan(0), reason: 'applyConversationMeta 未处理 mode');
      final slice = body.substring(modeIdx, (modeIdx + 400).clamp(0, body.length));
      expect(slice.contains("meta['mode'] = m"), isTrue,
          reason: 'mode 未写入 meta 子对象');
      expect(slice.contains("result['mode'] = m"), isTrue,
          reason: 'mode 未镜像到顶层（列表接口读不到）');
    });

    test('B1d: readConversationMeta 返回 mode 键且回退默认值', () {
      final start = src.indexOf('readConversationMeta(');
      expect(start, greaterThan(0));
      final body = src.substring(start, (start + 1200).clamp(0, src.length));
      expect(body.contains("'mode':"), isTrue,
          reason: 'readConversationMeta 缺 mode 键');
      expect(body.contains('kDefaultConversationMode'), isTrue,
          reason: 'readConversationMeta 缺默认值回退');
    });

    test('B1e: normalizeConversationMode 纯函数存在且不抛异常（无 throw）', () {
      final start = src.indexOf('normalizeConversationMode(');
      expect(start, greaterThan(0));
      final body = src.substring(start, (start + 300).clamp(0, src.length));
      expect(body.contains('throw'), isFalse,
          reason: 'mode 归一函数不得抛异常');
    });
  });

  group('B2 前后端模式枚举一致性（防漂移）', () {
    test('B2a: 前端 kConvModes 与后端 kConversationModes 字面集合一致', () {
      final src = _backendSource('conversation_meta.dart');
      // 后端声明：const List<String> kConversationModes = <String>['chat','code','dual'];
      final m = RegExp(r"kConversationModes\s*=\s*<String>\[(.*?)\]")
          .firstMatch(src);
      expect(m, isNotNull, reason: '后端 kConversationModes 声明形态变更');
      final backend = RegExp(r"'([a-z]+)'")
          .allMatches(m!.group(1)!)
          .map((e) => e.group(1)!)
          .toList();
      expect(backend, kConvModes,
          reason: '前后端模式枚举已漂移：后端 $backend vs 前端 $kConvModes');
    });
  });
}

/// 读后端源文件（worktree 根到 agn-server/agn-server/lib/ 的相对路径）。
String _backendSource(String name) {
  final dir = Directory.current.path;
  for (final candidate in [
    '$dir/../../agn-server/agn-server/lib/$name',
    '$dir/../../../agn-server/agn-server/lib/$name',
    '$dir/agn-server/agn-server/lib/$name',
  ]) {
    final f = File(candidate);
    if (f.existsSync()) return f.readAsStringSync();
  }
  fail('找不到后端源文件 $name（cwd=$dir）——需在 agn-shell/agn-shell 下执行');
}

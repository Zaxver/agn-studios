// v1.4.34 · v4 需求清单六章（第一百批）：会话模式（chat / code / dual）
// 后端数据层回归（自包含，本地真实 store + shelf Router 直调，不依赖外网）。
//
// 验证：
//  T1) 白名单三态常量与默认值（code，与既有形态一致）；
//  T2) normalizeConversationMode 归一：大小写/空白容错、非白名单/null 如实
//      null、永不抛异常；
//  T3) applyConversationMeta 处理 mode：meta 子 map 写入 + 顶层镜像、不改原
//      conv（纯函数）、非法值忽略不落库、既有键（favorite/folder）零影响；
//  T4) readConversationMeta：mode 键读取（meta 优先 / 顶层兼容 / 缺失与非法
//      回退 code）；
//  R1) REST 集成（Router 直调）：PATCH /api/conversations/<id>/meta {mode}
//      三态往返 + 404 + 非法值被忽略（200 但值不变）；列表接口可读顶层镜像；
//  R2) 持久化 round-trip：store flush 后重载，meta.mode 保留。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/conversation_meta.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v4-batch100-');
    store = Store(tmp.path)..seed();
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  // ---------- T1：白名单常量 ----------
  group('T1: 模式白名单与默认值', () {
    test('T1a: kConversationModes 恰三态 chat/code/dual', () {
      expect(kConversationModes, <String>['chat', 'code', 'dual']);
      expect(kConversationModes.toSet().length, 3);
    });

    test('T1b: 默认模式为 code（本批之前所有会话的既有形态）', () {
      expect(kDefaultConversationMode, 'code');
      expect(kConversationModes.contains(kDefaultConversationMode), isTrue);
    });
  });

  // ---------- T2：归一纯函数 ----------
  group('T2: normalizeConversationMode', () {
    test('T2a: 三态命中返回规范化值', () {
      expect(normalizeConversationMode('chat'), 'chat');
      expect(normalizeConversationMode('code'), 'code');
      expect(normalizeConversationMode('dual'), 'dual');
    });

    test('T2b: 大小写与空白容错', () {
      expect(normalizeConversationMode(' CHAT '), 'chat');
      expect(normalizeConversationMode('Dual'), 'dual');
      expect(normalizeConversationMode('\tcode\n'), 'code');
    });

    test('T2c: 非白名单 / null 如实返回 null，不抛异常', () {
      expect(normalizeConversationMode('chatmode'), isNull);
      expect(normalizeConversationMode(''), isNull);
      expect(normalizeConversationMode(null), isNull);
      expect(normalizeConversationMode(42), isNull);
      expect(normalizeConversationMode(<String, dynamic>{}), isNull);
    });
  });

  // ---------- T3：applyConversationMeta ----------
  group('T3: applyConversationMeta 处理 mode', () {
    test('T3a: meta 写入 + 顶层镜像', () {
      final conv = <String, dynamic>{'id': 'c1'};
      final out = applyConversationMeta(conv, <String, dynamic>{'mode': 'chat'});
      expect((out['meta'] as Map)['mode'], 'chat');
      expect(out['mode'], 'chat', reason: '顶层镜像供列表接口直读');
    });

    test('T3b: 不 mutate 原 conv（纯函数）', () {
      final conv = <String, dynamic>{'id': 'c1'};
      applyConversationMeta(conv, <String, dynamic>{'mode': 'dual'});
      expect(conv.containsKey('mode'), isFalse);
      expect(conv.containsKey('meta'), isFalse);
    });

    test('T3c: 与既有 meta 键共存（favorite/folder 不丢）', () {
      final conv = <String, dynamic>{
        'id': 'c1',
        'meta': <String, dynamic>{'favorite': true, 'folder': '工作'},
      };
      final out =
          applyConversationMeta(conv, <String, dynamic>{'mode': 'dual'});
      final meta = out['meta'] as Map;
      expect(meta['mode'], 'dual');
      expect(meta['favorite'], isTrue);
      expect(meta['folder'], '工作');
    });

    test('T3d: 非法值被忽略（不落库、不覆盖既有值）', () {
      final conv = <String, dynamic>{
        'id': 'c1',
        'meta': <String, dynamic>{'mode': 'chat'},
        'mode': 'chat',
      };
      for (final bad in <dynamic>['nonsense', '', 42, true]) {
        final out =
            applyConversationMeta(conv, <String, dynamic>{'mode': bad});
        expect((out['meta'] as Map)['mode'], 'chat',
            reason: '非法值 $bad 不得覆盖既有 mode');
      }
    });

    test('T3e: 大小写 patch 归一后落小写', () {
      final out = applyConversationMeta(
          <String, dynamic>{'id': 'c1'}, <String, dynamic>{'mode': 'CHAT'});
      expect((out['meta'] as Map)['mode'], 'chat');
      expect(out['mode'], 'chat');
    });

    test('T3f: patch 不含 mode 时不凭空造 meta.mode 键', () {
      final out = applyConversationMeta(
          <String, dynamic>{'id': 'c1'}, <String, dynamic>{'favorite': true});
      expect((out['meta'] as Map).containsKey('mode'), isFalse);
      expect(out.containsKey('mode'), isFalse);
    });
  });

  // ---------- T4：readConversationMeta ----------
  group('T4: readConversationMeta mode 读取', () {
    test('T4a: meta.mode 优先', () {
      final conv = <String, dynamic>{
        'id': 'c1',
        'mode': 'chat',
        'meta': <String, dynamic>{'mode': 'dual'},
      };
      expect(readConversationMeta(conv)['mode'], 'dual');
    });

    test('T4b: 无 meta 时读顶层兼容值', () {
      expect(readConversationMeta(<String, dynamic>{'mode': 'chat'})['mode'],
          'chat');
    });

    test('T4c: 缺失 / 非法值回退 code', () {
      expect(readConversationMeta(<String, dynamic>{'id': 'c1'})['mode'],
          'code');
      expect(
          readConversationMeta(<String, dynamic>{
            'meta': <String, dynamic>{'mode': 'garbage'}
          })['mode'],
          'code');
      expect(
          readConversationMeta(<String, dynamic>{'meta': <String, dynamic>{}})['mode'],
          'code');
    });
  });

  // ---------- R1/R2：REST 集成 ----------
  group('R: 模式 REST 端点（Router 直调）', () {
    late shelf_router.Router router;

    setUp(() {
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });

    Future<shelf.Response> callResp(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'},
      );
      return router(req);
    }

    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final res = await callResp(method, path, body);
      return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    }

    test('R1: PATCH meta.mode 三态往返', () async {
      store.createConversation('mode-demo');
      final id = (store.conversations.first['id'] ?? '').toString();
      for (final m in <String>['chat', 'dual', 'code']) {
        final out = await call('PATCH', '/api/conversations/$id/meta',
            <String, dynamic>{'mode': m});
        expect(out['mode'], m, reason: '顶层镜像未更新');
        expect((out['meta'] as Map)['mode'], m);
        expect(readConversationMeta(store.conversations.first)['mode'], m);
      }
    });

    test('R1b: 404 —— 会话不存在', () async {
      final res = await callResp('PATCH', '/api/conversations/no-such/meta',
          <String, dynamic>{'mode': 'chat'});
      expect(res.statusCode, 404);
    });

    test('R1c: 非法 mode 被忽略（200，值不变，不落库）', () async {
      store.createConversation('mode-bad');
      final id = (store.conversations.first['id'] ?? '').toString();
      await call('PATCH', '/api/conversations/$id/meta',
          <String, dynamic>{'mode': 'chat'});
      final out = await call('PATCH', '/api/conversations/$id/meta',
          <String, dynamic>{'mode': 'nonsense'});
      expect(out['mode'], 'chat', reason: '非法值不得覆盖既有 mode');
      expect(readConversationMeta(store.conversations.first)['mode'], 'chat');
    });

    test('R1d: mode 与既有元数据同 patch 共存（favorite + mode）', () async {
      store.createConversation('mode-mix');
      final id = (store.conversations.first['id'] ?? '').toString();
      final out = await call(
          'PATCH',
          '/api/conversations/$id/meta',
          <String, dynamic>{'favorite': true, 'mode': 'dual'});
      expect(out['favorite'], isTrue);
      expect(out['mode'], 'dual');
      final meta = readConversationMeta(store.conversations.first);
      expect(meta['favorite'], isTrue);
      expect(meta['mode'], 'dual');
    });
    test('R1e（v5 P0-14）: 会话已有消息时拒改 mode（服务端锁定权威）',
        () async {
      store.createConversation('mode-lock');
      final id = (store.conversations.first['id'] ?? '').toString();
      // 先在空会话上设置合法模式（允许——R1 三态往返同款场景）
      await call('PATCH', '/api/conversations/$id/meta',
          <String, dynamic>{'mode': 'chat'});
      // 会话加入一条消息 → 模式应锁定
      store.conversations.first['messages'] = <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'hello'},
      ];
      final res = await callResp('PATCH', '/api/conversations/$id/meta',
          <String, dynamic>{'mode': 'dual'});
      expect(res.statusCode, 400, reason: '已有消息的会话必须拒改 mode');
      final body = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(body['error'], 'mode_locked');
      expect((store.conversations.first['meta'] as Map)['mode'], 'chat',
          reason: '拒改后原 mode 不得变化');
    });

    test('R2: 持久化 round-trip —— flush 后重载 mode 保留', () async {
      store.createConversation('mode-persist');
      final id = (store.conversations.first['id'] ?? '').toString();
      await call('PATCH', '/api/conversations/$id/meta',
          <String, dynamic>{'mode': 'dual'});
      store.markDirty();
      store.flush();
      final reloaded = Store(tmp.path)..seed();
      final conv = reloaded.convById(id);
      expect(conv, isNotNull);
      expect((conv!['meta'] as Map)['mode'], 'dual');
      expect(readConversationMeta(conv)['mode'], 'dual');
    });
  });
}

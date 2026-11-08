// v1.4.23 Agent C 回归：ID 生成改 UUID（消除毫秒碰撞） + config 深合并
// + rootfs/Termux 能力边界如实标注。
//
// 说明：chat.dart 依赖 llm.dart（Agent A 并行施工中，可能是半成品），按契约
// §4.2 本测试不 import chat.dart；其 Termux 标注接线改用源码读取核验。
// 只跑本文件：dart test test/v1423_ids_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api.dart';
import 'package:agn_server/ids.dart';
import 'package:agn_server/installer.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

/// 从包根读取 lib/<name> 源码（dart test 的 CWD 为包根；向上兜底）。
String readLib(String name) {
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    final f = File('${dir.path}/lib/$name');
    if (f.existsSync()) return f.readAsStringSync();
    dir = dir.parent;
  }
  throw StateError('找不到 lib/$name，CWD=${Directory.current.path}');
}

void main() {
  // ---- 1. ID 唯一性：同一微秒连续调用不碰撞 ----
  test('Ids.next 同一微秒连调不碰撞 + 前缀+32位hex', () {
    final ids = List<String>.generate(3000, (_) => Ids.next('m'));
    expect(ids.toSet().length, 3000, reason: '同微秒批量调用必须全部唯一');
    expect(ids.every((id) => id.startsWith('m')), isTrue);
    expect(ids.every((id) => RegExp(r'^m[0-9a-f]{32}$').hasMatch(id)), isTrue);
  });

  // ---- 2. timeOrdered：同微秒不碰撞 + 时间有序单调 ----
  test('Ids.timeOrdered 同一微秒不碰撞且时间有序单调不减', () {
    final ids = List<String>.generate(3000, (_) => Ids.timeOrdered('m'));
    expect(ids.toSet().length, 3000);
    expect(ids.every((id) => id.startsWith('m')), isTrue);

    // t(36进制时间戳)、seq(36进制进程内序号) 组成 (时间, 序号) 键
    List<int> orderKey(String id) {
      final parts = id.substring(1).split('_'); // 去掉 'm'：t_seq_rand
      return [int.parse(parts[0], radix: 36), int.parse(parts[1], radix: 36)];
    }

    for (var i = 1; i < ids.length; i++) {
      final a = orderKey(ids[i - 1]);
      final b = orderKey(ids[i]);
      final cmp = a[0] != b[0] ? a[0].compareTo(b[0]) : a[1].compareTo(b[1]);
      expect(cmp, lessThanOrEqualTo(0),
          reason: '第 $i 个 timeOrdered 的(时间,序号)不应倒退');
    }
  });

  // ---- 3. 前缀保留（契约 §2 全部前缀）----
  test('Ids.next / timeOrdered 保留契约全部前缀', () {
    const prefixes = <String>[
      'conv-', 'm', 'k', 'prov-', 'p', 'inj',
      'mem-', 'sum-', 'br', 'call_', 'tu_', 'msg_',
    ];
    for (final p in prefixes) {
      final n = Ids.next(p);
      final t = Ids.timeOrdered(p);
      expect(n.startsWith(p), isTrue, reason: 'next 丢失前缀 $p');
      expect(t.startsWith(p), isTrue, reason: 'timeOrdered 丢失前缀 $p');
      expect(n.length, greaterThan(p.length + 8));
      expect(t.length, greaterThan(p.length + 8));
      // 不再是旧的「前缀 + 纯十进制毫秒」格式
      final oldFmt = RegExp('^${RegExp.escape(p)}' r'\d+$');
      expect(oldFmt.hasMatch(n), isFalse, reason: '$p 仍是旧的毫秒数字格式');
    }
  });

  // ---- 4. uuid() 为 RFC4122 v4 且唯一 ----
  test('Ids.uuid() 为 RFC4122 v4 且唯一', () {
    final re = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
    final ids = List<String>.generate(1000, (_) => Ids.uuid());
    expect(ids.toSet().length, 1000);
    expect(ids.every((id) => re.hasMatch(id)), isTrue);
  });

  // ---- 5. store.dart 会话/消息 ID 接线（真实方法，非直接调 Ids）----
  test('store.dart 会话/消息 ID 接线：唯一 + 前缀保留 + 非毫秒格式', () {
    final dir = Directory.systemTemp.createTempSync('agn-v1423-store-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = Store(dir.path);

    final convIds = <String>{};
    for (var i = 0; i < 60; i++) {
      convIds.add(store.createConversation('c$i')['id'] as String);
    }
    expect(convIds.length, 60, reason: '同微秒批量建会话不碰撞');
    expect(convIds.every((id) => id.startsWith('conv-')), isTrue);
    expect(convIds.every((id) => !RegExp(r'^conv-\d+$').hasMatch(id)), isTrue);

    final convId = convIds.first;
    for (var i = 0; i < 60; i++) {
      store.appendUserTurn(convId, 'u$i');
    }
    final msgs = store.convById(convId)!['messages'] as List;
    final msgIds = <String>{};
    for (final m in msgs) {
      msgIds.add((m as Map)['id'] as String);
    }
    expect(msgIds.length, 60, reason: '同微秒批量落用户消息不碰撞');
    expect(msgIds.every((id) => id.startsWith('m')), isTrue);
    expect(msgIds.every((id) => !RegExp(r'^m\d+$').hasMatch(id)), isTrue);

    final aIds = <String>{};
    for (var i = 0; i < 30; i++) {
      final id = store.appendAssistantTurn(convId, 'a$i');
      expect(id, isNotNull);
      aIds.add(id!);
    }
    expect(aIds.length, 30);

    final before = (store.convById(convId)!['messages'] as List).length;
    store.appendExchange(convId, 'ex-u', 'ex-a');
    final after = store.convById(convId)!['messages'] as List;
    expect(after.length, before + 2);
    final exIds = <String>{
      (after[before] as Map)['id'] as String,
      (after[before + 1] as Map)['id'] as String,
    };
    expect(exIds.length, 2, reason: 'appendExchange 两条消息 id 不碰撞');
    expect(exIds.every((id) => id.startsWith('m')), isTrue);

    store.flush(); // 取消 markDirty 挂起的定时器
  });

  // ---- 6. PATCH /config 深层合并（三层、不丢已有键、落盘）----
  test('PATCH /config 深层合并 search/agent 子键且不丢已有键 + 落盘', () async {
    final dir = Directory.systemTemp.createTempSync('agn-v1423-merge-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = Store(dir.path);
    // 模拟 Agent A / 前端已把 search、agent 子键写入 config
    store.config = <String, dynamic>{
      'agent': <String, dynamic>{
        'selected_model': 'gpt-x',
        'temperature': 0.7,
        'auto_compress': <String, dynamic>{'enabled': true, 'threshold_pct': 80},
      },
      'search': <String, dynamic>{'provider': 'ddg', 'fail_visible': true},
    };

    final r = await Api(store).router(shelf.Request(
      'PATCH',
      Uri.parse('http://localhost/config'),
      body: jsonEncode({
        'agent': {
          'tool_rounds': 8,
          'tool_output_limit': 6000,
          'auto_compress': {'threshold_pct': 60},
        },
        'search': {
          'provider': 'bing',
          'custom_endpoint': 'https://search.example',
        },
      }),
    ));
    expect(r.statusCode, 200);
    final body = jsonDecode(await r.readAsString()) as Map<String, dynamic>;

    expect(body['agent']['selected_model'], 'gpt-x'); // 已有键不丢
    expect(body['agent']['temperature'], 0.7);
    expect(body['agent']['tool_rounds'], 8); // 新增子键写入
    expect(body['agent']['tool_output_limit'], 6000);
    expect(body['agent']['auto_compress']['threshold_pct'], 60); // 三层深合并
    expect(body['agent']['auto_compress']['enabled'], true); // 兄弟键保留
    expect(body['search']['provider'], 'bing');
    expect(body['search']['custom_endpoint'], 'https://search.example');
    expect(body['search']['fail_visible'], true); // 已有键不丢

    store.flush(); // 取消 PATCH 的 markDirty 定时器并落盘
    final reborn = Store(dir.path)..load();
    expect(reborn.config['agent']['tool_rounds'], 8);
    expect(reborn.config['agent']['selected_model'], 'gpt-x');
    expect(reborn.config['agent']['auto_compress']['threshold_pct'], 60);
    expect(reborn.config['search']['custom_endpoint'], 'https://search.example');
    expect(reborn.config['search']['fail_visible'], true);
  });

  // ---- 7. PATCH /config 新增顶层 search 段、agent 新键（深合并不覆盖默认）----
  test('PATCH /config 新增顶层 search 段与 agent 新键，深合并不覆盖默认', () async {
    final dir = Directory.systemTemp.createTempSync('agn-v1423-merge2-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = Store(dir.path)..seed(); // defaultConfig 无 search 段
    expect(store.config.containsKey('search'), isFalse);

    final r = await Api(store).router(shelf.Request(
      'PATCH',
      Uri.parse('http://localhost/config'),
      body: jsonEncode({
        'search': {'provider': 'ddg', 'fail_visible': true},
        'agent': {'tool_rounds': 4, 'ctx_estimator': 'auto'},
      }),
    ));
    expect(r.statusCode, 200);
    final body = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    expect(body['search']['provider'], 'ddg');
    expect(body['agent']['tool_rounds'], 4);
    expect(body['agent']['temperature'], 0.7); // 默认段深合并未整段替换
    expect(body['agent']['max_tokens'], 8192);

    store.flush();
    final reborn = Store(dir.path)..load();
    expect(reborn.config['search']['provider'], 'ddg');
    expect(reborn.config['agent']['tool_rounds'], 4);
    expect(reborn.config['agent']['temperature'], 0.7);
  });

  // ---- 8. rootfs 端点文案含能力边界说明、GET 不报错 ----
  test('rootfs 文案含边界说明（仅下载解压/不执行）+ GET 不报错', () async {
    expect(RootfsInstaller.capabilityNote, contains('仅下载'));
    expect(RootfsInstaller.capabilityNote, contains('解压'));
    expect(RootfsInstaller.capabilityNote, contains('不实现 proot'));
    expect(RootfsInstaller.capabilityNote, contains('不提供'));
    expect(RootfsInstaller.snapshot()['capability'],
        RootfsInstaller.capabilityNote);

    final dir = Directory.systemTemp.createTempSync('agn-v1423-rootfs-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final r = await Api(Store(dir.path)).router(
        shelf.Request('GET', Uri.parse('http://localhost/tools/install-rootfs')));
    expect(r.statusCode, 200);
    final body = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    expect(body['error'], isNull); // 端点不报错
    expect(body['capability'], contains('不实现 proot'));
    expect(body['capability'], contains('仅下载'));

    // POST 端点同样带 capability（不触发真实下载，用源码核验接线）
    expect(readLib('api.dart'), contains("'capability'"));
    expect(readLib('installer.dart'), contains('capabilityNote'));
  });

  // ---- 9. Termux 入口文案含能力边界（输出不回传）+ chat.dart 接线 ----
  test('Termux 文案含边界说明（输出不回传）且 chat.dart 如实标注', () {
    expect(kTermuxCapabilityNote, contains('Termux'));
    expect(kTermuxCapabilityNote, contains('不回传'));
    expect(kTermuxCapabilityNote, contains('不执行'));
    expect(kTermuxCapabilityNote, contains('RUN_COMMAND'));
    final chatSrc = readLib('chat.dart');
    expect(chatSrc, contains('kTermuxCapabilityNote'));
    expect(chatSrc, contains("terminalMode == 'termux'"));
  });
}

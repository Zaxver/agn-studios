// v1.4.34 · 审计 2026-11-20 v2 报告（AGN-Studios-三方功能对比与缺漏审计报告-v2.md）
// 第九批（P0 四项）：A3 翻译专用模型路由 + A4 Token 计费 + J1 ST RegexScript + L3 消息收藏夹。
//
// 验证（自包含，本地真实文件/store 操作，不依赖外网）：
//   A2) addUsage 记 model → stats.per_model 聚合 + usageLog 含 'm'；
//   A3) 价格表 CRUD + /api/usage/cost 报表（未配置价格 → price_known=false）；
//   J1) ST RegexScript 四 type + user_input_prompt 作用域隔离 + 旧规则零回归；
//   L1) 消息收藏夹 store 持久化 + REST CRUD 幂等 + 空引用 404。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/store.dart';
import 'package:agn_server/llm.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  late LlmService llm;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v1434-batch9-');
    store = Store(tmp.path)..seed();
    llm = LlmService(store);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('A2: addUsage 记 model → per_model 聚合 + usageLog 逐条含 m', () {
    store.addUsage(1000, 500, model: 'gpt-test');
    store.addUsage(2000, 0, model: 'gpt-test');
    store.addUsage(10, 10, model: 'other-model');
    final pm = store.stats['per_model'] as Map;
    expect(pm['gpt-test'], isA<Map>());
    expect((pm['gpt-test']['prompt'] as num).toInt(), 3000);
    expect((pm['gpt-test']['completion'] as num).toInt(), 500);
    expect((pm['gpt-test']['requests'] as num).toInt(), 2);
    expect((pm['other-model']['requests'] as num).toInt(), 1);
    expect(store.usageLog.length, 3);
    expect(store.usageLog.take(3).every((e) => e['m'] != null), isTrue);
    // 兼容旧调用（无 model）→ 无 'm' 字段不崩
    store.addUsage(5, 5);
    expect(store.usageLog.last.containsKey('m'), isFalse);
  });

  test('A3: 价格表 CRUD + 成本报表', () async {
    final router = shelf_router.Router();
    ApiExtras(store).register(router);
    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null
            ? null
            : {'content-type': 'application/json'},
      );
      final resp = await router.call(req);
      return {
        'status': resp.statusCode,
        'json': jsonDecode(await resp.readAsString()),
      };
    }

    // 初始空表
    var r = await call('GET', '/api/usage/prices');
    expect(r['status'], 200);
    expect(((r['json'] as Map)['prices'] as Map), isEmpty);

    // 写入价格表（gpt-test: prompt 2.5 / completion 10 USD/1M）
    r = await call('POST', '/api/usage/prices', {
      'prices': {
        'gpt-test': {'prompt': 2.5, 'completion': 10},
      }
    });
    expect(r['status'], 200);
    expect(((r['json'] as Map)['ok']), isTrue);

    // 负数拒绝
    r = await call('POST', '/api/usage/prices', {
      'prices': {
        'bad': {'prompt': -1, 'completion': 0},
      }
    });
    expect(r['status'], 400);

    // 成本报表：gpt-test 已聚合（前一个测试同 store？否——独立 setUp，
    // 这里手动 addUsage 再查）
    store.addUsage(1000000, 500000, model: 'gpt-test');
    store.addUsage(1000, 1000, model: 'unpriced-model');
    r = await call('GET', '/api/usage/cost');
    expect(r['status'], 200);
    final j = r['json'] as Map;
    expect(j['ok'], isTrue);
    expect(j['priced_models'], 1);
    expect(j['total_models'], 2);
    // gpt-test: 1M * 2.5/1M + 0.5M * 10/1M = 2.5 + 5 = 7.5 USD
    expect((j['total_cost_usd'] as num).toDouble(), closeTo(7.5, 1e-9));
    final rows = (j['rows'] as List).cast<Map<String, dynamic>>();
    final unpriced = rows.firstWhere(
        (row) => row['model'] == 'unpriced-model');
    expect(unpriced['price_known'], isFalse);
    expect(unpriced['cost_usd'], isNull);
  });

  test('J1: ST RegexScript 四 type 真行为 + placement 隔离', () {
    final dollar = String.fromCharCode(36); // '$'
    store.config['extras'] = <String, dynamic>{
      'regex_rules': [
        // findRegex（默认，历史行为零回归）
        {
          'enabled': true,
          'pattern': r'foo(\d+)',
          'replacement': 'bar${dollar}1',
        },
        // replaceRegex：ST 语义，replaceString 字段
        {
          'enabled': true,
          'type': 'replaceRegex',
          'pattern': r'spam',
          'replaceString': 'ham',
        },
        // trimRegex：匹配段剥首尾空白
        {
          'enabled': true,
          'type': 'trimRegex',
          'pattern': r'  x+  ',
        },
        // user_input_prompt 作用域：不得影响 ai_output
        {
          'enabled': true,
          'type': 'replaceRegex',
          'pattern': r'secret',
          'replaceString': '[REDACTED]',
          'placement': 'user_input_prompt',
        },
      ],
    };
    // ai_output：findRegex + replaceRegex + trimRegex 生效；user_input 规则隔离
    expect(
      llm.applyOutputFiltersForTest('foo7 spam   xx   secret'),
      'bar7 ham xx secret',
    );
    // user_input_prompt 作用域：只命中 secret 规则
    expect(
      llm.applyOutputFiltersForTest('my secret',
          placement: 'user_input_prompt'),
      'my [REDACTED]',
    );
    // 未配置规则 → 严格 no-op
    store.config['extras'] = null;
    expect(llm.applyOutputFiltersForTest('untouched'), 'untouched');
  });

  test('L1: 消息收藏夹 store 集合与持久化', () {
    final conv = store.createConversation('测试会话');
    final convId = conv['id'] as String;
    store.appendUserTurn(convId, 'hello');
    final msgs = (conv['messages'] as List).cast<Map<String, dynamic>>();
    final msgId = msgs.first['id']?.toString() ?? '';
    expect(msgId, isNotEmpty);
    store.messageFavorites.add({
      'id': 'fav-1',
      'convId': convId,
      'msgId': msgId,
      'role': 'user',
      'content': 'hello',
      'note': '重要消息',
      'savedAt': '2026-11-20T00:00:00',
    });
    store.markDirty();
    expect(store.messageFavorites.length, 1);
    // 持久化往返
    store.flush();
    final s2 = Store(tmp.path)..seed();
    expect(s2.messageFavorites.length, 1);
    expect(s2.messageFavorites.first['note'], '重要消息');
  });

  test('L2: 收藏夹 REST CRUD（router 直调）', () async {
    final conv = store.createConversation('REST 会话');
    final convId = conv['id'] as String;
    store.appendUserTurn(convId, 'message body');
    final msg = (conv['messages'] as List)
        .cast<Map<String, dynamic>>()
        .first;
    final msgId = (msg['id'] ?? '').toString();

    final router = shelf_router.Router();
    ApiExtras(store).register(router);
    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null
            ? null
            : {'content-type': 'application/json'},
      );
      final resp = await router.call(req);
      return {
        'status': resp.statusCode,
        'json': jsonDecode(await resp.readAsString()),
      };
    }

    // 空列表
    var r = await call('GET', '/api/message-favorites');
    expect(r['status'], 200);
    expect(((r['json'] as Map)['count'] as num), 0);

    // 添加（校验存在性）
    r = await call('POST', '/api/message-favorites',
        {'conv_id': convId, 'msg_id': msgId, 'note': '备注'});
    expect(r['status'], 200);
    var j = r['json'] as Map;
    expect(j['ok'], isTrue);
    expect(j['already'], isFalse);
    final favId = (j['favorite'] as Map)['id'] as String;

    // 幂等：同 conv+msg 再加 → already=true
    r = await call('POST', '/api/message-favorites',
        {'conv_id': convId, 'msg_id': msgId});
    j = r['json'] as Map;
    expect(j['already'], isTrue);
    expect(store.messageFavorites.length, 1);

    // 空引用 404
    r = await call('POST', '/api/message-favorites',
        {'conv_id': 'no-such-conv', 'msg_id': msgId});
    expect(r['status'], 404);

    // 删除
    r = await call('DELETE', '/api/message-favorites/$favId');
    expect(r['status'], 200);
    expect(store.messageFavorites.length, 0);
    // 再删 → 404
    r = await call('DELETE', '/api/message-favorites/$favId');
    expect(r['status'], 404);
  });
}
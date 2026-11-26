// v3 审计报告 不完整#14（第六十五批）：快捷消息助手绑定面板。
//
// 背景：AGN 有 /api/quick-phrases CRUD + 前端消费，但无 RikkaHub 式与
// Assistant（角色卡 persona）绑定的快捷消息面板（quickMessageIds
// 每助手独立绑定）。
//
// 验证（自包含，本地 store / Router 真实调用，不依赖外网）：
//   T1) 助手绑定字段 CRUD：POST /api/personas 带 quickMessageIds 真实入库；
//       PATCH 深合并更新绑定（同名字段覆盖、其余字段保留）；
//       GET /api/personas 原样下发（id 引用列表不漂移）。
//   T2) 旧数据兼容：无 quickMessageIds 字段的旧角色卡（GET/PATCH）零异常；
//       旧格式快捷消息（纯字符串数组）GET 时如实迁移为 {id, content}
//       对象并落盘（幂等）；空字段 / 空数组缺省为 []。
//   T3) 绑定非存在短语：绑定 id 引用一个不存在的快捷消息——写入端
//       不做强校验（绑定是弱引用，短语可后建）；GET 消费侧如实过滤
//       + unknown 计数（绝不静默丢弃成 0，也绝不 404 冒充失败）。
//   T4) 快捷消息保存兼容旧客户端：POST /api/quick-phrases 提交纯字符串
//       数组 → 规范成对象入库；items 非 List / 含非法条目类型 → 400。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api.dart' show Api;
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  late shelf_router.Router qpRouter; // ApiExtras 端点（quick-phrases）

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-b65-quickmsg-');
    store = Store(tmp.path)..seed();
    qpRouter = shelf_router.Router();
    ApiExtras(store).register(qpRouter);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  /// 打 Api(router.mount('/api/')) 的 personas 端点（path 形如 /personas）。
  /// 直接调 api.router：内部路由注册无 /api 前缀（mount 时由外层剥离），
  /// 因此这里 URL 不能带 /api。
  Future<Map<String, dynamic>> personasCall(String method, String path,
      [Map<String, dynamic>? body]) async {
    final router = Api(store).router;
    final req = shelf.Request(method, Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'});
    final resp = await router(req);
    return {
      'status': resp.statusCode,
      'json': jsonDecode(await resp.readAsString()),
    };
  }

  /// 打 ApiExtras 的精确路由端点（quick-phrases，路径含 /api 前缀）。
  Future<Map<String, dynamic>> qpCall(String method, String path,
      [Map<String, dynamic>? body]) async {
    final req = shelf.Request(method, Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'});
    final resp = await qpRouter.call(req);
    return {
      'status': resp.statusCode,
      'json': jsonDecode(await resp.readAsString()),
    };
  }

  group('T1: 助手绑定字段 CRUD（personas.quickMessageIds）', () {
    test('新建带绑定 → GET 原样下发 → PATCH 深合并更新', () async {
      // 快捷消息先入库（对象模型，拿到真实 id）。
      final saved = await qpCall('POST', '/api/quick-phrases', {
        'items': [
          {'id': 'qp-1', 'content': '你好，请介绍一下你自己'},
          {'id': 'qp-2', 'content': '继续'},
        ],
      });
      expect(saved['status'], 200);
      expect((saved['json']['items'] as List).length, 2);

      // 新建角色卡并绑定两条。
      final created = await personasCall('POST', '/personas', {
        'name': '小雪',
        'desc': '测试助手',
        'quickMessageIds': ['qp-1', 'qp-2'],
      });
      expect(created['status'], 201);
      final p = created['json'] as Map<String, dynamic>;
      expect(p['name'], '小雪');
      expect(p['quickMessageIds'], ['qp-1', 'qp-2'],
          reason: 'POST 必须真实入库绑定字段');

      // GET 列表原样下发。
      final list = await personasCall('GET', '/personas');
      final got = (list['json']['personas'] as List)
          .whereType<Map>()
          .firstWhere((m) => m['name'] == '小雪');
      expect(got['quickMessageIds'], ['qp-1', 'qp-2']);

      // PATCH 深合并：仅覆盖绑定，其余字段保留。
      final patched = await personasCall('PATCH', '/personas/${p['id']}',
          {'quickMessageIds': ['qp-2']});
      expect(patched['status'], 200);
      expect((patched['json'] as Map)['quickMessageIds'], ['qp-2']);
      final after = store.personaById(p['id'] as String)!;
      expect(after['quickMessageIds'], ['qp-2'], reason: '绑定真实落库');
      expect(after['name'], '小雪', reason: '深合并不能丢其余字段');
      // default 角色卡（seed 数据）不受影响。
      final def = store.personaById('p-default')!;
      expect(def['name'], 'default');
    });

    test('POST 不带绑定字段 → 缺省 []（不 null，前端零判空负担）', () async {
      final created = await personasCall('POST', '/personas',
          {'name': '无绑定助手', 'desc': '', 'prompt': ''});
      expect(created['status'], 201);
      expect((created['json'] as Map)['quickMessageIds'], isEmpty);
    });
  });

  group('T2: 旧数据兼容（无字段不炸 + 旧字符串短语迁移）', () {
    test('旧角色卡（无 quickMessageIds）GET/PATCH 零异常', () async {
      // 直接注入旧数据（store 层面，模拟旧版本落盘文件加载后的内存态）。
      store.personas.add({
        'id': 'p-old',
        'name': '旧助手',
        'prompt': '',
        'tags': <String>[],
      });
      // GET：无字段 → 不炸、不强制补字段（旧数据原样下发）。
      final list = await personasCall('GET', '/personas');
      expect(list['status'], 200);
      final old = (list['json']['personas'] as List)
          .whereType<Map>()
          .firstWhere((m) => m['id'] == 'p-old');
      expect(old.containsKey('quickMessageIds'), isFalse,
          reason: 'GET 不改写旧数据（缺字段由前端缺省）');
      // PATCH：首次写入绑定字段照常成功（字段补齐发生在写入时）。
      final patched = await personasCall('PATCH', '/personas/p-old',
          {'quickMessageIds': ['qp-any']});
      expect(patched['status'], 200);
      expect((patched['json'] as Map)['quickMessageIds'], ['qp-any']);
    });

    test('旧字符串短语数组 → GET 迁移为对象并落盘（幂等）', () async {
      // 旧数据：纯字符串数组（v3 之前的存储形态）。
      store.config['extras'] = <String, dynamic>{
        'quick_phrases': ['你好', '继续'],
      };
      final got = await qpCall('GET', '/api/quick-phrases');
      expect(got['status'], 200);
      final items = (got['json']['items'] as List).whereType<Map>().toList();
      expect(items.length, 2);
      expect(items[0]['content'], '你好');
      expect((items[0]['id'] as String).isNotEmpty, isTrue,
          reason: '旧字符串迁移后必须补 id（绑定面板需要）');
      // 迁移即时落盘：extras 里的存储已换成对象形态。
      final stored =
          (store.config['extras']['quick_phrases'] as List).whereType<Map>();
      expect(stored.length, 2);
      expect(stored.first['id'], items[0]['id']);
      // 幂等：二次 GET 不再迁移（id 稳定不变）。
      final again = await qpCall('GET', '/api/quick-phrases');
      final items2 = (again['json']['items'] as List).whereType<Map>().toList();
      expect(items2[0]['id'], items[0]['id']);
    });

    test('快捷消息缺失（extras 无键）→ GET 返回空列表不炸', () async {
      final got = await qpCall('GET', '/api/quick-phrases');
      expect(got['status'], 200);
      expect((got['json']['items'] as List), isEmpty);
      expect(got['json']['total'], 0);
    });
  });

  group('T3: 绑定非存在短语（弱引用 + 消费侧如实过滤）', () {
    test('绑定 ghost id：写入不 404；消费解析如实过滤 + unknown 计数', () async {
      // 写入侧：绑定一个尚不存在的短语 id（弱引用，短语可后建）。
      final created = await personasCall('POST', '/personas', {
        'name': '幽灵绑定助手',
        'quickMessageIds': ['qp-ghost-1', 'qp-real'],
      });
      expect(created['status'], 201,
          reason: '绑定是弱引用：不存在的短语 id 照常入库，不强校验');

      // 短语表只有一条真实存在。
      await qpCall('POST', '/api/quick-phrases', {
        'items': [
          {'id': 'qp-real', 'content': '真实短语'},
        ],
      });

      // 消费侧（模拟前端绑定解析）：按 id 交集解析，ghost 过滤 + 计数。
      final qpResp = await qpCall('GET', '/api/quick-phrases');
      final qpItems = (qpResp['json']['items'] as List).whereType<Map>().toList();
      final persona = store
          .personaById((created['json'] as Map)['id'] as String)!;
      final bound = (persona['quickMessageIds'] as List)
          .map((e) => e.toString())
          .toList();
      final byId = <String, Map<String, dynamic>>{};
      for (final m in qpItems) {
        byId[m['id'].toString()] = Map<String, dynamic>.from(m);
      }
      var unknown = 0;
      final resolved = <Map<String, dynamic>>[];
      for (final id in bound) {
        final hit = byId[id];
        if (hit == null) {
          unknown++; // 如实计数（绝不静默丢弃成 0）
        } else {
          resolved.add(hit);
        }
      }
      expect(resolved.length, 1, reason: '真实存在的短语正常解析');
      expect(resolved.first['content'], '真实短语');
      expect(unknown, 1, reason: 'ghost 绑定如实计数（不冒充成功）');
    });
  });

  group('T4: 保存端点兼容 + 非法输入如实 400', () {
    test('旧客户端提交纯字符串数组 → 规范成对象（保留内容）', () async {
      final saved = await qpCall('POST', '/api/quick-phrases', {
        'items': ['旧风格短语'],
      });
      expect(saved['status'], 200);
      final items = (saved['json']['items'] as List).whereType<Map>().toList();
      expect(items.single['content'], '旧风格短语');
      expect((items.single['id'] as String).isNotEmpty, isTrue);
      // 落库为对象形态。
      final stored = (store.config['extras']['quick_phrases'] as List)
          .whereType<Map>()
          .single;
      expect(stored['content'], '旧风格短语');
    });

    test('items 非 List → 400；含非法条目类型 → 400（不静默丢弃）', () async {
      final bad1 = await qpCall('POST', '/api/quick-phrases', {'items': 'x'});
      expect(bad1['status'], 400);
      expect((bad1['json'] as Map)['ok'], isFalse);
      final bad2 = await qpCall('POST', '/api/quick-phrases', {
        'items': [
          {'id': 'qp-ok', 'content': '好'},
          123, // 数字：非法条目
        ],
      });
      expect(bad2['status'], 400);
      // 原值不被坏请求污染。
      expect(store.config['extras']['quick_phrases'], isNull,
          reason: '失败请求不得污染存储');
    });
  });
}

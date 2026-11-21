// v1.4.34 · 审计 D2：记忆自动巩固调度 + 实体/关系自动抽取建图（第二十九批）。
//
// 验证（自包含，纯本地）：
//   T1) shouldRunConsolidation：未启用 / 无消息 / 无新消息 / 未到期 / 到期 五态；
//   T2) buildConsolidationTargets：last_count 切片 / 超上限取最新 N 条；
//   T3) consolidatorPrompt：含 JSON 格式要求 + 对话内容；
//   T4) parseConsolidatorResult：```json 围栏解析 + id 空用 label 兜底；
//   T5) parseConsolidatorResult：裸 JSON + kind 缺省 thing + weight clamp；
//   T6) parseConsolidatorResult：坏数据逐条跳过计数（skipped）；
//   T7) parseConsolidatorResult：无 JSON → parse_error 如实（不伪造空表成功）；
//   T8) mergeIntoGraph：新节点追加 / 同 id 更新 / 关系端点补占位；
//   T9) mergeIntoGraph：上限保护（节点 500 / 边 2000 封顶 capped=true）；
//   T10) mergeIntoGraph：幂等——同 extraction 合并两次节点不翻倍；
//   I1) runMemoryConsolidation 集成（mock 上游）：全流程 LLM 抽取→解析→
//       合并→落库（config.last_run/last_count 更新 + graph 落库）；
//   I2) runMemoryConsolidation 未启用 → ok:false 调度判定如实拒绝；
//   I3) runMemoryConsolidation LLM 输出非 JSON → 解析失败如实返回 raw。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/memory_consolidator.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.parse('2026-11-21T20:00:00');
  group('T. 纯函数层', () {
    test('T1 调度判定五态', () {
      // 未启用
      expect(
          shouldRunConsolidation(
              config: {}, now: now, messageCount: 10),
          isFalse);
      // 启用 + 有消息 + 无历史 → 跑
      expect(
          shouldRunConsolidation(
              config: {'enabled': true}, now: now, messageCount: 10),
          isTrue);
      // 无消息
      expect(
          shouldRunConsolidation(
              config: {'enabled': true}, now: now, messageCount: 0),
          isFalse);
      // 无新消息（last_count >= 当前）
      expect(
          shouldRunConsolidation(
              config: {
                'enabled': true,
                'last_count': 10,
              },
              now: now,
              messageCount: 10),
          isFalse);
      // 未到期（last_run + interval > now）
      expect(
          shouldRunConsolidation(
              config: {
                'enabled': true,
                'last_count': 0,
                'last_run': '2026-11-21T19:30:00',
                'interval_minutes': 60,
              },
              now: now,
              messageCount: 20),
          isFalse);
      // 到期
      expect(
          shouldRunConsolidation(
              config: {
                'enabled': true,
                'last_count': 0,
                'last_run': '2026-11-21T18:00:00',
                'interval_minutes': 60,
              },
              now: now,
              messageCount: 20),
          isTrue);
    });
    test('T2 切片：last_count + 超上限取最新', () {
      final msgs = List.generate(10, (i) => {'i': i});
      // last_count=3 → 从第 3 条起 7 条
      final s = buildConsolidationTargets(
          messages: msgs, config: {'last_count': 3});
      expect(s.length, 7);
      expect(s.first['i'], 3);
      // 超上限：60 条只取最新 40
      final big = List.generate(100, (i) => {'i': i});
      final cap = buildConsolidationTargets(
          messages: big, config: {'last_count': 20}, maxMessages: 40);
      expect(cap.length, 40);
      expect(cap.first['i'], 60);
      // last_count 超界 clamp
      final over = buildConsolidationTargets(
          messages: msgs, config: {'last_count': 999});
      expect(over, isEmpty);
    });
    test('T3 prompt 含格式要求', () {
      final p = consolidatorPrompt('张三说：我去过北京');
      expect(p.contains('"entities"'), isTrue);
      expect(p.contains('"relations"'), isTrue);
      expect(p.contains('张三'), isTrue);
      expect(p.contains('weight'), isTrue);
    });
    test('T4 解析·围栏+id 兜底', () {
      const out = '结果如下：\n'
          '```json\n'
          '{"entities": [{"id": "", "label": "张三", "kind": "person"},'
          ' {"id": "bj", "label": "北京", "kind": "place"}], '
          '"relations": [{"from": "张三", "to": "bj", "label": "去过", "weight": 0.8}]}\n'
          '```';
      final r = parseConsolidatorResult(out);
      expect((r['entities'] as List).length, 2);
      expect((r['entities'] as List).first['id'], '张三',
          reason: 'id 空用 label 兜底');
      expect((r['relations'] as List).length, 1);
      expect(r['skipped'], 0);
    });
    test('T5 解析·裸 JSON + 缺省 + clamp', () {
      const out = '{"entities": [{"label": "李四"}], '
          '"relations": [{"from": "lisi", "to": "x", "label": "认识", "weight": 5}]}';
      final r = parseConsolidatorResult(out);
      final e = (r['entities'] as List).first;
      expect(e['kind'], 'thing', reason: 'kind 缺省');
      expect(e['id'], '李四', reason: 'id 兜底');
      final rel = (r['relations'] as List).first;
      expect(rel['weight'], 1.0, reason: 'weight 5 clamp 到 1.0');
    });
    test('T6 解析·坏数据跳过计数', () {
      const out = '{"entities": ["bad", {"id": "a"}, null, {"id": "ok", "label": "好"}], '
          '"relations": [{"from": "", "to": "x", "label": "y"}, "bad"]}';
      final r = parseConsolidatorResult(out);
      expect((r['entities'] as List).length, 1, reason: '只留一条完整实体');
      expect(r['skipped'], 5, reason: '坏实体 3（非 Map/缺 label/null）+ 坏关系 2（非 Map/空 from）');
    });
    test('T7 解析·无 JSON 如实报错', () {
      final r = parseConsolidatorResult('这不是 JSON 输出');
      expect(r['parse_error'], isNotNull);
      expect((r['entities'] as List), isEmpty);
    });
    test('T8 合并·追加+更新+占位', () {
      final graph = <String, dynamic>{
        'nodes': <dynamic>[
          {'id': 'zs', 'label': '张三', 'kind': 'person'},
        ],
        'edges': <dynamic>[],
      };
      final r = mergeIntoGraph(graph, {
        'entities': [
          {'id': 'zs', 'label': '张三丰', 'kind': 'person'}, // 更新
          {'id': 'bj', 'label': '北京', 'kind': 'place'}, // 新增
        ],
        'relations': [
          {'from': 'zs', 'to': 'unknown-endpoint', 'label': '去过',
           'weight': 0.5}, // 端点补占位
        ],
      });
      expect(r['updated_nodes'], 1);
      expect(r['added_nodes'], 2, reason: '北京 + 占位');
      expect(r['added_edges'], 1);
      final nodes = graph['nodes'] as List;
      expect(nodes.length, 3);
      expect(nodes.first['label'], '张三丰', reason: '已有节点更新 label');
      expect(nodes.last['kind'], 'placeholder');
    });
    test('T9 合并·上限保护', () {
      final graph = <String, dynamic>{
        'nodes': List.generate(500, (i) => {'id': 'n$i', 'label': 'x', 'kind': 't'}),
        'edges': [],
      };
      final r = mergeIntoGraph(graph, {
        'entities': [
          {'id': 'new1', 'label': '新', 'kind': 't'},
        ],
        'relations': [],
      });
      expect(r['capped'], isTrue);
      expect(r['added_nodes'], 0, reason: '500 上限不再加');
    });
    test('T10 合并·幂等', () {
      final graph = <String, dynamic>{'nodes': [], 'edges': []};
      final ext = {
        'entities': [
          {'id': 'a', 'label': 'A', 'kind': 't'},
        ],
        'relations': [],
      };
      mergeIntoGraph(graph, ext);
      final r2 = mergeIntoGraph(graph, ext);
      expect((graph['nodes'] as List).length, 1, reason: '同 id 不翻倍');
      expect(r2['updated_nodes'], 1);
      expect(r2['added_nodes'], 0);
    });
  });

  group('I. 集成（mock 上游）', () {
    late Directory tmp;
    late Store store;
    late LlmService svc;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('agn-d2-');
      store = Store(tmp.path)..seed();
      store.providers.add({
        'name': 'mock',
        'base': 'http://127.0.0.1:1',
        'protocol': 'openai',
      });
      store.models.add({'id': 'mock-model', 'prov': 'mock', 'on': true});
      store.keys.add({
        'kid': 'k1', 'realKey': 'sk-test', 'prov': 'mock', 'status': 'available',
        'req': 0, 'ok': 0, 'fail': 0, 'rpm': 0, 'tpm': 0, 'tftt': 0,
      });
      store.conversations.add({
        'id': 'conv-1',
        'title': '测试会话',
        'createdAt': '2026-11-21T10:00:00',
        'updatedAt': '2026-11-21T10:00:00',
        'messages': [
          {'id': 'm1', 'role': 'user', 'content': '张三说：我在北京工作'},
          {'id': 'm2', 'role': 'assistant', 'content': '好的，了解了'},
        ],
      });
      svc = LlmService(store);
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });
    test('I1 全流程：抽取→解析→合并→落库', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        final body = jsonEncode({
          'choices': [
            {
              'message': {
                'role': 'assistant',
                'content': '```json\n{"entities": ['
                    '{"id": "zs", "label": "张三", "kind": "person"}, '
                    '{"id": "bj", "label": "北京", "kind": "place"}], '
                    '"relations": [{"from": "zs", "to": "bj", "label": "工作地", "weight": 0.9}]}\n```',
              },
              'finish_reason': 'stop',
            }
          ],
        });
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        // 开启巩固（完整配置路径 extras.v1428.memory_consolidation）
        final extras = <String, dynamic>{
          'v1428': <String, dynamic>{
            'memory_consolidation': <String, dynamic>{
              'enabled': true,
            },
          },
        };
        store.config['extras'] = extras;
        final r = await svc.runMemoryConsolidation();
        expect(r['ok'], isTrue, reason: '全流程应成功');
        expect(r['entities'], 2);
        expect(r['relations'], 1);
        expect(r['conversation'], 'conv-1');
        // 验证落库
        final v = store.config['extras']?['v1428'];
        final cfg = v?['memory_consolidation'];
        expect(cfg, isNotNull, reason: '配置已落库');
        expect(cfg['last_count'], 2);
        expect(cfg['last_run'], isNotNull);
        final graph = v['memory_graph'];
        expect((graph['nodes'] as List).length, 2);
        expect((graph['edges'] as List).length, 1);
      } finally {
        await server.close();
      }
    });
    test('I2 未启用如实拒绝', () async {
      final r = await svc.runMemoryConsolidation();
      expect(r['ok'], isFalse);
      expect((r['error'] as String).contains('调度判定未通过'), isTrue);
    });
    test('I3 LLM 非 JSON 输出如实报错', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        final body = jsonEncode({
          'choices': [
            {
              'message': {
                'role': 'assistant',
                'content': '抱歉，我无法完成这个抽取任务。',
              },
              'finish_reason': 'stop',
            }
          ],
        });
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        // 开启巩固（走到 LLM 调用与解析环节）
        store.config['extras'] = <String, dynamic>{
          'v1428': <String, dynamic>{
            'memory_consolidation': <String, dynamic>{
              'enabled': true,
            },
          },
        };
        final r = await svc.runMemoryConsolidation();
        expect(r['ok'], isFalse);
        expect((r['error'] as String).contains('解析失败'), isTrue);
        expect(r['raw'], isNotNull, reason: '带回原始输出便于归因');
      } finally {
        await server.close();
      }
    });
  });
}
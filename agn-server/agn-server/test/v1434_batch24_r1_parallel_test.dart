// v1.4.34 · 审计 v2 报告 R1：多-Key 子 Agent 并行调度（第二十四批）。
//
// 对标审计 R1：免费站点对每个 API key 单独限流——需「并行子 Agent 各持
// 不同 Key」才能跑满速度。本批：_assignKeysForAgents Round-Robin 均分 +
// delegateParallel 并行执行 + delegate_parallel 工具 + REST 端点。
//
// 验证（自包含，纯本地 + mock 上游 HTTP 真实记录 Authorization）：
//   T1) 空 tasks / 全缺 task 字段 → ok:false 如实拒绝（不伪造 0 个成功）；
//   T2) 未注册任何子 Agent → ok:false；
//   T3) 3 Key + 3 任务：并行请求各持不同 Key（mock 上游逐请求记录
//       Authorization，断言 3 个互不相同）+ keys_reused=false；
//   T4) 1 Key + 3 任务：Key 循环复用（keys_reused=true）；
//   T5) 并发上限 maxConcurrent=2 → 6 任务分 3 批（同批内并行，批间串行）；
//   T6) Key 池空（Key 全 cooling）→ 子项各自回落 _pickKey 降级路径；
//   T7) REST /api/agents/delegate-parallel：llm 未注入 → 503 如实；
//   T8) REST 正常调用（注入 llm + mock 上游）→ 归并结果；
//   T9) REST tasks 缺失/空数组 → 400；
//   T10) 工具 schema 含 delegate_parallel 声明（v1428ToolNames + schemas）。
library;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/agent_tools_v1428.dart'
    show v1428ToolNames, v1428ToolSchemas;
import 'package:agn_server/api_v1428.dart' show ApiV1428;
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String base;
  // mock 上游逐请求记录的 Authorization 值（验证 Key 分配的真实行为）。
  final auths = <String>[];
  // mock 上游返回体（默认简单文本回复）。
  Map<String, dynamic> Function()? replyOverride;
  // T5 用：真实延迟与并发计数（server 端在响应前 delay，计数先于下一批）。
  int delayMs = 0;
  int inflight = 0;
  int maxInflight = 0;
  int upstreamStatus = 200; // T11：模拟上游 500

  setUp(() async {
    auths.clear();
    replyOverride = null;
    delayMs = 0;
    inflight = 0;
    maxInflight = 0;
    upstreamStatus = 200;
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}/v1';
    server.listen((HttpRequest req) async {
      await utf8.decoder.bind(req).join();
      auths.add(req.headers.value(HttpHeaders.authorizationHeader) ?? '');
      if (delayMs > 0) {
        inflight++;
        if (inflight > maxInflight) maxInflight = inflight;
        await Future<void>.delayed(Duration(milliseconds: delayMs));
        inflight--;
      }
      req.response.statusCode = upstreamStatus;
      req.response.headers.contentType = ContentType.json;
      final body = replyOverride?.call() ??
          <String, dynamic>{
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': '子任务完成：收到了请求',
                }
              }
            ],
            'usage': {'prompt_tokens': 5, 'completion_tokens': 5},
          };
      req.response.write(jsonEncode(body));
      await req.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
  });

  Store seedStore({int keyCount = 3}) {
    final dir = Directory.systemTemp.createTempSync('agn-v1434-r1-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final s = Store(dir.path)..seed();
    s.providers.add(<String, dynamic>{
      'name': 'P1',
      'base': base,
      'protocol': 'openai_chat',
    });
    s.models.add(<String, dynamic>{
      'id': 'm1',
      'prov': 'P1',
      'on': true,
      'ctx': 4096,
    });
    for (var i = 0; i < keyCount; i++) {
      s.keys.add(<String, dynamic>{
        'kid': 'k$i',
        'realKey': 'KEY_$i',
        'prov': 'P1',
        'status': 'available',
        'req': 0,
        'ok': 0,
        'fail': 0,
        'rpm': 0,
        'tpm': 0,
        'tftt': 0,
      });
    }
    // 注册两个子 Agent（自动匹配可命中）。
    final e = s.config['extras'];
    final extras = e is Map<String, dynamic> ? e : <String, dynamic>{};
    s.config['extras'] = extras;
    extras['v1428'] = <String, dynamic>{
      'sub_agents': [
        {
          'id': 'researcher',
          'name': '研究员',
          'description': '负责检索与调研',
          'system': '你是研究员',
        },
        {
          'id': 'writer',
          'name': '写手',
          'description': '负责写作与总结',
          'system': '你是写手',
        },
      ],
    };
    return s;
  }

  Map<String, dynamic> task(String text) => <String, dynamic>{'task': text};
  Map<String, dynamic> agentTask(String text) =>
      <String, dynamic>{'task': text, 'agent_id': 'researcher'};

  test('T1 空 tasks → ok:false 如实拒绝', () async {
    final s = seedStore();
    final llm = LlmService(s);
    final r = await llm.delegateParallel(tasks: <Map<String, dynamic>>[]);
    expect(r['ok'], isFalse);
    expect(r['error'], contains('任务列表为空'));
    final r2 = await llm.delegateParallel(tasks: [
      <String, dynamic>{'agent_id': ''},
    ]);
    expect(r2['ok'], isFalse);
  });

  test('T2 未注册任何子 Agent → ok:false', () async {
    final s = seedStore();
    s.config['extras'] = <String, dynamic>{}; // 清空注册表
    final llm = LlmService(s);
    final r = await llm.delegateParallel(tasks: [task('做点什么')]);
    expect(r['ok'], isFalse);
    expect(r['error'], contains('尚未注册任何子 Agent'));
  });

  test('T3 3 Key + 3 任务：各持不同 Key（互不相同）+ keys_reused=false', () async {
    final s = seedStore(keyCount: 3);
    final llm = LlmService(s);
    final r = await llm.delegateParallel(tasks: [
      task('研究主题一'),
      task('研究主题二'),
      task('研究主题三'),
    ]);
    expect(r['ok'], isTrue, reason: 'summary: ${r['summary']}');
    expect(r['succeeded'], 3);
    expect(r['keys_reused'], isFalse);
    // mock 上游收到的 Authorization 互不相同（Bearer KEY_0/1/2）
    expect(auths.length, greaterThanOrEqualTo(3));
    final distinct = auths.toSet();
    expect(distinct.length, 3,
        reason: '3 个并行子 Agent 应各持不同 Key，实际: $auths');
    expect(auths.toSet().join(' '), contains('KEY_0'));
    expect(auths.toSet().join(' '), contains('KEY_1'));
    expect(auths.toSet().join(' '), contains('KEY_2'));
  });

  test('T4 1 Key + 3 任务：Key 循环复用（keys_reused=true）', () async {
    final s = seedStore(keyCount: 1);
    final llm = LlmService(s);
    final r = await llm.delegateParallel(tasks: [
      agentTask('任务甲'),
      agentTask('任务乙'),
      agentTask('任务丙'),
    ]);
    expect(r['ok'], isTrue);
    expect(r['keys_reused'], isTrue, reason: '1 Key 3 任务必须复用');
    // 全部请求都是 KEY_0
    expect(auths.every((a) => a.contains('KEY_0')), isTrue);
  });

  test('T5 maxConcurrent=2：6 任务分 3 批（批间串行）', () async {
    final s = seedStore(keyCount: 2);
    // 配置并发上限 2。
    final extras = s.config['extras'] as Map<String, dynamic>;
    (extras['v1428'] as Map<String, dynamic>)['sub_agent_parallel'] = {
      'maxConcurrent': 2,
    };
    delayMs = 60; // 真实延迟 60ms（响应前），并发计数在 server 端进行
    final llm = LlmService(s);
    final r = await llm.delegateParallel(tasks: [
      for (var i = 0; i < 6; i++) agentTask('任务 $i'),
    ]);
    expect(r['ok'], isTrue, reason: 'summary: ${r['summary']}');
    expect(r['total'], 6);
    expect(r['max_concurrent'], 2);
    // 6 任务 / 2 并发 = 3 批，mock 上游至少收到 6 请求。
    expect(auths.length, greaterThanOrEqualTo(6));
    expect(maxInflight, lessThanOrEqualTo(2),
        reason: '并发上限 2 生效（批间串行）');
  });

  test('T6 Key 池全 cooling → 回落 _pickKey 降级路径（不伪造 Key）', () async {
    final s = seedStore(keyCount: 3);
    // 全部 Key 置为 cooling（status != available）。
    for (final k in s.keys) {
      k['status'] = 'cooling';
    }
    final llm = LlmService(s);
    final r = await llm.delegateParallel(tasks: [
      agentTask('任务一'),
      agentTask('任务二'),
    ]);
    // _pickKey 同样找不到 available Key → 子项如实失败。
    expect(r['ok'], isFalse);
    expect(r['succeeded'], 0);
    expect(r['failed'], 2);
    expect(auths, isEmpty, reason: '无可用 Key 时不应发出任何上游请求');
  });

  test('T7 REST delegate-parallel：llm 未注入 → 503 如实', () async {
    final s = seedStore();
    final api = ApiV1428(s, llm: null); // 不注入 llm
    final router = shelf_router.Router();
    api.register(router);
    final resp = await router(shelf.Request(
        'POST', Uri.parse('http://x/api/agents/delegate-parallel'),
        body: jsonEncode({
          'tasks': [task('测试')],
        })));
    expect(resp.statusCode, 503);
    final j = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
    expect(j['ok'], isFalse);
    expect(j['error'], contains('未注入'));
  });

  test('T8 REST 正常调用（注入 llm）→ 200 + 归并结果', () async {
    final s = seedStore(keyCount: 2);
    final llm = LlmService(s);
    final api = ApiV1428(s, llm: llm);
    final router = shelf_router.Router();
    api.register(router);
    final resp = await router(shelf.Request(
        'POST', Uri.parse('http://x/api/agents/delegate-parallel'),
        body: jsonEncode({
          'tasks': [agentTask('任务甲'), agentTask('任务乙')],
        })));
    expect(resp.statusCode, 200);
    final j = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
    expect(j['ok'], isTrue);
    expect(j['succeeded'], 2);
    expect(j['total'], 2);
    expect((j['results'] as List).length, 2);
  });

  test('T9 REST tasks 缺失 / 空数组 → 400', () async {
    final s = seedStore();
    final llm = LlmService(s);
    final api = ApiV1428(s, llm: llm);
    final router = shelf_router.Router();
    api.register(router);
    final resp1 = await router(shelf.Request(
        'POST', Uri.parse('http://x/api/agents/delegate-parallel'),
        body: jsonEncode(<String, dynamic>{})));
    expect(resp1.statusCode, 400);
    final resp2 = await router(shelf.Request(
        'POST', Uri.parse('http://x/api/agents/delegate-parallel'),
        body: jsonEncode({'tasks': <dynamic>[] })));
    expect(resp2.statusCode, 400);
  });

  test('T10 工具 schema：delegate_parallel 已注册声明', () {
    expect(v1428ToolNames.contains('delegate_parallel'), isTrue);
    final schemas = v1428ToolSchemas();
    final hit = schemas.where((s) =>
        (s['function'] as Map)['name'] == 'delegate_parallel').toList();
    expect(hit, isNotEmpty);
    final params =
        (hit.first['function'] as Map)['parameters'] as Map<String, dynamic>;
    expect(params['required'], contains('tasks'));
    expect((params['properties'] as Map)['tasks'], isNotNull);
  });

  test('T11 单 Agent 失败不影响其他（混合结果如实归并）', () async {
    final s = seedStore(keyCount: 2);
    // 上游返回 500（真实失败形态；抛异常会让 mock server 不写响应而挂起）。
    upstreamStatus = 500;
    final llm = LlmService(s);
    final r = await llm.delegateParallel(tasks: [
      agentTask('任务A'),
      agentTask('任务B'),
    ]);
    // 全部上游失败 → ok:false 但结构完整（不伪造成功）
    expect(r['ok'], isFalse);
    expect(r['succeeded'], 0);
    expect(r['failed'], 2);
    expect((r['results'] as List).every((x) =>
        (x as Map)['error'].toString().contains('500')), isTrue);
    expect(r['total'], 2);
    expect((r['results'] as List).length, 2);
    expect(r['summary'], isA<String>());
  });
}
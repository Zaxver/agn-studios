// v1.4.33 · P1-8：子 Agent 多轮工具循环回归。
//
// A 组：纯逻辑状态机（工具裁剪 / 消息构造 / 终止判定）。
// B 组：真 HTTP 端到端 —— 本地 mock 上游返回 tool_calls，验证子 Agent
//       真的执行主循环工具、真的回灌 tool 结果、真的再问一轮、支持取消 /
//       权限裁剪 / 轮次上限 / 深度防环。不依赖外网与真机。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/sub_agent.dart' show SubAgentSpec;
import 'package:agn_server/sub_agent_loop.dart';
import 'package:test/test.dart';

void main() {
  group('A. 纯逻辑状态机', () {
    List<Map<String, dynamic>> schemas() => <Map<String, dynamic>>[
          for (final n in <String>[
            'query_memory',
            'message_search',
            'list_files',
            'delegate_agent',
          ])
            <String, dynamic>{
              'type': 'function',
              'function': <String, dynamic>{
                'name': n,
                'description': 'd',
                'parameters': <String, dynamic>{
                  'type': 'object',
                  'properties': <String, dynamic>{},
                },
              },
            },
        ];

    test('A1 无 permissions / 无 tools → 全量工具（但默认移除 delegate）', () {
      const spec = SubAgentSpec(id: 'a', name: 'A');
      final out = filterSubAgentTools(schemas(), spec);
      expect(out.length, 3);
      expect(out.map((s) => (s['function'] as Map)['name']).toSet(),
          <String>{'query_memory', 'message_search', 'list_files'});
    });

    test('A2 allowDelegate=true 才保留 delegate_agent', () {
      const spec = SubAgentSpec(id: 'a', name: 'A');
      final out = filterSubAgentTools(schemas(), spec, allowDelegate: true);
      expect(out.length, 4);
      expect(out.map((s) => (s['function'] as Map)['name']),
          contains('delegate_agent'));
    });

    test('A3 permissions 白名单 + 排除规则 + tools 声明三重收缩', () {
      const spec = SubAgentSpec(
        id: 'a',
        name: 'A',
        tools: <String>['query_memory', 'list_files'],
        permissions: <String>['query_memory', 'list_*', '-list_files'],
      );
      final out = filterSubAgentTools(schemas(), spec);
      expect(out.map((s) => (s['function'] as Map)['name']).toList(),
          <String>['query_memory']);
    });

    test('A4 tool_calls / tool 结果消息严格符合 OpenAI Chat 约定', () {
      final m = subAgentToolCallMessage(<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'sa_0_0',
          'name': 'query_memory',
          'args': <String, dynamic>{'query': 'x'},
        },
      ]);
      expect(m['role'], 'assistant');
      expect(m['content'], isNull);
      final tc = (m['tool_calls'] as List).single as Map;
      expect(tc['id'], 'sa_0_0');
      expect((tc['function'] as Map)['name'], 'query_memory');
      expect(jsonDecode((tc['function'] as Map)['arguments'] as String),
          <String, dynamic>{'query': 'x'});
      final r = subAgentToolResultMessage('sa_0_0', 'OK');
      expect(r['role'], 'tool');
      expect(r['tool_call_id'], 'sa_0_0');
      expect(r['content'], 'OK');
      expect(subAgentCallId(2, 3), 'sa_2_3');
    });

    test('A5 终止判定与 stop_reason 如实', () {
      expect(
          shouldContinueSubAgentLoop(
              round: 0, maxRounds: 4, toolCallCount: 1, cancelled: false),
          isTrue);
      expect(
          shouldContinueSubAgentLoop(
              round: 3, maxRounds: 4, toolCallCount: 1, cancelled: false),
          isFalse);
      expect(
          shouldContinueSubAgentLoop(
              round: 0, maxRounds: 4, toolCallCount: 0, cancelled: false),
          isFalse);
      expect(
          shouldContinueSubAgentLoop(
              round: 0, maxRounds: 4, toolCallCount: 1, cancelled: true),
          isFalse);
      expect(
          subAgentStopReason(
              cancelled: false,
              toolCallCount: 0,
              round: 1,
              maxRounds: 4,
              content: 'final'),
          'final_text');
      expect(
          subAgentStopReason(
              cancelled: true,
              toolCallCount: 1,
              round: 0,
              maxRounds: 4,
              content: ''),
          'cancelled');
      expect(
          subAgentStopReason(
              cancelled: false,
              toolCallCount: 1,
              round: 3,
              maxRounds: 4,
              content: ''),
          'max_rounds');
    });
  });

  group('B. 真 HTTP 多轮工具循环', () {
    late HttpServer server;
    late String base;
    final List<Map<String, dynamic>> requests = <Map<String, dynamic>>[];
    final List<Map<String, dynamic>> queue = <Map<String, dynamic>>[];
    bool alwaysTool = false;

    Map<String, dynamic> toolCall(String name, Map<String, dynamic> args) =>
        <String, dynamic>{
          'role': 'assistant',
          'content': '',
          'tool_calls': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'call_x',
              'type': 'function',
              'function': <String, dynamic>{
                'name': name,
                'arguments': jsonEncode(args),
              },
            },
          ],
        };

    Map<String, dynamic> text(String content) => <String, dynamic>{
          'role': 'assistant',
          'content': content,
        };

    setUp(() async {
      requests.clear();
      queue.clear();
      alwaysTool = false;
      server = await HttpServer.bind('127.0.0.1', 0);
      base = 'http://127.0.0.1:${server.port}/v1';
      server.listen((HttpRequest req) async {
        final raw = await utf8.decoder.bind(req).join();
        try {
          requests.add(jsonDecode(raw) as Map<String, dynamic>);
        } catch (_) {}
        final msg = queue.isNotEmpty
            ? queue.removeAt(0)
            : (alwaysTool
                ? toolCall('query_memory', <String, dynamic>{'query': 'x'})
                : text('SUB_AGENT_FINAL'));
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{'message': msg, 'finish_reason': 'stop'}
          ],
        }));
        await req.response.close();
      });
    });

    tearDown(() async => server.close(force: true));

    Store seedStore({
      List<String> tools = const <String>['query_memory', 'message_search'],
      List<String> permissions = const <String>[
        'query_memory',
        'message_search'
      ],
      bool withAgents = true,
    }) {
      final dir = Directory.systemTemp.createTempSync('agn-v1433-subagent-');
      addTearDown(() => dir.deleteSync(recursive: true));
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
      s.keys.add(<String, dynamic>{
        'kid': 'k1',
        'realKey': 'KEY_PLAINTEXT',
        'prov': 'P1',
        'status': 'available',
        'req': 0,
        'ok': 0,
        'fail': 0,
      });
      s.config['extras'] = <String, dynamic>{
        'v1428': <String, dynamic>{
          'sub_agents': withAgents
              ? <dynamic>[
                  <String, dynamic>{
                    'id': 'researcher',
                    'name': '研究员',
                    'description': '记忆检索与资料整理',
                    'tools': tools,
                    'permissions': permissions,
                    'maxDepth': 2,
                  },
                ]
              : <dynamic>[],
        },
      };
      return s;
    }

    Future<Map<String, dynamic>> delegate(Store s,
            {int depth = 0, bool Function()? cancelled}) =>
        LlmService(s).delegateToSubAgent(
          agentId: 'researcher',
          task: '整理记忆',
          depth: depth,
          isCancelled: cancelled,
        );

    test('B1 真两轮：tool_calls → 执行主循环工具 → 回灌 → 最终文本', () async {
      queue.add(toolCall('query_memory', <String, dynamic>{'query': 'x'}));
      queue.add(text('SUB_AGENT_FINAL'));
      final r = await delegate(seedStore());
      expect(r['ok'], true);
      expect(r['output'], 'SUB_AGENT_FINAL');
      expect(r['mode'], 'multi_round_tool_loop');
      expect(r['loop_rounds'], 2);
      expect(r['executed_tools'], contains('query_memory'));
      expect(r['tools_available'], greaterThan(0));
      expect(r['chain'], contains('researcher'));
      expect(requests.length, 2);
      // 第一轮请求必须带工具声明
      expect(requests.first['tools'], isA<List>());
      expect((requests.first['tools'] as List), isNotEmpty);
      // 第二轮请求必须回灌 assistant(tool_calls) + role:tool 结果
      final msgs = requests.last['messages'] as List;
      expect(msgs.any((m) => (m as Map)['role'] == 'tool'), isTrue);
      expect(
          msgs.any((m) =>
              (m as Map)['role'] == 'assistant' && m['tool_calls'] != null),
          isTrue);
      final toolMsg = msgs.firstWhere(
          (m) => (m as Map)['role'] == 'tool') as Map<String, dynamic>;
      expect(toolMsg['tool_call_id'], 'sa_0_0');
      expect(toolMsg['content'].toString(), isNotEmpty);
    });

    test('B2 取消 → 如实返回 cancelled，不发上游请求', () async {
      final r = await delegate(seedStore(), cancelled: () => true);
      expect(r['ok'], false);
      expect(r['cancelled'], true);
      expect(requests, isEmpty);
    });

    test('B3 权限裁剪：白名单外的工具不执行，结果如实回灌', () async {
      queue.add(toolCall('list_files', <String, dynamic>{'path': '.'}));
      queue.add(text('AFTER_DENY'));
      final r = await delegate(seedStore());
      expect(r['ok'], true);
      expect(r['output'], 'AFTER_DENY');
      expect(r['executed_tools'], isNot(contains('list_files')));
      final msgs = requests.last['messages'] as List;
      final toolMsg = msgs.firstWhere(
          (m) => (m as Map)['role'] == 'tool') as Map<String, dynamic>;
      expect(toolMsg['content'].toString(), contains('权限裁剪'));
    });

    test('B4 达到轮次上限仍有工具调用 → 如实失败，不伪造完成', () async {
      alwaysTool = true;
      final r = await delegate(seedStore());
      expect(r['ok'], false);
      expect(r['error'].toString(), contains('最大工具轮数'));
      expect(r['stop_reason'], 'max_rounds');
      expect(requests.length, greaterThan(1));
    });

    test('B5 深度超限 / 无注册子 Agent 一律如实拒绝', () async {
      final tooDeep = await delegate(seedStore(), depth: 5);
      expect(tooDeep['ok'], false);
      expect(tooDeep['error'].toString(), contains('深度'));
      expect(requests, isEmpty);
      final none = await delegate(seedStore(withAgents: false));
      expect(none['ok'], false);
      expect(none['error'].toString(), contains('尚未注册'));
    });

    test('B6 上游失败（非 200）如实返回，不伪造子 Agent 输出', () async {
      // 用无可用 Key 的 store 触发上游不可达之外的失败路径：清空模型。
      final s = seedStore();
      s.models.clear();
      final r = await delegate(s);
      expect(r['ok'], false);
      expect(r['error'].toString(), contains('上游补全失败'));
      expect(requests, isEmpty);
    });
  });
}

/// v1.4.28 P2-3「子 Agent / A2A / 任务委派」纯函数层回归：
/// SubAgentSpec 解析 / A2A Agent Card / 工具权限 / 委派校验 / 消息隔离 /
/// 确定性规划 / 结果归并。
/// 全部为纯逻辑测试，不依赖网络、不写文件、不触碰既有业务代码。
library;

import 'dart:convert';

import 'package:test/test.dart';
import 'package:agn_server/sub_agent.dart';

SubAgentSpec _spec({
  String id = 'a',
  String name = 'A',
  String description = '',
  String system = '',
  List<String> tools = const <String>[],
  int maxDepth = kDefaultMaxDepth,
  int timeoutMs = kDefaultTimeoutMs,
  List<String> permissions = const <String>[],
}) =>
    SubAgentSpec(
      id: id,
      name: name,
      description: description,
      system: system,
      tools: tools,
      maxDepth: maxDepth,
      timeoutMs: timeoutMs,
      permissions: permissions,
    );

void main() {
  group('SubAgentSpec.fromJson / toJson', () {
    test('全字段正常解析', () {
      final s = SubAgentSpec.fromJson(<String, dynamic>{
        'id': 'researcher',
        'name': '检索',
        'description': '搜索与资料收集',
        'system': '你是一个检索助手',
        'tools': <String>['search', 'fetch'],
        'maxDepth': 5,
        'timeoutMs': 12000,
        'permissions': <String>['search', 'fetch'],
      });
      expect(s.id, 'researcher');
      expect(s.name, '检索');
      expect(s.description, '搜索与资料收集');
      expect(s.system, '你是一个检索助手');
      expect(s.tools, <String>['search', 'fetch']);
      expect(s.maxDepth, 5);
      expect(s.timeoutMs, 12000);
      expect(s.permissions, <String>['search', 'fetch']);
    });

    test('缺省值安全（空 Map 不抛异常）', () {
      final s = SubAgentSpec.fromJson(<String, dynamic>{});
      expect(s.id, '');
      expect(s.name, '');
      expect(s.description, '');
      expect(s.system, '');
      expect(s.tools, isEmpty);
      expect(s.maxDepth, kDefaultMaxDepth);
      expect(s.timeoutMs, kDefaultTimeoutMs);
      expect(s.permissions, isEmpty);
    });

    test('错类型字段安全回落，不抛异常', () {
      final s = SubAgentSpec.fromJson(<String, dynamic>{
        'id': 42,
        'name': true,
        'system': <String, dynamic>{'x': 1},
        'tools': 'search',
        'maxDepth': 'oops',
        'timeoutMs': <int>[1, 2],
        'permissions': <dynamic>['a', null, 7],
      });
      expect(s.id, '42');
      expect(s.name, 'true');
      expect(s.system, isA<String>());
      expect(s.tools, <String>['search']);
      expect(s.maxDepth, kDefaultMaxDepth);
      expect(s.timeoutMs, kDefaultTimeoutMs);
      expect(s.permissions, <String>['a', '7']);
    });

    test('toJson → fromJson 无损 round-trip', () {
      final s = _spec(
        id: 'r',
        name: '检索',
        description: 'd',
        system: 'sys',
        tools: <String>['search'],
        maxDepth: 4,
        timeoutMs: 9000,
        permissions: <String>['search'],
      );
      final j = s.toJson();
      expect(j['id'], 'r');
      expect(j['maxDepth'], 4);
      expect(j['timeoutMs'], 9000);
      final back = SubAgentSpec.fromJson(j);
      expect(jsonEncode(back.toJson()), jsonEncode(j));
    });

    test('toJson 的列表为可变副本，不泄漏内部引用', () {
      final s = _spec(tools: <String>['x'], permissions: <String>['p']);
      final j = s.toJson();
      (j['tools'] as List).add('y');
      (j['permissions'] as List).add('q');
      expect(s.tools, <String>['x']);
      expect(s.permissions, <String>['p']);
    });
  });

  group('parseSubAgentSpec', () {
    test('接受 Map', () {
      expect(parseSubAgentSpec(<String, dynamic>{'id': 'a', 'name': 'A'})?.id,
          'a');
    });

    test('接受合法对象 JSON 字符串', () {
      final s = parseSubAgentSpec('{"id":"b","name":"B","maxDepth":7}');
      expect(s, isNotNull);
      expect(s!.id, 'b');
      expect(s.maxDepth, 7);
    });

    test('非法 JSON 字符串返回 null', () {
      expect(parseSubAgentSpec('{ oops'), isNull);
      expect(parseSubAgentSpec(''), isNull);
    });

    test('非对象 JSON（数组 / 数字 / null / 字符串）返回 null', () {
      expect(parseSubAgentSpec('[1,2]'), isNull);
      expect(parseSubAgentSpec('42'), isNull);
      expect(parseSubAgentSpec('null'), isNull);
      expect(parseSubAgentSpec('"hello"'), isNull);
    });

    test('id / name 均为空的空壳返回 null', () {
      expect(parseSubAgentSpec(<String, dynamic>{}), isNull);
      expect(parseSubAgentSpec(<String, dynamic>{'description': 'x'}), isNull);
    });

    test('错类型（null / 数字 / 数组 / bool）返回 null', () {
      expect(parseSubAgentSpec(null), isNull);
      expect(parseSubAgentSpec(42), isNull);
      expect(parseSubAgentSpec(<int>[1]), isNull);
      expect(parseSubAgentSpec(true), isNull);
    });

    test('传入 SubAgentSpec 实例原样返回', () {
      final s = _spec();
      expect(identical(parseSubAgentSpec(s), s), isTrue);
    });

    test('snake_case / 别名键解析', () {
      final s = parseSubAgentSpec(<String, dynamic>{
        'id': 'c',
        'max_depth': 9,
        'timeout_ms': 1500,
        'system_prompt': 'sp',
        'perms': <String>['read'],
      });
      expect(s, isNotNull);
      expect(s!.maxDepth, 9);
      expect(s.timeoutMs, 1500);
      expect(s.system, 'sp');
      expect(s.permissions, <String>['read']);
    });
  });

  group('a2aAgentCard', () {
    test('结构含 name / description / version / capabilities / skills', () {
      final card = a2aAgentCard(
        name: 'AGN',
        description: '主 Agent',
        agents: <SubAgentSpec>[_spec(id: 'r')],
      );
      expect(card['name'], 'AGN');
      expect(card['description'], '主 Agent');
      // 具体版本随每版推进；此处校验 1.4.x 系列格式（精确值由冒烟按版校验）。
      expect(card['version'], matches(RegExp(r'^1\.4\.\d+$')));
      expect(card['capabilities'], isA<Map<String, dynamic>>());
      expect(card['skills'], isA<List>());
    });

    test('skills 来自 agents，字段透传', () {
      final card = a2aAgentCard(
        name: 'n',
        description: 'd',
        agents: <SubAgentSpec>[
          _spec(id: 'a', name: 'A', tools: <String>['search']),
          _spec(id: 'b', name: 'B'),
        ],
      );
      final skills = card['skills'] as List;
      expect(skills.length, 2);
      expect((skills[0] as Map)['id'], 'a');
      expect((skills[1] as Map)['name'], 'B');
      expect((skills[0] as Map)['tags'], <String>['search']);
      expect((skills[0] as Map).containsKey('url'), isFalse);
    });

    test('不伪造 URL / endpoint', () {
      final card = a2aAgentCard(
        name: 'AGN',
        description: '主 Agent',
        agents: <SubAgentSpec>[_spec(id: 'r')],
      );
      final dump = jsonEncode(card).toLowerCase();
      expect(dump.contains('http://'), isFalse);
      expect(dump.contains('https://'), isFalse);
      expect(dump.contains('"url"'), isFalse);
      expect(dump.contains('"endpoint"'), isFalse);
    });

    test('capabilities 如实标注，不虚报流式 / 推送', () {
      final card = a2aAgentCard(
        name: 'n',
        description: 'd',
        agents: <SubAgentSpec>[],
      );
      final caps = card['capabilities'] as Map;
      expect(caps['streaming'], isFalse);
      expect(caps['pushNotifications'], isFalse);
      expect(caps['stateTransitionHistory'], isFalse);
      expect(caps['delegation'], isTrue);
    });

    test('自定义 version 生效', () {
      expect(
          a2aAgentCard(
              name: 'n',
              description: 'd',
              agents: <SubAgentSpec>[],
              version: '9.9.9')['version'],
          '9.9.9');
    });

    test('空 agents → skills 为空列表', () {
      final card = a2aAgentCard(
          name: 'n', description: 'd', agents: <SubAgentSpec>[]);
      expect((card['skills'] as List).isEmpty, isTrue);
    });
  });

  group('isToolAllowed 权限', () {
    test('permissions 为空 = 全部允许', () {
      final s = _spec(permissions: <String>[]);
      expect(isToolAllowed(s, 'anything'), isTrue);
      expect(isToolAllowed(s, 'run_command'), isTrue);
    });

    test("'*' 通配 = 全部允许", () {
      final s = _spec(permissions: <String>['*']);
      expect(isToolAllowed(s, 'search'), isTrue);
      expect(isToolAllowed(s, 'run_command'), isTrue);
    });

    test('显式白名单仅允许列出的工具', () {
      final s = _spec(permissions: <String>['search', 'fetch']);
      expect(isToolAllowed(s, 'search'), isTrue);
      expect(isToolAllowed(s, 'fetch'), isTrue);
      expect(isToolAllowed(s, 'run_command'), isFalse);
    });

    test('-toolName 排除语法优先于 *', () {
      final s = _spec(
          permissions: <String>['*', '-run_command', '-delete_file']);
      expect(isToolAllowed(s, 'run_command'), isFalse);
      expect(isToolAllowed(s, 'delete_file'), isFalse);
      expect(isToolAllowed(s, 'search'), isTrue);
    });

    test('glob 通配 read_* / *_info', () {
      final s = _spec(permissions: <String>['read_*', '*_info']);
      expect(isToolAllowed(s, 'read_file'), isTrue);
      expect(isToolAllowed(s, 'read_config'), isTrue);
      expect(isToolAllowed(s, 'time_info'), isTrue);
      expect(isToolAllowed(s, 'write_file'), isFalse);
    });

    test('排除规则支持 glob 且与白名单混合', () {
      final s = _spec(permissions: <String>['*', '-write_*']);
      expect(isToolAllowed(s, 'write_file'), isFalse);
      expect(isToolAllowed(s, 'read_file'), isTrue);
    });

    test('空规则 / 未知工具不抛异常', () {
      final s = _spec(permissions: <String>['', '  ', 'search']);
      expect(() => isToolAllowed(s, 'x'), returnsNormally);
      expect(isToolAllowed(s, 'x'), isFalse);
      expect(isToolAllowed(s, 'search'), isTrue);
    });
  });

  group('validateDelegation 防递归', () {
    test('合法委派通过，返回 ok / reason', () {
      final r = validateDelegation(
        parentId: 'root',
        childId: 'a',
        depth: 1,
        maxDepth: 5,
        chain: <String>['root'],
      );
      expect(r['ok'], isTrue);
      expect(r['reason'], isA<String>());
    });

    test('depth > maxDepth 阻止', () {
      final r = validateDelegation(
        parentId: 'root',
        childId: 'a',
        depth: 6,
        maxDepth: 5,
        chain: <String>[],
      );
      expect(r['ok'], isFalse);
      expect(r['reason'], contains('深度'));
    });

    test('边界 depth == maxDepth 允许', () {
      expect(
          validateDelegation(
              parentId: 'r',
              childId: 'a',
              depth: 5,
              maxDepth: 5,
              chain: <String>[])['ok'],
          isTrue);
    });

    test('循环委派（chain 含 childId）阻止', () {
      final r = validateDelegation(
        parentId: 'a',
        childId: 'b',
        depth: 2,
        maxDepth: 5,
        chain: <String>['root', 'a', 'b'],
      );
      expect(r['ok'], isFalse);
      expect(r['reason'], contains('循环'));
    });

    test('自委派（parentId == childId）阻止', () {
      final r = validateDelegation(
        parentId: 'a',
        childId: 'a',
        depth: 1,
        maxDepth: 5,
        chain: <String>[],
      );
      expect(r['ok'], isFalse);
      expect(r['reason'], contains('自委派'));
    });

    test('chain 长度超过上限阻止', () {
      final chain = List<String>.generate(
          kMaxDelegationChain + 1, (i) => 'n$i');
      final r = validateDelegation(
        parentId: 'root',
        childId: 'fresh',
        depth: 1,
        maxDepth: 100,
        chain: chain,
      );
      expect(r['ok'], isFalse);
      expect(r['reason'], contains('链'));
    });

    test('空 id 阻止', () {
      expect(
          validateDelegation(
              parentId: '',
              childId: 'a',
              depth: 1,
              maxDepth: 5,
              chain: <String>[])['ok'],
          isFalse);
    });

    test('返回结构恒含 bool ok 与非空 String reason', () {
      final cases = <Map<String, dynamic>>[
        validateDelegation(
            parentId: 'a',
            childId: 'b',
            depth: 1,
            maxDepth: 3,
            chain: <String>[]),
        validateDelegation(
            parentId: 'a',
            childId: 'a',
            depth: 1,
            maxDepth: 3,
            chain: <String>[]),
        validateDelegation(
            parentId: 'a',
            childId: 'b',
            depth: 9,
            maxDepth: 3,
            chain: <String>[]),
      ];
      for (final r in cases) {
        expect(r.containsKey('ok'), isTrue);
        expect(r.containsKey('reason'), isTrue);
        expect(r['ok'], isA<bool>());
        expect(r['reason'], isA<String>());
        expect((r['reason'] as String).isNotEmpty, isTrue);
      }
    });
  });

  group('buildDelegationMessages 消息隔离', () {
    test('返回 role/content 结构（system + user）', () {
      final msgs = buildDelegationMessages(
          task: '写一段代码', spec: _spec(system: '你是编码助手'));
      expect(msgs, isA<List<Map<String, dynamic>>>());
      expect(msgs.length, 2);
      expect(msgs[0]['role'], 'system');
      expect(msgs[1]['role'], 'user');
      expect(
          msgs.every((m) =>
              m.containsKey('role') && m.containsKey('content')),
          isTrue);
      expect(msgs[1]['content'], '写一段代码');
    });

    test('system 含 spec.system', () {
      final msgs = buildDelegationMessages(
          task: 't', spec: _spec(system: '你是编码助手'));
      expect(msgs[0]['content'], contains('你是编码助手'));
    });

    test('父 history 不泄漏，且不注入任何 history 条目', () {
      const secret = 'PARENT_SECRET_DO_NOT_LEAK_9527';
      final msgs = buildDelegationMessages(
        task: 't',
        spec: _spec(system: 'sys'),
        history: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': secret},
          <String, dynamic>{'role': 'assistant', 'content': '父 Agent 内部推理'},
          <String, dynamic>{'role': 'system', 'content': '父系统提示词'},
        ],
      );
      final dump = jsonEncode(msgs);
      expect(dump.contains(secret), isFalse);
      expect(dump.contains('父 Agent 内部推理'), isFalse);
      expect(dump.contains('父系统提示词'), isFalse);
      expect(msgs.length, 2, reason: 'history 条目不应被拼进消息列表');
    });

    test('context 摘要注入 system 且被截断', () {
      final long = '上下文' * 300;
      final msgs = buildDelegationMessages(
          task: 't', spec: _spec(), context: long);
      final sys = msgs[0]['content'] as String;
      expect(sys, contains('上下文摘要'));
      expect(sys, contains('上下文'));
      expect(sys.length, lessThan(long.length));
      expect(sys.endsWith('…'), isTrue);
    });

    test('无 context 时 system 不含摘要标记', () {
      final sys = buildDelegationMessages(task: 't', spec: _spec())[0]
          ['content'] as String;
      expect(sys.contains('上下文摘要'), isFalse);
    });
  });

  group('planDelegation 确定性规划', () {
    final agents = <SubAgentSpec>[
      _spec(id: 'researcher', name: '检索', description: '搜索与资料收集'),
      _spec(id: 'coder', name: '编码', description: '写代码与重构'),
      _spec(id: 'writer', name: '写作', description: '撰写文档与报告'),
    ];

    test('中文关键词「搜索资料」命中 researcher', () {
      expect(planDelegation('帮我搜索一些资料', agents), 'researcher');
    });

    test('中文关键词「重构代码」命中 coder', () {
      expect(planDelegation('重构这段代码', agents), 'coder');
    });

    test('英文关键词命中 coder', () {
      final en = <SubAgentSpec>[
        _spec(id: 'coder', name: 'coder', description: 'write and refactor code'),
        _spec(id: 'writer', name: 'writer', description: 'write documentation'),
      ];
      expect(planDelegation('please refactor the code', en), 'coder');
    });

    test('无匹配返回 null', () {
      expect(planDelegation('随便聊聊天气', agents), isNull);
      expect(planDelegation('完全不相关的量子纠缠', agents), isNull);
    });

    test('纯确定性：多次调用结果一致', () {
      final picks = <String?>[];
      for (var i = 0; i < 6; i++) {
        picks.add(planDelegation('帮我搜索一些资料', agents));
      }
      expect(picks.toSet().length, 1);
      expect(picks.first, 'researcher');
    });

    test('平票取列表中靠前者', () {
      final tie = <SubAgentSpec>[
        _spec(id: 'first', name: '甲', description: '搜索资料'),
        _spec(id: 'second', name: '乙', description: '搜索资料'),
      ];
      expect(planDelegation('搜索资料', tie), 'first');
    });

    test('空 agents / 空 task 返回 null', () {
      expect(planDelegation('搜索', <SubAgentSpec>[]), isNull);
      expect(planDelegation('', agents), isNull);
    });
  });

  group('mergeDelegationResult 归并', () {
    test('统一结构含全部键', () {
      final r = mergeDelegationResult(
          agentId: 'a', task: 't', ok: true, output: 'done');
      expect(r['agentId'], 'a');
      expect(r['task'], 't');
      expect(r['ok'], isTrue);
      expect(r['output'], 'done');
      expect(r['elapsedMs'], 0);
      expect(r['summary'], isA<String>());
      expect(r.keys.toSet(), <String>{
        'agentId',
        'task',
        'ok',
        'output',
        'elapsedMs',
        'summary',
      });
    });

    test('summary 截断到 500 字符且 output 原样保留', () {
      final long = 'x' * 1200;
      final r = mergeDelegationResult(
        agentId: 'a',
        task: 't',
        ok: false,
        output: long,
        elapsedMs: 42,
      );
      expect((r['summary'] as String).length,
          lessThanOrEqualTo(kSummaryMaxChars));
      expect(r['summary'], isNot(equals(long)));
      expect((r['summary'] as String).endsWith('…'), isTrue);
      expect(r['output'], long);
      expect(r['ok'], isFalse);
      expect(r['elapsedMs'], 42);
    });

    test('短 output 的 summary 等于 output 本身', () {
      final r = mergeDelegationResult(
          agentId: 'a', task: 't', ok: true, output: '短输出');
      expect(r['summary'], '短输出');
    });

    test('边界：长度恰好 500 不追加省略号', () {
      final exact = 'y' * kSummaryMaxChars;
      final r = mergeDelegationResult(
          agentId: 'a', task: 't', ok: true, output: exact);
      expect(r['summary'], exact);
      expect((r['summary'] as String).length, kSummaryMaxChars);
    });
  });
}

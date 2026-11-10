/// v1.4.27「假 ✅ 清零」后端纯函数层回归：
/// advancedToolSchemas 结构 / runAdvancedTool 全分支与错误兜底 /
/// renderPendingNotifications / parseModelsDevSnapshot / shouldRefreshSnapshot。
/// 全部为纯逻辑测试，不依赖网络、不写文件、不触碰既有业务代码。
library;

import 'dart:convert';

import 'package:test/test.dart';
import 'package:agn_server/agent_tools.dart';

const List<String> kExpectedTools = <String>[
  'deep_research',
  'cite_text',
  'memory_candidates',
  'consolidate_memories',
  'chunk_document',
  'render_chart',
  'calendar_info',
  'ask_user_card',
  'share_provider_config',
  'project_template',
  'git_status_hint',
  'mode_injection',
  'time_info',
];

/// 记录每个闭包是否被调用；可按需让指定闭包抛异常以验证兜底。
class _Deps {
  final List<String> calls = <String>[];
  final Set<String> throwing = <String>{};

  void _hit(String name) {
    calls.add(name);
    if (throwing.contains(name)) throw StateError('$name blew up');
  }

  String run(String name, Map<String, dynamic> args) => runAdvancedTool(
        name,
        args,
        deepSearch: (String q, int r) {
          _hit('deepSearch');
          return <Map<String, dynamic>>[
            <String, dynamic>{'title': 'T', 'url': 'u', 'snippet': 's'},
          ];
        },
        mergeRounds: (List<List<Map<String, dynamic>>> rounds, int max) {
          _hit('mergeRounds');
          return <Map<String, dynamic>>[
            <String, dynamic>{
              'title': 'T',
              'url': 'u',
              'snippet': 's',
              'citation': 1,
            },
          ];
        },
        formatCites: (List<Map<String, dynamic>> hits) {
          _hit('formatCites');
          return '[1] T — u\ns';
        },
        chart: (String text, List<Map<String, dynamic>> data) {
          _hit('chart');
          return '| label | value |\n| --- | --- |\n| a | 1 |';
        },
        askUser: (String q, List<String> options) {
          _hit('askUser');
          return '【请用户选择】$q';
        },
        share: (Map<String, dynamic> cfg) {
          _hit('share');
          return <String, dynamic>{'text': 'AGNCFG1:abc'};
        },
        chunk: (String text, int chunkChars, int overlap) {
          _hit('chunk');
          return <Map<String, dynamic>>[
            <String, dynamic>{'index': 0, 'text': text, 'chars': text.length},
          ];
        },
        memoryCandidates: (String conversation, int maxCandidates) {
          _hit('memoryCandidates');
          return <String>['记住 A', '我叫 B'];
        },
        consolidate: (List<Map<String, dynamic>> items) {
          _hit('consolidate');
          return <String, dynamic>{
            'merged': <Map<String, dynamic>>[],
            'removed': 0,
          };
        },
      );
}

List<Map<String, dynamic>> _schemas() => advancedToolSchemas();

Map<String, dynamic> _fn(Map<String, dynamic> schema) =>
    schema['function'] as Map<String, dynamic>;

String _name(Map<String, dynamic> schema) => _fn(schema)['name'] as String;

void main() {
  group('advancedToolSchemas 结构', () {
    test('至少 13 个工具且覆盖全部期望名字', () {
      final schemas = _schemas();
      expect(schemas.length, greaterThanOrEqualTo(13));
      final names = schemas.map(_name).toSet();
      for (final t in kExpectedTools) {
        expect(names.contains(t), isTrue, reason: '缺少工具 $t');
      }
    });

    test('每个元素为 OpenAI function 嵌套格式', () {
      for (final s in _schemas()) {
        expect(s['type'], 'function');
        expect(s['function'], isA<Map<String, dynamic>>());
      }
    });

    test('每个 function 必带 name / description / parameters', () {
      for (final s in _schemas()) {
        final f = _fn(s);
        expect(f['name'], isA<String>());
        expect((f['name'] as String).trim().isNotEmpty, isTrue);
        expect(f['description'], isA<String>());
        expect((f['description'] as String).trim().isNotEmpty, isTrue);
        expect(f['parameters'], isA<Map<String, dynamic>>());
      }
    });

    test('工具名不重复', () {
      final names = _schemas().map(_name).toList();
      expect(names.toSet().length, names.length);
    });

    test('描述均为中文（含 CJK 字符）', () {
      final cjk = RegExp(r'[\u4e00-\u9fff]');
      for (final s in _schemas()) {
        expect(cjk.hasMatch(_fn(s)['description'] as String), isTrue,
            reason: '${_name(s)} 描述非中文');
      }
    });

    test('parameters 为 object 且 properties 是 Map', () {
      for (final s in _schemas()) {
        final p = _fn(s)['parameters'] as Map<String, dynamic>;
        expect(p['type'], 'object');
        expect(p['properties'], isA<Map<String, dynamic>>());
      }
    });

    test('schema 的 required 与 runAdvancedTool 缺参校验一致', () {
      final deps = _Deps();
      for (final s in _schemas()) {
        final f = _fn(s);
        final req = (f['parameters'] as Map<String, dynamic>)['required'];
        final name = _name(s);
        if (req is List && req.isNotEmpty) {
          for (final k in req) {
            final out = deps.run(name, <String, dynamic>{});
            expect(out.contains('缺少参数'), isTrue,
                reason: '$name 声明了 required $k 但空 args 未报错');
          }
          // 补齐必需参数后不应再报「缺少参数」
          final filled = <String, dynamic>{
            for (final k in req) k: 'x',
          };
          // 列表类型参数用单元素列表，避免 _asMapList 丢弃
          filled['hits'] = <Map<String, dynamic>>[
            <String, dynamic>{'title': 'a'}
          ];
          filled['items'] = <Map<String, dynamic>>[
            <String, dynamic>{'title': 'a'}
          ];
          filled['data'] = <Map<String, dynamic>>[
            <String, dynamic>{'label': 'a'}
          ];
          filled['options'] = <String>['a'];
          filled['config'] = <String, dynamic>{'name': 'x'};
          final ok = deps.run(name, filled);
          expect(ok.contains('缺少参数'), isFalse,
              reason: '$name 补齐参数后仍报缺参');
        }
      }
    });
  });

  group('runAdvancedTool 每个工具分支', () {
    test('deep_research 真实调用三闭包并返回引用文本', () {
      final d = _Deps();
      final out = d.run('deep_research', <String, dynamic>{
        'query': 'Flutter 状态管理',
        'rounds': 4,
        'max_results': 8,
      });
      expect(d.calls, containsAllInOrder(<String>[
        'deepSearch',
        'mergeRounds',
        'formatCites',
      ]));
      expect(out, contains('[1]'));
    });

    test('cite_text 调用 formatCites', () {
      final d = _Deps();
      final out = d.run('cite_text', <String, dynamic>{
        'hits': <Map<String, dynamic>>[
          <String, dynamic>{'title': 'A', 'citation': 1}
        ],
      });
      expect(d.calls, contains('formatCites'));
      expect(out, contains('[1]'));
    });

    test('memory_candidates 调用闭包并编号输出', () {
      final d = _Deps();
      final out = d.run('memory_candidates', <String, dynamic>{
        'conversation': '请记住我喜欢 Dart。',
        'max_candidates': 3,
      });
      expect(d.calls, contains('memoryCandidates'));
      expect(out, contains('1. 记住 A'));
      expect(out, contains('2. 我叫 B'));
    });

    test('consolidate_memories 返回 JSON 合并结果', () {
      final d = _Deps();
      final out = d.run('consolidate_memories', <String, dynamic>{
        'items': <Map<String, dynamic>>[
          <String, dynamic>{'title': 'a', 'content': 'x'}
        ],
      });
      expect(d.calls, contains('consolidate'));
      expect(jsonDecode(out), isA<Map<String, dynamic>>());
    });

    test('chunk_document 返回块数量与内容', () {
      final d = _Deps();
      final out = d.run('chunk_document', <String, dynamic>{
        'text': 'abcdef',
        'chunk_chars': 3,
        'overlap': 1,
      });
      expect(d.calls, contains('chunk'));
      final m = jsonDecode(out) as Map<String, dynamic>;
      expect(m['count'], 1);
    });

    test('render_chart 默认 table 并调用 chart 闭包', () {
      final d = _Deps();
      final out = d.run('render_chart', <String, dynamic>{
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1}
        ],
      });
      expect(d.calls, contains('chart'));
      expect(out, contains('| label |'));
    });

    test('calendar_info 复用 research_kit 真实返回日期信息', () {
      final out = _Deps().run('calendar_info', <String, dynamic>{});
      final m = jsonDecode(out) as Map<String, dynamic>;
      expect(m.containsKey('date'), isTrue);
      expect(m.containsKey('weekday'), isTrue);
      expect(RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(m['date'] as String),
          isTrue);
    });

    test('ask_user_card 调用 askUser 闭包', () {
      final d = _Deps();
      final out = d.run('ask_user_card', <String, dynamic>{
        'question': '选哪个？',
        'options': <String>['A', 'B'],
      });
      expect(d.calls, contains('askUser'));
      expect(out, contains('选哪个？'));
    });

    test('share_provider_config 调用 share 闭包', () {
      final d = _Deps();
      final out = d.run('share_provider_config', <String, dynamic>{
        'config': <String, dynamic>{'name': 'p', 'base': 'https://x'},
      });
      expect(d.calls, contains('share'));
      expect(out, contains('AGNCFG1:abc'));
    });

    test('project_template 复用 research_kit 真实模板', () {
      final out = _Deps().run('project_template', <String, dynamic>{
        'template': 'flutter',
      });
      final m = jsonDecode(out) as Map<String, dynamic>;
      expect(m['files'], isA<Map<String, dynamic>>());
      expect((m['files'] as Map).containsKey('pubspec.yaml'), isTrue);
    });

    test('git_status_hint 复用 research_kit 真实统计', () {
      final out = _Deps().run('git_status_hint', <String, dynamic>{
        'raw': '## main...origin/main\n M a.dart\n?? b.dart',
      });
      expect(out, contains('分支：main'));
      expect(out, contains('修改 1 处'));
      expect(out, contains('未跟踪 1 处'));
    });

    test('mode_injection 复用 research_kit 真实注入', () {
      final out = _Deps().run('mode_injection', <String, dynamic>{
        'mode': 'dev',
        'config': <String, dynamic>{
          'modes': <String, dynamic>{'dev': '注入内容'},
        },
      });
      expect(out, '注入内容');
    });

    test('time_info 复用 research_kit 真实时间行', () {
      final out = _Deps().run('time_info', <String, dynamic>{});
      expect(out, contains('现在是'));
      expect(out, contains('季度'));
    });
  });

  group('runAdvancedTool 错误与兜底', () {
    test('未知工具返回明确错误且不调用任何闭包', () {
      final d = _Deps();
      final out = d.run('no_such_tool', <String, dynamic>{});
      expect(out, contains('未知工具'));
      expect(out, contains('no_such_tool'));
      expect(d.calls, isEmpty);
    });

    test('缺少 query 返回明确错误', () {
      final d = _Deps();
      expect(d.run('deep_research', <String, dynamic>{}),
          contains('缺少参数「query」'));
      expect(d.calls, isEmpty);
    });

    test('各工具缺关键参数均报缺参（不抛异常）', () {
      final d = _Deps();
      const cases = <String, String>{
        'cite_text': 'hits',
        'memory_candidates': 'conversation',
        'consolidate_memories': 'items',
        'chunk_document': 'text',
        'render_chart': 'data',
        'ask_user_card': 'question',
        'share_provider_config': 'config',
        'project_template': 'template',
        'git_status_hint': 'raw',
        'mode_injection': 'mode',
      };
      for (final e in cases.entries) {
        expect(() => d.run(e.key, <String, dynamic>{}), returnsNormally);
        expect(d.run(e.key, <String, dynamic>{}),
            contains('缺少参数「${e.value}」'),
            reason: '${e.key} 未报缺参');
      }
    });

    test('空字符串 / 空列表视为缺参', () {
      final d = _Deps();
      expect(d.run('deep_research', <String, dynamic>{'query': '   '}),
          contains('缺少参数'));
      expect(
          d.run('consolidate_memories', <String, dynamic>{
            'items': <Map<String, dynamic>>[],
          }),
          contains('缺少参数'));
    });

    test('任一闭包抛异常都兜底为错误文本，不向外抛', () {
      const all = <String>[
        'deepSearch',
        'mergeRounds',
        'formatCites',
        'chart',
        'askUser',
        'share',
        'chunk',
        'memoryCandidates',
        'consolidate',
      ];
      const trigger = <String, Map<String, dynamic>>{
        'deepSearch': <String, dynamic>{'query': 'q'},
        'mergeRounds': <String, dynamic>{'query': 'q'},
        'formatCites': <String, dynamic>{'query': 'q'},
        'chart': <String, dynamic>{
          'data': <Map<String, dynamic>>[<String, dynamic>{'label': 'a'}],
        },
        'askUser': <String, dynamic>{'question': 'q'},
        'share': <String, dynamic>{
          'config': <String, dynamic>{'name': 'x'},
        },
        'chunk': <String, dynamic>{'text': 'abc'},
        'memoryCandidates': <String, dynamic>{'conversation': '记住 x'},
        'consolidate': <String, dynamic>{
          'items': <Map<String, dynamic>>[<String, dynamic>{'title': 'a'}],
        },
      };
      String toolFor(String call) {
        switch (call) {
          case 'deepSearch':
          case 'mergeRounds':
          case 'formatCites':
            return 'deep_research';
          case 'chart':
            return 'render_chart';
          case 'askUser':
            return 'ask_user_card';
          case 'share':
            return 'share_provider_config';
          case 'chunk':
            return 'chunk_document';
          case 'memoryCandidates':
            return 'memory_candidates';
          default:
            return 'consolidate_memories';
        }
      }

      for (final call in all) {
        final d = _Deps()..throwing.add(call);
        late String out;
        expect(() => out = d.run(toolFor(call), trigger[call]!),
            returnsNormally, reason: '$call 抛异常未被兜底');
        expect(out, contains('执行失败'), reason: '$call 未返回错误文本');
        expect(out, contains('blew up'), reason: '$call 丢失原始错误信息');
      }
    });

    test('参数类型异常容错，不抛异常', () {
      final d = _Deps();
      expect(
          () => d.run('cite_text', <String, dynamic>{'hits': 'not-a-list'}),
          returnsNormally);
      expect(
          () => d.run('consolidate_memories', <String, dynamic>{'items': 42}),
          returnsNormally);
      expect(
          () => d.run('ask_user_card', <String, dynamic>{
                'question': 'q',
                'options': 'oops',
              }),
          returnsNormally);
      expect(
          () => d.run('share_provider_config', <String, dynamic>{
                'config': ['a'],
              }),
          returnsNormally);
    });

    test('所有工具用空 args 均不崩溃', () {
      final d = _Deps();
      for (final t in kExpectedTools) {
        expect(() => d.run(t, <String, dynamic>{}), returnsNormally,
            reason: '$t 空 args 抛异常');
      }
    });
  });

  group('renderPendingNotifications', () {
    test('空列表返回空串', () {
      expect(renderPendingNotifications(<Map<String, dynamic>>[]), '');
    });

    test('单条通知含标题与正文', () {
      final out = renderPendingNotifications(<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'bg-1',
          'tool': 'build',
          'state': 'done',
          'output': 'ok',
          'title': '后台任务 build 已结束',
          'body': '状态：done，输出：ok',
        },
      ]);
      expect(out, contains('系统注入'));
      expect(out, contains('后台任务 build 已结束'));
      expect(out, contains('状态：done，输出：ok'));
    });

    test('多条按顺序列出', () {
      final out = renderPendingNotifications(<Map<String, dynamic>>[
        <String, dynamic>{'tool': 'a', 'state': 'done', 'output': 'x'},
        <String, dynamic>{'tool': 'b', 'state': 'failed', 'output': 'y'},
      ]);
      expect(out.indexOf('1. '), lessThan(out.indexOf('2. ')));
      expect(out, contains('状态：done，输出：x'));
      expect(out, contains('状态：failed，输出：y'));
    });

    test('maxItems 截断并注明剩余条数', () {
      final pending = <Map<String, dynamic>>[
        for (var i = 0; i < 7; i++)
          <String, dynamic>{'tool': 't$i', 'state': 'done', 'output': ''},
      ];
      final out = renderPendingNotifications(pending, maxItems: 2);
      expect(out, contains('另有 5 条通知未展示'));
      expect(out, contains('t0'));
      expect(out, contains('t1'));
      expect(out.contains('t2'), isFalse);
    });

    test('字段缺失如实标注「未知」，不编造', () {
      final out = renderPendingNotifications(<Map<String, dynamic>>[
        <String, dynamic>{},
      ]);
      expect(out, contains('未知工具'));
      expect(out, contains('未知'));
      expect(out.contains('null'), isFalse);
    });

    test('maxItems <= 0 返回空串', () {
      final pending = <Map<String, dynamic>>[
        <String, dynamic>{'tool': 'a', 'state': 'done'},
      ];
      expect(renderPendingNotifications(pending, maxItems: 0), '');
      expect(renderPendingNotifications(pending, maxItems: -3), '');
    });

    test('maxItems 大于长度时不丢条目', () {
      final out = renderPendingNotifications(<Map<String, dynamic>>[
        <String, dynamic>{'tool': 'a', 'state': 'done'},
      ], maxItems: 99);
      expect(out, contains('1. '));
      expect(out.contains('另有'), isFalse);
    });
  });

  group('parseModelsDevSnapshot', () {
    test('正常快照按 provider 分组并抽取能力字段', () {
      final out = parseModelsDevSnapshot(jsonEncode(<String, dynamic>{
        'models': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'openai/gpt-4o',
            'name': 'GPT-4o',
            'provider': 'openai',
            'tool_call': true,
            'context': 128000,
          },
          <String, dynamic>{
            'id': 'anthropic/claude',
            'name': 'Claude',
            'provider': 'anthropic',
            'reasoning': true,
          },
        ],
      }));
      expect(out['ok'], isTrue);
      final providers = out['providers'] as Map<String, dynamic>;
      expect(providers.keys.toSet(), <String>{'openai', 'anthropic'});
      expect((providers['openai'] as Map)['count'], 1);
      final models = (providers['openai'] as Map)['models'] as List;
      final caps = (models.first as Map)['capabilities'] as Map;
      expect(caps['tool_call'], isTrue);
      expect(caps['context'], 128000);
      expect(out['model_count'], 2);
      expect(out['provider_count'], 2);
    });

    test('provider 缺失时从 id 前缀推断', () {
      final out = parseModelsDevSnapshot(jsonEncode(<String, dynamic>{
        'models': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'google/gemini', 'name': 'Gemini'},
        ],
      }));
      final providers = out['providers'] as Map<String, dynamic>;
      expect(providers.containsKey('google'), isTrue);
    });

    test('非法 JSON 返回带 error 且 providers 为空', () {
      final out = parseModelsDevSnapshot('{ oops');
      expect(out['ok'], isFalse);
      expect(out['error'], isA<String>());
      expect((out['error'] as String).isNotEmpty, isTrue);
      expect((out['providers'] as Map), isEmpty);
    });

    test('根节点非对象返回带 error', () {
      final out = parseModelsDevSnapshot('[1, 2, 3]');
      expect(out['ok'], isFalse);
      expect(out['error'], contains('根节点'));
      expect((out['providers'] as Map), isEmpty);
    });

    test('缺 models 字段返回带 error', () {
      final out = parseModelsDevSnapshot('{"foo": 1}');
      expect(out['ok'], isFalse);
      expect(out['error'], contains('models'));
    });

    test('models 不是数组返回带 error', () {
      final out = parseModelsDevSnapshot('{"models": "nope"}');
      expect(out['ok'], isFalse);
      expect(out['error'], contains('models'));
    });

    test('数组脏数据跳过、空数组返回空分组但不报错', () {
      final dirty = parseModelsDevSnapshot(jsonEncode(<String, dynamic>{
        'models': <dynamic>[
          42,
          'x',
          <String, dynamic>{'id': 'a/b', 'name': 'ok'},
        ],
      }));
      expect(dirty['ok'], isTrue);
      expect(dirty['model_count'], 1);

      final empty = parseModelsDevSnapshot('{"models": []}');
      expect(empty['ok'], isTrue);
      expect((empty['providers'] as Map), isEmpty);
      expect(empty['model_count'], 0);
    });
  });

  group('shouldRefreshSnapshot', () {
    test('从未刷新（lastRefreshMs <= 0）必须刷新', () {
      expect(shouldRefreshSnapshot(null, null, 0, 1000), isTrue);
      expect(shouldRefreshSnapshot(null, null, -1, 1000), isTrue);
    });

    test('到期边界：差等于间隔时刷新，差一毫秒不刷新', () {
      const interval = 1000;
      expect(shouldRefreshSnapshot(null, null, 1000, 2000,
          intervalMs: interval), isTrue);
      expect(shouldRefreshSnapshot(null, null, 1000, 1999,
          intervalMs: interval), isFalse);
    });

    test('默认 24 小时间隔', () {
      const day = 86400000;
      expect(shouldRefreshSnapshot(null, null, 0, day - 1), isTrue,
          reason: 'lastRefreshMs=0 直接刷新');
      expect(shouldRefreshSnapshot(null, null, 10, 10 + day - 1), isFalse);
      expect(shouldRefreshSnapshot(null, null, 10, 10 + day), isTrue);
    });

    test('ETag 变化触发刷新', () {
      expect(shouldRefreshSnapshot('v2', 'v1', 1000, 2000,
          intervalMs: 100000), isTrue);
    });

    test('ETag 相同或新 ETag 为空/null 不触发', () {
      expect(shouldRefreshSnapshot('v1', 'v1', 1000, 2000,
          intervalMs: 100000), isFalse);
      expect(shouldRefreshSnapshot('', 'v1', 1000, 2000,
          intervalMs: 100000), isFalse);
      expect(shouldRefreshSnapshot(null, 'v1', 1000, 2000,
          intervalMs: 100000), isFalse);
    });

    test('时钟回拨不因时间触发，但 ETag 变化仍触发', () {
      expect(shouldRefreshSnapshot(null, null, 5000, 1000,
          intervalMs: 1000), isFalse);
      expect(shouldRefreshSnapshot('v2', 'v1', 5000, 1000,
          intervalMs: 1000), isTrue);
    });

    test('自定义 intervalMs（含 0）', () {
      expect(shouldRefreshSnapshot(null, null, 100, 100, intervalMs: 0),
          isTrue);
      expect(shouldRefreshSnapshot(null, null, 100, 150, intervalMs: 10),
          isTrue);
      expect(shouldRefreshSnapshot(null, null, 100, 109, intervalMs: 10),
          isFalse);
    });
  });
}

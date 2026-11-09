/// v1.4.25 后端纯函数数据层回归：工具权限策略 / 消息全文索引 /
/// 会话元数据与批量操作。仅测本次新增的三个库，不触碰业务接线。
library;

import 'package:agn_server/conversation_meta.dart';
import 'package:agn_server/message_index.dart';
import 'package:agn_server/tool_permissions.dart';
import 'package:test/test.dart';

void main() {
  group('parseToolPolicy', () {
    test('allow 全别名（含 bool true / 大小写容错）', () {
      for (final v in <dynamic>[
        'allow',
        'auto',
        'always',
        'allow_always',
        true,
        'ALLOW'
      ]) {
        expect(parseToolPolicy(v), ToolPolicy.allow, reason: '$v');
      }
    });

    test('ask 全别名（含中文）', () {
      for (final v in <dynamic>['ask', 'confirm', 'once', '每次询问']) {
        expect(parseToolPolicy(v), ToolPolicy.ask, reason: '$v');
      }
    });

    test('deny 全别名（含 bool false / 中文）', () {
      for (final v in <dynamic>['deny', 'block', 'never', '禁止', false]) {
        expect(parseToolPolicy(v), ToolPolicy.deny, reason: '$v');
      }
    });

    test('null / 未知 / 数字回落 ask', () {
      expect(parseToolPolicy(null), ToolPolicy.ask);
      expect(parseToolPolicy('weird'), ToolPolicy.ask);
      expect(parseToolPolicy(123), ToolPolicy.ask);
      expect(parseToolPolicy(''), ToolPolicy.ask);
    });
  });

  test('toolPolicyName 三个值', () {
    expect(toolPolicyName(ToolPolicy.allow), 'allow');
    expect(toolPolicyName(ToolPolicy.ask), 'ask');
    expect(toolPolicyName(ToolPolicy.deny), 'deny');
  });

  group('ToolPermissionSet.fromConfig', () {
    test('正常 cfg：default/per_tool/confirm_tools/role_overrides', () {
      final s = ToolPermissionSet.fromConfig(<String, dynamic>{
        'default': 'allow',
        'per_tool': <String, dynamic>{
          'write_file': 'deny',
          'read_file': 'auto',
          'weird': '???',
        },
        'confirm_tools': <String>['run_command', 'terminal'],
        'role_overrides': <String, dynamic>{
          'p1': <String, dynamic>{
            'per_tool': <String, dynamic>{'write_file': 'allow'},
          },
        },
      });
      expect(s.defaultPolicy, ToolPolicy.allow);
      expect(s.perTool['write_file'], ToolPolicy.deny);
      expect(s.perTool['read_file'], ToolPolicy.allow);
      expect(s.perTool['weird'], ToolPolicy.ask);
      expect(s.confirmTools, containsAll(<String>['run_command', 'terminal']));
      expect(s.roleOverrides['p1']!['write_file'], ToolPolicy.allow);
    });

    test('非法 cfg / 子字段类型错误 → 全默认 / 空集合', () {
      final a = ToolPermissionSet.fromConfig(null);
      expect(a.defaultPolicy, ToolPolicy.ask);
      expect(a.perTool, isEmpty);
      expect(a.confirmTools, isEmpty);
      expect(a.roleOverrides, isEmpty);

      final b = ToolPermissionSet.fromConfig('oops');
      expect(b.defaultPolicy, ToolPolicy.ask);

      final c = ToolPermissionSet.fromConfig(<String, dynamic>{
        'default': 99,
        'per_tool': 'bad',
        'confirm_tools': 'nope',
        'role_overrides': 7,
      });
      expect(c.defaultPolicy, ToolPolicy.ask);
      expect(c.perTool, isEmpty);
      expect(c.confirmTools, isEmpty);
      expect(c.roleOverrides, isEmpty);
    });
  });

  group('policyOf 优先级', () {
    final s = ToolPermissionSet.fromConfig(<String, dynamic>{
      'default': 'deny',
      'per_tool': <String, dynamic>{'read': 'allow', 'both': 'deny'},
      'confirm_tools': <String>['w1'],
      'role_overrides': <String, dynamic>{
        'p1': <String, dynamic>{
          'per_tool': <String, dynamic>{'both': 'allow', 'read': 'ask'},
        },
      },
    });

    test('四级：per_tool > confirmTools > default，role_overrides 最高', () {
      expect(s.policyOf('read'), ToolPolicy.allow); // per_tool
      expect(s.policyOf('w1', isWrite: true), ToolPolicy.ask); // confirm
      expect(s.policyOf('w1', isWrite: false), ToolPolicy.deny); // 不触发
      expect(s.policyOf('unknown'), ToolPolicy.deny); // default
      expect(s.policyOf('both'), ToolPolicy.deny); // per_tool
      expect(s.policyOf('both', personaId: 'p1'), ToolPolicy.allow); // role 最高
      expect(s.policyOf('read', personaId: 'p1'), ToolPolicy.ask); // 覆盖 per_tool
      expect(s.policyOf('w1', isWrite: true, personaId: 'p2'),
          ToolPolicy.ask); // 无 override 走 confirm
    });
  });

  test('needsConfirm / isDenied', () {
    final s = ToolPermissionSet.fromConfig(<String, dynamic>{
      'default': 'ask',
      'per_tool': <String, dynamic>{'x': 'deny', 'y': 'allow'},
    });
    expect(s.needsConfirm('x'), isFalse);
    expect(s.isDenied('x'), isTrue);
    expect(s.needsConfirm('y'), isFalse);
    expect(s.isDenied('y'), isFalse);
    expect(s.needsConfirm('z'), isTrue);
    expect(s.isDenied('z'), isFalse);
  });

  test('toConfig 往返', () {
    final s = ToolPermissionSet.fromConfig(<String, dynamic>{
      'default': 'allow',
      'per_tool': <String, dynamic>{'a': 'deny', 'b': 'ask'},
      'confirm_tools': <String>['c1', 'c2'],
      'role_overrides': <String, dynamic>{
        'p': <String, dynamic>{
          'per_tool': <String, dynamic>{'a': 'allow'},
        },
      },
    });
    final cfg = s.toConfig();
    expect(cfg.containsKey('default'), isTrue);
    expect(cfg.containsKey('per_tool'), isTrue);
    expect(cfg.containsKey('confirm_tools'), isTrue);
    expect(cfg.containsKey('role_overrides'), isTrue);
    expect(cfg['default'], 'allow');
    expect((cfg['per_tool'] as Map)['a'], 'deny');

    final round = ToolPermissionSet.fromConfig(cfg);
    expect(round.defaultPolicy, s.defaultPolicy);
    expect(round.perTool, s.perTool);
    expect(round.confirmTools.length, s.confirmTools.length);
    for (final c in s.confirmTools) {
      expect(round.confirmTools, contains(c));
    }
    expect(round.roleOverrides['p']!['a'], ToolPolicy.allow);
  });

  test('withOverride 返回新实例且不改原实例', () {
    final s = ToolPermissionSet.fromConfig(<String, dynamic>{
      'default': 'ask',
      'per_tool': <String, dynamic>{'a': 'allow'},
      'confirm_tools': <String>['w'],
    });
    final s2 = s.withOverride('a', ToolPolicy.deny);
    expect(s.perTool['a'], ToolPolicy.allow);
    expect(s2.perTool['a'], ToolPolicy.deny);
    expect(s2.defaultPolicy, ToolPolicy.ask);
    expect(s2.confirmTools, contains('w'));
    final s3 = s.withOverride('b', ToolPolicy.allow);
    expect(s3.perTool['b'], ToolPolicy.allow);
    expect(s.perTool.containsKey('b'), isFalse);
  });

  test('isWriteTool / defaultWriteTools', () {
    expect(defaultWriteTools.length, greaterThanOrEqualTo(12));
    for (final t in <String>[
      'write_file',
      'edit_file',
      'delete_file',
      'run_command',
      'terminal',
      'termux_exec',
      'http_request',
      'save_memory',
      'delete_memory',
      'create_file',
      'move_file',
    ]) {
      expect(isWriteTool(t), isTrue, reason: t);
    }
    expect(isWriteTool('write_custom'), isTrue);
    expect(isWriteTool('delete_thing'), isTrue);
    expect(isWriteTool('create_thing'), isTrue);
    expect(isWriteTool('read_file'), isFalse);
    expect(isWriteTool('search'), isFalse);
  });

  group('buildToolPlan', () {
    final perms = ToolPermissionSet.fromConfig(<String, dynamic>{
      'default': 'ask',
      'per_tool': <String, dynamic>{'run_command': 'deny'},
    });

    test('默认 timeout 20 / retries 0 / policy 透传', () {
      final p = buildToolPlan('read', perms);
      expect(p.tool, 'read');
      expect(p.policy, ToolPolicy.ask);
      expect(p.timeoutSeconds, 20);
      expect(p.maxRetries, 0);
      expect(p.toJson()['policy'], 'ask');
    });

    test('timeout/retries clamp 上界与下界', () {
      final hi = buildToolPlan('run_command', perms,
          overrides: <String, dynamic>{
            'tool_timeouts': <String, dynamic>{'run_command': 999},
            'tool_retries': <String, dynamic>{'run_command': 99},
          });
      expect(hi.timeoutSeconds, 300);
      expect(hi.maxRetries, 5);
      expect(hi.policy, ToolPolicy.deny);

      final lo = buildToolPlan('x', perms,
          overrides: <String, dynamic>{
            'tool_timeouts': <String, dynamic>{'x': -5},
            'tool_retries': <String, dynamic>{'x': -3},
          });
      expect(lo.timeoutSeconds, 1);
      expect(lo.maxRetries, 0);
    });

    test('字符串数值容错 / isWrite 触发 confirm / toJson', () {
      final p = buildToolPlan('x', perms,
          overrides: <String, dynamic>{
            'tool_timeouts': <String, dynamic>{'x': '45'},
            'tool_retries': <String, dynamic>{'x': '3'},
          });
      expect(p.timeoutSeconds, 45);
      expect(p.maxRetries, 3);
      expect(p.toJson()['timeoutSeconds'], 45);
      expect(p.toJson()['maxRetries'], 3);

      final cp = ToolPermissionSet.fromConfig(<String, dynamic>{
        'default': 'allow',
        'confirm_tools': <String>['w'],
      });
      expect(buildToolPlan('w', cp, isWrite: true).policy, ToolPolicy.ask);
      expect(buildToolPlan('w', cp, isWrite: false).policy, ToolPolicy.allow);
    });
  });

  group('MessageIndex', () {
    test('中英文混合搜索命中与排序（同分按 messageId 倒序）', () {
      final idx = MessageIndex();
      idx.indexConversation('c1', <dynamic>[
        <String, dynamic>{
          'id': 'm1',
          'role': 'user',
          'content': '中文搜索功能上线了'
        },
        <String, dynamic>{
          'id': 'm2',
          'role': 'assistant',
          'content': '请使用搜索功能'
        },
        <String, dynamic>{
          'id': 'm3',
          'role': 'user',
          'content': 'unrelated english text'
        },
      ]);
      final hits = idx.search('搜索');
      expect(hits.length, 2);
      expect(hits[0].messageId, 'm2'); // 同分倒序，新的在前
      expect(hits[1].messageId, 'm1');
      expect(hits[0].score, hits[1].score);
      expect(hits.every((h) => h.conversationId == 'c1'), isTrue);

      final onlyCn = idx.search('中文');
      expect(onlyCn.length, 1);
      expect(onlyCn[0].messageId, 'm1');
      expect(onlyCn[0].score, 4);
    });

    test('convId 过滤', () {
      final idx = MessageIndex();
      idx.indexConversation('c1', <dynamic>[
        <String, dynamic>{'id': 'a1', 'role': 'user', 'content': '搜索功能'},
      ]);
      idx.indexConversation('c2', <dynamic>[
        <String, dynamic>{'id': 'b1', 'role': 'user', 'content': '搜索功能'},
        <String, dynamic>{'id': 'b2', 'role': 'user', 'content': '另一条搜索'},
      ]);
      expect(idx.search('搜索').length, 3);
      final only1 = idx.search('搜索', convId: 'c1');
      expect(only1.length, 1);
      expect(only1[0].conversationId, 'c1');
      expect(idx.search('搜索', convId: 'nope'), isEmpty);
    });

    test('snippet 高亮（最长不重叠、最多 3 处、其余保留原文）', () {
      final idx = MessageIndex();
      idx.indexConversation('c1', <dynamic>[
        <String, dynamic>{
          'id': 's1',
          'role': 'user',
          'content': '中文搜索功能上线了'
        },
      ]);
      final h = idx.search('搜索').single;
      expect(h.snippet, contains('【搜索】'));
      expect(h.snippet, contains('功能上线了'));
      expect(h.snippet, isNot(contains('【搜】')));
      expect(h.toJson()['snippet'], h.snippet);

      final idx2 = MessageIndex();
      idx2.indexConversation('c1', <dynamic>[
        <String, dynamic>{
          'id': 's2',
          'role': 'user',
          'content': '搜索 搜索 搜索 搜索'
        },
      ]);
      final h2 = idx2.search('搜索').single;
      expect('【'.allMatches(h2.snippet).length, 3);
    });

    test('removeConversation 清理 postings 且不影响其它会话', () {
      final idx = MessageIndex();
      idx.indexConversation('c1', <dynamic>[
        <String, dynamic>{'id': 'a', 'role': 'user', 'content': '搜索'},
      ]);
      idx.indexConversation('c2', <dynamic>[
        <String, dynamic>{'id': 'b', 'role': 'user', 'content': '搜索'},
      ]);
      expect(idx.size, 2);
      idx.removeConversation('c1');
      expect(idx.size, 1);
      final hits = idx.search('搜索');
      expect(hits.length, 1);
      expect(hits[0].conversationId, 'c2');
    });

    test('同一 convId 重复 index 先清旧数据', () {
      final idx = MessageIndex();
      idx.indexConversation('c1', <dynamic>[
        <String, dynamic>{'id': 'a', 'role': 'user', 'content': '搜索'},
        <String, dynamic>{'id': 'b', 'role': 'user', 'content': '搜索'},
      ]);
      expect(idx.size, 2);
      idx.indexConversation('c1', <dynamic>[
        <String, dynamic>{'id': 'c', 'role': 'user', 'content': '新内容'},
      ]);
      expect(idx.size, 1);
      expect(idx.search('搜索'), isEmpty);
      expect(idx.search('内容').length, 1);
    });

    test('size / clear / content 为 parts(list) 时只抽文本', () {
      final idx = MessageIndex();
      expect(idx.size, 0);
      idx.indexConversation('c1', <dynamic>[
        <String, dynamic>{'id': 'a', 'role': 'user', 'content': '搜索'},
        <String, dynamic>{
          'id': 'b',
          'role': 'assistant',
          'content': <dynamic>[
            <String, dynamic>{'type': 'text', 'text': '搜索列表'},
            <String, dynamic>{'type': 'image', 'url': 'x'},
            '补充搜索',
          ],
        },
      ]);
      expect(idx.size, 2);
      expect(idx.search('列表').length, 1);
      idx.clear();
      expect(idx.size, 0);
      expect(idx.search('搜索'), isEmpty);
    });

    test('tokenizeForSearch：中文单字 + 2-gram / 英文小写 / 去停用词', () {
      expect(tokenizeForSearch('中文搜索'), '中 中文 文 文搜 搜 搜索 索');
      expect(tokenizeForSearch('Dart 2024'), 'dart 2024');
      expect(tokenizeForSearch('the 的 is 和'), '');
      expect(tokenizeForSearch('Hello 世界'), 'hello 世 世界 界');
    });
  });

  group('conversation_meta', () {
    test('applyConversationMeta 返回新 Map 且镜像 meta/顶层', () {
      final conv = <String, dynamic>{
        'id': 'c1',
        'title': 'T',
        'group': 'G0'
      };
      final out = applyConversationMeta(conv, <String, dynamic>{
        'favorite': 'true',
        'locked': 1,
        'folder': 'Work',
        'tags': <String>['a', 'b'],
        'archived': false,
        'group': 'G1',
        'junk': 'ignored',
      });
      expect(identical(out, conv), isFalse);
      expect(conv.containsKey('meta'), isFalse);
      expect(conv.containsKey('favorite'), isFalse);
      expect(conv['group'], 'G0');
      expect((out['meta'] as Map)['favorite'], isTrue);
      expect(out['favorite'], isTrue);
      expect(out['locked'], isTrue);
      expect((out['meta'] as Map)['locked'], isTrue);
      expect(out['folder'], 'Work');
      expect((out['meta'] as Map)['folder'], 'Work');
      expect(out['tags'], <String>['a', 'b']);
      expect(out['archived'], isFalse);
      expect(out['group'], 'G1');
      expect(out.containsKey('junk'), isFalse);
    });

    test('字段不存在时不写入；group 顶层保留', () {
      final out = applyConversationMeta(
          <String, dynamic>{'id': 'c2', 'group': 'G'},
          <String, dynamic>{'favorite': true});
      expect((out['meta'] as Map).containsKey('locked'), isFalse);
      expect(out.containsKey('locked'), isFalse);
      expect(out.containsKey('folder'), isFalse);
      expect(out['group'], 'G');
      expect(out['favorite'], isTrue);
    });

    test('readConversationMeta 默认值 / meta 优先兼容顶层', () {
      final d = readConversationMeta(<String, dynamic>{'id': 'x'});
      expect(d['favorite'], isFalse);
      expect(d['locked'], isFalse);
      expect(d['folder'], '');
      expect(d['tags'], isEmpty);
      expect(d['archived'], isFalse);
      expect(d['group'], '');

      final m = readConversationMeta(<String, dynamic>{
        'favorite': true,
        'locked': 'false',
        'folder': 'F',
        'tags': <String>['x'],
        'group': 'G',
        'meta': <String, dynamic>{
          'favorite': false,
          'archived': 'true',
          'folder': 'M',
        },
      });
      expect(m['favorite'], isFalse);
      expect(m['locked'], isFalse);
      expect(m['folder'], 'M');
      expect(m['tags'], <String>['x']);
      expect(m['archived'], isTrue);
      expect(m['group'], 'G');
    });

    group('filter / folderSummary', () {
      late List<Map<String, dynamic>> convs;

      setUp(() {
        convs = <Map<String, dynamic>>[
          <String, dynamic>{
            'id': '1',
            'title': 'Alpha 报告',
            'group': 'Work',
            'folder': 'F1',
            'favorite': true,
            'locked': false,
            'archived': false
          },
          <String, dynamic>{
            'id': '2',
            'title': 'Beta 笔记',
            'group': 'Work',
            'folder': 'F2',
            'favorite': false,
            'locked': true,
            'archived': false
          },
          <String, dynamic>{
            'id': '3',
            'title': 'Gamma',
            'group': 'Life',
            'folder': 'F1',
            'favorite': true,
            'locked': true,
            'archived': true
          },
          <String, dynamic>{
            'id': '4',
            'title': 'Delta',
            'group': '',
            'folder': '',
            'favorite': false,
            'locked': false,
            'archived': false
          },
        ];
      });

      test('filterConversations 组合过滤 + 返回原引用', () {
        List<String> ids(List<Map<String, dynamic>> r) =>
            r.map((c) => c['id'].toString()).toList();
        expect(filterConversations(convs).length, 4);
        expect(ids(filterConversations(convs, folder: 'F1')),
            <String>['1', '3']);
        expect(
            ids(filterConversations(convs, favorite: true, locked: true)),
            <String>['3']);
        expect(ids(filterConversations(convs, archived: false)),
            <String>['1', '2', '4']);
        expect(ids(filterConversations(convs, query: 'work')),
            <String>['1', '2']);
        expect(ids(filterConversations(convs, query: 'ALPHA')),
            <String>['1']);
        expect(
            ids(filterConversations(convs,
                folder: 'F1', favorite: true, query: 'gamma')),
            <String>['3']);
        expect(ids(filterConversations(convs, folder: '')), <String>['4']);
        expect(identical(filterConversations(convs, folder: 'F1').first,
            convs[0]), isTrue);
      });

      test('folderSummary 含 __all__ 与未分类', () {
        final sum = folderSummary(convs);
        expect(sum['__all__'], 4);
        expect(sum['F1'], 2);
        expect(sum['F2'], 1);
        expect(sum[''], 1);
      });
    });

    test('bulkMoveToFolder / bulkSetFlag 返回值与原地生效', () {
      final convs = <Map<String, dynamic>>[
        <String, dynamic>{'id': '1', 'folder': 'A'},
        <String, dynamic>{
          'id': '2',
          'folder': 'B',
          'meta': <String, dynamic>{'locked': true}
        },
        <String, dynamic>{'id': '3', 'folder': 'A'},
      ];
      final moved =
          bulkMoveToFolder(convs, <String>['1', '3', '9'], 'Z');
      expect(moved, <String>['1', '3']);
      expect(convs[0]['folder'], 'Z');
      expect((convs[0]['meta'] as Map)['folder'], 'Z');
      expect(convs[2]['folder'], 'Z');
      expect(convs[1]['folder'], 'B');

      final flagged =
          bulkSetFlag(convs, <String>['2', '9'], 'favorite', true);
      expect(flagged, <String>['2']);
      expect(convs[1]['favorite'], isTrue);
      expect((convs[1]['meta'] as Map)['favorite'], isTrue);
      expect((convs[1]['meta'] as Map)['locked'], isTrue);
      expect(convs[0].containsKey('favorite'), isFalse);

      expect(bulkSetFlag(convs, <String>['1'], 'archived', true),
          <String>['1']);
      expect(convs[0]['archived'], isTrue);
      expect((convs[0]['meta'] as Map)['archived'], isTrue);
      expect(bulkSetFlag(convs, <String>['1'], 'bogus', true), isEmpty);
    });
  });
}

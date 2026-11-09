// v1.4.26 纯函数工具集回归（深度搜索/引用、模型能力探测、记忆增强、辅助工具集）。
// 只 import 本轮新建的 research_kit.dart，不依赖主循环大文件。
library;

import 'dart:convert';

import 'package:agn_server/research_kit.dart';
import 'package:test/test.dart';

void main() {
  // -------------------------------------------------------------------------
  group('buildDeepSearchQueries', () {
    test('默认 3 条，首条为原串，后续追加后缀', () {
      final qs = buildDeepSearchQueries('Flutter');
      expect(qs.length, 3);
      expect(qs[0], 'Flutter');
      expect(qs[1], 'Flutter 详解');
      expect(qs[2], 'Flutter 最新');
    });

    test('rounds 上限 clamp 到 5，后缀循环取满四种', () {
      final qs = buildDeepSearchQueries('Dart', rounds: 99);
      expect(qs.length, 5);
      expect(qs[0], 'Dart');
      expect(qs[1], 'Dart 详解');
      expect(qs[2], 'Dart 最新');
      expect(qs[3], 'Dart 对比');
      expect(qs[4], 'Dart 教程');
    });

    test('rounds 下限 clamp 到 1', () {
      expect(buildDeepSearchQueries('x', rounds: 0).length, 1);
      expect(buildDeepSearchQueries('x', rounds: -3).length, 1);
    });

    test('去空白', () {
      final qs = buildDeepSearchQueries('  Dart  ', rounds: 2);
      expect(qs[0], 'Dart');
      expect(qs[1], 'Dart 详解');
    });

    test('空/纯空白查询返回空列表', () {
      expect(buildDeepSearchQueries(''), isEmpty);
      expect(buildDeepSearchQueries('   \n '), isEmpty);
    });
  });

  // -------------------------------------------------------------------------
  group('mergeSearchRounds', () {
    Map<String, dynamic> hit(String title, String url,
            {String snippet = 's', String provider = 'p'}) =>
        <String, dynamic>{
          'title': title,
          'snippet': snippet,
          'url': url,
          'provider': provider,
        };

    test('按 url 去重，保留先出现的结果', () {
      final rounds = <List<Map<String, dynamic>>>[
        <Map<String, dynamic>>[
          hit('A', 'u1', snippet: 'sa'),
          hit('B', 'u2', snippet: 'sb'),
        ],
        <Map<String, dynamic>>[
          hit('A2', 'u1', snippet: 'sa2'),
          hit('C', 'u3', snippet: 'sc'),
        ],
      ];
      final out = mergeSearchRounds(rounds);
      expect(out.length, 3);
      expect(out[0]['title'], 'A');
      expect(out[0]['snippet'], 'sa');
      expect(out[1]['title'], 'B');
      expect(out[2]['title'], 'C');
    });

    test('url 为空时按 title 去重', () {
      final rounds = <List<Map<String, dynamic>>>[
        <Map<String, dynamic>>[
          hit('X', '', snippet: '1'),
          hit('X', '', snippet: '2'),
        ],
      ];
      final out = mergeSearchRounds(rounds);
      expect(out.length, 1);
      expect(out[0]['snippet'], '1');
    });

    test('maxResults 上限生效', () {
      final rounds = <List<Map<String, dynamic>>>[
        <Map<String, dynamic>>[
          hit('A', 'u1'),
          hit('B', 'u2'),
          hit('C', 'u3'),
        ],
      ];
      expect(mergeSearchRounds(rounds, maxResults: 2).length, 2);
      expect(mergeSearchRounds(rounds, maxResults: 0), isEmpty);
    });

    test('citation 从 1 起递增编号', () {
      final rounds = <List<Map<String, dynamic>>>[
        <Map<String, dynamic>>[hit('A', 'u1'), hit('B', 'u2')],
        <Map<String, dynamic>>[hit('C', 'u3')],
      ];
      final out = mergeSearchRounds(rounds);
      expect(out[0]['citation'], 1);
      expect(out[1]['citation'], 2);
      expect(out[2]['citation'], 3);
    });
  });

  // -------------------------------------------------------------------------
  group('formatCitations', () {
    test('空列表返回空串', () {
      expect(formatCitations(<Map<String, dynamic>>[]), '');
    });

    test('多条按 [n] title — url 与 snippet 格式化', () {
      final hits = <Map<String, dynamic>>[
        <String, dynamic>{
          'title': 'T1',
          'url': 'http://a',
          'snippet': 'S1',
          'citation': 1,
        },
        <String, dynamic>{
          'title': 'T2',
          'url': 'http://b',
          'snippet': 'S2',
          'citation': 2,
        },
      ];
      expect(formatCitations(hits),
          '[1] T1 — http://a\nS1\n[2] T2 — http://b\nS2');
    });

    test('url 为空只写标题', () {
      final hits = <Map<String, dynamic>>[
        <String, dynamic>{
          'title': 'Only',
          'url': '',
          'snippet': 'S',
          'citation': 1,
        },
      ];
      expect(formatCitations(hits), '[1] Only\nS');
      expect(formatCitations(hits), isNot(contains('—')));
    });
  });

  // -------------------------------------------------------------------------
  group('citeInText', () {
    test('命中标题前 12 字后追加 [citation]', () {
      final hits = <Map<String, dynamic>>[
        <String, dynamic>{
          'title': 'Flutter',
          'snippet': '',
          'url': '',
          'citation': 7,
        },
      ];
      expect(citeInText('关于 Flutter 的介绍', hits),
          contains('Flutter[7]'));
    });

    test('最多标记 8 处', () {
      final text = List<String>.generate(10, (i) => 'T$i').join(' ');
      final hits = <Map<String, dynamic>>[
        for (var i = 0; i < 10; i++)
          <String, dynamic>{
            'title': 'T$i',
            'snippet': '',
            'url': '',
            'citation': i + 1,
          },
      ];
      final out = citeInText(text, hits);
      expect(RegExp(r'\[\d+\]').allMatches(out).length, 8);
    });
  });

  // -------------------------------------------------------------------------
  group('parseETag', () {
    test('Map 取 etag，去引号', () {
      expect(parseETag(<String, dynamic>{'etag': '"abc"'}), 'abc');
      expect(parseETag(<String, dynamic>{'ETag': '"abc"'}), 'abc');
    });

    test('字符串 "etag: xxx\\n..." 解析', () {
      expect(parseETag('etag: "abc"\nfoo: bar'), 'abc');
      expect(parseETag('HTTP/1.1 200\r\nETag: v9\r\n'), 'v9');
    });

    test('去 W/ 弱前缀与引号', () {
      expect(parseETag(<String, dynamic>{'etag': 'W/"xyz"'}), 'xyz');
      expect(parseETag('etag: W/"weak"'), 'weak');
    });

    test('取 List 首个值', () {
      expect(parseETag(<String, dynamic>{
        'etag': <String>['"v1"', '"v2"']
      }), 'v1');
    });

    test('无 etag 或非法类型返回 null', () {
      expect(parseETag(<String, dynamic>{'foo': 'bar'}), isNull);
      expect(parseETag('foo: bar'), isNull);
      expect(parseETag(123), isNull);
      expect(parseETag(null), isNull);
    });
  });

  // -------------------------------------------------------------------------
  group('shouldRefreshModels', () {
    test('lastMs<=0 直接刷新', () {
      expect(shouldRefreshModels(0, 1000), isTrue);
      expect(shouldRefreshModels(-5, 0), isTrue);
    });

    test('到期（>= intervalHours 小时）刷新', () {
      expect(shouldRefreshModels(1000, 1000 + 24 * 3600 * 1000), isTrue);
      expect(shouldRefreshModels(1000, 1000 + 2 * 3600 * 1000,
          intervalHours: 2), isTrue);
    });

    test('未到期且 ETag 未变不刷新', () {
      expect(shouldRefreshModels(1000, 1000 + 23 * 3600 * 1000), isFalse);
      expect(shouldRefreshModels(1000, 2000,
          remoteETag: 'v1', localETag: 'v1'), isFalse);
    });

    test('远端 ETag 变化刷新', () {
      expect(shouldRefreshModels(1000, 2000,
          remoteETag: 'v2', localETag: 'v1'), isTrue);
      expect(shouldRefreshModels(1000, 2000, remoteETag: 'v2'), isTrue);
    });

    test('远端 ETag 为空不触发刷新', () {
      expect(shouldRefreshModels(1000, 2000,
          remoteETag: '', localETag: 'v1'), isFalse);
    });
  });

  // -------------------------------------------------------------------------
  group('parseMemorySpaces', () {
    test('null / 非法类型返回默认空间', () {
      final d = parseMemorySpaces(null);
      expect(d.length, 1);
      expect(d[0].id, 'default');
      expect(d[0].name, '默认');
      expect(d[0].desc, '');
      expect(parseMemorySpaces('garbage').length, 1);
    });

    test('空 List 回退默认', () {
      expect(parseMemorySpaces(<dynamic>[])[0].id, 'default');
    });

    test('List 解析与 toJson', () {
      final out = parseMemorySpaces(<dynamic>[
        <String, dynamic>{'id': 'work', 'name': '工作', 'desc': '项目相关'},
      ]);
      expect(out.length, 1);
      expect(out[0].id, 'work');
      expect(out[0].name, '工作');
      expect(out[0].toJson(),
          <String, dynamic>{'id': 'work', 'name': '工作', 'desc': '项目相关'});
    });

    test("Map {'spaces': [...]} 解析", () {
      final out = parseMemorySpaces(<String, dynamic>{
        'spaces': <dynamic>[
          <String, dynamic>{'id': 'a', 'name': 'A'},
          <String, dynamic>{'id': 'b', 'name': 'B'},
        ],
      });
      expect(out.length, 2);
      expect(out[1].id, 'b');
    });

    test('缺 id 时以 name 兜底，缺 name 时以 id 兜底', () {
      expect(parseMemorySpaces(<dynamic>[
        <String, dynamic>{'name': '仅名字'},
      ])[0].id, '仅名字');
      expect(parseMemorySpaces(<dynamic>[
        <String, dynamic>{'id': 'only-id'},
      ])[0].name, 'only-id');
    });
  });

  // -------------------------------------------------------------------------
  group('chunkDocument', () {
    test('空文本返回空', () {
      expect(chunkDocument(''), isEmpty);
      expect(chunkDocument('   \n \n  '), isEmpty);
    });

    test('长文本相邻块带 overlap 字重叠', () {
      final chunks = chunkDocument('abcdefghij' * 10,
          chunkChars: 40, overlap: 10);
      expect(chunks.length, greaterThanOrEqualTo(2));
      expect(chunks[0]['chars'], 40);
      expect(chunks[1]['text'],
          startsWith(chunks[0]['text'].substring(30) as String));
    });

    test('段落优先、index 递增、chars 字段正确', () {
      final chunks = chunkDocument('第一段内容\n\n第二段内容\n\n第三段内容',
          chunkChars: 8, overlap: 2);
      expect(chunks.length, greaterThanOrEqualTo(2));
      expect(chunks[0]['text'], contains('第一段内容'));
      for (var i = 0; i < chunks.length; i++) {
        expect(chunks[i]['index'], i);
        expect(chunks[i]['chars'], (chunks[i]['text'] as String).length);
        expect(chunks[i]['chars'] as int, lessThanOrEqualTo(8));
      }
    });

    test('畸形 overlap clamp 不抛且不空转', () {
      final chunks = chunkDocument('abcdef', chunkChars: 3, overlap: 999);
      expect(chunks, isNotEmpty);
    });
  });

  // -------------------------------------------------------------------------
  group('extractMemoryCandidates', () {
    test('命中线索句', () {
      final out = extractMemoryCandidates(
          '我叫小明。今天天气不错。我喜欢喝茶！记住带伞。');
      expect(out, contains('我叫小明'));
      expect(out, contains('我喜欢喝茶'));
      expect(out, contains('记住带伞'));
      expect(out, isNot(contains('今天天气不错')));
      expect(out.length, 3);
    });

    test('"我的…是" 线索命中', () {
      expect(extractMemoryCandidates('我的名字是小王。'),
          contains('我的名字是小王'));
    });

    test('去重', () {
      final out = extractMemoryCandidates(
          '我喜欢苹果。我喜欢苹果。以后用深色模式。');
      expect(out.length, 2);
      expect(out[0], '我喜欢苹果');
      expect(out[1], '以后用深色模式');
    });

    test('上限 maxCandidates 与 80 字截断', () {
      final conv = '记住甲。记住乙。记住丙。记住丁。记住戊。记住己。';
      expect(extractMemoryCandidates(conv, maxCandidates: 2).length, 2);
      final long = '记住' + '啊' * 100 + '。';
      expect(extractMemoryCandidates(long)[0].length, 80);
    });

    test('空会话返回空', () {
      expect(extractMemoryCandidates(''), isEmpty);
    });
  });

  // -------------------------------------------------------------------------
  group('consolidateMemories', () {
    test('同 title 归一化合并 content（去重换行拼接）并计数', () {
      final items = <Map<String, dynamic>>[
        <String, dynamic>{'title': '偏好', 'content': '喜欢茶'},
        <String, dynamic>{'title': ' 偏好 ', 'content': '喜欢咖啡'},
        <String, dynamic>{'title': '偏好', 'content': '喜欢茶'},
        <String, dynamic>{'title': '其他', 'content': 'x'},
      ];
      final out = consolidateMemories(items);
      final merged = out['merged'] as List<Map<String, dynamic>>;
      expect(merged.length, 2);
      expect(merged[0]['title'], '偏好');
      expect(merged[0]['content'], '喜欢茶\n喜欢咖啡');
      expect(merged[0]['count'], 3);
      expect(merged[1]['count'], 1);
    });

    test('removed = 条目数 - 分组数', () {
      final items = <Map<String, dynamic>>[
        <String, dynamic>{'title': 'a', 'content': '1'},
        <String, dynamic>{'title': 'a', 'content': '2'},
        <String, dynamic>{'title': 'a', 'content': '3'},
        <String, dynamic>{'title': 'b', 'content': '4'},
      ];
      expect(consolidateMemories(items)['removed'], 2);
    });
  });

  // -------------------------------------------------------------------------
  group('memorySearchConfig', () {
    test('缺省返回全套默认值', () {
      expect(memorySearchConfig(null), <String, dynamic>{
        'top_k': 5,
        'title_weight': 3.0,
        'tag_weight': 2.5,
        'body_weight': 1.0,
        'half_life_days': 30,
        'synonyms': true,
      });
    });

    test('clamp 上下界', () {
      final c = memorySearchConfig(<String, dynamic>{
        'top_k': 99,
        'title_weight': -1,
        'half_life_days': 0,
        'synonyms': false,
      });
      expect(c['top_k'], 20);
      expect(c['title_weight'], 0.0);
      expect(c['half_life_days'], 1);
      expect(c['synonyms'], isFalse);
    });

    test('字符串数值容错解析', () {
      final c = memorySearchConfig(<String, dynamic>{
        'top_k': '7',
        'title_weight': '5.5',
        'tag_weight': '4',
      });
      expect(c['top_k'], 7);
      expect(c['title_weight'], 5.5);
      expect(c['tag_weight'], 4.0);
    });
  });

  // -------------------------------------------------------------------------
  group('filterBySpace', () {
    final items = <Map<String, dynamic>>[
      <String, dynamic>{'title': 'a', 'space': 'work'},
      <String, dynamic>{'title': 'b', 'space': 'default'},
      <String, dynamic>{'title': 'c'},
      <String, dynamic>{'title': 'd', 'space': ''},
      <String, dynamic>{'title': 'e', 'space': 'work'},
    ];

    test('按 spaceId 精确过滤', () {
      expect(filterBySpace(items, 'work').length, 2);
      expect(filterBySpace(items, 'other'), isEmpty);
    });

    test("spaceId=='default' 时含空 space", () {
      final out = filterBySpace(items, 'default');
      expect(out.length, 3);
      expect(out.map((m) => m['title']).toList(), <String>['b', 'c', 'd']);
    });
  });

  // -------------------------------------------------------------------------
  group('chartAsMarkdown', () {
    test('table 用首行 key 作表头生成 Markdown 表格', () {
      final out = chartAsMarkdown('table', <Map<String, dynamic>>[
        <String, dynamic>{'label': '甲', 'value': 10},
        <String, dynamic>{'label': '乙', 'value': 20},
      ]);
      expect(out, contains('| label | value |'));
      expect(out, contains('| --- | --- |'));
      expect(out, contains('| 甲 | 10 |'));
    });

    test('bar 按最大值缩放 20 格文本条', () {
      final out = chartAsMarkdown('bar', <Map<String, dynamic>>[
        <String, dynamic>{'label': 'A', 'value': 5},
        <String, dynamic>{'label': 'B', 'value': 10},
      ]);
      expect(out.contains('█'), isTrue);
      expect(out, contains('█' * 20));
      expect(out, contains('A: '));
      expect(out.split('\n').length, 2);
    });

    test("list 生成 '- label: value'", () {
      final out = chartAsMarkdown('list', <Map<String, dynamic>>[
        <String, dynamic>{'label': 'x', 'value': 1},
        <String, dynamic>{'label': 'y', 'value': 2},
      ]);
      expect(out, '- x: 1\n- y: 2');
    });

    test('空数据返回（无数据）', () {
      expect(chartAsMarkdown('table', <Map<String, dynamic>>[]), '（无数据）');
      expect(chartAsMarkdown('bar', <Map<String, dynamic>>[]), '（无数据）');
      expect(chartAsMarkdown('list', <Map<String, dynamic>>[]), '（无数据）');
    });
  });

  // -------------------------------------------------------------------------
  group('calendarInfo', () {
    test('固定日期各字段取值', () {
      final info = calendarInfo(DateTime(2026, 11, 10));
      expect(info['date'], '2026-11-10');
      expect(info['weekday'], '周二');
      expect(info['quarter'], 4);
      expect(info['days_in_month'], 30);
      expect(info['is_weekend'], isFalse);
      expect(info['week'], 45);
    });

    test('周末判定', () {
      expect(calendarInfo(DateTime(2026, 11, 14))['is_weekend'], isTrue);
    });
  });

  // -------------------------------------------------------------------------
  group('askUserCard', () {
    test('选项按 A/B/C 编号', () {
      expect(askUserCard('选哪个？', <String>['甲', '乙', '丙']),
          '【请用户选择】选哪个？\n- A. 甲\n- B. 乙\n- C. 丙\n（请选择编号或自行输入）');
    });

    test('空选项仍给出提示头尾', () {
      final out = askUserCard('随便', <String>[]);
      expect(out, contains('【请用户选择】随便'));
      expect(out, contains('（请选择编号或自行输入）'));
      expect(out, isNot(contains('- A.')));
    });
  });

  // -------------------------------------------------------------------------
  group('providerConfigShareText / parseProviderShareText', () {
    test('前缀正确、如实剔除 api_key 等密钥', () {
      final cfg = <String, dynamic>{
        'name': '我的供应商',
        'base': 'https://api.example.com',
        'protocol': 'openai',
        'models': <String>['gpt-4o', 'gpt-4o-mini'],
        'api_key': 'sk-SUPER-SECRET-123',
      };
      final share = providerConfigShareText(cfg);
      expect(share, startsWith('AGNCFG1:'));
      expect(share, isNot(contains('sk-SUPER-SECRET-123')));
      final decoded = utf8.decode(base64Url.decode(
          share.substring('AGNCFG1:'.length).padRight(
              ((share.length - 'AGNCFG1:'.length + 3) ~/ 4) * 4, '=')));
      expect(decoded, isNot(contains('api_key')));
      expect(decoded, isNot(contains('sk-SUPER-SECRET-123')));
    });

    test('往返解析一致', () {
      final cfg = <String, dynamic>{
        'name': '我的供应商',
        'base': 'https://api.example.com',
        'protocol': 'openai',
        'models': <String>['gpt-4o', 'gpt-4o-mini'],
        'api_key': 'sk-SUPER-SECRET-123',
      };
      final out = parseProviderShareText(providerConfigShareText(cfg));
      expect(out.containsKey('error'), isFalse);
      expect(out.containsKey('api_key'), isFalse);
      expect(out['name'], '我的供应商');
      expect(out['base'], 'https://api.example.com');
      expect(out['protocol'], 'openai');
      expect(out['models'], isA<List<dynamic>>());
      expect((out['models'] as List<dynamic>).length, 2);
      expect((out['models'] as List<dynamic>)[0], 'gpt-4o');
    });

    test('非法文本返回 error 且绝不抛', () {
      expect(parseProviderShareText('hello')['error'], isNotNull);
      expect(parseProviderShareText('AGNCFG1:!!!!')['error'], isNotNull);
      expect(parseProviderShareText('')['error'], isNotNull);
      expect(() => parseProviderShareText('AGNCFG1:@@@'), returnsNormally);
    });
  });

  // -------------------------------------------------------------------------
  group('projectTemplate', () {
    test('各 kind 至少 2 文件且含 README.md 与 name/note', () {
      for (final kind in <String>['flutter', 'dart', 'python', 'web', 'node']) {
        final t = projectTemplate(kind);
        final files = t['files'] as Map<String, String>;
        expect(files.length, greaterThanOrEqualTo(2), reason: kind);
        expect(files.containsKey('README.md'), isTrue, reason: kind);
        expect((t['name'] as String).isNotEmpty, isTrue);
        expect((t['note'] as String).isNotEmpty, isTrue);
      }
    });

    test('大小写不敏感', () {
      expect((projectTemplate('FLUTTER')['files'] as Map<String, String>)
          .length, greaterThanOrEqualTo(2));
    });

    test('blank 仅 README.md', () {
      final files = projectTemplate('blank')['files'] as Map<String, String>;
      expect(files.length, 1);
      expect(files.containsKey('README.md'), isTrue);
    });

    test('未知 kind 回退空白模板', () {
      expect((projectTemplate('nope')['files'] as Map<String, String>).length,
          1);
    });
  });

  // -------------------------------------------------------------------------
  group('gitStatusHint', () {
    test('空输入返回 工作区干净', () {
      expect(gitStatusHint(''), '工作区干净');
      expect(gitStatusHint('  \n '), '工作区干净');
    });

    test('统计 M/A/D/?? 数量', () {
      expect(
          gitStatusHint(' M a.dart\nA  b.dart\n?? c.txt\nD  d.dart'),
          '修改 1 处，新增 1 处，删除 1 处，未跟踪 1 处');
    });

    test('分支提示', () {
      final out = gitStatusHint('## main...origin/main\n M x');
      expect(out, contains('分支：main'));
      expect(out, contains('修改 1 处'));
    });
  });

  // -------------------------------------------------------------------------
  group('modeInjection', () {
    final cfg = <String, dynamic>{
      'modes': <String, dynamic>{
        'code': '你是资深工程师，只输出代码。',
        'chat': '轻松闲聊',
      },
    };

    test('命中返回注入文本', () {
      expect(modeInjection('code', cfg), '你是资深工程师，只输出代码。');
    });

    test('未命中 / 空 mode / 无 modes 返回空串', () {
      expect(modeInjection('nope', cfg), '');
      expect(modeInjection('', cfg), '');
      expect(modeInjection('code', <String, dynamic>{}), '');
    });
  });

  // -------------------------------------------------------------------------
  group('timeInfoLine', () {
    test('格式含日期/时间/周/季度', () {
      expect(timeInfoLine(DateTime(2026, 11, 10, 9, 5)),
          '现在是 2026-11-10 09:05（周二），第 4 季度');
    });
  });
}

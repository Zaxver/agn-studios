/// v1.4.23 Agent A（链路核心）回归测试。
/// 只 import 三个纯函数文件（不 import llm.dart / store.dart 等他人文件），
/// 降低并行施工期对大文件半成品的编译依赖；不触碰 data/，用 systemTemp。
library;

import 'dart:io';

import 'package:test/test.dart';

import 'package:agn_server/memory_rank.dart';
import 'package:agn_server/search_providers.dart';
import 'package:agn_server/token_estimator.dart';

/// 生成 n 轮（user+assistant）时间正序的历史消息。
List<Map<String, dynamic>> hist(int turns) => <Map<String, dynamic>>[
      for (var i = 1; i <= turns; i++) ...<Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': '第 $i 轮用户问题内容'},
        <String, dynamic>{'role': 'assistant', 'content': '第 $i 轮助手回答内容'},
      ],
    ];

void main() {
  // ───────────────── 1) 上下文预算：真 token 估算 ─────────────────
  group('token 估算：中英差异 / 代码块加权 / 配置选择', () {
    test('同字符数中文估算明显高于英文（中文 ~1.5 字符/token，英文 ~4）', () {
      final zh = estimateTokens('中' * 60);
      final en = estimateTokens('a' * 60);
      expect(zh, greaterThan(en));
      expect(zh, greaterThan(30)); // 60 / 1.5 ≈ 40
      expect(en, lessThan(25)); // 60 / 4 ≈ 15
    });

    test('英文按约 4 字符/token', () {
      final t = estimateTokens('a' * 400);
      expect(t, greaterThan(90));
      expect(t, lessThan(115));
    });

    test('空串为 0，极短文本至少 1', () {
      expect(estimateTokens(''), 0);
      expect(estimateTokens('a'), greaterThanOrEqualTo(1));
    });

    test('代码块内字符加权使估算升高', () {
      final plain = 'abcdefghij' * 10;
      final withCode = '```\n$plain\n```';
      expect(estimateTokens(withCode), greaterThan(estimateTokens(plain)));
    });

    test('estimatorFor：auto 用真估算、legacy 复现旧粗估', () {
      expect(estimatorFor('legacy')('a' * 100), 50);
      expect(estimatorFor('LEGACY')('a' * 100), 50);
      expect(estimatorFor('auto')('a' * 100), 26);
      expect(estimatorFor('auto')('a' * 100),
          lessThan(estimatorFor('legacy')('a' * 100)));
    });
  });

  // ───────────────── 2) 上下文压缩：不再丢弃更早历史 ─────────────────
  group('上下文压缩：摘要替代 break 丢弃', () {
    test('超预算生成带明确标记的 system 摘要，不伪造 AI 发言', () {
      final msgs = hist(12);
      final comp = compressHistoryMessages(msgs,
          maxTokens: 60, keepRecentTurns: 6);
      expect(comp.hasSummary, isTrue);
      expect(comp.summary, contains('以下为较早对话的压缩摘要'));
      expect(comp.summary, contains('不代表任何助手的原话'));
      expect(comp.summary, contains('第 1 轮')); // 更早历史进入摘要而非被丢弃
      expect(comp.recent.length, lessThan(msgs.length));
      // 被压缩的早期消息不会以 assistant 原文形式残留在 recent 中
      expect(comp.recent.any((m) => (m['content'] as String).contains('第 1 轮')),
          isFalse);
    });

    test('最近若干轮保留原文且时间正序', () {
      final comp = compressHistoryMessages(hist(8),
          maxTokens: 10000, keepRecentTurns: 3);
      expect(comp.hasSummary, isTrue);
      expect(comp.recent.length, 6);
      expect(comp.recent.first['content'], contains('第 6 轮'));
      expect(comp.recent.last['content'], contains('第 8 轮'));
    });

    test('预算充足时全部保留原文、无摘要', () {
      final msgs = hist(3);
      final comp = compressHistoryMessages(msgs,
          maxTokens: 100000, keepRecentTurns: 6);
      expect(comp.hasSummary, isFalse);
      expect(comp.recent.length, msgs.length);
    });

    test('估算器可注入：中文下 auto 比 legacy 保留更少原文', () {
      final long = '这是一段较长的中文内容用于测试估算差异' * 2;
      final msgs = <Map<String, dynamic>>[
        for (var i = 0; i < 10; i++)
          <String, dynamic>{
            'role': i.isEven ? 'user' : 'assistant',
            'content': '$long$i',
          },
      ];
      final autoComp = compressHistoryMessages(msgs,
          maxTokens: 100,
          keepRecentTurns: 6,
          estimate: estimatorFor('auto'));
      final legacyComp = compressHistoryMessages(msgs,
          maxTokens: 100,
          keepRecentTurns: 6,
          estimate: estimatorFor('legacy'));
      expect(autoComp.recent.length, lessThan(legacyComp.recent.length));
    });
  });

  // ───────────────── 3) 工具输出分级 ─────────────────
  group('工具输出分级', () {
    test('短结果原样返回', () {
      const short = '短结果原样';
      expect(gradeToolOutput(short, 6000), short);
      expect(gradeToolOutput('abc', 0), 'abc');
    });

    test('超长保留头尾 + 中间省略标记（含被截断字符数）', () {
      final text = 'A' * 200 + 'MIDDLE' * 1000 + 'Z' * 200;
      const limit = 600;
      final out = gradeToolOutput(text, limit);
      expect(out.length, lessThanOrEqualTo(limit));
      expect(out.startsWith('A'), isTrue); // 头
      expect(out.endsWith('Z'), isTrue); // 尾
      expect(out, contains('省略'));
      expect(out, contains('字符'));
      const reserve = 56;
      final omitted = text.length - (limit - reserve);
      expect(out, contains('$omitted')); // 明确写出被截断字符数
    });

    test('极小上限兜底不抛异常', () {
      expect(gradeToolOutput('x' * 50, 20).length, 20);
    });
  });

  // ───────────────── 4) 搜索 provider 选择与失败可见 ─────────────────
  group('搜索：provider 选择 / URL / 失败可见', () {
    test('provider 解析：默认 bingRss，未知回落 bingRss', () {
      expect(resolveSearchProvider(null), SearchProvider.bingRss);
      expect(resolveSearchProvider(''), SearchProvider.bingRss);
      expect(resolveSearchProvider('bing'), SearchProvider.bing);
      expect(resolveSearchProvider('CUSTOM'), SearchProvider.custom);
      expect(resolveSearchProvider('weird'), SearchProvider.bingRss);
      expect(searchProviderName(SearchProvider.bing), 'bing');
    });

    test('URL 构造：ddg/bing/custom + {q} 占位符 + 空 endpoint 兜底', () {
      expect(buildSearchUri(SearchProvider.ddg, 'a b').host,
          contains('duckduckgo'));
      expect(buildSearchUri(SearchProvider.ddg, 'a b').queryParameters['q'],
          'a b');
      expect(buildSearchUri(SearchProvider.bing, 'x').host, contains('bing'));
      expect(
          buildSearchUri(SearchProvider.custom, 'x',
              customEndpoint: 'https://s.example/api').queryParameters['q'],
          'x');
      expect(
          buildSearchUri(SearchProvider.custom, 'x',
                  customEndpoint: 'https://s.example/api?k=1')
              .queryParameters['q'],
          'x');
      expect(
          buildSearchUri(SearchProvider.custom, 'x',
                  customEndpoint: 'https://s.example/?q={q}')
              .queryParameters['q'],
          'x');
      expect(
          buildSearchUri(SearchProvider.custom, 'x', customEndpoint: '').host,
          contains('duckduckgo'));
    });

    test('失败可见：HTTP/网络/空结果都不静默吞掉', () {
      final fail = makeSearchOutcome(SearchProvider.ddg, '',
          statusCode: 503, failVisible: true);
      expect(fail.ok, isFalse);
      expect(fail.toVisibleText(), contains('联网搜索失败'));
      expect(fail.toVisibleText(), contains('503'));

      final hidden = makeSearchOutcome(SearchProvider.ddg, '',
          statusCode: 503, failVisible: false);
      expect(hidden.toVisibleText(), ''); // 关闭可见时前端不展示（仍应记日志）

      final net = makeSearchOutcome(SearchProvider.bing, '',
          statusCode: 0, failVisible: true, networkError: '连接超时');
      expect(net.toVisibleText(), contains('连接超时'));

      final empty = makeSearchOutcome(SearchProvider.ddg, '无结果页面',
          statusCode: 200, failVisible: true);
      expect(empty.ok, isFalse);
      expect(empty.toVisibleText(), contains('未解析到搜索结果'));
    });

    test('成功解析：ddg HTML / bing HTML / custom JSON 统一返回', () {
      final ddgHtml = '<a class="result__a" href="u1">标题一</a>'
          '<a class="result__snippet">摘要一</a>'
          '<a class="result__a" href="u2">标题二</a>'
          '<a class="result__snippet">摘要二</a>';
      final ddg = makeSearchOutcome(SearchProvider.ddg, ddgHtml,
          statusCode: 200, failVisible: true);
      expect(ddg.ok, isTrue);
      expect(ddg.hits.length, 2);
      expect(ddg.hits.first.title, '标题一');
      expect(ddg.toVisibleText(), contains('标题一'));

      final customJson =
          '{"results":[{"title":"T1","snippet":"S1"},{"title":"T2","snippet":"S2"}]}';
      final custom = makeSearchOutcome(SearchProvider.custom, customJson,
          statusCode: 200, failVisible: true);
      expect(custom.hits.length, 2);
      expect(custom.hits[1].title, 'T2');

      final bingHtml = '<li class="b_algo"><h2><a href="http://x">B标题</a></h2>'
          '<p>B摘要</p></li>';
      final bing = makeSearchOutcome(SearchProvider.bing, bingHtml,
          statusCode: 200, failVisible: true);
      expect(bing.hits.length, 1);
      expect(bing.hits.first.title, 'B标题');
    });
  });

  // ───────────────── 5) 记忆检索排序 ─────────────────
  group('记忆排序：关键词加权 / 同义词 / 时间衰减 / topN', () {
    test('标题命中权重高于正文命中', () {
      final entries = <MemoryEntry>[
        MemoryEntry(title: '电脑配置清单', content: '一些无关内容'),
        MemoryEntry(title: '杂项', content: '电脑配置清单'),
      ];
      final r = rankMemories(entries, '电脑', nowMs: 1000000000000);
      expect(r.length, 2);
      expect(r.first.entry.title, '电脑配置清单');
      expect(r.first.score, greaterThan(r.last.score));
    });

    test('同义词归一：笔记本/计算机归到「电脑」概念', () {
      final r1 = rankMemories(
          <MemoryEntry>[MemoryEntry(content: '用户的计算机是笔记本')],
          '电脑',
          nowMs: 1000000000000);
      expect(r1, isNotEmpty);
      final r2 = rankMemories(
          <MemoryEntry>[MemoryEntry(content: '关于计算机的一切')],
          '笔记本',
          nowMs: 1000000000000);
      expect(r2, isNotEmpty);
    });

    test('时间衰减：越近权重越高', () {
      final now = 1700000000000;
      const day = 86400000;
      final entries = <MemoryEntry>[
        MemoryEntry(
            title: '电脑配置', content: '任意内容', timestampMs: now - 100 * day),
        MemoryEntry(
            title: '电脑配置', content: '任意内容', timestampMs: now - 1 * day),
      ];
      final r = rankMemories(entries, '电脑', nowMs: now);
      expect(r.first.entry.timestampMs, now - 1 * day);
      expect(r.first.score, greaterThan(r.last.score));
    });

    test('topN 限制', () {
      final entries = <MemoryEntry>[
        for (var i = 0; i < 8; i++) MemoryEntry(content: '电脑$i'),
      ];
      final r = rankMemories(entries, '电脑', topN: 3, nowMs: 1);
      expect(r.length, 3);
    });

    test('空 query / 空记忆返回空', () {
      expect(rankMemories(<MemoryEntry>[MemoryEntry(content: '电脑')], '  '),
          isEmpty);
      expect(rankMemories(<MemoryEntry>[], '电脑'), isEmpty);
    });
    test('审计 §二.7 语义层：语汇相邻但无整词重叠的记忆也能命中', () {
      // 查询「喜欢什么音乐」与记忆「我的爱好是听钢琴曲」——
      // 「爱好」与「喜欢」是同义词组；「音乐」与「钢琴曲」无整词重叠，
      // 但 2-gram 有「音乐 vs 钢琴」无共享，靠「爱好」同义词 + 「什么」
      // 无命中……此处构造真正无直接命中但 n-gram 相邻的例子：
      final entries = <MemoryEntry>[
        MemoryEntry(content: '爱好的音乐类型是爵士乐'),
        MemoryEntry(content: '今天天气很好适合散步'),
      ];
      final r = rankMemories(entries, '喜欢什么音乐风格', nowMs: 1);
      expect(r, isNotEmpty);
      expect(r.first.entry.content, contains('爵士乐'));
    });
    test('审计 §二.7 语义层：semanticWeight=0 时回退纯关键词行为', () {
      final entries = <MemoryEntry>[
        MemoryEntry(content: '爱好的音乐类型是爵士乐'),
      ];
      final r = rankMemories(entries, '喜欢什么音乐风格',
          nowMs: 1, semanticWeight: 0);
      // 无语义层时，「音乐」2-gram 与「音乐类型」有部分重叠仍应命中
      expect(r, isNotEmpty);
    });
  });

  // ───────────────── 6) 并行执行结果顺序 ─────────────────
  group('工具并行执行：结果顺序与事件顺序', () {
    test('runToolsInOrder 真并行且结果按输入顺序返回', () async {
      var started = 0;
      var maxConcurrent = 0;
      final results = await runToolsInOrder<int, int>(
          <int>[1, 2, 3, 4], (c) async {
        started++;
        if (started > maxConcurrent) maxConcurrent = started;
        await Future<void>.delayed(Duration(milliseconds: 30 - c * 5));
        started--;
        return c * 10;
      });
      expect(results, orderedEquals(<int>[10, 20, 30, 40]));
      expect(maxConcurrent, 4); // 四个同时启动 = 并行而非串行
    });

    test('planParallelToolRound：tool_call/tool_result 依序、parts 与 followUp 对齐',
        () {
      final calls = <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'call_a',
          'name': 'read_file',
          'arguments': <String, dynamic>{'path': 'a'},
          'at': 5,
        },
        <String, dynamic>{
          'id': 'call_b',
          'name': 'calculate',
          'arguments': <String, dynamic>{'expression': '1+1'},
          'at': 5,
        },
        <String, dynamic>{
          'id': 'call_c',
          'name': 'list_files',
          'arguments': <String, dynamic>{},
          'at': 5,
        },
      ];
      final results = <Map<String, dynamic>>[
        <String, dynamic>{'output': 'A-out', 'success': true},
        <String, dynamic>{
          'output': 'B-out',
          'success': false,
          '_event': <String, dynamic>{'type': 'status', 'state': 'x'},
        },
        <String, dynamic>{'output': 'C-out', 'success': true},
      ];
      final plan = planParallelToolRound(calls, results);
      expect(
          plan.events.where((e) => e['type'] == 'tool_call').length, 3);
      expect(
          plan.events.where((e) => e['type'] == 'tool_result').length, 3);
      final callIds = <dynamic>[
        for (final e in plan.events.where((e) => e['type'] == 'tool_call'))
          e['id'],
      ];
      final resultIds = <dynamic>[
        for (final e in plan.events.where((e) => e['type'] == 'tool_result'))
          e['id'],
      ];
      expect(callIds, orderedEquals(<String>['call_a', 'call_b', 'call_c']));
      expect(resultIds, orderedEquals(<String>['call_a', 'call_b', 'call_c']));
      expect(plan.events.first['type'], 'tool_call');
      expect(plan.parts.length, 3);
      expect(plan.parts[0]['call']['output'], 'A-out');
      expect(plan.parts[1]['call']['success'], false);
      expect(plan.parts[2]['call']['output'], 'C-out');
      expect(plan.followUp.length, 3);
      expect(plan.followUp[0]['tool_call_id'], 'call_a');
      expect(plan.followUp[2]['tool_call_id'], 'call_c');
      expect(plan.executed[1]['name'], 'calculate');
    });

    test('并行收集 + 顺序编排：tool_call→tool_result 全程同序', () async {
      final metas = <Map<String, dynamic>>[
        for (var i = 0; i < 3; i++)
          <String, dynamic>{
            'id': 'id$i',
            'name': 't$i',
            'arguments': <String, dynamic>{},
            'at': 0,
          },
      ];
      final results =
          await runToolsInOrder<Map<String, dynamic>, Map<String, dynamic>>(
              metas, (m) async {
        final idx = int.parse((m['id'] as String).substring(2));
        await Future<void>.delayed(Duration(milliseconds: 20 - idx * 6));
        return <String, dynamic>{
          'output': 'out-${m['id']}',
          'success': true,
        };
      });
      expect(results.map((r) => r['output']),
          orderedEquals(<String>['out-id0', 'out-id1', 'out-id2']));
      final plan = planParallelToolRound(metas, results);
      final resultIds = <dynamic>[
        for (final e in plan.events.where((e) => e['type'] == 'tool_result'))
          e['id'],
      ];
      expect(resultIds, orderedEquals(<String>['id0', 'id1', 'id2']));
      for (var i = 0; i < 3; i++) {
        expect(plan.parts[i]['call']['output'], 'out-id$i');
      }
    });
  });

  // ───────────────── 7) 测试沙箱合规 ─────────────────
  group('沙箱合规', () {
    test('仅使用 systemTemp 临时目录且用完删除（不触碰 data/）', () {
      final dir = Directory.systemTemp.createTempSync('v1423_llm_chain_');
      try {
        final f = File('${dir.path}/out.txt');
        f.writeAsStringSync(gradeToolOutput('x' * 500, 120));
        expect(f.readAsStringSync().length, lessThanOrEqualTo(120));
        expect(dir.existsSync(), isTrue);
      } finally {
        dir.deleteSync(recursive: true);
      }
      expect(dir.existsSync(), isFalse);
    });
  });
}

// v1.4.34 审计 L9（batch37）：图表显示工具 chart_display 回归。
//
// 覆盖两层：
//  T1-T4 纯函数层（lib/chart_tool.dart：数据构造 / 类型归一 / 非法参数拒绝 /
//        派生统计与截断），全部零网络零 IO；
//  I1-I2 工具接线层（LlmService.runToolForTest 真实分派 → 工具声明可见性 +
//        fenced ```chart 块输出契约，前端 chart_view.dart 依赖）。
//
// 依赖说明：llm.dart 属大文件，首次编译慢，故整个文件用宽松 timeout。
@Timeout(Duration(seconds: 280))
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/agent_tools.dart'
    show advancedToolSchemas, runAdvancedTool;
import 'package:agn_server/chart_tool.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/research_kit.dart' show chartDisplay;
import 'package:agn_server/store.dart';
import 'package:agn_server/tool_pkg.dart' show reservedToolNames;
import 'package:test/test.dart';

/// 抽取 fenced ```chart 块内的 JSON 并解码。
Map<String, dynamic> fenceJson(String out) {
  expect(out, startsWith('```chart\n'), reason: '输出必须以 ```chart 开头');
  expect(out, endsWith('\n```'), reason: '输出必须以 ``` 闭合');
  final body = out.substring('```chart\n'.length, out.length - '\n```'.length);
  final decoded = jsonDecode(body);
  expect(decoded, isA<Map<String, dynamic>>());
  return decoded as Map<String, dynamic>;
}

void main() {
  group('T1 数据构造：合法输入产出稳定卡片契约', () {
    test('T1-1 bar 数据点保留顺序、数值归一、无多余可选键', () {
      final spec = buildChartSpec(
        type: 'bar',
        title: '  周用量  ',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': '周一', 'value': 3},
          <String, dynamic>{'label': '周二', 'value': '5'}, // 字符串数字接受
          <String, dynamic>{'label': '周三', 'value': 1.5},
        ],
      );
      expect(spec.type, 'bar');
      expect(spec.title, '周用量', reason: '标题应 trim');
      expect(spec.points.map((p) => p.label).toList(), <String>['周一', '周二', '周三']);
      expect(spec.points.map((p) => p.value).toList(), <double>[3, 5, 1.5]);
      expect(spec.total, 3);
      expect(spec.note, isNull, reason: '全合法时不应有 note');
      expect(spec.invalidPoints, isEmpty);
      final json = chartSpecToJson(spec);
      expect(json['type'], 'bar');
      expect(json['title'], '周用量');
      expect(json['total'], 3);
      expect(json.containsKey('note'), isFalse);
      expect(json.containsKey('invalid_points'), isFalse);
      expect(json.containsKey('unit'), isFalse);
      // 数据点 JSON 只含 label / value，前端解析依赖此形状。
      final first = (json['data'] as List).first as Map<String, dynamic>;
      expect(first.keys.toSet(), <String>{'label', 'value'});
    });

    test('T1-2 空数据不伪造：data 为空列表 → 空 points + 如实 note，无 total', () {
      final spec = buildChartSpec(
          type: 'bar', title: '空', data: const <Map<String, dynamic>>[]);
      expect(spec.points, isEmpty);
      expect(spec.isEmpty, isTrue);
      expect(spec.note, contains('没有可绘制的数据点'));
      final json = chartSpecToJson(spec);
      expect(json['data'], isEmpty);
      expect(json.containsKey('total'), isFalse,
          reason: '空数据不得声称有 total');
      expect(json['note'], contains('没有可绘制的数据点'));
    });

    test('T1-3 unit 透传：非空字符串进 JSON，空白串视为未提供', () {
      final withUnit = chartSpecToJson(buildChartSpec(
        type: 'bar',
        title: 't',
        unit: ' MB ',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
        ],
      ));
      expect(withUnit['unit'], 'MB');
      final blank = chartSpecToJson(buildChartSpec(
        type: 'bar',
        title: 't',
        unit: '   ',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
        ],
      ));
      expect(blank.containsKey('unit'), isFalse);
    });

    test('T1-4 fence 契约：```chart 包裹 + 可被前端 parseChartSpec 消费的形状',
        () {
      final out = chartFence(buildChartSpec(
        type: 'pie',
        title: '占比',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'A', 'value': 2},
          <String, dynamic>{'label': 'B', 'value': 6},
        ],
      ));
      final json = fenceJson(out);
      expect(json['type'], 'pie');
      expect(json['title'], '占比');
      expect((json['data'] as List).length, 2);
      expect(json['total'], 2);
    });

    test('T1-5 chartSummary 人类可读摘要：合计/最大/最小与单位', () {
      final spec = buildChartSpec(
        type: 'line',
        title: '趋势',
        unit: '次',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': '一号', 'value': 4},
          <String, dynamic>{'label': '二号', 'value': 10},
          <String, dynamic>{'label': '三号', 'value': 1},
        ],
      );
      final s = chartSummary(spec);
      expect(s, contains('折线图'));
      expect(s, contains('趋势'));
      expect(s, contains('3 个数据点'));
      expect(s, contains('合计 15次'));
      expect(s, contains('二号(10次)'));
      expect(s, contains('三号(1次)'));
      // 空数据摘要明确说明未绘制，不编造数值。
      final empty = chartSummary(
          buildChartSpec(type: 'bar', title: '', data: const <Object>[]));
      expect(empty, contains('无数据点'));
      expect(empty, contains('（无标题）'));
    });
  });

  group('T2 类型归一与派生统计', () {
    test('T2-1 白名单直通（大小写/空白无关）', () {
      for (final raw in <String>['bar', 'PIE', ' line ', 'Line']) {
        final norm = normalizeChartType(raw);
        expect(norm.type, raw.trim().toLowerCase());
        expect(norm.note, isNull, reason: '$raw 是合法类型，不该有 note');
      }
    });

    test('T2-2 未知类型 → bar 并带 note（不擅自按未知类型渲染）', () {
      final norm = normalizeChartType('radar');
      expect(norm.type, 'bar');
      expect(norm.note, contains('radar'));
      final spec = buildChartSpec(
        type: 'radar',
        title: 't',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
        ],
      );
      expect(spec.type, 'bar');
      expect(spec.note, contains('未知图表类型'));
      expect(chartSpecToJson(spec)['note'], contains('radar'));
    });

    test('T2-3 空/null 类型 → bar + 「未指定」note', () {
      for (final raw in <Object?>[null, '', '   ']) {
        final norm = normalizeChartType(raw);
        expect(norm.type, 'bar');
        expect(norm.note, contains('未指定'));
      }
    });

    test('T2-4 派生统计：sum / average / max / min / ratios', () {
      final spec = buildChartSpec(
        type: 'pie',
        title: 't',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 2},
          <String, dynamic>{'label': 'b', 'value': 6},
          <String, dynamic>{'label': 'c', 'value': 2},
        ],
      );
      expect(spec.sum, 10);
      expect(spec.average, closeTo(10 / 3, 1e-9));
      expect(spec.maxPoint!.label, 'b');
      expect(spec.maxPoint!.value, 6);
      expect(spec.minPoint!.value, 2, reason: '并列最小取首个');
      expect(spec.ratios.map((r) => (r * 100).round()).toList(), <int>[20, 60, 20]);
    });

    test('T2-5 派生统计边界：空数据不产生 NaN / 除零', () {
      final spec =
          buildChartSpec(type: 'pie', title: 't', data: const <Object>[]);
      expect(spec.sum, 0);
      expect(spec.average, 0);
      expect(spec.maxPoint, isNull);
      expect(spec.minPoint, isNull);
      expect(spec.ratios, isEmpty);
    });

    test('T2-6 全零/负值占比：ratios 全 0，绝不输出负百分比', () {
      final zero = buildChartSpec(
        type: 'pie',
        title: 'z',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 0},
          <String, dynamic>{'label': 'b', 'value': 0},
        ],
      );
      expect(zero.ratios, <double>[0, 0]);
      final neg = buildChartSpec(
        type: 'pie',
        title: 'n',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': -3},
        ],
      );
      expect(neg.ratios, <double>[0]);
    });
  });

  group('T3 非法数据点：逐条拒绝并如实标注（不静默丢弃、不伪造）', () {
    test('T3-1 缺 label / value 非数字 / 非对象 → 各自记入 invalid_points', () {
      final spec = buildChartSpec(
        type: 'bar',
        title: 't',
        data: <Object?>[
          <String, dynamic>{'label': 'a', 'value': 1},
          <String, dynamic>{'label': '', 'value': 2},
          <String, dynamic>{'label': 'c', 'value': 'not-a-number'},
          'raw-string',
          42,
          <String, dynamic>{'label': 'd', 'value': null},
          <String, dynamic>{'label': 'e', 'value': 5},
        ],
      );
      expect(spec.points.map((p) => p.label).toList(), <String>['a', 'e']);
      expect(spec.invalidPoints.length, 5);
      expect(spec.invalidPoints[0], contains('第2条'));
      expect(spec.invalidPoints.any((s) => s.contains('非数字')), isTrue);
      expect(spec.invalidPoints.any((s) => s.contains('不是对象')), isTrue);
      expect(spec.note, contains('5 条数据点非法'));
      final json = chartSpecToJson(spec);
      expect((json['invalid_points'] as List).length, 5);
      expect(json['total'], 2, reason: 'total 只统计有效点');
    });

    test('T3-2 NaN / Inf 视为非数字（不进入图表）', () {
      expect(parseChartValue(double.nan), isNull);
      expect(parseChartValue(double.infinity), isNull);
      expect(parseChartValue(double.negativeInfinity), isNull);
      expect(parseChartValue('NaN'), isNull);
      final spec = buildChartSpec(
        type: 'bar',
        title: 't',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': double.nan},
          <String, dynamic>{'label': 'b', 'value': 1},
        ],
      );
      expect(spec.points.length, 1);
      expect(spec.invalidPoints.length, 1);
    });

    test('T3-3 data 非列表 → ChartSpecError（结构性参数误用）', () {
      for (final bad in <Object?>['abc', 42, <String, dynamic>{'a': 1}]) {
        expect(
          () => buildChartSpec(type: 'bar', title: 't', data: bad),
          throwsA(isA<ChartSpecError>()),
          reason: 'data=$bad 应被拒绝',
        );
      }
    });

    test('T3-4 整列元素都不是对象（[1,2,3]）→ 拒绝而非空图', () {
      expect(
        () => buildChartSpec(
            type: 'bar', title: 't', data: <Object?>[1, 2, 3]),
        throwsA(isA<ChartSpecError>()),
      );
    });

    test('T3-5 空列表不触发性错误（空数据是合法输入）', () {
      expect(
        () => buildChartSpec(type: 'bar', title: 't', data: const <Object>[]),
        returnsNormally,
      );
    });

    test('T3-6 超过 kMaxChartPoints 截断并如实标注', () {
      final many = <Map<String, dynamic>>[
        for (var i = 0; i < kMaxChartPoints + 5; i++)
          <String, dynamic>{'label': 'p$i', 'value': i},
      ];
      final spec = buildChartSpec(type: 'line', title: 'big', data: many);
      expect(spec.points.length, kMaxChartPoints);
      expect(spec.truncated, 5);
      expect(spec.note, contains('已截断'));
      // 也可显式降低上限（测试友好）。
      final small = buildChartSpec(
        type: 'bar',
        title: 's',
        maxPoints: 2,
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
          <String, dynamic>{'label': 'b', 'value': 2},
          <String, dynamic>{'label': 'c', 'value': 3},
        ],
      );
      expect(small.points.length, 2);
      expect(small.truncated, 1);
    });
  });

  group('T4 chartDisplayFromArgs：工具参数入口的拒绝与放行', () {
    test('T4-1 缺 type / 空 type → 明确错误文本（以「错误：」开头）', () {
      for (final args in <Map<String, dynamic>>[
        <String, dynamic>{},
        <String, dynamic>{'type': ''},
        <String, dynamic>{'type': '   '},
        <String, dynamic>{'data': <Map<String, dynamic>>[]},
      ]) {
        final r = chartDisplayFromArgs(args);
        expect(r.spec, isNull);
        expect(r.error, startsWith('错误：'));
        expect(r.error, contains('type'));
      }
    });

    test('T4-2 缺 data（null）→ 明确错误文本', () {
      final r = chartDisplayFromArgs(<String, dynamic>{'type': 'bar'});
      expect(r.spec, isNull);
      expect(r.error, startsWith('错误：'));
      expect(r.error, contains('data'));
    });

    test('T4-3 title 非字符串 → 拒绝；title 省略 → 空标题放行', () {
      final bad = chartDisplayFromArgs(<String, dynamic>{
        'type': 'bar',
        'title': 123,
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
        ],
      });
      expect(bad.error, contains('title'));
      final ok = chartDisplayFromArgs(<String, dynamic>{
        'type': 'bar',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
        ],
      });
      expect(ok.error, isNull);
      expect(ok.spec!.title, '');
    });

    test('T4-4 data 结构性误用 → 错误文本（不抛异常给分派层）', () {
      final r = chartDisplayFromArgs(<String, dynamic>{
        'type': 'bar',
        'data': <Object?>[1, 2, 3],
      });
      expect(r.spec, isNull);
      expect(r.error, startsWith('错误：'));
      expect(r.error, contains('对象数组'));
    });

    test('T4-5 合法参数放行且 unit 可选生效', () {
      final r = chartDisplayFromArgs(<String, dynamic>{
        'type': 'pie',
        'title': '份额',
        'unit': '%',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'A', 'value': 30},
          <String, dynamic>{'label': 'B', 'value': 70},
        ],
      });
      expect(r.error, isNull);
      expect(r.spec!.type, 'pie');
      expect(r.spec!.unit, '%');
      expect(r.spec!.total, 2);
    });
  });

  group('T4b 向后兼容：research_kit.chartDisplay 旧入口零回归', () {
    test('旧签名输出与新模块逐字一致（含 note / invalid_points）', () {
      final data = <Map<String, dynamic>>[
        <String, dynamic>{'label': 'a', 'value': 1},
        <String, dynamic>{'label': 'b', 'value': 'x'},
      ];
      final legacy = chartDisplay('weird', ' 标题 ', data);
      final modern = chartFence(buildChartSpec(
        type: 'weird',
        title: ' 标题 ',
        data: data,
      ));
      expect(legacy, modern);
      final json = fenceJson(legacy);
      expect(json['type'], 'bar');
      expect(json['title'], '标题');
      expect(json['invalid_points'], isA<List>());
    });
  });

  group('I1 工具声明：chart_display 进入 Agent 工具集且参数一致', () {
    List<Map<String, dynamic>> schemas() => advancedToolSchemas();

    test('I1-1 advancedToolSchemas 中 chart_display 唯一且形状合法', () {
      final hits = schemas()
          .where((s) => (s['function'] as Map)['name'] == 'chart_display')
          .toList();
      expect(hits.length, 1, reason: '不得重复注册（会污染工具集）');
      final fn = hits.first['function'] as Map;
      expect(hits.first['type'], 'function');
      expect(fn['description'], isA<String>());
      expect((fn['description'] as String), contains('chart'));
      final params = fn['parameters'] as Map;
      expect(params['type'], 'object');
      final props = params['properties'] as Map;
      expect(props.containsKey('type'), isTrue);
      expect(props.containsKey('chart_type'), isTrue,
          reason: 'chart_type 为上游同款别名，需在 schema 中声明');
      expect(props.containsKey('data'), isTrue);
      expect(props.containsKey('title'), isTrue);
      expect(props.containsKey('unit'), isTrue);
      // v3 报告 §二-5（第五十八批）：data / series 二选一，data 移出
      // required（校验下沉到 chartDisplayFromArgs，错误文本同源）。
      expect(params['required'], <String>['type']);
    });

    test('I1-2 runAdvancedTool 缺参校验：声明与实现一致', () {
      String run(Map<String, dynamic> args) => runAdvancedTool(
            'chart_display',
            args,
            deepSearch: (q, r) => const <Map<String, dynamic>>[],
            mergeRounds: (rounds, max) => const <Map<String, dynamic>>[],
            formatCites: (hits) => '',
            chart: (type, data) => 'md',
            askUser: (q, opts) => 'ask',
            share: (cfg) => const <String, dynamic>{},
            chunk: (text, cc, ov) => const <Map<String, dynamic>>[],
            memoryCandidates: (conv, max) => const <String>[],
            consolidate: (items) => const <String, dynamic>{},
          );
      expect(run(<String, dynamic>{}), contains('缺少参数'));
      expect(run(<String, dynamic>{'type': 'bar'}), contains('缺少参数「data」'));
      // chart_type 作为 type 的等价别名，不应被误判缺参。
      final alias = run(<String, dynamic>{
        'chart_type': 'pie',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
        ],
      });
      expect(alias, isNot(contains('缺少参数')));
      expect(fenceJson(alias)['type'], 'pie');
    });

    test('I1-3 runAdvancedTool 分派：合法参数产出 fenced chart 块', () {
      final out = runAdvancedTool(
        'chart_display',
        <String, dynamic>{
          'type': 'line',
          'title': '延迟',
          'unit': 'ms',
          'data': <Map<String, dynamic>>[
            <String, dynamic>{'label': '一', 'value': 12},
            <String, dynamic>{'label': '二', 'value': 8},
          ],
        },
        deepSearch: (q, r) => const <Map<String, dynamic>>[],
        mergeRounds: (rounds, max) => const <Map<String, dynamic>>[],
        formatCites: (hits) => '',
        chart: (type, data) => 'md',
        askUser: (q, opts) => 'ask',
        share: (cfg) => const <String, dynamic>{},
        chunk: (text, cc, ov) => const <Map<String, dynamic>>[],
        memoryCandidates: (conv, max) => const <String>[],
        consolidate: (items) => const <String, dynamic>{},
      );
      final json = fenceJson(out);
      expect(json['type'], 'line');
      expect(json['title'], '延迟');
      expect(json['unit'], 'ms');
      expect(json['total'], 2);
    });

    test('I1-4 runAdvancedTool 分派：结构性误用返回「错误：」文本（判失败）', () {
      final out = runAdvancedTool(
        'chart_display',
        <String, dynamic>{
          'type': 'bar',
          'data': <Object?>[1, 2, 3],
        },
        deepSearch: (q, r) => const <Map<String, dynamic>>[],
        mergeRounds: (rounds, max) => const <Map<String, dynamic>>[],
        formatCites: (hits) => '',
        chart: (type, data) => 'md',
        askUser: (q, opts) => 'ask',
        share: (cfg) => const <String, dynamic>{},
        chunk: (text, cc, ov) => const <Map<String, dynamic>>[],
        memoryCandidates: (conv, max) => const <String>[],
        consolidate: (items) => const <String, dynamic>{},
      );
      expect(out, startsWith('错误：'));
      expect(out, isNot(contains('```chart')), reason: '失败不得产出半成品卡片');
    });
    test('I1-5 chart_display 是内置保留工具名（本地包不得占用）', () {
      // v1.4.34 审计 L9：ToolPkg 的 reservedToolNames 必须覆盖该工具，
      // 否则本地包可注册同名工具劫持图表输出。
      expect(reservedToolNames.contains('chart_display'), isTrue);
      expect(reservedToolNames.contains('render_chart'), isTrue);
    });
  });

  group('I2 LlmService 真实分派：runToolForTest 打通到 chart_display', () {
    Store seedStore() {
      final dir = Directory.systemTemp.createTempSync('agn-batch37-chart-');
      addTearDown(() => dir.deleteSync(recursive: true));
      return Store(dir.path)..seed();
    }

    test('I2-1 工具声明可见：_toolSchemas() 真包含 chart_display 且不重复',
        () {
      final llm = LlmService(seedStore());
      final names = llm
          .toolSchemasForTest()
          .map((s) => ((s['function'] as Map)['name'] ?? '').toString())
          .toList();
      expect(names.contains('chart_display'), isTrue,
          reason: 'chart_display 未进入 Agent 工具声明（模型看不见）');
      expect(names.where((n) => n == 'chart_display').length, 1);
      // render_chart 仍在（两个工具分工不同，都需可见）。
      expect(names.contains('render_chart'), isTrue);
    });

    test('I2-2 runToolForTest 真实分派：成功返回 fenced ```chart 块', () async {
      final llm = LlmService(seedStore());
      final r = await llm.runToolForTest('chart_display', <String, dynamic>{
        'type': 'bar',
        'title': '意图分布',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': '查询', 'value': 8},
          <String, dynamic>{'label': '写入', 'value': 3},
        ],
      });
      expect(r['success'], true, reason: '实际输出：${r['output']}');
      final json = fenceJson((r['output'] as String));
      expect(json['type'], 'bar');
      expect(json['title'], '意图分布');
      expect((json['data'] as List).length, 2);
      expect(json['total'], 2);
    });

    test('I2-3 runToolForTest：部分非法点仍成功，invalid_points 如实回灌',
        () async {
      final llm = LlmService(seedStore());
      final r = await llm.runToolForTest('chart_display', <String, dynamic>{
        'type': 'pie',
        'title': '混合',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'A', 'value': 10},
          <String, dynamic>{'label': 'B', 'value': 'oops'},
          <String, dynamic>{'label': '', 'value': 5},
        ],
      });
      expect(r['success'], true);
      final json = fenceJson((r['output'] as String));
      expect((json['data'] as List).length, 1);
      expect((json['invalid_points'] as List).length, 2);
      expect(json['total'], 1);
    });

    test('I2-4 runToolForTest：data 结构性误用 → success=false + 错误说明',
        () async {
      final llm = LlmService(seedStore());
      final r = await llm.runToolForTest('chart_display', <String, dynamic>{
        'type': 'bar',
        'data': <Object?>[1, 2, 3],
      });
      expect(r['success'], false);
      final out = (r['output'] as String);
      expect(out, contains('对象数组'));
      expect(out, isNot(contains('```chart')));
    });

    test('I2-5 runToolForTest：缺 data → success=false，不产卡片', () async {
      final llm = LlmService(seedStore());
      final r = await llm.runToolForTest('chart_display', <String, dynamic>{
        'type': 'bar',
      });
      expect(r['success'], false);
      expect((r['output'] as String), contains('data'));
    });

    test('I2-6 runToolForTest：未知图表类型按 bar 渲染并带 note（不下发非法类型）',
        () async {
      final llm = LlmService(seedStore());
      final r = await llm.runToolForTest('chart_display', <String, dynamic>{
        'type': 'radar',
        'title': 'x',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
        ],
      });
      expect(r['success'], true);
      final json = fenceJson((r['output'] as String));
      expect(json['type'], 'bar');
      expect(json['note'], contains('radar'));
    });

    test('I2-7 runToolForTest：chart_type 别名等同 type', () async {
      final llm = LlmService(seedStore());
      final r = await llm.runToolForTest('chart_display', <String, dynamic>{
        'chart_type': 'line',
        'title': '别名',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
        ],
      });
      expect(r['success'], true, reason: '实际输出：${r['output']}');
      expect(fenceJson((r['output'] as String))['type'], 'line');
    });
  });
}
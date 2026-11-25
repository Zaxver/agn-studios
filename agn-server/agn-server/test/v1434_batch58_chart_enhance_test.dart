// v3 审告 §二-5（第五十八批）：图表增强回归——scatter 散点 / x 数值 /
// x_log·y_log 对数轴档位 / series 多系列，向后兼容零回归。
//
// 全部为纯函数层测试（lib/chart_tool.dart）：零网络零 IO；
// 加一个 T5 工具接线层的缺参校验（data/series 二选一）。
@Timeout(Duration(seconds: 120))
library;
import 'dart:convert';

import 'package:agn_server/agent_tools.dart'
    show advancedToolSchemas, runAdvancedTool;
import 'package:agn_server/chart_tool.dart';
import 'package:test/test.dart';

void main() {
  group('T1 scatter：kChartTypes 白名单与类型归一', () {
    test('T1-1 scatter 为合法类型且可空格大小写归一', () {
      expect(kChartTypes, contains('scatter'));
      final norm = normalizeChartType(' SCatter ');
      expect(norm.type, 'scatter');
      expect(norm.note, isNull);
    });
    test('T1-2 未知类型仍回落 bar（零回归）', () {
      final norm = normalizeChartType('radar');
      expect(norm.type, 'bar');
      expect(norm.note, contains('未知图表类型'));
    });
  });

  group('T2 x 数值：点的横轴解析与 toJson 按需输出', () {
    test('T2-1 scatter 点带 x → points 均带 x，toJson 输出 x 键', () {
      final spec = buildChartSpec(
        type: 'scatter',
        title: '散点',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1.5, 'x': 10},
          <String, dynamic>{'label': 'b', 'value': 2.5, 'x': '20'},
          <String, dynamic>{'label': 'c', 'value': 3.5}, // 无 x → null
        ],
      );
      expect(spec.type, 'scatter');
      expect(spec.points.length, 3);
      expect(spec.points[0].x, 10);
      expect(spec.points[1].x, 20, reason: '字符串数字应可解析');
      expect(spec.points[2].x, isNull);
      final json = chartSpecToJson(spec);
      final data = json['data'] as List;
      expect(data[0], containsPair('x', 10));
      expect(data[2], isNot(contains('x')), reason: 'x==null 时按需不输出');
      expect(chartSummary(spec), contains('散点图'));
    });
    test('T2-2 x 非数字 → 记入 invalidPoints 并剔除', () {
      final spec = buildChartSpec(
        type: 'scatter',
        title: 't',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1, 'x': 'abc'},
          <String, dynamic>{'label': 'b', 'value': 2},
        ],
      );
      expect(spec.points.length, 1);
      expect(spec.invalidPoints, contains(contains('x 非数字')));
      expect(spec.note, contains('非法'));
    });
  });

  group('T3 x_log / y_log：对数轴档位归一', () {
    test('T3-1 底数 > 1 保留，<= 1 按线性并如实标注', () {
      final spec = buildChartSpec(
        type: 'scatter',
        title: 't',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1, 'x': 1},
        ],
        xLog: 10,
        yLog: 2,
      );
      expect(spec.xLog, 10);
      expect(spec.yLog, 2);
      expect(spec.note, isNull, reason: '合法底数不应记 note');
      final json = chartSpecToJson(spec);
      expect(json['x_log'], 10);
      expect(json['y_log'], 2);
      final spec2 = buildChartSpec(
        type: 'scatter',
        title: 't',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1, 'x': 1},
        ],
        xLog: 1,
        yLog: '10',
      );
      expect(spec2.xLog, isNull, reason: '底数 1 应视为线性');
      expect(spec2.yLog, 10, reason: '字符串数字应可解析');
      expect(spec2.note, contains('x 轴对数底数 1 <= 1'));
      expect(chartSpecToJson(spec2).containsKey('x_log'), isFalse);
    });
    test('T3-2 非数字 / null → 按线性轴（不记 note）', () {
      final spec = buildChartSpec(
        type: 'line',
        title: 't',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
        ],
        xLog: 'ten',
        yLog: null,
      );
      expect(spec.xLog, isNull);
      expect(spec.yLog, isNull);
      expect(spec.note, isNull);
    });
  });

  group('T4 series：多系列合并与系列名拼接', () {
    test('T4-1 多系列按序合入 points，label 带系列名前缀', () {
      final spec = buildChartSpec(
        type: 'line',
        title: 't',
        data: null,
        series: <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'A 组',
            'data': <Map<String, dynamic>>[
              <String, dynamic>{'label': '一', 'value': 1},
              <String, dynamic>{'label': '二', 'value': 2},
            ],
          },
          <String, dynamic>{
            'name': 'B 组',
            'data': <Map<String, dynamic>>[
              <String, dynamic>{'label': '一', 'value': 3},
            ],
          },
        ],
      );
      expect(spec.seriesNames, <String>['A 组', 'B 组']);
      expect(spec.points.length, 3);
      expect(spec.points[0].label, 'A 组·一');
      expect(spec.points[2].label, 'B 组·一');
      final json = chartSpecToJson(spec);
      expect(json['series_names'], <String>['A 组', 'B 组']);
      expect(json['data'].length, 3);
    });
    test('T4-2 单系列不拼前缀（label 保持原样）', () {
      final spec = buildChartSpec(
        type: 'bar',
        title: 't',
        data: null,
        series: <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'solo',
            'data': <Map<String, dynamic>>[
              <String, dynamic>{'label': '一', 'value': 1},
            ],
          },
        ],
      );
      expect(spec.seriesNames, <String>['solo']);
      expect(spec.points[0].label, '一', reason: '单系列不拼「系列名·」前缀');
      expect(chartSpecToJson(spec).containsKey('series_names'), isTrue);
    });
    test('T4-3 系列内非法点如实记入 invalidPoints', () {
      final spec = buildChartSpec(
        type: 'bar',
        title: 't',
        data: null,
        series: <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'A',
            'data': <dynamic>[
              <String, dynamic>{'label': 'ok', 'value': 1},
              'not-a-map',
              <String, dynamic>{'label': 'bad-x', 'value': 2, 'x': 'xx'},
            ],
          },
        ],
      );
      expect(spec.points.length, 1);
      expect(spec.invalidPoints.length, 2);
      expect(spec.invalidPoints[0], contains('不是对象'));
      expect(spec.invalidPoints[1], contains('bad-x'));
    });
    test('T4-4 向后兼容：无 series 时 data 单序列照常（零回归）', () {
      final spec = buildChartSpec(
        type: 'bar',
        title: 't',
        data: <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1},
          <String, dynamic>{'label': 'b', 'value': 2},
        ],
      );
      expect(spec.seriesNames, isEmpty);
      expect(chartSpecToJson(spec).containsKey('series_names'), isFalse);
      expect(spec.points.map((p) => p.label).toList(), <String>['a', 'b']);
    });
  });

  group('T5 工具接线：chartDisplayFromArgs 参数透传', () {
    test('T5-1 只传 series 不传 data → 正常出卡片（二选一）', () {
      final r = chartDisplayFromArgs(<String, dynamic>{
        'type': 'scatter',
        'series': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 's',
            'data': <Map<String, dynamic>>[
              <String, dynamic>{'label': 'a', 'value': 1, 'x': 5},
            ],
          },
        ],
      });
      expect(r.error, isNull);
      expect(r.spec, isNotNull);
      expect(r.spec!.seriesNames, <String>['s']);
      expect(r.spec!.points[0].x, 5);
    });
    test('T5-2 data 与 series 都缺 → 错误文本以「错误：」开头', () {
      final r = chartDisplayFromArgs(<String, dynamic>{'type': 'bar'});
      expect(r.error, isNotNull);
      expect(r.error!, startsWith('错误：'));
      expect(r.error!, contains('series'));
    });
    test('T5-3 缺 type 时错误文案列出全部四种类型', () {
      final r = chartDisplayFromArgs(<String, dynamic>{});
      expect(r.error!, contains('bar / pie / line / scatter'));
    });
  });

  group('I1 工具接线层：schema 可见性与 fenced 输出', () {
    test('I1-1 schema 声明新参数且 required 只剩 type', () {
      final schemas = advancedToolSchemas();
      final chart = schemas.firstWhere(
        (s) => s['function']?['name'] == 'chart_display',
      );
      final params = chart['function']['parameters'] as Map<String, dynamic>;
      final props = params['properties'] as Map<String, dynamic>;
      expect(props.containsKey('series'), isTrue);
      expect(props.containsKey('x_log'), isTrue);
      expect(props.containsKey('y_log'), isTrue);
      final required = params['required'] as List;
      expect(required, <String>['type'], reason: 'data/series 二选一由内部校验');
      expect(
        chart['function']['description'].toString().contains('scatter'),
        isTrue,
      );
    });
    test('I1-2 runAdvancedTool 全链路：series + y_log → fenced 块', () {
      final out = runAdvancedTool(
        'chart_display',
        <String, dynamic>{
          'type': 'line',
          'y_log': 10,
          'series': <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'n1',
              'data': <Map<String, dynamic>>[
                <String, dynamic>{'label': 'a', 'value': 1},
                <String, dynamic>{'label': 'b', 'value': 100},
              ],
            },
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
      expect(out, startsWith('```chart\n'));
      final body =
          out.substring('```chart\n'.length, out.length - '\n```'.length);
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      expect(decoded['series_names'], <String>['n1']);
      expect(decoded['y_log'], 10);
      expect((decoded['data'] as List).length, 2);
    });
  });
}

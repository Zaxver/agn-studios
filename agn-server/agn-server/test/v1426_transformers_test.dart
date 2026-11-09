// v1.4.26 §3-A2#23#24 纯函数层回归：transformer 链 + 渲染配置开关
import 'package:agn_server/transformers.dart';
import 'package:test/test.dart';

void main() {
  // ── defaultTransformers ────────────────────────────────────────────
  test('defaultTransformers 数量与顺序', () {
    final rules = defaultTransformers();
    expect(rules.length, 4);
    expect(rules.map((r) => r['type']).toList(), <String>[
      'think_tag',
      'time_reminder',
      'workspace_reminder',
      'trim',
    ]);
  });

  test('defaultTransformers 全部 enabled:true 且每次返回新列表', () {
    final a = defaultTransformers();
    final b = defaultTransformers();
    expect(a.every((r) => r['enabled'] == true), isTrue);
    expect(identical(a, b), isFalse);
    a[0]['type'] = 'trim';
    expect(b[0]['type'], 'think_tag');
  });

  // ── applyTransformers 基础 ─────────────────────────────────────────
  test('applyTransformers 空规则等于原串', () {
    expect(applyTransformers('  Hello  ', <Map<String, dynamic>>[]),
        '  Hello  ');
  });

  test('applyTransformers 未知 type / 非 String type 跳过', () {
    expect(
        applyTransformers('abc', <Map<String, dynamic>>[
          <String, dynamic>{'type': 'mystery'},
          <String, dynamic>{'type': 123},
          <String, dynamic>{'foo': 'bar'},
        ]),
        'abc');
  });

  // ── think_tag / extractThinkTags / stripThinkTags ───────────────────
  test('think_tag 规则剥离 think 块', () {
    final out = applyTransformers('A <think>hide</think> B',
        <Map<String, dynamic>>[<String, dynamic>{'type': 'think_tag'}]);
    expect(out, 'A  B');
    expect(out.contains('<think>'), isFalse);
    expect(out.contains('hide'), isFalse);
  });

  test('extractThinkTags 抽取多个', () {
    expect(extractThinkTags('<think>one</think> mid <think>two</think>'),
        <String>['one', 'two']);
  });

  test('extractThinkTags 支持多行与大小写不敏感', () {
    final tags = extractThinkTags(
        '<THINK>line1\nline2</THINK>\n<Think>third</think>');
    expect(tags.length, 2);
    expect(tags[0], 'line1\nline2');
    expect(tags[1], 'third');
  });

  test('extractThinkTags 无标签返回空', () {
    expect(extractThinkTags('plain text'), isEmpty);
    expect(extractThinkTags(''), isEmpty);
  });

  test('stripThinkTags 移除标签并压缩多余空行', () {
    final out = stripThinkTags('前\n<think>秘\n密</think>\n\n\n\n后');
    expect(out.contains('<think>'), isFalse);
    expect(out.contains('秘'), isFalse);
    expect(out.contains('前'), isTrue);
    expect(out.contains('后'), isTrue);
    expect(out.contains('\n\n\n'), isFalse);
  });

  // ── regex ──────────────────────────────────────────────────────────
  test('regex 规则替换、flags 与 \$1 反向引用', () {
    final out = applyTransformers('hello WORLD foo123', <Map<String, dynamic>>[
      <String, dynamic>{
        'type': 'regex',
        'pattern': r'([A-Z]+)',
        'replacement': '[\$1]',
      },
      <String, dynamic>{
        'type': 'regex',
        'pattern': r'foo(\d+)',
        'flags': 'i',
        'replacement': 'N=\$1',
      },
    ]);
    expect(out, 'hello [WORLD] N=123');
  });

  test('regex 非法正则跳过该条且不抛，后续规则仍生效', () {
    expect(
        applyTransformers('  abc  ', <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'regex',
            'pattern': '[',
            'replacement': 'X'
          },
          <String, dynamic>{'type': 'trim'},
        ]),
        'abc');
  });

  test('enabled=false 规则跳过，enabled:true 生效', () {
    expect(
        applyTransformers('  abc  ', <Map<String, dynamic>>[
          <String, dynamic>{'type': 'trim', 'enabled': false},
        ]),
        '  abc  ');
    expect(
        applyTransformers('  abc  ', <Map<String, dynamic>>[
          <String, dynamic>{'type': 'trim', 'enabled': true},
        ]),
        'abc');
  });

  // ── template / resolveTemplateVars ─────────────────────────────────
  test('template 内置变量 date/time/weekday/user/char', () {
    final ctx = TransformContext(
      now: DateTime(2026, 11, 10, 7, 3),
      userName: '小明',
      charName: '助手',
    );
    final out = applyTransformers(
        '日期={{date}} 时间={{time}} 周={{weekday}} 用户={{user}} 角色={{char}}',
        <Map<String, dynamic>>[<String, dynamic>{'type': 'template'}],
        ctx: ctx);
    expect(out, '日期=2026-11-10 时间=07:03 周=周二 用户=小明 角色=助手');
  });

  test('template 自定义 vars 覆盖内置变量', () {
    final ctx = TransformContext(
      now: DateTime(2026, 11, 10, 7, 3),
      userName: '小明',
      vars: <String, String>{'user': '来自ctx', 'name': '自定义'},
    );
    final out = applyTransformers(
        '{{user}} / {{name}} / {{date}}',
        <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'template',
            'vars': <String, dynamic>{'user': '来自规则', 'extra': 'E'},
          },
        ],
        ctx: ctx);
    expect(out, '来自规则 / 自定义 / 2026-11-10');
  });

  test('resolveTemplateVars vars 优先、内置缺省空串、未命中保留原串', () {
    expect(resolveTemplateVars('A={{a}} B={{date}} C={{zz}}',
        <String, String>{'a': '1'}), 'A=1 B= C={{zz}}');
    expect(resolveTemplateVars('{{user}}', <String, String>{'user': 'Bob'}),
        'Bob');
    expect(resolveTemplateVars('{{user}}', <String, String>{}), '');
  });

  // ── time_reminder / workspace_reminder ─────────────────────────────
  test('time_reminder 追加格式含日期/时间/周', () {
    final ctx = TransformContext(now: DateTime(2026, 11, 10, 7, 3));
    final out = applyTransformers('正文',
        <Map<String, dynamic>>[<String, dynamic>{'type': 'time_reminder'}],
        ctx: ctx);
    expect(out, '正文\n\n【时间】2026-11-10 07:03（周二）');
    expect(out.contains('【时间】'), isTrue);
    expect(RegExp(r'\d{4}-\d{2}-\d{2}').hasMatch(out), isTrue);
  });

  test('workspace_reminder 非空目录追加', () {
    final ctx = TransformContext(workspaceDir: '/tmp/ws');
    expect(
        applyTransformers('正文',
            <Map<String, dynamic>>[
              <String, dynamic>{'type': 'workspace_reminder'}
            ],
            ctx: ctx),
        '正文\n\n【工作区】当前工作区：/tmp/ws');
  });

  test('workspace_reminder 空目录不追加', () {
    expect(
        applyTransformers('正文', <Map<String, dynamic>>[
          <String, dynamic>{'type': 'workspace_reminder'}
        ]),
        '正文');
  });

  // ── doc_to_prompt / collapse_blank / trim ──────────────────────────
  test('doc_to_prompt 多文档前置编号', () {
    final out = applyTransformers('问题', <Map<String, dynamic>>[
      <String, dynamic>{
        'type': 'doc_to_prompt',
        'documents': <String>['文档甲内容', '文档乙内容'],
      },
    ]);
    expect(out, '【文档 1】\n文档甲内容\n\n【文档 2】\n文档乙内容\n\n问题');
  });

  test('collapse_blank 把连续 3+ 空行压成 2 行', () {
    expect(
        applyTransformers('a\n\n\n\nb', <Map<String, dynamic>>[
          <String, dynamic>{'type': 'collapse_blank'}
        ]),
        'a\n\nb');
    expect(
        applyTransformers('a\n\nb', <Map<String, dynamic>>[
          <String, dynamic>{'type': 'collapse_blank'}
        ]),
        'a\n\nb');
  });

  test('trim 规则去首尾空白', () {
    expect(
        applyTransformers('  hi \n', <Map<String, dynamic>>[
          <String, dynamic>{'type': 'trim'}
        ]),
        'hi');
  });

  test('多规则串联按序应用', () {
    final ctx = TransformContext(
      now: DateTime(2026, 11, 10, 7, 3),
      workspaceDir: '/ws',
    );
    final out =
        applyTransformers('  A <think>x</think> B  ', <Map<String, dynamic>>[
      <String, dynamic>{
        'type': 'doc_to_prompt',
        'documents': <String>['D']
      },
      <String, dynamic>{'type': 'think_tag'},
      <String, dynamic>{'type': 'trim'},
      <String, dynamic>{'type': 'time_reminder'},
      <String, dynamic>{'type': 'workspace_reminder'},
    ], ctx: ctx);
    expect(out.startsWith('【文档 1】'), isTrue);
    expect(out.contains('<think>'), isFalse);
    expect(out.indexOf('【文档 1】'), lessThan(out.indexOf('【时间】')));
    expect(out.indexOf('【时间】'), lessThan(out.indexOf('【工作区】')));
    expect(out.contains('【时间】2026-11-10 07:03（周二）'), isTrue);
  });

  test('异常/缺失规则字段不抛，返回 String', () {
    final out = applyTransformers('keep', <Map<String, dynamic>>[
      <String, dynamic>{'type': 'regex', 'pattern': null, 'replacement': null},
      <String, dynamic>{'type': 'template', 'vars': null},
      <String, dynamic>{
        'type': 'doc_to_prompt',
        'documents': <Object?>[null, 123, 'ok']
      },
      <String, dynamic>{'type': 'time_reminder'},
      <String, dynamic>{'type': 'workspace_reminder'},
      <String, dynamic>{'type': null},
      <String, dynamic>{'enabled': false},
    ]);
    expect(out, isA<String>());
    expect(out.contains('keep'), isTrue);
    expect(out.contains('【文档 3】'), isTrue);
  });

  // ── defaultRenderConfig ────────────────────────────────────────────
  test('defaultRenderConfig 键完整且默认值正确', () {
    final cfg = defaultRenderConfig();
    expect(cfg.keys.toSet(), <String>{
      'mermaid',
      'code_line_numbers',
      'collapsible_code',
      'quote_highlight',
      'latex',
      'think_expand_lines',
      'font_scale',
    });
    expect(cfg['mermaid'], isTrue);
    expect(cfg['code_line_numbers'], isTrue);
    expect(cfg['collapsible_code'], isFalse);
    expect(cfg['quote_highlight'], isTrue);
    expect(cfg['latex'], isTrue);
    expect(cfg['think_expand_lines'], 5);
    expect(cfg['font_scale'], 1.0);
  });

  // ── normalizeRenderConfig ──────────────────────────────────────────
  test('normalizeRenderConfig raw 非 Map 返回全默认', () {
    expect(normalizeRenderConfig(null), defaultRenderConfig());
    expect(normalizeRenderConfig('nope'), defaultRenderConfig());
    expect(normalizeRenderConfig(123), defaultRenderConfig());
    expect(normalizeRenderConfig(<int>[1, 2]), defaultRenderConfig());
  });

  test("normalizeRenderConfig bool 容错（'false'/0/false/'true'/1）", () {
    final cfg = normalizeRenderConfig(<String, dynamic>{
      'mermaid': 'false',
      'code_line_numbers': 0,
      'quote_highlight': false,
      'latex': 'true',
      'collapsible_code': 1,
    });
    expect(cfg['mermaid'], isFalse);
    expect(cfg['code_line_numbers'], isFalse);
    expect(cfg['quote_highlight'], isFalse);
    expect(cfg['latex'], isTrue);
    expect(cfg['collapsible_code'], isTrue);
  });

  test('normalizeRenderConfig font_scale clamp 0.8..1.6', () {
    expect(normalizeRenderConfig(<String, dynamic>{
      'font_scale': 0.5
    })['font_scale'], 0.8);
    expect(normalizeRenderConfig(<String, dynamic>{
      'font_scale': 2.0
    })['font_scale'], 1.6);
    expect(normalizeRenderConfig(<String, dynamic>{
      'font_scale': '1.25'
    })['font_scale'], 1.25);
    expect(normalizeRenderConfig(<String, dynamic>{
      'font_scale': 'bad'
    })['font_scale'], 1.0);
    expect(normalizeRenderConfig(<String, dynamic>{
      'font_scale': double.nan
    })['font_scale'], 1.0);
  });

  test('normalizeRenderConfig think_expand_lines clamp 0..20', () {
    expect(normalizeRenderConfig(<String, dynamic>{
      'think_expand_lines': -3
    })['think_expand_lines'], 0);
    expect(normalizeRenderConfig(<String, dynamic>{
      'think_expand_lines': 99
    })['think_expand_lines'], 20);
    expect(normalizeRenderConfig(<String, dynamic>{
      'think_expand_lines': '7'
    })['think_expand_lines'], 7);
    expect(normalizeRenderConfig(<String, dynamic>{
      'think_expand_lines': 'x'
    })['think_expand_lines'], 5);
  });

  test('normalizeRenderConfig 未知键忽略', () {
    final cfg = normalizeRenderConfig(<String, dynamic>{
      'unknown_key': 1,
      'another': <String, dynamic>{},
      'mermaid': false,
    });
    expect(cfg.containsKey('unknown_key'), isFalse);
    expect(cfg.containsKey('another'), isFalse);
    expect(cfg['mermaid'], isFalse);
    expect(cfg.length, defaultRenderConfig().length);
  });

  // ── renderConfigSummary ────────────────────────────────────────────
  test('renderConfigSummary 含关键字且默认匹配示例', () {
    final s = renderConfigSummary(defaultRenderConfig());
    expect(s, 'Mermaid 开 · 行号 开 · LaTeX 开 · 折叠 关');
    for (final kw in <String>['Mermaid', '行号', 'LaTeX', '折叠', '开', '关']) {
      expect(s.contains(kw), isTrue, reason: '缺少关键字 $kw');
    }
    expect(
        renderConfigSummary(<String, dynamic>{
          'mermaid': false,
          'collapsible_code': true,
        }),
        'Mermaid 关 · 行号 开 · LaTeX 开 · 折叠 开');
  });

  // ── TransformContext ───────────────────────────────────────────────
  test('TransformContext 支持 const 构造且 now 为非空 DateTime', () {
    const ctx = TransformContext();
    expect(ctx.now, isA<DateTime>());
    expect(ctx.workspaceDir, '');
    expect(ctx.userName, 'user');
    expect(ctx.charName, 'assistant');
    expect(ctx.vars, isEmpty);
  });
}

// v1.4.34 · 审计 2026-11 第三批：web_scraper 正文密度 / 最小工作流引擎。
//
// 断点（深度功能审计报告 §二.5 / §三.9）：
//   - §二.5：无 main/article 容器时整页去标签，导航/菜单文字混入正文；
//   - §三.9：仅 Rust 拓扑原语，无可复用工作流执行引擎。
library;

import 'package:agn_server/web_scraper.dart';
import 'package:agn_server/workflow_engine.dart';
import 'package:test/test.dart';

void main() {
  group('J. web_scraper 正文密度（§二.5）', () {
    test('J1 无 main/article 时导航/菜单被密度阈值过滤', () {
      // 导航区：几乎全是链接标签，文本密度极低
      // 正文区：长文本段，密度高
      final html = '''
<html><head><title>测试页</title></head>
<body>
<div class="nav"><a href="/">首页</a><a href="/a">产品</a><a href="/b">价格</a>
<a href="/c">关于</a><a href="/d">联系</a><a href="/e">博客</a><a href="/f">论坛</a></div>
<div class="menu"><ul><li><a href="/x">X</a></li><li><a href="/y">Y</a></li>
<li><a href="/z">Z</a></li></ul></div>
<p>这里是第一段正文内容，包含足够多的文字来达到正文密度阈值，讲述一个完整的主题，
以便与其他导航元素区分开来，这段文字本身就应该被保留下来。</p>
<p>第二段正文继续详细展开主题，同样包含大量有意义的文本内容，密度远高于导航菜单，
应当出现在抽取结果中而不是被误删掉，这是正文密度算法的核心目标。</p>
<p>第三段正文做总结，文字数量依然可观，密度算法应当全部命中这三段。</p>
</body></html>''';
      final r = extractReadableText(html, maxChars: 100000);
      expect(r.ok, isTrue);
      // 三段正文全部保留
      expect(r.text, contains('第一段正文内容'));
      expect(r.text, contains('第二段正文'));
      expect(r.text, contains('第三段正文'));
      // 导航菜单文本被过滤（密度过低）
      expect(r.text.contains('首页'), isFalse);
      expect(r.text.contains('产品'), isFalse);
      expect(r.text.contains('博客'), isFalse);
    });

    test('J2 有 main 容器时行为不变（只取正文区，零回归）', () {
      final html = '<html><body><main>'
          '<p>正文第一段。</p><p>正文第二段。</p>'
          '</main>'
          '<div class="nav"><a href="/">首页</a><a href="/b">价格</a></div>'
          '</body></html>';
      final r = extractReadableText(html);
      expect(r.text, contains('正文第一段'));
      expect(r.text, contains('正文第二段'));
      expect(r.text.contains('首页'), isFalse, reason: 'main 外的导航不应混入');
    });

    test('J3 简短页面回退整页去标签（不误杀）', () {
      final html = '<html><body><p>短页一句话。</p></body></html>';
      final r = extractReadableText(html);
      expect(r.ok, isTrue);
      expect(r.text, contains('短页一句话'));
    });
  });

  group('K. 最小工作流引擎（§三.9）', () {
    test('K1 顺序执行 + 结果占位符传递', () async {
      final def = WorkflowDef.fromJson(<String, dynamic>{
        'id': 'wf-1',
        'name': '两步工作流',
        'steps': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 's1',
            'tool': 'echo',
            'args': <String, dynamic>{'msg': 'hello'},
          },
          <String, dynamic>{
            'id': 's2',
            'tool': 'echo',
            'args': <String, dynamic>{
              'msg': '\${steps.s1.output} world',
            },
          },
        ],
      });
      final run = await runWorkflow(def, (tool, args) async {
        return <String, dynamic>{
          'success': true,
          'output': args['msg'].toString(),
        };
      });
      expect(run.ok, isTrue);
      expect(run.steps, hasLength(2));
      expect(run.steps[0].result['output'], 'hello');
      expect(run.steps[1].result['output'], 'hello world',
          reason: '占位符应替换为前序输出');
    });

    test('K2 失败停止（on_fail=stop 默认）', () async {
      final def = WorkflowDef.fromJson(<String, dynamic>{
        'id': 'wf-2',
        'name': '失败测试',
        'steps': <Map<String, dynamic>>[
          <String, dynamic>{'id': 's1', 'tool': 'fail'},
          <String, dynamic>{'id': 's2', 'tool': 'echo'},
        ],
      });
      final run = await runWorkflow(def, (tool, args) async {
        if (tool == 'fail') {
          return <String, dynamic>{'success': false, 'error': 'boom'};
        }
        return <String, dynamic>{'success': true, 'output': 'ok'};
      });
      expect(run.ok, isFalse);
      expect(run.stoppedAt, 's1');
      expect(run.steps, hasLength(1), reason: 's2 不应执行');
    });

    test('K3 失败继续（on_fail=continue）', () async {
      final def = WorkflowDef.fromJson(<String, dynamic>{
        'id': 'wf-3',
        'name': '继续测试',
        'on_fail': 'continue',
        'steps': <Map<String, dynamic>>[
          <String, dynamic>{'id': 's1', 'tool': 'fail'},
          <String, dynamic>{'id': 's2', 'tool': 'echo'},
        ],
      });
      final run = await runWorkflow(def, (tool, args) async {
        if (tool == 'fail') {
          return <String, dynamic>{'success': false, 'error': 'boom'};
        }
        return <String, dynamic>{'success': true, 'output': 'ok'};
      });
      expect(run.steps, hasLength(2), reason: 'on_fail=continue 时 s2 应执行');
      expect(run.steps[1].success, isTrue);
    });

    test('K4 when 条件门控（success == true 才执行）', () async {
      final def = WorkflowDef.fromJson(<String, dynamic>{
        'id': 'wf-4',
        'name': '条件测试',
        'steps': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 's1',
            'tool': 'check',
            'args': <String, dynamic>{},
          },
          <String, dynamic>{
            'id': 's2',
            'tool': 'echo',
            'when': 'steps.s1.success == true',
            'args': <String, dynamic>{'msg': 'conditional'},
          },
          <String, dynamic>{
            'id': 's3',
            'tool': 'echo',
            'when': 'steps.s1.success == false',
            'args': <String, dynamic>{'msg': 'never'},
          },
        ],
      });
      final run = await runWorkflow(def, (tool, args) async {
        if (tool == 'check') {
          return <String, dynamic>{'success': true, 'found': 'yes'};
        }
        return <String, dynamic>{'success': true, 'output': args['msg']};
      });
      expect(run.steps[0].success, isTrue);
      // s2 条件满足 → 执行
      expect(run.steps[1].result['skipped'], isNull,
          reason: 'when 为真时应执行');
      // s3 条件不满足 → 跳过
      expect(run.steps[2].result['skipped'], isTrue);
    });

    test('K5 执行器异常捕获为步骤失败（不冒泡）', () async {
      final def = WorkflowDef.fromJson(<String, dynamic>{
        'id': 'wf-5',
        'name': '异常测试',
        'steps': <Map<String, dynamic>>[
          <String, dynamic>{'id': 's1', 'tool': 'throw'},
        ],
      });
      final run = await runWorkflow(def, (tool, args) async {
        throw StateError('executor crashed');
      });
      expect(run.ok, isFalse);
      expect(run.steps[0].error, contains('执行器异常'));
    });
  });
}
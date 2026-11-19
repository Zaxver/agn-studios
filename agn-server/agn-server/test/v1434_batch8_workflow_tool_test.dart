// v1.4.34 · 审计 2026-11 §三.9 接线回归：run_workflow 工具。
//
// 断点：workflow_engine.dart（batch3）建好后完全没接线（grep 零引用），
// 引擎是死代码。本批把引擎暴露为 run_workflow 工具（agent 可编排工具链）。
//
// 验证（自包含，本地 workspace 真实文件操作，不依赖外网）：
//   W1) 正常链：两步 write_file → read_file（占位符引用前序输出）→ 全成；
//   W2) when 门控：条件不满足 → 步骤 skipped（不算失败）；
//   W3) 失败中断：on_fail=stop → 后续步骤不执行；
//   W4) on_fail=continue → 失败后继续执行；
//   W5) 缺 steps → 如实拒绝；步骤数 >16 → 拒绝防失控。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late LlmService llm;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v1434-batch8-');
    final store = Store(tmp.path)..seed();
    llm = LlmService(store);
    llm.terminalReady = true;
    llm.workspaceBound = true; // write_file/read_file 走 workspaceBound 门控
    // write_file 属确认门控工具；测试环境无前端 bridge，关闭确认弹窗
    final agent = Map<String, dynamic>.from(store.config['agent'] as Map);
    agent['tool_confirm'] = false;
    store.config['agent'] = agent;
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('W1 正常链：write → read 前序输出引用', () async {
    final r = await llm.runToolForTest('run_workflow', <String, dynamic>{
      'name': 'demo',
      'steps': [
        {
          'id': 's1',
          'tool': 'write_file',
          'args': {'path': 'a.txt', 'content': 'hello-workflow'},
        },
        {
          'id': 's2',
          'tool': 'read_file',
          'args': {'path': 'a.txt'},
        },
      ],
    });
    expect(r['success'], isTrue, reason: '${r['output']}');
    final out = jsonDecode(r['output'] as String) as Map<String, dynamic>;
    expect(out['ok'], isTrue);
    expect(out['stopped_at'], '');
    final steps = (out['steps'] as List).cast<Map<String, dynamic>>();
    expect(steps, hasLength(2));
    expect(steps[0]['success'], isTrue);
    expect(steps[1]['success'], isTrue);
    expect((steps[1]['result']?['output'] ?? '').toString(),
        contains('hello-workflow'));
  });

  test('W2 when 门控：条件不满足 → skipped', () async {
    final r = await llm.runToolForTest('run_workflow', <String, dynamic>{
      'name': 'gated',
      'steps': [
        {
          'id': 's1',
          'tool': 'write_file',
          'args': {'path': 'b.txt', 'content': 'x'},
        },
        {
          'id': 's2',
          'tool': 'write_file',
          'args': {'path': 'skipped.txt', 'content': 'y'},
          'when': 'steps.s1.success == false',
        },
      ],
    });
    expect(r['success'], isTrue);
    final out = jsonDecode(r['output'] as String) as Map<String, dynamic>;
    final steps = (out['steps'] as List).cast<Map<String, dynamic>>();
    expect(steps[1]['result']['skipped'], isTrue);
    // skipped 的文件不应被写入
    expect(File('${tmp.path}/workspace/skipped.txt').existsSync(), isFalse);
  });

  test('W3 失败中断：on_fail=stop', () async {
    final r = await llm.runToolForTest('run_workflow', <String, dynamic>{
      'name': 'failsafe',
      'on_fail': 'stop',
      'steps': [
        {
          'id': 's1',
          'tool': 'read_file',
          'args': {'path': 'nonexistent-file.txt'},
        },
        {
          'id': 's2',
          'tool': 'write_file',
          'args': {'path': 'after-fail.txt', 'content': 'z'},
        },
      ],
    });
    // 整体：s1 失败 → stop → s2 未执行
    final out = jsonDecode(r['output'] as String) as Map<String, dynamic>;
    expect(out['ok'], isFalse);
    expect(out['stopped_at'], 's1');
    final steps = (out['steps'] as List).cast<Map<String, dynamic>>();
    expect(steps, hasLength(1));
    expect(steps[0]['success'], isFalse);
    expect(File('${tmp.path}/workspace/after-fail.txt').existsSync(), isFalse);
  });

  test('W4 on_fail=continue → 失败后继续', () async {
    final r = await llm.runToolForTest('run_workflow', <String, dynamic>{
      'name': 'keepgoing',
      'on_fail': 'continue',
      'steps': [
        {
          'id': 's1',
          'tool': 'read_file',
          'args': {'path': 'nonexistent-file.txt'},
        },
        {
          'id': 's2',
          'tool': 'write_file',
          'args': {'path': 'recovered.txt', 'content': 'still-ran'},
        },
      ],
    });
    final out = jsonDecode(r['output'] as String) as Map<String, dynamic>;
    final steps = (out['steps'] as List).cast<Map<String, dynamic>>();
    expect(steps, hasLength(2));
    expect(steps[0]['success'], isFalse);
    expect(steps[1]['success'], isTrue);
    expect(File('${tmp.path}/workspace/recovered.txt').existsSync(), isTrue);
  });

  test('W5 防失控：缺 steps / 超 16 步 → 拒绝', () async {
    final noSteps = await llm.runToolForTest('run_workflow',
        <String, dynamic>{'name': 'bad'});
    expect(noSteps['success'], isFalse);
    expect(noSteps['output'], contains('steps'));

    final tooMany = <String, dynamic>{
      'name': 'long',
      'steps': [
        for (var i = 0; i < 17; i++)
          {'id': 's$i', 'tool': 'write_file', 'args': {}},
      ],
    };
    final r2 = await llm.runToolForTest('run_workflow', tooMany);
    expect(r2['success'], isFalse);
    expect(r2['output'], contains('16'));
  });
}
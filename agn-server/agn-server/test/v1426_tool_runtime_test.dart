// v1.4.26：工具运行时纯函数层（编排/Hook/沙箱/统计/后台任务）回归测试。
import 'package:agn_server/tool_runtime.dart';
import 'package:test/test.dart';

void main() {
  // ---- runtimePlanFor / ToolRuntimePlan ----

  test('runtimePlanFor 默认值', () {
    final p = runtimePlanFor('read_file', <String, dynamic>{});
    expect(p.tool, 'read_file');
    expect(p.timeoutSeconds, 20);
    expect(p.maxRetries, 0);
    expect(p.backoffMs, 300);
    expect(p.cancellable, isTrue);
    expect(p.policy, 'ask');
  });

  test('runtimePlanFor 自定义 timeout/retries', () {
    final p = runtimePlanFor('run_command', <String, dynamic>{
      'tool_timeouts': {'run_command': 45},
      'tool_retries': {'run_command': 3},
    });
    expect(p.timeoutSeconds, 45);
    expect(p.maxRetries, 3);
    // 字符串数字也应可解析
    final q = runtimePlanFor('x', <String, dynamic>{
      'tool_timeouts': {'x': '60'},
      'tool_retries': {'x': '2'},
    });
    expect(q.timeoutSeconds, 60);
    expect(q.maxRetries, 2);
  });

  test('runtimePlanFor clamp 边界', () {
    final p = runtimePlanFor('x', <String, dynamic>{
      'tool_timeouts': {'x': 9999},
      'tool_retries': {'x': 99},
      'tool_backoff_ms': 99999,
    });
    expect(p.timeoutSeconds, 300);
    expect(p.maxRetries, 5);
    expect(p.backoffMs, 5000);

    final low = runtimePlanFor('y', <String, dynamic>{
      'tool_timeouts': {'y': 0},
      'tool_retries': {'y': -7},
      'tool_backoff_ms': -100,
    });
    expect(low.timeoutSeconds, 1);
    expect(low.maxRetries, 0);
    expect(low.backoffMs, 0);
  });

  test('runtimePlanFor backoff 默认/自定义', () {
    expect(runtimePlanFor('a', <String, dynamic>{}).backoffMs, 300);
    expect(
        runtimePlanFor('a', <String, dynamic>{'tool_backoff_ms': 750})
            .backoffMs,
        750);
    expect(
        runtimePlanFor('a', <String, dynamic>{'tool_backoff_ms': '1200'})
            .backoffMs,
        1200);
  });

  test('runtimePlanFor policy 来自 permissions', () {
    final p = runtimePlanFor('write_file', <String, dynamic>{
      'permissions': {
        'default': 'deny',
        'per_tool': {'write_file': 'allow'},
      },
    });
    expect(p.policy, 'allow');

    final q = runtimePlanFor('other', <String, dynamic>{
      'permissions': {'default': 'deny'},
    });
    expect(q.policy, 'deny');
  });

  test('runtimePlanFor cancellable 列表规则', () {
    final cfg = <String, dynamic>{
      'tool_cancellable': ['read_file'],
    };
    expect(runtimePlanFor('read_file', cfg).cancellable, isTrue);
    expect(runtimePlanFor('write_file', cfg).cancellable, isFalse);
    expect(
        runtimePlanFor('write_file', <String, dynamic>{}).cancellable, isTrue);
  });

  test('ToolRuntimePlan.toJson 字段完整', () {
    final j = runtimePlanFor('t', <String, dynamic>{
      'tool_timeouts': {'t': 9},
    }).toJson();
    expect(j['tool'], 't');
    expect(j['timeoutSeconds'], 9);
    expect(j['maxRetries'], 0);
    expect(j['backoffMs'], 300);
    expect(j['cancellable'], isTrue);
    expect(j['policy'], 'ask');
  });

  // ---- applyPreHooks ----

  test('applyPreHooks 顺序 drop → rename → set', () {
    final args = <String, dynamic>{'a': 1, 'b': 2, 'c': 3};
    final hooks = <Map<String, dynamic>>[
      {
        'tool': '*',
        'phase': 'pre',
        'enabled': true,
        'drop': ['b'],
        'rename': {'a': 'a2'},
        'set': {'a2': 99, 'd': 4},
      },
    ];
    final r = applyPreHooks('x', args, hooks);
    expect(r['a'], isNull);
    expect(r['a2'], 99);
    expect(r['b'], isNull);
    expect(r['c'], 3);
    expect(r['d'], 4);
  });

  test('applyPreHooks 不改原 args', () {
    final args = <String, dynamic>{'a': 1, 'b': 2};
    final hooks = <Map<String, dynamic>>[
      {
        'tool': '*',
        'phase': 'pre',
        'enabled': true,
        'set': {'c': 3},
        'drop': ['b'],
      },
    ];
    final r = applyPreHooks('x', args, hooks);
    expect(identical(r, args), isFalse);
    expect(args, {'a': 1, 'b': 2});
    expect(r, {'a': 1, 'c': 3});
  });

  test('applyPreHooks 工具匹配 * 与具体名', () {
    final hooks = <Map<String, dynamic>>[
      {'tool': '*', 'phase': 'pre', 'enabled': true, 'set': {'all': 1}},
      {
        'tool': 'write_file',
        'phase': 'pre',
        'enabled': true,
        'set': {'w': 1}
      },
    ];
    final r1 = applyPreHooks('read_file', <String, dynamic>{}, hooks);
    expect(r1['all'], 1);
    expect(r1['w'], isNull);
    final r2 = applyPreHooks('write_file', <String, dynamic>{}, hooks);
    expect(r2['all'], 1);
    expect(r2['w'], 1);
  });

  test('applyPreHooks 跳过 enabled=false / 非 pre / 非法项', () {
    final hooks = <Map<String, dynamic>>[
      {
        'tool': '*',
        'phase': 'pre',
        'enabled': false,
        'set': {'bad': 1}
      },
      {
        'tool': '*',
        'phase': 'post',
        'enabled': true,
        'set': {'bad2': 1}
      },
      {
        'tool': 123,
        'phase': 'pre',
        'enabled': true,
        'set': {'bad3': 1}
      },
      {
        'tool': 'other',
        'phase': 'pre',
        'enabled': true,
        'set': {'bad4': 1}
      },
      {
        'tool': 'read_file',
        'phase': 'pre',
        'enabled': true,
        'set': {'ok': 1}
      },
    ];
    final r = applyPreHooks('read_file', <String, dynamic>{}, hooks);
    expect(r['bad'], isNull);
    expect(r['bad2'], isNull);
    expect(r['bad3'], isNull);
    expect(r['bad4'], isNull);
    expect(r['ok'], 1);
  });

  // ---- applyPostHooks ----

  test('applyPostHooks replace', () {
    final hooks = <Map<String, dynamic>>[
      {
        'tool': '*',
        'phase': 'post',
        'enabled': true,
        'replace': {'foo': 'bar', 'x': 'X'},
      },
    ];
    expect(applyPostHooks('t', 'foo x foo', hooks), 'bar X bar');
  });

  test('applyPostHooks truncate 截断并标记', () {
    final hooks = <Map<String, dynamic>>[
      {'tool': '*', 'phase': 'post', 'enabled': true, 'truncate': 3},
    ];
    expect(applyPostHooks('t', 'abcdef', hooks), 'abc…（已截断）');
    // 未超长时不截断、不加标记
    expect(applyPostHooks('t', 'ab', hooks), 'ab');
  });

  test('applyPostHooks prefix + suffix', () {
    final hooks = <Map<String, dynamic>>[
      {
        'tool': '*',
        'phase': 'post',
        'enabled': true,
        'prefix': '[',
        'suffix': ']',
      },
    ];
    expect(applyPostHooks('t', 'body', hooks), '[body]');
  });

  test('applyPostHooks 顺序 replace → truncate → prefix/suffix', () {
    final hooks = <Map<String, dynamic>>[
      {
        'tool': '*',
        'phase': 'post',
        'enabled': true,
        'replace': {'x': 'abcdefgh'},
        'truncate': 4,
        'prefix': '[',
        'suffix': ']',
      },
    ];
    expect(applyPostHooks('t', 'x', hooks), '[abcd…（已截断）]');
  });

  test('applyPostHooks 多 hook 累积 + enabled=false 跳过', () {
    final hooks = <Map<String, dynamic>>[
      {
        'tool': '*',
        'phase': 'post',
        'enabled': true,
        'prefix': '<',
        'suffix': '>'
      },
      {
        'tool': '*',
        'phase': 'post',
        'enabled': false,
        'prefix': 'X',
      },
      {
        'tool': '*',
        'phase': 'post',
        'enabled': true,
        'prefix': '{',
        'suffix': '}'
      },
    ];
    expect(applyPostHooks('t', 'body', hooks), '{<body>}');
  });

  // ---- isPathAllowed ----

  test('isPathAllowed path 落在 root 下', () {
    expect(isPathAllowed('/srv/app', '/srv/app/data/file.txt', []), isTrue);
    expect(isPathAllowed('/srv/app', '/srv/app', []), isTrue);
    expect(isPathAllowed('/srv/app', '/srv/app//a/./b', []), isTrue);
  });

  test('isPathAllowed .. 逃逸一律 false', () {
    expect(isPathAllowed('/srv/app', '/srv/app/../secret', []), isFalse);
    expect(isPathAllowed('/srv/app', '../etc/passwd', []), isFalse);
    expect(isPathAllowed('/srv/app', '/srv/app/a/../../x', []), isFalse);
    // 不逃逸的内部 .. 允许
    expect(isPathAllowed('/srv/app', '/srv/app/a/../b', []), isTrue);
  });

  test('isPathAllowed allowedRoots 任一命中', () {
    expect(isPathAllowed('/srv/app', '/opt/data/x.txt', ['/opt/data']), isTrue);
    expect(isPathAllowed('/srv/app', '/tmp/x.txt', ['/opt/data']), isFalse);
  });

  test('isPathAllowed 反斜杠与大小写不敏感', () {
    expect(
        isPathAllowed('C:\\Work\\App', 'c:\\work\\app\\src\\main.dart', []),
        isTrue);
    expect(isPathAllowed('/SRV/App', '/srv/app/data/x', []), isTrue);
  });

  test('isPathAllowed 空 root 只按 allowedRoots 判断', () {
    expect(isPathAllowed('', '/data/x', ['/data']), isTrue);
    expect(isPathAllowed('', '/data/x', []), isFalse);
    expect(isPathAllowed('', '/other/x', ['/data']), isFalse);
  });

  test('isPathAllowed 路径段边界不误判', () {
    expect(isPathAllowed('/srv/app', '/srv/application/x', []), isFalse);
  });

  // ---- ToolStats ----

  test('ToolStats record/snapshot', () {
    final s = ToolStats();
    s.record('read_file', success: true, durationMs: 100);
    s.record('read_file', success: false, durationMs: 300);
    s.record('write_file', success: true, durationMs: 200);
    final snap = s.snapshot();
    expect(snap['total'], 3);
    expect(snap['success'], 2);
    expect(snap['failed'], 1);
    expect(snap['avg_ms'], 200);
    final by = snap['by_tool'] as Map;
    expect(by['read_file']['total'], 2);
    expect(by['read_file']['success'], 1);
    expect(by['read_file']['failed'], 1);
    expect(by['read_file']['avg_ms'], 200);
    expect(by['write_file']['total'], 1);
    expect(by['write_file']['avg_ms'], 200);
  });

  test('ToolStats reset 清零', () {
    final s = ToolStats();
    s.record('t', success: true, durationMs: 50);
    s.reset();
    final snap = s.snapshot();
    expect(snap['total'], 0);
    expect(snap['success'], 0);
    expect(snap['failed'], 0);
    expect(snap['avg_ms'], 0);
    expect((snap['by_tool'] as Map).isEmpty, isTrue);
  });

  test('ToolStats 空快照 avg_ms=0', () {
    final snap = ToolStats().snapshot();
    expect(snap['total'], 0);
    expect(snap['avg_ms'], 0);
  });

  // ---- BackgroundTask ----

  test('BackgroundTask withState 返回新实例并保留字段', () {
    const t = BackgroundTask(
      id: 'b1',
      tool: 'build',
      state: 'running',
      startedAtMs: 1000,
      output: 'partial',
    );
    final t2 = t.withState('done', output: 'ok', finishedAtMs: 2500);
    expect(t.state, 'running');
    expect(t2.id, 'b1');
    expect(t2.tool, 'build');
    expect(t2.state, 'done');
    expect(t2.output, 'ok');
    expect(t2.startedAtMs, 1000);
    expect(t2.finishedAtMs, 2500);
    // 不传 output / finishedAtMs 时保留旧值
    final t3 = t.withState('failed');
    expect(t3.output, 'partial');
    expect(t3.finishedAtMs, isNull);
  });

  test('BackgroundTask isTerminal 状态判定', () {
    BackgroundTask mk(String s) => BackgroundTask(
        id: 'a', tool: 't', state: s, startedAtMs: 0);
    expect(mk('pending').isTerminal, isFalse);
    expect(mk('running').isTerminal, isFalse);
    expect(mk('done').isTerminal, isTrue);
    expect(mk('failed').isTerminal, isTrue);
    expect(mk('cancelled').isTerminal, isTrue);
  });

  test('BackgroundTask toJson 字段', () {
    const t = BackgroundTask(
      id: 'b1',
      tool: 'x',
      state: 'done',
      output: 'hi',
      startedAtMs: 100,
      finishedAtMs: 200,
    );
    final j = t.toJson();
    expect(j['id'], 'b1');
    expect(j['tool'], 'x');
    expect(j['state'], 'done');
    expect(j['output'], 'hi');
    expect(j['startedAtMs'], 100);
    expect(j['finishedAtMs'], 200);
  });

  // ---- BackgroundTaskBoard ----

  test('BackgroundTaskBoard start/get', () {
    final b = BackgroundTaskBoard();
    final t = b.start('build', nowMs: 1000);
    expect(t.state, 'running');
    expect(t.tool, 'build');
    expect(t.startedAtMs, 1000);
    expect(t.id.isNotEmpty, isTrue);
    expect(b.get(t.id)!.tool, 'build');
    expect(b.get('nope'), isNull);
  });

  test('BackgroundTaskBoard finish 生成结束通知', () {
    final b = BackgroundTaskBoard();
    final t = b.start('sync', nowMs: 100);
    expect(b.pendingNotifications(), isEmpty); // running 非 terminal
    expect(b.finish(t.id, 'done', 'all good', nowMs: 500), isTrue);
    final notes = b.pendingNotifications();
    expect(notes.length, 1);
    expect(notes[0]['id'], t.id);
    expect(notes[0]['tool'], 'sync');
    expect(notes[0]['state'], 'done');
    expect(notes[0]['output'], 'all good');
    expect(notes[0]['title'], isA<String>());
    expect(notes[0]['body'], isA<String>());
    expect(b.get(t.id)!.finishedAtMs, 500);
    expect(b.finish('nope', 'done', '', nowMs: 1), isFalse);
  });

  test('BackgroundTaskBoard cancel 与 pendingNotifications 幂等', () {
    final b = BackgroundTaskBoard();
    final t = b.start('job', nowMs: 10);
    expect(b.cancel(t.id, nowMs: 20), isTrue);
    expect(b.get(t.id)!.state, 'cancelled');
    expect(b.get(t.id)!.isTerminal, isTrue);
    final first = b.pendingNotifications();
    expect(first.length, 1);
    expect(first[0]['state'], 'cancelled');
    expect(b.pendingNotifications(), isEmpty); // 第二次返回空
    expect(b.cancel('nope', nowMs: 1), isFalse);
  });

  test('BackgroundTaskBoard size', () {
    final b = BackgroundTaskBoard();
    expect(b.size, 0);
    b.start('a', nowMs: 1);
    b.start('b', nowMs: 2);
    b.start('c', nowMs: 3);
    expect(b.size, 3);
  });

  // ---- toolProgressLine ----

  test('toolProgressLine 含工具/状态/用时', () {
    expect(toolProgressLine('read_file', 'running', elapsedMs: 120),
        '工具 read_file：running（用时 120ms）');
    expect(toolProgressLine('write_file', 'done'), '工具 write_file：done');
  });
}

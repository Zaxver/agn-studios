// v1.4.30：并行对话 —— Zone 请求级隔离 + 会话级生成任务表。
// 覆盖：跨 await 的 Zone 传播、两个交错 async Zone 零串扰、无 Zone 回落 null、
// 任务表并发上限 / 状态机 / 取消 / 幂等 / summary 计数 / 可注入 now 的超时清理 /
// tagEvent 不覆盖语义。零新 pub 依赖。
import 'dart:async';
import 'package:agn_server/version.dart' show agnSoftwareVersion;

import 'package:agn_server/llm_context.dart';
import 'package:agn_server/parallel_chat.dart';
import 'package:test/test.dart';

/// 两个 Zone 交错执行（多次 await Future.delayed），各自采样自己的上下文字段。
/// 若 Zone 值没有随 async 链路传播 / 发生串扰，采样序列会立刻暴露。
Future<Map<String, List<String>>> _interleave(
    LlmRequestContext a, LlmRequestContext b) async {
  Future<List<String>> trace(LlmRequestContext ctx, String tag) {
    return runWithLlmContext(ctx, () async {
      final out = <String>[];
      out.add('$tag:${currentLlmContext()!.clientEnv['env']}');
      await Future<void>.delayed(const Duration(milliseconds: 1));
      out.add('$tag:${currentLlmContext()!.workspaceBound}');
      await Future<void>.delayed(const Duration(milliseconds: 1));
      out.add('$tag:${currentLlmContext()!.terminalMode}');
      await Future<void>.delayed(const Duration(milliseconds: 1));
      out.add(
          '$tag:${currentLlmContext()!.debugLevel}:${currentLlmContext()!.terminalReady}');
      return out;
    });
  }

  final rs = await Future.wait([trace(a, 'A'), trace(b, 'B')]);
  return <String, List<String>>{'A': rs[0], 'B': rs[1]};
}

void main() {
  // ------------------------------------------------------------------
  group('LlmRequestContext / toJson', () {
    test('1 默认值与契约一致', () {
      const c = LlmRequestContext();
      expect(c.debugLevel, 'normal');
      expect(c.clientEnv, isEmpty);
      expect(c.workspaceBound, isFalse);
      expect(c.terminalReady, isFalse);
      expect(c.terminalMode, 'builtin');
      expect(c.terminalLogger, isNull);
    });

    test('2 自定义字段全部保留', () {
      void logger(String cmd, String out) {}
      final c = LlmRequestContext(
        debugLevel: 'root',
        clientEnv: <String, dynamic>{'battery_level': 87},
        workspaceBound: true,
        terminalReady: true,
        terminalMode: 'termux',
        terminalLogger: logger,
      );
      expect(c.debugLevel, 'root');
      expect(c.clientEnv['battery_level'], 87);
      expect(c.workspaceBound, isTrue);
      expect(c.terminalReady, isTrue);
      expect(c.terminalMode, 'termux');
      expect(identical(c.terminalLogger, logger), isTrue);
    });

    test('3 toJson 不含 terminalLogger（键集合固定 6 项）', () {
      void logger(String cmd, String out) {}
      final j = LlmRequestContext(terminalLogger: logger).toJson();
      expect(j.containsKey('terminalLogger'), isFalse);
      expect(j.containsKey('terminal_logger'), isFalse);
      expect(j.keys.toSet(), <String>{
        'conv_id',
        'debug_level',
        'client_env',
        'workspace_bound',
        'terminal_ready',
        'terminal_mode',
      });
    });

    test('4 toJson 值正确', () {
      final j = LlmRequestContext(
        debugLevel: 'shizuku',
        clientEnv: <String, dynamic>{'k': 'v'},
        workspaceBound: true,
        terminalReady: true,
        terminalMode: 'termux',
      ).toJson();
      expect(j['debug_level'], 'shizuku');
      expect(j['client_env']['k'], 'v');
      expect(j['workspace_bound'], isTrue);
      expect(j['terminal_ready'], isTrue);
      expect(j['terminal_mode'], 'termux');
    });

    test('5 toJson 每次返回新 Map', () {
      final c = LlmRequestContext();
      expect(identical(c.toJson(), c.toJson()), isFalse);
    });
  });

  // ------------------------------------------------------------------
  group('currentLlmContext 无 Zone / 回落', () {
    test('6 无 Zone 包裹时返回 null（旧行为完全保留）', () {
      expect(currentLlmContext(), isNull);
    });

    test('7 普通 runZoned（无本模块 zoneValue）仍返回 null', () {
      final r = runZoned(() => currentLlmContext(),
          zoneValues: const <Object?, Object?>{'other': 1});
      expect(r, isNull);
    });
  });

  // ------------------------------------------------------------------
  group('runWithLlmContext 同步 / 嵌套 / 泛型', () {
    test('8 同步 body 内读到同一 ctx，返回值透传', () {
      final c = LlmRequestContext(debugLevel: 'root');
      final r = runWithLlmContext<String>(c, () {
        expect(identical(currentLlmContext(), c), isTrue);
        return currentLlmContext()!.debugLevel;
      });
      expect(r, 'root');
    });

    test('9 嵌套 Zone：内层覆盖外层，退出后恢复外层', () {
      final outer = LlmRequestContext(clientEnv: <String, dynamic>{'e': 'O'});
      final inner = LlmRequestContext(clientEnv: <String, dynamic>{'e': 'I'});
      final seen = runWithLlmContext<List<LlmRequestContext?>>(outer, () {
        final before = currentLlmContext();
        final inside = runWithLlmContext<LlmRequestContext?>(
            inner, () => currentLlmContext());
        return <LlmRequestContext?>[before, inside, currentLlmContext()];
      });
      expect(identical(seen[0], outer), isTrue);
      expect(identical(seen[1], inner), isTrue);
      expect(identical(seen[2], outer), isTrue);
    });

    test('10 body 抛出的异常向外传播（Zone 不吞异常）', () {
      final c = LlmRequestContext();
      expect(
        () => runWithLlmContext<int>(c, () => throw StateError('boom')),
        throwsA(isA<StateError>()),
      );
    });

    test('11 泛型返回 Future 的结果原样透传', () async {
      final c = LlmRequestContext(terminalMode: 'termux');
      final mode = await runWithLlmContext<Future<String>>(c, () async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return currentLlmContext()!.terminalMode;
      });
      expect(mode, 'termux');
    });
  });

  // ------------------------------------------------------------------
  group('Zone 跨 await 隔离（核心）', () {
    test('12 两个交错 async Zone：clientEnv 零串扰', () async {
      final a = LlmRequestContext(clientEnv: <String, dynamic>{'env': 'A'});
      final b = LlmRequestContext(clientEnv: <String, dynamic>{'env': 'B'});
      final r = await _interleave(a, b);
      expect(r['A']![0], 'A:A');
      expect(r['B']![0], 'B:B');
    });

    test('13 两个交错 async Zone：workspaceBound 零串扰', () async {
      final a = LlmRequestContext(workspaceBound: true);
      final b = LlmRequestContext(workspaceBound: false);
      final r = await _interleave(a, b);
      expect(r['A']![1], 'A:true');
      expect(r['B']![1], 'B:false');
    });

    test('14 两个交错 async Zone：terminalMode 零串扰', () async {
      final a = LlmRequestContext(terminalMode: 'termux');
      final b = LlmRequestContext(terminalMode: 'builtin');
      final r = await _interleave(a, b);
      expect(r['A']![2], 'A:termux');
      expect(r['B']![2], 'B:builtin');
    });

    test('15 两个交错 async Zone：debugLevel / terminalReady 零串扰', () async {
      final a = LlmRequestContext(debugLevel: 'root', terminalReady: true);
      final b = LlmRequestContext(debugLevel: 'normal', terminalReady: false);
      final r = await _interleave(a, b);
      expect(r['A']![3], 'A:root:true');
      expect(r['B']![3], 'B:normal:false');
    });

    test('16 完整交错采样序列逐项精确（零串扰总校验）', () async {
      final a = LlmRequestContext(
        clientEnv: <String, dynamic>{'env': 'A'},
        workspaceBound: true,
        terminalMode: 'termux',
        debugLevel: 'root',
        terminalReady: true,
      );
      final b = LlmRequestContext(
        clientEnv: <String, dynamic>{'env': 'B'},
        workspaceBound: false,
        terminalMode: 'builtin',
        debugLevel: 'normal',
        terminalReady: false,
      );
      final r = await _interleave(a, b);
      expect(r['A'], <String>['A:A', 'A:true', 'A:termux', 'A:root:true']);
      expect(
          r['B'], <String>['B:B', 'B:false', 'B:builtin', 'B:normal:false']);
    });

    test('17 跨多个 await 后仍返回同一 ctx 实例（identical）', () async {
      final c = LlmRequestContext(clientEnv: <String, dynamic>{'e': 'X'});
      await runWithLlmContext(c, () async {
        for (var i = 0; i < 4; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
          expect(identical(currentLlmContext(), c), isTrue);
        }
      });
      expect(currentLlmContext(), isNull);
    });

    test('18 Future.then 微任务回调仍携带 ctx', () async {
      final c = LlmRequestContext(workspaceBound: true);
      final got = await runWithLlmContext<Future<LlmRequestContext?>>(
        c,
        () => Future<int>.value(1)
            .then((_) => currentLlmContext())
            .then((v) => v),
      );
      expect(identical(got, c), isTrue);
      expect(got!.workspaceBound, isTrue);
    });

    test('19 terminalLogger 函数句柄在 Zone 内可调用', () async {
      final logs = <String>[];
      final c = LlmRequestContext(
          terminalLogger: (cmd, out) => logs.add('$cmd|$out'));
      await runWithLlmContext(c, () async {
        await Future<void>.delayed(Duration.zero);
        currentLlmContext()!.terminalLogger!('ls', 'a.txt');
      });
      expect(logs, <String>['ls|a.txt']);
    });

    test('20 三个并发独立 Zone 同时运行互不影响', () async {
      Future<String> job(String env) => runWithLlmContext<Future<String>>(
            LlmRequestContext(clientEnv: <String, dynamic>{'env': env}),
            () async {
              await Future<void>.delayed(const Duration(milliseconds: 1));
              final first = currentLlmContext()!.clientEnv['env'];
              await Future<void>.delayed(const Duration(milliseconds: 1));
              return '$first:${currentLlmContext()!.clientEnv['env']}';
            },
          );
      final r = await Future.wait([job('x'), job('y'), job('z')]);
      expect(r, <String>['x:x', 'y:y', 'z:z']);
    });
  });

  // ------------------------------------------------------------------
  group('ParallelChatRegistry 构造 / 上限', () {
    test('21 空表 summary 计数精确、version=1.4.30', () {
      final s = ParallelChatRegistry().summary();
      expect(s['ok'], isTrue);
      expect(s['total'], 0);
      expect(s['active'], 0);
      expect(s['max_concurrent'], 3);
      expect(s['running'], 0);
      expect(s['cancelling'], 0);
      expect(s['done'], 0);
      expect(s['failed'], 0);
      expect(s['version'], agnSoftwareVersion);
      expect(s['tasks'], isEmpty);
    });

    test('22 自定义 / 下限保护 maxConcurrent', () {
      expect(ParallelChatRegistry(maxConcurrent: 5).maxConcurrent, 5);
      expect(ParallelChatRegistry(maxConcurrent: 0).maxConcurrent, 1);
    });

    test('23 setMaxConcurrent 合法 1..8 / 越界不修改', () {
      final reg = ParallelChatRegistry();
      expect(reg.maxConcurrent, 3);
      expect(reg.setMaxConcurrent(6), isTrue);
      expect(reg.maxConcurrent, 6);
      expect(reg.setMaxConcurrent(1), isTrue);
      expect(reg.setMaxConcurrent(8), isTrue);
      expect(reg.setMaxConcurrent(0), isFalse);
      expect(reg.setMaxConcurrent(9), isFalse);
      expect(reg.maxConcurrent, 8);
    });
  });

  // ------------------------------------------------------------------
  group('tryAcquire', () {
    test('24 首个登记成功：queued / model 默认空 / active', () {
      final reg = ParallelChatRegistry();
      expect(reg.tryAcquire('a'), isTrue);
      final t = reg.byId('a')!;
      expect(t.state, ParallelTaskState.queued);
      expect(t.model, '');
      expect(t.active, isTrue);
    });

    test('25 model 字段传递并进入 toJson', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a', model: 'gpt-x');
      expect(reg.byId('a')!.model, 'gpt-x');
      expect(reg.byId('a')!.toJson()['model'], 'gpt-x');
    });

    test('26 并发上限拒绝；finish 后名额恢复', () {
      final reg = ParallelChatRegistry(maxConcurrent: 2);
      expect(reg.tryAcquire('a'), isTrue);
      expect(reg.tryAcquire('b'), isTrue);
      expect(reg.tryAcquire('c'), isFalse);
      expect(reg.summary()['total'], 2);
      reg.finish('a');
      expect(reg.tryAcquire('c'), isTrue);
    });

    test('27 同 convId active 时重复 tryAcquire 返回 false', () {
      final reg = ParallelChatRegistry();
      expect(reg.tryAcquire('a'), isTrue);
      expect(reg.tryAcquire('a'), isFalse);
      expect(reg.summary()['total'], 1);
    });

    test('28 同 convId 终态后可覆盖重建（回到 queued）', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a', model: 'old');
      reg.finish('a');
      expect(reg.tryAcquire('a', model: 'new'), isTrue);
      expect(reg.byId('a')!.state, ParallelTaskState.queued);
      expect(reg.byId('a')!.model, 'new');
      expect(reg.summary()['total'], 1);
    });
  });

  // ------------------------------------------------------------------
  group('状态机 / 取消 / 幂等', () {
    test('29 markRunning 仅 queued→running；重复/不存在/终态 false', () {
      final reg = ParallelChatRegistry();
      expect(reg.markRunning('nope'), isFalse);
      reg.tryAcquire('a');
      expect(reg.markRunning('a'), isTrue);
      expect(reg.byId('a')!.state, ParallelTaskState.running);
      expect(reg.markRunning('a'), isFalse);
      reg.finish('a');
      expect(reg.markRunning('a'), isFalse);
    });

    test('30 cancel：queued→cancelling，isCancelled=true，仍占名额', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a');
      expect(reg.cancel('a'), isTrue);
      expect(reg.byId('a')!.state, ParallelTaskState.cancelling);
      expect(reg.isCancelled('a'), isTrue);
      expect(reg.byId('a')!.active, isTrue);
      expect(reg.summary()['cancelling'], 1);
    });

    test('31 cancel running 合法；重复 cancel 幂等', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a');
      reg.markRunning('a');
      expect(reg.cancel('a'), isTrue);
      expect(reg.cancel('a'), isTrue);
      expect(reg.byId('a')!.state, ParallelTaskState.cancelling);
    });

    test('32 cancel 不存在 / 终态返回 false；isCancelled 对应 false', () {
      final reg = ParallelChatRegistry();
      expect(reg.cancel('missing'), isFalse);
      expect(reg.isCancelled('missing'), isFalse);
      reg.tryAcquire('a');
      reg.finish('a');
      expect(reg.cancel('a'), isFalse);
      expect(reg.isCancelled('a'), isFalse);
    });

    test('33 finish 各路径：done / failed / 终态幂等 / 不存在不抛', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a');
      reg.finish('a');
      expect(reg.byId('a')!.state, ParallelTaskState.done);
      reg.finish('a', failed: true);
      expect(reg.byId('a')!.state, ParallelTaskState.done,
          reason: '终态不可再变');
      reg.tryAcquire('b');
      reg.finish('b', failed: true);
      expect(reg.byId('b')!.state, ParallelTaskState.failed);
      reg.tryAcquire('c');
      reg.cancel('c');
      reg.finish('c');
      expect(reg.byId('c')!.state, ParallelTaskState.done);
      expect(() => reg.finish('missing'), returnsNormally);
    });

    test('34 release 幂等且释放并发名额', () {
      final reg = ParallelChatRegistry(maxConcurrent: 1);
      expect(reg.tryAcquire('a'), isTrue);
      expect(reg.tryAcquire('b'), isFalse);
      reg.release('a');
      expect(reg.byId('a'), isNull);
      expect(reg.summary()['total'], 0);
      expect(() => reg.release('a'), returnsNormally);
      expect(reg.tryAcquire('b'), isTrue);
    });

    test('35 active getter 覆盖 queued/running/cancelling vs done/failed', () {
      final reg = ParallelChatRegistry(maxConcurrent: 8);
      reg.tryAcquire('q');
      reg.tryAcquire('r');
      reg.markRunning('r');
      reg.tryAcquire('c');
      reg.cancel('c');
      reg.tryAcquire('d');
      reg.finish('d');
      reg.tryAcquire('f');
      reg.finish('f', failed: true);
      expect(reg.byId('q')!.active, isTrue);
      expect(reg.byId('r')!.active, isTrue);
      expect(reg.byId('c')!.active, isTrue);
      expect(reg.byId('d')!.active, isFalse);
      expect(reg.byId('f')!.active, isFalse);
      expect(reg.summary()['active'], 3);
    });
  });

  // ------------------------------------------------------------------
  group('byId / tasks / summary', () {
    test('36 byId 字段与 toJson 键集合', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a', model: 'm');
      final t = reg.byId('a')!;
      expect(t.convId, 'a');
      expect(t.startedAt, isA<DateTime>());
      final j = t.toJson();
      expect(j.keys.toSet(), <String>{
        'conv_id',
        'state',
        'model',
        'started_at',
        'age_ms',
      });
      expect(j['conv_id'], 'a');
      expect(j['state'], 'queued');
      expect(j['age_ms'], isA<int>());
      expect(reg.byId('missing'), isNull);
    });

    test('37 tasks 快照：新列表 / 按 startedAt 非递减 / 不影响内部', () {
      final reg = ParallelChatRegistry(maxConcurrent: 5);
      reg.tryAcquire('a');
      reg.tryAcquire('b');
      reg.tryAcquire('c');
      final snap = reg.tasks;
      expect(snap.length, 3);
      expect(snap.map((t) => t.convId).toSet(), <String>{'a', 'b', 'c'});
      for (var i = 0; i < snap.length - 1; i++) {
        expect(snap[i].startedAt.isAfter(snap[i + 1].startedAt), isFalse);
      }
      snap.clear();
      expect(reg.tasks.length, 3);
    });

    test('38 summary 混合状态计数精确', () {
      final reg = ParallelChatRegistry(maxConcurrent: 8);
      reg.tryAcquire('q1');
      reg.tryAcquire('q2');
      reg.tryAcquire('r1');
      reg.markRunning('r1');
      reg.tryAcquire('c1');
      reg.cancel('c1');
      reg.tryAcquire('d1');
      reg.finish('d1');
      reg.tryAcquire('f1');
      reg.finish('f1', failed: true);
      final s = reg.summary();
      expect(s['total'], 6);
      expect(s['active'], 4);
      expect(s['running'], 1);
      expect(s['cancelling'], 1);
      expect(s['done'], 1);
      expect(s['failed'], 1);
      expect(s['max_concurrent'], 8);
      expect(s['version'], agnSoftwareVersion);
    });

    test('39 summary.tasks 是 toJson 列表（长度=total）', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a');
      reg.tryAcquire('b');
      reg.finish('b');
      final s = reg.summary();
      final list = s['tasks'] as List;
      expect(list.length, 2);
      for (final item in list) {
        expect(item, isA<Map<String, dynamic>>());
        expect((item as Map<String, dynamic>).containsKey('conv_id'), isTrue);
      }
    });
  });

  // ------------------------------------------------------------------
  group('sweepStale（可注入 now）', () {
    test('40 注入 now：全部未超时 → 零清理', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a');
      reg.tryAcquire('b');
      expect(reg.sweepStale(DateTime.now()), isEmpty);
      expect(reg.summary()['total'], 2);
    });

    test('41 注入远未来 now：全部清理并按 convId 返回', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a');
      reg.tryAcquire('b');
      final swept = reg.sweepStale(DateTime.now().add(const Duration(hours: 1)));
      expect(swept.toSet(), <String>{'a', 'b'});
      expect(reg.summary()['total'], 0);
    });

    test('42 精确边界：9 分钟不清理 / 11 分钟清理（默认 10 分钟）', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a');
      final st = reg.byId('a')!.startedAt;
      expect(reg.sweepStale(st.add(const Duration(minutes: 9))), isEmpty);
      expect(reg.byId('a'), isNotNull);
      expect(reg.sweepStale(st.add(const Duration(minutes: 11))),
          <String>['a']);
      expect(reg.byId('a'), isNull);
    });

    test('43 恰好等于 staleAfter 也视为超时（>= 语义）', () {
      final reg = ParallelChatRegistry();
      reg.tryAcquire('a');
      final st = reg.byId('a')!.startedAt;
      expect(reg.sweepStale(st.add(const Duration(minutes: 10))),
          <String>['a']);
    });

    test('44 自定义 staleAfter=0 + 不传 now → 全部清理', () {
      final reg = ParallelChatRegistry(staleAfter: Duration.zero);
      reg.tryAcquire('a');
      reg.tryAcquire('b');
      final swept = reg.sweepStale();
      expect(swept.toSet(), <String>{'a', 'b'});
      expect(reg.byId('a'), isNull);
    });

    test('45 只清理超时任务，未超时的保留', () async {
      final reg =
          ParallelChatRegistry(staleAfter: const Duration(milliseconds: 60));
      reg.tryAcquire('old');
      await Future<void>.delayed(const Duration(milliseconds: 150));
      reg.tryAcquire('fresh');
      expect(reg.sweepStale(), <String>['old']);
      expect(reg.byId('fresh'), isNotNull);
    });

    test('46 清理卡住的 active 僵尸任务后并发名额恢复', () {
      final reg = ParallelChatRegistry(maxConcurrent: 1);
      expect(reg.tryAcquire('a'), isTrue);
      reg.cancel('a'); // cancelling 仍 active，占名额
      expect(reg.tryAcquire('b'), isFalse);
      reg.sweepStale(DateTime.now().add(const Duration(hours: 1)));
      expect(reg.tryAcquire('b'), isTrue);
    });
  });

  // ------------------------------------------------------------------
  group('tagEvent 事件路由', () {
    test('47 事件无 conversation_id → 补上，且保留其它字段', () {
      final ev = <String, dynamic>{'type': 'text_chunk', 'text': 'hi'};
      final out = ParallelChatRegistry.tagEvent('c1', ev);
      expect(out['conversation_id'], 'c1');
      expect(out['type'], 'text_chunk');
      expect(out['text'], 'hi');
    });

    test('48 事件已有 conversation_id → 绝不覆盖', () {
      final out = ParallelChatRegistry.tagEvent(
          'c1', <String, dynamic>{'conversation_id': 'c2', 'type': 'x'});
      expect(out['conversation_id'], 'c2');
    });

    test('49 事件已有 conversation_id:null → 不覆盖（containsKey 语义）', () {
      final out = ParallelChatRegistry.tagEvent(
          'c1', <String, dynamic>{'conversation_id': null});
      expect(out.containsKey('conversation_id'), isTrue);
      expect(out['conversation_id'], isNull);
    });

    test('50 纯函数：不修改入参、返回新 Map', () {
      final ev = <String, dynamic>{'type': 'done'};
      final out = ParallelChatRegistry.tagEvent('c1', ev);
      expect(ev.containsKey('conversation_id'), isFalse);
      expect(identical(out, ev), isFalse);
    });

    test('51 convId 为空串也照写（不特判）', () {
      final out =
          ParallelChatRegistry.tagEvent('', <String, dynamic>{'type': 'x'});
      expect(out['conversation_id'], '');
    });
  });
}

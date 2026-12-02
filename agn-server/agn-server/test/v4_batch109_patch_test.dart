// v4 需求清单 13-F（第 109 批）：Patch 高权限包管理（纯框架）。
//
// 验证（自包含，本地临时 dataDir + shelf Router 直调，不依赖外网）：
//  T1) manifest 校验器：合法 / 缺 id / 缺 name / 缺 version / steps 空 /
//      未知 action / step 缺字段 / id 含路径字符 → 明确错误文本；
//  T2) zip 解析：无 manifest / zip 损坏 / manifest 非 JSON → null；
//      包根与顶层目录两种布局都能读出；
//  T3) 进度纯函数：总进度 = 完成/全部（边界 0、1、clamp）；
//      单步进度 noop 即时 1.0，未知动作防御性 0；
//  T4) 断点状态 round-trip：PatchRunState → json → fromJson 全字段等价
//      （含空 completedSteps 与非法字段容错）；
//  T5) 断点续跑：执行到第 2 步中断 → 重载新引擎 → 从第 2 步续（不重跑
//      已完成的 0/1 步）；
//  T6) 包管理：import → list → activate → delete 全链（落盘 patches/）；
//  T7) 执行事件流：start / step×N / done，总进度单调递增，resumed 标志；
//  R1) REST 集成（Router 直调）：import → list → activate → delete 全链 +
//      400（缺 base64）/ 400（manifest 非法）/ 404（激活不存在的包）；
//  R2) 无可用包边界：空 dataDir 下 GET /api/patches 返回空列表 + 无 state
//      键（如实声明「无可用包」，不伪造内置包）。
@Timeout(Duration(seconds: 240))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/patch_engine.dart';
import 'package:agn_server/store.dart';
import 'package:archive/archive.dart' as ziparc;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

/// 构造一个 patch zip 字节。
Uint8List buildPatchZip(Map<String, dynamic> manifest,
    {String entry = 'manifest.json', Map<String, List<int>>? extra}) {
  final archive = ziparc.Archive();
  final bytes =
      utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest));
  archive.addFile(ziparc.ArchiveFile(entry, bytes.length, bytes));
  extra?.forEach((k, v) {
    archive.addFile(ziparc.ArchiveFile(k, v.length, v));
  });
  return Uint8List.fromList(ziparc.ZipEncoder().encode(archive)!);
}

Map<String, dynamic> validManifest({int steps = 3}) => <String, dynamic>{
      'id': 'demo-patch',
      'name': '演示补丁',
      'version': '1.0.0',
      'description': '第一百零九批演示包',
      'steps': [
        for (var i = 0; i < steps; i++)
          <String, dynamic>{
            'id': 's$i',
            'name': '第${i + 1}步',
            'action': 'noop',
            'target': '',
          }
      ],
    };

void main() {
  late Directory tmp;
  late Store store;
  late PatchEngine engine;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v4-batch109-');
    store = Store(tmp.path)..seed();
    engine = PatchEngine(store);
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  // ---------- T1：manifest 校验器 ----------
  group('T1: manifest 校验器（纯函数）', () {
    test('合法 manifest → valid', () {
      final c = validatePatchManifest(validManifest());
      expect(c.ok, isTrue);
      expect(c.error, isNull);
    });

    test('缺 id / 缺 name / 缺 version → 明确错误', () {
      for (final key in const ['id', 'name', 'version']) {
        final m = validManifest()..remove(key);
        final c = validatePatchManifest(m);
        expect(c.ok, isFalse, reason: '缺 $key 应校验失败');
        expect(c.error, contains(key), reason: '错误信息应点名缺失字段');
      }
    });

    test('空白字符串等同缺失', () {
      final m = validManifest()..['name'] = '   ';
      final c = validatePatchManifest(m);
      expect(c.ok, isFalse);
      expect(c.error, contains('name'));
    });

    test('steps 空列表 / 缺失 → 明确错误', () {
      final empty = validManifest()..['steps'] = <dynamic>[];
      final c1 = validatePatchManifest(empty);
      expect(c1.ok, isFalse);
      expect(c1.error, contains('steps'));

      final missing = validManifest()..remove('steps');
      final c2 = validatePatchManifest(missing);
      expect(c2.ok, isFalse);
      expect(c2.error, contains('steps'));
    });

    test('未知 action → 明确错误（含实际值与白名单）', () {
      final m = validManifest();
      (m['steps'] as List)[0]['action'] = 'rm -rf';
      final c = validatePatchManifest(m);
      expect(c.ok, isFalse);
      expect(c.error, contains('rm -rf'));
      expect(c.error, contains('noop'), reason: '错误应列出 v1 白名单');
    });

    test('action 缺失 → 未知 action 错误', () {
      final m = validManifest();
      ((m['steps'] as List)[1] as Map).remove('action');
      final c = validatePatchManifest(m);
      expect(c.ok, isFalse);
      expect(c.error, contains('steps[1]'));
    });

    test('step 缺 id / name → 明确错误', () {
      final noId = validManifest();
      ((noId['steps'] as List)[0] as Map).remove('id');
      final c1 = validatePatchManifest(noId);
      expect(c1.ok, isFalse);
      expect(c1.error, contains('steps[0].id'));

      final noName = validManifest();
      ((noName['steps'] as List)[2] as Map).remove('name');
      final c2 = validatePatchManifest(noName);
      expect(c2.ok, isFalse);
      expect(c2.error, contains('steps[2].name'));
    });

    test('id 含路径字符 → 拒绝（目录穿越防护）', () {
      for (final bad in const ['../evil', 'a/b', r'a\b']) {
        final m = validManifest()..['id'] = bad;
        final c = validatePatchManifest(m);
        expect(c.ok, isFalse, reason: '$bad 应被拒绝');
        expect(c.error, contains('id'));
      }
    });

    test('非 Map 输入 → 明确错误', () {
      expect(validatePatchManifest(null).ok, isFalse);
      expect(validatePatchManifest(<dynamic>[]).ok, isFalse);
      expect(validatePatchManifest('x').ok, isFalse);
    });
  });

  // ---------- T2：zip 解析 ----------
  group('T2: zip manifest 解析', () {
    test('包根 manifest.json → 解析成功', () {
      final zip = buildPatchZip(validManifest());
      final m = parsePatchZipManifest(zip);
      expect(m, isNotNull);
      expect(m!['id'], 'demo-patch');
      expect((m['steps'] as List).length, 3);
    });

    test('顶层目录布局（pkg/manifest.json）→ 解析成功', () {
      final zip = buildPatchZip(validManifest(),
          entry: 'demo-patch/manifest.json');
      final m = parsePatchZipManifest(zip);
      expect(m, isNotNull);
      expect(m!['id'], 'demo-patch');
    });

    test('无 manifest.json → null', () {
      final archive = ziparc.Archive();
      archive.addFile(ziparc.ArchiveFile('readme.txt', 2, utf8.encode('hi')));
      final zip = Uint8List.fromList(ziparc.ZipEncoder().encode(archive)!);
      expect(parsePatchZipManifest(zip), isNull);
    });

    test('zip 损坏 → null（不抛异常）', () {
      final garbage =
          Uint8List.fromList(List<int>.generate(64, (i) => i * 3 % 256));
      expect(parsePatchZipManifest(garbage), isNull);
    });

    test('manifest.json 非法 JSON → null', () {
      final archive = ziparc.Archive();
      final bad = utf8.encode('{ this is not json');
      archive.addFile(ziparc.ArchiveFile('manifest.json', bad.length, bad));
      final zip = Uint8List.fromList(ziparc.ZipEncoder().encode(archive)!);
      expect(parsePatchZipManifest(zip), isNull);
    });
  });

  // ---------- T3：进度纯函数 ----------
  group('T3: 进度计算纯函数', () {
    test('总进度 = 完成/全部', () {
      expect(patchTotalProgress(0, 4), 0.0);
      expect(patchTotalProgress(1, 4), 0.25);
      expect(patchTotalProgress(2, 4), 0.5);
      expect(patchTotalProgress(3, 4), 0.75);
      expect(patchTotalProgress(4, 4), 1.0);
    });

    test('边界：totalSteps<=0 → 0；超额完成 clamp 到 1', () {
      expect(patchTotalProgress(0, 0), 0.0);
      expect(patchTotalProgress(3, 0), 0.0);
      expect(patchTotalProgress(-1, 4), 0.0);
      expect(patchTotalProgress(9, 4), 1.0);
    });

    test('单步进度：noop 与真实动作落盘即 1.0，未知动作防御性 0', () {
      expect(patchStepProgress('noop'), 1.0);
      expect(patchStepProgress('write_file'), 1.0);
      expect(patchStepProgress('delete_file'), 1.0);
      expect(patchStepProgress('restore_backup'), 1.0);
      expect(patchStepProgress('future_action'), 0.0);
      expect(patchStepProgress(''), 0.0);
    });

    test('v1 动作白名单：noop + 3 个真实动作（P0-13 扩充）', () {
      expect(kPatchActionsV1, ['noop', 'write_file', 'delete_file', 'restore_backup']);
    });
  });

  // ---------- T4：断点状态 round-trip ----------
  group('T4: 断点状态 round-trip', () {
    test('全字段等价（含已完成步骤列表）', () {
      const st = PatchRunState(
        id: 'demo-patch',
        status: 'running',
        currentStep: 2,
        completedSteps: ['s0', 's1'],
        updatedAt: '2026-11-29T10:00:00.000',
      );
      final back = PatchRunState.fromJson(
          jsonDecode(jsonEncode(st.toJson())) as Map<String, dynamic>);
      expect(back.id, st.id);
      expect(back.status, st.status);
      expect(back.currentStep, 2);
      expect(back.completedSteps, ['s0', 's1']);
      expect(back.updatedAt, st.updatedAt);
    });

    test('空 completedSteps / 非法字段容错', () {
      final back = PatchRunState.fromJson(<String, dynamic>{
        'id': 'x',
        'status': 'pending',
        'current_step': 'not-an-int',
        'completed_steps': null,
      });
      expect(back.currentStep, 0, reason: '非法 int → 0');
      expect(back.completedSteps, isEmpty);
      expect(back.updatedAt, '');
    });

    test('落盘 → 重读（新引擎实例）', () {
      engine.writeState(const PatchRunState(
        id: 'demo-patch',
        status: 'running',
        currentStep: 1,
        completedSteps: ['s0'],
        updatedAt: 't',
      ));
      final e2 = PatchEngine(store);
      final s = e2.readState();
      expect(s, isNotNull);
      expect(s!.id, 'demo-patch');
      expect(s.currentStep, 1);
      expect(s.completedSteps, ['s0']);
    });

    test('无状态文件 → readState 返回 null', () {
      expect(engine.readState(), isNull);
    });
  });

  // ---------- T5：断点续跑 ----------
  group('T5: 断点续跑（防中断）', () {
    test('执行到第 2 步中断 → 重载 → 从第 2 步续（不重跑 0/1）', () async {
      await engine.importZip(buildPatchZip(validManifest(steps: 4)));
      // 模拟「已跑完前两步后进程被杀」：直接构造 running 断点
      engine.writeState(const PatchRunState(
        id: 'demo-patch',
        status: 'running',
        currentStep: 2,
        completedSteps: ['s0', 's1'],
        updatedAt: 'interrupted',
      ));
      // 新引擎实例（等价 App 重启）
      final e2 = PatchEngine(store);
      final events = <PatchEvent>[];
      e2.onEvent = events.add;
      final r = (await e2.resumeIfPending())!;
      expect(r.ok, isTrue);
      expect(r.resumed, isTrue, reason: '应识别为续跑');
      expect(r.executedSteps, 2, reason: '只执行剩余 2 步（第 2、3 步）');
      expect(r.totalSteps, 4);
      // 事件流：start 从 stepIndex=2 开始，后续只有 2/3 两步
      final startEv = events.firstWhere((e) => e.phase == 'start');
      expect(startEv.stepIndex, 2, reason: '续跑从断点步骤开始');
      expect(startEv.resumed, isTrue);
      final stepEvents = events.where((e) => e.phase == 'step').toList();
      expect(stepEvents.map((e) => e.stepIndex).toList(), [2, 3],
          reason: '已完成的 0/1 步不重跑');
      // 最终状态：done + 4 步全完成
      final finalState = e2.readState()!;
      expect(finalState.status, 'done');
      expect(finalState.currentStep, 4);
      expect(finalState.completedSteps, ['s0', 's1', 's2', 's3']);
    });

    test('全新执行（无断点）→ resumed=false，从头跑完', () async {
      await engine.importZip(buildPatchZip(validManifest(steps: 3)));
      final events = <PatchEvent>[];
      engine.onEvent = events.add;
      final r = await engine.run('demo-patch');
      expect(r.ok, isTrue);
      expect(r.resumed, isFalse);
      expect(r.executedSteps, 3);
      expect(events.where((e) => e.phase == 'step').map((e) => e.stepIndex),
          [0, 1, 2]);
      expect(engine.readState()!.status, 'done');
    });

    test('resumeIfPending：无待执行任务 → null', () async {
      expect(await engine.resumeIfPending(), isNull);
    });

    test('resumeIfPending：状态 done → 不重跑（null）', () async {
      await engine.importZip(buildPatchZip(validManifest(steps: 2)));
      await engine.run('demo-patch');
      final e2 = PatchEngine(store);
      expect(await e2.resumeIfPending(), isNull,
          reason: 'done 状态不应再次执行');
    });

    test('activate 后 resumeIfPending 会执行（下次启动进入 patch 模式）',
        () async {
      await engine.importZip(buildPatchZip(validManifest(steps: 2)));
      // v5 P1-17：服务端确认闸——引擎 activate 必须显式 confirm=true。
      await engine.activate('demo-patch', confirm: true);
      expect(engine.readState()!.status, 'pending');
      expect(engine.isActivated('demo-patch'), isTrue);
      final e2 = PatchEngine(store);
      final r = (await e2.resumeIfPending())!;
      expect(r.ok, isTrue);
      expect(r.executedSteps, 2);
      expect(e2.readState()!.status, 'done');
    });

    test('包不存在 → run 抛明确异常并落 failed 状态', () async {
      await expectLater(
          engine.run('ghost'), throwsA(isA<PatchEngineException>()));
      expect(engine.readState()!.status, 'failed');
    });
  });

  // ---------- T6：包管理 ----------
  group('T6: 包管理（import / list / activate / delete）', () {
    test('import 落盘 patches/<id>.zip，list 读回 manifest', () async {
      final pkg =
          await engine.importZip(buildPatchZip(validManifest(steps: 5)));
      expect(pkg.id, 'demo-patch');
      expect(pkg.name, '演示补丁');
      expect(pkg.version, '1.0.0');
      expect(pkg.description, '第一百零九批演示包');
      expect(pkg.stepCount, 5);
      expect(File('${tmp.path}/patches/demo-patch.zip').existsSync(), isTrue);

      final list = engine.list();
      expect(list.length, 1);
      expect(list.first.id, 'demo-patch');
      expect(list.first.stepCount, 5);
    });

    test('空目录 → list 为空（无可用包边界）', () {
      expect(engine.list(), isEmpty);
    });

    test('同 id 重装 → 覆盖（不产生重复条目）', () async {
      await engine.importZip(buildPatchZip(validManifest(steps: 2)));
      await engine.importZip(buildPatchZip(validManifest(steps: 6)));
      final list = engine.list();
      expect(list.length, 1);
      expect(list.first.stepCount, 6, reason: '覆盖为最新包内容');
    });

    test('多包并存按 id 排序', () async {
      await engine
          .importZip(buildPatchZip(validManifest(steps: 1)..['id'] = 'zeta'));
      await engine
          .importZip(buildPatchZip(validManifest(steps: 1)..['id'] = 'alpha'));
      expect(engine.list().map((p) => p.id).toList(), ['alpha', 'zeta']);
    });

    test('非法 manifest 导入 → 明确异常，不落盘', () async {
      final bad = validManifest()..remove('id');
      await expectLater(
          engine.importZip(buildPatchZip(bad)),
          throwsA(isA<PatchEngineException>().having(
              (e) => e.message, 'message', contains('manifest 校验失败'))));
      expect(engine.list(), isEmpty);
    });

    test('无 manifest 的 zip → 明确异常', () async {
      final archive = ziparc.Archive();
      archive.addFile(ziparc.ArchiveFile('x.txt', 2, utf8.encode('hi')));
      final zip = Uint8List.fromList(ziparc.ZipEncoder().encode(archive)!);
      await expectLater(
          engine.importZip(zip),
          throwsA(isA<PatchEngineException>().having(
              (e) => e.message, 'message', contains('manifest.json'))));
    });

    test('activate 不存在的包 → 明确异常', () async {
      await expectLater(
          engine.activate('ghost', confirm: true),
          throwsA(isA<PatchEngineException>().having(
              (e) => e.message, 'message', contains('包不存在'))));
      // v5 P1-17：缺 confirm → 确认闸先行拒绝（优先于包存在性检查）。
      await expectLater(
          engine.activate('demo-patch'),
          throwsA(isA<PatchEngineException>().having(
              (e) => e.message, 'message', contains('确认'))));
    });

    test('delete 移除包文件 + 未完成状态置 aborted（不再续跑）', () async {
      await engine.importZip(buildPatchZip(validManifest(steps: 3)));
      await engine.activate('demo-patch', confirm: true);
      await engine.delete('demo-patch');
      expect(engine.list(), isEmpty);
      expect(File('${tmp.path}/patches/demo-patch.zip').existsSync(), isFalse);
      expect(engine.readState()!.status, 'aborted');
      expect(await PatchEngine(store).resumeIfPending(), isNull,
          reason: '已删包不应续跑');
    });
  });

  // ---------- T7：事件流 ----------
  group('T7: 执行事件流（总进度 / 步骤名 / 单步进度）', () {
    test('start → step×N → done，总进度单调递增到 1', () async {
      await engine.importZip(buildPatchZip(validManifest(steps: 3)));
      final events = <PatchEvent>[];
      engine.onEvent = events.add;
      await engine.run('demo-patch');

      expect(events.first.phase, 'start');
      expect(events.last.phase, 'done');
      expect(events.where((e) => e.phase == 'step').length, 3);

      // 总进度单调不减，终点 1.0
      final progresses =
          events.map((e) => e.toJson()['total_progress'] as double).toList();
      for (var i = 1; i < progresses.length; i++) {
        expect(progresses[i], greaterThanOrEqualTo(progresses[i - 1]),
            reason: '总进度必须单调不减');
      }
      expect(progresses.last, 1.0);
    });

    test('事件携带步骤名与单步进度（noop 即时 1.0）', () async {
      await engine.importZip(buildPatchZip(validManifest(steps: 2)));
      final events = <PatchEvent>[];
      engine.onEvent = events.add;
      await engine.run('demo-patch');
      final steps = events.where((e) => e.phase == 'step').toList();
      expect(steps[0].stepName, '第1步');
      expect(steps[1].stepName, '第2步');
      expect(steps.every((e) => e.progress == 1.0), isTrue);
    });

    test('toJson 字段完整（前端消费契约）', () {
      const e = PatchEvent(
        phase: 'step',
        id: 'p',
        stepIndex: 1,
        totalSteps: 4,
        stepName: '第二步',
        progress: 0.5,
        resumed: true,
      );
      final j = e.toJson();
      expect(j['phase'], 'step');
      expect(j['id'], 'p');
      expect(j['step_index'], 1);
      expect(j['total_steps'], 4);
      expect(j['step_name'], '第二步');
      expect(j['progress'], 0.5);
      expect(j['resumed'], isTrue);
      expect(j['total_progress'], 0.25);
    });
  });

  // ---------- R1/R2：REST 集成 ----------
  group('R: Patch REST 端点（Router 直调）', () {
    late shelf_router.Router router;
    setUp(() {
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });

    Future<shelf.Response> callResp(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'},
      );
      return router(req);
    }

    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final res = await callResp(method, path, body);
      final txt = await res.readAsString();
      return txt.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(txt) as Map<String, dynamic>;
    }

    test('R2: 无可用包边界——空列表 + 无 state 键', () async {
      final r = await call('GET', '/api/patches');
      expect(r['patches'], isEmpty);
      expect(r.containsKey('state'), isFalse, reason: '无状态文件不返回 state 键');
    });

    test('R1: import → list → activate → delete 全链', () async {
      final b64 = base64Encode(buildPatchZip(validManifest(steps: 4)));
      // import
      final imp =
          await call('POST', '/api/patches/import', {'zip_base64': b64});
      expect(imp['ok'], isTrue);
      expect((imp['patch'] as Map)['id'], 'demo-patch');
      expect((imp['patch'] as Map)['steps'], 4);
      // list
      final ls = await call('GET', '/api/patches');
      expect((ls['patches'] as List).length, 1);
      expect(((ls['patches'] as List).first as Map)['name'], '演示补丁');
      // activate
      // v5 P1-17：激活需 body confirm=true（服务端确认闸）。
      final act =
          await call('POST', '/api/patches/demo-patch/activate', {'confirm': true});
      expect(act['ok'], isTrue);
      expect(act['activated'], isTrue);
      // list 带 state（激活态可查）
      final ls2 = await call('GET', '/api/patches');
      expect((ls2['state'] as Map)['status'], 'pending');
      // 状态端点
      final st = await call('GET', '/api/patches/state');
      expect((st['state'] as Map)['id'], 'demo-patch');
      // run（断点续跑语义执行）
      final run = await call('POST', '/api/patches/run', {'id': 'demo-patch'});
      expect(run['ok'], isTrue);
      expect(run['executed_steps'], 4);
      expect(run['resumed'], isFalse, reason: 'pending 首次执行为全新执行');
      // delete
      final del = await call('DELETE', '/api/patches/demo-patch');
      expect(del['ok'], isTrue);
      expect(((await call('GET', '/api/patches'))['patches'] as List), isEmpty);
    });

    test('R1: 400 缺 base64 / 400 非法 base64 / 400 manifest 非法', () async {
      expect(
          (await callResp('POST', '/api/patches/import', {'x': 1})).statusCode,
          400);
      expect(
          (await callResp(
                  'POST', '/api/patches/import', {'zip_base64': '@@@'}))
              .statusCode,
          400);
      final badManifest = validManifest()..['steps'] = <dynamic>[];
      final res = await callResp('POST', '/api/patches/import',
          {'zip_base64': base64Encode(buildPatchZip(badManifest))});
      expect(res.statusCode, 400);
      final body = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect((body['error'] as String), contains('steps'));
    });

    test('R1: 404 激活不存在的包 / 404 执行不存在的包 / 400 缺 id', () async {
      // v5 P1-17：确认闸优先——缺 confirm（即使包也不存在）→ 403。
      expect(
          (await callResp('POST', '/api/patches/ghost/activate')).statusCode,
          403);
      // 带 confirm 但包不存在 → 404（包存在性检查）。
      expect(
          (await callResp('POST', '/api/patches/ghost/activate',
                  {'confirm': true}))
              .statusCode,
          404);
      expect(
          (await callResp('POST', '/api/patches/run', {'id': 'ghost'}))
              .statusCode,
          404);
      expect((await callResp('POST', '/api/patches/run', {})).statusCode, 400);
    });

    test('R1: 断点续跑经 REST 可观察（第二次 run 为续跑）', () async {
      await call('POST', '/api/patches/import',
          {'zip_base64': base64Encode(buildPatchZip(validManifest(steps: 4)))});
      // 人为制造中断断点（等价 App 被杀后重启）
      PatchEngine(store).writeState(const PatchRunState(
        id: 'demo-patch',
        status: 'running',
        currentStep: 2,
        completedSteps: ['s0', 's1'],
        updatedAt: 'killed',
      ));
      final run = await call('POST', '/api/patches/run', {'id': 'demo-patch'});
      expect(run['ok'], isTrue);
      expect(run['resumed'], isTrue);
      expect(run['executed_steps'], 2, reason: '只补跑第 2、3 步');
    });

    test('R1: delete 幂等（不存在也返回 ok）', () async {
      final del = await call('DELETE', '/api/patches/never-existed');
      expect(del['ok'], isTrue);
    });
  });
}
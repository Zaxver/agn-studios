// v5 审计 P0-13：Patch 真执行回归。
// 此前 v1 全 noop（带全套 UI 的空壳）；本批扩充 write_file / delete_file /
// restore_backup 三个真实动作 + undo 日志。覆盖：
//   1. write_file（content 内联 + source zip 条目）真实落盘
//   2. 已存在文件先备份（undo 记录 existed=true）
//   3. delete_file 删除 + 不存在文件如实成功（幂等，无 undo 记录）
//   4. 执行失败 → failed 留断点 → 重跑从失败步续（幂等动作保证安全）
//   5. restore_backup 倒序回滚 round-trip（undo 日志驱动）
//   6. target 非法（绝对路径 / .. 逃逸）→ 明确拒绝
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart' as ziparc;
import 'package:test/test.dart';
import 'package:agn_server/patch_engine.dart';
import 'package:agn_server/store.dart';

Uint8List buildZip(Map<String, dynamic> manifest,
    {Map<String, List<int>>? extra}) {
  final archive = ziparc.Archive();
  final bytes =
      utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest));
  archive.addFile(ziparc.ArchiveFile('manifest.json', bytes.length, bytes));
  extra?.forEach((k, v) {
    archive.addFile(ziparc.ArchiveFile(k, v.length, v));
  });
  return Uint8List.fromList(ziparc.ZipEncoder().encode(archive)!);
}

Map<String, dynamic> manifestOf(List<Map<String, dynamic>> steps) =>
    <String, dynamic>{
      'id': 'p013',
      'name': 'P0-13 真执行测试包',
      'version': '1.0.0',
      'description': 'v5 审计 P0-13 回归',
      'steps': steps,
    };

void main() {
  late Directory tmp;
  late Store store;
  late PatchEngine engine;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v5-p013-');
    store = Store(tmp.path);
    engine = PatchEngine(store);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('T1: write_file（content 内联）真实落盘 + 预置文件先备份', () async {
    // 预置一个旧文件（执行后应被覆盖，且 undo 记录 existed=true）
    final oldFile = File('${store.dataDir}/config/demo.json');
    oldFile.parent.createSync(recursive: true);
    oldFile.writeAsStringSync('{"old": true}');

    await engine.importZip(buildZip(manifestOf([
      {'id': 's0', 'name': '写配置', 'action': 'write_file',
       'target': 'config/demo.json', 'content': '{"new": 1}'},
    ])));
    final r = await engine.run('p013');
    expect(r.ok, isTrue);
    expect(r.executedSteps, 1);
    // 落盘内容正确
    expect(File('${store.dataDir}/config/demo.json').readAsStringSync(),
        '{"new": 1}');
    // undo 日志：existed=true + 备份文件可读
    final undo = File('${store.dataDir}/patches/undo/p013.json');
    expect(undo.existsSync(), isTrue);
    final recs =
        (jsonDecode(undo.readAsStringSync()) as List).cast<Map>();
    expect(recs.length, 1);
    expect(recs[0]['existed'], true);
    expect(recs[0]['action'], 'write_file');
    expect(File('${store.dataDir}/${recs[0]['backup']}')
        .readAsStringSync(), '{"old": true}');
  });

  test('T2: write_file source=zip 条目 + delete_file + 不存在文件幂等', () async {
    await engine.importZip(buildZip(
      manifestOf([
        {'id': 's0', 'name': '写二进制', 'action': 'write_file',
         'target': 'assets/blob.bin', 'source': 'payload/blob.bin'},
        {'id': 's1', 'name': '删旧文件', 'action': 'delete_file',
         'target': 'stale.txt'},
        {'id': 's2', 'name': '删不存在', 'action': 'delete_file',
         'target': 'ghost.txt'},
      ]),
      extra: {
        'payload/blob.bin': [1, 2, 3, 4, 5],
        'stale.txt': utf8.encode('stale'),
      },
    ));
    // 预置 stale.txt（应被删）
    File('${store.dataDir}/stale.txt').writeAsStringSync('stale');

    final r = await engine.run('p013');
    expect(r.ok, isTrue);
    expect(r.executedSteps, 3);
    // source 落盘正确
    expect(File('${store.dataDir}/assets/blob.bin').readAsBytesSync(),
        [1, 2, 3, 4, 5]);
    // stale.txt 已删；ghost.txt 本就不存在 → 如实成功
    expect(File('${store.dataDir}/stale.txt').existsSync(), isFalse);
    // undo 记录：blob.bin（existed=false）+ stale.txt（existed=true）= 2 条
    // ghost.txt 不存在 → delete 无变更 → 不登记
    final recs = (jsonDecode(
            File('${store.dataDir}/patches/undo/p013.json')
                .readAsStringSync()) as List)
        .cast<Map>();
    expect(recs.length, 2);
    expect(recs[0]['target'], 'assets/blob.bin');
    expect(recs[0]['existed'], false);
    expect(recs[1]['target'], 'stale.txt');
    expect(recs[1]['existed'], true);
  });

  test('T3: 执行失败 → failed 留断点 → 重跑从失败步续', () async {
    await engine.importZip(buildZip(manifestOf([
      {'id': 's0', 'name': '正常步', 'action': 'noop', 'target': ''},
      {'id': 's1', 'name': '坏步', 'action': 'write_file',
       'target': 'x.txt', 'source': 'not-in-zip'},
      {'id': 's2', 'name': '收尾步', 'action': 'noop', 'target': ''},
    ])));
    // 第一轮：s1 失败（包内找不到 source）
    await expectLater(engine.run('p013'), throwsA(isA<PatchEngineException>()));
    var st = engine.readState()!;
    expect(st.status, 'failed');
    expect(st.currentStep, 1, reason: '断点留在失败步（重跑从失败步续）');
    expect(st.completedSteps, ['s0']);
    // 第二轮：修好包内文件后重跑 → 从 s1 续（不重跑 s0）
    final fixed = buildZip(manifestOf([
      {'id': 's0', 'name': '正常步', 'action': 'noop', 'target': ''},
      {'id': 's1', 'name': '坏步', 'action': 'write_file',
       'target': 'x.txt', 'source': 'fixed.txt'},
      {'id': 's2', 'name': '收尾步', 'action': 'noop', 'target': ''},
    ]), extra: {
      'fixed.txt': utf8.encode('fixed')
    });
    // 覆盖导入同 id 包（视为重装）
    await engine.importZip(fixed);
    final r = await engine.run('p013');
    expect(r.ok, isTrue);
    expect(r.resumed, isTrue, reason: 'failed 状态重跑识别为续跑');
    expect(r.executedSteps, 2, reason: '只执行 s1/s2 两步（s0 不重跑）');
    expect(File('${store.dataDir}/x.txt').readAsStringSync(), 'fixed');
    expect(engine.readState()!.status, 'done');
  });

  test('T4: restore_backup 倒序回滚 round-trip', () async {
    // 预置：config.json（旧内容）+ old.txt（将被删）
    Directory('${store.dataDir}/config').createSync(recursive: true);
    File('${store.dataDir}/config/app.json').writeAsStringSync('old-config');
    File('${store.dataDir}/old.txt').writeAsStringSync('old-file');

    await engine.importZip(buildZip(
      manifestOf([
        {'id': 's0', 'name': '改配置', 'action': 'write_file',
         'target': 'config/app.json', 'content': 'new-config'},
        {'id': 's1', 'name': '删文件', 'action': 'delete_file',
         'target': 'old.txt'},
        {'id': 's2', 'name': '写新文件', 'action': 'write_file',
         'target': 'fresh.txt', 'content': 'fresh'},
        {'id': 's3', 'name': '回滚', 'action': 'restore_backup', 'target': ''},
      ]),
    ));
    final r = await engine.run('p013');
    expect(r.ok, isTrue);
    expect(r.executedSteps, 4);
    // 回滚后 round-trip：
    expect(File('${store.dataDir}/config/app.json').readAsStringSync(),
        'old-config', reason: '覆盖写回滚到原内容');
    expect(File('${store.dataDir}/old.txt').readAsStringSync(), 'old-file',
        reason: '删除回滚为恢复原文件');
    expect(File('${store.dataDir}/fresh.txt').existsSync(), isFalse,
        reason: '执行前不存在的文件，回滚即删除');
    // undo 日志与备份已清
    expect(File('${store.dataDir}/patches/undo/p013.json').existsSync(), isFalse);
    expect(Directory('${store.dataDir}/patches/undo/p013').existsSync(), isFalse);
  });

  test('T5: target 非法（绝对路径 / .. 逃逸）→ 明确拒绝', () async {
    await engine.importZip(buildZip(manifestOf([
      {'id': 's0', 'name': '逃逸', 'action': 'write_file',
       'target': '../outside.txt', 'content': 'x'},
    ])));
    await expectLater(
        engine.run('p013'), throwsA(isA<PatchEngineException>()));
    expect(engine.readState()!.status, 'failed');
    // 未越出数据目录
    expect(File('${store.dataDir}/../outside.txt').existsSync(), isFalse);

    await engine.importZip(buildZip(manifestOf([
      {'id': 's0', 'name': '绝对路径', 'action': 'delete_file',
       'target': '/etc/passwd'},
    ])));
    await expectLater(
        engine.run('p013'), throwsA(isA<PatchEngineException>()));
  });

  test('T6: write_file 缺 source 与 content → 明确错误', () async {
    await engine.importZip(buildZip(manifestOf([
      {'id': 's0', 'name': '空步', 'action': 'write_file', 'target': 'x.txt'},
    ])));
    await expectLater(
        engine.run('p013'), throwsA(isA<PatchEngineException>()));
  });
}

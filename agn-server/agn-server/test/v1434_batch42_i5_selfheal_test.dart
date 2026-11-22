// v1.4.34 审计 I5（第四十二批）：Store 数据自愈测试。
//
// S1：flush 滚动 .prev（上一版完整快照保留）
// S2：损坏文件自动回退 .prev 自愈（会话/Key 恢复至最近一次完整保存）
// S3：无 .prev 时保持原行为（.corrupt 备份 + rethrow，绝不静默清空）
// S4：.prev 也损坏时保持原行为（.corrupt 备份 + rethrow）
// S5：自愈后 flush 正常（.prev 更新为新内容，滚动链可持续）
library;

import 'dart:convert';
import 'dart:io';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  Directory? dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('agn-i5-selfheal-');
  });
  tearDown(() {
    dir?.deleteSync(recursive: true);
  });

  test('S1 flush 滚动 .prev：上一完整版保留', () {
    final s = Store(dir!.path);
    s.seed();
    s.conversations.add({
      'id': 'c1', 'title': '第一版',
      'messages': <Map<String, dynamic>>[],
    });
    s.flush();
    final prev1 = File('${dir!.path}/agn_data.json.prev');
    expect(prev1.existsSync(), isTrue,
        reason: 'flush 后应存在 .prev（seed 后第一次 flush 的滚动）');

    s.conversations.add({
      'id': 'c2', 'title': '第二版',
      'messages': <Map<String, dynamic>>[],
    });
    s.flush();
    final j = jsonDecode(prev1.readAsStringSync()) as Map<String, dynamic>;
    final titles = (j['conversations'] as List)
        .map((c) => (c as Map)['title']).toList();
    expect(titles.contains('第一版'), isTrue,
        reason: '.prev 应为上一次完整内容（含第一版）');
    expect(titles.contains('第二版'), isFalse);
  });

  test('S2 损坏文件自动回退 .prev 自愈：会话恢复', () {
    // 第一次：正常写入两版（.prev = 第一版）
    final s = Store(dir!.path);
    s.seed();
    s.conversations.add({
      'id': 'c1', 'title': '完整版',
      'messages': <Map<String, dynamic>>[],
    });
    s.flush();
    // 第二次 flush：.prev 更新为「完整版」
    s.flush();

    // 损坏主文件（截断）
    final main = File('${dir!.path}/agn_data.json');
    main.writeAsStringSync('{"config": {truncated');

    // 重启加载：应自动回退 .prev 自愈，不再抛异常
    final s2 = Store(dir!.path);
    s2.seed(); // 不应抛
    expect(s2.conversations.length, 1);
    expect(s2.conversations.first['title'], '完整版');
    // .corrupt 备份也生成了（损坏原件未丢）
    final corrupts = dir!
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.corrupt.'))
        .toList();
    expect(corrupts, isNotEmpty, reason: '损坏原件应仍被备份保留');
  });

  test('S3 无 .prev 时保持原行为：.corrupt + rethrow', () {
    final main = File('${dir!.path}/agn_data.json');
    main.writeAsStringSync('{"config": {truncated');
    final s = Store(dir!.path);
    expect(() => s.seed(), throwsA(anything));
    expect(main.readAsStringSync(), '{"config": {truncated');
    expect(dir!.listSync().whereType<File>()
        .where((f) => f.path.contains('.corrupt.')).isNotEmpty, isTrue);
  });

  test('S4 .prev 也损坏时保持原行为：.corrupt + rethrow', () {
    final main = File('${dir!.path}/agn_data.json');
    final prev = File('${dir!.path}/agn_data.json.prev');
    main.writeAsStringSync('{"config": {truncated');
    prev.writeAsStringSync('also broken');
    final s = Store(dir!.path);
    expect(() => s.seed(), throwsA(anything));
    expect(main.readAsStringSync(), '{"config": {truncated',
        reason: '损坏原件绝不覆盖');
  });

  test('S5 自愈后 flush 正常：滚动链可持续', () {
    final s = Store(dir!.path);
    s.seed();
    s.conversations.add({
      'id': 'c1', 'title': 'v1', 'messages': <Map<String, dynamic>>[],
    });
    s.flush();
    s.conversations.add({
      'id': 'c2', 'title': 'v2', 'messages': <Map<String, dynamic>>[],
    });
    s.flush();
    final main = File('${dir!.path}/agn_data.json');
    main.writeAsStringSync('broken!!');

    final s2 = Store(dir!.path);
    s2.seed(); // 自愈回退 .prev（内存加载，主文件保持损坏现场）
    // 自愈恢复的是 .prev 内容 = v1（v2 只存在于损坏文件中，丢失符合语义）
    expect(s2.conversations.map((c) => c['title']).toList(), ['v1']);
    s2.conversations.add({
      'id': 'c3', 'title': 'v3', 'messages': <Map<String, dynamic>>[],
    });
    s2.flush(); // 自愈后首次 flush：丢弃损坏主文件（已 .corrupt 备份），滚动链重新开始

    final s3 = Store(dir!.path);
    s3.seed();
    final titles = s3.conversations.map((c) => c['title']).toList();
    expect(titles, containsAll(['v1', 'v3']));
    expect(titles.contains('v2'), isFalse,
        reason: 'v2 本就只存在于损坏文件中（.corrupt 备份可人工恢复）');
    // .prev 滚动到 v1+v3 的前一步：自愈加载的 v1
    final prevJ = jsonDecode(
        File('${dir!.path}/agn_data.json.prev').readAsStringSync())
        as Map<String, dynamic>;
    final prevTitles = (prevJ['conversations'] as List)
        .map((c) => (c as Map)['title']).toList();
    expect(prevTitles, ['v1'],
        reason: '自愈后首次 flush 删除损坏主文件，.prev 保留完好快照');
  });
}
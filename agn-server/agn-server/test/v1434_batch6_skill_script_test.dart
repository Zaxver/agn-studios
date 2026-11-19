// v1.4.34 · 审计 2026-11 §二.2 回归：Skill scripts 受控执行。
//
// 断点（深度功能审计报告 §二.2）：skill_md 解析了 scripts 声明，但
// llm.dart 恒标注 scripts_executed:false，脚本从不执行。
//
// 修复：新增 run_skill_script 工具——
//   * 仅允许执行当前已加载技能在 SKILL.md 声明的 scripts/ 内 .sh 脚本；
//   * 沙箱：工作目录 = 技能目录，超时 20s，输出截断 8000 字；
//   * 未加载技能 / 白名单外 / 非 .sh / 路径穿越一律如实拒绝；
//   * 成功执行后 scripts_executed 状态如实翻转。
//
// 本测试自包含（systemTemp 建真实技能目录 + 真实 .sh 脚本，真实 Process
// 执行，不 mock、不依赖外网），验证：
//   S1) 声明且存在的脚本 → 真实执行拿到 stdout；
//   S2) 未加载技能 → 如实拒绝（不冒充执行）；
//   S3) 未声明的脚本（存在但不在 frontmatter scripts）→ 拒绝；
//   S4) 非 .sh（如 .py）→ 拒绝（当前安全边界）；
//   S5) 路径穿越（../evil.sh）→ 拒绝；
//   S6) 执行成功后 guard.status().scripts_executed → true。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/skill_guard.dart' show activeSkillGuard;
import 'package:agn_server/skill_md.dart' show parseSkillMd;
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late LlmService llm;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v1434-batch6-');
    final store = Store(tmp.path)..seed();
    llm = LlmService(store);
    llm.terminalReady = true; // run_skill_script 走 terminalReady 同口径门控
    activeSkillGuard.clear();
  });

  tearDown(() {
    activeSkillGuard.clear();
    tmp.deleteSync(recursive: true);
  });

  /// 建真实技能目录：SKILL.md（声明 scripts: hello.sh）+ scripts/hello.sh。
  String buildSkill({
    String scriptsDecl = 'hello.sh',
    String fileName = 'hello.sh',
    String scriptBody = 'echo "hello from script"\n',
  }) {
    final dir = Directory('${tmp.path}/skills/demo')..createSync(recursive: true);
    File('${dir.path}/SKILL.md').writeAsStringSync('---\n'
        'name: demo\n'
        'description: 测试技能\n'
        'scripts: $scriptsDecl\n'
        '---\n'
        '# demo\n正文\n');
    Directory('${dir.path}/scripts').createSync();
    File('${dir.path}/scripts/$fileName').writeAsStringSync(scriptBody);
    return '${dir.path}/SKILL.md';
  }

  test('S1 声明且存在的脚本 → 真实执行', () async {
    final skillMd = buildSkill();
    final doc = parseSkillMd(File(skillMd).readAsStringSync(),
        sourcePath: skillMd);
    final bound = activeSkillGuard.activate(doc);
    expect(bound['ok'], isTrue);
    final r = await llm.runToolForTest('run_skill_script',
        <String, dynamic>{'name': 'hello.sh'});
    expect(r['success'], isTrue, reason: '${r['output']}');
    expect(r['output'], contains('hello from script'));
  });

  test('S2 未加载技能 → 如实拒绝', () async {
    buildSkill();
    final r = await llm.runToolForTest('run_skill_script',
        <String, dynamic>{'name': 'hello.sh'});
    expect(r['success'], isFalse);
    expect(r['output'], contains('未加载'));
  });

  test('S3 未声明的脚本 → 拒绝', () async {
    final skillMd = buildSkill(scriptsDecl: 'hello.sh');
    // 添加一个存在但未声明的脚本
    File('${File(skillMd).parent.path}/scripts/other.sh')
        .writeAsStringSync('echo "other"\n');
    final doc = parseSkillMd(File(skillMd).readAsStringSync(),
        sourcePath: skillMd);
    activeSkillGuard.activate(doc);
    final r = await llm.runToolForTest('run_skill_script',
        <String, dynamic>{'name': 'other.sh'});
    expect(r['success'], isFalse);
    expect(r['output'], contains('未在'));
  });

  test('S4 非 .sh → 拒绝（当前安全边界）', () async {
    final skillMd = buildSkill();
    final doc = parseSkillMd(File(skillMd).readAsStringSync(),
        sourcePath: skillMd);
    activeSkillGuard.activate(doc);
    final r = await llm.runToolForTest('run_skill_script',
        <String, dynamic>{'name': 'evil.py'});
    expect(r['success'], isFalse);
    expect(r['output'], contains('.sh'));
  });

  test('S5 路径穿越 → 拒绝', () async {
    final skillMd = buildSkill();
    final doc = parseSkillMd(File(skillMd).readAsStringSync(),
        sourcePath: skillMd);
    activeSkillGuard.activate(doc);
    final r = await llm.runToolForTest('run_skill_script',
        <String, dynamic>{'name': '../evil.sh'});
    expect(r['success'], isFalse);
    expect(r['output'], contains('文件名'));
  });

  test('S6 执行成功后 scripts_executed → true', () async {
    final skillMd = buildSkill();
    final doc = parseSkillMd(File(skillMd).readAsStringSync(),
        sourcePath: skillMd);
    activeSkillGuard.activate(doc);
    expect(activeSkillGuard.status()['scripts_executed'], isFalse);
    final r = await llm.runToolForTest('run_skill_script',
        <String, dynamic>{'name': 'hello.sh'});
    expect(r['success'], isTrue);
    expect(activeSkillGuard.status()['scripts_executed'], isTrue);
  });
}
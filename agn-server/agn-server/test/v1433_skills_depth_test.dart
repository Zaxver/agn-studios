// v1.4.33 · P1-10：Skills 本地协议「从解析了没人用到真消费」回归。
//
// 报告断点（Latest-check.md §5 #10）：
//  1) skill_md.dart 解析了 allowed-tools，但 llm.dart 全文没消费；
//  2) load_skill 只返回一段正文，没有工具裁剪 / 角色绑定 / scripts 状态；
//  3) 渐进加载没有注入「真工具 schema」，只是提示词文本。
//
// 本测试钉死四件事：
//  A) frontmatter 声明真解析（allowed-tools / roles / scripts）；
//  B) ActiveSkillGuard 执行期裁剪 + 角色绑定 + 脱敏状态 + 未激活零回归；
//  C) llm.dart 真接线：schema 补 role / unload_skill、load_skill 返回真工具
//     schema、门控在 _runTool 真实生效、unload_skill 解除裁剪；
//  D) 诚实边界：scripts 恒标注 scripts_executed:false，绝不冒充已执行。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/llm.dart';
import 'package:agn_server/skill_guard.dart';
import 'package:agn_server/skill_md.dart';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late Store store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('agn-v1433-skills-');
    store = Store(dir.path)..seed();
  });

  tearDown(() {
    activeSkillGuard.clear(); // 全局单例，测试间必须复位，避免状态串味
    dir.deleteSync(recursive: true);
  });

  /// 在 <workspaceDir>/skills/<name>/SKILL.md 放一份真实技能文件。
  /// workspaceDir = ${store.dataDir}/workspace（未配置 bind_path 时）。
  void writeSkill(String name, String content) {
    final d = Directory('${dir.path}/workspace/skills/$name');
    d.createSync(recursive: true);
    File('${d.path}/SKILL.md').writeAsStringSync(content);
  }

  Map<String, dynamic> schemaByName(
      List<Map<String, dynamic>> schemas, String name) {
    for (final s in schemas) {
      final fn = s['function'];
      if (fn is Map && fn['name'] == name) {
        return <String, dynamic>{
          'schema': s,
          'parameters': fn['parameters'],
        };
      }
    }
    throw StateError('未找到工具声明：$name');
  }

  const String fullSkill = '''
---
name: 翻译官
description: 中英互译，保留术语
allowed-tools: device_info, read_file
roles: 译员, 校对
scripts: scripts/main.js
---
# 翻译官

按术语表逐句翻译，不臆造内容。
''';

  // ───────────────── A. frontmatter 真消费（skill_md.dart） ─────────────────
  group('A. SKILL.md frontmatter 真解析', () {
    test('A1 parseSkillMd 解析 name/description/allowed-tools/roles/scripts', () {
      final doc = parseSkillMd(fullSkill, sourcePath: 'skills/翻译官/SKILL.md');
      expect(doc.name, '翻译官');
      expect(doc.description, '中英互译，保留术语');
      expect(doc.body, contains('按术语表逐句翻译'));
      expect(doc.frontmatter['allowed-tools'], 'device_info, read_file');
      expect(parseSkillAllowedTools(doc), <String>['device_info', 'read_file']);
      expect(parseSkillRoles(doc), <String>['译员', '校对']);
      expect(parseSkillScripts(doc), <String>['scripts/main.js']);
      expect(stripFrontmatter(fullSkill), isNot(contains('allowed-tools')));
    });

    test('A2 键名兼容 + 分隔符兼容（中文逗号/分号/空白/换行）', () {
      final a = parseSkillMd('---\nallowed_tools: read_file，write_file\n---\n# x');
      expect(parseSkillAllowedTools(a), <String>['read_file', 'write_file']);
      final b = parseSkillMd('---\ntools: "calculate; grep_code"\n---\n# x');
      expect(parseSkillAllowedTools(b), <String>['calculate', 'grep_code']);
      final c = parseSkillMd('---\nname: p\nrole: 工程师\npersonas: 译员\n---\n# x');
      expect(parseSkillRoles(c), <String>['工程师']);
      final d = parseSkillMd('---\nscript: a.js\n---\n# x');
      expect(parseSkillScripts(d), <String>['a.js']);
    });

    test('A3 skillAllowsTool：未声明全允许 / 精确 / 通配 / 排除优先', () {
      final none = parseSkillMd('# 无 frontmatter');
      expect(parseSkillAllowedTools(none), isEmpty);
      expect(skillAllowsTool(none, 'delete_file'), isTrue,
          reason: '未声明一律不收紧');

      final exact = parseSkillMd('---\nallowed-tools: read_file, calculate\n---\n# x');
      expect(skillAllowsTool(exact, 'read_file'), isTrue);
      expect(skillAllowsTool(exact, 'write_file'), isFalse);

      final star = parseSkillMd('---\nallowed-tools: browser_*\n---\n# x');
      expect(skillAllowsTool(star, 'browser_navigate'), isTrue);
      expect(skillAllowsTool(star, 'read_file'), isFalse);

      final any = parseSkillMd('---\nallowed-tools: "*"\n---\n# x');
      expect(skillAllowsTool(any, 'anything_xyz'), isTrue);

      final excluded =
          parseSkillMd('---\nallowed-tools: *, -delete_file\n---\n# x');
      expect(skillAllowsTool(excluded, 'read_file'), isTrue);
      expect(skillAllowsTool(excluded, 'delete_file'), isFalse,
          reason: '-tool 排除优先于 *');
    });

    test('A4 skillMatchesRole：未声明不约束 / 大小写不敏感 / 未命中拒绝', () {
      final free = parseSkillMd('# x');
      expect(skillMatchesRole(free, null), isTrue);
      final bound = parseSkillMd('---\nroles: 译员, Reviewer\n---\n# x');
      expect(skillMatchesRole(bound, null), isFalse);
      expect(skillMatchesRole(bound, ''), isFalse);
      expect(skillMatchesRole(bound, '译员'), isTrue);
      expect(skillMatchesRole(bound, 'reviewer'), isTrue);
      expect(skillMatchesRole(bound, '访客'), isFalse);
    });

    test('A5 skillToolSchemas 从全集裁出真 schema（含 parameters）', () {
      final llm = LlmService(store);
      final all = llm.toolSchemasForTest();
      final doc = parseSkillMd('---\nallowed-tools: read_file, device_info\n---\n# x');
      final cut = skillToolSchemas(doc, all);
      expect(cut.length, 2);
      final names = cut
          .map((s) => (s['function'] as Map)['name'].toString())
          .toSet();
      expect(names, <String>{'read_file', 'device_info'});
      // 是「真工具 schema」而不是提示词字符串：带 type=function 与 parameters
      for (final s in cut) {
        expect(s['type'], 'function');
        final fn = s['function'] as Map;
        expect(fn['description'], isA<String>());
        expect((fn['parameters'] as Map)['type'], 'object');
        expect((fn['parameters'] as Map)['properties'], isA<Map>());
      }
      // 未声明 allowed-tools → 不把全集灌进去
      expect(skillToolSchemas(parseSkillMd('# x'), all), isEmpty);
      // 排除规则同样作用于 schema 裁剪
      final ex = parseSkillMd('---\nallowed-tools: *, -read_file\n---\n# x');
      final exNames = skillToolSchemas(ex, all)
          .map((s) => (s['function'] as Map)['name'].toString())
          .toSet();
      expect(exNames, isNot(contains('read_file')));
      expect(exNames.length, greaterThan(10), reason: '* 放行绝大多数工具');
    });
  });

  // ───────────────── B. ActiveSkillGuard 执行期门控 ─────────────────
  group('B. 活跃 Skill 门控', () {
    test('B1 默认未激活：denial 为 null、status 脱敏、scripts 未执行', () {
      expect(activeSkillGuard.isActive, isFalse);
      expect(activeSkillGuard.denial('read_file'), isNull);
      expect(activeSkillGuard.denial('delete_file'), isNull);
      final st = activeSkillGuard.status();
      expect(st['active'], isFalse);
      expect(st['scripts_executed'], isFalse);
      expect(st.toString(), isNot(contains('按术语表逐句翻译')));
    });

    test('B2 activate 成功返回声明，isActive 置真', () {
      final doc = parseSkillMd(fullSkill);
      final r = activeSkillGuard.activate(doc, role: '译员');
      expect(r['ok'], isTrue);
      expect(r['bound'], isTrue);
      expect(r['name'], '翻译官');
      expect(r['allowed_tools'], <String>['device_info', 'read_file']);
      expect(r['roles'], <String>['译员', '校对']);
      expect(r['scripts'], <String>['scripts/main.js']);
      expect(r['scripts_executed'], isFalse);
      expect(activeSkillGuard.isActive, isTrue);
    });

    test('B3 角色绑定不匹配：如实拒绝且不改变现有激活状态', () {
      final free = parseSkillMd('# 无约束技能');
      expect(activeSkillGuard.activate(free)['ok'], isTrue);
      final doc = parseSkillMd(fullSkill);
      final r = activeSkillGuard.activate(doc, role: '访客');
      expect(r['ok'], isFalse);
      expect(r['bound'], isFalse);
      expect(r['reason'].toString(), contains('角色绑定不匹配'));
      // 关键：失败的 activate 不得覆盖 / 清空已激活的技能
      expect(activeSkillGuard.isActive, isTrue);
      expect(activeSkillGuard.status()['name'], '无约束技能');
    });

    test('B4 denial：白名单外如实拒绝，load/unload 恒放行，白名单内放行', () {
      activeSkillGuard.activate(parseSkillMd(fullSkill), role: '译员');
      final d = activeSkillGuard.denial('write_file');
      expect(d, isNotNull);
      expect(d!['success'], isFalse);
      expect(d['skill_guard'], isTrue);
      expect(d['output'].toString(), contains('未执行'));
      expect(activeSkillGuard.denial('read_file'), isNull);
      expect(activeSkillGuard.denial('device_info'), isNull);
      expect(activeSkillGuard.denial('load_skill'), isNull);
      expect(activeSkillGuard.denial('unload_skill'), isNull);
    });

    test('B5 clear 恢复全集，status 如实反映脚本执行状态', () {
      activeSkillGuard.activate(parseSkillMd(fullSkill), role: '译员');
      final st = activeSkillGuard.status();
      expect(st['active'], isTrue);
      expect(st['scripts'], <String>['scripts/main.js']);
      // 审计 2026-11 §二.2：加载后未执行时如实 false；
      // run_skill_script 成功执行后翻转为 true（见 batch6 测试 S6）。
      expect(st['scripts_executed'], isFalse);
      expect(st['note'].toString(), contains('未执行'));
      activeSkillGuard.clear();
      expect(activeSkillGuard.isActive, isFalse);
      expect(activeSkillGuard.denial('write_file'), isNull);
      expect(activeSkillGuard.status()['scripts'], isEmpty);
      // clear 后 scripts_executed 复位
      expect(activeSkillGuard.status()['scripts_executed'], isFalse);
    });
  });

  // ───────────────── C. llm.dart 真接线 ─────────────────
  group('C. 主循环接线', () {
    test('C1 schema：load_skill 补 role 参数、新增 unload_skill', () {
      final llm = LlmService(store);
      final schemas = llm.toolSchemasForTest();
      final load = schemaByName(schemas, 'load_skill');
      final props = (load['parameters'] as Map)['properties'] as Map;
      expect(props.containsKey('name'), isTrue);
      expect(props.containsKey('role'), isTrue, reason: 'role 未进入声明');
      expect((load['parameters'] as Map)['required'], contains('name'));
      expect((load['schema'] as Map)['function']['description'].toString(),
          contains('allowed-tools'));
      final unload = schemaByName(schemas, 'unload_skill');
      expect((unload['parameters'] as Map)['type'], 'object');
      expect((unload['parameters'] as Map).containsKey('required'), isFalse,
          reason: 'unload_skill 无必需参数');
    });

    test('C2 load_skill 真文件：返回 frontmatter + 真工具 schema，门控激活', () async {
      writeSkill('翻译官', fullSkill);
      final llm = LlmService(store);
      final r = await llm.runToolForTest(
          'load_skill', <String, dynamic>{'name': '翻译官', 'role': '译员'});
      expect(r['success'], isTrue);
      final j = jsonDecode(r['output'] as String) as Map<String, dynamic>;
      expect(j['name'], '翻译官');
      expect(j['frontmatter_available'], isTrue);
      expect(j['active'], isTrue);
      expect(j['body'].toString(), contains('按术语表逐句翻译'));
      expect(j['allowed_tools'], <String>['device_info', 'read_file']);
      expect(j['roles'], <String>['译员', '校对']);
      expect(j['scripts'], <String>['scripts/main.js']);
      expect(j['scripts_executed'], isFalse, reason: '绝不冒充脚本已执行');
      final ts = j['tool_schemas'] as List;
      expect(ts.length, 2);
      for (final s in ts) {
        expect((s as Map)['type'], 'function');
        expect(((s['function'] as Map)['parameters'] as Map)['type'], 'object');
      }
      expect(activeSkillGuard.isActive, isTrue);
      expect(j['disclaimer'].toString(), contains('未执行'));
    });

    test('C3 执行期裁剪：白名单外不下发 bridge 且如实回灌，白名单内正常', () async {
      writeSkill('翻译官', fullSkill);
      final llm = LlmService(store);
      final seen = <String>[];
      llm.bridge = (tool, args) async {
        seen.add(tool);
        return <String, dynamic>{'success': true, 'output': 'ok'};
      };
      await llm.runToolForTest(
          'load_skill', <String, dynamic>{'name': '翻译官', 'role': '译员'});
      seen.clear();

      final blocked = await llm.runToolForTest(
          'browser_navigate', <String, dynamic>{'url': 'https://example.com'});
      expect(blocked['success'], isFalse);
      expect(blocked['skill_guard'], isTrue);
      expect(blocked['output'].toString(), contains('未执行'));
      expect(seen, isEmpty, reason: '被裁剪的工具绝不触达 bridge');

      final allowed =
          await llm.runToolForTest('device_info', <String, dynamic>{});
      expect(allowed['success'], isTrue);
      expect(seen, <String>['device_info']);
    });

    test('C4 角色绑定拒绝：load_skill 失败且门控不激活', () async {
      writeSkill('翻译官', fullSkill);
      final llm = LlmService(store);
      final r = await llm.runToolForTest(
          'load_skill', <String, dynamic>{'name': '翻译官', 'role': '访客'});
      expect(r['success'], isFalse);
      expect(r['output'].toString(), contains('角色绑定'));
      expect(activeSkillGuard.isActive, isFalse);
      expect(activeSkillGuard.denial('write_file'), isNull);
    });

    test('C5 unload_skill 解除裁剪，恢复完整工具集', () async {
      writeSkill('翻译官', fullSkill);
      final llm = LlmService(store);
      await llm.runToolForTest(
          'load_skill', <String, dynamic>{'name': '翻译官', 'role': '译员'});
      expect(activeSkillGuard.isActive, isTrue);
      final r =
          await llm.runToolForTest('unload_skill', <String, dynamic>{});
      expect(r['success'], isTrue);
      final j = jsonDecode(r['output'] as String) as Map<String, dynamic>;
      expect(j['was_active'], isTrue);
      expect(j['previous_skill'], '翻译官');
      expect(activeSkillGuard.isActive, isFalse);
      expect(activeSkillGuard.denial('browser_navigate'), isNull);
    });

    test('C6 无 frontmatter 的历史技能：不激活门控、零回归、如实标注', () async {
      store.skills.add(<String, dynamic>{
        'name': '旧技能',
        'desc': '历史条目',
        'prompt': '旧技能正文',
        'enabled': true,
      });
      final llm = LlmService(store);
      final r = await llm.runToolForTest(
          'load_skill', <String, dynamic>{'name': '旧技能'});
      expect(r['success'], isTrue);
      final j = jsonDecode(r['output'] as String) as Map<String, dynamic>;
      expect(j['frontmatter_available'], isFalse);
      expect(j['active'], isFalse);
      expect(j['tool_schemas'], isEmpty);
      expect(j['allowed_tools'], isEmpty);
      expect(j['scripts_executed'], isFalse);
      expect(j['body'].toString(), contains('旧技能正文'));
      expect(activeSkillGuard.isActive, isFalse,
          reason: '无 frontmatter 不得隐式收紧工具集');
    });

    test('C7 默认未激活零回归：普通工具正常执行、无 skill_guard 字段', () async {
      final llm = LlmService(store);
      final seen = <String>[];
      llm.bridge = (tool, args) async {
        seen.add(tool);
        return <String, dynamic>{'success': true, 'output': 'ok'};
      };
      expect(activeSkillGuard.isActive, isFalse);
      final r =
          await llm.runToolForTest('device_info', <String, dynamic>{});
      expect(r['success'], isTrue);
      expect(r.containsKey('skill_guard'), isFalse);
      expect(seen, <String>['device_info']);
    });

    test('C8 未知技能名如实返回未找到，不激活门控', () async {
      final llm = LlmService(store);
      final r = await llm.runToolForTest(
          'load_skill', <String, dynamic>{'name': '不存在的技能'});
      expect(r['success'], isFalse);
      expect(r['output'].toString(), contains('未找到技能'));
      expect(activeSkillGuard.isActive, isFalse);
    });
  });
}

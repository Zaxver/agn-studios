// v1.4.24 本地 Skills 协议：SKILL.md / frontmatter 解析、索引拼装、
// 渐进加载（扫描临时 skills/ 目录 + 兼容历史 store.skills + 去重/排序）。
import 'dart:io';

import 'package:agn_server/skill_md.dart';
import 'package:agn_server/skill_repo.dart';
import 'package:test/test.dart';

Directory _tempDir() {
  final dir = Directory.systemTemp.createTempSync('agn-skill-md-test');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

void main() {
  // ---------- parseSkillMd / SkillDoc ----------

  test('标准 frontmatter 解析（name/description/其余键/引号剥离/body）', () {
    const content = '---\n'
        'name: 翻译助手\n'
        'description: 中英互译\n'
        'allowed-tools: read_file, write_file\n'
        'version: "1.2"\n'
        '---\n\n'
        '# 翻译助手\n\n'
        '请逐句翻译。\n';
    final d = parseSkillMd(content, sourcePath: '/ws/skills/t/SKILL.md');
    expect(d.name, '翻译助手');
    expect(d.description, '中英互译');
    expect(d.frontmatter['allowed-tools'], 'read_file, write_file');
    expect(d.frontmatter['version'], '1.2', reason: '值去掉首尾引号');
    expect(d.body.startsWith('#'), isTrue);
    expect(d.body, contains('请逐句翻译。'));
    expect(d.sourcePath, '/ws/skills/t/SKILL.md');
  });

  test('无 frontmatter 时用首个 # 标题作 name，body = 全文', () {
    const content = '# 代码审查\n\n逐条指出问题。\n';
    final d = parseSkillMd(content);
    expect(d.name, '代码审查');
    expect(d.frontmatter, isEmpty);
    expect(d.body, contains('逐条指出问题。'));
  });

  test('缺失 name 回落：frontmatter 无 name → 用 # 标题', () {
    const content = '---\ndescription: 只有描述\n---\n\n# 标题回落\n正文';
    final d = parseSkillMd(content);
    expect(d.name, '标题回落');
    expect(d.description, '只有描述');
  });

  test('缺失 name 回落：无标题 → sourcePath 文件名去扩展名', () {
    final d = parseSkillMd('就是一段纯文本，没有标题。',
        sourcePath: '/a/b/my-skill.md');
    expect(d.name, 'my-skill');
  });

  test('缺失 name 回落：无标题且无 sourcePath → 未命名技能', () {
    final d = parseSkillMd('纯文本无标题');
    expect(d.name, '未命名技能');
  });

  test('多行 | description 块（缩进行合并为一段）', () {
    const content = '---\n'
        'name: 长描述\n'
        'description: |\n'
        '  第一行说明\n'
        '  第二行说明\n'
        'version: 3\n'
        '---\n'
        '正文段落。\n';
    final d = parseSkillMd(content);
    expect(d.name, '长描述');
    expect(d.description, '第一行说明\n第二行说明');
    expect(d.frontmatter['version'], '3', reason: '块结束后继续解析其它键');
    expect(d.body.trim(), '正文段落。');
  });

  test('frontmatter 忽略 # 注释行，其余键原样保留', () {
    const content = '---\n'
        '# 这是注释\n'
        'name: "带引号名"\n'
        "description: '单引号描述'\n"
        'license: MIT\n'
        'allowed-tools: read_file\n'
        '---\n正文\n';
    final d = parseSkillMd(content);
    expect(d.name, '带引号名');
    expect(d.description, '单引号描述');
    expect(d.frontmatter['license'], 'MIT');
    expect(d.frontmatter['allowed-tools'], 'read_file');
    expect(d.frontmatter.containsKey('# 这是注释'), isFalse);
  });

  test('未闭合 frontmatter 当作无 frontmatter', () {
    final d = parseSkillMd('---\nname: 忘了闭合\n# 标题X\n正文');
    expect(d.frontmatter, isEmpty);
    expect(d.name, '标题X');
  });

  // ---------- stripFrontmatter / skillIndexLine / skillFullBody ----------

  test('stripFrontmatter 去掉 frontmatter 块并去前导空行', () {
    const content = '---\nname: X\n---\n\n# 标题\n\n正文';
    expect(stripFrontmatter(content), '# 标题\n\n正文');
    expect(stripFrontmatter('\n\n纯正文'), '纯正文');
  });

  test('skillIndexLine 带描述 → «name»（desc）', () {
    final d = parseSkillMd('---\nname: A\ndescription: 说明\n---\n正文');
    expect(skillIndexLine(d), '«A»（说明）');
  });

  test('skillIndexLine 不带描述 → «name»', () {
    final d = parseSkillMd('---\nname: A\n---\n正文');
    expect(skillIndexLine(d), '«A»');
  });

  test('skillFullBody 不重复加同名 # 标题', () {
    final d = parseSkillMd('---\n'
        'name: 翻译助手\ndescription: 中英互译\n---\n\n'
        '# 翻译助手\n\n请翻译。');
    final full = skillFullBody(d);
    expect(full, contains('请翻译。'));
    expect(full, contains('中英互译'));
    expect(RegExp(r'^# 翻译助手$', multiLine: true).allMatches(full).length, 1);
  });

  test('skillFullBody 无同名标题时补 # 标题 + 描述 + body', () {
    final d = parseSkillMd('---\n'
        'name: 代码审查\ndescription: 逐条审查\n---\n请审查代码。');
    final full = skillFullBody(d);
    expect(full, startsWith('# 代码审查'));
    expect(full, contains('逐条审查'));
    expect(full, contains('请审查代码。'));
  });

  // ---------- LoadedSkill / loadUserSkills ----------

  test('LoadedSkill.toJson 字段完整', () {
    const s = LoadedSkill(
        name: 'N', desc: 'D', prompt: 'P', path: '/x', fromFile: true);
    expect(s.toJson(), {
      'name': 'N',
      'desc': 'D',
      'prompt': 'P',
      'path': '/x',
      'fromFile': true,
    });
  });

  test('loadUserSkills 扫描临时目录：子目录 SKILL.md + 直接 *.md', () {
    final dir = _tempDir();
    final alpha = Directory('${dir.path}/skills/alpha')
      ..createSync(recursive: true);
    File('${alpha.path}/SKILL.md').writeAsStringSync('---\n'
        'name: Alpha技能\ndescription: 阿尔法\n---\n\n'
        '# Alpha技能\n\n做阿尔法。');
    File('${dir.path}/skills/beta.md')
        .writeAsStringSync('这是 beta 的纯文本说明。');

    final loaded = SkillRepo.loadUserSkills(
        workspaceDir: dir.path, storeSkills: const []);

    expect(loaded.length, 2);
    final a = loaded.firstWhere((s) => s.name == 'Alpha技能');
    expect(a.fromFile, isTrue);
    expect(a.desc, '阿尔法');
    expect(a.prompt, contains('做阿尔法。'));
    final b = loaded.firstWhere((s) => s.name == 'beta');
    expect(b.fromFile, isTrue);
    expect(b.prompt, contains('这是 beta 的纯文本说明。'));
    expect(b.path, endsWith('beta.md'));
    expect(loaded.first.name.compareTo(loaded.last.name) <= 0, isTrue,
        reason: '按 name 排序');
  });

  test('loadUserSkills 兼容 store.skills（仅 enabled 且 prompt 非空）', () {
    final dir = _tempDir();
    final storeSkills = <dynamic>[
      {'name': '历史A', 'desc': '旧描述', 'prompt': '旧正文A', 'enabled': true},
      {'name': '历史B', 'desc': '', 'prompt': '旧正文B', 'enabled': false},
      {'name': '历史C', 'desc': '', 'prompt': '', 'enabled': true},
      {'name': '历史D', 'desc': '', 'prompt': '旧正文D', 'enabled': true},
    ];
    final loaded = SkillRepo.loadUserSkills(
        workspaceDir: dir.path, storeSkills: storeSkills);
    expect(loaded.map((s) => s.name).toList(), ['历史A', '历史D']);
    expect(loaded.every((s) => s.fromFile == false && s.path == ''), isTrue);
    expect(loaded.first.prompt, '旧正文A');
    expect(loaded.first.desc, '旧描述');
  });

  test('loadUserSkills 同名去重：文件版优先', () {
    final dir = _tempDir();
    final dup = Directory('${dir.path}/skills/dup')..createSync(recursive: true);
    File('${dup.path}/SKILL.md').writeAsStringSync('---\n'
        'name: 同名\ndescription: 文件描述\n---\n文件正文。');
    final loaded = SkillRepo.loadUserSkills(
      workspaceDir: dir.path,
      storeSkills: <dynamic>[
        {'name': '同名', 'desc': 'store', 'prompt': 'store正文', 'enabled': true},
      ],
    );
    expect(loaded.length, 1);
    expect(loaded.single.fromFile, isTrue);
    expect(loaded.single.prompt, contains('文件正文。'));
  });

  test('loadUserSkills 目录不存在：不抛异常、log 记录、返回空', () {
    final dir = _tempDir();
    final logs = <String>[];
    final loaded = SkillRepo.loadUserSkills(
        workspaceDir: dir.path, storeSkills: const [], log: logs.add);
    expect(loaded, isEmpty);
    expect(logs, isNotEmpty);
  });

  // ---------- progressiveIndex ----------

  test('progressiveIndex 空列表返回空串', () {
    expect(SkillRepo.progressiveIndex(const []), '');
  });

  test('progressiveIndex 非空：标题 + 索引行 + load_skill 指引', () {
    final idx = SkillRepo.progressiveIndex(const [
      LoadedSkill(
          name: 'A', desc: '描述A', prompt: 'P', path: '', fromFile: false),
      LoadedSkill(
          name: 'B', desc: '', prompt: 'P', path: '', fromFile: true),
    ]);
    expect(idx, contains('【可用本地技能（渐进加载）】'));
    expect(idx, contains('- «A»（描述A）'));
    expect(idx, contains('- «B»'));
    expect(idx, contains('load_skill'));
    expect(idx, contains('不要凭空猜测技能内容。'));
  });

  // ---------- loadSkillBody ----------

  test('loadSkillBody 精确匹配（trim + 大小写不敏感）', () {
    final skills = [
      const LoadedSkill(
          name: '翻译助手', desc: '', prompt: '完整正文', path: '', fromFile: false),
      const LoadedSkill(
          name: 'CodeReview', desc: '', prompt: 'P2', path: '', fromFile: false),
    ];
    final r = SkillRepo.loadSkillBody(skills, '  翻译助手  ');
    expect(r, isNotNull);
    expect(r, contains('以下是技能「翻译助手」的完整说明：'));
    expect(r, contains('«翻译助手»'));
    expect(r, contains('完整正文'));

    final r2 = SkillRepo.loadSkillBody(skills, '  codereview ');
    expect(r2, isNotNull);
    expect(r2, contains('«CodeReview»'));
  });

  test('loadSkillBody 模糊 contains 命中', () {
    final r = SkillRepo.loadSkillBody(const [
      LoadedSkill(
          name: '代码审查助手', desc: '', prompt: 'P', path: '', fromFile: false),
    ], '审查');
    expect(r, isNotNull);
    expect(r, contains('«代码审查助手»'));
  });

  test('loadSkillBody 未命中返回 null', () {
    final skills = const [
      LoadedSkill(
          name: '翻译助手', desc: '', prompt: 'P', path: '', fromFile: false),
    ];
    expect(SkillRepo.loadSkillBody(skills, '不存在'), isNull);
    expect(SkillRepo.loadSkillBody(const [], '任意'), isNull);
    expect(SkillRepo.loadSkillBody(skills, '   '), isNull);
  });
}

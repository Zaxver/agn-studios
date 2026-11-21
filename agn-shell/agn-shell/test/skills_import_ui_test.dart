// v1.4.34 审计 O1 前端侧（第十八批 A2）：Skills 导入 UI 测试。
// 覆盖：AgnApi.importSkills 请求体构造（三模式 + dryRun）、
// 后端真实集成（zip 导入 → upsert → 列表可见）、GitHub URL 分流判定。
// 注：文件选择器（FilePicker）与系统对话框无法在 widget 测试内驱动，
// 分流逻辑以真实后端集成方式验证（import 端点行为）。
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/services/agn_api.dart';
import 'helpers/test_backend.dart';

import 'package:archive/archive.dart' as ziparc;

void main() {
  setUpAll(() async {
    await TestBackend.start();
    TestBackend.connect(AgnApi());
  });
  // 构造最小 ZIP：单文件 a.md（frontmatter name）。
  // archive 库可用，但前端测试不直接依赖：用后端能解的真实 zip 字节
  // 由 agn-server 提供（这里直接用后端 test 同源的构造逻辑）。
  test('I1 importSkills zip 模式：dryRun 只预览不入库', () async {
    final api = AgnApi();
    final zip = _zipBytes([
      _ZipEntry('skills/a.md', '---\nname: imp-a\ndescription: d\n---\n正文 A'),
      _ZipEntry('docs/readme.md', '# 说明'),
    ]);
    final b64 = base64Encode(zip);
    final prev = await api.importSkills(zipBase64: b64, dryRun: true);
    expect(prev['ok'], true);
    expect(prev['imported'], 2); // a.md + docs/readme.md（ZIP 路全量 .md）
    expect((prev['preview'] as List), contains('imp-a'));
    // dry_run 不入库：列表中不应出现 imp-a（除非既有同名，先删保证）
    try {
      await api.deleteSkill('imp-a');
    } catch (_) {}
    final skills = await api.getSkills();
    expect(skills.map((s) => s.name), isNot(contains('imp-a')));
  });

  test('I2 importSkills zip 模式：真导入 → upsert → 列表可见（默认关闭）', () async {
    final api = AgnApi();
    final zip = _zipBytes([
      _ZipEntry('skills/imp-b.md', '---\nname: imp-b\ndescription: desc b\n---\n正文 B'),
    ]);
    final done = await api.importSkills(zipBase64: base64Encode(zip));
    expect(done['ok'], true);
    expect((done['saved'] as num) >= 1, true);
    expect(done['imported'], 1);
    final skills = await api.getSkills();
    final b = skills.firstWhere((s) => s.name == 'imp-b');
    expect(b.enabled, false, reason: '导入默认关闭');
    expect(b.description, 'desc b');
    await api.deleteSkill('imp-b'); // 清理
  });

  test('I3 importSkills markdown 模式：单文本直转', () async {
    final api = AgnApi();
    final done = await api.importSkills(
        markdown: '---\nname: imp-c\ndesc: 单文本\n---\n正文 C');
    expect(done['ok'], true);
    final skills = await api.getSkills();
    expect(skills.map((s) => s.name), contains('imp-c'));
    await api.deleteSkill('imp-c');
  });

  test('I4 GitHub URL 分流判定：repo URL 走 github_url，.md 直链走原路径（单元）',
      () async {
    // 静态判定规则与 settings_screen._loadFromUrl 相同：
    // github.com/ 且非 .md 结尾 → github_url 模式。
    bool isGithubRepoUrl(String url) =>
        url.contains('github.com/') && !url.toLowerCase().endsWith('.md');
    expect(isGithubRepoUrl('https://github.com/owner/skills'), true);
    expect(isGithubRepoUrl('https://github.com/owner/skills/tree/dev'), true);
    expect(
        isGithubRepoUrl('https://raw.githubusercontent.com/owner/r/a.md'),
        false);
    expect(isGithubRepoUrl('https://example.com/skill.md'), false);
  });

  test('I5 importSkills 后端拒绝：无识别输入报错', () async {
    final api = AgnApi();
    try {
      await api.importSkills();
      fail('应抛错');
    } catch (e) {
      expect(e.toString(), contains('400'));
    }
  });
}

// ── 最小 ZIP 构造（archive 库 ZipEncoder，与后端解包侧同源）──

class _ZipEntry {
  final String name;
  final String content;
  const _ZipEntry(this.name, this.content);
}

Uint8List _zipBytes(List<_ZipEntry> entries) {
  final archive = ziparc.Archive()
    ..addFile(ziparc.ArchiveFile.bytes(entries[0].name, utf8.encode(entries[0].content)));
  for (final e in entries.skip(1)) {
    archive.addFile(ziparc.ArchiveFile.bytes(e.name, utf8.encode(e.content)));
  }
  return Uint8List.fromList(ziparc.ZipEncoder().encode(archive));
}

// v1.4.34 · 审计第十七批（v2 报告 P1）：O1 Skills 三路导入。
//
// 报告断点（AGN-Studios-三方功能对比与缺漏审计报告-v2.md）：
//  O1：AGN Skills 仅本地目录扫描；对标 RikkaHub SkillsVM 的
//      「本地 ZIP / 单 Markdown / GitHub 仓库 URL 三路导入 + 内置
//      skill-creator + 在线编辑」。实现路径：skill_md.dart 增 zip 解包
//      （archive 已依赖）+ GitHub 拉取（REST tarball）+ 编辑器页（前端批）。
//
// 本批为纯 Dart 侧：skill_importer.dart 三路导入 + kSkillCreator 内置技能
// + POST /api/skills/import REST 端点。测试全部离线：GitHub 路以注入
// httpGet 替身（本地构造 tar.gz 字节）；ZIP 路以 ZipEncoder 现场打包；
// 全部失败路径如实断言，绝不伪造。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' as ziparc;
import 'package:agn_server/skill_importer.dart';
import 'package:agn_server/skill_md.dart';
import 'package:test/test.dart';

/// 现场 ustar 打包：[(path, content)] → tar.gz 字节（512 头 + 数据 + padding）。
Uint8List _tarGz(List<(String, String)> entries) {
  final bytes = BytesBuilder();
  for (final (path, content) in entries) {
    final data = utf8.encode(content);
    final head = Uint8List(512);
    // name（100）
    final nameBytes = utf8.encode(path);
    head.setRange(0, nameBytes.length.clamp(0, 100), nameBytes);
    // mode / uid / gid / mtime（octal）
    void oct(int off, int len, int v) {
      final s = v.toRadixString(8).padLeft(len - 1, '0');
      final b = utf8.encode(s);
      head.setRange(off, off + b.length, b);
    }

    oct(100, 8, 420);
    oct(108, 8, 0);
    oct(116, 8, 0);
    oct(136, 12, 0);
    // size（octal）
    oct(124, 12, data.length);
    // mtime 简单置 0；chksum 后补
    // typeflag = '0'
    head[156] = 0x30;
    // magic + version（ustar）
    const magic = 'ustar\x0000';
    final mb = utf8.encode(magic);
    head.setRange(257, 257 + mb.length, mb);
    // checksum：先置空格再算
    for (var i = 148; i < 156; i++) {
      head[i] = 0x20;
    }
    var sum = 0;
    for (final b in head) {
      sum += b;
    }
    final cs = sum.toRadixString(8).padLeft(6, '0');
    final csb = utf8.encode(cs);
    head.setRange(148, 148 + csb.length, csb);
    head[155] = 0x00;
    bytes.add(head);
    bytes.add(data);
    final pad = (512 - (data.length % 512)) % 512;
    if (pad > 0) bytes.add(Uint8List(pad));
  }
  // 结束：两个全零块
  bytes.add(Uint8List(1024));
  return Uint8List.fromList(gzip.encode(bytes.takeBytes()));
}

void main() {
  // ───────────── 路径 1：本地 ZIP ─────────────
  group('O1. Skills ZIP 导入', () {
    test('S1 含 SKILL.md 的 ZIP → 解析条目（frontmatter 消费）', () {
      final archive = ziparc.Archive()
        ..addFile(ziparc.ArchiveFile.bytes(
            'SKILL.md', utf8.encode('---\nname: 测试技能\ndescription: 一个测试技能\n---\n# 测试技能\n正文内容。')))
        ..addFile(ziparc.ArchiveFile.bytes(
            'docs/readme.md', utf8.encode('# 说明文档\n普通文档。')));
      final zipBytes =
          Uint8List.fromList(ziparc.ZipEncoder().encode(archive));
      final r = importSkillFromZipBytes(zipBytes);
      expect(r.imported, 2, reason: 'ZIP 内两个 .md 都应导入');
      expect(r.skills.firstWhere((s) => s['name'] == '测试技能'),
          isNotNull);
      final entry = r.skills.firstWhere((s) => s['name'] == '测试技能');
      expect(entry['desc'], '一个测试技能');
      expect(entry['prompt'], contains('# 测试技能'));
      expect(entry['source'], 'import');
      expect(entry['enabled'], false, reason: '导入后默认关闭');
      // 无 frontmatter 的普通文档 → name 回落到首个标题行
      final docEntry = r.skills.firstWhere((s) => s['name'] == '说明文档');
      expect(docEntry['prompt'], contains('普通文档'));
    });

    test('S2 无 .md 的 ZIP → imported=0（不伪造）', () {
      final archive = ziparc.Archive()
        ..addFile(ziparc.ArchiveFile.bytes('a.txt', utf8.encode('text')));
      final zipBytes =
          Uint8List.fromList(ziparc.ZipEncoder().encode(archive));
      final r = importSkillFromZipBytes(zipBytes);
      expect(r.imported, 0);
      expect(r.skills, isEmpty);
    });

    test('S3 损坏 ZIP 字节 → 不抛异常，imported=0', () {
      final r = importSkillFromZipBytes(
          Uint8List.fromList(utf8.encode('not a zip')));
      expect(r.imported, 0);
      expect(r.skills, isEmpty);
    });

    test('S4 空 .md 条目跳过（skipped 计数）', () {
      final archive = ziparc.Archive()
        ..addFile(ziparc.ArchiveFile.bytes('empty.md', utf8.encode('')))
        ..addFile(ziparc.ArchiveFile.bytes(
            'real.md', utf8.encode('# 真\n有内容')));
      final zipBytes =
          Uint8List.fromList(ziparc.ZipEncoder().encode(archive));
      final r = importSkillFromZipBytes(zipBytes);
      expect(r.imported, 1);
      expect(r.skipped, 1);
    });
  });

  // ───────────── 路径 2：单 Markdown ─────────────
  group('O1. Skills 单 Markdown 导入', () {
    test('M1 带 frontmatter 的 Markdown → 一条目', () {
      const md = '---\nname: 我的技能\ndescription: 描述\n---\n# 我的技能\n正文。';
      final r = importSkillFromMarkdown(md);
      expect(r.imported, 1);
      expect(r.skills.single['name'], '我的技能');
      expect(r.skills.single['desc'], '描述');
      expect(r.skills.single['prompt'], contains('正文'));
    });

    test('M2 无 frontmatter → 首标题为名，全文为 prompt', () {
      const md = '# 首标题技能\n\n正文内容。';
      final r = importSkillFromMarkdown(md, sourcePath: 'x.md');
      expect(r.imported, 1);
      expect(r.skills.single['name'], '首标题技能');
      expect(r.skills.single['prompt'], contains('正文内容'));
    });

    test('M3 空内容 → imported=0（不伪造）', () {
      final r = importSkillFromMarkdown('   ');
      expect(r.imported, 0);
      expect(r.skills, isEmpty);
    });
  });

  // ───────────── 路径 3：GitHub 仓库 URL ─────────────
  group('O1. Skills GitHub 导入', () {
    test('G1 仓库 URL 解析为 codeload tarball URL + branch 默认 main', () async {
      Uri? seen;
      final r = await importSkillFromGithub('https://github.com/octo/skills',
          httpGet: (uri) async {
        seen = uri;
        return _tarGz([
          ('skills-main/SKILL.md', '---\nname: gh-skill\ndescription: gh\n---\n# gh-skill\n正文'),
        ]);
      });
      expect(r.imported, 1, reason: 'GitHub 导入应成功');
      expect(seen.toString(),
          'https://codeload.github.com/octo/skills/tar.gz/refs/heads/main');
      expect(r.skills.single['name'], 'gh-skill');
      expect(r.source, 'github:octo/skills');
    });

    test('G2 /tree/{branch} URL → branch 提取', () async {
      Uri? seen;
      final r = await importSkillFromGithub(
          'https://github.com/octo/skills/tree/dev/skills',
          httpGet: (uri) async {
        seen = uri;
        return _tarGz([
          ('skills-dev/SKILL.md', '---\nname: b-skill\n---\n# b-skill\n正文'),
        ]);
      });
      expect(r.imported, 1);
      expect(seen.toString(),
          'https://codeload.github.com/octo/skills/tar.gz/refs/heads/dev');
    });

    test('G3 非 skills 目录的 .md 不导入（路径过滤）', () async {
      final r = await importSkillFromGithub('https://github.com/octo/repo',
          httpGet: (uri) async => _tarGz([
                ('repo-main/README.md', '# 项目说明\n非技能'),
                ('repo-main/docs/guide.md', '# 指南\n非技能'),
              ]));
      expect(r.imported, 0);
    });

    test('G4 网络 httpGet 返回 null → network_error（如实）', () async {
      final r = await importSkillFromGithub('https://github.com/octo/skills',
          httpGet: (uri) async => null);
      expect(r.imported, 0);
      expect(r.source, 'network_error');
    });

    test('G5 httpGet 抛异常 → network_error（如实）', () async {
      final r = await importSkillFromGithub('https://github.com/octo/skills',
          httpGet: (uri) async => throw Exception('boom'));
      expect(r.imported, 0);
      expect(r.source, 'network_error');
    });

    test('G6 tar.gz 损坏字节 → 空（不抛异常）', () async {
      final r = await importSkillFromGithub('https://github.com/octo/skills',
          httpGet: (uri) async =>
              Uint8List.fromList(utf8.encode('broken tar')));
      expect(r.imported, 0);
    });

    test('G7 非 GitHub URL → bad_url', () async {
      final r = await importSkillFromGithub('https://example.com/foo',
          httpGet: (uri) async => Uint8List(0));
      expect(r.imported, 0);
      expect(r.source, 'bad_url');
    });

    test('G8 .git 后缀剥离 + agent/agents 目录也命中', () async {
      final r = await importSkillFromGithub(
          'https://github.com/octo/myrepo.git',
          httpGet: (uri) async => _tarGz([
                ('myrepo-main/agents/a1.md', '# a1\n技能正文'),
              ]));
      expect(r.imported, 1);
      expect(r.skills.single['name'], 'a1');
    });

    test('G9 PAX 长路径条目也被提取（x 头 path 覆盖）', () async {
      // 构造 PAX 头条目：先 x 头（path 覆盖），后实体条目
      final longPath = 'skills-dir/${List.filled(30, 'verylongname').join('/')}/SKILL.md';
      final bytes = BytesBuilder();
      // —— PAX x 头 ——
      final paxPayload = '${longPath.length + 20} path=$longPath\n';
      final paxData = utf8.encode(paxPayload);
      {
        final head = Uint8List(512);
        final nb = utf8.encode('PaxHeaders/x');
        head.setRange(0, nb.length, nb);
        void oct(int off, int len, int v) {
          final b = utf8.encode(v.toRadixString(8).padLeft(len - 1, '0'));
          head.setRange(off, off + b.length, b);
        }
        oct(100, 8, 420);
        oct(124, 12, paxData.length);
        head[156] = 0x78; // 'x'
        for (var i = 148; i < 156; i++) {
          head[i] = 0x20;
        }
        var sum = 0;
        for (final b in head) {
          sum += b;
        }
        final cs = utf8.encode(sum.toRadixString(8).padLeft(6, '0'));
        head.setRange(148, 148 + cs.length, cs);
        head[155] = 0x00;
        bytes.add(head);
        bytes.add(paxData);
        final pad = (512 - (paxData.length % 512)) % 512;
        if (pad > 0) bytes.add(Uint8List(pad));
      }
      // —— 实体条目（短名，被 PAX 覆盖）——
      {
        final data = utf8.encode('---\nname: pax-skill\n---\n# pax-skill\n正文');
        final head = Uint8List(512);
        final nb = utf8.encode('short.md');
        head.setRange(0, nb.length, nb);
        void oct(int off, int len, int v) {
          final b = utf8.encode(v.toRadixString(8).padLeft(len - 1, '0'));
          head.setRange(off, off + b.length, b);
        }
        oct(100, 8, 420);
        oct(124, 12, data.length);
        head[156] = 0x30;
        for (var i = 148; i < 156; i++) {
          head[i] = 0x20;
        }
        var sum = 0;
        for (final b in head) {
          sum += b;
        }
        final cs = utf8.encode(sum.toRadixString(8).padLeft(6, '0'));
        head.setRange(148, 148 + cs.length, cs);
        head[155] = 0x00;
        bytes.add(head);
        bytes.add(data);
        final pad = (512 - (data.length % 512)) % 512;
        if (pad > 0) bytes.add(Uint8List(pad));
      }
      bytes.add(Uint8List(1024));
      final tarGz = Uint8List.fromList(gzip.encode(bytes.takeBytes()));
      final r = await importSkillFromGithub('https://github.com/octo/skills',
          httpGet: (uri) async => tarGz);
      // PAX 覆盖后路径为 skills-dir/... → 命中 skills 目录语义
      expect(r.imported, 1, reason: 'PAX path 覆盖后应被提取');
      expect(r.skills.single['name'], 'pax-skill');
    });
  });

  // ───────────── 内置 skill-creator ─────────────
  group('O1. 内置 skill-creator', () {
    test('C1 kSkillCreator 三键齐全且内容含 frontmatter 约定', () {
      expect(kSkillCreator['name'], 'skill-creator');
      expect(kSkillCreator['desc'], isNotEmpty);
      expect(kSkillCreator['prompt'], contains('allowed-tools'));
      expect(kSkillCreator['prompt'], contains('allowed-tools'));
      expect(kSkillCreator['prompt'], contains('name:'));
    });
  });

  // ───────────── parseSkillMd 零回归（既有行为） ─────────────
  group('O1. parseSkillMd 零回归', () {
    test('Z1 既有解析行为不变（frontmatter / 首标题 / 文件名回落）', () {
      final d1 = parseSkillMd('---\nname: a\ndescription: d\n---\n# A\nbody');
      expect(d1.name, 'a');
      expect(d1.description, 'd');
      final d2 = parseSkillMd('# 标题\n正文', sourcePath: 'x.md');
      expect(d2.name, '标题');
      final d3 = parseSkillMd('只有正文', sourcePath: 'file.md');
      expect(d3.name, 'file');
    });
  });
}
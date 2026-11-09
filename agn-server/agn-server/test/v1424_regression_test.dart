/// v1.4.24：主 agent P0 / P1 接线回归（复比报告 §4 / §6）。
///
/// 覆盖：MCP stdio 的 Android 可执行前提探测、MCP 工具级启用配置的
/// REST + 持久化 + 恢复、本地 Skills 协议的扫描 / 渐进索引 / 按需取全文。
/// 不重测子 agent 自己已覆盖的协议编解码与 frontmatter 细节。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/mcp_api.dart';
import 'package:agn_server/mcp_transport.dart';
import 'package:agn_server/skill_md.dart';
import 'package:agn_server/skill_repo.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

shelf.Request req(String method, String path, [Object? body]) => shelf.Request(
      method,
      Uri.parse('http://localhost$path'),
      body: body == null ? null : jsonEncode(body),
    );

Future<Map<String, dynamic>> jsonBody(FutureOr<shelf.Response> r) async {
  final res = await r;
  return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
}

void main() {
  group('P0-① MCP stdio 的 Android 可执行前提', () {
    test('Android 上探测不存在的运行时 → 明确失败原因与替代方案', () async {
      final p = await probeStdioRuntime('agn-definitely-missing-runtime-xyz',
          android: true);
      expect(p.ok, isFalse);
      expect(p.reason, contains('Android'));
      expect(p.reason, contains('SSE'));
      expect(p.reason, contains('node'));
    });

    test('桌面 / 服务器环境直接放行，不破坏既有 stdio e2e', () async {
      final p = await probeStdioRuntime('anything', android: false);
      expect(p.ok, isTrue);
      expect(p.reason, isEmpty);
    });

    test('stdioUnavailableNote 含平台说明与 SSE 替代方案', () {
      final s = stdioUnavailableNote('uvx');
      expect(s, contains('uvx'));
      expect(s, contains('Android'));
      expect(s, contains('SSE'));
    });

    test('空 command 明确报错', () async {
      final p = await probeStdioRuntime('  ', android: true);
      expect(p.ok, isFalse);
      expect(p.reason, contains('command'));
    });
  });

  group('P1-⑦ MCP 工具级启用配置', () {
    late Directory dir;
    late Store store;
    late McpRegistry reg;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('agn-v1424-mcp-');
      store = Store(dir.path)..seed();
      reg = McpRegistry(store);
    });

    tearDown(() async {
      await reg.dispose();
      dir.deleteSync(recursive: true);
    });

    test('GET /config 默认空 disabled_tools', () async {
      await reg.init();
      final j = await jsonBody(reg.getConfig(req('GET', '/api/mcp/config')));
      expect(j['disabled_tools'], isA<List>());
      expect(j['disabled_tools'], isEmpty);
    });

    test('POST /config 落盘并能被新 Registry 恢复', () async {
      await reg.init();
      final j = await jsonBody(reg.setConfig(req('POST', '/api/mcp/config', {
        'disabled_tools': ['mcp__srv__toolA', 'mcp__srv__toolB']
      })));
      expect(j['ok'], isTrue);
      expect((j['disabled_tools'] as List).length, 2);
      final mcpCfg = store.config['mcp'];
      expect(mcpCfg, isA<Map>());
      expect((mcpCfg as Map)['disabled_tools'], isA<List>());

      final reg2 = McpRegistry(store);
      await reg2.init();
      final j2 = await jsonBody(reg2.getConfig(req('GET', '/api/mcp/config')));
      expect(j2['disabled_tools'], contains('mcp__srv__toolA'));
      expect(j2['disabled_tools'], contains('mcp__srv__toolB'));
      await reg2.dispose();
    });

    test('POST /config 非法 body → 400 且不改状态', () async {
      await reg.init();
      final r = await reg.setConfig(req('POST', '/api/mcp/config', {'bad': 1}));
      expect(r.statusCode, 400);
      final after = await jsonBody(reg.getConfig(req('GET', '/api/mcp/config')));
      expect(after['disabled_tools'], isEmpty);
    });

    test('GET /servers 同时回传 disabled_tools', () async {
      await reg.init();
      final j = await jsonBody(reg.listServers(req('GET', '/api/mcp/servers')));
      expect(j.containsKey('disabled_tools'), isTrue);
      expect(j.containsKey('tool_count'), isTrue);
    });

    test('init() 不预写 mcp 配置段（旧数据零迁移语义不变）', () async {
      await reg.init();
      expect(store.config.containsKey('mcp'), isFalse);
    });
  });

  group('P1-⑥ 本地 Skills 协议接线', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('agn-v1424-skills-');
    });

    tearDown(() {
      dir.deleteSync(recursive: true);
    });

    test('扫描 SKILL.md 并生成「只列名字」的渐进索引', () {
      final d = Directory('${dir.path}/skills/alpha')
        ..createSync(recursive: true);
      File('${d.path}/SKILL.md').writeAsStringSync(
          '---\nname: 代码审查\ndescription: 逐条审查缺陷\n---\n'
          '# 代码审查\n按严重度排序。\n');
      final loaded = SkillRepo.loadUserSkills(
          workspaceDir: dir.path, storeSkills: <dynamic>[]);
      expect(loaded.any((s) => s.name == '代码审查'), isTrue);
      final idx = SkillRepo.progressiveIndex(loaded);
      expect(idx, contains('代码审查'));
      expect(idx, contains('load_skill'));
      // 渐进加载：正文不进索引，避免整段提示词包占满上下文。
      expect(idx, isNot(contains('按严重度排序')));
    });

    test('loadSkillBody 精确 / 模糊命中，未命中返回 null', () {
      final d = Directory('${dir.path}/skills/beta')
        ..createSync(recursive: true);
      File('${d.path}/SKILL.md').writeAsStringSync(
          '---\nname: 翻译助手\ndescription: 中英互译\n---\n保留术语。\n');
      final loaded = SkillRepo.loadUserSkills(
          workspaceDir: dir.path, storeSkills: <dynamic>[]);
      expect(SkillRepo.loadSkillBody(loaded, '翻译助手'), contains('保留术语'));
      expect(SkillRepo.loadSkillBody(loaded, '翻译'), contains('保留术语'));
      expect(SkillRepo.loadSkillBody(loaded, '不存在的技能'), isNull);
    });

    test('历史 store.skills 条目仍被兼容（升级零回归）', () {
      final loaded = SkillRepo.loadUserSkills(
        workspaceDir: dir.path,
        storeSkills: <dynamic>[
          {
            'name': '旧技能',
            'desc': '历史条目',
            'prompt': '旧的全文提示词',
            'enabled': true,
          },
          {
            'name': '关闭的技能',
            'prompt': '不应出现',
            'enabled': false,
          },
        ],
      );
      expect(loaded.any((s) => s.name == '旧技能'), isTrue);
      expect(loaded.any((s) => s.name == '关闭的技能'), isFalse);
      expect(SkillRepo.loadSkillBody(loaded, '旧技能'),
          contains('旧的全文提示词'));
    });

    test('parseSkillMd 无 frontmatter 时用首个 # 标题作 name', () {
      final doc = parseSkillMd('# 我的技能\n\n正文内容', sourcePath: 'x.md');
      expect(doc.name, '我的技能');
      expect(doc.body, contains('正文内容'));
    });

    test('技能目录不存在时不抛异常，返回空 / 仅历史条目', () {
      final loaded = SkillRepo.loadUserSkills(
          workspaceDir: dir.path, storeSkills: <dynamic>[]);
      expect(loaded, isEmpty);
      expect(SkillRepo.progressiveIndex(loaded), isEmpty);
    });
  });
}

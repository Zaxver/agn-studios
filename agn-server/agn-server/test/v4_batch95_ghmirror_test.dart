// v4 审计批（第 95 批）：GitHub 拉取镜像直连修复（十四章 R2 + 九章设计口径）。
//
// 断点：skill_importer.dart _defaultHttpGet 直连 codeload.github.com——被墙
// 环境下 App + WebUI 双端技能导入必挂。本批实现：mirrorWrap 纯函数（导出供
// WebUI/前端复用）+ defaultGithubHttpGet（直连失败自动镜像重试一次，两次都
// 失败如实报错含两次原因）+ store.config['github_mirror'] 配置通道。
//
// 测试分层：
//  - M1-M9：mirrorWrap 纯函数（镜像拼接/空镜像直连/非 GitHub 域/四域分别
//    重写/斜杠边界/解析失败）——全离线。
//  - R1-R5：defaultGithubHttpGet 直连失败自动重试编排——fetch 注入替身
//    （模拟连接失败/成功/两次失败），全离线、零真实网络。
//  - G1-G2：importSkillFromGithub 默认路径接线（mirror 参数传递）——
//    httpGet 注入替身（batch17 模式）。
import 'dart:typed_data';
import 'package:agn_server/skill_importer.dart';
import 'package:test/test.dart';

void main() {
  // ───────────── mirrorWrap 纯函数 ─────────────
  group('95. mirrorWrap 纯函数', () {
    test('M1 镜像拼接：gh-proxy 前缀 + codeload URL', () {
      expect(
          mirrorWrap('https://codeload.github.com/octo/skills/tar.gz/refs/heads/main',
              'https://gh-proxy.com/'),
          'https://gh-proxy.com/https://codeload.github.com/octo/skills/tar.gz/refs/heads/main');
    });
    test('M2 空镜像 → 原样返回（直连）', () {
      expect(mirrorWrap('https://codeload.github.com/octo/skills/tar.gz/refs/heads/main', ''),
          'https://codeload.github.com/octo/skills/tar.gz/refs/heads/main');
      expect(mirrorWrap('https://github.com/octo/skills', '   '),
          'https://github.com/octo/skills');
    });
    test('M3 非 GitHub 域 → 不重写', () {
      expect(mirrorWrap('https://example.com/foo.md', 'https://gh-proxy.com/'),
          'https://example.com/foo.md');
      expect(mirrorWrap('https://gitlab.com/octo/skills', 'https://gh-proxy.com/'),
          'https://gitlab.com/octo/skills');
    });
    test('M4 四域分别重写：github.com / codeload / raw / api', () {
      const m = 'https://gh-proxy.com/';
      expect(mirrorWrap('https://github.com/octo/skills', m),
          'https://gh-proxy.com/https://github.com/octo/skills');
      expect(mirrorWrap('https://raw.githubusercontent.com/octo/skills/main/SKILL.md', m),
          'https://gh-proxy.com/https://raw.githubusercontent.com/octo/skills/main/SKILL.md');
      expect(mirrorWrap('https://api.github.com/repos/octo/skills', m),
          'https://gh-proxy.com/https://api.github.com/repos/octo/skills');
    });
    test('M5 斜杠边界：mirror 尾多斜杠折叠为单斜杠（不产生 //）', () {
      expect(mirrorWrap('https://github.com/octo/skills', 'https://gh-proxy.com//'),
          'https://gh-proxy.com/https://github.com/octo/skills');
      expect(mirrorWrap('https://github.com/octo/skills', 'https://gh-proxy.com'),
          'https://gh-proxy.com/https://github.com/octo/skills');
    });
    test('M6 默认镜像常量 = gh-proxy', () {
      expect(kDefaultGithubMirror, 'https://gh-proxy.com/');
    });
    test('M7 域白名单恰好四域', () {
      expect(kMirrorGithubHosts,
          containsAll(['github.com', 'codeload.github.com', 'raw.githubusercontent.com', 'api.github.com']));
      expect(kMirrorGithubHosts.length, 4);
    });
    test('M8 URL 解析失败 → 原样返回（不抛异常）', () {
      expect(mirrorWrap('::::not a url::::', 'https://gh-proxy.com/'),
          '::::not a url::::');
    });
    test('M9 www.github.com 不是白名单域 → 原样返回', () {
      // 白名单严格匹配四域；www.github.com 不在列（与 _parseGithubUrl 的宽松
      // 匹配不同——镜像重写只对白名单域，宁少勿多）。
      expect(mirrorWrap('https://www.github.com/octo/skills', 'https://gh-proxy.com/'),
          'https://www.github.com/octo/skills');
    });
  });

  // ───────────── defaultGithubHttpGet 直连失败自动重试 ─────────────
  group('95. defaultGithubHttpGet 直连失败自动重试', () {
    final tarball =
        Uri.parse('https://codeload.github.com/octo/skills/tar.gz/refs/heads/main');
    test('R1 直连成功 → 直接返回（不走镜像）', () async {
      final seen = <Uri>[];
      final bytes = await defaultGithubHttpGet(tarball,
          fetch: (u) async {
            seen.add(u);
            return (Uint8List.fromList([1, 2, 3]), null);
          });
      expect(bytes, [1, 2, 3]);
      expect(seen, [tarball]); // 仅一次请求
    });
    test('R2 直连连接失败 → 自动镜像重写重试一次成功', () async {
      final seen = <Uri>[];
      final bytes = await defaultGithubHttpGet(tarball,
          mirror: 'https://gh-proxy.com/',
          fetch: (u) async {
            seen.add(u);
            // 直连（第一跳）连接失败；镜像（第二跳）成功
            if (u == tarball) return (null, '连接失败：SocketException: 超时');
            return (Uint8List.fromList([9, 9]), null);
          });
      expect(bytes, [9, 9]);
      expect(seen.length, 2, reason: '直连一次 + 镜像重试一次');
      expect(seen[0], tarball);
      expect(seen[1].toString(),
          'https://gh-proxy.com/https://codeload.github.com/octo/skills/tar.gz/refs/heads/main');
    });
    test('R3 两次都失败 → 如实抛错（错误信息含两次原因）', () async {
      final logs = <String>[];
      await expectLater(
          defaultGithubHttpGet(tarball,
              mirror: 'https://gh-proxy.com/',
              log: (lv, msg) => logs.add('$lv: $msg'),
              fetch: (u) async {
                if (u == tarball) return (null, '直连超时');
                return (null, '镜像 502');
              }),
          throwsA(predicate((e) =>
              e.toString().contains('直连超时') && e.toString().contains('镜像 502'),
              '两次原因都在错误信息里')));
      // 中途 info 日志如实记录镜像切换
      expect(logs.any((l) => l.startsWith('info:') && l.contains('gh-proxy')), isTrue);
    });
    test('R4 空串 mirror = 强制直连（直连失败不重试）', () async {
      final seen = <Uri>[];
      await expectLater(
          defaultGithubHttpGet(tarball,
              mirror: '',
              fetch: (u) async {
                seen.add(u);
                return (null, '连接失败：超时');
              }),
          throwsA(predicate((e) => e.toString().contains('连接失败：超时'),
              '含直连原因')));
      expect(seen, [tarball], reason: '只尝试一次，无镜像重试');
    });
    test('R5 默认 mirror（null）→ gh-proxy 重试', () async {
      final seen = <Uri>[];
      await defaultGithubHttpGet(tarball,
          fetch: (u) async {
            seen.add(u);
            return u == tarball
                ? (null, '连接失败：被墙')
                : (Uint8List.fromList([7]), null);
          });
      expect(seen.length, 2);
      expect(seen[1].toString().startsWith('https://gh-proxy.com/'), isTrue);
    });
    test('R6 直连 HTTP 非 200（如 404）→ 也走镜像重试（仓库不存在时镜像同样 404，两次都失败如实报）',
        () async {
      var calls = 0;
      await expectLater(
          defaultGithubHttpGet(tarball,
              fetch: (u) async {
                calls++;
                return (null, null); // 非 200：err 为 null
              }),
          throwsA(isA<Object>()));
      expect(calls, 2, reason: '非 200 同样触发镜像重试（镜像可能可达）');
    });
  });

  // ───────────── importSkillFromGithub 默认路径接线 ─────────────
  group('95. importSkillFromGithub mirror 接线', () {
    test('G1 httpGet 替身注入 → 零回归（不触发默认镜像通道）', () async {
      // batch17 G4 同款：替身返回 null → network_error
      final r = await importSkillFromGithub('https://github.com/octo/skills',
          httpGet: (uri) async => null);
      expect(r.imported, 0);
      expect(r.source, 'network_error');
    });
    test('G2 默认通道抛错 → importSkillFromGithub 捕获为 network_error 如实返回', () async {
      // 真实网络直连难 mock（如实说明）：直连跳 codeload.github.com 的行为
      // 因环境而异（被墙 → 连接失败；可达 → 404 仓库不存在），两种路径均
      // 返回 (null, err/null) → 触发镜像重试；镜像指向本地黑洞端口
      // 127.0.0.1:1（立即拒绝）必抛错 → importSkillFromGithub 捕获 →
      // network_error。仓库名刻意取必然不存在的名字（防直连 404 之外的
      // 任何成功路径）。
      final r = await importSkillFromGithub(
          'https://github.com/octo/agn-batch95-not-exist',
          mirror: 'http://127.0.0.1:1/');
      expect(r.imported, 0);
      expect(r.source, 'network_error');
    });
  });
}

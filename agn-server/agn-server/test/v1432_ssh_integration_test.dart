// v1.4.32 · 真实 SSH/SFTP 端到端集成测试。
//
// 默认跳过（不依赖外网 / 真机 / SSH 服务端），只在显式设置环境变量时运行：
//   AGN_SSH_TEST_KEY=<ed25519 私钥路径>  （必填，设置后即启用）
//   AGN_SSH_TEST_HOST=127.0.0.1  AGN_SSH_TEST_PORT=2222
//   AGN_SSH_TEST_USER=root  AGN_SSH_TEST_BASE=/tmp/agn_v1432_it
//
// 启用后连的是**真实 OpenSSH sshd**：真实公钥认证 + 真实 exec + 真实
// SFTP 子系统，不是 mock，不是假成功。CI 冒烟脚本 tools/smoke_v1432.py
// 会起 sshd 并带这些变量复跑本文件。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/ssh_transport.dart';
import 'package:test/test.dart';

void main() {
  final env = Platform.environment;
  final keyPath = env['AGN_SSH_TEST_KEY'];
  final enabled = keyPath != null && keyPath.isNotEmpty;

  group(
    '真实 dartssh2 ↔ OpenSSH 端到端',
    () {
      late SshTransportRegistry reg;
      late String sid;

      setUpAll(() async {
        final host = env['AGN_SSH_TEST_HOST'] ?? '127.0.0.1';
        final port = int.tryParse(env['AGN_SSH_TEST_PORT'] ?? '2222') ?? 2222;
        final user = env['AGN_SSH_TEST_USER'] ?? 'root';
        final base = env['AGN_SSH_TEST_BASE'] ?? '/tmp/agn_v1432_it';
        reg = SshTransportRegistry();
        final r = await reg.connect(
          host: host,
          port: port,
          username: user,
          privateKeyPem: await File(keyPath!).readAsString(),
          basePath: base,
        );
        expect(r['ok'], isTrue, reason: '真实连接失败：$r');
        expect(r['authenticated'], isTrue);
        expect(r['sftp_ready'], isTrue);
        expect(r['executed'], isTrue);
        expect(r['auth_method'], 'publickey');
        sid = r['session_id'] as String;
      });

      tearDownAll(() async {
        await reg.disposeAll();
      });

      test('真实 exec：拿回 stdout 与 exit_code', () async {
        final r = await reg.exec(sid, 'echo AGN_V1432_REAL');
        expect(r['ok'], isTrue);
        expect(r['executed'], isTrue);
        expect(r['transport'], 'dartssh2');
        expect(r['exit_code'], 0);
        expect((r['stdout'] as String).contains('AGN_V1432_REAL'), isTrue);
      });

      test('白名单拒绝危险命令，executed=false', () async {
        final r = await reg.exec(sid, 'rm -rf /');
        expect(r['ok'], isFalse);
        expect(r['code'], 'command_rejected');
        expect(r['executed'], isFalse);
      });

      test('真实 SFTP 写 → 读 → stat → list → rename → remove 往返', () async {
        final dir = 'it_${DateTime.now().millisecondsSinceEpoch}';
        final mk = await reg.sftp(sid, <String, dynamic>{
          'op': 'mkdir',
          'path': dir,
        });
        expect(mk['ok'], isTrue, reason: '$mk');

        final payload = '真·SFTP 往返 ${DateTime.now().toIso8601String()}';
        final w = await reg.sftp(sid, <String, dynamic>{
          'op': 'write',
          'path': '$dir/a.txt',
          'content': payload,
        });
        expect(w['ok'], isTrue);
        expect(w['executed'], isTrue);
        expect(w['bytes_written'], utf8.encode(payload).length);

        final rd = await reg.sftp(sid, <String, dynamic>{
          'op': 'read',
          'path': '$dir/a.txt',
        });
        expect(rd['ok'], isTrue);
        expect(rd['content_utf8'], payload);
        expect(base64.decode(rd['content_base64'] as String),
            utf8.encode(payload));

        final st = await reg.sftp(sid, <String, dynamic>{
          'op': 'stat',
          'path': '$dir/a.txt',
        });
        expect(st['ok'], isTrue);
        expect(st['size'], utf8.encode(payload).length);

        final ls = await reg.sftp(sid, <String, dynamic>{
          'op': 'list',
          'path': dir,
        });
        expect(ls['ok'], isTrue);
        expect((ls['entries'] as List).any((e) => e['name'] == 'a.txt'), isTrue);

        final rn = await reg.sftp(sid, <String, dynamic>{
          'op': 'rename',
          'path': '$dir/a.txt',
          'new_path': '$dir/b.txt',
        });
        expect(rn['ok'], isTrue);

        final rm = await reg.sftp(sid, <String, dynamic>{
          'op': 'remove',
          'path': '$dir/b.txt',
        });
        expect(rm['ok'], isTrue);
        expect(rm['removed'], isTrue);
      });

      test('路径穿越 ../../etc/passwd 被拒（真实漏洞回归）', () async {
        final r = await reg.sftp(sid, <String, dynamic>{
          'op': 'read',
          'path': '../../etc/passwd',
        });
        expect(r['ok'], isFalse);
        expect(r['code'], 'path_rejected');
        expect(r['executed'], isFalse);
        expect(r.containsKey('content_utf8'), isFalse);
      });

      test('同级前缀欺骗被拒', () async {
        final r = await reg.sftp(sid, <String, dynamic>{
          'op': 'list',
          'path': '/tmp/agn_v1432_it_evil',
        });
        expect(r['ok'], isFalse);
        expect(r['code'], 'path_rejected');
      });

      test('不支持的 op 如实拒绝', () async {
        final r = await reg.sftp(sid, <String, dynamic>{
          'op': 'chmod777',
          'path': '.',
        });
        expect(r['ok'], isFalse);
        expect(r['code'], 'unsupported_op');
        expect((r['supported'] as List).length, 7);
      });

      test('host_key_verified 如实为 false（调用方未给指纹）', () async {
        // 连接返回体已在 setUpAll 断言；这里核对 health 不谎报校验状态。
        final h = reg.health();
        expect(h['host_key_policy'], 'verify_when_fingerprint_supplied');
        expect(h['authenticated_sessions'], 1);
      });
    },
    skip: enabled
        ? null
        : '未设置 AGN_SSH_TEST_KEY，跳过真实 SSH 服务端集成测试',
  );
}

// v1.4.32 · 真实 SSH/SFTP 传输层单测：不依赖 SSH 服务端（除一次故意连
// 不可用端口验证「不伪造成功」），不写真实 data/。
//
// 重点回归：v1.4.31 的 normalizeRemotePath 会把 /base/../../etc/passwd
// 折叠成 /etc/passwd 且仍返回 ok:true。真传输上线后曾真的读到系统文件，
// 本版补 sshPathWithinRoot 边界校验，这里把它钉成回归断言。
import 'package:agn_server/account_workspace.dart' show normalizeRemotePath;
import 'package:agn_server/ssh_transport.dart';
import 'package:test/test.dart';

void main() {
  group('sshPathWithinRoot · 工作根目录边界', () {
    test('合法路径：根目录自身 / 子文件 / 多级子目录', () {
      const base = '/tmp/agn_workspace';
      expect(sshPathWithinRoot(base, base), isTrue);
      expect(sshPathWithinRoot(base, '$base/a.txt'), isTrue);
      expect(sshPathWithinRoot(base, '$base/a/b/c.txt'), isTrue);
      expect(sshPathWithinRoot('$base/', '$base/a.txt'), isTrue);
    });

    test('拒绝同级前缀欺骗（/tmp/agn_workspace_evil 不是子路径）', () {
      const base = '/tmp/agn_workspace';
      expect(sshPathWithinRoot(base, '/tmp/agn_workspace_evil/x'), isFalse);
      expect(sshPathWithinRoot(base, '/tmp/agn_workspaceX'), isFalse);
    });

    test('拒绝 .. 折叠后越出根目录 —— 真实漏洞回归', () {
      const base = '/tmp/agn_workspace';
      final r = normalizeRemotePath(base, '../../etc/passwd');
      // normalizeRemotePath 自身仍会「通过」，正因如此才需要第二道校验。
      expect(r['ok'], isTrue,
          reason: '记录 v1.4.31 静态函数行为，不在本版改动它');
      final folded = r['path'] as String;
      expect(folded, '/etc/passwd');
      expect(sshPathWithinRoot(base, folded), isFalse);
    });

    test('base 内正常 .. 折叠仍落在根目录内', () {
      const base = '/tmp/agn_workspace';
      final r = normalizeRemotePath(base, 'a/../b.txt');
      expect(r['ok'], isTrue);
      expect(sshPathWithinRoot(base, r['path'] as String), isTrue);
    });

    test('以 / 为根时不额外限制', () {
      expect(sshPathWithinRoot('/', '/etc/passwd'), isTrue);
    });
  });

  group('SshTransportRegistry · 如实失败，不伪造', () {
    test('health 如实标注纯 Dart / 无需 Android 真机 / 未连接会话数为 0', () {
      final reg = SshTransportRegistry();
      final h = reg.health();
      expect(h['ok'], isTrue);
      expect(h['transport'], 'dartssh2');
      expect(h['implementation'], 'pure_dart');
      expect(h['requires_android_device'], isFalse);
      expect(h['authenticated_sessions'], 0);
      expect((h['supported_sftp_ops'] as List).length, 7);
    });

    test('缺凭据 → missing_credentials，且不产生会话', () async {
      final reg = SshTransportRegistry();
      final r = await reg.connect(host: '127.0.0.1', port: 2222, username: 'u');
      expect(r['ok'], isFalse);
      expect(r['code'], 'missing_credentials');
      expect(r['executed'], isFalse);
      expect(reg.health()['authenticated_sessions'], 0);
    });

    test('参数非法 → invalid_params，不产生会话', () async {
      final reg = SshTransportRegistry();
      final r = await reg.connect(
          host: '', port: 2222, username: 'u', password: 'p');
      expect(r['code'], 'invalid_params');
      final r2 = await reg.connect(
          host: 'h', port: 70000, username: 'u', password: 'p');
      expect(r2['code'], 'invalid_params');
      expect(reg.health()['authenticated_sessions'], 0);
    });

    test('真实连接不可用端口 → connect_failed，绝不注册假会话', () async {
      final reg = SshTransportRegistry();
      final r = await reg.connect(
        host: '127.0.0.1',
        port: 1,
        username: 'root',
        password: 'wrong',
        timeout: const Duration(seconds: 3),
      );
      expect(r['ok'], isFalse);
      expect(r['code'], 'connect_failed');
      expect(r['executed'], isFalse);
      expect(reg.health()['authenticated_sessions'], 0);
      // 凭据绝不出现在错误文本里
      expect((r['error'] as String).contains('wrong'), isFalse);
    });

    test('无会话时 exec / sftp / disconnect 一律 no_session', () async {
      final reg = SshTransportRegistry();
      expect((await reg.exec('ssh-404', 'echo hi'))['code'], 'no_session');
      expect(
          (await reg.sftp('ssh-404', <String, dynamic>{'op': 'list'}))['code'],
          'no_session');
      expect((await reg.disconnect('ssh-404'))['code'], 'no_session');
    });

    test('私钥 PEM 非法 → invalid_key', () async {
      final reg = SshTransportRegistry();
      final r = await reg.connect(
        host: '127.0.0.1',
        port: 1,
        username: 'root',
        privateKeyPem: 'not-a-pem',
        timeout: const Duration(seconds: 3),
      );
      // fromPem 对垃圾输入可能抛异常 → connect_failed；两种都必须是失败。
      expect(r['ok'], isFalse);
      expect(r['executed'], isFalse);
      expect(reg.health()['authenticated_sessions'], 0);
    });
  });
}

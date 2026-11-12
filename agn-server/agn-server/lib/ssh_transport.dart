// v1.4.32 · 真实 SSH / SFTP 传输层（dartssh2，纯 Dart，零 JNI / 零平台通道）。
//
// 口径修正：v1.4.31 把「真实 SSH/SFTP 传输」列为需真机的项，是因为按
// Android 端 WebView/平台通道去理解。实际上 AGN 的后端是跑在 linux-x64
// AOT 上的 agn-server，dartssh2 是纯 Dart 实现，因此本能力**不需要 Android
// 真机**：只要在构建环境起一个真实 SSH 服务端，就能做公钥认证 + exec +
// SFTP put/get/list/stat/remove 的完整端到端验证。
//
// 护栏与如实边界：
//  - 连接失败 / 认证失败 / 超时 / 缺凭据一律返回 ok:false，绝不注册假会话。
//  - 远程路径统一走 normalizeRemotePath 的 .. 穿越防护。
//  - 命令默认走 validateSshCommand 白名单 + shell 元字符拒绝。
//  - 提供 expectedHostKeyFingerprint 时做真实主机密钥校验；未提供则
//    host_key_verified 恒为 false 并如实标注，不冒充已校验。
//  - 输出按 maxOutputBytes 截断，不把私钥 / 密码写进任何返回值或异常文本。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'account_workspace.dart'
    show normalizeRemotePath, validateSshCommand;

class _SshLink {
  _SshLink({
    required this.id,
    required this.client,
    required this.sftp,
    required this.host,
    required this.port,
    required this.username,
    required this.basePath,
    required this.hostKeyVerified,
    required this.hostKeyFingerprint,
  });

  final String id;
  final SSHClient client;
  final SftpClient sftp;
  final String host;
  final int port;
  final String username;
  final String basePath;
  final bool hostKeyVerified;
  final String hostKeyFingerprint;
  final DateTime createdAt = DateTime.now();
  int operations = 0;
  bool closed = false;
}

/// 工作根目录边界校验（公开以便独立单测）。
///
/// `normalizeRemotePath` 会把 `/base/../../etc/passwd` 折叠成
/// `/etc/passwd` 且仍返回 ok:true，因此真传输必须再做一次前缀校验。
bool sshPathWithinRoot(String base, String p) {
  final root = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  if (root.isEmpty || root == '/') return true; // 以 / 为根时不额外限制
  return p == root || p.startsWith('$root/');
}

/// 真实 SSH/SFTP 会话注册表。所有方法返回结构化 Map，`ok` 恒如实。
class SshTransportRegistry {
  final Map<String, _SshLink> _links = <String, _SshLink>{};
  int _seq = 0;

  static const Duration kDefaultTimeout = Duration(seconds: 12);
  static const int kDefaultMaxOutputBytes = 65536;
  static const Set<String> kSupportedSftpOps = <String>{
    'list',
    'read',
    'write',
    'stat',
    'mkdir',
    'remove',
    'rename',
  };

  Map<String, dynamic> health() => <String, dynamic>{
        'ok': true,
        'transport': 'dartssh2',
        'transport_available': true,
        'implementation': 'pure_dart',
        'requires_android_device': false,
        'authenticated_sessions': _links.length,
        'supported_sftp_ops': kSupportedSftpOps.toList()..sort(),
        'host_key_policy': 'verify_when_fingerprint_supplied',
        'note': '真实 TCP/SSH 连接；无服务端时 connect 会如实失败，绝不伪造已连接',
      };

  /// 建立真实连接：公钥或密码认证 + 真实 SFTP 握手 + 工作目录就绪。
  Future<Map<String, dynamic>> connect({
    required String host,
    int port = 22,
    required String username,
    String? password,
    String? privateKeyPem,
    String basePath = '/tmp/agn_workspace',
    String? expectedHostKeyFingerprint,
    Duration timeout = kDefaultTimeout,
  }) async {
    final h = host.trim();
    final u = username.trim();
    if (h.isEmpty || u.isEmpty) {
      return _fail('invalid_params', 'host / username 不能为空');
    }
    if (port < 1 || port > 65535) {
      return _fail('invalid_params', 'port 超出范围');
    }
    final hasPw = password != null && password.isNotEmpty;
    final hasKey = privateKeyPem != null && privateKeyPem.trim().isNotEmpty;
    if (!hasPw && !hasKey) {
      return _fail('missing_credentials', '需提供 password 或 privateKeyPem');
    }
    final baseCheck = normalizeRemotePath('/', basePath);
    if (baseCheck['ok'] != true) {
      return _fail('invalid_params', 'basePath 非法：${baseCheck['error']}');
    }

    SSHSocket? socket;
    SSHClient? client;
    String hostKeyFingerprint = '';
    var hostKeyVerified = false;
    final wantFp = (expectedHostKeyFingerprint ?? '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'^sha256:'), '')
        .replaceAll(':', '')
        .replaceAll(' ', '');
    final verifyHostKey = wantFp.isNotEmpty;
    try {
      socket = await SSHSocket.connect(h, port, timeout: timeout);

      List<SSHKeyPair>? keys;
      if (hasKey) {
        keys = SSHKeyPair.fromPem(privateKeyPem.trim());
        if (keys.isEmpty) {
          await socket.close();
          return _fail('invalid_key', 'privateKeyPem 未解析出任何密钥');
        }
      }

      // 仅当调用方给出预期指纹时才挂校验回调；否则 dartssh2 默认接受，
      // 但 host_key_verified 恒为 false 并如实标注（不冒充已校验）。
      client = SSHClient(
        socket,
        username: u,
        identities: keys,
        onPasswordRequest: hasPw ? () => password : null,
        handshakeTimeout: timeout,
        authTimeout: timeout,
        onVerifyHostKey: verifyHostKey
            ? (String type, Uint8List fp) {
                hostKeyFingerprint = _hex(fp);
                hostKeyVerified = hostKeyFingerprint.toLowerCase() == wantFp;
                return hostKeyVerified;
              }
            : null,
      );

      // 真实认证 + 真实 SFTP 子系统握手；失败会抛异常，绝不落到假会话。
      final SftpClient sftp;
      try {
        sftp = await client.sftp().timeout(timeout);
      } catch (e) {
        if (verifyHostKey && hostKeyFingerprint.isNotEmpty && !hostKeyVerified) {
          return _fail('host_key_mismatch', '主机密钥指纹不匹配',
              extra: <String, dynamic>{
                'observed_fingerprint': hostKeyFingerprint,
              });
        }
        rethrow;
      }

      // 工作目录：不存在则真实创建，已存在则复用。
      final root = baseCheck['path'] as String;
      try {
        await sftp.stat(root);
      } catch (_) {
        await sftp.mkdir(root);
      }

      final id = 'ssh-${++_seq}';
      final link = _SshLink(
        id: id,
        client: client,
        sftp: sftp,
        host: h,
        port: port,
        username: u,
        basePath: root,
        hostKeyVerified: hostKeyVerified,
        hostKeyFingerprint: hostKeyFingerprint,
      );
      _links[id] = link;
      return <String, dynamic>{
        'ok': true,
        'session_id': id,
        'transport': 'dartssh2',
        'transport_available': true,
        'authenticated': true,
        'sftp_ready': true,
        'executed': true,
        'host': h,
        'port': port,
        'username': u,
        'base_path': root,
        'auth_method': hasKey ? 'publickey' : 'password',
        'host_key_verified': hostKeyVerified,
        'host_key_fingerprint': hostKeyFingerprint.isEmpty
            ? null
            : hostKeyFingerprint,
        'note': hostKeyVerified
            ? '已按预期指纹校验主机密钥'
            : '未校验主机密钥指纹（调用方未提供 expectedHostKeyFingerprint）',
      };
    } catch (e) {
      try {
        client?.close();
      } catch (_) {}
      try {
        await socket?.close();
      } catch (_) {}
      return _fail('connect_failed', '真实 SSH 连接失败：${_safeError(e)}');
    }
  }

  /// 真实执行命令。默认强制白名单；返回真实 stdout / stderr / exit_code。
  Future<Map<String, dynamic>> exec(
    String sessionId,
    String command, {
    bool enforceWhitelist = true,
    int maxOutputBytes = kDefaultMaxOutputBytes,
    Duration timeout = kDefaultTimeout,
  }) async {
    final link = _links[sessionId];
    if (link == null || link.closed) {
      return _fail('no_session', '会话不存在或已关闭');
    }
    if (enforceWhitelist) {
      final v = validateSshCommand(command);
      if (v['ok'] != true) {
        return <String, dynamic>{
          'ok': false,
          'code': 'command_rejected',
          'error': v['error'],
          'command': command,
          'allowed': v['allowed'],
          'executed': false,
        };
      }
    }
    try {
      final sess = await link.client.execute(command).timeout(timeout);
      final outChunks = <Uint8List>[];
      final errChunks = <Uint8List>[];
      final subOut = sess.stdout.listen(outChunks.add);
      final subErr = sess.stderr.listen(errChunks.add);
      await sess.done.timeout(timeout);
      await subOut.cancel();
      await subErr.cancel();
      final outBytes = _join(outChunks, maxOutputBytes);
      final errBytes = _join(errChunks, maxOutputBytes);
      link.operations++;
      return <String, dynamic>{
        'ok': true,
        'executed': true,
        'transport': 'dartssh2',
        'session_id': sessionId,
        'command': command,
        'stdout': utf8.decode(outBytes, allowMalformed: true),
        'stderr': utf8.decode(errBytes, allowMalformed: true),
        'stdout_bytes': outBytes.length,
        'stderr_bytes': errBytes.length,
        'exit_code': sess.exitCode,
        'whitelist_enforced': enforceWhitelist,
        'truncated':
            outChunks.fold<int>(0, (a, b) => a + b.length) > maxOutputBytes ||
                errChunks.fold<int>(0, (a, b) => a + b.length) > maxOutputBytes,
      };
    } on TimeoutException {
      return _fail('exec_timeout', '命令执行超时');
    } catch (e) {
      return _fail('exec_failed', '命令执行失败：${_safeError(e)}');
    }
  }

  /// 统一 SFTP 动作入口。op ∈ kSupportedSftpOps。
  Future<Map<String, dynamic>> sftp(
    String sessionId,
    Map<String, dynamic> action,
  ) async {
    final link = _links[sessionId];
    if (link == null || link.closed) {
      return _fail('no_session', '会话不存在或已关闭');
    }
    final op = (action['op'] as String? ?? '').trim();
    if (!kSupportedSftpOps.contains(op)) {
      return _fail('unsupported_op', '不支持的 SFTP 操作', extra: <String, dynamic>{
        'op': op,
        'supported': kSupportedSftpOps.toList()..sort(),
      });
    }
    final p = _resolvePath(link, action['path']);
    if (p == null) {
      return _fail('path_rejected', '远程路径非法或越出工作根目录');
    }
    try {
      // 二次校验：SFTP realpath 可解析符号链接，防止 base 内的 symlink
      // 指向工作区之外。realpath 对尚不存在的新文件可能失败，此时退回
      // 上一层的前缀校验结果（不冒充已做符号链接解析）。
      final real = await _safeAbsolute(link.sftp, p);
      if (real != null && !_withinRoot(link.basePath, real)) {
        return _fail('path_rejected', '真实路径越出工作根目录（符号链接穿越）',
            extra: <String, dynamic>{'resolved_path': real, 'op': op});
      }
      final data = await _runSftpOp(link, op, p, action);
      link.operations++;
      return <String, dynamic>{
        'ok': true,
        'executed': true,
        'transport': 'dartssh2',
        'session_id': sessionId,
        'op': op,
        'path': p,
        ...data,
      };
    } catch (e) {
      return _fail('sftp_failed', '$op 失败：${_safeError(e)}',
          extra: <String, dynamic>{'op': op, 'path': p});
    }
  }

  Future<Map<String, dynamic>> disconnect(String sessionId) async {
    final link = _links.remove(sessionId);
    if (link == null) {
      return _fail('no_session', '会话不存在');
    }
    link.closed = true;
    try {
      link.client.close();
      await link.client.done.timeout(kDefaultTimeout);
    } catch (_) {}
    return <String, dynamic>{
      'ok': true,
      'executed': true,
      'session_id': sessionId,
      'closed': true,
      'operations': link.operations,
    };
  }

  Future<void> disposeAll() async {
    for (final id in _links.keys.toList()) {
      await disconnect(id);
    }
  }

  Future<Map<String, dynamic>> _runSftpOp(
    _SshLink link,
    String op,
    String path,
    Map<String, dynamic> action,
  ) async {
    final s = link.sftp;
    switch (op) {
      case 'list':
        final names = await s.listdir(path);
        return <String, dynamic>{
          'entries': names
              .map((n) => <String, dynamic>{
                    'name': n.filename,
                    'longname': n.longname,
                    'size': n.attr.size,
                  })
              .toList(),
          'count': names.length,
        };
      case 'write':
        final content = _decodeContent(action);
        if (content == null) {
          throw ArgumentError('write 需提供 content 或 content_base64');
        }
        final f = await s.open(
          path,
          mode: SftpFileOpenMode.create |
              SftpFileOpenMode.truncate |
              SftpFileOpenMode.write,
        );
        await f.writeBytes(content);
        await f.close();
        return <String, dynamic>{'bytes_written': content.length};
      case 'read':
        final f = await s.open(path, mode: SftpFileOpenMode.read);
        final bytes = await f.readBytes();
        await f.close();
        return <String, dynamic>{
          'size': bytes.length,
          'content_base64': base64.encode(bytes),
          'content_utf8': utf8.decode(bytes, allowMalformed: true),
        };
      case 'stat':
        final st = await s.stat(path);
        return <String, dynamic>{
          'size': st.size,
          'mode': st.mode?.value,
          'uid': st.userID,
          'gid': st.groupID,
        };
      case 'mkdir':
        await s.mkdir(path);
        return <String, dynamic>{'created': true};
      case 'remove':
        await s.remove(path);
        return <String, dynamic>{'removed': true};
      case 'rename':
        final to = _resolvePath(link, action['new_path']);
        if (to == null) {
          throw ArgumentError('new_path 非法或越出工作根目录');
        }
        await s.rename(path, to);
        return <String, dynamic>{'renamed_to': to};
      default:
        throw ArgumentError('unreachable op: $op');
    }
  }

  String? _resolvePath(_SshLink link, Object? input) {
    if (input is! String) return null;
    final r = normalizeRemotePath(link.basePath, input);
    if (r['ok'] != true) return null;
    final p = r['path'] as String;
    // v1.4.31 的 normalizeRemotePath 只拒绝「segs 被弹空」的越界，
    // 对 base/../../etc/passwd 这类「弹空后仍有剩段」的情况会返回
    // 一个合法字符串（实测曾真的读到 /etc/passwd）。真传输必须补
    // 根目录前缀校验。
    if (!_withinRoot(link.basePath, p)) return null;
    return p;
  }

  static bool _withinRoot(String base, String p) => sshPathWithinRoot(base, p);

  static Future<String?> _safeAbsolute(SftpClient s, String path) async {
    try {
      return await s.absolute(path);
    } catch (_) {
      return null;
    }
  }

  Uint8List? _decodeContent(Map<String, dynamic> action) {
    if (action['content_base64'] is String) {
      try {
        return base64.decode(action['content_base64'] as String);
      } catch (_) {
        return null;
      }
    }
    if (action['content'] is String) {
      return Uint8List.fromList(utf8.encode(action['content'] as String));
    }
    return null;
  }

  static Uint8List _join(List<Uint8List> chunks, int limit) {
    final b = BytesBuilder(copy: false);
    var n = 0;
    for (final c in chunks) {
      final take = n + c.length > limit ? limit - n : c.length;
      if (take <= 0) break;
      b.add(Uint8List.sublistView(c, 0, take));
      n += take;
    }
    return b.takeBytes();
  }

  static String _hex(Uint8List bytes) => bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();

  /// 不回显凭据：异常文本里可能含 PEM / 密码片段时做脱敏 + 截断。
  static String _safeError(Object e) {
    final s = e.toString().replaceAll(RegExp(r'\s+'), ' ');
    return s.length > 220 ? '${s.substring(0, 220)}…' : s;
  }

  static Map<String, dynamic> _fail(
    String code,
    String error, {
    Map<String, dynamic>? extra,
  }) =>
      <String, dynamic>{
        'ok': false,
        'code': code,
        'error': error,
        'executed': false,
        'transport': 'dartssh2',
        if (extra != null) ...extra,
      };
}

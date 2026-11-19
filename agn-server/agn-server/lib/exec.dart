/// AGN Server —— 真实执行层
/// 终端：Process.run 真实执行（工作目录沙箱 = data/workspace，带超时）
/// 文件：工作区文件真实读写（防目录穿越）
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'store.dart';

class ExecService {
  ExecService(this.store, this._defaultRoot);

  final Store store;
  final String _defaultRoot;

  // ---- 多会话终端状态（审计 2026-11 §二.10；进程内存态）----
  final Map<String, _TermSession> _sessions = <String, _TermSession>{};
  int _sessionSeq = 0;

  /// v1.4.0：有效工作区根 = 用户绑定的目录（config.workspace.bind_path，
  /// 外部存储）或默认 app 内部 workspace。目录不存在时回退默认。
  String get workspaceRoot {
    final bp =
        ((store.config['workspace'] ?? const {})['bind_path'] ?? '') as String;
    if (bp.isNotEmpty && Directory(bp).existsSync()) return bp;
    return _defaultRoot;
  }

  Router get router {
    final r = Router();

    // 技能门控（调试器权限页真实生效）
    bool skillOn(String name) {
      final sk = store.skills.where((s) => s['name'] == name).firstOrNull;
      return sk == null || sk['enabled'] == true;
    }

    Response? deny(String skill) => skillOn(skill)
        ? null
        : _json({'error': '技能 $skill 已被禁用（权限管理）', 'exit': 126}, 403);

    // ---- 真实终端（前端 terminal_screen / AgnApi.execCommand）----
    r.post('/terminal', (Request req) async {
      final denied = deny('terminal');
      if (denied != null) return denied;
      final body = await _body(req);
      final cmd = ((body['cmd'] ?? '') as String).trim();
      if (cmd.isEmpty) return _json({'output': '', 'exit': 0});
      if (cmd == 'clear' || cmd == 'cls') {
        return _json({'output': '\u0000CLEAR', 'exit': 0});
      }
      // 审计 2026-11 §四.7：终端命令超时改为可配置
      // （config.extras.terminal_timeout，默认 15 秒保持历史行为零回归）——
      // 旧实现硬编码 15 秒，合法长任务（编译/安装）被强制终止（exit 124）。
      final extras = store.config['extras'];
      final cfgTimeout = extras is Map
          ? ((extras['terminal_timeout'] ?? 0) as num?)?.toInt() ?? 0
          : 0;
      final timeoutSec = cfgTimeout > 0 ? cfgTimeout : 15;
      try {
        // Android 无 bash：依次尝试 bash → sh（toybox/mksh）
        final shell = await _pickShell();
        // 工作目录：终端设置里的 cwd（限定在 workspace 沙箱内，非法值回退根目录）
        var cwd = workspaceRoot;
        final rawCwd = ((body['cwd'] ?? '') as String).trim();
        if (rawCwd.isNotEmpty) {
          final resolved = _resolve(rawCwd.replaceFirst(RegExp(r'^~/'), ''));
          if (resolved != null &&
              resolved is Directory &&
              resolved.existsSync() &&
              resolved.path.startsWith(Directory(workspaceRoot).path)) {
            cwd = resolved.path;
          } else {
            store.log('warn', 'terminal', 'cwd「$rawCwd」不在工作区内，已回退根目录');
          }
        }
        final result = await Process.run(
          shell,
          ['-c', cmd],
          workingDirectory: cwd,
          environment: {
            ...Platform.environment,
            'TERM': 'dumb',
            'AGN': '1',
          },
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        ).timeout(Duration(seconds: timeoutSec));
        final out = (result.stdout as String) + (result.stderr as String);
        store.log('info', 'terminal', '执行: $cmd (exit=${result.exitCode})');
        return _json({
          'output': out.trim().isEmpty ? '(无输出)' : out,
          'exit': result.exitCode,
        });
      } on TimeoutException {
        return _json(
            {'output': '(超时：命令执行超过 $timeoutSec 秒已终止)', 'exit': 124});
      } catch (e) {
        return _json({'output': '执行失败: $e', 'exit': 1});
      }
    });

    // ---- 多会话终端（审计 2026-11 §二.10）----
    // 会话 = 进程内存态 {id: {cwd, history, created}}；cd 持久化到会话 cwd。
    // 旧 /terminal 端点零回归（无会话概念，cwd 一次性）。
    r.post('/terminal/sessions', (Request req) async {
      final denied = deny('terminal');
      if (denied != null) return denied;
      final body = await _body(req);
      final name = ((body['name'] ?? '') as String).trim();
      final id = 'ts_${DateTime.now().millisecondsSinceEpoch}_'
          '${_sessionSeq++}';
      final s = _TermSession(
        id: id,
        name: name.isEmpty ? 'session-$_sessionSeq' : name,
        cwd: workspaceRoot,
      );
      _sessions[id] = s;
      store.log('info', 'terminal', '新建会话 $id（${s.name}）');
      return _json({'ok': true, 'session': s.toJson()});
    });

    r.get('/terminal/sessions', (Request req) {
      final denied = deny('terminal');
      if (denied != null) return denied;
      return _json({
        'ok': true,
        'sessions': [
          for (final s in _sessions.values) s.toJson(),
        ],
      });
    });

    r.post('/terminal/sessions/<id>/run', (Request req, String id) async {
      final denied = deny('terminal');
      if (denied != null) return denied;
      final s = _sessions[id];
      if (s == null) {
        return _json({'error': '会话不存在：$id', 'exit': 127}, 404);
      }
      final body = await _body(req);
      final cmd = ((body['cmd'] ?? '') as String).trim();
      if (cmd.isEmpty) {
        return _json({'output': '', 'exit': 0, 'session': s.toJson()});
      }
      final extras = store.config['extras'];
      final cfgTimeout = extras is Map
          ? ((extras['terminal_timeout'] ?? 0) as num?)?.toInt() ?? 0
          : 0;
      final timeoutSec = cfgTimeout > 0 ? cfgTimeout : 15;
      try {
        final shell = await _pickShell();
        final result = await Process.run(
          shell,
          ['-c', cmd],
          workingDirectory: s.cwd,
          environment: {
            ...Platform.environment,
            'TERM': 'dumb',
            'AGN': '1',
          },
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        ).timeout(Duration(seconds: timeoutSec));
        final out = (result.stdout as String) + (result.stderr as String);
        // cd 跟随：解析命令中的 cd 目标更新会话 cwd（限定 workspace 沙箱内）。
        // 支持 'cd x'、'cd x && pwd'、'cd x; ls' 等（取最后一个 cd）。
        final cdRe = RegExp(r'(?:^|&&|;)\s*cd\s+([^\s;&|]+)');
        String? cdTarget;
        for (final cm in cdRe.allMatches(cmd)) {
          cdTarget = cm.group(1);
        }
        if (result.exitCode == 0 && cdTarget != null) {
          final target = cdTarget.replaceFirst(RegExp(r'^~'), workspaceRoot);
          final String rel;
          if (target.startsWith('/')) {
            rel = target.substring(1);
          } else {
            // 相对 cwd：先并到当前 cwd 下再走 _resolve 防穿越
            rel = _relFromPaths(s.cwd, target);
          }
          final root = Directory(workspaceRoot).path;
          final joined = rel.startsWith('/')
              ? '$root/$rel'
              : '$root/$rel';
          final norm = Directory(joined).absolute.path;
          if (norm.startsWith(root)) {
            final resolved = _resolve(rel);
            if (resolved != null &&
                resolved is Directory &&
                resolved.existsSync()) {
              s.cwd = resolved.path;
            }
          }
        }
        s.history.add(<String, dynamic>{
          'cmd': cmd,
          'exit': result.exitCode,
          'at': DateTime.now().millisecondsSinceEpoch,
        });
        if (s.history.length > 200) s.history.removeAt(0);
        store.log('info', 'terminal',
            '会话 $id 执行: $cmd (exit=${result.exitCode}) cwd=${s.cwd}');
        return _json({
          'output': out.trim().isEmpty ? '(无输出)' : out,
          'exit': result.exitCode,
          'session': s.toJson(),
        });
      } on TimeoutException {
        return _json({
          'output': '(超时：命令执行超过 $timeoutSec 秒已终止)',
          'exit': 124,
        });
      } catch (e) {
        return _json({'output': '执行失败: $e', 'exit': 1});
      }
    });

    r.delete('/terminal/sessions/<id>', (Request req, String id) {
      final denied = deny('terminal');
      if (denied != null) return denied;
      final removed = _sessions.remove(id) != null;
      return _json({'ok': removed, 'removed': id});
    });

    // ---- 工作区文件列表（前端 workspace_screen）----
    r.get('/files', (Request req) async {
      final rel = req.url.queryParameters['path'] ?? '.';
      final dir = _resolve(rel);
      if (dir == null) return _json({'error': '非法路径'}, 400);
      if (!dir.existsSync()) {
        Directory(workspaceRoot).createSync(recursive: true);
        return _json({'entries': []});
      }
      final entries = <Map<String, dynamic>>[];
      for (final e in Directory(dir.path).listSync()) {
        final name = e.path.split(Platform.pathSeparator).last;
        if (name.startsWith('.')) continue;
        final st = e.statSync();
        String mod(String iso) => iso.length >= 16 ? iso.substring(0, 16).replaceFirst('T', ' ') : iso;
        entries.add({
          'name': name,
          'isDir': e is Directory,
          'size': e is Directory ? 0 : st.size,
          'modified': mod(st.modified.toIso8601String()),
        });
      }
      entries.sort((a, b) {
        if (a['isDir'] != b['isDir']) return (a['isDir'] as bool) ? -1 : 1;
        return (a['name'] as String).compareTo(b['name'] as String);
      });
      return _json({'entries': entries, 'path': rel});
    });

    // ---- 附件上传（聊天附件真实上传；保存到 uploads/）----
    r.post('/files/upload', (Request req) async {
      final name = req.url.queryParameters['name'] ?? '';
      if (name.isEmpty || name.contains('..')) {
        return _json({'error': '非法文件名'}, 400);
      }
      final bytes = await req
          .read()
          .fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      if (bytes.isEmpty) return _json({'error': '空文件'}, 400);
      final dir = Directory('$workspaceRoot/uploads');
      await dir.create(recursive: true);
      final f = File('$workspaceRoot/uploads/$name');
      await f.writeAsBytes(bytes);
      store.log('info', 'upload', '附件 $name（${bytes.length} 字节）');
      return _json({'path': 'uploads/$name', 'size': bytes.length}, 201);
    });

    // ---- 读文件 ----
    r.get('/files/read', (Request req) async {
      final rel = req.url.queryParameters['path'] ?? '';
      final f = _resolve(rel);
      if (f == null || !f.existsSync() || f is! File) {
        return _json({'error': '文件不存在'}, 404);
      }
      final bytes = await f.readAsBytes();
      if (bytes.length > 512 * 1024) {
        return _json({'error': '文件过大（>512KB），仅支持预览前 512KB'}, 413);
      }
      return _json({'path': rel, 'content': utf8.decode(bytes, allowMalformed: true)});
    });

    // ---- v1.4.22：附件原始字节（历史消息里的图片/文件预览）----
    // /files/read 会把二进制 utf8.decode 成乱码，图片必须用原始字节。
    // 仅允许 uploads/ 目录，且复用 _resolve 的防目录穿越校验；
    // 该端点挂在 /api/ 下，受鉴权中间件保护，回环来源豁免。
    r.get('/files/raw', (Request req) async {
      final rel = req.url.queryParameters['path'] ?? '';
      if (!rel.startsWith('uploads/')) {
        return _json({'error': '仅允许访问聊天附件'}, 403);
      }
      final f = _resolve(rel);
      if (f == null || !f.existsSync() || f is! File) {
        return _json({'error': '文件不存在'}, 404);
      }
      final n = rel.split('/').last.toLowerCase();
      final mime = n.endsWith('.png')
          ? 'image/png'
          : (n.endsWith('.jpg') || n.endsWith('.jpeg'))
              ? 'image/jpeg'
              : n.endsWith('.gif')
                  ? 'image/gif'
                  : n.endsWith('.webp')
                      ? 'image/webp'
                      : n.endsWith('.bmp')
                          ? 'image/bmp'
                          : 'application/octet-stream';
      final bytes = await f.readAsBytes();
      return Response.ok(bytes, headers: {
        'content-type': mime,
        'cache-control': 'private, max-age=3600',
      });
    });

    // ---- 写文件（新建/覆盖）----
    r.post('/files/write', (Request req) async {
      final denied = deny('file-io');
      if (denied != null) return denied;
      final body = await _body(req);
      final rel = (body['path'] ?? '') as String;
      final content = (body['content'] ?? '') as String;
      final f = _resolve(rel);
      if (f == null || rel.trim().isEmpty) return _json({'error': '非法路径'}, 400);
      final file = File(f.path);
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      store.log('info', 'files', '写入 $rel（${content.length} 字）');
      return _json({'ok': true}, 201);
    });

    // ---- 新建文件夹 ----
    r.post('/files/mkdir', (Request req) async {
      final denied = deny('file-io');
      if (denied != null) return denied;
      final body = await _body(req);
      final rel = (body['path'] ?? '') as String;
      final d = _resolve(rel);
      if (d == null || rel.trim().isEmpty) return _json({'error': '非法路径'}, 400);
      if (d.existsSync()) return _json({'error': '已存在同名条目'}, 409);
      await Directory(d.path).create(recursive: true);
      store.log('info', 'files', '新建目录 $rel');
      return _json({'ok': true}, 201);
    });

    // ---- 重命名 / 移动 ----
    r.post('/files/rename', (Request req) async {
      final denied = deny('file-io');
      if (denied != null) return denied;
      final body = await _body(req);
      final from = (body['from'] ?? '') as String;
      final to = (body['to'] ?? '') as String;
      final src = _resolve(from);
      final dst = _resolve(to);
      if (src == null || dst == null || from.trim().isEmpty || to.trim().isEmpty) {
        return _json({'error': '非法路径'}, 400);
      }
      if (!src.existsSync()) return _json({'error': '不存在'}, 404);
      if (dst.existsSync()) return _json({'error': '目标已存在'}, 409);
      await File(src.path).parent.create(recursive: true);
      await src.rename(dst.path);
      store.log('info', 'files', '重命名 $from → $to');
      return _json({'ok': true});
    });

    // ---- 导出整个工作区为 zip ----
    r.get('/files/export', (Request req) async {
      final bytes = _zipWorkspace();
      if (bytes == null) return _json({'error': '导出失败'}, 500);
      store.log('info', 'files', '导出工作区 zip（${bytes.length} 字节）');
      return Response.ok(bytes, headers: {
        'content-type': 'application/zip',
        'content-disposition':
            'attachment; filename="agn-workspace-${DateTime.now().millisecondsSinceEpoch}.zip"',
      });
    });

    // ---- 删除 ----
    r.delete('/files', (Request req) async {
      final denied = deny('file-io');
      if (denied != null) return denied;
      final rel = req.url.queryParameters['path'] ?? '';
      final t = _resolve(rel);
      if (t == null || rel.trim().isEmpty || t.path == workspaceRoot) {
        return _json({'error': '非法路径'}, 400);
      }
      if (!t.existsSync()) return _json({'error': '不存在'}, 404);
      await t.delete(recursive: true);
      store.log('warn', 'files', '删除 $rel');
      return _json({'ok': true});
    });

    return r;
  }

  static String? _shell;

  static Future<String> _pickShell() async {
    if (_shell != null) return _shell!;
    for (final c in const ['/bin/bash', '/system/bin/sh', '/bin/sh']) {
      try {
        final r = await Process.run(c, ['-c', 'true']);
        if (r.exitCode == 0) return _shell = c;
      } catch (_) {}
    }
    return _shell = '/bin/sh';
  }

  /// 路径解析：限定在 workspaceRoot 内（防 ../ 穿越）
  FileSystemEntity? _resolve(String rel) {
    final clean = rel.trim();
    if (clean.isEmpty || clean.contains('..')) return null;
    // 去掉开头的 /（避免拼成 workspaceRoot//path 后绕过前缀判断）
    final norm = clean.startsWith('/') ? clean.substring(1) : clean;
    final abs = '$workspaceRoot/$norm';
    return File(abs).existsSync()
        ? File(abs)
        : (Directory(abs).existsSync() ? Directory(abs) : Directory(abs));
  }

  /// 会话 cwd（workspace 相对路径形式）与 cd 目标合并成 workspace 相对路径。
  /// 例：cwd='ws/sub'（相对 root 为 'sub'）+ target='x' → 'sub/x'。
  String _relFromPaths(String cwd, String target) {
    final root = Directory(workspaceRoot).path;
    var cwdRel = cwd.startsWith(root) ? cwd.substring(root.length) : '';
    while (cwdRel.startsWith('/')) {
      cwdRel = cwdRel.substring(1);
    }
    return cwdRel.isEmpty ? target : '$cwdRel/$target';
  }

  /// 打包整个工作区为 zip 字节（真实导出；archive 4.x API）
  List<int>? _zipWorkspace() {
    try {
      final root = Directory(workspaceRoot);
      if (!root.existsSync()) return null;
      final archive = Archive();
      for (final e in root.listSync(recursive: true)) {
        if (e is! File) continue;
        final rel = e.path.substring(root.path.length + 1).replaceAll('\\', '/');
        final bytes = e.readAsBytesSync();
        archive.addFile(ArchiveFile(rel, bytes.length, bytes));
      }
      return ZipEncoder().encode(archive);
    } catch (e) {
      store.log('error', 'files', '导出 zip 失败: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>> _body(Request req) async {
    try {
      final txt = await req.readAsString();
      if (txt.isEmpty) return {};
      final j = jsonDecode(txt);
      return j is Map<String, dynamic> ? j : {};
    } catch (_) {
      return {};
    }
  }

  Response _json(Object? obj, [int status = 200]) => Response(status,
      body: jsonEncode(obj),
      headers: {'content-type': 'application/json; charset=utf-8'});
}

/// 多会话终端的会话状态（审计 2026-11 §二.10；进程内存态）。
class _TermSession {
  _TermSession({required this.id, required this.name, required this.cwd});

  final String id;
  final String name;
  final String created = DateTime.now().toIso8601String();
  String cwd;
  final List<Map<String, dynamic>> history = <Map<String, dynamic>>[];

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'cwd': cwd,
        'created': created,
        'history_len': history.length,
      };
}

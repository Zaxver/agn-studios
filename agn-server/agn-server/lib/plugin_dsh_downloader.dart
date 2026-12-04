// v5 P0-12（插件生态批）：dsh 插件 npm 源下载链——网络层。
//
// 参照 dsh-go app/lib/share_code/share_net.dart：
//  - registry 顺序：https://registry.npmjs.org → https://registry.npmmirror.com
//    （同一 tarball、同一 integrity；公网不通时镜像回落）；
//  - GET {registry}/{name}/{version} 取版本元数据（dist.integrity / 
//    dist.tarball / _npmUser / dist.unpackedSize）。
//
// dsh 宿主用 pnpm 装包并由它校验 tarball；AGN 无 pnpm，由本文件直接：
//  1. fetchDshVersionMeta：拉取版本元数据（两个 registry 依次尝试，失败
//     如实报「两次失败」——沿用 skill_importer.dart 95 批镜像重试语义）；
//  2. downloadDshTarball：下载 tarball（GET dist.tarball，≤8MiB 上限，
//     sha512 integrity 基本校验：base64 解码比对 SRI 前缀）；
//  3. extractDshPackage：解包 tar.gz（package/ 前缀）→ package.json +
//     view JSON（panels[].view 相对路径）+ lib/index.js（工具脚本）。
//
// 设计原则：纯 dart:io HttpClient（与 skill_importer.dart 同款 10s 连接/
// 15s 读超时）；HTTP 执行器注入可离线单测；失败绝不静默、绝不伪造。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' as ziparc;
import 'package:crypto/crypto.dart' as crypto;

import 'plugin_dsh.dart';

/// npm registry 顺序（参照 share_net.dart HttpShareNet.registries）。
const List<String> kDshNpmRegistries = <String>[
  'https://registry.npmjs.org',
  'https://registry.npmmirror.com',
];

/// tarball 大小上限（8MiB；防御性上限，正常 dsh 插件远小于此）。
const int kDshTarballMaxBytes = 8 * 1024 * 1024;

/// HTTP 执行器注入签名（离线可测）。返回 {status, body}（body 二进制）。
typedef DshHttpFetch = Future<Map<String, dynamic>> Function(Uri url);

/// 默认 HTTP 执行器（dart:io HttpClient；10s 连接 / 15s 读超时）。
Future<Map<String, dynamic>> defaultDshFetch(Uri url) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(url);
    final res = await req.close().timeout(const Duration(seconds: 15));
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
      if (builder.length > kDshTarballMaxBytes) {
        throw Exception('响应超过 ${kDshTarballMaxBytes}B 上限（截断拒绝）');
      }
    }
    return <String, dynamic>{
      'status': res.statusCode,
      'body': builder.takeBytes(),
    };
  } finally {
    client.close(force: true);
  }
}

/// 拉取 npm 版本元数据（两个 registry 依次尝试）。
/// 返回 {ok, registry, integrity, tarball, publisher, unpackedSize, errors}。
/// 两次都失败时 errors 含各 registry 的失败原因（不静默）。
Future<Map<String, dynamic>> fetchDshVersionMeta(
  String name,
  String version, {
  DshHttpFetch fetch = defaultDshFetch,
  List<String> registries = kDshNpmRegistries,
}) async {
  final errors = <String>[];
  // npm 包名 URL 编码：@scope/name 中 / 保留（share_net.dart 同款处理）。
  final encodedName =
      Uri.encodeComponent(name).replaceAll('%40', '@').replaceAll('%2F', '/');
  for (final registry in registries) {
    final url = Uri.parse('$registry/$encodedName/$version');
    try {
      final r = await fetch(url);
      final status = r['status'] as int? ?? 0;
      final body = r['body'];
      if (status != 200 || body is! Uint8List) {
        errors.add('$registry → HTTP $status');
        continue;
      }
      final Map<String, dynamic> json;
      try {
        final decoded = utf8.decode(body);
        final obj = jsonDecode(decoded);
        if (obj is! Map) {
          errors.add('$registry → 响应不是 JSON 对象');
          continue;
        }
        json = Map<String, dynamic>.from(obj);
      } catch (e) {
        errors.add('$registry → JSON 解析失败：$e');
        continue;
      }
      final dist = json['dist'];
      final integrity = dist is Map && dist['integrity'] is String
          ? dist['integrity'] as String
          : '';
      final tarball = dist is Map && dist['tarball'] is String
          ? dist['tarball'] as String
          : '';
      if (integrity.isEmpty || tarball.isEmpty) {
        errors.add('$registry → dist.integrity 或 dist.tarball 缺失');
        continue;
      }
      return <String, dynamic>{
        'ok': true,
        'registry': registry,
        'integrity': integrity,
        'tarball': tarball,
        'publisher': (json['_npmUser'] is Map &&
                json['_npmUser']['name'] is String)
            ? json['_npmUser']['name']
            : '',
        'unpackedSize': dist is Map && dist['unpackedSize'] is int
            ? dist['unpackedSize']
            : 0,
      };
    } catch (e) {
      errors.add('$registry → $e');
    }
  }
  return <String, dynamic>{
    'ok': false,
    'errors': errors,
    'note': 'npm registry 元数据拉取失败（公网与镜像各试一次，'
        '上面为逐次真实原因；离线/包名不存在都会走到这里）',
  };
}

/// 下载 tarball 并校验 sha512 integrity。
/// 返回 {ok, bytes, integrity, verified, errors}。
Future<Map<String, dynamic>> downloadDshTarball(
  String tarballUrl,
  String integrity, {
  DshHttpFetch fetch = defaultDshFetch,
}) async {
  try {
    final r = await fetch(Uri.parse(tarballUrl));
    final status = r['status'] as int? ?? 0;
    final body = r['body'];
    if (status != 200 || body is! Uint8List) {
      return <String, dynamic>{
        'ok': false,
        'errors': <String>['tarball 下载失败：HTTP $status'],
      };
    }
    if (body.length > kDshTarballMaxBytes) {
      return <String, dynamic>{
        'ok': false,
        'errors': <String>['tarball ${body.length}B 超过上限 ${kDshTarballMaxBytes}B'],
      };
    }
    // integrity 校验（sha512-<base64>，SRI 形式；只做 sha512 算法——npm v1
    // tarball 均为 sha512，非 sha512 前缀如实报不支持）。
    final verifyErr = _verifySha512(body, integrity);
    if (verifyErr != null) {
      return <String, dynamic>{
        'ok': false,
        'bytes': body,
        'integrity': integrity,
        'verified': false,
        'errors': <String>[verifyErr],
      };
    }
    return <String, dynamic>{
      'ok': true,
      'bytes': body,
      'integrity': integrity,
      'verified': true,
    };
  } catch (e) {
    return <String, dynamic>{
      'ok': false,
      'errors': <String>['tarball 下载异常：$e'],
    };
  }
}

/// 解包 tarball → {ok, packageJson, views: {面板id: viewJson}, scripts,
/// files: {相对路径: 内容}, errors}。
///
/// tar 结构：package/package.json、package/lib/index.js、
/// package/<view 相对路径>.json 等（npm pack 标准 package/ 前缀）。
Map<String, dynamic> extractDshPackage(Uint8List tarballBytes) {
  final errors = <String>[];
  final files = <String, String>{};
  try {
    final archive = ziparc.TarDecoder()
        .decodeBytes(_gunzipOrRaw(tarballBytes));
    for (final f in archive.files) {
      if (f.isDirectory || !f.isFile) continue;
      var path = f.name;
      // npm 标准 package/ 前缀剥除；无前缀（手工打包）也容错。
      if (path.startsWith('package/')) {
        path = path.substring('package/'.length);
      }
      if (path.isEmpty) continue;
      // 路径穿越防线（.. 与绝对路径拒绝）。
      if (path.contains('..') || path.startsWith('/')) {
        errors.add('tar 内路径「${f.name}」含穿越/绝对路径，已拒绝');
        continue;
      }
      final data = f.content as List<int>;
      files[path] = utf8.decode(data, allowMalformed: true);
    }
  } catch (e) {
    return <String, dynamic>{
      'ok': false,
      'errors': <String>['tarball 解包失败：$e'],
      'files': const <String, String>{},
    };
  }
  // package.json。
  final pjRaw = files['package.json'];
  Map<String, dynamic>? packageJson;
  if (pjRaw == null) {
    errors.add('tarball 内无 package.json（不是 dsh 插件包）');
  } else {
    try {
      final decoded = jsonDecode(pjRaw);
      if (decoded is Map) {
        packageJson = Map<String, dynamic>.from(decoded);
      } else {
        errors.add('package.json 不是 JSON 对象');
      }
    } catch (e) {
      errors.add('package.json 解析失败：$e');
    }
  }
  final views = <String, Map<String, dynamic>>{};
  final viewPaths = <String, String>{};
  if (packageJson != null) {
    final manifestCheck = parseDshManifest(packageJson);
    if (manifestCheck['ok'] == true) {
      final surfaces = manifestCheck['surfaces'] as Map<String, dynamic>;
      for (final panel
          in (surfaces['panels'] as List? ?? const []).whereType<Map>()) {
        final id = panel['id']?.toString() ?? '';
        final viewPath = panel['view']?.toString() ?? '';
        if (id.isEmpty || viewPath.isEmpty) continue;
        viewPaths[id] = viewPath;
      }
    }
  }
  for (final entry in viewPaths.entries) {
    final raw = files[entry.value];
    if (raw == null) {
      errors.add('面板「${entry.key}」的 view 文件「${entry.value}」不在 tarball 内');
      continue;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        views[entry.key] = Map<String, dynamic>.from(decoded);
      } else {
        errors.add('view 文件「${entry.value}」不是 JSON 对象');
      }
    } catch (e) {
      errors.add('view 文件「${entry.value}」解析失败：$e');
    }
  }
  return <String, dynamic>{
    'ok': errors.isEmpty,
    'errors': errors,
    'packageJson': packageJson,
    'views': views,
    'scripts': files['lib/index.js'] ?? '',
    'files': files,
  };
}

// ---------------------------------------------------------------------------
// sha512 校验（crypto 包——已在 pubspec 依赖）
// ---------------------------------------------------------------------------

String? _verifySha512(Uint8List body, String integrity) {
  final idx = integrity.indexOf('-');
  if (idx <= 0) {
    return 'integrity 格式非法（应为 sha512-<base64>，收到「$integrity」）';
  }
  final algo = integrity.substring(0, idx);
  final b64 = integrity.substring(idx + 1);
  if (algo != 'sha512') {
    return 'integrity 算法「$algo」不受支持（npm tarball 应为 sha512）';
  }
  final digest = crypto.sha512.convert(body);
  final expected = base64.encode(digest.bytes);
  if (expected != b64) {
    return 'integrity 校验失败（期望 $b64，实际 $expected——tarball 与 registry 声明不一致）';
  }
  return null; // null = 校验通过
}

/// tarball 可能是 gzip 压缩（npm 标准 .tgz）或裸 tar（容错）。
Uint8List _gunzipOrRaw(Uint8List bytes) {
  // gzip 魔数 1f 8b。
  if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
    return Uint8List.fromList(
        ziparc.GZipDecoder().decodeBytes(bytes));
  }
  return bytes;
}
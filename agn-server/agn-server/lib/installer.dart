/// v1.3.0：Ubuntu base rootfs 下载/解压器（注意：不是可运行的终端）。
/// 下载（带进度）→ tar 解压到 workspace/rootfs/ubuntu → 状态查询。
/// 纯 Dart，无第三方依赖。
/// v1.4.23 能力边界：本安装器仅下载并解压 rootfs，**不实现 proot/chroot
/// 执行**，也不提供可交互的 Ubuntu 终端；解压后的文件仅供参考，终端命令
/// 仍由内置 shell / Termux 处理。能力说明见 [RootfsInstaller.capabilityNote]。
/// v1.4.2：多镜像按序回退（官方 cdimage 国内直连极慢/常失败——验收实测），
/// 默认候选 = 清华 TUNA → 中科大 → 阿里云 → 官方；错误保留完整 stderr。
/// v1.4.7：解压改用纯 Dart 解压器（lib/extract_tar.dart）——验收实测
/// Android toybox tar 对绝对 symlink / 硬链接 / 特殊文件大量报错且 exit 1，
/// 自实现解压彻底绕开系统 tar 行为差异（符号链接照建、硬链接降级复制）。
library;

import 'dart:io';

import 'extract_tar.dart';

class RootfsInstaller {
  static String status = 'idle'; // idle / downloading / extracting / done / error
  static double? progress; // 0~1（下载阶段）
  static String? error;
  static String? usingUrl; // 当前实际使用的镜像

  /// v1.4.23：如实标注能力边界——只下载解压、不真正执行（无 proot/chroot），
  /// 不提供可交互的 Ubuntu 终端。GET / POST 端点响应均带上，不假装实现执行。
  static const String capabilityNote =
      'v1.4.23 能力边界：本端点仅下载并解压 ubuntu-base rootfs 到工作区，'
      '不实现 proot/chroot 执行，也不提供可交互的 Ubuntu 终端；'
      '解压文件仅供参考，终端命令仍由内置 shell / Termux 处理。';

  /// 供 GET /api/tools/install-rootfs 返回
  static Map<String, dynamic> snapshot() => {
        'status': status,
        'progress': progress,
        if (error != null) 'error': error,
        if (usingUrl != null) 'url': usingUrl,
        'capability': capabilityNote,
      };

  static void reset() {
    status = 'idle';
    progress = null;
    error = null;
    usingUrl = null;
  }

  /// 默认镜像候选（按国内可达性排序；官方 cdimage 兜底）
  static const List<String> defaultUrls = [
    'https://mirrors.tuna.tsinghua.edu.cn/ubuntu-cdimage/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.3-base-arm64.tar.gz',
    'https://mirrors.ustc.edu.cn/ubuntu-cdimage/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.3-base-arm64.tar.gz',
    'https://mirrors.aliyun.com/ubuntu-cdimage/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.3-base-arm64.tar.gz',
    'https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.3-base-arm64.tar.gz',
  ];

  /// 异步执行安装（api 层触发后立即返回 started）。
  /// [urls]：按序尝试的镜像列表，某一个失败（非 200/连接失败/解压失败）自动下一个。
  static Future<void> install(
      {required List<String> urls, required String destDir}) async {
    status = 'downloading';
    progress = null;
    error = null;
    try {
      await Directory(destDir).create(recursive: true);
      final archivePath = '$destDir/rootfs.tar.gz';

      // —— 下载（多镜像回退）——
      Object? lastErr;
      var ok = false;
      for (final url in urls) {
        try {
          usingUrl = url;
          await _download(url, archivePath);
          ok = true;
          break;
        } catch (e) {
          lastErr = e;
          status = 'downloading'; // 回退继续
          error = '镜像 ${Uri.parse(url).host} 失败: $e';
          try {
            await File(archivePath).delete();
          } catch (_) {}
        }
      }
      if (!ok) {
        throw Exception(
            '全部镜像下载失败（${urls.length} 个）：$lastErr');
      }

      // —— 解压（v1.4.7：纯 Dart 解压器，进度按压缩字节近似）——
      status = 'extracting';
      progress = null;
      await extractTarGz(archivePath, destDir, onProgress: (p) => progress = p);
      await File(archivePath).delete().catchError((_) => File(archivePath));
      // 执行位补齐：Dart 建的文件默认 644，rootfs 的 bin 需要可执行；
      // 目录默认 755 无需处理。失败不阻塞（本安装器无 proot 执行环节，
      // 仅把文件权限补齐供参考，不代表能运行 Ubuntu 终端）。
      for (final d in const ['usr/bin', 'usr/sbin', 'bin', 'sbin']) {
        try {
          await Process.run('chmod', ['-R', '755', '$destDir/$d']);
        } catch (_) {}
      }
      status = 'done';
      error = null;
    } catch (e) {
      status = 'error';
      error = '$e';
    }
  }

  static Future<void> _download(String url, String archivePath) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    final req =
        await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 20));
    final res = await req.close();
    if (res.statusCode != 200) {
      client.close();
      throw Exception('HTTP ${res.statusCode}');
    }
    final total = res.contentLength > 0 ? res.contentLength : 0;
    final sink = File(archivePath).openWrite();
    var received = 0;
    try {
      await for (final chunk in res) {
        received += chunk.length;
        if (total > 0) progress = received / total;
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
    } catch (e) {
      await sink.close().catchError((_) {});
      rethrow;
    } finally {
      client.close();
    }
    // 完整性粗校验：gzip 文件头 1f 8b（截断/损坏的包解压必败，提前发现）
    final f = File(archivePath);
    final head = await f.open().then((r) async {
      final b = await r.read(2);
      await r.close();
      return b;
    });
    if (head.length < 2 || head[0] != 0x1f || head[1] != 0x8b) {
      throw Exception('下载文件不是有效 gzip（已收到 $received 字节）');
    }
  }
}

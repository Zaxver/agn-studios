// v1.4.7 冒烟：下载真实 Ubuntu base rootfs 并用纯 Dart 解压器解开，
// 复现验收场景（toybox tar 在此包上报 "not under"/"can't link" exit 1）。
import 'dart:io';

import 'package:agn_server/extract_tar.dart';

Future<void> main() async {
  final url =
      'https://mirrors.tuna.tsinghua.edu.cn/ubuntu-cdimage/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.3-base-arm64.tar.gz';
  final tmp = await Directory.systemTemp.createTemp('agn-rootfs');
  final gz = '${tmp.path}/rootfs.tar.gz';
  stdout.writeln('downloading...');
  final client = HttpClient();
  final req = await client.getUrl(Uri.parse(url));
  final res = await req.close();
  if (res.statusCode != 200) {
    stdout.writeln('HTTP ${res.statusCode}（镜像不可达，跳过冒烟）');
    client.close();
    await tmp.delete(recursive: true);
    return;
  }
  final sink = File(gz).openWrite();
  await sink.addStream(res);
  await sink.close();
  client.close();
  stdout.writeln('downloaded ${await File(gz).length()} bytes, extracting...');

  final out = '${tmp.path}/ubuntu';
  final sw = Stopwatch()..start();
  await extractTarGz(gz, out);
  sw.stop();
  stdout.writeln('extracted in ${sw.elapsedMilliseconds} ms');

  // 关键条目验证（toybox 报错点 + rootfs 可用性判据）
  final checks = <String, bool>{
    'usr/bin/perl': File('$out/usr/bin/perl').existsSync(),
    'usr/bin/perl5.38.2 (硬链接降级复制)':
        File('$out/usr/bin/perl5.38.2').existsSync(),
    'etc/alternatives/awk (symlink)':
        FileSystemEntity.typeSync('$out/etc/alternatives/awk', followLinks: false) ==
            FileSystemEntityType.link,
    'var/lock -> /run/lock (绝对 symlink)':
        Link('$out/var/lock').existsSync(),
    'usr/bin/dpkg': File('$out/usr/bin/dpkg').existsSync(),
    'etc/apt/sources.list': File('$out/etc/apt/sources.list').existsSync(),
  };
  var ok = true;
  checks.forEach((k, v) {
    stdout.writeln('  ${v ? "OK " : "FAIL"} $k');
    ok &= v;
  });
  // 统计
  var files = 0, links = 0;
  await for (final e in Directory(out).list(recursive: true, followLinks: false)) {
    if (e is File) files++;
    if (e is Link) links++;
  }
  stdout.writeln('files=$files links=$links');
  await Directory(out).delete(recursive: true);
  await File(gz).delete();
  await tmp.delete(recursive: true);
  stdout.writeln(ok ? 'ROOTFS SMOKE OK' : 'ROOTFS SMOKE FAILED');
  if (!ok) exit(1);
}

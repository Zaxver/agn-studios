// v1.4.7：extract_tar 回归测试。
// 用系统 GNU tar 打包样本（symlink/绝对 symlink/硬链接/长名/大文件），
// 验证纯 Dart 解压器行为一致；恶意路径（zip-slip）用手工构造的 tar。
import 'dart:io';

import 'package:agn_server/extract_tar.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  // >100 字符长路径（ustar 也能拆分：目录名 100 字符 + 短文件名）
  final longRel = 'l/${'d' * 95}/deep-long-file.txt';

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('agn-tarx');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<(Directory, String)> makeSampleAndTar(String format) async {
    final src = Directory('${tmp.path}/src')..createSync(recursive: true);
    File('${src.path}/hello.txt').writeAsStringSync('hello agn');
    // 1.5MB：覆盖 >1MB 的分段流式读路径
    File('${src.path}/big.bin')
        .writeAsBytesSync(List.generate(1536 * 1024, (i) => i % 251));
    Directory('${src.path}/a/b').createSync(recursive: true);
    File('${src.path}/a/b/deep.txt').writeAsStringSync('deep');
    // 相对 symlink
    Link('${src.path}/link-rel').createSync('hello.txt');
    // 绝对 symlink（toybox tar 会报 "not under" 拒建的场景）
    Link('${src.path}/link-abs').createSync('/run/lock');
    // 硬链接（toybox tar 会报 "can't link" 的场景）
    File('${src.path}/hard-a').writeAsStringSync('hard content');
    final link = Process.runSync('ln', ['${src.path}/hard-a', '${src.path}/hard-b']);
    if (link.exitCode != 0) fail('ln 失败: ${link.stderr}');
    // >100 字符长路径
    Directory('${src.path}/l/${'d' * 95}').createSync(recursive: true);
    File('${src.path}/$longRel').writeAsStringSync('long');

    final tarPath = '${tmp.path}/s.tar.gz';
    final pr = await Process.run('tar', [
      '--format=$format', '-czf', tarPath, '-C', '${tmp.path}/src', '.',
    ]);
    expect(pr.exitCode, 0, reason: 'tar 打包失败: ${pr.stderr}');
    return (src, tarPath);
  }

  Future<void> verifyExtracted(String out) async {
    expect(File('$out/hello.txt').readAsStringSync(), 'hello agn');
    expect(File('$out/big.bin').lengthSync(), 1536 * 1024);
    // 分段读不能错位：校验首尾字节
    final big = File('$out/big.bin').openSync();
    final head = await big.read(4);
    await big.setPosition(1536 * 1024 - 4);
    final tail = await big.read(4);
    await big.close();
    expect(head, [0, 1, 2, 3]);
    expect(tail, [
      (1536 * 1024 - 4) % 251,
      (1536 * 1024 - 3) % 251,
      (1536 * 1024 - 2) % 251,
      (1536 * 1024 - 1) % 251,
    ]);
    expect(File('$out/a/b/deep.txt').readAsStringSync(), 'deep');
    expect(Link('$out/link-rel').targetSync(), 'hello.txt');
    // 绝对 symlink 必须照建（这是 toybox 拒建导致整包失败的根因）
    expect(Link('$out/link-abs').targetSync(), '/run/lock');
    expect(File('$out/hard-b').readAsStringSync(), 'hard content');
    expect(File('$out/$longRel').readAsStringSync(), 'long');
  }

  test('GNU 格式：文件/目录/symlink/绝对 symlink/硬链接/长名/大文件', () async {
    final (_, tarPath) = await makeSampleAndTar('gnu');
    final out = '${tmp.path}/out';
    var progressCalls = 0;
    await extractTarGz(tarPath, out, onProgress: (p) {
      progressCalls++;
      expect(p, inInclusiveRange(0, 1));
    });
    expect(progressCalls, greaterThan(0));
    await verifyExtracted(out);
  });

  test('PAX 格式：扩展头 path 覆盖（长名走 x 记录）', () async {
    final (_, tarPath) = await makeSampleAndTar('pax');
    final out = '${tmp.path}/out2';
    await extractTarGz(tarPath, out);
    await verifyExtracted(out);
  });

  test('ustar 格式（prefix 字段承载长路径）', () async {
    final (_, tarPath) = await makeSampleAndTar('ustar');
    final out = '${tmp.path}/out3';
    await extractTarGz(tarPath, out);
    await verifyExtracted(out);
  });

  test('zip-slip 防护：越界条目拒绝且不落盘', () async {
    // 手工构造含 "../../evil.txt" 条目的 tar.gz
    final evil = File('${tmp.path}/evil.tar');
    final header = List<int>.filled(512, 0);
    final name = '../../evil.txt'.codeUnits;
    header.setAll(0, name);
    header.setAll(124, '00000000004'.codeUnits); // size = 4 (octal)
    header[156] = 0x30; // regular
    header.setAll(257, 'ustar  '.codeUnits);
    // checksum：校验和字段本身按空格计
    var sum = 0;
    for (var i = 0; i < 512; i++) {
      sum += (i >= 148 && i < 156) ? 0x20 : header[i];
    }
    header.setAll(148, sum.toRadixString(8).padLeft(6, '0').codeUnits);
    header[154] = 0; header[155] = 0x20;
    final payload = [...'pwn!'.codeUnits, ...List<int>.filled(508, 0)];
    evil.writeAsBytesSync([...header, ...payload, ...List<int>.filled(1024, 0)]);
    await Process.run('gzip', ['-f', evil.path]);

    final out = '${tmp.path}/out4';
    await expectLater(
      extractTarGz('${tmp.path}/evil.tar.gz', out),
      throwsA(isA<Exception>()),
    );
    expect(File('$out/evil.txt').existsSync(), isFalse);
    // 越界上级目录也不得出现
    final up = File('${tmp.path}/evil.txt');
    final up2 = File('${tmp.parent.path}/evil.txt');
    expect(up.existsSync(), isFalse);
    expect(up2.existsSync(), isFalse);
  });

  test('覆盖已存在的文件/链接（重装场景）', () async {
    final (_, tarPath) = await makeSampleAndTar('gnu');
    final out = '${tmp.path}/out5';
    await extractTarGz(tarPath, out);
    // 再解压一次（模拟重装），不应报错且内容正确
    await extractTarGz(tarPath, out);
    await verifyExtracted(out);
  });
}

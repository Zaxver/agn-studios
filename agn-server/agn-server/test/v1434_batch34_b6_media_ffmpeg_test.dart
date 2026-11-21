// v1.4.34 · 审计 B6：FFmpeg 音视频处理（第三十四批）。
//
// 验证（自包含，纯本地 + mock 二进制脚本——不依赖真 ffmpeg 安装）：
//  T1) discoverFfmpegBinary：config 命中 / config 配置但文件不存在 → null
//      （不静默回退）/ 候选目录命中 / 全部未命中；
//  T2) sandboxPath：正常相对路径 / 前导 / 剥离 / 拒绝 .. 与空；
//  T3) buildConcatFilter：n=2 → [0:v][0:a][1:v][1:a]concat=n=2:v=1:a=1[outv][outa]；
//  T4) buildFfmpegArgs 五任务：probe / extract_audio 全参 / convert 全参 /
//      thumbnail 默认 1s / concat 多输入；缺参数抛 ArgumentError；未知任务抛；
//  I1) run 真实执行：mock 二进制（sh 脚本回显 argv）→ ok:true + argv 透传验证；
//  I2) run 二进制缺失：config 指向不存在路径 → 如实报错 + 安装指引（不伪造）；
//  I3) run 沙箱拒绝：input '../x' → 拒绝并报错（防目录穿越）；
//  I4) run 非零退出：mock 脚本 exit 3 → ok:false + exit=3 + 错误带退出码；
//  I5) run probe JSON 解析：mock 脚本输出 JSON → probe 字段结构化。
import 'dart:io';

import 'package:test/test.dart';
import 'package:agn_server/media_ffmpeg.dart';
import 'package:agn_server/store.dart';

void main() {
  group('T. 纯函数层', () {
    test('T1 discoverFfmpegBinary 四路径', () {
      final tmp = Directory.systemTemp.createTempSync('b6-bin');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final binDir = Directory('${tmp.path}/cand')..createSync();
      final bin = File('${binDir.path}/ffmpeg')..writeAsStringSync('#!/bin/sh\n');
      // 1) config 命中
      expect(
          discoverFfmpegBinary(bin.path, const <String>[]), bin.path);
      // 2) config 配置但不存在 → null（不回退候选）
      expect(discoverFfmpegBinary('${tmp.path}/nope', <String>[binDir.path]),
          isNull);
      // 3) 候选命中（无 config）
      expect(discoverFfmpegBinary(null, <String>[binDir.path]), bin.path);
      // 4) 全部未命中
      expect(discoverFfmpegBinary(null, const <String>[]), isNull);
    });

    test('T2 sandboxPath 归一与拒绝', () {
      expect(sandboxPath('a/b.mp4', '/ws'), '/ws/a/b.mp4');
      expect(sandboxPath('/a.mp4', '/ws'), '/ws/a.mp4');
      expect(sandboxPath('', '/ws'), isNull);
      expect(sandboxPath('  ', '/ws'), isNull);
      expect(sandboxPath('../etc/passwd', '/ws'), isNull);
      expect(sandboxPath('a/../../x', '/ws'), isNull);
    });

    test('T3 buildConcatFilter', () {
      expect(buildConcatFilter(2),
          '[0:v][0:a][1:v][1:a]concat=n=2:v=1:a=1[outv][outa]');
      expect(buildConcatFilter(3),
          '[0:v][0:a][1:v][1:a][2:v][2:a]concat=n=3:v=1:a=1[outv][outa]');
    });

    test('T4 buildFfmpegArgs 五任务 + 异常路径', () {
      // probe
      final probe = buildFfmpegArgs(task: 'probe', input: 'in.mp4');
      expect(probe, <String>[
        '-v', 'quiet',
        '-print_format', 'json',
        '-show_format', '-show_streams',
        'in.mp4',
      ]);
      // extract_audio 全参
      final ea = buildFfmpegArgs(
          task: 'extract_audio',
          input: 'in.mp4',
          output: 'out.aac',
          audioCodec: 'aac',
          format: 'adts');
      expect(ea, <String>[
        '-y', '-i', 'in.mp4', '-vn', '-c:a', 'aac', '-f', 'adts', 'out.aac',
      ]);
      // convert 全参
      final cv = buildFfmpegArgs(
          task: 'convert',
          input: 'in.mkv',
          output: 'out.mp4',
          videoCodec: 'libx264',
          audioCodec: 'aac',
          format: 'mp4',
          scale: '1280:720',
          ss: '10',
          to: '20',
          crf: '23',
          fps: '30');
      expect(cv, <String>[
        '-y', '-ss', '10', '-to', '20', '-i', 'in.mkv',
        '-c:v', 'libx264', '-c:a', 'aac', '-f', 'mp4',
        '-vf', 'scale=1280:720', '-crf', '23', '-r', '30',
        'out.mp4',
      ]);
      // thumbnail 默认 1s
      final th = buildFfmpegArgs(
          task: 'thumbnail', input: 'in.mp4', output: 'out.jpg');
      expect(th, <String>[
        '-y', '-ss', '1', '-i', 'in.mp4', '-frames:v', '1', 'out.jpg',
      ]);
      // concat
      final cc = buildFfmpegArgs(
          task: 'concat', inputs: ['a.mp4', 'b.mp4'], output: 'out.mp4');
      expect(cc, <String>[
        '-y', '-i', 'a.mp4', '-i', 'b.mp4',
        '-filter_complex',
        '[0:v][0:a][1:v][1:a]concat=n=2:v=1:a=1[outv][outa]',
        '-map', '[outv]', '-map', '[outa]', 'out.mp4',
      ]);
      // 异常：缺参数
      expect(() => buildFfmpegArgs(task: 'probe'),
          throwsA(isA<ArgumentError>()));
      expect(() => buildFfmpegArgs(task: 'convert', input: 'a.mp4'),
          throwsA(isA<ArgumentError>()));
      expect(() => buildFfmpegArgs(task: 'concat', inputs: ['a'], output: 'o'),
          throwsA(isA<ArgumentError>()));
      // 异常：未知任务
      expect(() => buildFfmpegArgs(task: 'evil', input: 'a'),
          throwsA(isA<ArgumentError>()));
    });
  });

  group('I. 集成（mock 二进制脚本）', () {
    late Directory tmp;
    late Store store;
    late String ws;
    late Directory argsFileDir;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('b6-svc');
      argsFileDir = Directory.systemTemp.createTempSync('b6-args');
      store = Store(tmp.path)..seed();
      ws = '${tmp.path}/workspace';
      Directory(ws).createSync(recursive: true);
      File('$ws/in.mp4').writeAsBytesSync(<int>[1, 2, 3, 4]);
      File('$ws/a.mp4').writeAsBytesSync(<int>[1, 2]);
      File('$ws/b.mp4').writeAsBytesSync(<int>[3, 4]);
    });

    tearDown(() {
      tmp.deleteSync(recursive: true);
      argsFileDir.deleteSync(recursive: true);
    });

    /// 构造 mock ffmpeg：把收到的 argv 逐行写入 args 文件 + 可配置输出/退出码。
    File writeMockBin({
      int exitCode = 0,
      String stdoutData = '',
      String stderrData = '',
    }) {
      final argsFile = '${argsFileDir.path}/args.txt';
      final bin = File('${argsFileDir.path}/ffmpeg')..writeAsStringSync('''
#!/bin/sh
printf '%s\\n' "\$@" > $argsFile
printf '%s' '$stdoutData'
printf '%s' '$stderrData' >&2
exit $exitCode
''');
      Process.runSync('chmod', <String>['+x', bin.path]);
      return bin;
    }

    test('I1 run 真实执行：argv 透传 + ok:true', () async {
      final bin = writeMockBin();
      store.config['extras'] = <String, dynamic>{
        'ffmpeg_path': bin.path,
      };
      final svc = MediaFfmpegService(store, ws);
      final r = await svc.run(
        task: 'convert',
        input: 'in.mp4',
        output: 'out.mp4',
        videoCodec: 'libx264',
        scale: '640:360',
      );
      expect(r['ok'], isTrue, reason: 'mock exit 0 应 ok:true');
      expect(r['exit'], 0);
      expect(r['task'], 'convert');
      // argv 结构化透传：输入输出已是绝对路径（工作区沙箱内）
      final argv = (r['argv'] as List).cast<String>();
      expect(argv.contains('-i'), isTrue);
      expect(argv.contains('-c:v'), isTrue);
      expect(argv.last, '$ws/out.mp4');
      // mock 收到的 argv 与返回的 argv 一致（逐项）
      final got = File('${argsFileDir.path}/args.txt')
          .readAsStringSync()
          .split('\n')
          .where((s) => s.isNotEmpty)
          .toList();
      expect(got, argv);
    });

    test('I2 二进制缺失 → 如实报错 + 安装指引', () async {
      store.config['extras'] = <String, dynamic>{
        'ffmpeg_path': '${tmp.path}/not-exist-ffmpeg',
      };
      final svc = MediaFfmpegService(store, ws);
      final r = await svc.run(task: 'convert', input: 'in.mp4', output: 'o.mp4');
      expect(r['ok'], isFalse);
      expect(r['error'].toString(), contains('未找到 ffmpeg'));
    });

    test('I3 沙箱拒绝：../ 逃逸输入', () async {
      final bin = writeMockBin();
      store.config['extras'] = <String, dynamic>{'ffmpeg_path': bin.path};
      final svc = MediaFfmpegService(store, ws);
      final r = await svc.run(
          task: 'convert', input: '../../etc/passwd', output: 'o.mp4');
      expect(r['ok'], isFalse);
      expect(r['error'].toString(), contains('路径非法'));
      // 沙箱拒绝的输入文件必须存在性校验前置：../ 被拒
      expect(r['error'].toString(), contains('不存在或路径非法'));
    });

    test('I4 非零退出 → ok:false + exit 码', () async {
      final bin = writeMockBin(exitCode: 3, stderrData: 'boom');
      store.config['extras'] = <String, dynamic>{'ffmpeg_path': bin.path};
      final svc = MediaFfmpegService(store, ws);
      final r = await svc.run(
          task: 'extract_audio', input: 'in.mp4', output: 'out.aac');
      expect(r['ok'], isFalse);
      expect(r['exit'], 3);
      expect(r['error'].toString(), contains('3'));
    });

    test('I5 probe JSON 解析：结构化 probe 字段', () async {
      final bin = writeMockBin(
          stdoutData: '{"format":{"duration":"12.5"}}');
      store.config['extras'] = <String, dynamic>{
        'ffmpeg_path': bin.path,
        'ffprobe_path': bin.path,
      };
      final svc = MediaFfmpegService(store, ws);
      final r = await svc.run(task: 'probe', input: 'in.mp4');
      expect(r['ok'], isTrue);
      final probe = r['probe'] as Map;
      expect(probe['format'], isA<Map>());
      expect((probe['format'] as Map)['duration'], '12.5');
    });
  });
}

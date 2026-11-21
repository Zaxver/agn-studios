/// AGN Server —— FFmpeg 音视频处理（v1.4.34 审计 B6）
///
/// 对标 Operit `media_ffmpeg` 工具：结构化参数执行 ffmpeg/ffprobe。
///
/// 设计决策：
/// - **纯 Dart 运行时发现**：不引入 ffmpeg_kit_flutter 原生插件（构建期
///   无法验证），而是运行时发现 ffmpeg 二进制：config 覆盖 > PATH > Termux/
///   proot 候选路径。找不到时如实失败并给出安装指引。
/// - **结构化 argv 直接 Process.run**：不走 shell `-c`，LLM 无法注入
///   `;rm -rf` 等命令——天然防注入。
/// - **五任务预设**：probe / extract_audio / convert / thumbnail / concat，
///   LLM 只填语义参数，不拼原始命令行。
/// - **workspace 沙箱**：所有输入/输出文件必须位于工作区（config.workspace.
///   bind_path 或默认 data/workspace）内，防目录穿越（拒绝 `..`）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'store.dart';

// ---------------- 纯函数层 ----------------

/// ffmpeg 二进制发现：config 覆盖 > 候选目录逐个探测。
/// 返回第一个存在的可执行文件路径；null = 全部未命中（调用方如实报错）。
///
/// 显式配置但文件不存在 → 返回 null 且不静默回退候选目录
/// （避免「配置了却用错二进制」的隐性歧义，错误消息由调用方带上下文）。
String? discoverFfmpegBinary(
  String? configPath,
  List<String> candidateDirs, {
  String name = 'ffmpeg',
}) {
  final cfg = configPath?.trim() ?? '';
  if (cfg.isNotEmpty) {
    return File(cfg).existsSync() ? cfg : null;
  }
  for (final dir in candidateDirs) {
    if (dir.isEmpty) continue;
    final p = '$dir/$name';
    if (File(p).existsSync()) return p;
  }
  return null;
}

/// workspace 相对路径沙箱归一：拒绝空/`..`，剥前导 `/`，拼工作区绝对路径。
/// 返回 null = 非法路径（调用方拒绝并如实报错）。
String? sandboxPath(String rel, String workspaceRoot) {
  final clean = rel.trim();
  if (clean.isEmpty || clean.contains('..')) return null;
  final norm = clean.startsWith('/') ? clean.substring(1) : clean;
  return '$workspaceRoot/$norm';
}

/// concat 任务的 filter_complex 字符串：
/// `[0:v][0:a][1:v][1:a]concat=n=N:v=1:a=1[outv][outa]`
String buildConcatFilter(int n) {
  final sb = StringBuffer();
  for (var i = 0; i < n; i++) {
    sb.write('[$i:v][$i:a]');
  }
  sb.write('concat=n=$n:v=1:a=1[outv][outa]');
  return sb.toString();
}

/// 按任务预设构造 argv（不含二进制本身；probe 任务同样产出 ffmpeg 风格
/// argv，由调用方换成 ffprobe 二进制）。
/// 非法 task / 缺参数 → 抛 ArgumentError（调用方 catch 转错误响应）。
List<String> buildFfmpegArgs({
  required String task,
  String? input,
  String? output,
  String? videoCodec,
  String? audioCodec,
  String? format,
  String? scale,
  String? ss,
  String? to,
  String? crf,
  String? fps,
  List<String>? inputs,
  String? time,
}) {
  final t = task.trim().toLowerCase();
  switch (t) {
    case 'probe':
      if (input == null || input.isEmpty) {
        throw ArgumentError.value(input, 'input', 'probe 需要 input');
      }
      return <String>[
        '-v', 'quiet',
        '-print_format', 'json',
        '-show_format', '-show_streams',
        input,
      ];
    case 'extract_audio':
      if (input == null || input.isEmpty) {
        throw ArgumentError.value(input, 'input', 'extract_audio 需要 input');
      }
      if (output == null || output.isEmpty) {
        throw ArgumentError.value(output, 'output', 'extract_audio 需要 output');
      }
      return <String>[
        '-y',
        '-i', input,
        '-vn',
        if (audioCodec != null && audioCodec.isNotEmpty) ...['-c:a', audioCodec],
        if (format != null && format.isNotEmpty) ...['-f', format],
        output,
      ];
    case 'convert':
      if (input == null || input.isEmpty) {
        throw ArgumentError.value(input, 'input', 'convert 需要 input');
      }
      if (output == null || output.isEmpty) {
        throw ArgumentError.value(output, 'output', 'convert 需要 output');
      }
      return <String>[
        '-y',
        if (ss != null && ss.isNotEmpty) ...['-ss', ss],
        if (to != null && to.isNotEmpty) ...['-to', to],
        '-i', input,
        if (videoCodec != null && videoCodec.isNotEmpty) ...['-c:v', videoCodec],
        if (audioCodec != null && audioCodec.isNotEmpty) ...['-c:a', audioCodec],
        if (format != null && format.isNotEmpty) ...['-f', format],
        if (scale != null && scale.isNotEmpty) ...['-vf', 'scale=$scale'],
        if (crf != null && crf.isNotEmpty) ...['-crf', crf],
        if (fps != null && fps.isNotEmpty) ...['-r', fps],
        output,
      ];
    case 'thumbnail':
      if (input == null || input.isEmpty) {
        throw ArgumentError.value(input, 'input', 'thumbnail 需要 input');
      }
      if (output == null || output.isEmpty) {
        throw ArgumentError.value(output, 'output', 'thumbnail 需要 output');
      }
      return <String>[
        '-y',
        '-ss', (time == null || time.isEmpty) ? '1' : time,
        '-i', input,
        '-frames:v', '1',
        output,
      ];
    case 'concat':
      if (inputs == null || inputs.length < 2) {
        throw ArgumentError.value(inputs, 'inputs', 'concat 需要至少 2 个输入');
      }
      if (output == null || output.isEmpty) {
        throw ArgumentError.value(output, 'output', 'concat 需要 output');
      }
      return <String>[
        '-y',
        for (final f in inputs) ...['-i', f],
        '-filter_complex', buildConcatFilter(inputs.length),
        '-map', '[outv]',
        '-map', '[outa]',
        output,
      ];
    default:
      throw ArgumentError.value(task, 'task', '未知任务：$t');
  }
}

// ---------------- 服务层 ----------------

/// ffmpeg/ffprobe 执行服务（进程内存态，无持久化）。
class MediaFfmpegService {
  MediaFfmpegService(this.store, this.workspaceRoot);

  final Store store;
  final String workspaceRoot;

  /// 候选目录：PATH 各段 + Termux/proot 常见安装位（Android 上 PATH 很短）。
  static const List<String> kCandidateDirs = <String>[
    '/data/data/com.termux/files/usr/bin',
    '/data/data/com.agnserver.agnserver/files/usr/bin',
    '/usr/bin',
    '/usr/local/bin',
  ];

  /// ffmpeg 未安装时的安装指引（如实报错，不静默降级）。
  static const String kInstallHint =
      '未找到 ffmpeg 二进制。安装方式：Termux 内 `pkg install ffmpeg`，'
      '或在 proot 发行版内 `apt install ffmpeg`；也可在 '
      'config.extras.ffmpeg_path / extras.ffprobe_path 显式指定路径。';

  String? _bin(String configKey, {String name = 'ffmpeg'}) {
    final extras = store.config['extras'];
    final cfg = extras is Map ? (extras[configKey] ?? '') : '';
    final pathEnv = Platform.environment['PATH'] ?? '';
    final candidates = <String>[
      ...pathEnv.split(':').where((s) => s.isNotEmpty),
      ...kCandidateDirs,
    ];
    return discoverFfmpegBinary(cfg.toString(), candidates, name: name);
  }

  /// 执行 ffmpeg 任务。返回 {ok, task, exit, output, argv?, probe?}；
  /// 失败路径全部如实报错（二进制缺失/沙箱拒绝/参数缺失/超时/非零退出）。
  Future<Map<String, dynamic>> run({
    required String task,
    String? input,
    String? output,
    String? videoCodec,
    String? audioCodec,
    String? format,
    String? scale,
    String? ss,
    String? to,
    String? crf,
    String? fps,
    List<String>? inputs,
    String? time,
    int timeoutSec = 300,
  }) async {
    final t = task.trim().toLowerCase();

    // 1) 二进制发现：probe 用 ffprobe，其余用 ffmpeg
    final bin = t == 'probe'
        ? _bin('ffprobe_path', name: 'ffprobe')
        : _bin('ffmpeg_path', name: 'ffmpeg');
    if (bin == null) {
      return <String, dynamic>{
        'ok': false,
        'task': t,
        'error': kInstallHint,
      };
    }

    // 2) 沙箱归一：输入必须存在；输出父目录自动创建（已在工作区内）
    String? inAbs;
    if (input != null && input.isNotEmpty) {
      inAbs = sandboxPath(input, workspaceRoot);
      if (inAbs == null || !File(inAbs).existsSync()) {
        return <String, dynamic>{
          'ok': false,
          'task': t,
          'error': '输入文件不存在或路径非法（须为工作区相对路径）：$input',
        };
      }
      input = inAbs;
    }
    var inputsAbs = <String>[];
    if (inputs != null && inputs.isNotEmpty) {
      inputsAbs = <String>[];
      for (final f in inputs) {
        final abs = sandboxPath(f, workspaceRoot);
        if (abs == null || !File(abs).existsSync()) {
          return <String, dynamic>{
            'ok': false,
            'task': t,
            'error': '输入文件不存在或路径非法（须为工作区相对路径）：$f',
          };
        }
        inputsAbs.add(abs);
      }
      inputs = inputsAbs;
    }
    if (output != null && output.isNotEmpty) {
      final abs = sandboxPath(output, workspaceRoot);
      if (abs == null) {
        return <String, dynamic>{
          'ok': false,
          'task': t,
          'error': '输出路径非法（须为工作区相对路径）：$output',
        };
      }
      Directory('$workspaceRoot').createSync(recursive: true);
      final parent = File(abs).parent;
      if (!parent.existsSync()) parent.createSync(recursive: true);
      output = abs;
    }

    // 3) argv 构造（ArgumentError → 400 风格错误）
    final List<String> argv;
    try {
      argv = buildFfmpegArgs(
        task: t,
        input: input,
        output: output,
        videoCodec: videoCodec,
        audioCodec: audioCodec,
        format: format,
        scale: scale,
        ss: ss,
        to: to,
        crf: crf,
        fps: fps,
        inputs: inputs,
        time: time,
      );
    } on ArgumentError catch (e) {
      return <String, dynamic>{
        'ok': false,
        'task': t,
        'error': '${e.message}',
      };
    }

    // 4) 真实执行（argv 直传不走 shell；超时如实报错）
    try {
      final result = await Process.run(
        bin,
        argv,
        workingDirectory: workspaceRoot,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(Duration(seconds: timeoutSec));
      final out =
          ((result.stdout as String) + (result.stderr as String)).trim();
      final r = <String, dynamic>{
        'ok': result.exitCode == 0,
        'task': t,
        'exit': result.exitCode,
        'argv': argv,
        'output': out.length > 4000 ? '${out.substring(0, 4000)}…' : out,
      };
      if (t == 'probe' && result.exitCode == 0) {
        try {
          r['probe'] = jsonDecode(result.stdout as String);
        } catch (_) {
          // probe 输出非 JSON → 原文保留在 output，不伪造结构
        }
      }
      if (result.exitCode != 0) {
        r['error'] = 'ffmpeg 退出码 ${result.exitCode}：${r['output']}';
      }
      store.log('info', 'media_ffmpeg',
          '任务 $t (exit=${result.exitCode})');
      return r;
    } on TimeoutException {
      return <String, dynamic>{
        'ok': false,
        'task': t,
        'error': 'ffmpeg 超时（${timeoutSec}s），任务：$t',
        'argv': argv,
      };
    }
  }
}

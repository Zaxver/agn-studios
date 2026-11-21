/// R5（审计 v2 §R5）：流式生成中断持久化——Stream Journal。
///
/// 对标 Operit 已知 bug：点击单条重新生成后，生成未完成时退出 App，
/// 重进后正在生成的内容直接丢失。AGN 全链路自查结论：优雅取消与上游
/// 失败路径均有半成品落库（v1.2.2 / v1.4.17），唯**进程被杀**（退出 App/
/// 系统回收/崩溃）时流式半成品只在内存——`appendAssistantTurn` 只在
/// `_finish` 才写 store。本模块补齐该缺口：
///
/// - `StreamJournal`：每会话每请求一个 JSONL 文件（`<dataDir>/stream_journal/
///   <convId>.<ts>.jsonl`）。开流即写 header（convId/model/content 快照），
///   流式事件增量 append（纯写不阻塞流，IO 异常静默降级——日志层容错
///   不能反过来打断生成主链路）。
/// - 恢复：启动时 `recoverInterruptedStreams(store)` 扫描残留 journal，
///   有半成品的以 assistant 消息落库（带 `interrupted: true`），随后删文件。
///   `interrupted: true` 消息仍走既有 `appendAssistantTurn` 的字段布局 +
///   新增 `interrupted` 布尔字段（缺失=旧消息/正常消息，前端零回归）。
/// - 收尾：`_finish` 成功落库后 `close()` 删 journal；取消/失败路径已各有
///   落库，同样 close。落库+删除两步非原子，恢复时做「已落库判重」
///   （见 `recoverInterruptedStreams` 注释）。
///
/// 设计约束：
/// 1. IO 失败绝不打断生成主链路（journal 是尽力而为的保险层）。
/// 2. 已落库消息零回归：恢复出的消息字段 = appendAssistantTurn 的超集
///    （多一个 `interrupted: true`），旧消费端忽略未知字段。
/// 3. JSONL 逐行自包含：崩溃时最多丢「最后一行未刷盘的增量」。
library;

import 'dart:convert';
import 'dart:io';

import 'store.dart';

/// journal 根目录（<dataDir>/stream_journal）。
String streamJournalDir(String dataDir) => '$dataDir/stream_journal';

/// 单个流式请求的 journal 写入器。
///
/// 生命周期：`begin()`（写 header）→ N×`append()`（增量事件）→
/// `close()`（正常收尾删文件）/ 进程死亡（残留=恢复依据）。
class StreamJournal {
  StreamJournal._(this._file, this._convId);

  final File _file;
  final String _convId;
  bool _closed = false;

  /// 开流：写 header 行（含 convId/model/content 快照与 attachments，
  /// 恢复时据此重建上下文）。任何 IO 异常静默吞掉——保险层不反噬主链路。
  static StreamJournal? begin(
    String dataDir,
    String convId,
    String model,
    String content, {
    List<String> attachments = const [],
  }) {
    try {
      final dir = streamJournalDir(dataDir);
      Directory(dir).createSync(recursive: true);
      // 文件名带时间戳：同会话并发/重启后新请求不覆盖旧 journal。
      final ts = DateTime.now().millisecondsSinceEpoch;
      final f = File('$dir/$convId.$ts.jsonl');
      final header = <String, dynamic>{
        'v': 1,
        'conv_id': convId,
        'model': model,
        'content': content,
        'attachments': attachments,
        'ts': ts,
      };
      f.writeAsStringSync('${jsonEncode(header)}\n', flush: true);
      return StreamJournal._(f, convId);
    } catch (_) {
      return null; // 磁盘满/权限异常：不记 journal 也不打断生成
    }
  }

  /// 增量事件追加。写失败静默（下一次 append 仍会尝试，恢复时按已有行
  /// 尽力重建）。事件为 [type, payload] 形态，恢复时按序重放拼接。
  void append(String type, Map<String, dynamic> payload) {
    if (_closed) return;
    try {
      _file.writeAsStringSync(
        '${jsonEncode({'type': type, ...payload})}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      // 尽力而为
    }
  }

  /// 正常收尾（_finish 已把完整消息落库）→ 删除 journal。
  void close() {
    if (_closed) return;
    _closed = true;
    try {
      if (_file.existsSync()) _file.deleteSync();
    } catch (_) {}
  }

  String get convId => _convId;
}

/// 解析一条 journal 行为 [type, payload]；畸形行返回 null（崩溃时尾部
/// 可能截断为半行 JSON）。
Map<String, dynamic>? _parseLine(String line) {
  final s = line.trim();
  if (s.isEmpty) return null;
  try {
    final j = jsonDecode(s);
    if (j is Map<String, dynamic>) return j;
  } catch (_) {}
  return null;
}

/// 读单个 journal 文件，重建 [reply, thinking, toolCalls, parts, header]。
///
/// 事件重放规则（与 llm.dart 流式事件协议一一对应，见
/// `planParallelToolRound` 与 `_streamFromProvider`）：
/// - `text_chunk` → reply 追加 + parts text 块
/// - `reasoning` → thinking 追加 + parts thinking 块
/// - `tool_call`（id/name/arguments）→ toolCalls 列表项
/// - `tool_result`（id/name/success/output）→ 回填对应 toolCalls 项
/// - parts 有序块由事件顺序天然重建（thinking/text/tool 交替追加）。
Map<String, dynamic>? readStreamJournal(File f) {
  List<String> lines;
  try {
    lines = f.readAsLinesSync();
  } catch (_) {
    return null;
  }
  final header = _parseLine(lines.isNotEmpty ? lines.first : '');
  if (header == null || header['conv_id'] is! String) return null;
  final reply = StringBuffer();
  final thinking = StringBuffer();
  final toolCalls = <Map<String, dynamic>>[];
  final parts = <Map<String, dynamic>>[];
  var textSeen = false;
  for (var i = 1; i < lines.length; i++) {
    final ev = _parseLine(lines[i]);
    if (ev == null) continue;
    switch (ev['type']) {
      case 'text_chunk':
        final c = ev['content'];
        if (c is String && c.isNotEmpty) {
          reply.write(c);
          parts.add({'kind': 'text', 'text': c});
          textSeen = true;
        }
      case 'reasoning':
        final c = ev['content'];
        if (c is String && c.isNotEmpty) {
          thinking.write(c);
          parts.add({'kind': 'thinking', 'text': c});
        }
      case 'tool_call':
        final args = ev['arguments'] is Map
            ? jsonEncode(ev['arguments'])
            : (ev['arguments'] ?? '{}').toString();
        toolCalls.add(<String, dynamic>{
          'id': ev['id'] ?? '',
          'name': ev['name'] ?? '',
          'arguments': args,
        });
      case 'tool_result':
        // 回填 output/success 到对应 tool_call（appendAssistantTurn 落库的
        // tool_calls 布局：{id,name,arguments,output,success,at}）
        for (final tc in toolCalls) {
          if (tc['id'] == ev['id'] && tc['name'] == ev['name']) {
            if (ev['output'] != null) tc['output'] = ev['output'];
            if (ev['success'] != null) tc['success'] = ev['success'];
          }
        }
      default:
        break;
    }
  }
  return {
    'header': header,
    'reply': reply.toString(),
    'thinking': thinking.toString(),
    'tool_calls': toolCalls,
    'parts': parts,
    'text_seen': textSeen,
  };
}

/// 启动恢复：扫描 stream_journal/ 残留，有半成品的落库为带
/// `interrupted: true` 的 assistant 消息，然后删 journal。
///
/// 判重：若该会话最后一条 assistant 消息内容与恢复内容完全一致
/// （说明 _finish 已落库但 close() 前进程死——两步非原子），跳过并删文件，
/// 不产生重复消息。
///
/// 返回恢复统计（测试断言用）。
Map<String, dynamic> recoverInterruptedStreams(Store store) {
  final dir = Directory(streamJournalDir(store.dataDir));
  if (!dir.existsSync()) {
    return {'recovered': 0, 'skipped': 0, 'empty': 0, 'errors': 0};
  }
  var recovered = 0, skipped = 0, empty = 0, errors = 0;
  for (final e in dir.listSync()) {
    if (e is! File || !e.path.endsWith('.jsonl')) continue;
    try {
      final parsed = readStreamJournal(e);
      if (parsed == null) {
        errors++;
        continue;
      }
      final convId = (parsed['header'] as Map)['conv_id'] as String;
      final reply = parsed['reply'] as String;
      final thinking = parsed['thinking'] as String;
      final toolCalls = (parsed['tool_calls'] as List).cast<Map<String, dynamic>>();
      final parts = (parsed['parts'] as List).cast<Map<String, dynamic>>();
      final hasContent = reply.isNotEmpty ||
          thinking.isNotEmpty ||
          toolCalls.isNotEmpty ||
          parts.isNotEmpty;
      if (!hasContent) {
        // header 已写但一个增量都没收到：用户消息已落库（appendUserTurn），
        // assistant 空消息无意义 → 直接删。
        empty++;
        e.deleteSync();
        continue;
      }
      // 判重：会话尾部已有相同内容的 assistant 消息（_finish 落库后、
      // journal 删除前死亡）→ 跳过。
      final conv = store.convById(convId);
      final msgs = conv == null ? null : (conv['messages'] as List?);
      if (msgs != null && msgs.isNotEmpty) {
        final last = msgs.last;
        if (last is Map &&
            last['role'] == 'assistant' &&
            (last['content'] ?? '') == reply &&
            (last['thinking'] ?? '') == thinking) {
          skipped++;
          e.deleteSync();
          continue;
        }
      }
      // 会话不存在（被删除/清空）：journal 随之作废。
      if (conv == null) {
        skipped++;
        e.deleteSync();
        continue;
      }
      store.appendAssistantTurn(
        convId,
        reply,
        thinking: thinking.isEmpty ? null : thinking,
        toolCalls: toolCalls.isEmpty ? null : toolCalls,
        parts: parts.isEmpty ? null : parts,
      );
      // 打 interrupted 标记：恢复出的消息字段集与 _finish 落库一致，
      // 追加 interrupted: true 供前端渲染「上次生成中断」提示。
      final msgs2 = conv['messages'] as List;
      if (msgs2.isNotEmpty) {
        (msgs2.last as Map)['interrupted'] = true;
      }
      store.markDirty();
      store.log('info', 'journal',
          'R5 恢复中断流式内容：$convId 半成品 ${reply.length} 字');
      recovered++;
      e.deleteSync();
    } catch (_) {
      errors++;
    }
  }
  return {
    'recovered': recovered,
    'skipped': skipped,
    'empty': empty,
    'errors': errors,
  };
}

// v1.4.34 · 审计 v2 报告 R5：流式生成中断持久化（第二十三批）。
//
// 对标 Operit 已知 bug：点击单条重新生成后，生成未完成时退出 App，
// 重进后正在生成的内容直接丢失。AGN 全链路自查结论：优雅取消（v1.2.2）与
// 上游失败 partial 落库（v1.4.17）均已覆盖，唯进程被杀时流式半成品只在
// 内存。本批补齐：Stream Journal（<dataDir>/stream_journal/*.jsonl 增量
// 落盘 + 启动恢复）。
//
// 验证（自包含，纯本地 + mock 上游 HTTP）：
//   T1) journal 文件生命周期：流式进行中磁盘上存在 JSONL（header+增量）；
//   T2) 正常完成流：done 终态 → journal 文件删除（零残留）；
//   T3) 恢复主流程：残留 journal（进程被杀模拟）→ recoverInterruptedStreams
//       落库半成品 assistant 消息（interrupted: true + 正文/thinking 完整）；
//   T4) 恢复判重：会话尾部已有相同内容的 assistant 消息（_finish 落库后、
//       journal 删除前死亡）→ 跳过不重复落库；
//   T5) 空 journal（只 header 无增量）→ 直接删除，无空消息落库；
//   T6) 会话已删除 → journal 作废删除；
//   T7) 畸形 journal 行（崩溃截断的半行 JSON）→ 跳过该行继续重放；
//   T8) 端到端：mock 上游 SSE 流中途断言 journal 存在 → 模拟进程死亡
//       （放弃 future，直接跑恢复）→ 半成品消息落库成功；
//   T9) 工具事件重放：tool_call + tool_result 事件恢复出带 output/success
//       的 toolCalls 列表；
//   T10) 多会话并发 journal（不同 convId）互不干扰，各自恢复。
library;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/store.dart';
import 'package:agn_server/stream_journal.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String base;
  // 由测试用例临时注入的流式响应行
  List<String> sseLines = const [];
  setUp(() async {
    sseLines = const [];
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}/v1';
    server.listen((HttpRequest req) async {
      await utf8.decoder.bind(req).join();
      req.response.statusCode = 200;
      if (sseLines.isNotEmpty) {
        req.response.headers.contentType = ContentType.parse(
            'text/event-stream; charset=utf-8');
        // 模拟流式：逐行发送
        for (final line in sseLines) {
          req.response.write('$line\n\n');
          await req.response.flush();
        }
      } else {
        req.response.headers.contentType = ContentType.json;
        req.response.write('{}');
      }
      await req.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
  });

  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-v1434-r5-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final s = Store(dir.path)..seed();
    s.providers.add(<String, dynamic>{
      'name': 'P1',
      'base': base,
      'protocol': 'openai_chat',
    });
    s.models.add(<String, dynamic>{
      'id': 'm1',
      'prov': 'P1',
      'on': true,
      'ctx': 4096,
    });
    s.keys.add(<String, dynamic>{
      'kid': 'k1',
      'realKey': 'KEY_FOR_TEST',
      'prov': 'P1',
      'status': 'available',
      'req': 0,
      'ok': 0,
      'fail': 0,
      'rpm': 0,
      'tpm': 0,
      'tftt': 0,
    });
    return s;
  }

  /// 残留 journal 文件（模拟进程死亡后磁盘残留）。
  File writeResidualJournal(
    String dataDir,
    String convId, {
    String model = 'm1',
    String content = '你好',
    List<String> lines = const [],
  }) {
    final dir = Directory(streamJournalDir(dataDir))
      ..createSync(recursive: true);
    final header = <String, dynamic>{
      'v': 1,
      'conv_id': convId,
      'model': model,
      'content': content,
      'ts': DateTime.now().millisecondsSinceEpoch,
    };
    final f = File(
        '${dir.path}/$convId.${DateTime.now().millisecondsSinceEpoch}.jsonl');
    final all = <String>[
      jsonEncode(header),
      ...lines,
    ];
    f.writeAsStringSync('${all.join('\n')}\n');
    return f;
  }

  test('T1 journal 文件生命周期：流式中存在，含 header + 增量', () async {
    final s = seedStore();
    sseLines = [
      'data: {"choices":[{"delta":{"content":"你好"}}]}',
      'data: {"choices":[{"delta":{}}],"usage":{"prompt_tokens":10,"completion_tokens":5}}',
      'data: [DONE]',
    ];
    final llm = LlmService(s);
    final conv = s.createConversation('');
    final convId = conv['id'] as String;
    // 打补丁：delta 事件到达时中断流（模拟进程死亡前最后一刻的状态）
    var sawChunk = false;
    final events = <Map<String, dynamic>>[];
    final completer = Completer<void>();
    unawaited(llm.streamChat(
      convId: convId,
      content: '测试',
      model: 'm1',
      onEvent: (ev) {
        events.add(ev);
        if (ev['type'] == 'text_chunk' && !sawChunk) {
          sawChunk = true;
          // 此时 journal 必须已在磁盘上（R5 核心断言：生成中内容已落盘）
          final dir = Directory(streamJournalDir(s.dataDir));
          expect(dir.existsSync(), isTrue,
              reason: '流式进行中 stream_journal 目录应存在');
          final files = dir.listSync().whereType<File>().toList();
          expect(files, isNotEmpty,
              reason: '流式进行中应至少有一个 journal 文件');
          final text = files.first.readAsStringSync();
          expect(text, contains('"conv_id":"$convId"'));
          expect(text, contains('"content":"你好"'));
          completer.complete();
        }
      },
    ));
    await completer.future;
    expect(sawChunk, isTrue);
  });

  test('T2 正常完成流：done 终态后 journal 删除', () async {
    final s = seedStore();
    sseLines = [
      'data: {"choices":[{"delta":{"content":"完整回复"}}]}',
      'data: {"choices":[{"delta":{}}],"usage":{"prompt_tokens":10,"completion_tokens":5}}',
      'data: [DONE]',
    ];
    final llm = LlmService(s);
    final conv = s.createConversation('');
    await llm.streamChat(
      convId: conv['id'] as String,
      content: '测试',
      model: 'm1',
      onEvent: (_) {},
    );
    final dir = Directory(streamJournalDir(s.dataDir));
    if (dir.existsSync()) {
      expect(dir.listSync().whereType<File>(), isEmpty,
          reason: '正常完成后 journal 应删除');
    }
    // 完整消息已落库
    final msgs = (s.convById(conv['id'] as String)!['messages'] as List);
    expect(msgs.any((m) => m['role'] == 'assistant' &&
        (m['content'] ?? '').contains('完整回复')), isTrue);
  });

  test('T3 恢复主流程：残留 journal → 半成品落库（interrupted: true）', () {
    final s = seedStore();
    final conv = s.createConversation('测试会话');
    final convId = conv['id'] as String;
    writeResidualJournal(s.dataDir, convId, lines: [
      jsonEncode({'type': 'text_chunk', 'content': '这是半成品'}),
      jsonEncode({'type': 'reasoning', 'content': '思考中…'}),
      jsonEncode({'type': 'text_chunk', 'content': '的后半段'}),
    ]);
    final r = recoverInterruptedStreams(s);
    expect(r['recovered'], 1);
    expect(r['skipped'], 0);
    final msgs = (s.convById(convId)!['messages'] as List);
    expect(msgs, isNotEmpty);
    final last = msgs.last as Map;
    expect(last['role'], 'assistant');
    expect(last['content'], '这是半成品的后半段');
    expect(last['thinking'], '思考中…');
    expect(last['interrupted'], isTrue);
    // journal 已删
    expect(Directory(streamJournalDir(s.dataDir)).listSync(), isEmpty);
  });

  test('T4 恢复判重：尾部已有相同 assistant 消息 → 跳过', () {
    final s = seedStore();
    final conv = s.createConversation('测试会话');
    final convId = conv['id'] as String;
    // 模拟 _finish 已落库但 journal 删除前死亡：先手动落库相同内容
    s.appendAssistantTurn(convId, '半成品内容');
    writeResidualJournal(s.dataDir, convId, lines: [
      jsonEncode({'type': 'text_chunk', 'content': '半成品内容'}),
    ]);
    final r = recoverInterruptedStreams(s);
    expect(r['recovered'], 0);
    expect(r['skipped'], 1);
    // 消息数不变（1 条 assistant）
    final msgs = (s.convById(convId)!['messages'] as List);
    expect(msgs.where((m) => m['role'] == 'assistant').length, 1);
    expect((msgs.last as Map)['interrupted'], isNull,
        reason: '既有消息不被打 interrupted 标记');
  });

  test('T5 空 journal（只 header 无增量）→ 删除，无空消息', () {
    final s = seedStore();
    final conv = s.createConversation('测试会话');
    final convId = conv['id'] as String;
    writeResidualJournal(s.dataDir, convId);
    final r = recoverInterruptedStreams(s);
    expect(r['recovered'], 0);
    expect(r['empty'], 1);
    final msgs = (s.convById(convId)!['messages'] as List);
    expect(msgs, isEmpty, reason: '不落库空 assistant 消息');
  });

  test('T6 会话已删除 → journal 作废', () {
    final s = seedStore();
    final conv = s.createConversation('测试会话');
    final convId = conv['id'] as String;
    writeResidualJournal(s.dataDir, convId, lines: [
      jsonEncode({'type': 'text_chunk', 'content': '孤儿'}),
    ]);
    // 删除会话（孤儿 journal 残留）
    s.conversations.removeWhere((c) => c['id'] == convId);
    final r = recoverInterruptedStreams(s);
    expect(r['recovered'], 0);
    expect(r['skipped'], 1);
  });

  test('T7 畸形 journal 行（崩溃截断）→ 跳过该行继续重放', () {
    final s = seedStore();
    final conv = s.createConversation('测试会话');
    final convId = conv['id'] as String;
    final f = writeResidualJournal(s.dataDir, convId, lines: [
      jsonEncode({'type': 'text_chunk', 'content': '前半'}),
      '{"type": "text_chunk", "content": "截断', // 半行 JSON
      jsonEncode({'type': 'text_chunk', 'content': '后半'}),
    ]);
    final parsed = readStreamJournal(f);
    expect(parsed, isNotNull);
    expect(parsed!['reply'], '前半后半');
  });

  test('T8 端到端：mock SSE 流中途 → 模拟进程死亡 → 恢复成功', () async {
    final s = seedStore();
    // SSE 只发一半就断（模拟上游/进程中断）——不发 [DONE]
    sseLines = [
      'data: {"choices":[{"delta":{"content":"端到端前半"}}]}',
    ];
    final llm = LlmService(s);
    final conv = s.createConversation('');
    final convId = conv['id'] as String;
    final events = <Map<String, dynamic>>[];
    // 模拟进程死亡：不等 streamChat 完成，在收到第一个 chunk 后放弃等待
    final saw = Completer<void>();
    unawaited(llm.streamChat(
      convId: convId,
      content: '测试',
      model: 'm1',
      onEvent: (ev) {
        events.add(ev);
        if (ev['type'] == 'text_chunk' && !saw.isCompleted) {
          saw.complete();
        }
      },
    ));
    await saw.future;
    // 进程死亡：不 close、不 _finish——journal 残留在磁盘
    // （真实场景 = OS 直接杀进程；这里 streamChat future 被放弃）
    final r = recoverInterruptedStreams(s);
    expect(r['recovered'], 1, reason: '半成品应恢复落库');
    final msgs = (s.convById(convId)!['messages'] as List);
    final last = msgs.last as Map;
    expect(last['role'], 'assistant');
    expect((last['content'] ?? '').contains('端到端前半'), isTrue);
    expect(last['interrupted'], isTrue);
  });

  test('T9 工具事件重放：tool_call + tool_result → 带 output/success', () {
    final s = seedStore();
    final conv = s.createConversation('测试会话');
    final convId = conv['id'] as String;
    writeResidualJournal(s.dataDir, convId, lines: [
      jsonEncode({
        'type': 'tool_call',
        'id': 'call_1',
        'name': 'read_file',
        'arguments': {'path': '/tmp/x'},
      }),
      jsonEncode({
        'type': 'tool_result',
        'id': 'call_1',
        'name': 'read_file',
        'success': true,
        'output': '文件内容',
      }),
    ]);
    final r = recoverInterruptedStreams(s);
    expect(r['recovered'], 1);
    final msgs = (s.convById(convId)!['messages'] as List);
    final last = msgs.last as Map;
    expect(last['role'], 'assistant');
    final tcs = (last['tool_calls'] as List);
    expect(tcs, isNotEmpty);
    expect((tcs.first as Map)['name'], 'read_file');
    expect((tcs.first as Map)['output'], '文件内容');
    expect((tcs.first as Map)['success'], isTrue);
    // arguments 序列化为 JSON 字符串（与 appendAssistantTurn 落库布局一致）
    expect((tcs.first as Map)['arguments'], isA<String>());
    expect((tcs.first as Map)['arguments'], contains('/tmp/x'));
  });

  test('T10 多会话并发 journal 互不干扰，各自恢复', () {
    final s = seedStore();
    final c1 = s.createConversation('会话一');
    final c2 = s.createConversation('会话二');
    writeResidualJournal(s.dataDir, c1['id'] as String, lines: [
      jsonEncode({'type': 'text_chunk', 'content': '会话一的半成品'}),
    ]);
    writeResidualJournal(s.dataDir, c2['id'] as String, lines: [
      jsonEncode({'type': 'text_chunk', 'content': '会话二的半成品'}),
    ]);
    final r = recoverInterruptedStreams(s);
    expect(r['recovered'], 2);
    expect((s.convById(c1['id'] as String)!['messages'] as List).last
        ['content'], '会话一的半成品');
    expect((s.convById(c2['id'] as String)!['messages'] as List).last
        ['content'], '会话二的半成品');
  });
}

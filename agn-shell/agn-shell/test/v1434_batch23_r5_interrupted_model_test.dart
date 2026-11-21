// v1.4.34 · 审计 v2 报告 R5 前端消费：interrupted 标记（第二十三批）。
//
// 验证：
//   M1) ChatMessage.fromJson 解析 interrupted: true；缺失时默认 false；
//   M2) toPersistJson 往返：interrupted 保留（分支归档/编辑重发不丢提示）；
//   M3) copyWith 保留 interrupted；
//   M4) 纯函数级：后端恢复消息的 JSON 形态可无损解析（字段超集兼容）。
library;
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/models/agn_models.dart';

void main() {
  test('M1 fromJson 解析 interrupted；缺失默认 false', () {
    final m1 = ChatMessage.fromJson(const {
      'id': 'a1',
      'role': 'assistant',
      'content': '半成品',
      'interrupted': true,
    });
    expect(m1.interrupted, isTrue);
    final m2 = ChatMessage.fromJson(const {
      'id': 'a2',
      'role': 'assistant',
      'content': '完整',
    });
    expect(m2.interrupted, isFalse);
    // 畸形值容错：非 true 一律视为 false
    final m3 = ChatMessage.fromJson(const {
      'id': 'a3',
      'role': 'assistant',
      'content': 'x',
      'interrupted': 'yes',
    });
    expect(m3.interrupted, isFalse);
  });

  test('M2 toPersistJson 往返保留 interrupted', () {
    final m = ChatMessage.fromJson(const {
      'id': 'a1',
      'role': 'assistant',
      'content': '半成品',
      'interrupted': true,
    });
    final out = m.toPersistJson();
    expect(out['interrupted'], isTrue);
    // 正常消息不落 interrupted 键（零字段污染）
    final m2 = ChatMessage.fromJson(const {
      'id': 'a2',
      'role': 'assistant',
      'content': '完整',
    });
    expect(m2.toPersistJson().containsKey('interrupted'), isFalse);
  });

  test('M3 copyWith 保留 interrupted', () {
    final m = ChatMessage.fromJson(const {
      'id': 'a1',
      'role': 'assistant',
      'content': '半成品',
      'interrupted': true,
    });
    final m2 = m.copyWith(id: 'a1-new');
    expect(m2.interrupted, isTrue);
    expect(m2.id, 'a1-new');
  });

  test('M4 后端恢复消息 JSON 形态可无损解析（字段超集兼容）', () {
    // 后端 recoverInterruptedStreams 落库的消息形态（appendAssistantTurn
    // 字段布局 + interrupted: true），前端 fromJson 不抛异常、标记正确
    final backendJson = <String, dynamic>{
      'id': 'm1732100000000',
      'role': 'assistant',
      'content': '恢复的半成品内容',
      'thinking': '思考片段',
      'tool_calls': [
        {
          'id': 'call_1',
          'name': 'read_file',
          'arguments': '{"path":"/tmp/x"}',
          'output': '文件内容',
          'success': true,
        }
      ],
      'parts': [
        {'kind': 'tool', 'call': {'id': 'call_1', 'name': 'read_file'}},
        {'kind': 'text', 'text': '恢复的半成品内容'},
      ],
      'interrupted': true,
      'timestamp': '2026-11-21T18:00:00.000Z',
    };
    final m = ChatMessage.fromJson(backendJson);
    expect(m.interrupted, isTrue);
    expect(m.content, '恢复的半成品内容');
    expect(m.thinking, '思考片段');
    expect(m.toolCalls, isNotNull);
    expect(m.toolCalls!.first.name, 'read_file');
    expect(m.parts, isNotNull);
    expect(m.parts!.first['kind'], 'tool');
  });
}
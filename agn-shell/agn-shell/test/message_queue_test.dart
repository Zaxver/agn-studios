// v1.4.34 · 审计 L6（第四十批）：消息队列离线排队前端测试。
//
// 覆盖：
// Q1) enqueue/size/isEmpty 基础；
// Q2) drain 全成功清空；
// Q3) drain 首条失败保留队列（FIFO 保序）；
// Q4) clear；
// Q5) JSON 序列化 roundtrip（toJson/fromJson）；
// Q6) 边界：空队列 drain、重复入队、canSend 拦截。
library;
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/message_queue.dart';

void main() {
  test('Q1 enqueue/size/isEmpty', () {
    final q = MessageQueueService();
    expect(q.isEmpty, isTrue);
    expect(q.size, 0);
    q.enqueue('c1', 'hello');
    q.enqueue(null, 'world');
    expect(q.size, 2);
    expect(q.isEmpty, isFalse);
    expect(q.snapshot().first.content, 'hello');
    expect(q.snapshot().last.conversationId, isNull);
  });

  test('Q2 drain 全成功清空', () async {
    final sent = <String>[];
    final q = MessageQueueService(
      send: (conv, content) async {
        sent.add(content);
        return true;
      },
    );
    q.enqueue('c1', 'm1');
    q.enqueue('c1', 'm2');
    q.enqueue('c1', 'm3');
    final n = await q.drain();
    expect(n, 3);
    expect(q.isEmpty, isTrue);
    expect(sent, ['m1', 'm2', 'm3']); // FIFO 保序
  });

  test('Q3 drain 首条失败保留队列（FIFO 保序）', () async {
    final attempts = <String>[];
    final q = MessageQueueService(
      send: (conv, content) async {
        attempts.add(content);
        return false; // 全失败
      },
    );
    q.enqueue('c1', 'first');
    q.enqueue('c1', 'second');
    final n = await q.drain();
    expect(n, 0);
    expect(q.size, 2); // 全保留
    expect(attempts, ['first']); // 只试了队首，未乱序
  });

  test('Q3b drain 部分成功：成功条目出队，失败即停', () async {
    var call = 0;
    final q = MessageQueueService(
      send: (conv, content) async {
        call++;
        return call < 3; // 前 2 条成功，第 3 条起失败
      },
    );
    q.enqueue('c1', 'a');
    q.enqueue('c1', 'b');
    q.enqueue('c1', 'c');
    q.enqueue('c1', 'd');
    final n = await q.drain();
    expect(n, 2);
    expect(q.size, 2);
    expect(q.snapshot().map((m) => m.content), ['c', 'd']);
  });

  test('Q4 clear', () {
    final q = MessageQueueService();
    q.enqueue('c1', 'x');
    q.enqueue('c1', 'y');
    q.clear();
    expect(q.isEmpty, isTrue);
  });

  test('Q5 JSON roundtrip（持久化扩展位验证）', () {
    final m = QueuedMessage(
      id: 'q123',
      conversationId: 'conv-9',
      content: 'persisted',
      queuedAt: DateTime(2026, 1, 2, 3, 4, 5),
    );
    final j = m.toJson();
    expect(j['id'], 'q123');
    expect(j['conversation_id'], 'conv-9');
    final back = QueuedMessage.fromJson(Map<String, dynamic>.from(j));
    expect(back.id, m.id);
    expect(back.conversationId, m.conversationId);
    expect(back.content, m.content);
    expect(back.queuedAt, m.queuedAt);
  });

  test('Q6 边界：空队列 drain / 重复入队 / canSend 拦截', () async {
    // 空队列 drain
    final empty = MessageQueueService(send: (c, x) async => true);
    expect(await empty.drain(), 0);
    // 重复入队（同内容两条都保留）
    final q = MessageQueueService();
    q.enqueue('c1', 'dup');
    q.enqueue('c1', 'dup');
    expect(q.size, 2);
    // canSend 拦截
    var tried = 0;
    final blocked = MessageQueueService(
      send: (c, x) async {
        tried++;
        return true;
      },
      canSend: () => false,
    );
    blocked.enqueue('c1', 'x');
    expect(await blocked.drain(), 0);
    expect(tried, 0); // 未尝试发送
    expect(blocked.size, 1); // 保留
  });
}
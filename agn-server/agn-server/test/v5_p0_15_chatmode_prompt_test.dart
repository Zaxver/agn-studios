// v5 审计 P0-15：chat 模式行为约束注入回归。
// 此前 chat 与 code 仅差前端渲染层（「换皮」），LLM 侧行为完全一致。
// 修复：buildSystem 在 convId 命中 chat 模式会话时注入行为约束段。
//
// 验证：
//  T1) chat 模式会话 → buildSystem 输出含【会话模式：chat】；
//  T2) code（默认）与 dual 会话 → 不含该段（严格 no-op 零回归）；
//  T3) convId 为 null / 空串 / 不存在 → 不含该段；
//  T4) mode 键只落在 meta（顶层无镜像）时同样生效（readConversationMeta
//      meta 优先 / 顶层兼容双通道）。
library;

import 'dart:io';
import 'package:agn_server/llm.dart' show LlmService;
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  late LlmService llm;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v5-p015-');
    store = Store(tmp.path)..seed();
    llm = LlmService(store);
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  String sys(String? convId) => llm.buildSystem(convId: convId);

  test('T1: chat 模式会话注入行为约束', () {
    store.createConversation('p015-chat');
    final id = (store.conversations.first['id'] ?? '').toString();
    store.conversations.first['meta'] = <String, dynamic>{'mode': 'chat'};
    expect(sys(id).contains('【会话模式：chat】'), isTrue);
  });

  test('T2a: code（默认）不注入', () {
    store.createConversation('p015-code');
    final id = (store.conversations.first['id'] ?? '').toString();
    expect(sys(id).contains('【会话模式：chat】'), isFalse);
  });

  test('T2b: dual 不注入', () {
    store.createConversation('p015-dual');
    final id = (store.conversations.first['id'] ?? '').toString();
    store.conversations.first['meta'] = <String, dynamic>{'mode': 'dual'};
    expect(sys(id).contains('【会话模式：chat】'), isFalse);
  });

  test('T3: convId null / 空 / 不存在一律不注入', () {
    store.createConversation('p015-none');
    store.conversations.first['meta'] = <String, dynamic>{'mode': 'chat'};
    expect(sys(null).contains('【会话模式：chat】'), isFalse);
    expect(sys('').contains('【会话模式：chat】'), isFalse);
    expect(sys('no-such-conv').contains('【会话模式：chat】'), isFalse);
  });

  test('T4: meta-only（顶层无镜像）同样生效', () {
    store.createConversation('p015-metaonly');
    final id = (store.conversations.first['id'] ?? '').toString();
    final conv = store.conversations.first;
    conv.remove('mode'); // 确保顶层无镜像，仅 meta 通道
    conv['meta'] = <String, dynamic>{'mode': 'chat'};
    expect(sys(id).contains('【会话模式：chat】'), isTrue);
  });
}
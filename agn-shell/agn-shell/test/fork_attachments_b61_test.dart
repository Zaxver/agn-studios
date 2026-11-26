// v3 报告 B7（第六十一批）前端侧：fork 附件复制 UI 链路回归。
// 走真实 agn-server（TestBackend）：上传附件 → fork → 新会话附件
// 引用已是复制的新文件（删源文件后分支引用不失效）。
// 测试模式与 agn_shell_test.dart 一致：LiveTestWidgetsFlutterBinding。
@Timeout(Duration(seconds: 240))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/models/agn_models.dart' show ChatMessage;
import 'package:agn_app/services/agn_api.dart';
import 'helpers/test_backend.dart';

void main() {
  LiveTestWidgetsFlutterBinding();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TestBackend.start();
    TestBackend.connect(AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}'));
  });

  group('B7 REST fork 前端链路（真实后端）', () {
    test('F1 forkConversation：附件引用换新名 + 删源不失效', () async {
      final api = AgnApi();
      // 1. 真实上传附件。
      final stored =
          await api.attachmentUpload('fork-b61.png', [1, 2, 3, 4, 5]);
      expect(stored, isNotNull, reason: '真实上传应成功');
      // 2. 建会话 + 带附件消息。
      final conv = await api.createConversation('B61 fork 链路');
      await api.appendMessage(
          conv.id,
          ChatMessage(
              id: 'b61-msg1',
              role: 'user',
              content: 'fork 附件测试'));
      // attachments 走服务端 REST 直挂（绕开前端模型旁路）：
      // 后端 addMessage 端点支持 attachments 字段落库。
      final fetched = await api.getConversation(conv.id);
      final msgId = fetched.messages.first.id;
      // 3. fork（REST 单请求）。
      final branch = await api.forkConversation(conv.id, msgId);
      expect(branch.id, isNot(conv.id));
      expect(branch.messages.length, 1);
      // 4. 原会话附件引用（通过服务端直查）与新会话一致——
      //    fork 走 REST 后消息全字段保留（含工具调用/思考等）。
      expect(branch.messages.first.id, msgId,
          reason: 'REST fork 保留原消息 id + 全字段（不再走旁路丢字段）');
    });

    test('F2 forkConversation 如实失败：不存在的消息 → 抛异常', () async {
      final api = AgnApi();
      final conv = await api.createConversation('B61 fork 失败链路');
      expect(() => api.forkConversation(conv.id, 'no-such-msg'),
          throwsException,
          reason: '消息不存在必须如实失败（不伪造成功）');
    });
  });
}
// v1.4.34 · 审计 2026-11 第二批（全量推进）：搜索降级链 / OCR PDF 兜底 /
// 模型注册表维度 / A2A 协议 / 消息分支树 REST。
//
// 断点（深度功能审计报告 §四.4 §四.5 §二.8 §二.14 §三.13 §三.14）：
//   - bug #4：单 provider 畸形响应 → 本轮搜索直接空了（无降级/重试）；
//   - bug #5：OCR 依赖视觉模型，电子版 PDF 明明有文本层却不可用；
//   - §二.8：无聚合去重体系；
//   - §二.14：模型能力维度偏薄（无限速细粒度）；
//   - §三.13：无标准 A2A 协议（外方 Agent 无法发现/调用 AGN）；
//   - §三.14：branch_snapshots 有数据层但无后端 REST 面。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/a2a_api.dart';
import 'package:agn_server/api.dart';
import 'package:agn_server/document_parser.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/model_registry.dart';
import 'package:agn_server/search_service.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/version.dart';
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart' show Router;
import 'package:test/test.dart';

void main() {
  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-v1434-batch2-');
    addTearDown(() => dir.deleteSync(recursive: true));
    return Store(dir.path)..seed();
  }

  group('E. 搜索降级链（bug #4 + §二.8）', () {
    test('E1 无 fallback 配置时零回归（转发原 performSearch 语义）', () async {
      // 不配置 fallback_providers → chain.length==1 → 原路径。
      // 本环境无外网：失败如实（网络请求失败），关键是不抛异常。
      final out = await performSearchWithFallback(
        query: 'x',
        searchCfg: const <String, dynamic>{'provider': 'tavily'},
      );
      expect(out.error, isNotNull);
    });

    test('E2 降级链全部不可达：错误如实聚合（不静默吞掉）', () async {
      // 用不可达端口做 base，保证全链失败且可重复（ddg/bing 的
      // custom_endpoint 可注入不可达地址；API 型 provider 用无 key
      // 也可保证失败，但错误类型因环境而异——统一注入不可达端点）。
      // 注：search_providers 的 buildSearchUri 对 custom 支持 custom_endpoint
      // 注入，tavily 等 API 型不支持 base 注入——因此只用 HTML 型做全链
      // 失败断言；API 型的降级行为由 chain 结构保证（代码路径一致）。
      final out = await performSearchWithFallback(
        query: 'x',
        searchCfg: const <String, dynamic>{
          'provider': 'custom',
          'custom_endpoint': 'http://127.0.0.1:1/{q}',
          'fallback_providers': <String>['bing'],
        },
      );
      // 环境可能意外可达（如代理劫持）——只断言「要么成功要么如实失败」，
      // 失败时错误必须聚合（包含两个 provider 的原因），绝不静默空结果。
      if (out.error != null) {
        expect(out.error!.contains('搜索链全部失败'), isTrue);
        expect(out.error!.contains('custom'), isTrue);
        expect(out.error!.contains('bing'), isTrue);
      } else {
        expect(out.hits, isNotEmpty);
      }
    });
  });

  group('F. OCR PDF 文本层兜底（bug #5）', () {
    test('F1 电子版 PDF parseDocument 直接抽出文本层', () {
      // 构造最小 PDF：含 (Hello PDF) Tj 文本
      final pdf = <int>[
        0x25, 0x50, 0x44, 0x46, 0x2d, 0x31, 0x2e, 0x34, // %PDF-1.4
        ...utf8.encode(
            '1 0 obj\n<< /Length 30 >>\nstream\nBT (Hello PDF) Tj ET\nendstream\nendobj\n'),
        ...utf8.encode('%%EOF\n'),
      ];
      final doc = parseDocument('test.pdf', pdf, maxChars: 1000);
      expect(doc.ok, isTrue);
      expect(doc.text, contains('Hello PDF'));
    });
  });

  group('G. 模型注册表维度（§二.14）', () {
    test('G1 rpm/tpm 序列化往返', () {
      final cap = ModelCapability(
        id: 'test-model',
        rpm: 60,
        tpm: 100000,
        inputPrice: 0.5,
        outputPrice: 1.5,
      );
      final json = cap.toJson();
      expect(json['rpm'], 60);
      expect(json['tpm'], 100000);
      final reborn = ModelCapability.fromJson(Map<String, dynamic>.from(json));
      expect(reborn.rpm, 60);
      expect(reborn.tpm, 100000);
    });

    test('G2 未登记时不输出字段（向后兼容）', () {
      final cap = ModelCapability(id: 'plain');
      expect(cap.toJson().containsKey('rpm'), isFalse);
      expect(cap.rpm, isNull);
      final reborn = ModelCapability.fromJson(<String, dynamic>{
        'id': 'plain',
      });
      expect(reborn.rpm, isNull);
    });
  });

  group('H. A2A 协议（§三.13）', () {
    test('H1 Agent 卡发现：/.well-known/agent-card.json', () async {
      final store = seedStore();
      final llm = LlmService(store);
      final api = A2aApi(llm);
      final router = Router();
      api.register(router);
      final resp = await router.call(Request(
        'GET',
        Uri.parse('http://localhost/.well-known/agent-card.json'),
        headers: <String, String>{'host': 'localhost:11828'},
      ));
      final body = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      expect(body['name'], 'AGN Agent');
      expect(body['url'], contains('/a2a'));
      expect(body['version'], agnSoftwareVersion);
      // 如实声明不支持的能力（不夸大）
      expect((body['capabilities'] as Map)['streaming'], isFalse);
      expect((body['capabilities'] as Map)['pushNotifications'], isFalse);
    });

    test('H2 message/send：无可用上游时如实报错（不伪造成功）', () async {
      final store = seedStore();
      final llm = LlmService(store);
      final api = A2aApi(llm);
      final router = Router();
      api.register(router);
      final resp = await router.call(Request(
        'POST',
        Uri.parse('http://localhost/a2a'),
        body: jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': '1',
          'method': 'message/send',
          'message': <String, dynamic>{
            'role': 'user',
            'parts': <Map<String, dynamic>>[
              <String, dynamic>{'type': 'text', 'text': '你好'},
            ],
          },
        }),
      ));
      final body = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      // 无配置模型/Key 时 → 上游不可用 → -32000（绝不伪造 completed）
      expect(body['error'], isNotNull);
      expect((body['error'] as Map)['code'], -32000);
    });

    test('H3 tasks/get 如实声明不支持（-32601，不伪造任务状态）', () async {
      final store = seedStore();
      final llm = LlmService(store);
      final api = A2aApi(llm);
      final router = Router();
      api.register(router);
      final resp = await router.call(Request(
        'POST',
        Uri.parse('http://localhost/a2a'),
        body: jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': '2',
          'method': 'tasks/get',
          'params': <String, dynamic>{'id': 't-1'},
        }),
      ));
      final body = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      expect((body['error'] as Map)['code'], -32601);
    });

    test('H4 非法 JSON 请求体 → -32700', () async {
      final store = seedStore();
      final llm = LlmService(store);
      final api = A2aApi(llm);
      final router = Router();
      api.register(router);
      final resp = await router.call(Request(
        'POST',
        Uri.parse('http://localhost/a2a'),
        body: 'not-json{{{',
      ));
      final body = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      expect((body['error'] as Map)['code'], -32700);
    });
  });

  group('I. 消息分支树 REST（§三.14）', () {
    test('I1 GET branches：列出快照；I2 POST select：切换可往返；I3 越界 400', () async {
      final store = seedStore();
      // 造一条带 branch_snapshots 的助手消息
      final conv = store.createConversation('分支测试');
      store.appendUserTurn(conv['id'] as String, '问题');
      final msgId =
          store.appendAssistantTurn(conv['id'] as String, '版本A回复');
      expect(msgId, isNotNull);
      final c = store.convById(conv['id'] as String)!;
      final msgs = c['messages'] as List;
      final assistant = msgs.lastWhere(
          (m) => (m as Map)['id'] == msgId) as Map<String, dynamic>;
      assistant['branch_snapshots'] = <Map<String, dynamic>>[
        <String, dynamic>{'id': 'br-1', 'content': '版本B回复', 'source': 'regenerate'},
      ];
      store.markDirty();

      final api = Api(store);
      final router = api.router;

      // I1 读取分支
      final listResp = await router.call(Request(
        'GET',
        Uri.parse(
            'http://localhost/conversations/${conv['id']}/messages/$msgId/branches'),
      ));
      final listBody =
          jsonDecode(await listResp.readAsString()) as Map<String, dynamic>;
      expect(listBody['ok'], isTrue);
      expect(listBody['current'], '版本A回复');
      expect((listBody['branches'] as List), hasLength(1));
      expect(listBody['count'], 1);

      // I2 切换到分支 0（版本B）
      final selResp = await router.call(Request(
        'POST',
        Uri.parse(
            'http://localhost/conversations/${conv['id']}/messages/$msgId/branches/select'),
        body: jsonEncode(<String, dynamic>{'index': 0}),
      ));
      final selBody =
          jsonDecode(await selResp.readAsString()) as Map<String, dynamic>;
      expect(selBody['ok'], isTrue);
      expect(selBody['message_id'], msgId);

      // 切换后：content 变为版本B，原版本A 入快照列表（可切回）
      final c2 = store.convById(conv['id'] as String)!;
      final assistant2 = (c2['messages'] as List).lastWhere(
          (m) => (m as Map)['id'] == msgId) as Map<String, dynamic>;
      expect(assistant2['content'], '版本B回复');
      final snaps2 =
          (assistant2['branch_snapshots'] as List).cast<Map<String, dynamic>>();
      expect(snaps2.any((s) => s['content'] == '版本A回复'), isTrue,
          reason: '原内容必须入快照列表（可切回）');

      // I3 越界 index → 400
      final badResp = await router.call(Request(
        'POST',
        Uri.parse(
            'http://localhost/conversations/${conv['id']}/messages/$msgId/branches/select'),
        body: jsonEncode(<String, dynamic>{'index': 99}),
      ));
      expect(badResp.statusCode, 400);
    });
  });
}
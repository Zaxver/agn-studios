/// v1.4.23：主 agent 接线回归 —— McpRegistry REST 端点 + llm 动态工具注入 +
/// 生命周期（init / dispose）。与子 agent 的 v1423_mcp_test.dart（协议/传输层）
/// 互补：这里验证「接线层」，不重测 JSON-RPC 传输。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/llm.dart' show mcpDynamicTools, mcpToolInvoker;
import 'package:agn_server/mcp_api.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

shelf.Request req(String method, String path, [Object? body]) => shelf.Request(
      method,
      Uri.parse('http://localhost$path'),
      body: body == null ? null : jsonEncode(body),
    );

Future<Map<String, dynamic>> jsonBody(FutureOr<shelf.Response> r) async {
  final res = await r;
  return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
}

void main() {
  late Directory dir;
  late Store store;
  late McpRegistry reg;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('agn-v1423-wiring-');
    store = Store(dir.path)..seed();
    // 契约：defaultConfig 不预置 mcp / search 段（缺省由 llm 兜底）
    expect(store.config.containsKey('mcp'), isFalse);
    reg = McpRegistry(store);
  });

  tearDown(() async {
    await reg.dispose();
    dir.deleteSync(recursive: true);
  });

  group('McpRegistry 接线', () {
    test('init 注入 llm 调用回调，空 server 时 schema 为空', () async {
      await reg.init();
      expect(mcpToolInvoker, isNotNull, reason: 'init 后必须注入调用回调');
      expect(mcpDynamicTools, isEmpty, reason: '无 server 时不应产生动态工具');
      expect(reg.toolCount, 0);
    });

    test('GET /servers 返回空列表 + tool_count', () async {
      await reg.init();
      final res = reg.listServers(req('GET', '/api/mcp/servers'));
      expect(res.statusCode, 200);
      final body = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(body['servers'], isEmpty);
      expect(body['tool_count'], 0);
    });

    test('GET /tools 返回空工具集', () async {
      await reg.init();
      final res = reg.listTools(req('GET', '/api/mcp/tools'));
      final body = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(body['tools'], isEmpty);
      expect(body['count'], 0);
    });

    test('POST /servers 参数校验：空 name 400 / 非法 transport 502 / 坏 JSON 400',
        () async {
      await reg.init();
      final empty = await reg.addServer(req('POST', '/api/mcp/servers',
          {'name': '', 'transport': 'stdio'}));
      expect(empty.statusCode, 400);

      final badTransport = await reg.addServer(req('POST', '/api/mcp/servers',
          {'name': 'x', 'transport': 'grpc'}));
      expect(badTransport.statusCode, 502);
      final b = await jsonBody(Future.value(badTransport));
      expect(b['error'], contains('stdio'));

      final badJson = await reg.addServer(shelf.Request(
          'POST', Uri.parse('http://localhost/api/mcp/servers'),
          body: '{not json'));
      expect(badJson.statusCode, 400);
    });

    test('POST /call 空 name 400；未知名返回 success:false 而非抛异常', () async {
      await reg.init();
      final empty = await reg.callTool(req('POST', '/api/mcp/call', {}));
      expect(empty.statusCode, 400);

      final unknown = await reg.callTool(req(
          'POST', '/api/mcp/call', {'name': 'mcp_none__ghost', 'arguments': {}}));
      expect(unknown.statusCode, 200);
      final b = await jsonBody(Future.value(unknown));
      expect(b['success'], isFalse);
      expect(b['output'].toString(), isNotEmpty);
    });

    test('removeServer 幂等：删不存在的 server 不报错且持久化空配置', () async {
      await reg.init();
      final res = await reg.removeServer(
          req('DELETE', '/api/mcp/servers/nope'), 'nope');
      expect(res.statusCode, 200);
      expect(reg.toolCount, 0);
      // 配置落盘后 config.mcp.servers 为空列表
      expect(store.config['mcp'], isA<Map>());
      expect((store.config['mcp'] as Map)['servers'], isEmpty);
    });

    test('dispose 注销 llm 注入（防服务停后残留回调）', () async {
      await reg.init();
      expect(mcpToolInvoker, isNotNull);
      await reg.dispose();
      expect(mcpToolInvoker, isNull);
      expect(mcpDynamicTools, isEmpty);
      // tearDown 会再 dispose 一次：McpManager.dispose 幂等，不应抛
    });

    test('配置恢复：config.mcp.servers 有无效项时 init 跳过且不崩溃', () async {
      store.config['mcp'] = {
        'servers': [
          {'name': 'broken', 'transport': 'stdio', 'command': ''},
        ],
      };
      await reg.init(); // 不应抛；失败只记 warn
      expect(reg.toolCount, 0);
      expect(mcpToolInvoker, isNotNull, reason: '恢复失败也必须完成注入');
    });
  });
}

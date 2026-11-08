// v1.4.23 / Agent D 回归：MCP 客户端（JSON-RPC 2.0 / stdio / SSE）。
// 覆盖：协议编解码、id 匹配、error 处理、tools/list→schema、多 server 路由、
//       dispose 清理、超时/断线。stdio/SSE 均用本地假 server 做真实报文 e2e。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/mcp_client.dart';
import 'package:agn_server/mcp_protocol.dart';
import 'package:agn_server/mcp_transport.dart';
import 'package:test/test.dart';

/// 极小 stdio JSON-RPC echo server：读 stdin 行、回 stdout 行。
/// 故意不含任何 '$'，方便作为字符串常量嵌入；argv[0] 作为 tag 区分多 server。
/// 支持 initialize / tools/list / tools/call(echo,add,boom)，
/// 'hang' 故意不回（测超时/断线），notification（无 id）不回。
const String _echoServerSource = r'''
import 'dart:convert';
import 'dart:io';

void main(List<String> argv) {
  final tag = argv.isNotEmpty ? argv[0] : 'srv';
  final tools = <Map<String, dynamic>>[
    {
      'name': 'echo',
      'description': '回显文本',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'text': {'type': 'string', 'description': '要回显的文本'}
        },
        'required': ['text']
      }
    },
    {
      'name': 'add',
      'description': '两数相加',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'a': {'type': 'number'},
          'b': {'type': 'number'}
        },
        'required': ['a', 'b']
      }
    },
    {
      'name': 'boom',
      'description': '总是返回 JSON-RPC error',
      'inputSchema': {'type': 'object', 'properties': {}}
    },
  ];

  stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) async {
    if (line.trim().isEmpty) return;
    Map<String, dynamic> req;
    try {
      req = jsonDecode(line) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final id = req['id'];
    final method = req['method'];
    if (method == 'hang') return;
    if (id == null) return;
    dynamic result;
    if (method == 'initialize') {
      result = {
        'protocolVersion': '2024-11-05',
        'capabilities': {'tools': {}},
        'serverInfo': {'name': 'echo-' + tag, 'version': '1.0'}
      };
    } else if (method == 'tools/list') {
      result = {'tools': tools};
    } else if (method == 'tools/call') {
      final p = req['params'] as Map<String, dynamic>;
      final name = p['name'];
      final a = (p['arguments'] ?? {}) as Map<String, dynamic>;
      if (name == 'boom') {
        stdout.writeln(jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'error': {'code': -32000, 'message': 'boom: 故意失败'}
        }));
        await stdout.flush();
        return;
      }
      String text;
      if (name == 'echo') {
        text = 'ECHO[' + tag + ']:' + (a['text'] ?? '').toString();
      } else if (name == 'add') {
        text = 'SUM:' + ((a['a'] as num) + (a['b'] as num)).toString();
      } else {
        text = 'UNKNOWN';
      }
      result = {
        'content': [
          {'type': 'text', 'text': text}
        ],
        'isError': false
      };
    } else {
      result = <String, dynamic>{};
    }
    stdout.writeln(jsonEncode({
      'jsonrpc': '2.0',
      'id': id,
      'result': result
    }));
    await stdout.flush();
  });
}
''';

/// 本地 HttpServer 用的 SSE 响应构造器（经典 MCP HTTP+SSE）。
Map<String, dynamic> _sseReply(Map<String, dynamic> m) {
  final id = m['id'];
  dynamic result;
  switch (m['method']) {
    case 'initialize':
      result = {
        'protocolVersion': '2024-11-05',
        'capabilities': {'tools': {}},
        'serverInfo': {'name': 'sse-echo', 'version': '1.0'}
      };
      break;
    case 'tools/list':
      result = {
        'tools': [
          {
            'name': 'ping',
            'description': 'SSE 连通性测试',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'msg': {'type': 'string'}
              },
              'required': ['msg']
            }
          }
        ]
      };
      break;
    case 'tools/call':
      final p = m['params'] as Map<String, dynamic>;
      final a = (p['arguments'] ?? {}) as Map<String, dynamic>;
      result = {
        'content': [
          {'type': 'text', 'text': 'PONG:' + (a['msg'] ?? '').toString()}
        ],
        'isError': false
      };
      break;
    default:
      result = <String, dynamic>{};
  }
  return {'jsonrpc': '2.0', 'id': id, 'result': result};
}

void main() {
  late Directory tmp;
  late String echoScript;
  final managers = <McpManager>[];
  final transports = <McpTransport>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn_v1423_mcp_');
    echoScript = '${tmp.path}/echo_server.dart';
    File(echoScript).writeAsStringSync(_echoServerSource);
  });

  tearDown(() async {
    for (final t in transports) {
      try {
        await t.close();
      } catch (_) {}
    }
    transports.clear();
    for (final m in managers) {
      try {
        await m.dispose();
      } catch (_) {}
    }
    managers.clear();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  McpServerConfig stdioCfg(String name, String tag) => McpServerConfig(
        name: name,
        transport: 'stdio',
        command: Platform.resolvedExecutable,
        args: [echoScript, tag],
      );

  McpManager newManager({Duration? timeout}) {
    final m = timeout == null ? McpManager() : McpManager(timeout: timeout);
    managers.add(m);
    return m;
  }

  // ================= 协议编解码 =================
  group('协议编解码 mcp_protocol.dart', () {
    test('request / notification / response / errorResponse 报文形状', () {
      final r = McpProtocol.request(7, 'tools/list', params: {'cursor': 'x'});
      expect(r['jsonrpc'], '2.0');
      expect(r['id'], 7);
      expect(r['method'], 'tools/list');
      expect(r['params'], {'cursor': 'x'});

      final n = McpProtocol.notification('notifications/initialized');
      expect(n.containsKey('id'), isFalse);
      expect(n['method'], 'notifications/initialized');

      final ok = McpProtocol.response('7', {
        'tools': <dynamic>[]
      });
      expect(ok['result'], isA<Map>());
      expect(ok.containsKey('error'), isFalse);

      final err = McpProtocol.errorResponse(
          3, McpProtocol.methodNotFound, '无此工具',
          data: 'd');
      expect(err['jsonrpc'], '2.0');
      expect(err['error']['code'], -32601);
      expect(err['error']['message'], '无此工具');
      expect(err['error']['data'], 'd');
    });

    test('encode/decode roundtrip、tryDecode 容错、isValid', () {
      final line = McpProtocol.encode(McpProtocol.request('a-1', 'ping'));
      expect(line, isNot(contains('\n')));
      final back = McpProtocol.decode(line);
      expect(back['method'], 'ping');
      expect(back['id'], 'a-1');
      expect(McpProtocol.isValid(back), isTrue);
      expect(McpProtocol.isValid({'jsonrpc': '1.0'}), isFalse);
      expect(McpProtocol.tryDecode('not json'), isNull);
      expect(McpProtocol.tryDecode('[1,2,3]'), isNull);
      expect(() => McpProtocol.decode('[1,2]'), throwsFormatException);
    });

    test('MCP 方法构造：initialize / initialized / toolsList / toolsCall', () {
      final init = McpProtocol.initialize(1);
      expect(init['method'], 'initialize');
      expect(init['params']['protocolVersion'], '2024-11-05');
      expect(init['params']['clientInfo']['name'], 'agn-server');

      final done = McpProtocol.initializedNotification();
      expect(done.containsKey('id'), isFalse);
      expect(done['method'], 'notifications/initialized');

      expect(McpProtocol.toolsList(2)['method'], 'tools/list');

      final call =
          McpProtocol.toolsCall(3, 'echo', arguments: {'text': 'hi'});
      expect(call['method'], 'tools/call');
      expect(call['params']['name'], 'echo');
      expect(call['params']['arguments'], {'text': 'hi'});
    });

    test('报文分类 + idKey 归一化（num / String）', () {
      expect(McpProtocol.isRequest(McpProtocol.request(1, 'm')), isTrue);
      expect(McpProtocol.isResponse(McpProtocol.response(1, {})), isTrue);
      expect(McpProtocol.isNotification(McpProtocol.notification('m')), isTrue);
      expect(McpProtocol.isRequest(McpProtocol.response(1, {})), isFalse);
      expect(McpProtocol.idKey(1), '1');
      expect(McpProtocol.idKey('1'), '1');
      expect(McpProtocol.idKey(null), '');
      expect(JsonRpcIdMux().nextId(), '1');
    });

    test('resultOf：成功取 result / error 抛 McpRpcException / 残缺抛', () {
      expect(McpProtocol.resultOf(McpProtocol.response(1, {'v': 42})),
          {'v': 42});
      expect(
        () => McpProtocol.resultOf(
            McpProtocol.errorResponse(1, -32000, '爆炸', data: {'x': 1})),
        throwsA(isA<McpRpcException>()
            .having((e) => e.code, 'code', -32000)
            .having((e) => e.message, 'message', '爆炸')
            .having((e) => e.data, 'data', {'x': 1})),
      );
      expect(() => McpProtocol.resultOf({'jsonrpc': '2.0', 'id': 1}),
          throwsFormatException);
    });

    test('parseTools + toolToSchema → OpenAI function calling 形状', () {
      final tools = McpProtocol.parseTools({
        'tools': [
          {
            'name': 'read_file',
            'description': '读文件',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'path': {'type': 'string', 'description': '路径'}
              },
              'required': ['path']
            }
          },
          {'name': 'no_schema'},
        ]
      });
      expect(tools.length, 2);
      expect(McpProtocol.parseTools(null), isEmpty);
      expect(McpProtocol.parseTools({'tools': 'bad'}), isEmpty);

      final s =
          McpProtocol.toolToSchema(tools[0], name: 'mcp_fs__read_file');
      expect(s['type'], 'function');
      expect(s['function']['name'], 'mcp_fs__read_file');
      expect(s['function']['description'], '读文件');
      expect(s['function']['parameters']['type'], 'object');
      expect(s['function']['parameters']['required'], ['path']);
      expect(s['function']['parameters']['properties']['path']['type'],
          'string');

      final s2 = McpProtocol.toolToSchema(tools[1]);
      expect(s2['function']['parameters']['type'], 'object');
      expect(s2['function']['parameters']['properties'], isEmpty);
    });
  });

  // ================= id 匹配 =================
  group('id 匹配 JsonRpcIdMux', () {
    test('并发 / 乱序 response 精确匹配回原请求（含 num↔String id）', () async {
      final mux = JsonRpcIdMux();
      final f1 = mux.register('1');
      final f2 = mux.register('2');
      final f3 = mux.register('3');
      expect(mux.pendingCount, 3);
      // 乱序到达，且响应 id 用 num、注册时用 String，仍能命中
      expect(mux.resolve(McpProtocol.response(3, {'for': 3})), isTrue);
      expect(mux.resolve(McpProtocol.response(1, {'for': 1})), isTrue);
      expect(mux.resolve(McpProtocol.response(2, {'for': 2})), isTrue);
      expect((await f1)['result'], {'for': 1});
      expect((await f2)['result'], {'for': 2});
      expect((await f3)['result'], {'for': 3});
      expect(mux.pendingCount, 0);
      expect(mux.resolve(McpProtocol.response(99, {})), isFalse);
      expect(mux.resolve(McpProtocol.request(1, 'm')), isFalse);
    });

    test('failAll 让断线时全部 pending 失败，cancel 清理计数', () async {
      final mux = JsonRpcIdMux();
      mux.register('a'); // 随后被 cancel，不完成
      final f2 = mux.register('b');
      mux.cancel('a');
      expect(mux.pendingCount, 1);
      mux.failAll(StateError('断线'));
      await expectLater(f2, throwsA(isA<StateError>()));
      expect(mux.pendingCount, 0);
    });
  });

  // ================= 传输层 =================
  group('传输层 mcp_transport.dart', () {
    test('stdio send 超时：服务端 hang 不挂起，抛 TimeoutException 并清 pending',
        () async {
      final t = StdioMcpTransport(stdioCfg('timeout', 'T'),
          timeout: const Duration(milliseconds: 500));
      transports.add(t);
      await t.start();
      final sw = Stopwatch()..start();
      await expectLater(
        t.send(McpProtocol.request(1, 'hang')),
        throwsA(isA<TimeoutException>()),
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(4000));
      expect(t.pendingCount, 0, reason: '超时后 pending 必须被清理');
    });

    test('stdio 断线：close/kill 时在途请求立即失败而非挂起', () async {
      final t = StdioMcpTransport(stdioCfg('disconnect', 'K'),
          timeout: const Duration(seconds: 30));
      transports.add(t);
      await t.start();
      final pending = t.send(McpProtocol.request(2, 'hang'));
      // 先挂上断言监听，避免 close 时 pending 提前带 error 完成导致未捕获错误。
      final assertion = expectLater(pending, throwsA(isA<StateError>()));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await t.close();
      await assertion;
      expect(t.pendingCount, 0);
      expect(t.isClosed, isTrue);
    });

    test('stdio close 清理：isClosed、再次 send 抛 StateError', () async {
      final t = StdioMcpTransport(stdioCfg('close', 'C'));
      transports.add(t);
      await t.start();
      expect(t.isClosed, isFalse);
      final ok = await t.send(McpProtocol.initialize(1));
      expect(McpProtocol.resultOf(ok), isA<Map>());
      await t.close();
      expect(t.isClosed, isTrue);
      await expectLater(
        t.send(McpProtocol.request(2, 'tools/list')),
        throwsA(isA<StateError>()),
      );
    });
  });

  // ================= McpManager =================
  group('McpManager mcp_client.dart', () {
    test('stdio e2e：握手 + toolSchemas 聚合 + callTool 路由', () async {
      final mgr = newManager();
      await mgr.addServer(stdioCfg('s1', 'A'));
      final schemas = mgr.toolSchemas();
      expect(schemas.length, 3);
      final names = schemas.map((s) => s['function']['name']).toSet();
      expect(
          names, containsAll(['mcp_s1__echo', 'mcp_s1__add', 'mcp_s1__boom']));
      for (final s in schemas) {
        expect(s['type'], 'function');
        expect(s['function']['parameters'], isA<Map>());
      }

      final echo = await mgr.callTool('mcp_s1__echo', {'text': '你好'});
      expect(echo['success'], isTrue);
      expect(echo['output'], 'ECHO[A]:你好');

      final add = await mgr.callTool('mcp_s1__add', {'a': 2, 'b': 3});
      expect(add['output'], 'SUM:5');

      // 原始工具名（唯一）也能路由
      final raw = await mgr.callTool('echo', {'text': 'x'});
      expect(raw['output'], 'ECHO[A]:x');

      final unknown = await mgr.callTool('does_not_exist', {});
      expect(unknown['success'], isFalse);
      expect(unknown['output'], contains('未知 MCP 工具'));
    });

    test('callTool 遇 MCP JSON-RPC error 时返回 success:false', () async {
      final mgr = newManager();
      await mgr.addServer(stdioCfg('s2', 'B'));
      final r = await mgr.callTool('mcp_s2__boom', {});
      expect(r['success'], isFalse);
      expect(r['output'], contains('boom'));
    });

    test('多 server 路由：两个 server 同名工具按 server 前缀分别路由', () async {
      final mgr = newManager();
      await mgr.addServer(stdioCfg('alpha', 'ALPHA'));
      await mgr.addServer(stdioCfg('beta', 'BETA'));
      expect(mgr.toolSchemas().length, 6);
      final a = await mgr.callTool('mcp_alpha__echo', {'text': 'p'});
      final b = await mgr.callTool('mcp_beta__echo', {'text': 'p'});
      expect(a['output'], 'ECHO[ALPHA]:p');
      expect(b['output'], 'ECHO[BETA]:p');
    });

    test('removeServer 移除后 schema 与路由同步消失', () async {
      final mgr = newManager();
      await mgr.addServer(stdioCfg('s3', 'C'));
      expect(mgr.toolSchemas().length, 3);
      await mgr.removeServer('s3');
      expect(mgr.toolSchemas(), isEmpty);
      final r = await mgr.callTool('mcp_s3__echo', {'text': 'x'});
      expect(r['success'], isFalse);
    });

    test('dispose 清理：清空 schema、之后调用安全失败、addServer 抛错', () async {
      final mgr = newManager();
      await mgr.addServer(stdioCfg('s4', 'D'));
      expect(mgr.toolSchemas(), isNotEmpty);
      await mgr.dispose();
      expect(mgr.toolSchemas(), isEmpty);
      final r = await mgr.callTool('mcp_s4__echo', {'text': 'x'});
      expect(r['success'], isFalse);
      await expectLater(
        mgr.addServer(stdioCfg('s5', 'E')),
        throwsA(isA<StateError>()),
      );
    });

    test('SSE e2e：本地 HttpServer 握手 + tools/list + callTool + dispose',
        () async {
      HttpResponse? sseResp;
      late int port;
      final server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      server.listen((HttpRequest req) async {
        try {
          if (req.method == 'GET' && req.uri.path == '/sse') {
            final resp = req.response;
            resp.statusCode = 200;
            resp.bufferOutput = false;
            resp.headers
                .set('Content-Type', 'text/event-stream; charset=utf-8');
            resp.headers.set('Cache-Control', 'no-cache');
            sseResp = resp;
            resp.write('event: endpoint\ndata: http://127.0.0.1:' +
                port.toString() +
                '/message\n\n');
            await resp.flush();
          } else if (req.method == 'POST' && req.uri.path == '/message') {
            final body = await utf8.decoder.bind(req).join();
            final message = jsonDecode(body) as Map<String, dynamic>;
            if (message['id'] != null) {
              final s = sseResp;
              if (s != null) {
                s.write('event: message\ndata: ' +
                    jsonEncode(_sseReply(message)) +
                    '\n\n');
                await s.flush();
              }
            }
            req.response.statusCode = 202;
            await req.response.close();
          } else {
            req.response.statusCode = 404;
            await req.response.close();
          }
        } catch (_) {
          try {
            await req.response.close();
          } catch (_) {}
        }
      });

      try {
        final mgr = newManager(timeout: const Duration(seconds: 6));
        await mgr.addServer(McpServerConfig(
          name: 'sse1',
          transport: 'sse',
          url: 'http://127.0.0.1:$port/sse',
          headers: {'X-Test': '1'},
        ));
        final schemas = mgr.toolSchemas();
        expect(schemas.length, 1);
        expect(schemas.first['function']['name'], 'mcp_sse1__ping');
        final r = await mgr.callTool('mcp_sse1__ping', {'msg': 'hello'});
        expect(r['success'], isTrue);
        expect(r['output'], 'PONG:hello');
        await mgr.dispose();
      } finally {
        await server.close(force: true);
      }
    });
  });
}

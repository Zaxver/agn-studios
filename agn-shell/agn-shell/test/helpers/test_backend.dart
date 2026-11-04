/// 测试基建：真实 agn-server + 假 OpenAI SSE 上游。
///
/// v1.2.0 起 AgnApi 移除全部本地模拟——测试也必须打真实协议：
/// - [start] 在 VM 内启动进程内 agn-server（临时数据目录、随机端口）
/// - 同时起一个假 OpenAI 上游（`/chat/completions` SSE 固定回复 + usage），
///   并把「商汤」提供商 base 指向它、注入一把真实 Key —— 这样默认模型
///   （商汤/gpt-5.2）的聊天链路 = 前端 → 后端 → 假上游 → SSE 回流，全真实。
/// - [connect] 把 AgnApi 单例指到该后端（测试不走内嵌自举，path_provider
///   在测试环境不可用）。
/// - flutter_test 的 binding 会把全局 HttpOverrides 换成 _MockHttpOverrides
///   （一切 HttpClient 返回 400），本文件所有真实请求都经 runZoned 逃逸。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/bootstrap.dart' as server;
import 'package:http/http.dart' as http;

class _NoopOverrides extends HttpOverrides {}

HttpOverrides _noop = _NoopOverrides();

R _real<R>(R Function() body) => HttpOverrides.runZoned<R>(body,
    createHttpClient: (ctx) => _noop.createHttpClient(ctx));

class TestBackend {
  static Directory? _dir;
  static HttpServer? _upstream;
  static bool _started = false;

  /// agn-server 实际监听端口
  static int port = 0;

  /// 假上游固定回复（聊天测试断言此文本）
  static const upstreamReply = '测试上游已回复 ✓';

  static Future<void> start() async {
    if (_started) return;
    _started = true;
    _dir = await Directory.systemTemp.createTemp('agn-test-backend-');
    port = await server.AgnServer.start(
        dataDir: _dir!.path, port: 0, loopbackOnly: true);

    // —— 假 OpenAI 上游：SSE 流式（delta.content）+ 末块 usage ——
    _upstream = await HttpServer.bind('127.0.0.1', 0);
    _upstream!.listen((req) async {
      if (req.method == 'POST' && req.uri.path.endsWith('/chat/completions')) {
        req.response.headers.set('content-type', 'text/event-stream');
        // 每 chunk 间隔 40ms（真实时间，不受测试 FakeAsync 影响）：
        // 拉长"生成中"窗口，让 UI 测试能在流式期间执行长按入队等交互
        for (var i = 0; i < upstreamReply.length; i += 6) {
          final end =
              i + 6 > upstreamReply.length ? upstreamReply.length : i + 6;
          final chunk = {
            'choices': [
              {'delta': {'content': upstreamReply.substring(i, end)}}
            ]
          };
          req.response.add(utf8.encode('data: ${jsonEncode(chunk)}\n\n'));
          await req.response.flush();
          await Future.delayed(const Duration(milliseconds: 40));
        }
        final last = {
          'choices': [
            {'delta': {}}
          ],
          'usage': {
            'prompt_tokens': 12,
            'completion_tokens': upstreamReply.length,
            'total_tokens': upstreamReply.length + 12,
          },
        };
        req.response.add(utf8.encode('data: ${jsonEncode(last)}\n\n'));
        await req.response.close();
      } else {
        req.response.statusCode = 404;
        await req.response.close();
      }
    });

    // —— 通过真实 REST 配置：商汤 → 假上游 + 注入 Key + 预置模型 ——
    // v1.4.0：后端不再内置任何提供商/模型（全用户自加），测试自建：
    // 新建「商汤」提供商 → base 指向假上游 → 注入 Key → 添加 gpt-5.2 模型
    // → 设为默认模型（聊天链路 = 前端 → 后端 → 假上游 → SSE 回流）。
    await _real(() async {
      final c = http.Client();
      try {
        final base = 'http://127.0.0.1:$port/api';
        final created = await c.post(Uri.parse('$base/providers'),
            body: jsonEncode({'name': '商汤', 'base': '', 'proto': 'openai'}),
            headers: {'content-type': 'application/json'});
        final provId =
            (jsonDecode(created.body) as Map)['id'] as String;
        await c.patch(Uri.parse('$base/providers/$provId'),
            body: jsonEncode({'base': 'http://127.0.0.1:${_upstream!.port}'}),
            headers: {'content-type': 'application/json'});
        await c.post(Uri.parse('$base/keys'),
            body: jsonEncode({'prov': '商汤', 'raw': 'sk-test-shangtang-0001'}),
            headers: {'content-type': 'application/json'});
        await c.post(Uri.parse('$base/models'),
            body: jsonEncode({
              'id': 'gpt-5.2',
              'prov': '商汤',
              'ctx': 32768,
              'effort': true,
            }),
            headers: {'content-type': 'application/json'});
        await c.patch(Uri.parse('$base/config'),
            body: jsonEncode({
              'agent': {'selected_model': 'gpt-5.2'}
            }),
            headers: {'content-type': 'application/json'});
      } finally {
        c.close();
      }
    });
  }

  /// 把 AgnApi 指向测试后端
  static void connect(dynamic api) {
    api.configureRemote('127.0.0.1', port);
  }

  /// 直接打 REST（测试内准备数据/断言用）；同样逃逸 binding 的 http mock
  static Future<http.Response> rest(String method, String path,
      [Object? body]) {
    return _real(() async {
      final uri = Uri.parse('http://127.0.0.1:$port$path');
      final h = {'content-type': 'application/json'};
      switch (method) {
        case 'POST':
          return http.post(uri, body: jsonEncode(body ?? {}), headers: h);
        case 'PATCH':
          return http.patch(uri, body: jsonEncode(body ?? {}), headers: h);
        case 'DELETE':
          return http.delete(uri);
        default:
          return http.get(uri);
      }
    });
  }
}

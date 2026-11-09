// v1.4.23 / Agent D：MCP 传输层。
// stdio = Process.start + stdout 行分隔（stderr 记日志）；
// SSE   = dart:io HttpClient 读 text/event-stream + POST 发请求。
// 统一对外接口：Future<Map<String,dynamic>> send(Map<String,dynamic>)。
// 只用 Dart SDK，不 import 任何业务文件。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'mcp_extensions.dart';
import 'mcp_protocol.dart';

/// MCP server 连接配置（契约 §3 签名）。
class McpServerConfig {
  final String name;
  final String transport; // 'stdio' | 'sse'
  final String? command;
  final List<String> args;
  final String? url;
  final Map<String, String> headers;

  const McpServerConfig({
    required this.name,
    required this.transport,
    this.command,
    this.args = const <String>[],
    this.url,
    this.headers = const <String, String>{},
  });
}

/// 传输抽象基类：共享 id 匹配 / 超时 / 断线失败 / 通知分流逻辑。
/// 子类只需实现 start / writeMessage / closeTransportResources。
abstract class McpTransport {
  McpTransport(this.config,
      {this.timeout = const Duration(seconds: 30), this.logger});

  final McpServerConfig config;
  final Duration timeout;
  final void Function(String)? logger;

  final JsonRpcIdMux _mux = JsonRpcIdMux();
  final StreamController<Map<String, dynamic>> _notifications =
      StreamController<Map<String, dynamic>>.broadcast();
  bool _closed = false;

  void log(String s) => logger?.call(s);

  bool get isClosed => _closed;
  int get pendingCount => _mux.pendingCount;
  Stream<Map<String, dynamic>> get notifications => _notifications.stream;

  /// 建立底层连接（起进程 / 打开 SSE 流）。
  Future<void> start();

  /// 把一条 JSON-RPC 报文写往对端。
  Future<void> writeMessage(Map<String, dynamic> message);

  /// 释放底层资源（kill 进程 / 关闭 HttpClient）。
  Future<void> closeTransportResources();

  /// 统一发送接口：
  ///  - 带 id → 登记 pending、写出、等待并返回匹配的 response；
  ///  - 无 id（notification）→ 只写出，返回空 Map，不等待；
  ///  - 统一带超时保护，超时后清理 pending 并抛 TimeoutException。
  Future<Map<String, dynamic>> send(Map<String, dynamic> message) async {
    if (_closed) {
      throw StateError('MCP transport 已关闭: ${config.name}');
    }
    if (message['id'] == null) {
      await writeMessage(message);
      return <String, dynamic>{};
    }
    final id = McpProtocol.idKey(message['id']);
    final future = _mux.register(id);
    try {
      await writeMessage(message);
    } catch (e) {
      _mux.cancel(id);
      rethrow;
    }
    return await future.timeout(timeout, onTimeout: () {
      _mux.cancel(id);
      throw TimeoutException('MCP 请求超时 (${message['method']})', timeout);
    });
  }

  /// 从对端收到一行文本（可能是 JSON，也可能是日志噪声）。
  void handleRawLine(String raw) {
    final msg = McpProtocol.tryDecode(raw);
    if (msg == null) {
      log('[${config.name}] 忽略非 JSON 行: $raw');
      return;
    }
    handleMessage(msg);
  }

  /// 已解码报文分流：response → id 匹配；通知/服务端请求 → notifications 流。
  void handleMessage(Map<String, dynamic> msg) {
    if (McpProtocol.isResponse(msg)) {
      if (!_mux.resolve(msg)) {
        log('[${config.name}] 收到无匹配的响应 id=${msg['id']}');
      }
      return;
    }
    if (!_notifications.isClosed) _notifications.add(msg);
    if (McpProtocol.isRequest(msg)) {
      // 服务端主动请求（ping / roots/list 等）：回 method-not-found 避免对端挂起。
      unawaited(_replyToServerRequest(msg));
    }
  }

  Future<void> _replyToServerRequest(Map<String, dynamic> msg) async {
    final reply = msg['method'] == 'ping'
        ? McpProtocol.response(msg['id'], <String, dynamic>{})
        : McpProtocol.errorResponse(msg['id'], McpProtocol.methodNotFound,
            '客户端不支持服务端请求: ${msg['method']}');
    try {
      await writeMessage(reply);
    } catch (_) {}
  }

  /// 子类在断线/异常时调用，让在途请求立即失败。
  void failAllPending(Object error) => _mux.failAll(error);

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    failAllPending(StateError('MCP transport 已关闭: ${config.name}'));
    if (!_notifications.isClosed) await _notifications.close();
    await closeTransportResources();
  }
}

/// v1.4.24 P0（复比报告 §4-1）：stdio 传输的 Android 可执行前提探测。
///
/// Android 单 APK 内不含 node / python / uvx / npx 等运行时；rootfs 安装器
/// 只下载解压、不执行（installer.dart），Termux 通道输出不回传。因此手机上
/// `Process.start(cmd, args)` 启动 stdio server 几乎必然失败，旧实现只会抛
/// 一个笼统的「No such file or directory」，用户无从判断原因。
///
/// 本函数在 Android 上先探测 command 是否真的可执行，不可用时返回明确原因
/// 与「请改用远程 SSE server」的建议；桌面 / 服务器（独立 dart 进程）直接
/// 放行，保留原有行为，不影响既有 stdio e2e 测试。
Future<({bool ok, String reason})> probeStdioRuntime(String command,
    {bool? android}) async {
  final isAndroid = android ?? Platform.isAndroid;
  if (!isAndroid) return (ok: true, reason: '');
  if (command.trim().isEmpty) {
    return (ok: false, reason: 'stdio 未配置 command');
  }
  try {
    // 用 sh -c 的参数位传递命令名，避免任何字符串拼接带来的注入风险。
    final r = await Process.run(
      'sh',
      ['-c', 'command -v "\$1" 2>/dev/null', 'agn-probe', command],
    ).timeout(const Duration(seconds: 3));
    final found = r.exitCode == 0 && r.stdout.toString().trim().isNotEmpty;
    if (found) return (ok: true, reason: '');
    return (ok: false, reason: stdioUnavailableNote(command));
  } catch (e) {
    return (ok: false,
        reason: '无法探测可执行运行时「$command」：$e。'
            '${stdioUnavailableNote(command)}');
  }
}

/// 纯函数：Android 上 stdio 不可用时的明确说明（供异常 / 日志 / 测试复用）。
String stdioUnavailableNote(String command) =>
    'Android 单 APK 内未找到可执行运行时「$command」——APK 不含 '
    'node / python / uvx / npx，rootfs 仅解压不执行、Termux 通道输出不回传。'
    'stdio 传输在手机上通常不可用，请改用远程 SSE server（transport=sse）。';

/// stdio 传输：Process.start + stdout 按行解析，stderr 记日志。
class StdioMcpTransport extends McpTransport {
  StdioMcpTransport(super.config, {super.timeout, super.logger});

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;

  @override
  Future<void> start() async {
    final cmd = config.command;
    if (cmd == null || cmd.isEmpty) {
      throw ArgumentError('stdio transport 需要 command: ${config.name}');
    }
    // v1.4.24 P0：Android 上先探测可执行前提，缺失时给出明确原因，不再让
    // Process.start 抛一个笼统的「No such file or directory」让用户无从判断。
    final probe = await probeStdioRuntime(cmd);
    if (!probe.ok) {
      throw StateError('MCP stdio「${config.name}」不可用：${probe.reason}');
    }
    _process = await Process.start(cmd, config.args);
    final p = _process!;
    _stdoutSub = p.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      handleRawLine,
      onError: (Object e) {
        log('[${config.name}] stdout 异常: $e');
        failAllPending(StateError('stdout 异常: $e'));
      },
      onDone: () =>
          failAllPending(StateError('MCP stdout 关闭: ${config.name}')),
    );
    _stderrSub = p.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((l) => log('[${config.name} stderr] $l'), onError: (_) {});
    // 进程退出 → 在途请求立即失败，不挂起。
    unawaited(p.exitCode.then((code) {
      log('[${config.name}] 进程退出 code=$code');
      failAllPending(StateError('MCP 进程已退出 (code=$code)'));
    }));
  }

  @override
  Future<void> writeMessage(Map<String, dynamic> message) async {
    final p = _process;
    if (p == null) throw StateError('stdio 进程未启动: ${config.name}');
    p.stdin.writeln(McpProtocol.encode(message));
    await p.stdin.flush();
  }

  @override
  Future<void> closeTransportResources() async {
    await _stdoutSub?.cancel();
    await _stderrSub?.cancel();
    _process?.kill();
    _process = null;
  }
}

/// SSE 传输（MCP HTTP+SSE, 2024-11-05）：
/// GET text/event-stream 收 endpoint 事件与 response，POST JSON-RPC 请求。
/// 额外兼容 POST 直接回 JSON-RPC 响应的 streamable-http 变体。
class SseMcpTransport extends McpTransport {
  SseMcpTransport(super.config, {super.timeout, super.logger}) {
    // MCP 多为本地 / 内网服务，强制直连，绕过环境代理。
    _http.findProxy = (Uri _) => 'DIRECT';
    // 提前挂一个错误监听，避免 endpoint 未就绪时 completer 报错变成未处理异常。
    unawaited(_endpointReady.future.catchError((Object _) {}));
  }

  final HttpClient _http = HttpClient();
  final Completer<void> _endpointReady = Completer<void>();
  Uri? _postUri;
  StreamSubscription<String>? _sseSub;

  String _event = 'message';
  final StringBuffer _data = StringBuffer();

  @override
  Future<void> start() async {
    final url = config.url;
    if (url == null || url.isEmpty) {
      throw ArgumentError('sse transport 需要 url: ${config.name}');
    }
    final req = await _http.getUrl(Uri.parse(url));
    req.headers.set('Accept', 'text/event-stream');
    req.headers.set('Cache-Control', 'no-cache');
    config.headers.forEach((k, v) => req.headers.set(k, v));
    final resp = await req.close();
    if (resp.statusCode != 200) {
      await resp.drain<void>().catchError((Object _) {});
      throw StateError('SSE 连接失败: HTTP ${resp.statusCode}');
    }
    final ct = resp.headers.contentType?.mimeType;
    if (ct != null && ct != 'text/event-stream') {
      log('[${config.name}] 警告: SSE Content-Type=$ct');
    }
    _sseSub = resp
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      _onSseLine,
      onError: (Object e) => _markDisconnected(StateError('SSE 异常: $e')),
      onDone: () =>
          _markDisconnected(StateError('SSE 连接关闭: ${config.name}')),
    );
  }

  void _markDisconnected(Object error) {
    failAllPending(error);
    if (!_endpointReady.isCompleted) _endpointReady.completeError(error);
  }

  void _onSseLine(String line) {
    if (line.isEmpty) {
      _dispatchEvent();
      return;
    }
    if (line.startsWith(':')) return; // 注释 / 心跳
    if (line.startsWith('event:')) {
      _event = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      var v = line.substring(5);
      if (v.startsWith(' ')) v = v.substring(1);
      _data.writeln(v);
    }
    // id: / retry: 忽略
  }

  void _dispatchEvent() {
    final event = _event;
    final data = _data.toString().trim();
    _event = 'message';
    _data.clear();
    if (data.isEmpty) return;
    if (event == 'endpoint') {
      // data 可为相对路径或绝对 URL，统一相对 config.url 解析。
      _postUri = Uri.parse(config.url!).resolve(data);
      if (!_endpointReady.isCompleted) _endpointReady.complete();
    } else {
      handleRawLine(data);
    }
  }

  @override
  Future<void> writeMessage(Map<String, dynamic> message) async {
    if (!_endpointReady.isCompleted) {
      await _endpointReady.future.timeout(timeout);
    }
    final uri = _postUri;
    if (uri == null) throw StateError('SSE endpoint 未就绪: ${config.name}');
    final post = await _http.postUrl(uri);
    post.headers.contentType = ContentType.json;
    config.headers.forEach((k, v) => post.headers.set(k, v));
    post.write(McpProtocol.encode(message));
    final resp = await post.close();
    final body = await resp.transform(utf8.decoder).join();
    // v1.4.25：streamable-http 变体——POST 直接回 JSON-RPC 响应或 SSE 事件流
    // （经典 2024-11-05 由长连接 SSE 流回）。两种形态统一由
    // parseStreamableHttpResponse 解析，逐条投递给在途请求。
    if (message['id'] != null && body.trim().isNotEmpty) {
      final parsed = parseStreamableHttpResponse(
          body, contentType: resp.headers.contentType?.mimeType ?? '');
      final events = (parsed['events'] as List?) ?? const <dynamic>[];
      final jsonrpc = parsed['jsonrpc'];
      final candidates = <Map<String, dynamic>>[
        for (final e in events)
          if (e is Map) Map<String, dynamic>.from(e),
        if (jsonrpc is Map) Map<String, dynamic>.from(jsonrpc),
      ];
      for (final m in candidates) {
        if (McpProtocol.isResponse(m)) handleMessage(m);
      }
    }
    if (resp.statusCode >= 400) {
      throw StateError('MCP POST 失败: HTTP ${resp.statusCode} $body');
    }
  }

  @override
  Future<void> closeTransportResources() async {
    await _sseSub?.cancel();
    _http.close(force: true);
  }
}

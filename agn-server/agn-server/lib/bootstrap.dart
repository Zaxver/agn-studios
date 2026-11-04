/// AGN Server —— 启动引导（独立进程与 App 内嵌共用）
///
/// - `start()`：绑定 HTTP 服务并返回实际端口
///   - 独立运行：bin/server.dart（0.0.0.0 对外）
///   - App 内嵌：AgnApi 自举（仅 127.0.0.1 回环，数据在 App 文档目录）
library;

import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as io;
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart';

import 'package:agn_server/api.dart';
import 'package:agn_server/chat.dart';
import 'package:agn_server/gateway.dart';
import 'package:agn_server/exec.dart';
import 'package:agn_server/store.dart';

class AgnServer {
  static HttpServer? _instance;
  // v1.4.6：持有 store 引用——stop() 时强制落盘。内嵌模式（App isolate）
  // 停止即销毁 isolate，Store 的 800ms 防抖 Timer 随之死亡，未落盘数据会丢。
  static Store? _store;

  static bool get running => _instance != null;
  static int get port => _instance?.port ?? 0;

  /// 启动（已运行则直接返回现有端口）
  static Future<int> start({
    required String dataDir,
    int port = 11828,
    String? webuiDir,
    bool loopbackOnly = false,
  }) async {
    if (_instance != null) return _instance!.port;

    final store = Store(dataDir)..seed();
    _store = store;
    final api = Api(store);
    final chat = ChatService(store);
    final workspaceDir = '$dataDir/workspace';
    Directory(workspaceDir).createSync(recursive: true);
    // 首次工作区欢迎文件
    final readme = File('$workspaceDir/README.md');
    if (!readme.existsSync()) {
      readme.writeAsStringSync(
          '# AGN Workspace\n\nAGN Studios 工作区（由 AGN Server 管理）。\n');
    }

    final root = Router();
    root.mount('/api/', api.router.call);
    root.mount('/api/', ExecService(store, workspaceDir).router.call);
    root.mount('/ws', chat.handler.call);
    // v1.4.4：对外网关 API——OpenAI 兼容 + Anthropic 协议互译，
    // 局域网设备（/ 其他客户端）经本 Key 池路由访问上游
    root.mount('/v1/', GatewayApi(store).router.call);

    // 内置迷你 WebUI（无需静态目录，浏览器直接访问 http://host:port/）
    if (webuiDir == null || !Directory(webuiDir).existsSync()) {
      root.get('/', (Request req) => shelf.Response.ok(_miniWebUi,
          headers: {'content-type': 'text/html; charset=utf-8'}));
    }
    // 可选：静态 WebUI
    if (webuiDir != null && Directory(webuiDir).existsSync()) {
      root.get('/<path|.*>', (Request req) async {
        final p = req.params['path'] ?? '';
        final f = File('$webuiDir/${p.isEmpty ? 'index.html' : p}');
        if (!f.existsSync()) return shelf.Response.notFound('not found');
        final ext = f.path.split('.').last;
        final mime = switch (ext) {
          'html' => 'text/html; charset=utf-8',
          'js' => 'application/javascript',
          'css' => 'text/css',
          'json' => 'application/json',
          'png' => 'image/png',
          'svg' => 'image/svg+xml',
          _ => 'application/octet-stream',
        };
        return shelf.Response.ok(f.readAsBytesSync(),
            headers: {'content-type': mime});
      });
    }
    root.all('/<path|.*>', (Request req) {
      // v1.4.1：未知路由返回标准 404 JSON（旧为纯文本 unknown route）
      return shelf.Response.notFound(
          jsonEncode({
            'error': {'code': 'not_found', 'path': req.url.path},
          }),
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

    final handler = const shelf.Pipeline()
        .addMiddleware(_cors)
        .addMiddleware(_auth(store))
        .addMiddleware(shelf.logRequests(logger: (_, __) {}))
        .addHandler(root.call);

    var bindPort = port;
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        _instance = await io.serve(
          handler,
          loopbackOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
          bindPort,
        );
        final actual = _instance!.port; // port=0（测试）时返回真实分配端口
        store.log('info', 'boot',
            'AGN Server v1.2.0 已启动: port=$actual loopback=$loopbackOnly');
        return actual;
      } on SocketException catch (e) {
        if (e.osError?.errorCode == 98 || e.osError?.errorCode == 13) {
          bindPort++; // 端口占用 → 顺延
          continue;
        }
        // 回环不可用（部分 ROM/沙箱环境）→ 自动回退监听所有网卡，
        // 否则「App 自带后端」永远连不上（表现为默认连接失败）
        if (loopbackOnly) {
          store.log('warn', 'boot', '回环绑定失败($e)，回退监听所有网卡');
          loopbackOnly = false;
          continue;
        }
        rethrow;
      } on ArgumentError catch (e) {
        if (loopbackOnly) {
          store.log('warn', 'boot', '回环地址不可用($e)，回退监听所有网卡');
          loopbackOnly = false;
          continue;
        }
        rethrow;
      }
    }
    throw StateError('无法绑定端口（$port 起 20 个端口均被占用）');
  }

  static Future<void> stop() async {
    // v1.4.6：先落盘再关服务（isolate 停止后防抖 Timer 不会再跑）
    try {
      _store?.flush();
    } catch (_) {}
    await _instance?.close(force: true);
    _instance = null;
    _store = null;
  }
}

shelf.Middleware get _cors => (inner) => (req) async {
      final res = await inner(req);
      return res.change(headers: {
        'access-control-allow-origin': '*',
        'access-control-allow-methods': 'GET,POST,PUT,PATCH,DELETE,OPTIONS',
        'access-control-allow-headers': 'content-type,x-agn-token',
      });
    };

/// 本地鉴权：config.gateway.auth_enabled 开启时，
/// /api/*（除 /api/health）要求请求头 x-agn-token 与 auth_token 一致。
shelf.Middleware _auth(Store store) => (inner) => (req) async {
      final g = store.gatewayConfig;
      if (g['auth_enabled'] == true && (g['auth_token'] as String?)?.isNotEmpty == true) {
        final path = req.url.path;
        if (path.startsWith('api/') && path != 'api/health') {
          final token = req.headers['x-agn-token'];
          if (token != g['auth_token']) {
            return shelf.Response(401,
                body: jsonEncode({'error': '未授权：x-agn-token 不匹配'}),
                headers: {'content-type': 'application/json; charset=utf-8'});
          }
        }
      }
      return inner(req);
    };


// ============ 内置迷你 WebUI（会话列表 + 聊天，直连 REST/WS） ============
const String _miniWebUi = '''<!DOCTYPE html>
<html lang="zh"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>AGN WebUI</title>
<style>
body{background:#0b0b0d;color:#e0e0e0;font-family:system-ui;max-width:760px;margin:0 auto;padding:16px}
h1{font-size:18px;color:#a5b4fc} .msg{padding:10px;border-radius:12px;margin:8px 0;max-width:85%}
.user{background:#a5b4fc22;margin-left:auto}.ai{background:#1e1e22}
#in{width:100%;padding:10px;border-radius:10px;border:1px solid #333;background:#151517;color:#fff;box-sizing:border-box}
button{padding:10px 18px;border-radius:10px;border:0;background:#a5b4fc;color:#111;font-weight:700;margin-top:8px}
#st{font-size:12px;color:#888;margin:6px 0}
</style></head><body>
<h1>⚡ AGN WebUI</h1><div id="st">连接中…</div><div id="log"></div>
<input id="in" placeholder="输入消息…" onkeydown="if(event.key==='Enter')send()">
<button onclick="send()">发送</button>
<script>
const log=document.getElementById('log'),st=document.getElementById('st');
function add(t,c){const d=document.createElement('div');d.className='msg '+c;d.textContent=t;log.appendChild(d);window.scrollTo(0,9e9)}
fetch('/api/health').then(r=>r.json()).then(()=>st.textContent='已连接 '+location.host).catch(()=>st.textContent='后端离线');
let ws;function conn(){ws=new WebSocket((location.protocol==='https:'?'wss://':'ws://')+location.host+'/ws');
ws.onmessage=e=>{const v=JSON.parse(e.data);
if(v.type==='text_chunk')buf+=v.content;
if(v.type==='done'){add(buf||v.content,'ai');buf=''}};
ws.onopen=()=>st.textContent='WS 已连接';ws.onclose=()=>setTimeout(conn,2000)}
let buf='';conn();
function send(){const i=document.getElementById('in');const t=i.value.trim();if(!t)return;
add(t,'user');i.value='';buf='';
fetch('/api/conversations',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({title:''})})
.then(r=>r.json()).then(c=>ws.send(JSON.stringify({type:'chat',conversation_id:c.id,content:t})))}
</script></body></html>''';

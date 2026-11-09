/// AGN Server —— 启动引导（独立进程与 App 内嵌共用）
///
/// - `start()`：绑定 HTTP 服务并返回实际端口
///   - 独立运行：bin/server.dart（0.0.0.0 对外）
///   - App 内嵌：AgnApi 自举（仅 127.0.0.1 回环，数据在 App 文档目录）
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as io;
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart';

import 'package:agn_server/api.dart';
import 'package:agn_server/api_advanced.dart';
import 'package:agn_server/api_extras.dart';
import 'package:agn_server/cloud_sync.dart';
import 'package:agn_server/chat.dart';
import 'package:agn_server/gateway.dart';
import 'package:agn_server/exec.dart';
import 'package:agn_server/mcp_api.dart';
import 'package:agn_server/store.dart';

class AgnServer {
  static HttpServer? _instance;
  // v1.4.6：持有 store 引用——stop() 时强制落盘。内嵌模式（App isolate）
  // 停止即销毁 isolate，Store 的 800ms 防抖 Timer 随之死亡，未落盘数据会丢。
  static Store? _store;
  // v1.4.23：MCP 注册表引用（stop() 时 dispose 关子进程）
  static McpRegistry? _lastMcp;
  // v1.4.25：定时触发检查（每分钟扫描 config.extras.triggers，命中写收件箱）
  static Timer? _triggerTimer;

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

    // v1.4.23 第 3 期：MCP 客户端注册表（stdio / SSE）。init() 从 config
    // 恢复已配置 server 并把工具 schema / 调用回调注入 llm 的工具循环。
    final mcp = McpRegistry(store);
    _lastMcp = mcp;
    await mcp.init();

    final root = Router();
    // v1.4.25：扩展 REST（权限 / FTS / 翻译 / 同步 / 定时 / 预设 / 文档解析），
    // 精确路由注册在 /api/ 通配 mount 之前，避免被吞掉。
    ApiExtras(store, workspaceDir: workspaceDir).register(root);
    // v1.4.26：高级设置 REST（transformer / 渲染 / 工具运行时 / 统计 / 任务板 /
    // 深度搜索 / 记忆 / 辅助工具）。同样注册在 /api/ 通配 mount 之前。
    // chat.llm 为同进程单例，统计与任务板与真实工具循环共享。
    ApiAdvanced(store, llm: chat.llm, workspaceDir: workspaceDir).register(root);
    // v1.4.25 §3-A9#72：定时触发（纯 Dart Timer + 收件箱落库）
    _triggerTimer?.cancel();
    _triggerTimer = Timer.periodic(
        const Duration(minutes: 1), (_) => _runTriggers(store));
    // MCP 管理端点注册在 /api/ 通配 mount 之前，确保精确匹配（受鉴权/CORS 统一覆盖）
    root.get('/api/mcp/servers', mcp.listServers);
    root.post('/api/mcp/servers', mcp.addServer);
    root.delete('/api/mcp/servers/<name>', mcp.removeServer);
    root.get('/api/mcp/tools', mcp.listTools);
    root.post('/api/mcp/call', mcp.callTool);
    // v1.4.24：工具级启用配置（按 server / 按工具启用，App MCP 配置页消费）
    root.get('/api/mcp/config', mcp.getConfig);
    root.post('/api/mcp/config', mcp.setConfig);
    // v1.4.25：MCP resources / prompts（分页 cursor + 自动重连）
    root.get('/api/mcp/resources', mcp.listResources);
    root.post('/api/mcp/resources/read', mcp.readResource);
    root.get('/api/mcp/prompts', mcp.listPrompts);
    root.post('/api/mcp/prompts/get', mcp.getPrompt);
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
        .addMiddleware(corsMiddleware)
        .addMiddleware(authMiddleware(store))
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
            'AGN Server v1.4.24 已启动: port=$actual loopback=$loopbackOnly');
        // v1.4.21 P0：对外监听但没开鉴权 → 明确告警（不改变行为，避免
        // 破坏 v1.4.4 验收过的「OOBE 完成即可局域网访问」体验）。
        if (!loopbackOnly && store.gatewayConfig['auth_enabled'] != true) {
          store.log('warn', 'boot',
              '服务正监听所有网卡但未开启网关鉴权：局域网设备可访问 /api 与 /v1。'
              '建议在网关设置中开启鉴权并配置访问令牌。');
        }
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

  /// 每分钟检查一次定时触发；命中后写 `config.extras.inbox`（最多 100 条）
  /// 并重算下次触发时刻。once 型触发后自动置 enabled=false。
  /// 如实标注：通知落在后端收件箱，App 顶部通知入口可读取，不依赖前台服务。
  static void _runTriggers(Store store) {
    try {
      final e = store.config['extras'];
      if (e is! Map) return;
      final list = e['triggers'];
      if (list is! List) return;
      final now = DateTime.now().toUtc();
      var changed = false;
      for (final item in list) {
        if (item is! Map || item['enabled'] == false) continue;
        final raw = item['next_run'];
        DateTime? next;
        if (raw is String) next = DateTime.tryParse(raw);
        if (next == null || next.isAfter(now)) continue;
        final inbox = List<dynamic>.from((e['inbox'] as List?) ?? const []);
        inbox.insert(0, <String, dynamic>{
          'id': 'ntf-${DateTime.now().millisecondsSinceEpoch}',
          'at': now.toIso8601String(),
          'title': (item['title'] ?? item['name'] ?? '定时触发').toString(),
          'body': (item['body'] ?? item['message'] ?? '定时任务已触发').toString(),
          'trigger_id': (item['id'] ?? '').toString(),
          'read': false,
        });
        while (inbox.length > 100) {
          inbox.removeLast();
        }
        e['inbox'] = inbox;
        try {
          final upcoming = nextTriggers(
              Map<String, dynamic>.from(item), now, count: 1);
          item['next_run'] =
              upcoming.isEmpty ? null : upcoming.first.toIso8601String();
          if (upcoming.isEmpty) item['enabled'] = false;
        } catch (_) {
          item['enabled'] = false;
        }
        item['last_run'] = now.toIso8601String();
        changed = true;
      }
      if (changed) store.markDirty();
    } catch (err) {
      store.log('warn', 'extras', '定时触发检查失败: $err');
    }
  }

  static Future<void> stop() async {
    // v1.4.23：先关闭 MCP 子进程/连接，避免服务停了进程还在
    _triggerTimer?.cancel();
    _triggerTimer = null;
    try {
      await _lastMcp?.dispose();
    } catch (_) {}
    // v1.4.6：先落盘再关服务（isolate 停止后防抖 Timer 不会再跑）
    try {
      _store?.flush();
    } catch (_) {}
    await _instance?.close(force: true);
    _instance = null;
    _store = null;
  }
}

/// v1.4.21 P0：CORS 收紧。旧实现无条件返回 `access-control-allow-origin: *`，
/// 任意第三方网页都能跨域读取 /api/config、/api/keys（明文 Key）、
/// /api/conversations。现在只对**同源 / 本地来源**回显 CORS 头；其它来源
/// 不带 ACAO，浏览器直接阻断跨域读取。App（原生）不带 Origin，不受影响。
shelf.Middleware get corsMiddleware => (inner) => (req) async {
      final res = await inner(req);
      final origin = req.headers['origin'];
      if (origin == null || !_originAllowed(req, origin)) return res;
      return res.change(headers: {
        'access-control-allow-origin': origin,
        'access-control-allow-methods': 'GET,POST,PUT,PATCH,DELETE,OPTIONS',
        'access-control-allow-headers':
            'content-type,x-agn-token,authorization',
        'vary': 'Origin',
      });
    };

bool _originAllowed(shelf.Request req, String origin) {
  Uri u;
  try {
    u = Uri.parse(origin);
  } catch (_) {
    return false;
  }
  final host = u.host.toLowerCase();
  // 本地开发 / 迷你 WebUI（localhost、127.0.0.1、[::1]）
  if (host == 'localhost' || host == '127.0.0.1' || host == '::1') return true;
  // 同源（origin 的 host 与请求 Host 一致）——同源请求本身也无需 CORS
  final reqHost = req.headers['host']?.split(':').first.toLowerCase();
  return reqHost != null && host == reqHost;
}

/// 是否来自本机回环（App 内嵌后端、本地 curl / 测试）。
/// shelf_io 会在 request.context 注入 dart:io HttpConnectionInfo（shelf 1.4.3）。
bool _isLoopback(shelf.Request req) {
  final info = req.context['shelf.io.connection_info'];
  return info is HttpConnectionInfo && info.remoteAddress.isLoopback;
}

/// 令牌三种传参：x-agn-token 头 / Authorization: Bearer / ?token=（WS/浏览器）
String? _providedToken(shelf.Request req) {
  final h = req.headers['x-agn-token'];
  if (h != null && h.isNotEmpty) return h;
  final auth = req.headers['authorization'];
  if (auth != null && auth.toLowerCase().startsWith('bearer ')) {
    return auth.substring(7).trim();
  }
  return req.url.queryParameters['token'];
}

/// v1.4.21 P0：鉴权覆盖 /api/*（除 health）、/v1/* 对外网关、/ws 聊天。
/// 旧实现只判断 `path.startsWith('api/')`，`/v1/*` 与 `/ws` 完全绕过 →
/// 局域网任意设备可无密钥调用网关消耗 Key 额度、连 WS 发起聊天。
/// · **回环豁免**：App 内嵌后端与本地调试自动放行（前端无需带 token，零回归）；
/// · 非回环（局域网/远程）必须提供 token，三处传参任选其一。
shelf.Middleware authMiddleware(Store store) => (inner) => (req) async {
      final g = store.gatewayConfig;
      final expected = (g['auth_token'] as String?) ?? '';
      if (g['auth_enabled'] != true || expected.isEmpty) return inner(req);
      if (req.method == 'OPTIONS') return inner(req); // CORS 预检放行
      final path = req.url.path;
      final protected =
          (path.startsWith('api/') && path != 'api/health') ||
              path.startsWith('v1/') ||
              path == 'ws' ||
              path.startsWith('ws/');
      if (!protected) return inner(req);
      if (_isLoopback(req)) return inner(req);
      if (_providedToken(req) != expected) {
        return shelf.Response(401,
            body: jsonEncode({
              'error': {
                'code': 'unauthorized',
                'message': '未授权：请在 x-agn-token / '
                    'Authorization: Bearer / ?token= 提供访问令牌'
              }
            }),
            headers: {'content-type': 'application/json; charset=utf-8'});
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
h1{font-size:18px;color:#a5b4fc}
.bar{display:flex;gap:8px;align-items:center;margin:8px 0;flex-wrap:wrap}
select,input,button{font:inherit;border-radius:10px;border:1px solid #333;background:#151517;color:#fff;padding:8px}
select{flex:1;min-width:180px}
.msg{padding:10px;border-radius:12px;margin:8px 0;max-width:85%;line-height:1.55;overflow-wrap:anywhere}
.user{background:#a5b4fc22;margin-left:auto}.ai{background:#1e1e22}
.msg code{background:#2a2a30;padding:1px 5px;border-radius:4px;font-size:.9em}
.msg pre{background:#111114;padding:10px;border-radius:8px;overflow-x:auto}
.msg pre code{background:none;padding:0}
.msg a{color:#a5b4fc}
.msg h1,.msg h2,.msg h3{font-size:1.05em;margin:6px 0}
.msg blockquote{border-left:3px solid #555;padding-left:10px;color:#aaa;margin:6px 0}
#in{width:100%;padding:10px;border-radius:10px;border:1px solid #333;background:#151517;color:#fff;box-sizing:border-box}
button{padding:10px 18px;border-radius:10px;border:0;background:#a5b4fc;color:#111;font-weight:700;cursor:pointer}
button.ghost{background:#333;color:#ccc}
#st{font-size:12px;color:#888;margin:6px 0}
.note{font-size:11px;color:#666;margin-top:10px}
</style></head><body>
<h1>AGN WebUI</h1><div id="st">连接中…</div>
<div class="bar"><select id="convs"><option value="">（新会话）</option></select>
<button class="ghost" onclick="loadConvs()">刷新会话</button>
<button class="ghost" onclick="newConv()">新会话</button></div>
<div id="log"></div>
<input id="in" placeholder="输入消息…" onkeydown="if(event.key==='Enter')send()">
<button onclick="send()">发送</button>
<div class="note">迷你 WebUI：Markdown 基础渲染 · 附件 / 图片 / 思考过程请在 App 内查看 · 会话由后端持久化</div>
<script>
const log=document.getElementById('log'),st=document.getElementById('st'),sel=document.getElementById('convs');
let ws,convId=null,buf='';
function esc(s){return String(s==null?'':s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;')}
function inline(s){return s
 .replace(/`([^`]+)`/g,function(m,p1){return '<code>'+p1+'</code>'})
 .replace(/\\*\\*([^*]+)\\*\\*/g,function(m,p1){return '<strong>'+p1+'</strong>'})
 .replace(/\\[([^\\]]+)\\]\\((https?:[^)\\s]+)\\)/g,function(m,p1,p2){return '<a href="'+p2+'" target="_blank" rel="noopener">'+p1+'</a>'})
 .replace(/^### (.+)\$/gm,function(m,p1){return '<h3>'+p1+'</h3>'})
 .replace(/^## (.+)\$/gm,function(m,p1){return '<h2>'+p1+'</h2>'})
 .replace(/^# (.+)\$/gm,function(m,p1){return '<h1>'+p1+'</h1>'})
 .replace(/^&gt; (.+)\$/gm,function(m,p1){return '<blockquote>'+p1+'</blockquote>'})
 .replace(/\\n/g,'<br>');}
function md(src){const parts=esc(src).split(/```/);let out='';
 for(let i=0;i<parts.length;i++){if(i%2){out+='<pre><code>'+parts[i].replace(/^\\n/,'')+'</code></pre>';}else{out+=inline(parts[i]);}}
 return out;}
function add(t,c){const d=document.createElement('div');d.className='msg '+c;d.innerHTML=md(t);log.appendChild(d);window.scrollTo(0,9e9)}
fetch('/api/health').then(r=>r.json()).then(function(d){st.textContent='已连接 '+location.host+' · 后端 '+d.version}).catch(function(){st.textContent='后端离线'});
function loadConvs(){fetch('/api/conversations').then(r=>r.json()).then(function(d){
  const list=d.conversations||[];sel.innerHTML='<option value="">（新会话）</option>';
  list.forEach(function(c){const o=document.createElement('option');o.value=c.id;o.textContent=(c.title||'未命名')+' · '+String(c.id).slice(0,8);sel.appendChild(o)});
  sel.value=convId||'';st.textContent='共 '+list.length+' 个会话';
 }).catch(function(){st.textContent='会话列表读取失败（若开启鉴权请带 ?token= 访问）'})}
function loadMessages(id){fetch('/api/conversations/'+encodeURIComponent(id)).then(r=>r.json()).then(function(c){
  log.innerHTML='';(c.messages||[]).forEach(function(m){add(m.content||'',m.role==='user'?'user':'ai')});
 }).catch(function(){st.textContent='消息读取失败'})}
sel.onchange=function(){convId=sel.value||null;log.innerHTML='';if(convId)loadMessages(convId)};
function conn(){ws=new WebSocket((location.protocol==='https:'?'wss://':'ws://')+location.host+'/ws');
ws.onmessage=function(e){const v=JSON.parse(e.data);
 if(v.type==='text_chunk')buf+=v.content;
 if(v.type==='done'){add(buf||v.content||'(空回复)','ai');buf='';}
 if(v.type==='error')add('错误：'+(v.content||v.message||'未知'),'ai');};
ws.onopen=function(){st.textContent=convId?('WS 已连接 · 会话 '+convId.slice(0,8)):'WS 已连接'};
ws.onclose=function(){setTimeout(conn,2000)}}
conn();loadConvs();
function send(){const i=document.getElementById('in');const t=i.value.trim();if(!t)return;
 add(t,'user');i.value='';buf='';
 const go=function(id){ws.send(JSON.stringify({type:'chat',conversation_id:id,content:t}))};
 if(convId){go(convId);return;}
 fetch('/api/conversations',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({title:''})})
 .then(r=>r.json()).then(function(c){convId=c.id;st.textContent='WS 已连接 · 会话 '+convId.slice(0,8);go(convId);loadConvs()})
 .catch(function(){st.textContent='创建会话失败（若开启了鉴权，请带 ?token= 访问）'})}
function newConv(){convId=null;buf='';log.innerHTML='';sel.value='';st.textContent='WS 已连接 · 新会话'}
</script></body></html>''';

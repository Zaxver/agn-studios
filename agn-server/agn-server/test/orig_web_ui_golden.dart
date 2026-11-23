/// AGN Server —— 内置完整可用 WebUI v2（单页 / 原生 JS / 零依赖）。
/// 由 bootstrap.dart 切换引用；同源相对路径直连真实 REST + /ws。
/// 注意：本文件为 Dart 三引号字符串，内部 HTML/JS 的 $ 与反斜杠均已转义。
/// 版本显示：模板内以 __AGN_VERSION__ 占位（title/header/footer/JS 变量），
/// 由 bootstrap.dart 在运行时以 agnSoftwareVersion 替换（审计 bug #8/#9：
/// 单一真源，杜绝 WebUI 页脚与 /api/health 版本漂移）。
library;

const String miniWebUiV2 = '''<!DOCTYPE html>
<html lang="zh">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>AGN WebUI · v__AGN_VERSION__ · 简要版</title>
<style>
:root{--bg:#0f1115;--panel:#171a21;--panel2:#1e222b;--border:#2a2f3a;--text:#e6e8ee;--muted:#8b93a5;--accent:#8ea2ff;--user:#2a3350;--ai:#1c2029;--err:#ff6b6b;--ok:#5fd08a;--code:#0b0d12}
@media (prefers-color-scheme: light){:root{--bg:#f5f6f9;--panel:#fff;--panel2:#eef0f5;--border:#d8dce6;--text:#1b2030;--muted:#6a7186;--accent:#3b52d0;--user:#dfe6ff;--ai:#fff;--err:#c62828;--ok:#1a7f45;--code:#f0f2f7}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--text);font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;font-size:14px;height:100vh;display:flex;flex-direction:column}
header{display:flex;align-items:center;gap:12px;padding:10px 16px;border-bottom:1px solid var(--border);background:var(--panel);flex-wrap:wrap}
header h1{font-size:15px;margin:0;color:var(--accent);font-weight:700}
#statusBar{font-size:12px;color:var(--muted);flex:1;min-width:180px}
#statusBar.bad{color:var(--err)}#statusBar.good{color:var(--ok)}
button{font:inherit;border:1px solid var(--border);background:var(--panel2);color:var(--text);border-radius:8px;padding:6px 12px;cursor:pointer}
button:hover{border-color:var(--accent)}
button.primary{background:var(--accent);color:#fff;border-color:transparent;font-weight:700}
button:disabled{opacity:.5;cursor:not-allowed}
button.danger{color:var(--err)}
input,select,textarea{font:inherit;color:var(--text);background:var(--panel2);border:1px solid var(--border);border-radius:8px;padding:8px}
#layout{display:flex;flex:1;min-height:0}
#sidebar{width:240px;border-right:1px solid var(--border);background:var(--panel);display:flex;flex-direction:column;padding:10px;gap:8px}
#sidebar .row{display:flex;gap:6px}#sidebar .row button{flex:1}
#convList{overflow:auto;flex:1;display:flex;flex-direction:column;gap:4px}
.conv{display:flex;align-items:center;gap:4px;padding:8px;border-radius:8px;cursor:pointer;border:1px solid transparent}
.conv:hover{background:var(--panel2)}.conv.active{background:var(--panel2);border-color:var(--accent)}
.conv .t{flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.conv .mini{padding:2px 6px;font-size:11px}
main{flex:1;display:flex;flex-direction:column;min-width:0}
.bar{display:flex;gap:8px;align-items:center;padding:8px 14px;border-bottom:1px solid var(--border);flex-wrap:wrap}
.bar label{font-size:12px;color:var(--muted)}
#messages{flex:1;overflow:auto;padding:14px;display:flex;flex-direction:column;gap:10px}
.msg{max-width:88%;padding:10px 12px;border-radius:12px;line-height:1.6;overflow-wrap:anywhere}
.msg.user{align-self:flex-end;background:var(--user)}.msg.ai{align-self:flex-start;background:var(--ai);border:1px solid var(--border)}
.msg .role{font-size:11px;color:var(--muted);margin-bottom:4px}
.msg h1,.msg h2,.msg h3{font-size:1.05em;margin:6px 0}
.msg code{background:var(--code);padding:1px 5px;border-radius:4px;font-size:.9em}
.msg pre{background:var(--code);padding:10px;border-radius:8px;overflow-x:auto}
.msg pre code{background:none;padding:0}
.msg a{color:var(--accent)}
.msg blockquote{border-left:3px solid var(--border);padding-left:10px;color:var(--muted);margin:6px 0}
.msg ul,.msg ol{padding-left:20px;margin:6px 0}
.msg .li{padding-left:10px}
.think{margin:6px 0}.think summary{cursor:pointer;color:var(--muted);font-size:12px}
.think .body{white-space:pre-wrap;color:var(--muted);font-size:12px;padding:6px;max-height:260px;overflow:auto}
.tool{border:1px dashed var(--border);border-radius:8px;padding:8px;margin:6px 0;font-size:12px;font-family:ui-monospace,monospace}
.tool .name{color:var(--accent);font-weight:700}
.tool pre{white-space:pre-wrap;max-height:200px;overflow:auto;background:var(--code);padding:8px;border-radius:6px}
.errbox{background:#3a1414;border:1px solid var(--err);color:#ffd9d9;padding:10px;border-radius:8px;margin:6px 0}
@media (prefers-color-scheme: light){.errbox{background:#fdecec;color:#7a1010}}
#empty{color:var(--muted);text-align:center;margin:auto}
#errorBanner{display:none;background:var(--err);color:#fff;padding:8px 14px;font-size:12px;white-space:pre-wrap}
.composer{border-top:1px solid var(--border);padding:10px 14px;display:flex;flex-direction:column;gap:8px;background:var(--panel)}
#input{width:100%;resize:vertical;min-height:60px;max-height:200px}
.acts{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
#attachNote{font-size:11px;color:var(--muted)}#attachNote.warn{color:var(--err)}
.modal{display:none;position:fixed;inset:0;background:#0008;z-index:20;align-items:center;justify-content:center;padding:16px}
.modal.show{display:flex}
.card{background:var(--panel);border:1px solid var(--border);border-radius:14px;padding:18px;width:min(620px,100%);max-height:88vh;overflow:auto}
.card h2{margin:0 0 12px;font-size:16px;color:var(--accent)}
.card .field{margin:10px 0;display:flex;flex-direction:column;gap:4px}
.card .field label{font-size:12px;color:var(--muted)}
.card .field input,.card .field select,.card .field textarea{width:100%}
.card .btns{display:flex;gap:8px;justify-content:flex-end;margin-top:12px;flex-wrap:wrap}
.card pre{background:var(--code);padding:10px;border-radius:8px;overflow:auto;max-height:300px;white-space:pre-wrap;font-size:12px}
.tabs{display:flex;gap:6px;flex-wrap:wrap;margin-bottom:12px}
.tabs button.active{background:var(--accent);color:#fff}
.hint{font-size:11px;color:var(--muted)}
.note{font-size:11px;color:var(--muted);margin-top:8px}
#convSearch{width:100%}
.conv.pin{background:var(--panel2)}
.conv .mini.pin{color:var(--ok)}
#paramNote{max-width:300px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
#paramNote.good{color:var(--ok)}#paramNote.bad{color:var(--err)}
.think .preview{white-space:pre-wrap;color:var(--muted);font-size:12px;padding:6px;max-height:160px;overflow:auto;background:var(--code);border-radius:6px}
.thinkmore summary{cursor:pointer;color:var(--muted);font-size:12px;margin-top:4px}
.toolok{color:var(--ok)}.toolbad{color:var(--err)}
.toolmore summary{cursor:pointer;color:var(--muted);font-size:11px}
.toolprev{max-height:120px}
#retryBtn{display:none;margin-left:10px}
.foot{margin-top:auto;font-size:11px;color:var(--muted);border-top:1px solid var(--border);padding-top:8px;line-height:1.5}
#pageFoot{flex:none;border-top:1px solid var(--border);background:var(--panel);color:var(--muted);font-size:11px;padding:6px 16px;line-height:1.5}
#pageFoot b{color:var(--accent)}
</style>
</head>
<body>
<header>
  <h1>AGN WebUI · v__AGN_VERSION__ · 简要版</h1>
  <div id="statusBar">未连接</div>
  <button onclick="manualRetry()">重试 / 重连</button>
  <button onclick="openConnSettings()">连接设置</button>
  <button onclick="openSettings()">设置面板</button>
</header>
<div id="layout">
  <aside id="sidebar">
    <div class="row">
      <button class="primary" onclick="newConversation()">新建会话</button>
      <button onclick="loadConversations()">刷新</button>
    </div>
    <input id="convSearch" placeholder="搜索会话…（Ctrl/⌘+K）" oninput="renderConvList()">
    <div class="row">
      <button onclick="exportConversation('md')">导出 MD</button>
      <button onclick="exportConversation('json')">导出 JSON</button>
    </div>
    <div class="hint">会话（点击切换 / 改名 / 置顶 / 删除）</div>
    <div id="convList"></div>
    <div class="foot">AGN WebUI v__AGN_VERSION__ · 本版能力：并行会话流式隔离 / 会话搜索与置顶 / 消息导出 / 快捷键（Ctrl⌘+K 聚焦搜索 · Esc 关闭弹窗）· 思考尾部折叠 · 断线指数退避重连</div>
  </aside>
  <main>
    <div class="bar">
      <label>模型</label>
      <select id="modelSelect" onchange="onModelChange()"></select>
      <button onclick="loadModels()">刷新模型</button>
      <label>effort</label>
      <select id="effortSelect"></select>
      <label>系统提示</label>
      <select id="sysPromptSelect"></select>
      <label>流式</label><input type="checkbox" id="streamToggle" checked>
      <label>思考尾部</label><input type="number" id="thinkTailN" min="0" max="20" value="5" style="width:56px" onchange="setThinkTailN(this.value)">
      <span id="paramNote" class="hint">参数读取中…</span>
      <label>后端</label><span id="versionTag" class="hint">—</span>
    </div>
    <div id="errorBanner"><span id="errorText"></span><button id="retryBtn" onclick="manualRetry()">重试 / 重连</button></div>
    <div id="messages"><div id="empty">加载中…</div></div>
    <div class="composer">
      <textarea id="input" placeholder="输入消息…（Enter 发送 / Shift+Enter 换行）"></textarea>
      <div class="acts">
        <input type="file" id="fileInput" multiple disabled onchange="handleFileSelect(event)">
        <button id="clearAttachBtn" onclick="clearAttachments()">清除附件</button>
        <span id="attachNote" class="warn">当前入口不支持附件：/ws 的 attachments 仅为服务端 workspace/uploads 已存在的文件名，浏览器无法上传文件。</span>
        <span style="flex:1"></span>
        <button id="stopBtn" class="danger" onclick="stopGeneration()" disabled>停止</button>
        <button id="sendBtn" class="primary" onclick="sendMessage()">发送</button>
      </div>
    </div>
  </main>
</div>
<footer id="pageFoot"><b>AGN WebUI v__AGN_VERSION__</b> · 本版新增：并行会话流式隔离 / 会话搜索·重命名·置顶 / 模型·effort·流式·系统提示 / 消息导出（Markdown·JSON）/ 快捷键（Enter 发送·Shift+Enter 换行·Ctrl⌘+K 聚焦搜索·Esc 关闭弹窗）/ 思考块尾部折叠 / 断线指数退避重连 · 附件上传如实禁用（/ws 仅支持服务端已存在文件名）</footer>

<div id="connModal" class="modal">
  <div class="card">
    <h2>连接设置</h2>
    <div class="field"><label>后端地址（默认同源 / location.origin；留空即相对路径，不硬编码外部域名）</label><input id="cfgBase" placeholder="留空 = 同源相对路径"></div>
    <div class="field"><label>访问令牌 Token（X-AGN-Token / Authorization: Bearer / ?token=，可留空）</label><input id="cfgToken" type="password" placeholder="未开启鉴权时留空"></div>
    <div class="hint">同源相对路径；WebSocket 通过 ?token= 携带令牌。保存后持久化到 localStorage。</div>
    <div class="btns">
      <button onclick="closeConnSettings()">取消</button>
      <button onclick="testConnection()">测试连接（/api/health）</button>
      <button class="primary" onclick="saveConnSettings()">保存并连接</button>
    </div>
    <pre id="connResult"></pre>
  </div>
</div>

<div id="settingsModal" class="modal">
  <div class="card">
    <h2>设置面板（只读 / 可编辑入口，直连真实端点）</h2>
    <div class="tabs" id="settingsTabs">
      <button class="active" data-tab="perm" onclick="switchTab('perm')">工具权限</button>
      <button data-tab="adv" onclick="switchTab('adv')">高级配置</button>
      <button data-tab="stats" onclick="switchTab('stats')">统计/任务板</button>
      <button data-tab="trig" onclick="switchTab('trig')">定时触发</button>
      <button data-tab="phrase" onclick="switchTab('phrase')">快捷消息</button>
      <button data-tab="inbox" onclick="switchTab('inbox')">收件箱</button>
      <button data-tab="search" onclick="switchTab('search')">消息搜索</button>
      <button data-tab="translate" onclick="switchTab('translate')">翻译</button>
    </div>
    <div id="settingsBody"><pre>加载中…</pre></div>
    <div class="btns"><button onclick="closeSettings()">关闭</button></div>
  </div>
</div>

<script>
"use strict";
/* AGN WebUI —— 零依赖、同源相对路径、直连真实 REST + /ws。
   流式协议说明（以源码为准）：聊天主入口是 WebSocket /ws（bootstrap.dart 挂载），
   服务端按 llm.dart / chat.dart 的真实事件协议逐块下发 JSON：
     {type:'text_chunk', content} / {type:'reasoning', content}
     {type:'tool_call', name, arguments, id} / {type:'tool_result', name, output, success, id}
     {type:'status', state, message} / {type:'error', message}
     {type:'done', content, thinking, usage, parts, cancelled, render_config, conversation_id}
     {type:'hello'/'pong'/'bridge'/'render_config'/'conversation_id', ...}
   所有事件带 conversation_id：parseStreamEvent 按会话路由到 streams[cid] 缓冲，
   切会话绝不串流；后台会话完成只在状态栏提示、不抢焦点。上游 SSE 由后端
   llm.dart 解析，浏览器侧收到的是 WS JSON 事件，不是 text/event-stream。
   错误保留：失败 / 停止时完整保留已生成内容（会话 parts/body），绝不吞掉。 */

var CFG = loadCfg();
var apiBase = "";
var TOKEN = "";
var convId = null;
var ws = null;
var wsReady = false;
var reconnectTimer = null;
var reconnectAttempt = 0;
var RECONNECT_BASE = 1000;
var RECONNECT_CAP = 30000;
var curModel = "";
var modelsCache = [];
var attachments = [];
var TAB_DATA = {};
var ATTACH_UNSUPPORTED = "当前入口不支持附件：/ws 的 attachments 仅为服务端 workspace/uploads 已存在的文件名，浏览器无法上传文件（不伪造成功）。";
var UI_VERSION = "v__AGN_VERSION__";
var PENDING = "__pending__";
var streams = {};
var activeKey = null;
var THINK_TAIL_N = 5;
var convsCache = [];
var pins = loadPins();
var advancedCfg = {};
var lastRetry = null;
var NL = String.fromCharCode(10);
function splitLines(t){ return String(t==null?"":t).split(String.fromCharCode(10)); }
function joinLines(a){ return a.join(String.fromCharCode(10)); }

function loadCfg(){ try{ return JSON.parse(localStorage.getItem("agn_webui_cfg")||"{}"); }catch(e){ return {}; } }
function saveCfg(c){ try{ localStorage.setItem("agn_webui_cfg", JSON.stringify(c)); }catch(e){} }

/* 连接设置：默认同源相对路径；自定义地址仅用于跨源调试，不硬编码任何外链 */
function applyCfg(){
  var b = (CFG.base||"").trim().replace(/\\/+\$/,"");
  apiBase = (b && b !== location.origin) ? b : "";
  TOKEN = CFG.token||"";
}
applyCfg();

function api(path){ return apiBase + path; }
function wsUrl(){
  var base = apiBase || (location.protocol + "//" + location.host);
  var proto = base.indexOf("https:")===0 ? "wss://" : "ws://";
  var host = base.replace(/^https?:\\/\\//,"").replace(/^wss?:\\/\\//,"").replace(/\\/\$/,"");
  var u = proto + host + "/ws";
  if(TOKEN) u += "?token=" + encodeURIComponent(TOKEN);
  return u;
}
function authHeaders(){
  var h = {"content-type":"application/json"};
  if(TOKEN){ h["X-AGN-Token"] = TOKEN; h["Authorization"] = "Bearer " + TOKEN; }
  return h;
}
function fetchJSON(path, opts){
  opts = opts||{};
  var h = authHeaders();
  if(opts.headers){ for(var k in opts.headers){ h[k]=opts.headers[k]; } }
  opts.headers = h;
  return fetch(api(path), opts).then(function(r){
    return r.text().then(function(txt){
      var data = null;
      try{ data = txt ? JSON.parse(txt) : null; }catch(e){}
      if(!r.ok){
        var em = data && (data.error ? (data.error.message||data.error) : data.message);
        var msg = em || txt || ("HTTP " + r.status);
        throw new Error("[" + r.status + "] " + (typeof msg==="string" ? msg : JSON.stringify(msg)));
      }
      return data;
    });
  });
}

/* 状态 / 错误：绝不静默吞错、绝不伪造数据，所有失败显示真实文本 + 手动重试 */
function setStatus(text, kind){ var el=document.getElementById("statusBar"); el.textContent=text; el.className=kind||""; }
function showError(text, retryFn){
  var b=document.getElementById("errorBanner"); b.style.display="block";
  var t=document.getElementById("errorText"); if(t) t.textContent="错误："+text;
  lastRetry = retryFn || null;
  var rb=document.getElementById("retryBtn"); if(rb) rb.style.display="inline-block";
}
function clearError(){
  var b=document.getElementById("errorBanner"); b.style.display="none";
  var t=document.getElementById("errorText"); if(t) t.textContent="";
  lastRetry=null;
}
function fail(where, err, retryFn){ var msg=(err&&err.message)?err.message:String(err); showError(where+"："+msg, retryFn); setStatus(where+"失败", "bad"); }
function manualRetry(){
  var f=lastRetry; clearError();
  if(f){ try{ f(); }catch(e){ showError("重试失败："+e.message, f); } }
  else { restart(); }
}

/* 连接测试 / 保存 */
function openConnSettings(){
  document.getElementById("cfgBase").value = CFG.base||"";
  document.getElementById("cfgToken").value = CFG.token||"";
  document.getElementById("connResult").textContent = "";
  document.getElementById("connModal").classList.add("show");
}
function closeConnSettings(){ document.getElementById("connModal").classList.remove("show"); }
function testConnection(){
  var out = document.getElementById("connResult");
  out.textContent = "正在测试 /api/health …";
  var old = {base:CFG.base, token:CFG.token};
  CFG.base = document.getElementById("cfgBase").value;
  CFG.token = document.getElementById("cfgToken").value;
  applyCfg();
  fetchJSON("/api/health").then(function(d){ out.textContent = "连接成功：" + JSON.stringify(d); })
    .catch(function(e){ out.textContent = "连接失败：" + e.message; })
    .then(function(){ CFG.base=old.base; CFG.token=old.token; applyCfg(); });
}
function saveConnSettings(){
  CFG.base = document.getElementById("cfgBase").value.trim();
  CFG.token = document.getElementById("cfgToken").value.trim();
  saveCfg(CFG); applyCfg(); closeConnSettings(); clearError(); restart();
}
function restart(){ if(ws){ try{ ws.onclose=null; ws.close(); }catch(e){} ws=null; } wsReady=false; bootstrap(); }

/* 健康 / 版本 */
function checkHealth(){
  return fetchJSON("/api/health").then(function(d){
    var v = (d&&d.version)||"未知";
    document.getElementById("versionTag").textContent = v;
    setStatus("已连接 · 后端 " + v + " · " + (apiBase||"同源"), "good");
    clearError(); return d;
  });
}

/* 会话侧栏：搜索 / 置顶 / 重命名 / 删除（删除带确认） */
function loadPins(){ try{ return JSON.parse(localStorage.getItem("agn_webui_pins")||"[]"); }catch(e){ return []; } }
function savePins(){ try{ localStorage.setItem("agn_webui_pins", JSON.stringify(pins)); }catch(e){} }
function isPinned(id){ return pins.indexOf(id)>=0; }
function togglePin(id){ var i=pins.indexOf(id); if(i>=0) pins.splice(i,1); else pins.push(id); savePins(); renderConvList(); }
function convTitle(id){ for(var i=0;i<convsCache.length;i++){ if(String(convsCache[i].id)===String(id)) return convsCache[i].title||"未命名"; } return String(id||"会话"); }
function loadConversations(){
  return fetchJSON("/api/conversations").then(function(d){
    convsCache = (d&&d.conversations)||[];
    renderConvList();
    return convsCache;
  }).catch(function(e){ fail("读取会话列表 /api/conversations", e, loadConversations); });
}
function renderConvList(){
  var box = document.getElementById("convList");
  var sEl = document.getElementById("convSearch");
  var q = ((sEl && sEl.value) || "").trim().toLowerCase();
  box.innerHTML = "";
  var list = convsCache.slice().sort(function(a,b){ return (isPinned(b.id)?1:0)-(isPinned(a.id)?1:0); });
  var shown = list.filter(function(c){ return !q || (String(c.title||"未命名").toLowerCase().indexOf(q)>=0) || (String(c.id).toLowerCase().indexOf(q)>=0); });
  if(!shown.length){ box.innerHTML = "<div class='hint'>"+(q?"（无匹配会话）":"（暂无会话）")+"</div>"; return; }
  shown.forEach(function(c){
    var row = document.createElement("div");
    row.className = "conv" + (c.id===convId ? " active" : "") + (isPinned(c.id) ? " pin" : "");
    var t = document.createElement("span"); t.className="t"; t.textContent=(isPinned(c.id)?"[顶] ":"")+(c.title||"未命名"); t.title=c.id;
    t.onclick = function(){ selectConversation(c.id); };
    var pin=document.createElement("button"); pin.className="mini"+(isPinned(c.id)?" pin":""); pin.textContent=isPinned(c.id)?"取消顶":"顶"; pin.onclick=function(){ togglePin(c.id); };
    var r = document.createElement("button"); r.className="mini"; r.textContent="改名"; r.onclick=function(){ renameConversation(c.id, c.title||""); };
    var del = document.createElement("button"); del.className="mini danger"; del.textContent="删"; del.onclick=function(){ deleteConversation(c.id); };
    row.appendChild(t); row.appendChild(pin); row.appendChild(r); row.appendChild(del); box.appendChild(row);
  });
}
function renameConversation(id, old){
  var name = prompt("重命名会话", old); if(name===null) return;
  fetchJSON("/api/conversations/"+encodeURIComponent(id), {method:"PATCH", body:JSON.stringify({title:name})})
    .then(function(){ loadConversations(); })
    .catch(function(e){ fail("重命名 PATCH /api/conversations/<id>", e); });
}
function deleteConversation(id){
  if(!confirm("确认删除该会话？此操作不可撤销。")) return;
  fetchJSON("/api/conversations/"+encodeURIComponent(id), {method:"DELETE"})
    .then(function(){
      if(String(convId)===String(id)){ convId=null; activeKey=PENDING; delete streams[id]; renderEmpty("会话已删除，可新建会话"); syncButtons(); }
      var i=pins.indexOf(id); if(i>=0){ pins.splice(i,1); savePins(); }
      loadConversations();
    })
    .catch(function(e){ fail("删除 DELETE /api/conversations/<id>", e); });
}
function createConversation(){
  return fetchJSON("/api/conversations", {method:"POST", body:JSON.stringify({title:""})}).then(function(c){ return c.id; });
}
function newConversation(){
  convId=null; activeKey=PENDING;
  if(streams[PENDING]) delete streams[PENDING];
  renderEmpty("新会话 · 输入消息开始"); syncButtons(); loadConversations();
  setStatus("新会话（发送时自动创建）", "good");
}
function selectConversation(id){
  convId=id; activeKey=id;
  clearError(); clearAttachments();
  loadMessages(id).then(function(){ attachStreamView(id); scrollBottom(); });
  loadConversations(); syncButtons();
}

/* 历史：GET /api/conversations/<id> 返回含 messages 的会话对象 */
function loadMessages(id){
  var box = document.getElementById("messages");
  box.innerHTML = "<div id='empty'>加载中…</div>";
  return fetchJSON("/api/conversations/"+encodeURIComponent(id)).then(function(c){
    box.innerHTML = "";
    var msgs = (c&&c.messages)||[];
    if(!msgs.length){ renderEmpty("该会话暂无消息"); return; }
    msgs.forEach(function(m){ renderHistoryMessage(m); });
    scrollBottom();
  }).catch(function(e){ fail("读取历史 GET /api/conversations/<id>", e); });
}
function renderEmpty(text){ var box=document.getElementById("messages"); box.innerHTML="<div id='empty'></div>"; document.getElementById("empty").textContent=text; }
function scrollBottom(){ var b=document.getElementById("messages"); b.scrollTop=b.scrollHeight; }

/* XSS 防护：先 HTML 转义再渲染 Markdown；用户/助手/工具内容一律先 escapeHtml */
function escapeHtml(s){
  return String(s==null?"":s).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;").replace(/'/g,"&#39;");
}
function inlineMd(s){
  return s
    .replace(/`([^`]+)`/g, function(m,p1){ return "<code>"+p1+"</code>"; })
    .replace(/\\*\\*([^*]+)\\*\\*/g, function(m,p1){ return "<strong>"+p1+"</strong>"; })
    .replace(/\\*([^*]+)\\*/g, function(m,p1){ return "<em>"+p1+"</em>"; })
    .replace(/\\[([^\\]]+)\\]\\((https?:\\/\\/[^)\\s]+|[^)\\s]+\\.[^)\\s]+)\\)/g, function(m,p1,p2){ return "<a href='"+p2+"' target='_blank' rel='noopener noreferrer'>"+p1+"</a>"; })
    .replace(/\\n/g,"<br>");
}
function mdToHtml(src){
  var safe = escapeHtml(src||"");
  var parts = safe.split(/```/);
  var out = "";
  for(var i=0;i<parts.length;i++){
    if(i%2){ out += "<pre><code>" + parts[i].replace(/^\\n/,"") + "</code></pre>"; }
    else{
      var p = parts[i];
      p = p.replace(/^### (.+)\$/gm, function(m,x){ return "<h3>"+x+"</h3>"; })
           .replace(/^## (.+)\$/gm, function(m,x){ return "<h2>"+x+"</h2>"; })
           .replace(/^# (.+)\$/gm, function(m,x){ return "<h1>"+x+"</h1>"; })
           .replace(/^&gt; (.+)\$/gm, function(m,x){ return "<blockquote>"+x+"</blockquote>"; })
           .replace(/^[-*] (.+)\$/gm, function(m,x){ return "<div class='li'>• "+x+"</div>"; })
           .replace(/^\\d+\\. (.+)\$/gm, function(m,x){ return "<div class='li'>"+x+"</div>"; });
      out += inlineMd(p);
    }
  }
  return out;
}
/* 思考块折叠：默认只显示尾部 THINK_TAIL_N 行（默认 5，0 表示全文），点击展开全文 */
function thinkingTail(text, n){
  var t = String(text==null?"":text);
  if(!n || n<=0) return t;
  var lines = splitLines(t);
  if(lines.length<=n) return t;
  return joinLines(lines.slice(lines.length-n));
}
function thinkBlock(text){
  if(!text) return "";
  var t = String(text);
  var n = THINK_TAIL_N;
  var lines = splitLines(t);
  var truncated = (n>0 && lines.length>n);
  var preview = truncated ? thinkingTail(t, n) : t;
  var out = "<div class='think'><div class='preview'>"+escapeHtml(preview)+"</div>";
  if(truncated){
    out += "<details class='thinkmore'><summary>思考过程 · 共 "+lines.length+" 行，默认折叠仅显示尾部 "+n+" 行（点击展开全文）</summary><div class='body'>"+escapeHtml(t)+"</div></details>";
  }else{
    out += "<details class='thinkmore'><summary>思考过程（点击展开 / 收起全文）</summary><div class='body'>"+escapeHtml(t)+"</div></details>";
  }
  return out+"</div>";
}
function prettyTool(v){
  if(v==null) return "";
  if(typeof v==="string") return v;
  try{ return JSON.stringify(v, null, 2); }catch(e){ return String(v); }
}
/* 工具块展示增强：成功/失败徽标、参数格式化、超长输出尾部预览 + 可展开全文 */
function toolBlock(name, args, output, success){
  var a = prettyTool(args);
  var o = prettyTool(output);
  var badge = (success===false) ? "<span class='toolbad'>[失败]</span>" : (success===true ? "<span class='toolok'>[成功]</span>" : "[调用]");
  var html = "<div class='tool'><div class='name'>工具："+escapeHtml(name||"")+" "+badge+"</div>";
  if(a) html += "<div>参数：</div><pre>"+escapeHtml(a)+"</pre>";
  if(o){
    var olines = splitLines(o);
    if(olines.length>14){
      var tail = joinLines(olines.slice(olines.length-14));
      html += "<pre class='toolprev'>"+escapeHtml(tail)+"</pre>"
        +"<details class='toolmore'><summary>输出共 "+olines.length+" 行（点击展开全部）</summary><pre>"+escapeHtml(o)+"</pre></details>";
    }else{
      html += "<div>输出：</div><pre>"+escapeHtml(o)+"</pre>";
    }
  }
  return html+"</div>";
}
function errBlock(text){ return "<div class='errbox'>⚠ "+escapeHtml(text)+"</div>"; }
function bubble(role){
  var box=document.getElementById("messages");
  var empty=document.getElementById("empty"); if(empty) empty.remove();
  var d=document.createElement("div"); d.className="msg "+(role==="user"?"user":"ai");
  var r=document.createElement("div"); r.className="role"; r.textContent=(role==="user"?"我":"助手"); d.appendChild(r);
  var body=document.createElement("div"); body.className="body"; d.appendChild(body);
  box.appendChild(d); scrollBottom(); return body;
}
function renderHistoryMessage(m){
  var body = bubble(m.role==="user"?"user":"ai");
  var html = "";
  if(m.parts && m.parts.length){
    m.parts.forEach(function(p){
      if(p.kind==="thinking") html += thinkBlock(p.text);
      else if(p.kind==="text") html += mdToHtml(p.text);
      else if(p.kind==="tool"){ var c=p.call||{}; html += toolBlock(c.name, c.arguments, c.output, c.success); }
    });
  } else {
    if(m.thinking) html += thinkBlock(m.thinking);
    if(m.tool_calls && m.tool_calls.length){
      m.tool_calls.forEach(function(t){ html += toolBlock(t.name||(t.function&&t.function.name), t.arguments||(t.function&&t.function.arguments), t.output, t.success); });
    }
    html += mdToHtml(m.content||"");
  }
  body.innerHTML = html || mdToHtml("(空消息)");
}

/* 模型选择 */
function loadModels(){
  var sel=document.getElementById("modelSelect");
  return fetchJSON("/api/models").then(function(d){
    modelsCache=(d&&d.models)||[];
    sel.innerHTML="";
    if(!modelsCache.length){ var o=document.createElement("option"); o.value=""; o.textContent="（后端未配置模型）"; sel.appendChild(o); return; }
    modelsCache.forEach(function(m){
      var o=document.createElement("option"); o.value=m.id;
      o.textContent=((m.alias&&m.alias.length)?m.alias[0]:m.id)+(m.on===false?"（禁用）":"");
      sel.appendChild(o);
    });
    var found=false; for(var i=0;i<sel.options.length;i++){ if(sel.options[i].value===curModel){ found=true; break; } }
    if(!found) curModel=modelsCache[0].id;
    sel.value=curModel;
  }).catch(function(e){ fail("读取模型 /api/models", e); });
}
function onModelChange(){ curModel=document.getElementById("modelSelect").value; }

/* WebSocket 连接 / 重连状态机：指数退避，有上限，状态栏可见 */
function connectWs(){
  if(reconnectTimer){ clearTimeout(reconnectTimer); reconnectTimer=null; }
  if(ws && (ws.readyState===0 || ws.readyState===1)) return;
  try{ ws = new WebSocket(wsUrl()); }
  catch(e){ fail("建立 WebSocket /ws", e, connectWs); scheduleReconnect(); return; }
  ws.onopen=function(){ wsReady=true; reconnectAttempt=0; setStatus("WS 已连接 · "+(apiBase||"同源"), "good"); };
  ws.onmessage=function(ev){ var v; try{ v=JSON.parse(ev.data); }catch(e){ return; } parseStreamEvent(v); };
  ws.onerror=function(){ setStatus("WS 连接错误（将按退避策略重连）", "bad"); };
  ws.onclose=function(){ wsReady=false; setStatus("WS 断开（重连中）", "bad"); scheduleReconnect(); };
}
function scheduleReconnect(){
  if(reconnectTimer) return;
  reconnectAttempt++;
  var delay = Math.min(RECONNECT_BASE * Math.pow(2, reconnectAttempt-1), RECONNECT_CAP);
  setStatus("连接断开 · 第 "+reconnectAttempt+" 次重连，"+(delay/1000)+"s 后尝试（指数退避，上限 "+(RECONNECT_CAP/1000)+"s）", "bad");
  reconnectTimer=setTimeout(function(){ reconnectTimer=null; connectWs(); }, delay);
}
function waitForWs(){
  return new Promise(function(resolve, reject){
    if(ws && ws.readyState===1){ resolve(); return; }
    connectWs();
    var tries=0;
    var t=setInterval(function(){
      tries++;
      if(ws && ws.readyState===1){ clearInterval(t); resolve(); }
      else if(tries>80){ clearInterval(t); reject(new Error("WebSocket /ws 连接超时（8s）")); }
    }, 100);
  });
}
function wsSend(obj){ if(ws && ws.readyState===1){ try{ ws.send(JSON.stringify(obj)); return true; }catch(e){ return false; } } return false; }

/* ===== 会话级流式缓冲：WS 事件按 conversation_id 路由，切会话绝不串流 ===== */
function makeStream(key){
  return {key:key, convId:(key===PENDING?null:key), parts:[], text:"", thinking:"",
          generating:false, done:false, cancelled:false, aiNode:null, body:null, userNode:null,
          watchdog:null, lastText:"", startedAt:Date.now()};
}
function getStream(key, create){
  if(!key) key = PENDING;
  var s = streams[key];
  if(!s && create){ s = makeStream(key); streams[key]=s; }
  return s;
}
function adoptPending(cid){
  var s = streams[PENDING];
  if(!s){ if(!convId) convId=cid; return; }
  delete streams[PENDING];
  s.key=cid; s.convId=cid; streams[cid]=s;
  if(activeKey===PENDING) activeKey=cid;
  if(!convId) convId=cid;
}
function resolveEventStream(v){
  var cid = v.conversation_id;
  /* 已发出 chat 但会话 id 尚未回传时，首个带 id 的事件把挂起流归位 */
  if(cid && activeKey===PENDING && streams[PENDING] && streams[PENDING].generating && !streams[PENDING].convId){
    adoptPending(cid);
  }
  var key = cid || activeKey || PENDING;
  var s = getStream(key, true);
  if(cid && !s.convId) s.convId = cid;
  return s;
}
function isActiveStream(s){ return !!s && s.key===activeKey; }

/* ===== 流式解析：逐字对齐 llm.dart / chat.dart 的真实 WS 事件 ===== */
function parseStreamEvent(v){
  if(!v || !v.type) return;
  if(v.type==="hello"){ setStatus("WS 已连接 · "+(apiBase||"同源"), "good"); return; }
  if(v.type==="pong") return;
  if(v.type==="render_config"){ onRenderConfig(v); return; }
  if(v.type==="conversation_id"){ if(v.conversation_id) resolveEventStream(v); return; }
  var s = resolveEventStream(v);
  var isActive = isActiveStream(s);
  switch(v.type){
    case "status": onStatus(v, s, isActive); break;
    case "reasoning": appendThinking(s, v.content||""); renderStream(s); break;
    case "text_chunk": appendText(s, v.content||""); renderStream(s); break;
    case "tool_call": appendTool(s, toolBlock(v.name||"", v.arguments, null, true)); renderStream(s); break;
    case "tool_result": appendTool(s, toolBlock(v.name||"", null, v.output, v.success)); renderStream(s); break;
    case "terminal_log": appendTool(s, toolBlock("terminal "+(v.cmd||""), null, v.output, true)); renderStream(s); break;
    case "memory_changed": break;
    case "bridge": onBridge(v, s); break;
    case "error": onStreamError("生成错误", v.message||v.content||"未知错误", s, isActive); break;
    case "done": onDone(v, s, isActive); break;
    default: break;
  }
}
function onStatus(v, s, isActive){ if(!isActive) return; var m=v.message||v.state||""; if(m) setStatus("状态："+m, ""); }
function onBridge(v, s){
  wsSend({type:"bridge_result", call_id:v.call_id, output:"AGN WebUI 不提供原生能力桥接（需在 App 内执行）", success:false});
  appendTool(s, toolBlock("原生桥接 "+(v.tool||""), v.args, "已跳过：WebUI 无原生能力", false)); renderStream(s);
}
function partToStream(p){
  if(!p) return {kind:"raw", html:""};
  if(p.kind==="text") return {kind:"text", text:p.text||""};
  if(p.kind==="thinking") return {kind:"thinking", text:p.text||""};
  if(p.kind==="tool"){ var c=p.call||{}; return {kind:"tool", html:toolBlock(c.name, c.arguments, c.output, c.success)}; }
  return {kind:"raw", html:""};
}
function appendText(s, c){
  if(!c || !s) return;
  var last = s.parts.length ? s.parts[s.parts.length-1] : null;
  if(last && last.kind==="text") last.text += c; else s.parts.push({kind:"text", text:c});
  s.text += c;
}
function appendThinking(s, c){
  if(!c || !s) return;
  var last = s.parts.length ? s.parts[s.parts.length-1] : null;
  if(last && last.kind==="thinking") last.text += c; else s.parts.push({kind:"thinking", text:c});
  s.thinking += c;
}
function appendTool(s, html){ if(s) s.parts.push({kind:"tool", html:html}); }
function appendErr(s, text){ if(s) s.parts.push({kind:"err", text:text}); }
function renderStream(s){
  if(!s || !s.body) return;
  var html="";
  for(var i=0;i<s.parts.length;i++){
    var p=s.parts[i];
    if(p.kind==="text") html += mdToHtml(p.text);
    else if(p.kind==="thinking") html += thinkBlock(p.text);
    else if(p.kind==="tool") html += p.html;
    else if(p.kind==="err") html += errBlock(p.text);
    else if(p.kind==="raw") html += p.html;
  }
  s.body.innerHTML = html || "<span class='hint'>生成中…</span>";
  if(s.key===activeKey) scrollBottom();
}
function onDone(v, s, isActive){
  clearWatchdog(s);
  var cid = v.conversation_id || s.convId || convId;
  if(cid && !s.convId) s.convId = cid;
  if(v.parts && v.parts.length){
    s.parts = v.parts.map(partToStream);
    s.text = s.parts.filter(function(p){ return p.kind==="text"; }).map(function(p){ return p.text; }).join("");
  } else if(s.text.trim()==="" && v.content){ appendText(s, v.content); }
  if((!v.parts || !v.parts.length) && v.thinking && !s.thinking){ appendThinking(s, v.thinking); }
  if(v.cancelled){ s.cancelled=true; s.parts.push({kind:"raw", html:"<div class='hint'>已停止生成（错误保留：已生成内容完整保留）</div>"}); }
  if(v.usage){ var u=v.usage; s.parts.push({kind:"raw", html:"<div class='hint'>tokens: "+escapeHtml(String(u.total_tokens||"?"))+" · 用时 "+escapeHtml(String(u.duration_ms||"?"))+"ms</div>"}); }
  if(s.parts.length===0) s.parts.push({kind:"raw", html:"<div class='hint'>（空回复）</div>"});
  if(v.render_config) onRenderConfig(v.render_config);
  s.done = true;
  renderStream(s);
  setGenerating(s, false);
  if(isActive){
    setStatus(v.cancelled ? "已停止（内容已保留）" : "完成", v.cancelled ? "bad" : "good");
  }else{
    /* 后台会话完成：仅状态栏提示，不抢焦点、不切换视图 */
    setStatus("后台会话「"+convTitle(cid)+"」已"+(v.cancelled?"停止":"完成")+"生成（点击左侧切换查看，不抢焦点）· "+(apiBase||"同源"), "good");
  }
  loadConversations();
}
function onStreamError(label, msg, s, isActive){
  if(!s) s = getStream(activeKey||PENDING, true);
  /* 错误保留：不清理 s.parts / s.text，已生成内容照常显示 */
  appendErr(s, label+"："+msg); renderStream(s);
  setGenerating(s, false); clearWatchdog(s);
  if(isActive!==false){
    showError(label+"："+msg, restart);
    setStatus("生成失败（错误保留：已生成内容不丢弃）", "bad");
  }else{
    /* 后台会话出错：仅状态栏如实提示，不抢焦点 */
    setStatus("后台会话「"+convTitle(s.convId)+"」生成出错："+msg+"（点击切换查看）", "bad");
  }
}
function setGenerating(s, on){ if(!s) return; s.generating=on; if(s.key===activeKey) syncButtons(); }
function syncButtons(){
  var s = streams[activeKey];
  var g = s ? !!s.generating : false;
  document.getElementById("sendBtn").disabled=g;
  document.getElementById("stopBtn").disabled=!g;
}
function startWatchdog(s){
  clearWatchdog(s);
  s.watchdog=setTimeout(function(){ if(s.generating) finalizeWithNote("未收到完成事件（可能断线），已保留当前内容", s); }, 120000);
}
function clearWatchdog(s){ if(s && s.watchdog){ clearTimeout(s.watchdog); s.watchdog=null; } }
function finalizeWithNote(note, s){
  if(!s) return;
  s.parts.push({kind:"raw", html:"<div class='hint'>"+escapeHtml(note)+"</div>"});
  renderStream(s); setGenerating(s, false); clearWatchdog(s);
  if(s.key===activeKey) setStatus(note, "bad");
}
function attachStreamView(id){
  var s = streams[id];
  if(!s || !s.generating){ syncButtons(); return; }
  var box = document.getElementById("messages");
  if(s.aiNode && s.aiNode.parentNode!==box) box.appendChild(s.aiNode);
  if(!s.body){ s.body=bubble("ai"); s.aiNode=s.body.parentNode; }
  renderStream(s); syncButtons();
}
function buildChatPayload(text){
  var p = {type:"chat", conversation_id:convId||"", content:text, model:curModel, attachments:[]};
  var eff=document.getElementById("effortSelect");
  var sp=document.getElementById("sysPromptSelect");
  var st=document.getElementById("streamToggle");
  if(eff && eff.value) p.effort = eff.value;
  if(sp && sp.value) p.system_prompt = sp.value;
  if(st) p.stream = !!st.checked;
  return p;
}

/* 发送 + 停止（各会话独立流：可在会话 A 生成时于会话 B 再发一条，并行不串流） */
function sendMessage(){
  var inp=document.getElementById("input");
  var text=inp.value.trim();
  if(!text) return;
  var key = convId || PENDING;
  var s = getStream(key, true);
  if(s.generating) return; /* 同一会话发送中禁用重复提交；其它会话可并行 */
  clearError();
  s.parts=[]; s.text=""; s.thinking=""; s.done=false; s.cancelled=false;
  s.convId=convId; s.lastText=text; s.startedAt=Date.now();
  var ub=bubble("user"); s.userNode=ub.parentNode; ub.innerHTML=mdToHtml(text);
  s.body=bubble("ai"); s.aiNode=s.body.parentNode;
  if(activeKey!==key) activeKey=key;
  renderStream(s); setGenerating(s, true); startWatchdog(s);
  inp.value="";
  var payload = buildChatPayload(text);
  var prep = convId ? Promise.resolve(convId) : createConversation();
  prep.then(function(id){
    convId=id; payload.conversation_id=id;
    if(key===PENDING) adoptPending(id); else s.convId=id;
    return waitForWs();
  }).then(function(){
    if(!wsSend(payload)) throw new Error("WebSocket /ws 未就绪，无法发送 chat");
    loadConversations();
  }).catch(function(e){ onStreamError("发送失败", e.message||String(e), s, s.key===activeKey); });
}
function stopGeneration(){
  var s = streams[activeKey];
  if(!s || !s.generating) return;
  wsSend({type:"cancel", conversation_id: s.convId||convId||""}); /* 真实 cancel 协议 */
  setStatus("已请求停止（等待后端 done，错误保留：已生成内容不丢弃）", "bad");
}

/* 附件：主入口 /ws 不支持浏览器上传，如实标注并禁用，绝不伪造成功 */
function handleFileSelect(ev){
  showError(ATTACH_UNSUPPORTED);
  setStatus("附件未发送（当前入口不支持附件）", "bad");
  var n=document.getElementById("attachNote"); n.className="warn"; n.textContent=ATTACH_UNSUPPORTED;
  if(ev && ev.target) ev.target.value="";
  attachments=[];
}
function clearAttachments(){ attachments=[]; var fi=document.getElementById("fileInput"); if(fi) fi.value=""; }

/* 设置面板：各 tab 直连真实端点 */
function setBody(html){ document.getElementById("settingsBody").innerHTML=html; }
function pre(text){ return "<pre>"+escapeHtml(text)+"</pre>"; }
function settingsErr(where, e){ setBody("<div class='errbox'>"+escapeHtml(where+"："+((e&&e.message)||e))+"</div>"); }
function openSettings(){ document.getElementById("settingsModal").classList.add("show"); switchTab("perm"); }
function closeSettings(){ document.getElementById("settingsModal").classList.remove("show"); }
function switchTab(tab){
  var btns=document.querySelectorAll("#settingsTabs button");
  for(var i=0;i<btns.length;i++){ btns[i].className = (btns[i].getAttribute("data-tab")===tab ? "active" : ""); }
  setBody(pre("加载中…"));
  if(tab==="perm") tabPerm();
  else if(tab==="adv") tabAdv();
  else if(tab==="stats") tabStats();
  else if(tab==="trig") tabTrig();
  else if(tab==="phrase") tabPhrase();
  else if(tab==="inbox") tabInbox();
  else if(tab==="search") tabSearch();
  else if(tab==="translate") tabTranslate();
}
function tabPerm(){
  fetchJSON("/api/tool-permissions").then(function(d){
    var def=(d&&d.default)||"ask";
    var html="<div class='hint'>GET /api/tool-permissions · 逐工具三档权限</div>"
      +"<div class='field'><label>默认策略（可编辑并保存）</label><select id='permDefault'>"
      +"<option value='allow'>allow（直接允许）</option><option value='ask'>ask（每次询问）</option><option value='deny'>deny（禁止）</option></select></div>"
      +"<div class='btns'><button class='primary' onclick='savePermDefault()'>保存默认策略</button></div>"
      +pre(JSON.stringify(d,null,2));
    setBody(html); document.getElementById("permDefault").value=def;
  }).catch(function(e){ settingsErr("GET /api/tool-permissions", e); });
}
function savePermDefault(){
  var v=document.getElementById("permDefault").value;
  fetchJSON("/api/tool-permissions", {method:"POST", body:JSON.stringify({default:v})})
    .then(function(){ switchTab("perm"); }).catch(function(e){ settingsErr("POST /api/tool-permissions", e); });
}
function tabAdv(){
  fetchJSON("/api/advanced/config").then(function(d){
    setBody("<div class='hint'>GET /api/advanced/config · 后端版本 "+escapeHtml((d&&d.version)||"?")+"</div>"+pre(JSON.stringify(d,null,2)));
  }).catch(function(e){ settingsErr("GET /api/advanced/config", e); });
}
function tabStats(){
  Promise.all([fetchJSON("/api/advanced/tool-stats"), fetchJSON("/api/advanced/tasks")])
    .then(function(r){ setBody("<div class='hint'>GET /api/advanced/tool-stats + /tasks</div>"+pre("工具统计：\\n"+JSON.stringify(r[0],null,2)+"\\n\\n任务板：\\n"+JSON.stringify(r[1],null,2))); })
    .catch(function(e){ settingsErr("GET 工具统计/任务板", e); });
}
function tabTrig(){
  fetchJSON("/api/triggers").then(function(d){
    TAB_DATA.triggers=(d&&d.triggers)||[];
    var rows=TAB_DATA.triggers.map(function(t,i){ return "<div class='tool'>"+escapeHtml(String(t.title||t.name||t.id||""))+" <button class='mini danger' onclick='delTriggerByIdx("+i+")'>删除</button><div class='hint'>next_run: "+escapeHtml(String(t.next_run||"-"))+"</div></div>"; }).join("");
    var html="<div class='hint'>GET /api/triggers · 服务器时间 "+escapeHtml((d&&d.server_time)||"?")+"</div>"
      +"<div class='field'><label>新增定时触发（标题）</label><input id='trigTitle' placeholder='例如：每日提醒'></div>"
      +"<div class='field'><label>内容</label><input id='trigBody' placeholder='提醒内容'></div>"
      +"<div class='btns'><button class='primary' onclick='addTrigger()'>新增（POST /api/triggers）</button></div>"
      +(rows||"<div class='hint'>（暂无触发）</div>");
    setBody(html);
  }).catch(function(e){ settingsErr("GET /api/triggers", e); });
}
function addTrigger(){
  var t=document.getElementById("trigTitle").value.trim();
  var b=document.getElementById("trigBody").value.trim();
  if(!t){ settingsErr("新增触发", "标题不能为空"); return; }
  fetchJSON("/api/triggers", {method:"POST", body:JSON.stringify({title:t, body:b, enabled:true})})
    .then(function(){ switchTab("trig"); }).catch(function(e){ settingsErr("POST /api/triggers", e); });
}
function delTriggerByIdx(i){
  var t=TAB_DATA.triggers[i]; if(!t||!t.id) return;
  fetchJSON("/api/triggers/"+encodeURIComponent(String(t.id)), {method:"DELETE"})
    .then(function(){ switchTab("trig"); }).catch(function(e){ settingsErr("DELETE /api/triggers/<id>", e); });
}
function tabPhrase(){
  fetchJSON("/api/quick-phrases").then(function(d){
    var items=(d&&d.items)||[];
    var lines=items.map(function(x){ return typeof x==="string" ? x : JSON.stringify(x); }).join("\\n");
    var html="<div class='hint'>GET /api/quick-phrases · 每行一条（保存 POST /api/quick-phrases {items:[]}）</div>"
      +"<textarea id='phraseItems' style='width:100%;min-height:120px'>"+escapeHtml(lines)+"</textarea>"
      +"<div class='btns'><button class='primary' onclick='savePhrases()'>保存</button></div>"
      +pre(JSON.stringify(d,null,2));
    setBody(html);
  }).catch(function(e){ settingsErr("GET /api/quick-phrases", e); });
}
function savePhrases(){
  var lines=document.getElementById("phraseItems").value.split("\\n").map(function(s){ return s.trim(); }).filter(function(s){ return s.length; });
  fetchJSON("/api/quick-phrases", {method:"POST", body:JSON.stringify({items:lines})})
    .then(function(){ switchTab("phrase"); }).catch(function(e){ settingsErr("POST /api/quick-phrases", e); });
}
function tabInbox(){
  fetchJSON("/api/inbox").then(function(d){
    var items=(d&&d.items)||[];
    var rows=items.map(function(it){ return "<div class='tool'><b>"+escapeHtml(String(it.title||""))+"</b> "+(it.read?"":"[未读]")+"<div>"+escapeHtml(String(it.body||""))+"</div></div>"; }).join("");
    var html="<div class='hint'>GET /api/inbox · 共 "+((d&&d.total)||0)+" 条 / 未读 "+((d&&d.unread)||0)+"</div>"
      +"<div class='btns'><button class='primary' onclick='readAllInbox()'>全部标为已读</button></div>"
      +(rows||"<div class='hint'>（收件箱为空）</div>");
    setBody(html);
  }).catch(function(e){ settingsErr("GET /api/inbox", e); });
}
function readAllInbox(){
  fetchJSON("/api/inbox/read", {method:"POST", body:JSON.stringify({all:true})})
    .then(function(){ switchTab("inbox"); }).catch(function(e){ settingsErr("POST /api/inbox/read", e); });
}
function tabSearch(){
  setBody("<div class='hint'>GET /api/messages/search?q=…</div>"
    +"<div class='field'><label>关键词</label><input id='searchQ' placeholder='输入关键词'></div>"
    +"<div class='btns'><button class='primary' onclick='doSearch()'>搜索</button></div><div id='searchOut'></div>");
}
function doSearch(){
  var q=document.getElementById("searchQ").value.trim();
  fetchJSON("/api/messages/search?q="+encodeURIComponent(q))
    .then(function(d){ document.getElementById("searchOut").innerHTML=pre(JSON.stringify(d,null,2)); })
    .catch(function(e){ document.getElementById("searchOut").innerHTML="<div class='errbox'>"+escapeHtml(e.message)+"</div>"; });
}
function tabTranslate(){
  setBody("<div class='hint'>POST /api/translate {text,target} · 走真实上游，失败明确报错</div>"
    +"<div class='field'><label>待翻译文本</label><textarea id='trText' style='width:100%;min-height:80px'></textarea></div>"
    +"<div class='field'><label>目标语言</label><input id='trTarget' value='zh'></div>"
    +"<div class='btns'><button class='primary' onclick='doTranslate()'>翻译</button></div><div id='trOut'></div>");
}
function doTranslate(){
  var text=document.getElementById("trText").value;
  var target=document.getElementById("trTarget").value||"zh";
  fetchJSON("/api/translate", {method:"POST", body:JSON.stringify({text:text, target:target})})
    .then(function(d){ document.getElementById("trOut").innerHTML = (d&&d.ok) ? pre(d.text||"") : "<div class='errbox'>"+escapeHtml((d&&d.error)||"翻译失败")+"</div>"; })
    .catch(function(e){ document.getElementById("trOut").innerHTML="<div class='errbox'>"+escapeHtml(e.message)+"</div>"; });
}

/* ===== 高级参数：从 /api/advanced/config 读取，失败如实显示、绝不伪造 ===== */
function pickList(obj, keys){
  for(var i=0;i<keys.length;i++){ var v=obj[keys[i]]; if(Array.isArray(v)) return v; }
  return [];
}
function valueOf(x){
  if(typeof x==="string") return x;
  if(x && typeof x==="object") return String(x.id||x.value||x.name||x.key||"");
  return String(x);
}
function labelOf(x){
  if(typeof x==="string") return x;
  if(x && typeof x==="object") return String(x.name||x.title||x.id||x.label||"选项");
  return String(x);
}
function fillSelect(sel, values, current){
  if(!sel) return;
  sel.innerHTML="";
  var def=document.createElement("option"); def.value=""; def.textContent="（默认）"; sel.appendChild(def);
  (values||[]).forEach(function(x){ var o=document.createElement("option"); o.value=valueOf(x); o.textContent=labelOf(x); sel.appendChild(o); });
  if(current) sel.value=String(current);
}
function setParamNote(text, kind){ var el=document.getElementById("paramNote"); if(el){ el.textContent=text; el.className="hint"+(kind?(" "+kind):""); } }
function loadAdvancedConfig(){
  setParamNote("正在读取 /api/advanced/config …", "");
  return fetchJSON("/api/advanced/config").then(function(d){
    advancedCfg = d || {};
    var efforts = pickList(advancedCfg, ["effort_levels","efforts","reasoning_efforts","effort_options","effort"]);
    fillSelect(document.getElementById("effortSelect"), efforts, advancedCfg.effort || advancedCfg.reasoning_effort || "");
    var prompts = pickList(advancedCfg, ["system_prompts","prompts","system_prompt_options","system_prompt_presets","system_prompt"]);
    fillSelect(document.getElementById("sysPromptSelect"), prompts, advancedCfg.system_prompt || advancedCfg.default_system_prompt || "");
    var stEl=document.getElementById("streamToggle");
    if(advancedCfg.stream!==undefined) stEl.checked=!!advancedCfg.stream;
    else if(advancedCfg.streaming!==undefined) stEl.checked=!!advancedCfg.streaming;
    setParamNote("参数读取自 /api/advanced/config（effort / 系统提示 / 流式随 chat 发送，以后端实际支持为准；未提供则保持默认）", "good");
  }).catch(function(e){
    setParamNote("读取 /api/advanced/config 失败："+e.message+"（未伪造参数，保持默认）", "bad");
    showError("高级配置读取失败 /api/advanced/config："+e.message, loadAdvancedConfig);
  });
}

/* ===== 消息导出：Markdown / JSON 两种格式，Blob 下载 ===== */
function exportConversation(fmt){
  if(!convId){ showError("请先选择或创建一个会话再导出", null); return; }
  fetchJSON("/api/conversations/"+encodeURIComponent(convId)).then(function(c){
    var msgs = (c && c.messages) || [];
    var title = (c && (c.title||c.name)) || convId;
    var out, mime, ext;
    if(fmt==="md"){
      out = "# "+title+NL+NL+"导出自 AGN WebUI "+UI_VERSION+" · "+new Date().toISOString()+NL+NL;
      msgs.forEach(function(m){ out += "## "+(m.role==="user"?"我":"助手")+NL+NL+String(m.content!=null?m.content:"")+NL+NL; });
      mime="text/markdown;charset=utf-8"; ext="md";
    }else{
      out = JSON.stringify({version:UI_VERSION, exported_at:new Date().toISOString(), conversation_id:convId, title:title, messages:msgs}, null, 2);
      mime="application/json;charset=utf-8"; ext="json";
    }
    var blob = new Blob([out], {type:mime});
    var url = URL.createObjectURL(blob);
    var a = document.createElement("a");
    a.href=url; a.download="agn-"+String(convId).replace(/[^a-zA-Z0-9_-]/g,"_")+"."+ext;
    document.body.appendChild(a); a.click(); document.body.removeChild(a);
    setTimeout(function(){ URL.revokeObjectURL(url); }, 1000);
    setStatus("已导出 "+msgs.length+" 条消息（"+fmt.toUpperCase()+"）", "good");
  }).catch(function(e){ fail("导出会话 GET /api/conversations/<id>", e, function(){ exportConversation(fmt); }); });
}

/* ===== 渲染配置 / 思考折叠 / 弹窗 ===== */
function onRenderConfig(v){
  if(!v) return;
  var n = v.think_expand_lines;
  if(n==null && v.data) n=v.data.think_expand_lines;
  if(n==null && v.render_config) n=v.render_config.think_expand_lines;
  if(typeof n==="number"){
    THINK_TAIL_N=Math.max(0, Math.min(20, n));
    var el=document.getElementById("thinkTailN"); if(el) el.value=THINK_TAIL_N;
    var s=streams[activeKey]; if(s) renderStream(s);
  }
}
function setThinkTailN(n){
  var v=parseInt(n,10); if(isNaN(v)) v=5;
  THINK_TAIL_N=Math.max(0, Math.min(20, v));
  var el=document.getElementById("thinkTailN"); if(el) el.value=THINK_TAIL_N;
  var s=streams[activeKey]; if(s) renderStream(s);
}
function closeAllModals(){
  document.getElementById("connModal").classList.remove("show");
  document.getElementById("settingsModal").classList.remove("show");
}

/* 初始化 */
function bootstrap(){
  connectWs();
  checkHealth().catch(function(e){ fail("健康检查 /api/health", e); });
  loadConversations();
  loadModels();
  loadAdvancedConfig();
  setThinkTailN(THINK_TAIL_N);
  syncButtons();
}
/* 键盘快捷键：Enter 发送 / Shift+Enter 换行（默认行为）/ Ctrl(⌘)+K 聚焦搜索 / Esc 关闭弹窗 */
document.addEventListener("keydown", function(e){
  if(e.key==="Escape" || e.key==="Esc"){ closeAllModals(); return; }
  if((e.ctrlKey||e.metaKey) && (e.key==="k"||e.key==="K")){
    e.preventDefault();
    var sc=document.getElementById("convSearch"); if(sc){ sc.focus(); sc.select(); }
    return;
  }
  if(e.target && e.target.id==="input" && e.key==="Enter" && !e.shiftKey){
    e.preventDefault(); sendMessage();
  }
});
bootstrap();
</script>
</body></html>
''';
